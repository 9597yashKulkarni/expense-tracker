-- Categorisation v2: stable merchant key per transaction (history lookups, "apply to similar", review groups).
-- Backfill with: node apps/api/scripts/backfill-merchant-keys.mjs  (rows with NULL are processed; '' = no usable key)
-- Run as the table owner: psql -d expense_tracker -f apps/api/db/008_categorisation.sql
ALTER TABLE transactions ADD COLUMN IF NOT EXISTS merchant_key TEXT;

CREATE INDEX IF NOT EXISTS idx_transactions_merchant_key
  ON transactions (user_id, merchant_key);

CREATE UNIQUE INDEX IF NOT EXISTS idx_categories_user_kind_lname
  ON categories (user_id, kind, lower(name));

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO expense;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO expense;
GRANT USAGE ON SCHEMA public TO expense;
