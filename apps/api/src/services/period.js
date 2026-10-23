const MONTH_RE = /^\d{4}-\d{2}$/;
const YEAR_RE = /^\d{4}$/;

/**
 * Resolve ?period=month|year|all with ?month=YYYY-MM / ?year=YYYY into a half-open date range.
 * `start`/`end` are ISO dates (end exclusive) or null when unbounded ("all time").
 * @param {Record<string, unknown>} q
 * @param {{ defaultKind?: 'month'|'year'|'all'|null }} [opts] kind used when nothing is specified; null = unbounded
 */
export function resolvePeriod(q, { defaultKind = 'month' } = {}) {
  const month = MONTH_RE.test(String(q.month ?? '')) ? String(q.month) : null;
  const year = YEAR_RE.test(String(q.year ?? '')) ? String(q.year) : null;
  let kind = ['month', 'year', 'all'].includes(String(q.period)) ? String(q.period) : null;
  if (!kind) kind = month ? 'month' : year ? 'year' : defaultKind;

  const now = new Date();
  if (kind === 'month') {
    const m = month ?? now.toISOString().slice(0, 7);
    const [y, mo] = m.split('-').map(Number);
    const next = new Date(Date.UTC(y, mo, 1)).toISOString().slice(0, 10);
    return { kind, month: m, year: m.slice(0, 4), start: `${m}-01`, end: next };
  }
  if (kind === 'year') {
    const y = year ?? (month ? month.slice(0, 4) : String(now.getUTCFullYear()));
    return { kind, month: null, year: y, start: `${y}-01-01`, end: `${Number(y) + 1}-01-01` };
  }
  if (kind === 'all') return { kind, month: null, year: null, start: null, end: null };
  return { kind: null, month: null, year: null, start: null, end: null };
}

/** Appends `col >= start AND col < end` to a WHERE clause; returns the new param index. */
export function periodClause(period, column, params) {
  let sql = '';
  if (period.start) {
    params.push(period.start);
    sql += ` AND ${column} >= $${params.length}::date`;
  }
  if (period.end) {
    params.push(period.end);
    sql += ` AND ${column} < $${params.length}::date`;
  }
  return sql;
}
