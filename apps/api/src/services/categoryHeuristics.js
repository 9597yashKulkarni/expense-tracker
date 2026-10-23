import { query } from '../db.js';

/**
 * Built-in payee keywords → category slug (after user rules miss).
 * Keeps imports out of "needs review" for obvious merchants.
 */
const HEURISTICS = [
  { slug: 'salary', direction: 'credit', keywords: ['amdocs', 'salary', 'payroll'] },
  { slug: 'investment-out', keywords: ['groww', 'nach dr', 'mutual fund', 'zerodha'] },
  { slug: 'food-dining', keywords: ['swiggy', 'zomato', 'hardcastle', 'restaurant', 'cafe', 'chaat', 'kulfi', 'mastani', 'ice cream', 'irctc', 'redbus'] },
  { slug: 'groceries', keywords: ['grocer', 'milk', 'dugdhalay', 'bakery', 'traders', 'collection'] },
  { slug: 'transport', keywords: ['petrol', 'petroleum', 'hsfuels', 'fuel', 'uber', 'ola', 'metro'] },
  { slug: 'health', keywords: ['medico', 'medicine', 'pharma', 'hospital', 'clinic'] },
  { slug: 'utilities', keywords: ['vodafone', 'jio', 'idea', 'airtel', 'electric', 'broadband'] },
  { slug: 'shopping', keywords: ['amazon', 'flipkart', 'reliance retail', 'myntra', 'ajio'] },
  { slug: 'entertainment', keywords: ['netflix', 'spotify', 'bookmyshow', 'pvr'] },
  { slug: 'fees', keywords: ['atm withdrawal', 'card purchase', 'purchase '] },
  { slug: 'transfer', keywords: ['upi/', 'neft ', 'imps ', 'transfer'] },
  { slug: 'rent', keywords: ['rent', 'housing', 'landlord'] },
];

function haystack(fields) {
  return `${fields.payee || ''} ${fields.note || ''} ${fields.rawText || ''}`.toLowerCase();
}

export async function resolveCategoryByHeuristic(userId, fields, direction = 'debit') {
  const hay = haystack(fields);
  if (!hay.trim()) return null;

  for (const rule of HEURISTICS) {
    if (rule.direction && rule.direction !== direction) continue;
    if (!rule.keywords.some((k) => hay.includes(k))) continue;
    const result = await query(
      'SELECT id FROM categories WHERE user_id = $1 AND slug = $2 AND kind = $3',
      [userId, rule.slug, direction === 'credit' ? 'income' : 'expense'],
    );
    if (result.rows[0]?.id) return result.rows[0].id;
  }
  return null;
}
