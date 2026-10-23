-- Phase 0 completion + Phase 1 start: rules, review queue, statement import watermark

ALTER TABLE transactions
  ADD COLUMN IF NOT EXISTS needs_review BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE financial_accounts
  ADD COLUMN IF NOT EXISTS last_import_fingerprint TEXT;

CREATE TABLE IF NOT EXISTS category_rules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  match_type TEXT NOT NULL CHECK (match_type IN ('payee_contains', 'note_contains', 'raw_contains')),
  match_value TEXT NOT NULL,
  category_id UUID NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
  priority INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_category_rules_user ON category_rules(user_id, priority DESC);
