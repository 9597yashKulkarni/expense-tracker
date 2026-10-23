import { query } from '../db.js';
import { resolveCategoryByHeuristic } from './categoryHeuristics.js';

async function resolveFromRules(userId, fields) {
  const rules = await query(
    `SELECT category_id, match_type, match_value
     FROM category_rules
     WHERE user_id = $1
     ORDER BY priority DESC, created_at ASC`,
    [userId],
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
  const fromRules = await resolveFromRules(userId, fields);
  if (fromRules) return fromRules;
  return resolveCategoryByHeuristic(userId, fields, direction);
}
