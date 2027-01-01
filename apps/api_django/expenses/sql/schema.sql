
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;

COMMENT ON EXTENSION pgcrypto IS 'cryptographic functions';

CREATE FUNCTION public.household_clear_sharing() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  UPDATE financial_accounts
     SET share_with_household = false, household_id = NULL
   WHERE user_id = OLD.user_id
     AND (share_with_household = true OR household_id IS NOT NULL);
  RETURN OLD;
END;
$$;

CREATE TABLE public.balance_snapshots (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    account_id uuid NOT NULL,
    as_of_date date NOT NULL,
    balance_inr numeric(14,2) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    source text DEFAULT 'manual'::text NOT NULL,
    CONSTRAINT balance_snapshots_source_check CHECK ((source = ANY (ARRAY['import'::text, 'manual'::text])))
);

CREATE TABLE public.budgets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    category_id uuid NOT NULL,
    month_year date NOT NULL,
    limit_amount numeric(14,2) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT budgets_limit_amount_check CHECK ((limit_amount > (0)::numeric))
);

CREATE TABLE public.categories (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    slug text NOT NULL,
    name text NOT NULL,
    kind text DEFAULT 'expense'::text NOT NULL,
    icon text,
    is_system boolean DEFAULT false NOT NULL,
    CONSTRAINT categories_kind_check CHECK ((kind = ANY (ARRAY['expense'::text, 'income'::text])))
);

CREATE TABLE public.category_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    match_type text NOT NULL,
    match_value text NOT NULL,
    category_id uuid NOT NULL,
    priority integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT category_rules_match_type_check CHECK ((match_type = ANY (ARRAY['payee_contains'::text, 'note_contains'::text, 'raw_contains'::text])))
);

CREATE TABLE public.email_ingest_log (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    from_address text,
    subject text,
    body_preview text,
    parsed_count integer DEFAULT 0 NOT NULL,
    inserted_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE public.financial_accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    name text NOT NULL,
    kind text NOT NULL,
    purpose text DEFAULT 'expense'::text NOT NULL,
    institution text,
    currency text DEFAULT 'INR'::text NOT NULL,
    share_with_household boolean DEFAULT false NOT NULL,
    household_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_import_fingerprint text,
    joint_group_id uuid,
    default_personal boolean DEFAULT false NOT NULL,
    CONSTRAINT financial_accounts_kind_check CHECK ((kind = ANY (ARRAY['savings'::text, 'current'::text, 'credit'::text, 'upi'::text, 'cash'::text, 'mf'::text, 'demat'::text, 'fd'::text, 'loan'::text, 'other'::text]))),
    CONSTRAINT financial_accounts_purpose_check CHECK ((purpose = ANY (ARRAY['expense'::text, 'investment'::text, 'liability'::text])))
);

CREATE TABLE public.holdings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    account_id uuid NOT NULL,
    name text NOT NULL,
    symbol_or_isin text,
    quantity numeric(18,6) DEFAULT 0 NOT NULL,
    unit_price_inr numeric(14,4),
    as_of_date date,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    holding_type text,
    isin text,
    cost_value_inr numeric(18,2),
    amc_or_broker text,
    folio_or_client_id text,
    price_source text,
    price_as_of date,
    source text DEFAULT 'manual'::text NOT NULL,
    import_key text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT holdings_holding_type_check CHECK (((holding_type IS NULL) OR (holding_type = ANY (ARRAY['mutual_fund'::text, 'stock'::text, 'etf'::text, 'bond'::text, 'other'::text])))),
    CONSTRAINT holdings_price_source_check CHECK (((price_source IS NULL) OR (price_source = ANY (ARRAY['manual'::text, 'amfi'::text, 'import'::text])))),
    CONSTRAINT holdings_source_check CHECK ((source = ANY (ARRAY['manual'::text, 'cas'::text, 'broker'::text])))
);

CREATE TABLE public.household_budgets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    household_id uuid NOT NULL,
    category_slug text NOT NULL,
    month_year date NOT NULL,
    limit_amount numeric(14,2) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT household_budgets_limit_amount_check CHECK ((limit_amount > (0)::numeric))
);

CREATE TABLE public.household_invites (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    household_id uuid NOT NULL,
    code text NOT NULL,
    created_by uuid NOT NULL,
    invitee_email text,
    expires_at timestamp with time zone NOT NULL,
    used_by uuid,
    used_at timestamp with time zone,
    revoked boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE public.household_members (
    household_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role text NOT NULL,
    joined_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT household_members_role_check CHECK ((role = ANY (ARRAY['owner'::text, 'member'::text])))
);

CREATE TABLE public.households (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    owner_user_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE public.personal_merchants (
    user_id uuid NOT NULL,
    merchant_key text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE TABLE public.price_refresh_log (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    source text DEFAULT 'amfi'::text NOT NULL,
    status text DEFAULT 'ok'::text NOT NULL,
    nav_as_of date,
    updated_count integer DEFAULT 0 NOT NULL,
    not_found_count integer DEFAULT 0 NOT NULL,
    message text,
    refreshed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT price_refresh_log_status_check CHECK ((status = ANY (ARRAY['ok'::text, 'error'::text])))
);

CREATE TABLE public.transactions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    account_id uuid NOT NULL,
    category_id uuid,
    booked_at date NOT NULL,
    amount numeric(14,2) NOT NULL,
    direction text NOT NULL,
    payee text,
    note text,
    source text DEFAULT 'manual'::text NOT NULL,
    dedupe_key text,
    raw_text text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    needs_review boolean DEFAULT false NOT NULL,
    parser_bank text,
    parser_version integer,
    prev_balance numeric(16,2),
    merchant_key text,
    is_transfer boolean DEFAULT false NOT NULL,
    transfer_pair_id uuid,
    transfer_source text,
    is_personal boolean DEFAULT false NOT NULL,
    CONSTRAINT transactions_amount_check CHECK ((amount > (0)::numeric)),
    CONSTRAINT transactions_direction_check CHECK ((direction = ANY (ARRAY['debit'::text, 'credit'::text]))),
    CONSTRAINT transactions_source_check CHECK ((source = ANY (ARRAY['manual'::text, 'paste'::text, 'sms'::text, 'email'::text, 'statement'::text, 'import'::text]))),
    CONSTRAINT transactions_transfer_source_check CHECK ((transfer_source = ANY (ARRAY['auto'::text, 'manual'::text])))
);

CREATE TABLE public.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text NOT NULL,
    password_hash text NOT NULL,
    display_name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    inbound_email_token text,
    email_default_account_id uuid
);

ALTER TABLE ONLY public.balance_snapshots
    ADD CONSTRAINT balance_snapshots_account_id_as_of_date_key UNIQUE (account_id, as_of_date);

ALTER TABLE ONLY public.balance_snapshots
    ADD CONSTRAINT balance_snapshots_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_user_id_category_id_month_year_key UNIQUE (user_id, category_id, month_year);

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_user_id_slug_key UNIQUE (user_id, slug);

ALTER TABLE ONLY public.category_rules
    ADD CONSTRAINT category_rules_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.email_ingest_log
    ADD CONSTRAINT email_ingest_log_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.financial_accounts
    ADD CONSTRAINT financial_accounts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.household_budgets
    ADD CONSTRAINT household_budgets_household_id_category_slug_month_year_key UNIQUE (household_id, category_slug, month_year);

ALTER TABLE ONLY public.household_budgets
    ADD CONSTRAINT household_budgets_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.household_invites
    ADD CONSTRAINT household_invites_code_key UNIQUE (code);

ALTER TABLE ONLY public.household_invites
    ADD CONSTRAINT household_invites_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_pkey PRIMARY KEY (household_id, user_id);

ALTER TABLE ONLY public.households
    ADD CONSTRAINT households_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.personal_merchants
    ADD CONSTRAINT personal_merchants_pkey PRIMARY KEY (user_id, merchant_key);

ALTER TABLE ONLY public.price_refresh_log
    ADD CONSTRAINT price_refresh_log_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_user_id_dedupe_key_key UNIQUE (user_id, dedupe_key);

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_inbound_email_token_key UNIQUE (inbound_email_token);

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);

CREATE UNIQUE INDEX holdings_import_key_uidx ON public.holdings USING btree (user_id, account_id, import_key) WHERE (import_key IS NOT NULL);

CREATE INDEX holdings_user_type_idx ON public.holdings USING btree (user_id, holding_type);

CREATE INDEX idx_accounts_joint_group ON public.financial_accounts USING btree (joint_group_id) WHERE (joint_group_id IS NOT NULL);

CREATE UNIQUE INDEX idx_categories_user_kind_lname ON public.categories USING btree (user_id, kind, lower(name));

CREATE INDEX idx_category_rules_user ON public.category_rules USING btree (user_id, priority DESC);

CREATE INDEX idx_email_ingest_user ON public.email_ingest_log USING btree (user_id, created_at DESC);

CREATE INDEX idx_household_invites_household ON public.household_invites USING btree (household_id, created_at DESC);

CREATE INDEX idx_household_members_household ON public.household_members USING btree (household_id);

CREATE INDEX idx_transactions_account ON public.transactions USING btree (account_id, booked_at DESC);

CREATE INDEX idx_transactions_merchant_key ON public.transactions USING btree (user_id, merchant_key);

CREATE INDEX idx_transactions_reparse ON public.transactions USING btree (user_id, account_id, booked_at) WHERE (source = ANY (ARRAY['statement'::text, 'email'::text]));

CREATE INDEX idx_transactions_transfer_pair ON public.transactions USING btree (transfer_pair_id) WHERE (transfer_pair_id IS NOT NULL);

CREATE INDEX idx_transactions_user_booked ON public.transactions USING btree (user_id, booked_at DESC);

CREATE INDEX idx_transactions_user_transfer ON public.transactions USING btree (user_id, is_transfer);

CREATE INDEX price_refresh_log_user_idx ON public.price_refresh_log USING btree (user_id, refreshed_at DESC);

CREATE UNIQUE INDEX uq_household_members_user ON public.household_members USING btree (user_id);

CREATE TRIGGER trg_household_members_clear_sharing AFTER DELETE ON public.household_members FOR EACH ROW EXECUTE FUNCTION public.household_clear_sharing();

ALTER TABLE ONLY public.balance_snapshots
    ADD CONSTRAINT balance_snapshots_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.financial_accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.balance_snapshots
    ADD CONSTRAINT balance_snapshots_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.budgets
    ADD CONSTRAINT budgets_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.categories
    ADD CONSTRAINT categories_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.category_rules
    ADD CONSTRAINT category_rules_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.category_rules
    ADD CONSTRAINT category_rules_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.email_ingest_log
    ADD CONSTRAINT email_ingest_log_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.financial_accounts
    ADD CONSTRAINT financial_accounts_household_id_fkey FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.financial_accounts
    ADD CONSTRAINT financial_accounts_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.financial_accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.household_budgets
    ADD CONSTRAINT household_budgets_household_id_fkey FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.household_invites
    ADD CONSTRAINT household_invites_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.household_invites
    ADD CONSTRAINT household_invites_household_id_fkey FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.household_invites
    ADD CONSTRAINT household_invites_used_by_fkey FOREIGN KEY (used_by) REFERENCES public.users(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_household_id_fkey FOREIGN KEY (household_id) REFERENCES public.households(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.household_members
    ADD CONSTRAINT household_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.households
    ADD CONSTRAINT households_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.personal_merchants
    ADD CONSTRAINT personal_merchants_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.price_refresh_log
    ADD CONSTRAINT price_refresh_log_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.financial_accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_category_id_fkey FOREIGN KEY (category_id) REFERENCES public.categories(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.transactions
    ADD CONSTRAINT transactions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_default_account_id_fkey FOREIGN KEY (email_default_account_id) REFERENCES public.financial_accounts(id) ON DELETE SET NULL;

