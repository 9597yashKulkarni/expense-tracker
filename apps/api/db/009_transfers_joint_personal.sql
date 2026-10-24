-- Internal transfers, personal (non-household) transactions, joint accounts.

ALTER TABLE transactions
  ADD COLUMN IF NOT EXISTS is_transfer BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS transfer_pair_id UUID,
  ADD COLUMN IF NOT EXISTS transfer_source TEXT CHECK (transfer_source IN ('auto', 'manual')),
  ADD COLUMN IF NOT EXISTS is_personal BOOLEAN NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS idx_transactions_transfer_pair ON transactions(transfer_pair_id) WHERE transfer_pair_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_transactions_user_transfer ON transactions(user_id, is_transfer);

ALTER TABLE financial_accounts
  ADD COLUMN IF NOT EXISTS joint_group_id UUID,
  ADD COLUMN IF NOT EXISTS default_personal BOOLEAN NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS idx_accounts_joint_group ON financial_accounts(joint_group_id) WHERE joint_group_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS personal_merchants (
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  merchant_key TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, merchant_key)
);

GRANT SELECT, INSERT, UPDATE, DELETE ON personal_merchants TO expense;
