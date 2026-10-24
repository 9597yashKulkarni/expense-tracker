/** Default expense/income categories for new users (India-oriented). */
export const SYSTEM_CATEGORIES = [
  { slug: 'food-dining', name: 'Food & Dining', kind: 'expense', icon: '🍽️' },
  { slug: 'groceries', name: 'Groceries', kind: 'expense', icon: '🛒' },
  { slug: 'transport', name: 'Transport', kind: 'expense', icon: '🚗' },
  { slug: 'rent', name: 'Rent & Housing', kind: 'expense', icon: '🏠' },
  { slug: 'utilities', name: 'Utilities', kind: 'expense', icon: '💡' },
  { slug: 'shopping', name: 'Shopping', kind: 'expense', icon: '🛍️' },
  { slug: 'health', name: 'Health', kind: 'expense', icon: '🏥' },
  { slug: 'entertainment', name: 'Entertainment', kind: 'expense', icon: '🎬' },
  { slug: 'education', name: 'Education', kind: 'expense', icon: '📚' },
  { slug: 'fees', name: 'Fees & Charges', kind: 'expense', icon: '🏦' },
  { slug: 'transfer', name: 'Transfer', kind: 'expense', icon: '↔️' },
  { slug: 'investment-out', name: 'Investments (outflow)', kind: 'expense', icon: '📈' },
  { slug: 'other', name: 'Other', kind: 'expense', icon: '📦' },
  { slug: 'subscriptions', name: 'Subscriptions', kind: 'expense', icon: '🔁' },
  { slug: 'insurance', name: 'Insurance', kind: 'expense', icon: '🛡️' },
  { slug: 'travel', name: 'Travel & Stays', kind: 'expense', icon: '✈️' },
  { slug: 'fuel', name: 'Fuel', kind: 'expense', icon: '⛽' },
  { slug: 'personal-care', name: 'Personal care', kind: 'expense', icon: '💇' },
  { slug: 'fitness', name: 'Fitness & Sports', kind: 'expense', icon: '🏋️' },
  { slug: 'gifts-donations', name: 'Gifts & Donations', kind: 'expense', icon: '🎁' },
  { slug: 'kids-family', name: 'Kids & Family', kind: 'expense', icon: '🧸' },
  { slug: 'emi-loans', name: 'EMI & Loans', kind: 'expense', icon: '🏧' },
  { slug: 'credit-card-payment', name: 'Credit card bill', kind: 'expense', icon: '💳' },
  { slug: 'taxes', name: 'Taxes', kind: 'expense', icon: '🧾' },
  { slug: 'home-maintenance', name: 'Home & Maintenance', kind: 'expense', icon: '🔧' },
  { slug: 'pets', name: 'Pets', kind: 'expense', icon: '🐾' },
  { slug: 'cash-withdrawal', name: 'Cash withdrawal', kind: 'expense', icon: '💸' },
  { slug: 'salary', name: 'Salary', kind: 'income', icon: '💰' },
  { slug: 'interest', name: 'Interest', kind: 'income', icon: '🏦' },
  { slug: 'refunds-cashback', name: 'Refunds & Cashback', kind: 'income', icon: '↩️' },
  { slug: 'investment-returns', name: 'Investment returns', kind: 'income', icon: '📈' },
  { slug: 'rental-income', name: 'Rental income', kind: 'income', icon: '🏘️' },
  { slug: 'reimbursements', name: 'Reimbursements', kind: 'income', icon: '🧾' },
  { slug: 'other-income', name: 'Other income', kind: 'income', icon: '💵' },
];

export const SYSTEM_SLUG_KIND = new Map(SYSTEM_CATEGORIES.map((c) => [c.slug, c.kind]));

export async function seedCategoriesForUser(queryFn, userId) {
  for (const cat of SYSTEM_CATEGORIES) {
    await queryFn(
      `INSERT INTO categories (user_id, slug, name, kind, icon, is_system)
       VALUES ($1, $2, $3, $4, $5, true)
       ON CONFLICT DO NOTHING`,
      [userId, cat.slug, cat.name, cat.kind, cat.icon],
    );
  }
}

/** Cheap guard so existing users pick up newly added defaults; seeding itself is idempotent. */
export async function ensureSystemCategories(queryFn, userId) {
  const have = await queryFn(
    'SELECT COUNT(*)::int AS n FROM categories WHERE user_id = $1 AND slug = ANY($2::text[])',
    [userId, SYSTEM_CATEGORIES.map((c) => c.slug)],
  );
  if (have.rows[0].n >= SYSTEM_CATEGORIES.length) return false;
  await seedCategoriesForUser(queryFn, userId);
  return true;
}
