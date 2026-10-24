import { query } from '../db.js';
import { periodClause } from './period.js';
import { HouseholdError, budgetStatus, buildNetWorth, sharedAccountsSql, householdTransactionsSql, dedupeJointNetWorthRows } from './householdCore.js';

/**
 * Read-only merged views. Every query takes the household id as $1 and restricts transactions /
 * holdings / snapshots to `account_id IN (sharedAccountsSql('$1'))` - the single consent rule.
 */
const SHARED = sharedAccountsSql('$1');
const HH_TXNS = householdTransactionsSql('$1');
const UNCATEGORISED = 'Uncategorised';

const n = (v) => Number(v ?? 0);

export async function householdSummary(householdId, period) {
  const base = [householdId];
  const range = periodClause(period, 't.booked_at', base);

  const totals = await query(
    `SELECT
       COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) AS spent,
       COALESCE(SUM(CASE WHEN t.direction = 'credit' THEN t.amount END), 0) AS received,
       COUNT(*)::int AS txn_count
     FROM (${HH_TXNS}) t
     WHERE t.account_id IN (${SHARED})${range}`,
    base,
  );

  const byCategory = async (direction) => {
    const params = [householdId, direction];
    const r = periodClause(period, 't.booked_at', params);
    const rows = await query(
      `SELECT c.slug, MIN(c.name) AS name, MIN(c.icon) AS icon,
              SUM(t.amount) AS total, COUNT(*)::int AS count
       FROM (${HH_TXNS}) t
       LEFT JOIN categories c ON c.id = t.category_id
       WHERE t.account_id IN (${SHARED}) AND t.direction = $2${r}
       GROUP BY c.slug
       ORDER BY total DESC`,
      params,
    );
    return rows.rows.map((row) => ({
      slug: row.slug,
      categorySlug: row.slug,
      name: row.slug ? row.name : UNCATEGORISED,
      icon: row.slug ? row.icon : '❔',
      total: n(row.total),
      count: row.count,
    }));
  };
  const spendByCategory = await byCategory('debit');
  const incomeByCategory = await byCategory('credit');

  const memberParams = [householdId];
  const memberRange = periodClause(period, 't.booked_at', memberParams);
  const members = await query(
    `SELECT m.user_id, u.display_name, m.role,
            (SELECT COUNT(*)::int FROM financial_accounts a
              WHERE a.id IN (${SHARED}) AND a.user_id = m.user_id) AS shared_accounts,
            COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) AS spent,
            COALESCE(SUM(CASE WHEN t.direction = 'credit' THEN t.amount END), 0) AS received
     FROM household_members m
     JOIN users u ON u.id = m.user_id
     LEFT JOIN (${HH_TXNS}) t ON t.user_id = m.user_id
       AND t.account_id IN (${SHARED})${memberRange}
     WHERE m.household_id = $1
     GROUP BY m.user_id, u.display_name, m.role, m.joined_at
     ORDER BY spent DESC, m.joined_at`,
    memberParams,
  );

  const monthly = await query(
    `SELECT to_char(t.booked_at, 'YYYY-MM') AS month, COUNT(*)::int AS count,
            COALESCE(SUM(CASE WHEN t.direction = 'debit' THEN t.amount END), 0) AS spent,
            COALESCE(SUM(CASE WHEN t.direction = 'credit' THEN t.amount END), 0) AS received
     FROM (${HH_TXNS}) t
     WHERE t.account_id IN (${SHARED})
     GROUP BY 1 ORDER BY month DESC`,
    [householdId],
  );
  const monthRows = monthly.rows.map((r) => ({
    month: r.month,
    count: r.count,
    spent: n(r.spent),
    received: n(r.received),
  }));
  const inPeriod = (m) =>
    period.kind === 'all' || (period.kind === 'year' && m.startsWith(period.year)) || m === period.month;
  const monthlyTrend = period.kind === 'month' ? [] : monthRows.filter((r) => inPeriod(r.month)).reverse();

  const accountCount = await query(`SELECT COUNT(*)::int AS n FROM (${SHARED}) s`, [householdId]);

  const spent = n(totals.rows[0].spent);
  const received = n(totals.rows[0].received);
  return {
    period: period.kind,
    month: period.month,
    year: period.year,
    rangeStart: period.start,
    rangeEnd: period.end,
    spent,
    received,
    net: received - spent,
    transactionCount: totals.rows[0].txn_count,
    sharedAccountCount: accountCount.rows[0].n,
    spendByCategory,
    incomeByCategory,
    members: members.rows.map((r) => ({
      memberId: r.user_id,
      memberName: r.display_name,
      role: r.role,
      sharedAccountCount: r.shared_accounts,
      spent: n(r.spent),
      received: n(r.received),
    })),
    monthlyTrend,
    availableMonths: monthRows.map((r) => ({ month: r.month, count: r.count })),
    availableYears: [...new Set(monthRows.map((r) => r.month.slice(0, 4)))],
  };
}

export async function householdTransactions(householdId, period, { limit, offset, memberId, categoryName, categorySlug }) {
  const params = [householdId];
  let where = `t.account_id IN (${SHARED})`;
  where += periodClause(period, 't.booked_at', params);
  if (memberId) {
    params.push(memberId);
    where += ` AND t.user_id = $${params.length}::uuid`;
  }
  const wanted = categorySlug || categoryName;
  if (wanted) {
    if (wanted.toLowerCase() === UNCATEGORISED.toLowerCase()) {
      where += ' AND t.category_id IS NULL';
    } else {
      params.push(wanted);
      const p = `$${params.length}`;
      where += ` AND (c.slug = ${p} OR lower(c.name) = lower(${p}))`;
    }
  }
  const from = `FROM (${HH_TXNS}) t
     LEFT JOIN categories c ON c.id = t.category_id
     JOIN financial_accounts a ON a.id = t.account_id
     JOIN users u ON u.id = t.user_id`;
  const total = await query(`SELECT COUNT(*)::int AS count ${from} WHERE ${where}`, params);
  params.push(limit, offset);
  const rows = await query(
    `SELECT t.id, to_char(t.booked_at, 'YYYY-MM-DD') AS booked_at, t.amount, t.direction, t.payee, t.note,
            c.slug AS category_slug, c.name AS category_name, c.icon AS category_icon,
            a.name AS account_name, t.user_id AS member_id, u.display_name AS member_name
     ${from}
     WHERE ${where}
     ORDER BY t.booked_at DESC, t.created_at DESC, t.id
     LIMIT $${params.length - 1} OFFSET $${params.length}`,
    params,
  );
  return {
    total: total.rows[0].count,
    items: rows.rows.map((r) => ({
      id: r.id,
      bookedAt: r.booked_at,
      amount: n(r.amount),
      direction: r.direction,
      payee: r.payee,
      note: r.note,
      categorySlug: r.category_slug,
      categoryName: r.category_name,
      categoryIcon: r.category_icon,
      accountName: r.account_name,
      memberId: r.member_id,
      memberName: r.member_name,
    })),
  };
}

export async function householdNetWorth(householdId) {
  const rows = await query(
    `SELECT a.id AS account_id, a.name AS account_name, a.kind, a.purpose, a.user_id, u.display_name,
            COALESCE(h.value, 0) AS holdings_value,
            a.joint_group_id, l.balance_inr AS snapshot_balance, to_char(l.as_of_date, 'YYYY-MM-DD') AS snapshot_date
     FROM financial_accounts a
     JOIN users u ON u.id = a.user_id
     LEFT JOIN (
       SELECT account_id, SUM(COALESCE(quantity * unit_price_inr, 0)) AS value
       FROM holdings WHERE account_id IN (${SHARED}) GROUP BY account_id
     ) h ON h.account_id = a.id
     LEFT JOIN (
       SELECT DISTINCT ON (account_id) account_id, balance_inr, as_of_date
       FROM balance_snapshots WHERE account_id IN (${SHARED})
       ORDER BY account_id, as_of_date DESC
     ) l ON l.account_id = a.id
     WHERE a.id IN (${SHARED})
     ORDER BY u.display_name, a.name`,
    [householdId],
  );
  return buildNetWorth(dedupeJointNetWorthRows(rows.rows));
}

/* ---------- budgets (owner sets limits; spent counts shared accounts only) ---------- */

export async function householdBudgets(householdId, month) {
  const monthStart = `${month}-01`;
  const rows = await query(
    `SELECT b.id, b.category_slug, b.limit_amount,
            COALESCE(cat.name, b.category_slug) AS category_name, cat.icon AS category_icon,
            COALESCE(sp.spent, 0) AS spent
     FROM household_budgets b
     LEFT JOIN LATERAL (
       SELECT MIN(c.name) AS name, MIN(c.icon) AS icon
       FROM categories c
       JOIN household_members hm ON hm.user_id = c.user_id AND hm.household_id = b.household_id
       WHERE c.slug = b.category_slug
     ) cat ON true
     LEFT JOIN LATERAL (
       SELECT SUM(t.amount) AS spent
       FROM (${HH_TXNS}) t
       JOIN categories c ON c.id = t.category_id
       WHERE t.account_id IN (${SHARED}) AND t.direction = 'debit' AND c.slug = b.category_slug
         AND t.booked_at >= b.month_year AND t.booked_at < (b.month_year + interval '1 month')
     ) sp ON true
     WHERE b.household_id = $1 AND b.month_year = $2::date
     ORDER BY category_name`,
    [householdId, monthStart],
  );
  return rows.rows.map((r) => ({
    id: r.id,
    categorySlug: r.category_slug,
    categoryName: r.category_name,
    categoryIcon: r.category_icon,
    month,
    ...budgetStatus(n(r.limit_amount), n(r.spent)),
  }));
}

export async function setHouseholdBudget(householdId, { categorySlug, month, limitAmount }) {
  const cat = await query(
    `SELECT 1 FROM categories c
     JOIN household_members hm ON hm.user_id = c.user_id AND hm.household_id = $1
     WHERE c.slug = $2 AND c.kind = 'expense' LIMIT 1`,
    [householdId, categorySlug],
  );
  if (!cat.rows.length) throw new HouseholdError(400, 'Unknown expense category for this household.');
  await query(
    `INSERT INTO household_budgets (household_id, category_slug, month_year, limit_amount)
     VALUES ($1, $2, $3::date, $4)
     ON CONFLICT (household_id, category_slug, month_year)
     DO UPDATE SET limit_amount = EXCLUDED.limit_amount`,
    [householdId, categorySlug, `${month}-01`, limitAmount],
  );
}

export async function deleteHouseholdBudget(householdId, categorySlug, month) {
  const r = await query(
    `DELETE FROM household_budgets
     WHERE household_id = $1 AND category_slug = $2 AND month_year = $3::date RETURNING id`,
    [householdId, categorySlug, `${month}-01`],
  );
  if (!r.rows.length) throw new HouseholdError(404, 'Budget not found.');
}
