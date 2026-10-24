import { randomUUID } from 'node:crypto';
import { query } from '../db.js';

export const AUTO_WINDOW_DAYS = 2;
export const SUGGEST_WINDOW_DAYS = 5;

const SELF_TRANSFER_RE =
  /\b(own\s+a\/?c|own\s+account|self\s+transfer|transfer\s+to\s+self|to\s+self|a\/?c\s+to\s+a\/?c|account\s+to\s+account|between\s+own|inter\s*account)\b/i;

const cents = (v) => Math.round(Number(v) * 100);

function dayNumber(iso) {
  const [y, m, d] = String(iso).slice(0, 10).split('-').map(Number);
  return Math.round(Date.UTC(y, m - 1, d) / 86400000);
}

export function daysBetween(a, b) {
  return Math.abs(dayNumber(a) - dayNumber(b));
}

export function looksLikeSelfTransfer(text) {
  return SELF_TRANSFER_RE.test(String(text ?? ''));
}

/** Rows that may still be paired: not a transfer and not explicitly un-flagged by the user. */
export function isPairable(row) {
  return !row.isTransfer && !row.transferPairId && !row.transferSource;
}

/**
 * All debit/credit candidate edges: different accounts, opposite direction, equal amount, within the window.
 * @param {Array<{id:string,accountId:string,bookedAt:string,amount:number|string,direction:'debit'|'credit'}>} rows
 */
export function candidateEdges(rows, windowDays) {
  const byAmount = new Map();
  for (const r of rows) {
    const k = cents(r.amount);
    if (!byAmount.has(k)) byAmount.set(k, { debits: [], credits: [] });
    byAmount.get(k)[r.direction === 'debit' ? 'debits' : 'credits'].push(r);
  }
  const edges = [];
  for (const { debits, credits } of byAmount.values()) {
    for (const d of debits) {
      for (const c of credits) {
        if (d.accountId === c.accountId) continue;
        const days = daysBetween(d.bookedAt, c.bookedAt);
        if (days <= windowDays) edges.push({ debit: d, credit: c, days });
      }
    }
  }
  return edges;
}

/**
 * Confident pairing: closest-date edges first; an edge is skipped when either side has another free
 * candidate at the same distance that is not interchangeable (different account or date) - those
 * stay ambiguous and surface as suggestions instead.
 * @returns {Array<{debitId:string,creditId:string,days:number}>}
 */
export function detectTransferPairs(rows, { windowDays = AUTO_WINDOW_DAYS } = {}) {
  const edges = candidateEdges(rows.filter(isPairable), windowDays).sort(
    (a, b) => a.days - b.days || a.debit.bookedAt.localeCompare(b.debit.bookedAt) || String(a.debit.id).localeCompare(String(b.debit.id)),
  );
  const used = new Set();
  const pairs = [];
  const sig = (r) => `${r.accountId}|${String(r.bookedAt).slice(0, 10)}`;
  for (const e of edges) {
    if (used.has(e.debit.id) || used.has(e.credit.id)) continue;
    const rivalsOfDebit = edges.filter(
      (x) => x.debit.id === e.debit.id && x.credit.id !== e.credit.id && x.days === e.days
        && !used.has(x.credit.id) && sig(x.credit) !== sig(e.credit),
    );
    const rivalsOfCredit = edges.filter(
      (x) => x.credit.id === e.credit.id && x.debit.id !== e.debit.id && x.days === e.days
        && !used.has(x.debit.id) && sig(x.debit) !== sig(e.debit),
    );
    if (rivalsOfDebit.length || rivalsOfCredit.length) continue;
    used.add(e.debit.id);
    used.add(e.credit.id);
    pairs.push({ debitId: e.debit.id, creditId: e.credit.id, days: e.days });
  }
  return pairs;
}

/**
 * Ambiguous or weaker candidates: wider window pairs not auto-paired, plus unpaired rows whose
 * narration says own-account transfer.
 */
export function suggestTransfers(rows, { windowDays = SUGGEST_WINDOW_DAYS } = {}) {
  const pairable = rows.filter(isPairable);
  const auto = new Set(detectTransferPairs(pairable).flatMap((p) => [p.debitId, p.creditId]));
  const remaining = pairable.filter((r) => !auto.has(r.id));
  const edges = candidateEdges(remaining, windowDays).sort(
    (a, b) => a.days - b.days || a.debit.bookedAt.localeCompare(b.debit.bookedAt),
  );
  const pairSuggestions = edges.map((e) => ({
    kind: 'pair',
    debitId: e.debit.id,
    creditId: e.credit.id,
    days: e.days,
    reason: e.days <= AUTO_WINDOW_DAYS ? 'Several matching rows - pick the right one' : `Same amount, ${e.days} days apart`,
  }));
  const inPair = new Set(edges.flatMap((e) => [e.debit.id, e.credit.id]));
  const singles = remaining
    .filter((r) => !inPair.has(r.id) && looksLikeSelfTransfer(`${r.payee ?? ''} ${r.note ?? ''} ${r.rawText ?? ''}`))
    .map((r) => ({ kind: 'single', txnId: r.id, reason: 'Narration says own-account transfer but no matching row found' }));
  return { pairs: pairSuggestions, singles };
}

/** Non-conflicting subset of pair suggestions that are unambiguous (each row appears in exactly one suggestion). */
export function acceptableSuggestions(pairSuggestions) {
  const count = new Map();
  for (const s of pairSuggestions) {
    count.set(s.debitId, (count.get(s.debitId) ?? 0) + 1);
    count.set(s.creditId, (count.get(s.creditId) ?? 0) + 1);
  }
  return pairSuggestions.filter((s) => count.get(s.debitId) === 1 && count.get(s.creditId) === 1);
}

const COLS = `id, account_id, to_char(booked_at, 'YYYY-MM-DD') AS booked_at, amount, direction,
  payee, note, raw_text, is_transfer, transfer_pair_id, transfer_source`;

function mapRow(r) {
  return {
    id: r.id,
    accountId: r.account_id,
    bookedAt: r.booked_at,
    amount: Number(r.amount),
    direction: r.direction,
    payee: r.payee,
    note: r.note,
    rawText: r.raw_text,
    isTransfer: r.is_transfer,
    transferPairId: r.transfer_pair_id,
    transferSource: r.transfer_source,
  };
}

async function loadPairable(userId) {
  const res = await query(
    `SELECT ${COLS} FROM transactions
     WHERE user_id = $1 AND is_transfer = false AND transfer_pair_id IS NULL AND transfer_source IS NULL`,
    [userId],
  );
  return res.rows.map(mapRow);
}

async function applyPairs(userId, pairs, source) {
  for (const p of pairs) {
    await query(
      `UPDATE transactions SET is_transfer = true, transfer_pair_id = $3, transfer_source = $4
       WHERE user_id = $1 AND id = ANY($2::uuid[])`,
      [userId, [p.debitId, p.creditId], randomUUID(), source],
    );
  }
}

/** Detect and flag confident transfer pairs across all of a user's unpaired rows. */
export async function runTransferDetection(userId) {
  const pairs = detectTransferPairs(await loadPairable(userId));
  await applyPairs(userId, pairs, 'auto');
  return { paired: pairs.length, transactionsFlagged: pairs.length * 2 };
}

export async function getTransferSuggestions(userId) {
  const rows = await loadPairable(userId);
  const byId = new Map(rows.map((r) => [r.id, r]));
  const { pairs, singles } = suggestTransfers(rows);
  const view = (r) => ({
    id: r.id, accountId: r.accountId, bookedAt: r.bookedAt, amount: r.amount,
    direction: r.direction, payee: r.payee,
  });
  const accounts = await query('SELECT id, name FROM financial_accounts WHERE user_id = $1', [userId]);
  const nameOf = new Map(accounts.rows.map((a) => [a.id, a.name]));
  const withName = (r) => ({ ...view(r), accountName: nameOf.get(r.accountId) ?? null });
  return {
    pairs: pairs.map((s) => ({
      kind: 'pair', days: s.days, reason: s.reason,
      debit: withName(byId.get(s.debitId)), credit: withName(byId.get(s.creditId)),
    })),
    singles: singles.map((s) => ({ kind: 'single', reason: s.reason, transaction: withName(byId.get(s.txnId)) })),
  };
}

export async function acceptSuggestions(userId) {
  const rows = await loadPairable(userId);
  const { pairs } = suggestTransfers(rows);
  const ok = acceptableSuggestions(pairs);
  await applyPairs(userId, ok, 'manual');
  return { paired: ok.length, skippedAmbiguous: pairs.length - ok.length };
}

/** Pair two specific rows (validated: both the user's, different accounts, opposite directions). */
export async function pairTransactions(userId, idA, idB) {
  if (idA === idB) throw Object.assign(new Error('Pick two different transactions'), { status: 400 });
  const res = await query(`SELECT ${COLS} FROM transactions WHERE user_id = $1 AND id = ANY($2::uuid[])`, [userId, [idA, idB]]);
  if (res.rows.length !== 2) throw Object.assign(new Error('Transaction not found'), { status: 404 });
  const [a, b] = res.rows.map(mapRow);
  if (a.accountId === b.accountId) throw Object.assign(new Error('Transfers must be between two different accounts'), { status: 400 });
  if (a.direction === b.direction) throw Object.assign(new Error('One row must be a debit and the other a credit'), { status: 400 });
  if (cents(a.amount) !== cents(b.amount)) throw Object.assign(new Error('Amounts must match'), { status: 400 });
  await unpairPartners(userId, [a, b]);
  await applyPairs(userId, [{ debitId: a.id, creditId: b.id }], 'manual');
}

async function unpairPartners(userId, rows) {
  const pairIds = rows.map((r) => r.transferPairId).filter(Boolean);
  if (!pairIds.length) return;
  await query(
    `UPDATE transactions SET is_transfer = false, transfer_pair_id = NULL, transfer_source = 'manual'
     WHERE user_id = $1 AND transfer_pair_id = ANY($2::uuid[])`,
    [userId, pairIds],
  );
}

/** Manual flag. true: single-sided transfer; false: un-flag it and its partner and stop auto-detection from re-pairing. */
export async function setTransferFlag(userId, id, isTransfer) {
  const res = await query(`SELECT ${COLS} FROM transactions WHERE user_id = $1 AND id = $2`, [userId, id]);
  if (!res.rows.length) throw Object.assign(new Error('Not found'), { status: 404 });
  const row = mapRow(res.rows[0]);
  await unpairPartners(userId, [row]);
  await query(
    `UPDATE transactions SET is_transfer = $3, transfer_pair_id = NULL, transfer_source = 'manual'
     WHERE user_id = $1 AND id = $2`,
    [userId, id, isTransfer],
  );
}
