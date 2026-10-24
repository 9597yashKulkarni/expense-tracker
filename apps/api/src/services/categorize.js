import { query } from '../db.js';
import { ensureSystemCategories } from '../defaultCategories.js';
import { matchHeuristicSlug } from './categoryHeuristics.js';
import { isUsableMerchantKey, merchantKey } from './merchant.js';

export function categoryKindForDirection(direction) {
  return direction === 'credit' ? 'income' : 'expense';
}

export const HISTORY_MIN_SHARE = 0.6;

/**
 * Pure: pick the category a merchant has usually been filed under.
 * @param {Array<{ categoryId: string, n: number, last: string|null }>} rows history for one merchant key + kind
 * @returns {{ categoryId: string, share: number }|null} most frequent category if it holds >= 60% of the samples
 *   (ties: most recently used).
 */
export function pickFromHistory(rows, minShare = HISTORY_MIN_SHARE) {
  const total = rows.reduce((s, r) => s + r.n, 0);
  if (!total) return null;
  const sorted = [...rows].sort(
    (a, b) => b.n - a.n || String(b.last ?? '').localeCompare(String(a.last ?? '')),
  );
  const top = sorted[0];
  const share = top.n / total;
  return share >= minShare ? { categoryId: top.categoryId, share } : null;
}

/**
 * Per-call (or per-batch) cache: rules, category ids by slug, and merchant history.
 * `bulk: true` loads the whole history once (imports); otherwise history is read per merchant key.
 */
export function createCategorizeContext(userId, { bulk = false } = {}) {
  return {
    userId,
    bulk,
    rules: new Map(),
    slugIds: null,
    history: bulk ? null : new Map(),
    historyLoaded: false,
  };
}

async function loadRules(ctx, kind) {
  if (ctx.rules.has(kind)) return ctx.rules.get(kind);
  const res = await query(
    `SELECT r.category_id, r.match_type, r.match_value
     FROM category_rules r
     JOIN categories c ON c.id = r.category_id AND c.user_id = r.user_id
     WHERE r.user_id = $1 AND c.kind = $2
     ORDER BY r.priority DESC, r.created_at ASC`,
    [ctx.userId, kind],
  );
  const rules = res.rows
    .map((r) => ({ categoryId: r.category_id, type: r.match_type, needle: String(r.match_value).toLowerCase() }))
    .filter((r) => r.needle);
  ctx.rules.set(kind, rules);
  return rules;
}

async function loadSlugIds(ctx) {
  if (ctx.slugIds) return ctx.slugIds;
  await ensureSystemCategories(query, ctx.userId);
  const res = await query('SELECT id, slug, kind FROM categories WHERE user_id = $1', [ctx.userId]);
  ctx.slugIds = new Map(res.rows.map((c) => [`${c.kind}:${c.slug}`, c.id]));
  return ctx.slugIds;
}

async function historyRows(ctx, key, kind) {
  if (ctx.bulk && !ctx.historyLoaded) {
    const res = await query(
      `SELECT t.merchant_key, c.kind, t.category_id, COUNT(*)::int AS n, MAX(t.booked_at)::text AS last
       FROM transactions t JOIN categories c ON c.id = t.category_id
       WHERE t.user_id = $1 AND t.category_id IS NOT NULL AND t.needs_review = false
         AND t.merchant_key IS NOT NULL AND t.merchant_key <> ''
       GROUP BY t.merchant_key, c.kind, t.category_id`,
      [ctx.userId],
    );
    ctx.history = new Map();
    for (const r of res.rows) {
      const k = `${r.merchant_key}|${r.kind}`;
      if (!ctx.history.has(k)) ctx.history.set(k, []);
      ctx.history.get(k).push({ categoryId: r.category_id, n: r.n, last: r.last });
    }
    ctx.historyLoaded = true;
  }
  const mapKey = `${key}|${kind}`;
  if (ctx.history.has(mapKey)) return ctx.history.get(mapKey);
  if (ctx.bulk) return [];
  const res = await query(
    `SELECT t.category_id, COUNT(*)::int AS n, MAX(t.booked_at)::text AS last
     FROM transactions t JOIN categories c ON c.id = t.category_id
     WHERE t.user_id = $1 AND t.merchant_key = $2 AND c.kind = $3 AND t.needs_review = false
     GROUP BY t.category_id`,
    [ctx.userId, key, kind],
  );
  const rows = res.rows.map((r) => ({ categoryId: r.category_id, n: r.n, last: r.last }));
  ctx.history.set(mapKey, rows);
  return rows;
}

/** Keep the batch cache in step with rows inserted during an import. */
export function noteCategorised(ctx, key, direction, categoryId, bookedAt) {
  if (!ctx || !categoryId || !isUsableMerchantKey(key)) return;
  if (!ctx.history) ctx.history = new Map();
  const mapKey = `${key}|${categoryKindForDirection(direction)}`;
  const rows = ctx.history.get(mapKey) ?? [];
  const hit = rows.find((r) => r.categoryId === categoryId);
  if (hit) {
    hit.n += 1;
    if (!hit.last || String(bookedAt) > hit.last) hit.last = String(bookedAt);
  } else {
    rows.push({ categoryId, n: 1, last: bookedAt ? String(bookedAt) : null });
  }
  ctx.history.set(mapKey, rows);
}

/**
 * Order: user rules -> history for the same merchant -> built-in heuristics -> none.
 * @returns {Promise<{ categoryId: string|null, source: 'rule'|'history'|'heuristic'|null, merchantKey: string }>}
 */
export async function resolveCategoryDetailed(userId, fields, direction = 'debit', ctx = null) {
  const c = ctx ?? createCategorizeContext(userId);
  const kind = categoryKindForDirection(direction);
  const key = fields.merchantKey ?? merchantKey(fields.payee, fields.rawText);

  const rules = await loadRules(c, kind);
  const payee = (fields.payee || '').toLowerCase();
  const note = (fields.note || '').toLowerCase();
  const raw = (fields.rawText || '').toLowerCase();
  for (const rule of rules) {
    if (rule.type === 'payee_contains' && payee.includes(rule.needle)) return { categoryId: rule.categoryId, source: 'rule', merchantKey: key };
    if (rule.type === 'note_contains' && note.includes(rule.needle)) return { categoryId: rule.categoryId, source: 'rule', merchantKey: key };
    if (rule.type === 'raw_contains' && raw.includes(rule.needle)) return { categoryId: rule.categoryId, source: 'rule', merchantKey: key };
  }

  if (isUsableMerchantKey(key)) {
    const picked = pickFromHistory(await historyRows(c, key, kind));
    if (picked) return { categoryId: picked.categoryId, source: 'history', merchantKey: key };
  }

  const slug = matchHeuristicSlug(fields, direction);
  if (slug) {
    const ids = await loadSlugIds(c);
    const id = ids.get(`${kind}:${slug}`);
    if (id) return { categoryId: id, source: 'heuristic', merchantKey: key };
  }
  return { categoryId: null, source: null, merchantKey: key };
}

/**
 * @param {string} userId
 * @param {{ payee?: string|null, note?: string|null, rawText?: string|null, merchantKey?: string }} fields
 * @param {'debit'|'credit'} [direction]
 * @returns {Promise<string|null>} category_id
 */
export async function resolveCategory(userId, fields, direction = 'debit', ctx = null) {
  return (await resolveCategoryDetailed(userId, fields, direction, ctx)).categoryId;
}
