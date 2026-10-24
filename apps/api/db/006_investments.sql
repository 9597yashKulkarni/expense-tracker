-- 006: investments hub (CAS / broker import, AMFI price refresh).
-- Run as the table owner:  psql -d expense_tracker -f apps/api/db/006_investments.sql
-- Idempotent and additive: old holdings rows stay valid (all new columns are nullable
-- or defaulted).

ALTER TABLE holdings ADD COLUMN IF NOT EXISTS holding_type TEXT;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS isin TEXT;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS cost_value_inr NUMERIC(18, 2);
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS amc_or_broker TEXT;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS folio_or_client_id TEXT;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS price_source TEXT;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS price_as_of DATE;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'manual';
-- Stable identity of an imported row, so re-importing the same statement updates it.
--   mutual fund: '<isin>|<folio>'   (or 'name:<normalised name>|<folio>' without ISIN)
--   other:       '<isin>'           (or 'sym:<symbol>' / 'name:<normalised name>')
-- NULL for manual rows, which therefore never collide with imports.
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS import_key TEXT;
ALTER TABLE holdings ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'holdings_holding_type_check') THEN
    ALTER TABLE holdings ADD CONSTRAINT holdings_holding_type_check
      CHECK (holding_type IS NULL OR holding_type IN ('mutual_fund', 'stock', 'etf', 'bond', 'other'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'holdings_price_source_check') THEN
    ALTER TABLE holdings ADD CONSTRAINT holdings_price_source_check
      CHECK (price_source IS NULL OR price_source IN ('manual', 'amfi', 'import'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'holdings_source_check') THEN
    ALTER TABLE holdings ADD CONSTRAINT holdings_source_check
      CHECK (source IN ('manual', 'cas', 'broker'));
  END IF;
END $$;

-- Existing manual rows that already carry a price are manually priced.
UPDATE holdings
   SET price_source = 'manual', price_as_of = COALESCE(price_as_of, as_of_date)
 WHERE price_source IS NULL AND unit_price_inr IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS holdings_import_key_uidx
  ON holdings (user_id, account_id, import_key)
  WHERE import_key IS NOT NULL;

CREATE INDEX IF NOT EXISTS holdings_user_type_idx ON holdings (user_id, holding_type);

CREATE TABLE IF NOT EXISTS price_refresh_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  source TEXT NOT NULL DEFAULT 'amfi',
  status TEXT NOT NULL DEFAULT 'ok' CHECK (status IN ('ok', 'error')),
  nav_as_of DATE,
  updated_count INT NOT NULL DEFAULT 0,
  not_found_count INT NOT NULL DEFAULT 0,
  message TEXT,
  refreshed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS price_refresh_log_user_idx
  ON price_refresh_log (user_id, refreshed_at DESC);

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO expense;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO expense;
GRANT USAGE ON SCHEMA public TO expense;
