ALTER TABLE users
  ADD COLUMN IF NOT EXISTS inbound_email_token TEXT UNIQUE,
  ADD COLUMN IF NOT EXISTS email_default_account_id UUID REFERENCES financial_accounts(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS email_ingest_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  from_address TEXT,
  subject TEXT,
  body_preview TEXT,
  parsed_count INT NOT NULL DEFAULT 0,
  inserted_count INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_email_ingest_user ON email_ingest_log(user_id, created_at DESC);
