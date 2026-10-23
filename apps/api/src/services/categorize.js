import { query } from '../db.js';
import { resolveCategoryByHeuristic } from './categoryHeuristics.js';

export function categoryKindForDirection(direction) {
  return direction === 'credit' ? 'income' : 'expense';
}

async function resolveFromRules(userId, fields, direction) {
  const rules = await query(
    `SELECT r.category_id, r.match_type, r.match_value
     FROM category_rules r
     JOIN categories c ON c.id = r.category_id AND c.user_id = r.user_id
     WHERE r.user_id = $1 AND c.kind = $2
     ORDER BY r.priority DESC, r.created_at ASC`,
    [userId, categoryKindForDirection(direction)],
  );
  const payee = (fields.payee || '').toLowerCase();
  const note = (fields.note || '').toLowerCase();
  const raw = (fields.rawText || '').toLowerCase();

  for (const rule of rules.rows) {
    const needle = String(rule.match_value).toLowerCase();
    if (!needle) continue;
    if (rule.match_type === 'payee_contains' && payee.includes(needle)) return rule.category_id;
    if (rule.match_type === 'note_contains' && note.includes(needle)) return rule.category_id;
    if (rule.match_type === 'raw_contains' && raw.includes(needle)) return rule.category_id;
  }
  return null;
}

/**
 * @param {string} userId
 * @param {{ payee?: string|null, note?: string|null, rawText?: string|null }} fields
 * @param {'debit'|'credit'} [direction]
 * @returns {Promise<string|null>} category_id
 */
export async function resolveCategory(userId, fields, direction = 'debit') {
  const fromRules = await resolveFromRules(userId, fields, direction);
  if (fromRules) return fromRules;
  return resolveCategoryByHeuristic(userId, fields, direction);
}
