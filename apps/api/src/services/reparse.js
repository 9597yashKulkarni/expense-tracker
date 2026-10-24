import { pool } from '../db.js';
import { resolveCategory } from './categorize.js';
import { makeTransactionDedupeKey } from './dedupe.js';
import { merchantKey } from './merchant.js';
import { inferParserBank, balanceCandidatesFromRaw, rederiveRow, PARSER_VERSION } from './parsers/reparseRow.js';

const MAX_PREVIEW = 500;
const MAX_OCCURRENCE = 200;

const cents = (n) => Math.round(Number(n) * 100);
const normPayee = (p) => (p == null ? '' : String(p).trim());
const kindForDirection = (d) => (d === 'credit' ? 'income' : 'expense');

const SKIP_LABELS = {
  no_raw_text: 'No stored source text',
  no_parser_for_row: 'Imported by a parser that cannot re-read rows',
  no_reparse_support: 'Imported by a parser that cannot re-read rows',
  unreadable: 'Stored text could not be read again',
  no_row_start: 'Stored text is not a statement row',
  raw_text_truncated: 'Stored text was cut short',
  no_header: 'Spreadsheet header not stored',
  not_spreadsheet_raw: 'Not a spreadsheet row',
  unverified: 'Re-read amount could not be checked against the running balance',
};

export function skipReasonLabel(reason) {
  return SKIP_LABELS[reason] ?? reason;
}

/**
 * Decide, for one stored row, what the current parser says. Pure given its inputs.
 * @returns {{ status: 'unchanged'|'change'|'skipped', reason?: string, next?: object, stamp?: object }}
 */
export function evaluateRow(row, { includePayee = true } = {}) {
  const bank = inferParserBank({ parserBank: row.parser_bank, source: row.source, rawText: row.raw_text });
  if (bank === 'unknown') return { status: 'skipped', reason: 'no_reparse_support' };

  // Previous balance: stored with the row, else read from the preceding row's raw text. Glued text can
  // give several readings; the one that makes the amount agree with the balance to the paisa wins.
  const prevOptions =
    row.prev_balance != null ? [row.prev_balance] : [...balanceCandidatesFromRaw(bank, row.prev_raw), null];
  let res = null;
  let prevBalance = null;
  for (const candidate of prevOptions) {
    const attempt = rederiveRow({ bank, source: row.source, rawText: row.raw_text, prevBalance: candidate });
    if (!attempt.ok) {
      res ??= attempt;
      continue;
    }
    if (!res || !res.ok || (attempt.confidence === 'chain' && res.confidence !== 'chain')) {
      res = attempt;
      prevBalance = candidate;
    }
    if (attempt.confidence === 'chain') break;
  }
  if (!res.ok) return { status: 'skipped', reason: res.reason };

  const next = {
    bookedAt: res.bookedAt ?? row.booked_at,
    amount: res.amount,
    direction: res.direction,
    payee: includePayee ? res.payee ?? null : row.payee,
  };
  const fields = [];
  if (cents(next.amount) !== cents(row.amount)) fields.push('amount');
  if (next.direction !== row.direction) fields.push('direction');
  if (normPayee(next.payee) !== normPayee(row.payee)) fields.push('payee');
  if (next.bookedAt !== row.booked_at) fields.push('bookedAt');

  const stamp = res.trusted
    ? { bank, prevBalance: res.confidence === 'chain' ? prevBalance : (row.prev_balance ?? null) }
    : null;

  if (!fields.length) return { status: 'unchanged', stamp };
  if (!res.trusted) return { status: 'skipped', reason: 'unverified' };
  return { status: 'change', next, fields, confidence: res.confidence, stamp: { bank, prevBalance } };
}

async function loadRows(db, { userId, accountId, from, to }) {
  const params = [userId];
  let accountSql = '';
  if (accountId) {
    params.push(accountId);
    accountSql = ` AND t.account_id = $${params.length}`;
  }
  let rangeSql = '';
  if (from) {
    params.push(from);
    rangeSql += ` AND x.booked_at >= $${params.length}::date`;
  }
  if (to) {
    params.push(to);
    rangeSql += ` AND x.booked_at <= $${params.length}::date`;
  }
  const res = await db.query(
    `SELECT x.id, x.account_id, to_char(x.booked_at, 'YYYY-MM-DD') AS booked_at, x.amount::float8 AS amount,
            x.direction, x.payee, x.note, x.source, x.dedupe_key, x.raw_text, x.category_id, x.needs_review,
            x.parser_bank, x.parser_version, x.prev_balance::float8 AS prev_balance, x.prev_raw
       FROM (
         SELECT t.*, LAG(t.raw_text) OVER w AS prev_raw
           FROM transactions t
          WHERE t.user_id = $1 AND t.source IN ('statement', 'email')${accountSql}
         WINDOW w AS (PARTITION BY t.account_id, t.source ORDER BY t.booked_at, t.created_at, t.id)
       ) x
      WHERE true${rangeSql}
      ORDER BY x.account_id, x.booked_at, x.created_at, x.id`,
    params,
  );
  return res.rows;
}

async function loadKeyHolders(db, userId, pairs) {
  if (!pairs.length) return new Map();
  const accounts = pairs.map((p) => p[0]);
  const dates = pairs.map((p) => p[1]);
  const res = await db.query(
    `SELECT t.id, t.dedupe_key, t.raw_text
       FROM transactions t
       JOIN unnest($2::uuid[], $3::date[]) AS p(account_id, booked_at)
         ON t.account_id = p.account_id AND t.booked_at = p.booked_at
      WHERE t.user_id = $1 AND t.dedupe_key IS NOT NULL`,
    [userId, accounts, dates],
  );
  const map = new Map();
  for (const r of res.rows) map.set(r.dedupe_key, { id: r.id, raw: r.raw_text });
  return map;
}

/**
 * Assign the new dedupe key with the importer's scheme (sha256 of user|account|date|amount|direction|ref,
 * `|#n` occurrence suffix for look-alike rows). A row whose corrected key is already held by a row with
 * the same source text is a duplicate (collision); look-alikes with different source text get the next
 * free occurrence, exactly as importStatementBatch does within one file.
 */
export function assignDedupeKey(userId, row, next, holders) {
  for (let occ = 0; occ <= MAX_OCCURRENCE; occ++) {
    const key = makeTransactionDedupeKey(userId, {
      accountId: row.account_id,
      bookedAt: next.bookedAt,
      amount: next.amount,
      direction: next.direction,
      payee: next.payee ?? undefined,
      occurrence: occ,
    });
    const holder = holders.get(key);
    if (!holder || holder.id === row.id) return { key };
    if (holder.raw && row.raw_text && holder.raw === row.raw_text) {
      return { collision: { reason: 'duplicate', conflictsWith: holder.id, key } };
    }
  }
  return { collision: { reason: 'no_free_key', conflictsWith: null } };
}

async function loadCategoryMap(db, userId) {
  const res = await db.query('SELECT id, name, kind FROM categories WHERE user_id = $1', [userId]);
  return new Map(res.rows.map((c) => [c.id, c]));
}

async function categoryOutcome(userId, row, next, categories) {
  const current = row.category_id ? categories.get(row.category_id) ?? null : null;
  const wanted = kindForDirection(next.direction);
  const brief = (c) => (c ? { id: c.id, name: c.name } : null);

  if (current && current.kind === wanted) {
    return { action: 'kept', categoryId: current.id, from: brief(current), to: brief(current), needsReview: row.needs_review };
  }
  const resolvedId = await resolveCategory(
    userId,
    { payee: next.payee, note: row.note, rawText: row.raw_text },
    next.direction,
  );
  const to = resolvedId ? categories.get(resolvedId) ?? { id: resolvedId, name: 'Category' } : null;
  let action;
  if (current) action = to ? 'replaced' : 'cleared';
  else action = to ? 'assigned' : 'still_uncategorised';
  return { action, categoryId: resolvedId ?? null, from: brief(current), to: brief(to), needsReview: !resolvedId };
}

/**
 * Re-derive stored statement/email rows with the current parsers.
 * @param {{ userId: string, accountId?: string, from?: string, to?: string, dryRun?: boolean, includePayee?: boolean }} p
 */
export async function runReparse({ userId, accountId, from, to, dryRun = true, includePayee = true }) {
  const client = dryRun ? null : await pool.connect();
  const db = client ?? pool;
  try {
    if (client) await client.query('BEGIN');

    const rows = await loadRows(db, { userId, accountId, from, to });
    const categories = await loadCategoryMap(db, userId);

    const evals = rows.map((row) => ({ row, ev: evaluateRow(row, { includePayee }) }));
    const candidates = evals.filter((e) => e.ev.status === 'change');

    const pairKeys = new Map();
    for (const { row, ev } of candidates) pairKeys.set(`${row.account_id}|${ev.next.bookedAt}`, [row.account_id, ev.next.bookedAt]);
    const holders = await loadKeyHolders(db, userId, [...pairKeys.values()]);

    const skippedByReason = {};
    const bumpSkip = (reason) => {
      skippedByReason[reason] = (skippedByReason[reason] ?? 0) + 1;
    };
    let unchanged = 0;
    let skipped = 0;
    const collisionRows = [];
    const changes = [];
    const stampOnly = [];

    for (const { row, ev } of evals) {
      if (ev.status === 'skipped') {
        skipped += 1;
        bumpSkip(ev.reason);
        continue;
      }
      if (ev.status === 'unchanged') {
        unchanged += 1;
        if (ev.stamp && (row.parser_bank == null || row.parser_version == null)) stampOnly.push({ id: row.id, ...ev.stamp });
        continue;
      }

      const assigned = assignDedupeKey(userId, row, ev.next, holders);
      if (assigned.collision) {
        collisionRows.push({
          id: row.id,
          bookedAt: row.booked_at,
          amount: row.amount,
          direction: row.direction,
          payee: row.payee,
          newAmount: ev.next.amount,
          newDirection: ev.next.direction,
          ...assigned.collision,
        });
        continue;
      }
      holders.delete(row.dedupe_key);
      holders.set(assigned.key, { id: row.id, raw: row.raw_text });

      const cat = await categoryOutcome(userId, row, ev.next, categories);
      changes.push({
        id: row.id,
        accountId: row.account_id,
        bookedAt: row.booked_at,
        fields: ev.fields,
        confidence: ev.confidence,
        old: { bookedAt: row.booked_at, amount: row.amount, direction: row.direction, payee: row.payee },
        new: { ...ev.next },
        categoryImpact: { action: cat.action, from: cat.from, to: cat.to },
        _apply: { row, ev, key: assigned.key, cat },
      });
    }

    let updated = changes.length;
    let appliedCollisions = collisionRows.length;
    const appliedChanges = [];

    if (!dryRun) {
      updated = 0;
      for (const ch of changes) {
        const { row, ev, key, cat } = ch._apply;
        await client.query('SAVEPOINT reparse_row');
        try {
          await client.query(
            `UPDATE transactions
                SET booked_at = $3, amount = $4, direction = $5, payee = $6, dedupe_key = $7,
                    category_id = $8, needs_review = $9,
                    parser_bank = $10, parser_version = $11, prev_balance = $12, merchant_key = $13
              WHERE id = $1 AND user_id = $2`,
            [
              row.id,
              userId,
              ev.next.bookedAt,
              ev.next.amount,
              ev.next.direction,
              ev.next.payee?.trim() || null,
              key,
              cat.categoryId,
              cat.needsReview,
              ev.stamp.bank,
              PARSER_VERSION,
              ev.stamp.prevBalance,
              merchantKey(ev.next.payee, row.raw_text),
            ],
          );
          await client.query(
            'UPDATE financial_accounts SET last_import_fingerprint = $3 WHERE id = $1 AND user_id = $2 AND last_import_fingerprint = $4',
            [row.account_id, userId, key, row.dedupe_key],
          );
          await client.query('RELEASE SAVEPOINT reparse_row');
          updated += 1;
          appliedChanges.push(ch);
        } catch (e) {
          await client.query('ROLLBACK TO SAVEPOINT reparse_row');
          if (e.code !== '23505') throw e;
          appliedCollisions += 1;
          collisionRows.push({
            id: row.id,
            bookedAt: row.booked_at,
            amount: row.amount,
            direction: row.direction,
            payee: row.payee,
            newAmount: ev.next.amount,
            newDirection: ev.next.direction,
            reason: 'duplicate',
            conflictsWith: null,
          });
        }
      }

      if (stampOnly.length) {
        await client.query(
          `UPDATE transactions t
              SET parser_bank = v.bank, parser_version = $5, prev_balance = COALESCE(t.prev_balance, v.prev)
             FROM unnest($1::uuid[], $2::text[], $3::numeric[]) AS v(id, bank, prev)
            WHERE t.id = v.id AND t.user_id = $4 AND t.parser_bank IS NULL`,
          [stampOnly.map((s) => s.id), stampOnly.map((s) => s.bank), stampOnly.map((s) => s.prevBalance ?? null), userId, PARSER_VERSION],
        );
      }
      await client.query('COMMIT');
    }

    const shown = (dryRun ? changes : appliedChanges).map(({ _apply, ...rest }) => rest);
    return {
      dryRun,
      considered: rows.length,
      updated,
      unchanged,
      skipped,
      collisions: appliedCollisions,
      changes: shown.slice(0, MAX_PREVIEW),
      changesTruncated: shown.length > MAX_PREVIEW,
      skippedReasons: Object.entries(skippedByReason).map(([reason, count]) => ({
        reason,
        label: skipReasonLabel(reason),
        count,
      })),
      collisionRows: collisionRows.slice(0, 100),
    };
  } catch (e) {
    if (client) {
      try {
        await client.query('ROLLBACK');
      } catch {
        // connection already gone
      }
    }
    throw e;
  } finally {
    client?.release();
  }
}
