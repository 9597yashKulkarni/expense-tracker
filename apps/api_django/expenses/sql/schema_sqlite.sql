-- SQLite equivalent of schema.sql (PostgreSQL).
-- UUIDs are stored as canonical lowercase hyphenated 36-char TEXT strings so ORM and raw SQL match.
-- Timestamps are stored as UTC 'YYYY-MM-DD HH:MM:SS.ffffff' TEXT strings.

CREATE TABLE users (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    email text NOT NULL UNIQUE,
    password_hash text NOT NULL,
    display_name text NOT NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    inbound_email_token text UNIQUE,
    email_default_account_id text REFERENCES financial_accounts(id) ON DELETE SET NULL
);

CREATE TABLE households (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    name text NOT NULL,
    owner_user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL
);

CREATE TABLE financial_accounts (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name text NOT NULL,
    kind text NOT NULL CHECK (kind IN ('savings', 'current', 'credit', 'upi', 'cash', 'mf', 'demat', 'fd', 'loan', 'other')),
    purpose text DEFAULT 'expense' NOT NULL CHECK (purpose IN ('expense', 'investment', 'liability')),
    institution text,
    currency text DEFAULT 'INR' NOT NULL,
    share_with_household integer DEFAULT 0 NOT NULL,
    household_id text REFERENCES households(id) ON DELETE SET NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    last_import_fingerprint text,
    joint_group_id text,
    default_personal integer DEFAULT 0 NOT NULL
);

CREATE TABLE categories (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text REFERENCES users(id) ON DELETE CASCADE,
    slug text NOT NULL,
    name text NOT NULL,
    kind text DEFAULT 'expense' NOT NULL CHECK (kind IN ('expense', 'income')),
    icon text,
    is_system integer DEFAULT 0 NOT NULL,
    UNIQUE (user_id, slug)
);

CREATE TABLE balance_snapshots (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    account_id text NOT NULL REFERENCES financial_accounts(id) ON DELETE CASCADE,
    as_of_date text NOT NULL,
    balance_inr numeric NOT NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    source text DEFAULT 'manual' NOT NULL CHECK (source IN ('import', 'manual')),
    UNIQUE (account_id, as_of_date)
);

CREATE TABLE budgets (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    category_id text NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    month_year text NOT NULL,
    limit_amount numeric NOT NULL CHECK (limit_amount > 0),
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    UNIQUE (user_id, category_id, month_year)
);

CREATE TABLE category_rules (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    match_type text NOT NULL CHECK (match_type IN ('payee_contains', 'note_contains', 'raw_contains')),
    match_value text NOT NULL,
    category_id text NOT NULL REFERENCES categories(id) ON DELETE CASCADE,
    priority integer DEFAULT 0 NOT NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL
);

CREATE TABLE email_ingest_log (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    from_address text,
    subject text,
    body_preview text,
    parsed_count integer DEFAULT 0 NOT NULL,
    inserted_count integer DEFAULT 0 NOT NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL
);

CREATE TABLE holdings (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    account_id text NOT NULL REFERENCES financial_accounts(id) ON DELETE CASCADE,
    name text NOT NULL,
    symbol_or_isin text,
    quantity numeric DEFAULT 0 NOT NULL,
    unit_price_inr numeric,
    as_of_date text,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    holding_type text CHECK (holding_type IS NULL OR holding_type IN ('mutual_fund', 'stock', 'etf', 'bond', 'other')),
    isin text,
    cost_value_inr numeric,
    amc_or_broker text,
    folio_or_client_id text,
    price_source text CHECK (price_source IS NULL OR price_source IN ('manual', 'amfi', 'import')),
    price_as_of text,
    source text DEFAULT 'manual' NOT NULL CHECK (source IN ('manual', 'cas', 'broker')),
    import_key text,
    updated_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL
);

CREATE TABLE household_budgets (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    household_id text NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    category_slug text NOT NULL,
    month_year text NOT NULL,
    limit_amount numeric NOT NULL CHECK (limit_amount > 0),
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    UNIQUE (household_id, category_slug, month_year)
);

CREATE TABLE household_invites (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    household_id text NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    code text NOT NULL UNIQUE,
    created_by text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    invitee_email text,
    expires_at text NOT NULL,
    used_by text REFERENCES users(id) ON DELETE SET NULL,
    used_at text,
    revoked integer DEFAULT 0 NOT NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL
);

CREATE TABLE household_members (
    household_id text NOT NULL REFERENCES households(id) ON DELETE CASCADE,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    role text NOT NULL CHECK (role IN ('owner', 'member')),
    joined_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    PRIMARY KEY (household_id, user_id)
);

CREATE TABLE personal_merchants (
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    merchant_key text NOT NULL,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    PRIMARY KEY (user_id, merchant_key)
);

CREATE TABLE price_refresh_log (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source text DEFAULT 'amfi' NOT NULL,
    status text DEFAULT 'ok' NOT NULL CHECK (status IN ('ok', 'error')),
    nav_as_of text,
    updated_count integer DEFAULT 0 NOT NULL,
    not_found_count integer DEFAULT 0 NOT NULL,
    message text,
    refreshed_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL
);

CREATE TABLE transactions (
    id text PRIMARY KEY DEFAULT (
        lower(
            hex(randomblob(4)) || '-' ||
            hex(randomblob(2)) || '-4' ||
            substr(hex(randomblob(2)), 2) || '-' ||
            substr('89ab', 1 + (abs(random()) % 4), 1) ||
            substr(hex(randomblob(2)), 2) || '-' ||
            hex(randomblob(6))
        )
    ) NOT NULL,
    user_id text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    account_id text NOT NULL REFERENCES financial_accounts(id) ON DELETE CASCADE,
    category_id text REFERENCES categories(id) ON DELETE SET NULL,
    booked_at text NOT NULL,
    amount numeric NOT NULL CHECK (amount > 0),
    direction text NOT NULL CHECK (direction IN ('debit', 'credit')),
    payee text,
    note text,
    source text DEFAULT 'manual' NOT NULL CHECK (source IN ('manual', 'paste', 'sms', 'email', 'statement', 'import')),
    dedupe_key text,
    raw_text text,
    created_at text DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')) NOT NULL,
    needs_review integer DEFAULT 0 NOT NULL,
    parser_bank text,
    parser_version integer,
    prev_balance numeric,
    merchant_key text,
    is_transfer integer DEFAULT 0 NOT NULL,
    transfer_pair_id text,
    transfer_source text CHECK (transfer_source IS NULL OR transfer_source IN ('auto', 'manual')),
    is_personal integer DEFAULT 0 NOT NULL,
    UNIQUE (user_id, dedupe_key)
);

CREATE UNIQUE INDEX holdings_import_key_uidx ON holdings (user_id, account_id, import_key) WHERE import_key IS NOT NULL;
CREATE INDEX holdings_user_type_idx ON holdings (user_id, holding_type);
CREATE INDEX idx_accounts_joint_group ON financial_accounts (joint_group_id) WHERE joint_group_id IS NOT NULL;
CREATE UNIQUE INDEX idx_categories_user_kind_lname ON categories (user_id, kind, lower(name));
CREATE INDEX idx_category_rules_user ON category_rules (user_id, priority DESC);
CREATE INDEX idx_email_ingest_user ON email_ingest_log (user_id, created_at DESC);
CREATE INDEX idx_household_invites_household ON household_invites (household_id, created_at DESC);
CREATE INDEX idx_household_members_household ON household_members (household_id);
CREATE INDEX idx_transactions_account ON transactions (account_id, booked_at DESC);
CREATE INDEX idx_transactions_merchant_key ON transactions (user_id, merchant_key);
CREATE INDEX idx_transactions_reparse ON transactions (user_id, account_id, booked_at) WHERE source IN ('statement', 'email');
CREATE INDEX idx_transactions_transfer_pair ON transactions (transfer_pair_id) WHERE transfer_pair_id IS NOT NULL;
CREATE INDEX idx_transactions_user_booked ON transactions (user_id, booked_at DESC);
CREATE INDEX idx_transactions_user_transfer ON transactions (user_id, is_transfer);
CREATE INDEX price_refresh_log_user_idx ON price_refresh_log (user_id, refreshed_at DESC);
CREATE UNIQUE INDEX uq_household_members_user ON household_members (user_id);

CREATE TRIGGER trg_household_members_clear_sharing
AFTER DELETE ON household_members
FOR EACH ROW
BEGIN
    UPDATE financial_accounts
       SET share_with_household = 0, household_id = NULL
     WHERE user_id = OLD.user_id
       AND (share_with_household = 1 OR household_id IS NOT NULL);
END;
