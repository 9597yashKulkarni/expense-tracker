-- Phase 3: household (invites, budgets, one-household-per-user, consent backstop).
-- Idempotent. Apply as the table owner: psql -d expense_tracker -f apps/api/db/005_household.sql

-- A user belongs to at most ONE household (MVP).
CREATE UNIQUE INDEX IF NOT EXISTS uq_household_members_user ON household_members(user_id);
CREATE INDEX IF NOT EXISTS idx_household_members_household ON household_members(household_id);

-- Single-use invite codes (7 days). `code` is stored upper-case without separators.
CREATE TABLE IF NOT EXISTS household_invites (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  code TEXT NOT NULL UNIQUE,
  created_by UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  invitee_email TEXT,
  expires_at TIMESTAMPTZ NOT NULL,
  used_by UUID REFERENCES users(id) ON DELETE SET NULL,
  used_at TIMESTAMPTZ,
  revoked BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_household_invites_household ON household_invites(household_id, created_at DESC);

-- Optional shared budgets keyed by category slug (categories are per-user rows with the same slugs).
CREATE TABLE IF NOT EXISTS household_budgets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id UUID NOT NULL REFERENCES households(id) ON DELETE CASCADE,
  category_slug TEXT NOT NULL,
  month_year DATE NOT NULL,
  limit_amount NUMERIC(14, 2) NOT NULL CHECK (limit_amount > 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (household_id, category_slug, month_year)
);

-- Consent backstop: whenever a membership row disappears (leave, removal, household delete,
-- user delete) that user's accounts stop being shared, regardless of which code path did it.
CREATE OR REPLACE FUNCTION household_clear_sharing() RETURNS trigger AS $$
BEGIN
  UPDATE financial_accounts
     SET share_with_household = false, household_id = NULL
   WHERE user_id = OLD.user_id
     AND (share_with_household = true OR household_id IS NOT NULL);
  RETURN OLD;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_household_members_clear_sharing ON household_members;
CREATE TRIGGER trg_household_members_clear_sharing
  AFTER DELETE ON household_members
  FOR EACH ROW EXECUTE FUNCTION household_clear_sharing();

GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO expense;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO expense;
GRANT USAGE ON SCHEMA public TO expense;
