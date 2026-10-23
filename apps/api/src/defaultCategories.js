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
  { slug: 'salary', name: 'Salary', kind: 'income', icon: '💰' },
  { slug: 'other-income', name: 'Other income', kind: 'income', icon: '💵' },
];

export async function seedCategoriesForUser(queryFn, userId) {
  for (const cat of SYSTEM_CATEGORIES) {
    await queryFn(
      `INSERT INTO categories (user_id, slug, name, kind, icon, is_system)
       VALUES ($1, $2, $3, $4, $5, true)
       ON CONFLICT (user_id, slug) DO NOTHING`,
      [userId, cat.slug, cat.name, cat.kind, cat.icon],
    );
  }
}
