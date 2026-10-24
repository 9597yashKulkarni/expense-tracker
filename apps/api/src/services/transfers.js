import { randomUUID } from 'node:crypto';
import { query } from '../db.js';
import { sharedAccountsSql } from './householdCore.js';

export const AUTO_WINDOW_DAYS = 1;
export const SUGGEST_WINDOW_DAYS = 3;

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
  return !row.transferPairId && (Boolean(row.isTransfer) || !row.transferSource);
}

/**
 * Edge rule for household pairing: rows of one user always match; rows of different users only when
 * both of their accounts are shared with the household (`shared`). Rows without userId are one pool.
 */
export const sameUserOnly = (a, b) => a.userId === b.userId;

export function crossUserOk(a, b) {
  if (a.userId === b.userId) return true;
  return a.shared === true && b.shared === true;
}

const NAME_NOISE = new Set([
  'upi', 'neft', 'imps', 'rtgs', 'cr', 'dr', 'mr', 'mrs', 'ms', 'shri', 'smt', 'sri', 'to', 'from', 'by', 'bank',
  'ltd', 'ac', 'account', 'savings', 'saving', 'current', 'the', 'and', 'ref', 'txn', 'transfer', 'payment',
]);

function nameTokens(text) {
  return String(text ?? '')
    .toLowerCase()
    .replace(/[^a-z\s]/g, ' ')
    .split(/\s+/)
    .filter((t) => t && !NAME_NOISE.has(t));
}

/**
 * Fuzzy token match of a payee against known names. Needs at least two real (non-initial) tokens of
 * the name present, and at most one name token missing; single letters match an initial.
 * @param {{payee?:string,note?:string}} row
 * @param {Array<{label:string,kind:string}>} names
 * @returns {{label:string,kind:string}|null}
 */
export function matchNameHint(row, names) {
  const text = nameTokens(`${row.payee ?? ''} ${row.note ?? ''}`);
  if (!text.length) return null;
  for (const n of names) {
    const nt = nameTokens(n.label);
    if (nt.length < 2) continue;
    let real = 0;
    let matched = 0;
    for (const t of nt) {
      const hit = text.find((x) => x === t || (x.length === 1 && x === t[0]) || (x.length >= 3 && t.length >= 3 && (t.startsWith(x) || x.startsWith(t))));
      if (hit) {
        matched += 1;
        if (hit.length > 1) real += 1;
      }
    }
    if (real >= 2 && matched >= nt.length - 1) return n;
  }
  return null;
}

/**
 * All debit/credit candidate edges: different accounts, opposite direction, equal amount, within the window.
 * @param {Array<{id:string,accountId:string,bookedAt:string,amount:number|string,direction:'debit'|'credit'}>} rows
 */
export function candidateEdges(rows, windowDays, edgeOk = () => true) {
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
        if (d.accountId === c.accountId || !edgeOk(d, c)) continue;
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
export function detectTransferPairs(rows, { windowDays = AUTO_WINDOW_DAYS, edgeOk = crossUserOk } = {}) {
  const edges = candidateEdges(rows.filter(isPairable), windowDays, edgeOk).sort(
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
export function suggestTransfers(rows, { windowDays = SUGGEST_WINDOW_DAYS, edgeOk = crossUserOk, names = [], mineOnly = null } = {}) {
  const pairable = rows.filter(isPairable);
  const auto = new Set(detectTransferPairs(pairable, { edgeOk: sameUserOnly }).flatMap((p) => [p.debitId, p.creditId]));
  const remaining = pairable.filter((r) => !auto.has(r.id));
  const edges = candidateEdges(remaining, windowDays, edgeOk).filter((e) => !mineOnly || mineOnly(e.debit) || mineOnly(e.credit)).sort(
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
  const singles = [];
  for (const r of remaining) {
    if (inPair.has(r.id) || r.isTransfer || (mineOnly && !mineOnly(r))) continue;
    const hint = matchNameHint(r, names);
    if (hint) {
      singles.push({
        kind: 'single', txnId: r.id, hint: { name: hint.label, kind: hint.kind },
        reason: r.direction === 'credit' ? `Looks like money from ${hint.label}` : `Looks like money sent to ${hint.label}`,
      });
    } else if (looksLikeSelfTransfer(`${r.payee ?? ''} ${r.note ?? ''} ${r.rawText ?? ''}`)) {
      singles.push({ kind: 'single', txnId: r.id, reason: 'Narration says own-account transfer but no matching row found' });
    }
  }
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

const COLS = `t.id, t.user_id, t.account_id, to_char(t.booked_at, 'YYYY-MM-DD') AS booked_at, t.amount, t.direction,
  t.payee, t.note, t.raw_text, t.is_transfer, t.transfer_pair_id, t.transfer_source`;

const PAIRABLE_SQL = `t.transfer_pair_id IS NULL AND (t.is_transfer = true OR t.transfer_source IS NULL)`;

const httpError = (status, message) => Object.assign(new Error(message), { status });

function mapRow(r, ctx = {}) {
  return {
    id: r.id,
    userId: r.user_id,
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
    accountName: r.account_name ?? null,
    ownerName: r.owner_name ?? null,
    mine: ctx.userId ? r.user_id === ctx.userId : undefined,
    shared: ctx.sharedIds ? ctx.sharedIds.has(r.account_id) : undefined,
  };
}

export async function householdIdOf(userId) {
  const r = await query('SELECT household_id FROM household_members WHERE user_id = $1', [userId]);
  return r.rows[0]?.household_id ?? null;
}

async function sharedAccountIds(householdId) {
  if (!householdId) return new Set();
  const r = await query(`SELECT id FROM financial_accounts WHERE id IN (${sharedAccountsSql('$1')})`, [householdId]);
  return new Set(r.rows.map((x) => x.id));
}

const JOINS = `JOIN financial_accounts a ON a.id = t.account_id JOIN users u ON u.id = t.user_id`;
const SEL = `${COLS}, a.name AS account_name, u.display_name AS owner_name`;

/**
 * The user's pairable rows plus, for household members, other members' pairable rows in
 * accounts that are shared (never personal rows). `shared` marks rows whose account is household-visible.
 */
async function loadPool(userId) {
  const hid = await householdIdOf(userId);
  const sharedIds = await sharedAccountIds(hid);
  const ctx = { userId, sharedIds };
  const own = await query(`SELECT ${SEL} FROM transactions t ${JOINS} WHERE t.user_id = $1 AND ${PAIRABLE_SQL}`, [userId]);
  let partner = { rows: [] };
  if (hid && sharedIds.size) {
    partner = await query(
      `SELECT ${SEL} FROM transactions t ${JOINS}
       WHERE t.user_id <> $2 AND t.is_personal = false AND ${PAIRABLE_SQL}
         AND t.account_id IN (${sharedAccountsSql('$1')})`,
      [hid, userId],
    );
  }
  return { hid, sharedIds, rows: [...own.rows, ...partner.rows].map((r) => mapRow(r, ctx)), ctx };
}

async function applyPairs(pairs, source) {
  for (const p of pairs) {
    await query(
      `UPDATE transactions SET is_transfer = true, transfer_pair_id = $2, transfer_source = $3, needs_review = false
       WHERE id = ANY($1::uuid[])`,
      [[p.debitId, p.creditId], randomUUID(), source],
    );
  }
}

/** Detect and flag confident transfer pairs across the user's rows and the household's shared accounts. */
export async function runTransferDetection(userId) {
  const { rows } = await loadPool(userId);
  const mine = new Set(rows.filter((r) => r.mine).map((r) => r.id));
  const pairs = detectTransferPairs(rows, { edgeOk: sameUserOnly }).filter((p) => mine.has(p.debitId) || mine.has(p.creditId));
  await applyPairs(pairs, 'auto');
  const crossUser = pairs.filter((p) => !(mine.has(p.debitId) && mine.has(p.creditId))).length;
  return { paired: pairs.length, transactionsFlagged: pairs.length * 2, crossUserPaired: crossUser };
}

export async function loadNameHints(userId) {
  const hid = await householdIdOf(userId);
  const names = [];
  const me = await query('SELECT display_name FROM users WHERE id = $1', [userId]);
  if (me.rows[0]) names.push({ label: me.rows[0].display_name, kind: 'self' });
  const accs = await query('SELECT name, institution FROM financial_accounts WHERE user_id = $1', [userId]);
  for (const a of accs.rows) {
    names.push({ label: a.name, kind: 'account' });
    if (a.institution) names.push({ label: `${a.institution} ${a.name}`, kind: 'account' });
  }
  if (hid) {
    const m = await query(
      `SELECT u.display_name FROM household_members hm JOIN users u ON u.id = hm.user_id
       WHERE hm.household_id = $1 AND hm.user_id <> $2`,
      [hid, userId],
    );
    for (const r of m.rows) names.push({ label: r.display_name, kind: 'member' });
  }
  return names;
}

export async function getTransferSuggestions(userId) {
  const { rows } = await loadPool(userId);
  const byId = new Map(rows.map((r) => [r.id, r]));
  const names = await loadNameHints(userId);
  const { pairs, singles } = suggestTransfers(rows, { names, mineOnly: (r) => r.mine });
  const view = (r) => ({
    id: r.id, accountId: r.accountId, accountName: r.accountName, bookedAt: r.bookedAt, amount: r.amount,
    direction: r.direction, payee: r.payee, mine: r.mine, ownerName: r.mine ? null : r.ownerName,
  });
  return {
    pairs: pairs.map((s) => ({
      kind: 'pair', days: s.days, reason: s.reason,
      crossUser: !(byId.get(s.debitId).mine && byId.get(s.creditId).mine),
      debit: view(byId.get(s.debitId)), credit: view(byId.get(s.creditId)),
    })),
    singles: singles.map((s) => ({
      kind: 'single', reason: s.reason, hint: s.hint ?? null, transaction: view(byId.get(s.txnId)),
    })),
  };
}

export async function acceptSuggestions(userId) {
  const { rows } = await loadPool(userId);
  const { pairs } = suggestTransfers(rows, { mineOnly: (r) => r.mine });
  const ok = acceptableSuggestions(pairs);
  await applyPairs(ok, 'manual');
  return { paired: ok.length, skippedAmbiguous: pairs.length - ok.length };
}

/** Rows visible to the user for manual linking: own rows, or other members' rows in shared accounts. */
async function loadVisible(userId, ids) {
  const hid = await householdIdOf(userId);
  const sharedIds = await sharedAccountIds(hid);
  const res = await query(`SELECT ${SEL} FROM transactions t ${JOINS} WHERE t.id = ANY($1::uuid[])`, [ids]);
  const ctx = { userId, sharedIds };
  return res.rows
    .map((r) => mapRow(r, ctx))
    .filter((r) => r.mine || (r.shared && res.rows.find((x) => x.id === r.id).is_personal !== true));
}

/** Release every row of the given pairs (both sides, whoever owns them). */
async function unpairPartners(rows) {
  const pairIds = rows.map((r) => r.transferPairId).filter(Boolean);
  if (!pairIds.length) return;
  await query(
    `UPDATE transactions SET is_transfer = false, transfer_pair_id = NULL, transfer_source = 'manual'
     WHERE transfer_pair_id = ANY($1::uuid[])`,
    [pairIds],
  );
}

/**
 * Pair two specific rows. At least one must be the user's; the other may be the user's or sit in a
 * household-shared account (then the user's own account must be shared too).
 */
export async function pairTransactions(userId, idA, idB) {
  if (idA === idB) throw httpError(400, 'Pick two different transactions');
  const rows = await loadVisible(userId, [idA, idB]);
  if (rows.length !== 2) throw httpError(404, 'Transaction not found');
  const [a, b] = rows;
  if (!a.mine && !b.mine) throw httpError(404, 'Transaction not found');
  if (a.accountId === b.accountId) throw httpError(400, 'Transfers must be between two different accounts');
  if (a.direction === b.direction) throw httpError(400, 'One row must be a debit and the other a credit');
  if (cents(a.amount) !== cents(b.amount)) throw httpError(400, 'Amounts must match');
  if (!crossUserOk(a, b)) {
    throw httpError(403, 'Both accounts must be shared with the household to link across members');
  }
  for (const r of [a, b]) {
    if (!r.mine && r.transferPairId) throw httpError(409, 'That transaction is already linked to another transfer');
  }
  await unpairPartners(rows.filter((r) => r.mine));
  const debit = a.direction === 'debit' ? a : b;
  const credit = a.direction === 'debit' ? b : a;
  await applyPairs([{ debitId: debit.id, creditId: credit.id }], 'manual');
}

/** Manual flag. true: single-sided transfer; false: release it and its partner, and stop auto-detection from re-pairing. */
export async function setTransferFlag(userId, id, isTransfer) {
  const res = await query(`SELECT ${COLS} FROM transactions t WHERE t.user_id = $1 AND t.id = $2`, [userId, id]);
  if (!res.rows.length) throw httpError(404, 'Not found');
  await unpairPartners([mapRow(res.rows[0])]);
  await query(
    `UPDATE transactions SET is_transfer = $3, transfer_pair_id = NULL, transfer_source = 'manual'
     WHERE user_id = $1 AND id = $2`,
    [userId, id, isTransfer],
  );
}

/** Opposite-direction, same-amount rows within +-7 days, not already linked, in own or household-shared accounts. */
export async function linkCandidates(userId, id) {
  const base = await query(`SELECT ${SEL} FROM transactions t ${JOINS} WHERE t.user_id = $1 AND t.id = $2`, [userId, id]);
  if (!base.rows.length) throw httpError(404, 'Not found');
  const hid = await householdIdOf(userId);
  const sharedIds = await sharedAccountIds(hid);
  const me = mapRow(base.rows[0], { userId, sharedIds });
  const params = [userId, me.direction === 'debit' ? 'credit' : 'debit', me.amount, me.bookedAt, me.accountId, id];
  let scope = 't.user_id = $1';
  if (hid && me.shared) {
    params.push(hid);
    scope = `(t.user_id = $1 OR (t.is_personal = false AND t.account_id IN (${sharedAccountsSql('$7')})))`;
  }
  const res = await query(
    `SELECT ${SEL} FROM transactions t ${JOINS}
     WHERE ${scope} AND t.direction = $2 AND t.amount = $3 AND t.account_id <> $5 AND t.id <> $6
       AND t.transfer_pair_id IS NULL
       AND abs(t.booked_at - $4::date) <= 7
     ORDER BY abs(t.booked_at - $4::date), t.booked_at`,
    params,
  );
  return res.rows.map((r) => {
    const c = mapRow(r, { userId, sharedIds });
    return {
      id: c.id, accountId: c.accountId, accountName: c.accountName, bookedAt: c.bookedAt, amount: c.amount,
      direction: c.direction, payee: c.payee, mine: c.mine, ownerName: c.mine ? null : c.ownerName,
      days: daysBetween(c.bookedAt, me.bookedAt),
    };
  });
}

/**
 * Review-by-merchant: flag (optional) and auto-pair the rows of one merchant group.
 * @param {{merchantKey:string,direction:'debit'|'credit',markAll:boolean}} opts
 */
export async function pairMerchantGroup(userId, { merchantKey, direction, markAll }) {
  const sel = await query(
    `SELECT t.id, t.is_transfer, t.transfer_pair_id, t.transfer_source FROM transactions t
     WHERE t.user_id = $1 AND t.direction = $3 AND (t.needs_review = true OR t.category_id IS NULL)
       AND COALESCE(NULLIF(t.merchant_key, ''), '') = $2 AND t.transfer_pair_id IS NULL`,
    [userId, merchantKey, direction],
  );
  const eligible = sel.rows.filter((r) => markAll ? true : isPairable({
    isTransfer: r.is_transfer, transferPairId: r.transfer_pair_id, transferSource: r.transfer_source,
  })).map((r) => r.id);
  if (markAll && eligible.length) {
    await query(
      `UPDATE transactions SET is_transfer = true, transfer_source = 'manual', needs_review = false
       WHERE user_id = $1 AND id = ANY($2::uuid[])`,
      [userId, eligible],
    );
  }
  const { rows } = await loadPool(userId);
  const group = new Set(eligible);
  const pairs = detectTransferPairs(rows, { edgeOk: sameUserOnly }).filter((p) => group.has(p.debitId) || group.has(p.creditId));
  await applyPairs(pairs, 'manual');
  const linked = pairs.filter((p) => group.has(p.debitId)).length + pairs.filter((p) => group.has(p.creditId)).length;
  return { total: sel.rows.length, marked: markAll ? eligible.length : 0, linked, pairs: pairs.length };
}
