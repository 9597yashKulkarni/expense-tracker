-- Parser provenance for statement/email rows so a row can be re-derived from its stored raw_text.
-- Nothing is backfilled: rows imported before this migration have NULLs and are re-checked heuristically.
-- Run as the table owner: psql -d expense_tracker -f apps/api/db/007_parser_metadata.sql
ALTER TABLE transactions
  ADD COLUMN IF NOT EXISTS parser_bank TEXT,
  ADD COLUMN IF NOT EXISTS parser_version INT,
  ADD COLUMN IF NOT EXISTS prev_balance NUMERIC(16, 2);

CREATE INDEX IF NOT EXISTS idx_transactions_reparse
  ON transactions (user_id, account_id, booked_at)
  WHERE source IN ('statement', 'email');

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO expense;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO expense;
GRANT USAGE ON SCHEMA public TO expense;
