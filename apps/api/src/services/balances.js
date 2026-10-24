import { query } from '../db.js';

/**
 * Closing balance from imported rows: the balance printed on the row with the latest booking date
 * (last in file order on ties). Returns null when no row carries a balance.
 */
export function closingBalanceFromRows(rows) {
  let best = null;
  rows.forEach((row, i) => {
    if (row.balance == null || !Number.isFinite(Number(row.balance))) return;
    if (!best || row.bookedAt >= best.bookedAt) best = { bookedAt: row.bookedAt, balance: Number(row.balance), i };
  });
  return best ? { asOf: best.bookedAt, balance: best.balance } : null;
}

/** Import snapshots never overwrite a balance the user typed in for the same day. */
export async function recordImportBalance(userId, accountId, asOf, balance) {
  await query(
    `INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr, source)
     VALUES ($1, $2, $3, $4, 'import')
     ON CONFLICT (account_id, as_of_date) DO UPDATE
       SET balance_inr = EXCLUDED.balance_inr, source = 'import'
       WHERE balance_snapshots.source = 'import'`,
    [userId, accountId, asOf, balance],
  );
}

export async function recordManualBalance(userId, accountId, asOf, balance) {
  await query(
    `INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr, source)
     VALUES ($1, $2, $3, $4, 'manual')
     ON CONFLICT (account_id, as_of_date) DO UPDATE
       SET balance_inr = EXCLUDED.balance_inr, source = 'manual'`,
    [userId, accountId, asOf, balance],
  );
}

export async function listBalances(userId, accountId) {
  const res = await query(
    `SELECT to_char(as_of_date, 'YYYY-MM-DD') AS as_of, balance_inr, source
     FROM balance_snapshots WHERE user_id = $1 AND account_id = $2
     ORDER BY as_of_date DESC`,
    [userId, accountId],
  );
  return res.rows.map((r) => ({ asOf: r.as_of, balance: Number(r.balance_inr), source: r.source }));
}

/** Latest balance per account (bank/expense accounts always listed so "Add balance" is possible). */
export async function latestAccountBalances(userId) {
  const res = await query(
    `SELECT a.id, a.name, a.institution, a.purpose, s.balance_inr, s.source,
            to_char(s.as_of_date, 'YYYY-MM-DD') AS as_of
     FROM financial_accounts a
     LEFT JOIN LATERAL (
       SELECT balance_inr, source, as_of_date FROM balance_snapshots
       WHERE account_id = a.id ORDER BY as_of_date DESC LIMIT 1
     ) s ON true
     WHERE a.user_id = $1 AND (a.purpose = 'expense' OR s.as_of_date IS NOT NULL)
     ORDER BY a.purpose, a.name`,
    [userId],
  );
  const accounts = res.rows.map((r) => ({
    accountId: r.id,
    name: r.name,
    bank: r.institution,
    purpose: r.purpose,
    balance: r.balance_inr == null ? null : Number(r.balance_inr),
    asOf: r.as_of,
    source: r.source,
  }));
  const total = accounts
    .filter((a) => a.balance != null && a.purpose !== 'liability')
    .reduce((s, a) => s + a.balance, 0);
  return { accounts, total };
}
