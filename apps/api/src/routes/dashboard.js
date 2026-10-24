import { Router } from 'express';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { periodClause, resolvePeriod } from '../services/period.js';
import { latestAccountBalances } from '../services/balances.js';

const UUID_RE = /^[0-9a-f-]{36}$/i;

const router = Router();

router.get('/summary', requireAuth, async (req, res) => {
  const period = resolvePeriod(req.query, { defaultKind: 'month' });
  const accountId = UUID_RE.test(String(req.query.accountId ?? '')) ? String(req.query.accountId) : null;

  const categoryTotals = async (direction, kind) => {
    const params = [req.userId, direction, kind];
    const range = periodClause(period, 't.booked_at', params);
    let acct = '';
    if (accountId) {
      params.push(accountId);
      acct = ` AND t.account_id = $${params.length}`;
    }
    const result = await query(
      `SELECT c.id, c.name, c.icon, COALESCE(SUM(t.amount), 0) AS total
       FROM categories c
       INNER JOIN transactions t ON t.category_id = c.id
         AND t.user_id = c.user_id
         AND t.direction = $2 AND NOT t.is_transfer${range}${acct}
       WHERE c.user_id = $1 AND c.kind = $3
       GROUP BY c.id, c.name, c.icon
       ORDER BY total DESC`,
      params,
    );
    return result;
  };
  const spendByCategory = await categoryTotals('debit', 'expense');
  const incomeByCategory = await categoryTotals('credit', 'income');

  const totalsParams = [req.userId];
  const totalsRange =
    periodClause(period, 'booked_at', totalsParams) + (accountId ? ` AND account_id = $${totalsParams.push(accountId)}` : '');
  const totals = await query(
    `SELECT
       COALESCE(SUM(CASE WHEN direction = 'debit' THEN amount END), 0) AS expenses,
       COALESCE(SUM(CASE WHEN direction = 'credit' THEN amount END), 0) AS income,
       COUNT(*)::int AS txn_count
     FROM transactions
     WHERE user_id = $1 AND NOT is_transfer${totalsRange}`,
    totalsParams,
  );

  const monthly = await query(
    `SELECT to_char(booked_at, 'YYYY-MM') AS month,
            COUNT(*)::int AS count,
            COALESCE(SUM(CASE WHEN direction = 'debit' THEN amount END), 0) AS expenses,
            COALESCE(SUM(CASE WHEN direction = 'credit' THEN amount END), 0) AS income
     FROM transactions WHERE user_id = $1 AND NOT is_transfer${accountId ? ' AND account_id = $2' : ''}
     GROUP BY 1 ORDER BY month DESC`,
    accountId ? [req.userId, accountId] : [req.userId],
  );
  const monthlyRows = monthly.rows.map((r) => ({
    month: r.month,
    count: r.count,
    expenses: Number(r.expenses),
    income: Number(r.income),
  }));
  const availableYears = [...new Set(monthlyRows.map((r) => r.month.slice(0, 4)))];
  const inPeriod = (m) =>
    period.kind === 'all' || (period.kind === 'year' && m.startsWith(period.year)) || m === period.month;
  const monthlyTrend = period.kind === 'month' ? [] : monthlyRows.filter((r) => inPeriod(r.month)).reverse();
  const budgetMonthStart = `${period.month ?? new Date().toISOString().slice(0, 7)}-01`;

  const netWorth = await query(
    `SELECT
       COALESCE((
         SELECT SUM(COALESCE(h.quantity * h.unit_price_inr, 0))
         FROM holdings h WHERE h.user_id = $1
       ), 0) +
       COALESCE((
         SELECT SUM(bs.balance_inr)
         FROM balance_snapshots bs
         JOIN financial_accounts fa ON fa.id = bs.account_id
         INNER JOIN (
           SELECT account_id, MAX(as_of_date) AS md
           FROM balance_snapshots WHERE user_id = $1
           GROUP BY account_id
         ) latest ON latest.account_id = bs.account_id AND latest.md = bs.as_of_date
         WHERE bs.user_id = $1 AND fa.purpose IN ('expense', 'investment')
       ), 0) AS assets,
       COALESCE((
         SELECT SUM(ABS(bs.balance_inr))
         FROM balance_snapshots bs
         JOIN financial_accounts fa ON fa.id = bs.account_id
         INNER JOIN (
           SELECT account_id, MAX(as_of_date) AS md
           FROM balance_snapshots WHERE user_id = $1
           GROUP BY account_id
         ) latest ON latest.account_id = bs.account_id AND latest.md = bs.as_of_date
         WHERE bs.user_id = $1 AND fa.purpose = 'liability'
       ), 0) AS liabilities`,
    [req.userId],
  );

  const reviewCount = await query(
    'SELECT COUNT(*)::int AS count FROM transactions WHERE user_id = $1 AND needs_review = true',
    [req.userId],
  );

  const budgetAlerts = await query(
    `SELECT COUNT(*)::int AS cnt FROM (
       SELECT b.limit_amount,
              COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) AS spent
       FROM budgets b
       LEFT JOIN transactions t ON t.category_id = b.category_id AND t.user_id = b.user_id
         AND NOT t.is_transfer
         AND t.booked_at >= b.month_year
         AND t.booked_at < (b.month_year + interval '1 month')
       WHERE b.user_id = $1 AND b.month_year = $2::date
       GROUP BY b.id, b.limit_amount
       HAVING COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) >= b.limit_amount * 0.8
     ) x`,
    [req.userId, budgetMonthStart],
  );

  const byAccountParams = [req.userId];
  const byAccountRange = periodClause(period, 't.booked_at', byAccountParams);
  const byAccountRes = await query(
    `SELECT a.id, a.name, a.institution, a.purpose,
            COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) AS expense,
            COALESCE(SUM(CASE WHEN t.direction = 'credit' THEN t.amount END), 0) AS income,
            COUNT(t.id)::int AS txn_count
     FROM financial_accounts a
     LEFT JOIN transactions t ON t.account_id = a.id AND t.user_id = a.user_id
       AND NOT t.is_transfer${byAccountRange}
     WHERE a.user_id = $1
     GROUP BY a.id, a.name, a.institution, a.purpose
     HAVING COUNT(t.id) > 0 OR a.purpose = 'expense'
     ORDER BY expense DESC, a.name`,
    byAccountParams,
  );
  const accountBalances = await latestAccountBalances(req.userId);

  res.json({
    accountId,
    byAccount: byAccountRes.rows.map((r) => ({
      accountId: r.id,
      name: r.name,
      bank: r.institution,
      expense: Number(r.expense),
      income: Number(r.income),
      txnCount: r.txn_count,
    })),
    accountBalances: {
      total: accountBalances.total,
      accounts: accountBalances.accounts.map(({ purpose, ...a }) => a),
    },
    period: period.kind,
    month: period.month,
    year: period.year,
    rangeStart: period.start,
    rangeEnd: period.end,
    expenses: Number(totals.rows[0].expenses),
    income: Number(totals.rows[0].income),
    netCashflow: Number(totals.rows[0].income) - Number(totals.rows[0].expenses),
    transactionCount: totals.rows[0].txn_count,
    activeMonths: monthlyRows.slice(0, 12).map((r) => ({ month: r.month, count: r.count })),
    availableMonths: monthlyRows.map((r) => ({ month: r.month, count: r.count })),
    availableYears,
    monthlyTrend,
    spendByCategory: spendByCategory.rows.map((r) => ({
      categoryId: r.id,
      name: r.name,
      icon: r.icon,
      total: Number(r.total),
    })),
    incomeByCategory: incomeByCategory.rows.map((r) => ({
      categoryId: r.id,
      name: r.name,
      icon: r.icon,
      total: Number(r.total),
    })),
    netWorthAssetsInr: Number(netWorth.rows[0].assets),
    netWorthLiabilitiesInr: Number(netWorth.rows[0].liabilities),
    netWorthInr: Number(netWorth.rows[0].assets) - Number(netWorth.rows[0].liabilities),
    reviewQueueCount: reviewCount.rows[0].count,
    budgetAlertsCount: budgetAlerts.rows[0].cnt,
  });
});

export default router;
