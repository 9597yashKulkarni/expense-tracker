// Live check of POST /imports/reparse against a running API and the local Postgres.
// Usage (Node 22): node test/live/reparse_live.mjs   (API on :4000, DATABASE_URL in .env)
import 'dotenv/config';
import assert from 'node:assert/strict';
import pg from 'pg';
import { makeTransactionDedupeKey } from '../../src/services/dedupe.js';
import { parsePdfText } from '../../src/services/parsers/pdfParser.js';

const API = process.env.API_URL || 'http://localhost:4000';
const pool = new pg.Pool({ connectionString: process.env.DATABASE_URL });
const email = `parsing-live-${Date.now()}@example.test`;

async function api(path, { token, method = 'GET', body, form } = {}) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: {
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: form ?? (body ? JSON.stringify(body) : undefined),
  });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, json };
}

const SCB = `
Standard Chartered
SCBL0036001
Date Value Date DescriptionCheque DepositWithdrawalBalance
01 Jun 202601 Jun 2026BALANCE FORWARD264,839.47
02 Jun 202602 Jun 2026UPI/123/CAFE100.00264,739.47
06 Jun 202606 Jun 2026011640904255798NACH DR IW:SCBL7010804252000659INDIAN BANK IDIB00290000026898SCBL003600120,550.00244,189.47
09 Jun 202609 Jun 2026NEFT SALARY112275.00356,464.47
`;

let userId;
try {
  const reg = await api('/auth/register', {
    method: 'POST',
    body: { email, password: 'live-test-pass-1', displayName: 'Parsing Live' },
  });
  assert.equal(reg.status, 201, JSON.stringify(reg.json));
  const token = reg.json.token;
  userId = reg.json.user.id;

  const acc = await api('/accounts', { token, method: 'POST', body: { name: 'Live SCB', kind: 'savings', purpose: 'expense' } });
  assert.equal(acc.status, 201, JSON.stringify(acc.json));
  const accountId = acc.json.id;

  const cats = await pool.query('SELECT id, slug, kind FROM categories WHERE user_id = $1', [userId]);
  const bySlug = (slug, kind) => cats.rows.find((c) => c.slug === slug && c.kind === kind)?.id;
  const shopping = bySlug('shopping', 'expense');
  assert.ok(shopping, 'shopping category seeded');

  const parsed = parsePdfText(SCB).rows;
  assert.equal(parsed.length, 3);
  const [r1, r2, r3] = parsed;

  const insert = async (row, over = {}) => {
    const v = { ...row, prevBalance: null, ...over };
    const key = makeTransactionDedupeKey(userId, {
      accountId,
      bookedAt: v.bookedAt,
      amount: v.amount,
      direction: v.direction,
      payee: v.payee,
      occurrence: v.occurrence ?? 0,
    });
    const res = await pool.query(
      `INSERT INTO transactions (user_id, account_id, category_id, booked_at, amount, direction, payee, source,
                                 dedupe_key, raw_text, needs_review, parser_bank, parser_version, prev_balance, created_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14, now() + ($15 || ' milliseconds')::interval) RETURNING id, dedupe_key`,
      [
        userId, accountId, v.categoryId ?? null, v.bookedAt, v.amount, v.direction, v.payee ?? null,
        v.source ?? 'statement', key, v.rawText, !v.categoryId, v.parserBank ?? null, v.parserVersion ?? null,
        v.prevBalance ?? null, String(v.order ?? 0),
      ],
    );
    return res.rows[0];
  };

  // Rows as an older parser would have stored them (no parser metadata, no previous balance).
  const ok1 = await insert(r1, { order: 1 });
  const wrongAmount = await insert(r2, { amount: 120550, order: 2, categoryId: shopping });
  const wrongDirection = await insert(r3, { direction: 'debit', order: 3, categoryId: shopping });
  // A row that a later parser run already stored correctly (same source text) -> correcting `dupSource` collides.
  const dupSource = await insert(r2, { order: 4, parserBank: 'scb', parserVersion: 2, prevBalance: 264739.47 });
  // Manual row that happens to carry statement-looking text must never change.
  const manual = await insert(r2, { amount: 7, source: 'manual', order: 5, payee: 'Manual lunch' });

  // ---- validation / auth
  assert.equal((await api('/imports/reparse', { method: 'POST', body: {} })).status, 401);
  assert.equal((await api('/imports/reparse', { token, method: 'POST', body: { from: '2026-13-99x' } })).status, 400);
  assert.equal((await api('/imports/reparse', { token, method: 'POST', body: { from: '2026-07-01', to: '2026-06-01' } })).status, 400);
  assert.equal(
    (await api('/imports/reparse', { token, method: 'POST', body: { accountId: '00000000-0000-4000-8000-000000000000' } })).status,
    400,
  );

  // ---- dry run: nothing is written
  const before = (await pool.query('SELECT id, amount, direction, dedupe_key, category_id FROM transactions WHERE user_id=$1 ORDER BY id', [userId])).rows;
  const dry = await api('/imports/reparse', { token, method: 'POST', body: { accountId } });
  assert.equal(dry.status, 200, JSON.stringify(dry.json));
  console.log('DRY RUN', JSON.stringify({ ...dry.json, changes: dry.json.changes.map((c) => ({ id: c.id.slice(0, 8), fields: c.fields, old: c.old, new: c.new, cat: c.categoryImpact })) }, null, 1));
  assert.equal(dry.json.dryRun, true);
  assert.equal(dry.json.considered, 5 - 1); // manual row is never considered
  assert.equal(dry.json.updated, 1);
  assert.equal(dry.json.collisions, 1);
  assert.equal(dry.json.unchanged, 2);
  const amtChange = dry.json.changes.find((c) => c.id === wrongDirection.id);
  assert.ok(amtChange, 'direction change listed');
  assert.deepEqual(amtChange.fields, ['direction']);
  assert.equal(amtChange.old.direction, 'debit');
  assert.equal(amtChange.new.direction, 'credit');
  assert.equal(amtChange.categoryImpact.action, 'replaced');
  assert.equal(amtChange.categoryImpact.to.name.toLowerCase().includes('salary'), true);
  assert.equal(dry.json.collisionRows[0].id, wrongAmount.id);
  assert.equal(dry.json.collisionRows[0].conflictsWith, dupSource.id);
  const afterDry = (await pool.query('SELECT id, amount, direction, dedupe_key, category_id FROM transactions WHERE user_id=$1 ORDER BY id', [userId])).rows;
  assert.deepEqual(afterDry, before, 'dry run must not write');

  // ---- remove the duplicate-source row so the amount correction can apply, then re-check
  await pool.query('DELETE FROM transactions WHERE id = $1', [dupSource.id]);
  const dry2 = await api('/imports/reparse', { token, method: 'POST', body: { accountId, from: '2026-06-01', to: '2026-06-30' } });
  assert.equal(dry2.json.updated, 2);
  assert.equal(dry2.json.collisions, 0);
  const amountChange = dry2.json.changes.find((c) => c.id === wrongAmount.id);
  assert.deepEqual(amountChange.fields.sort(), ['amount']);
  assert.equal(amountChange.old.amount, 120550);
  assert.equal(amountChange.new.amount, 20550);
  assert.equal(amountChange.categoryImpact.action, 'kept', 'user-chosen category stays');

  // out-of-range filter yields nothing
  const none = await api('/imports/reparse', { token, method: 'POST', body: { accountId, from: '2026-07-01', to: '2026-07-31' } });
  assert.equal(none.json.considered, 0);
  assert.equal(none.json.updated, 0);

  // ---- apply
  const applied = await api('/imports/reparse', { token, method: 'POST', body: { accountId, dryRun: false } });
  assert.equal(applied.status, 200, JSON.stringify(applied.json));
  console.log('APPLY', JSON.stringify({ updated: applied.json.updated, unchanged: applied.json.unchanged, skipped: applied.json.skipped, collisions: applied.json.collisions }));
  assert.equal(applied.json.updated, 2);
  assert.equal(applied.json.collisions, 0);

  const rows = Object.fromEntries(
    (await pool.query('SELECT * FROM transactions WHERE user_id = $1', [userId])).rows.map((r) => [r.id, r]),
  );
  const fixedAmount = rows[wrongAmount.id];
  assert.equal(Number(fixedAmount.amount), 20550);
  assert.equal(fixedAmount.category_id, shopping, 'category kept');
  assert.equal(fixedAmount.parser_bank, 'scb');
  assert.equal(fixedAmount.parser_version, 2);
  assert.equal(Number(fixedAmount.prev_balance), 264739.47);
  assert.equal(
    fixedAmount.dedupe_key,
    makeTransactionDedupeKey(userId, {
      accountId, bookedAt: '2026-06-06', amount: 20550, direction: 'debit', payee: fixedAmount.payee,
    }),
    'dedupe key recomputed with the importer scheme',
  );
  const fixedDir = rows[wrongDirection.id];
  assert.equal(fixedDir.direction, 'credit');
  assert.notEqual(fixedDir.category_id, shopping, 'expense category dropped for a credit');
  assert.ok(fixedDir.category_id, 'credit categorised again');
  assert.equal(fixedDir.needs_review, false);
  assert.equal(rows[manual.id].amount, '7.00');
  assert.equal(rows[manual.id].dedupe_key, manual.dedupe_key);
  assert.equal(rows[ok1.id].parser_bank, null, 'rows without a verifiable previous balance are left alone');

  // idempotent
  const again = await api('/imports/reparse', { token, method: 'POST', body: { accountId } });
  assert.equal(again.json.updated, 0);
  assert.equal(again.json.collisions, 0);

  // ---- spreadsheet upload: bank detection in the preview, parser metadata persisted on import
  const csv =
    'HDFC BANK Ltd.\nDate,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance\n' +
    '01/04/23,UPI-SWIGGY-SWIGGY@ICICI,309,01/04/23,450.00,,"1,23,006.78"\n' +
    '03/04/23,NEFT CR-AMDOCS,N1,03/04/23,,"1,85,000.00","3,08,006.78"\n';
  const mkForm = (dryRun) => {
    const f = new FormData();
    f.set('accountId', accountId);
    f.set('dryRun', String(dryRun));
    f.set('file', new Blob([csv], { type: 'text/csv' }), 'hdfc.csv');
    return f;
  };
  const prev = await api('/imports/statement/excel', { token, method: 'POST', form: mkForm(true) });
  assert.equal(prev.status, 200, JSON.stringify(prev.json));
  assert.equal(prev.json.bank, 'hdfc');
  assert.equal(prev.json.summary.bankLabel, 'HDFC Bank');
  assert.equal(prev.json.summary.parsed, 2);
  assert.equal(prev.json.summary.format, 'csv');
  console.log('UPLOAD PREVIEW SUMMARY', JSON.stringify(prev.json.summary));
  const imp = await api('/imports/statement/excel', { token, method: 'POST', form: mkForm(false) });
  assert.equal(imp.status, 200, JSON.stringify(imp.json));
  assert.equal(imp.json.inserted, 2);
  const stored = (await pool.query("SELECT parser_bank, parser_version, prev_balance, raw_text FROM transactions WHERE user_id=$1 AND booked_at='2023-04-03'", [userId])).rows[0];
  assert.equal(stored.parser_bank, 'excel');
  assert.equal(stored.parser_version, 2);
  assert.equal(Number(stored.prev_balance), 123006.78);
  assert.ok(stored.raw_text.startsWith('@xl '));
  const re = await api('/imports/reparse', { token, method: 'POST', body: { accountId, from: '2023-04-01', to: '2023-04-30' } });
  assert.equal(re.json.considered, 2);
  assert.equal(re.json.updated, 0);
  assert.equal(re.json.unchanged, 2);

  console.log('LIVE REPARSE CHECKS PASSED');
} finally {
  if (userId) await pool.query('DELETE FROM users WHERE id = $1', [userId]);
  await pool.end();
}
