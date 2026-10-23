import { Router } from 'express';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';

const router = Router();

router.get('/summary', requireAuth, async (req, res) => {
  const month =
    req.query.month && /^\d{4}-\d{2}$/.test(String(req.query.month))
      ? String(req.query.month)
      : new Date().toISOString().slice(0, 7);
  const monthStart = `${month}-01`;

  const spendByCategory = await query(
    `SELECT c.id, c.name, c.icon, COALESCE(SUM(t.amount), 0) AS total
     FROM categories c
     INNER JOIN transactions t ON t.category_id = c.id
       AND t.user_id = c.user_id
       AND t.direction = 'debit'
       AND t.booked_at >= $2::date
       AND t.booked_at < ($2::date + interval '1 month')
     WHERE c.user_id = $1 AND c.kind = 'expense'
     GROUP BY c.id, c.name, c.icon
     ORDER BY total DESC`,
    [req.userId, monthStart],
  );

  const incomeByCategory = await query(
    `SELECT c.id, c.name, c.icon, COALESCE(SUM(t.amount), 0) AS total
     FROM categories c
     INNER JOIN transactions t ON t.category_id = c.id
       AND t.user_id = c.user_id
       AND t.direction = 'credit'
       AND t.booked_at >= $2::date
       AND t.booked_at < ($2::date + interval '1 month')
     WHERE c.user_id = $1 AND c.kind = 'income'
     GROUP BY c.id, c.name, c.icon
     ORDER BY total DESC`,
    [req.userId, monthStart],
  );

  const monthTxnCount = await query(
    `SELECT COUNT(*)::int AS count FROM transactions
     WHERE user_id = $1
       AND booked_at >= $2::date
       AND booked_at < ($2::date + interval '1 month')`,
    [req.userId, monthStart],
  );

  const activeMonths = await query(
    `SELECT to_char(booked_at, 'YYYY-MM') AS month, COUNT(*)::int AS count
     FROM transactions WHERE user_id = $1
     GROUP BY 1 ORDER BY month DESC LIMIT 12`,
    [req.userId],
  );

  const totals = await query(
    `SELECT
       COALESCE(SUM(CASE WHEN direction = 'debit' THEN amount END), 0) AS expenses,
       COALESCE(SUM(CASE WHEN direction = 'credit' THEN amount END), 0) AS income
     FROM transactions
     WHERE user_id = $1
       AND booked_at >= $2::date
       AND booked_at < ($2::date + interval '1 month')`,
    [req.userId, monthStart],
  );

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
         AND t.booked_at >= b.month_year
         AND t.booked_at < (b.month_year + interval '1 month')
       WHERE b.user_id = $1 AND b.month_year = $2::date
       GROUP BY b.id, b.limit_amount
       HAVING COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) >= b.limit_amount * 0.8
     ) x`,
    [req.userId, monthStart],
  );

  res.json({
    month,
    expenses: Number(totals.rows[0].expenses),
    income: Number(totals.rows[0].income),
    netCashflow: Number(totals.rows[0].income) - Number(totals.rows[0].expenses),
    transactionCount: monthTxnCount.rows[0].count,
    activeMonths: activeMonths.rows.map((r) => ({
      month: r.month,
      count: r.count,
    })),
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
