# Expense Tracker — Code Walkthrough

> **Living document.** This is a guided tour of how the code works, from the database up to the Flutter screens.  
> **Last updated:** 2026-12-31 (IST, section 15 Django backend; previous full pass 2026-10-24, pass 6 — household sharing, investments hub, re-parse job, more bank parsers, DATE string fix, compact "More" nav)  
> **Branch reference:** `cursor/expense-tracker-2c67`  
> **Companion docs:** [`IMPLEMENTATION.md`](IMPLEMENTATION.md) (requirements, status, roadmap, changelog) · [`INBOUND_EMAIL_SETUP.md`](INBOUND_EMAIL_SETUP.md) (mail forwarder setup) · [`../README.md`](../README.md) (quick start)

**How to keep this file current.** Whenever a file or a flow changes, update this document in the same change:

1. Edit the section that explains the changed area (sections 3 to 10).
2. If a file was added, renamed or removed, update the per-file index (section 13).
3. If a user-visible flow changed, update the flow walkthrough (section 11).
4. If a design decision was made or reversed, add it to section 12.
5. Add a row to the change log (section 14) and bump **Last updated**.

Claims in this document were checked against the source on the date above. Where something could not be verified from the code alone, the text says so.

---

## Contents

1. [Big picture](#1-big-picture)
2. [Running it locally](#2-running-it-locally)
3. [Database layer](#3-database-layer)
4. [API layer](#4-api-layer)
5. [Ingestion pipeline end to end](#5-ingestion-pipeline-end-to-end)
6. [Categorisation](#6-categorisation)
7. [Parsers in detail](#7-parsers-in-detail)
8. [Inbound email](#8-inbound-email)
9. [Tests](#9-tests)
10. [Flutter app](#10-flutter-app)
11. [Key end-to-end flows](#11-key-end-to-end-flows)
12. [Design decisions and gotchas](#12-design-decisions-and-gotchas)
13. [Per-file index](#13-per-file-index)
14. [Change log](#14-change-log)
15. [Django REST Framework backend](#15-django-rest-framework-backend)

---

## 1. Big picture

### 1.1 What the app does

A self-hosted personal expense tracker for India (INR). A user registers, creates one or more accounts (bank, wallet, investment), and gets transactions in by:

- typing them manually,
- importing a bank statement (CSV, Excel, or PDF; Standard Chartered, HDFC, ICICI, SBI, Axis and Kotak layouts),
- pasting or forwarding a bank alert email.

Each transaction is put into a category (by the user's own rules, then built-in keyword heuristics, otherwise it goes to a review queue). The dashboard summarises a calendar month, a calendar year or all time: spent, received, net, spending by category, income by category, a month-by-month trend (year and all-time views), net worth. Budgets set a monthly limit per expense category and raise an in-app warning at 80% and 100%.

On top of that:

- **Households** (up to 6 people, one household per user): members choose, account by account, what to share; the household pages show merged spending, transactions, net worth and owner-set budgets for the shared accounts only (section 4.16).
- **Investments hub**: holdings from a CAS PDF (CAMS/KFintech, NSDL/CDSL, password-protected) or a broker export, mutual-fund NAV refresh from AMFI, allocation and gain/loss (section 4.17).
- **Re-check earlier imports**: rows keep their stored source text and the parser that read them, so a better parser can correct them later (section 4.18).

### 1.2 Two processes plus a database

| Process | Tech | Default address | Entry point |
|---------|------|-----------------|-------------|
| API (Django) | Django 5.2, Django REST Framework | `http://localhost:4000` | `apps/api_django/manage.py` (section 15) |
| API (Node, being replaced) | Node.js, Express 4, ES modules | `http://localhost:4000` | `apps/api/src/index.js` |
| Client | Flutter (web, Android, iOS) | web dev server often on `:8088` (`--web-port=8088`) | `apps/flutter/lib/main.dart` |
| Database | PostgreSQL 16 | `localhost:5433` (Docker) | schema in `apps/api/db/` |

The client is a pure HTTP client. It holds a JWT in `shared_preferences` and sends it as `Authorization: Bearer <token>`. There is no server-side session and no server-rendered HTML.

### 1.3 Request lifecycle

```mermaid
sequenceDiagram
  participant UI as Flutter page
  participant AC as ApiClient
  participant EX as Express (index.js)
  participant AU as requireAuth
  participant RT as Route handler
  participant DB as PostgreSQL

  UI->>AC: api.get('/dashboard/summary?period=month&month=2026-06')
  AC->>EX: HTTP GET + Authorization: Bearer JWT
  EX->>AU: route mounted at /dashboard
  AU->>AU: jwt.verify, set req.userId
  AU->>RT: next()
  RT->>DB: query(sql, [req.userId, ...])
  DB-->>RT: rows
  RT-->>AC: JSON (camelCase)
  AC-->>UI: Map or List (decoded)
```

Every table that holds user data has a `user_id` column and every query filters on `req.userId`. That is the whole multi-tenancy mechanism; there is no row-level security in Postgres.

### 1.4 Layering inside the API

```mermaid
flowchart LR
  R[routes/*.js<br/>HTTP, zod validation] --> S[services/*.js<br/>categorise, dedupe, import batch, period,<br/>household, investments, reparse]
  S --> P[services/parsers/*.js and services/investments/*.js<br/>pure text to rows / holdings]
  R --> Q[db.js query]
  S --> Q
  Q --> PG[(PostgreSQL)]
```

- **Routes** parse and validate input (zod), call `query()` or a service, and shape the JSON response (snake_case columns to camelCase fields).
- **Services** hold logic shared by several routes (category resolution, insert with dedupe, batch import, period resolution, household membership and views, holdings import, re-parse).
- **Parsers** (bank statements, CAS, broker files, AMFI NAV file) are pure functions with no database access, which is why the parser tests run without Postgres. Rules that must be unit-testable without a database are kept pure too (`householdCore.js`, `planHoldings`, `evaluateRow`, `assignDedupeKey`).

---

## 2. Running it locally

### 2.1 Database

From `expense-tracker/`:

```bash
npm install
npm run db:up        # docker compose up -d db
```

`docker-compose.yml` starts `postgres:16-alpine` with user `expense`, password `expense_dev`, database `expense_tracker`, mapped to host port **5433**. It mounts `apps/api/db/init.sql` into `/docker-entrypoint-initdb.d/`, so the schema is created the first time the volume is initialised.

Homebrew Postgres alternative: create the database and run `psql … -f apps/api/db/init.sql`.

### 2.2 Migrations

| File | When to run | What it does |
|------|-------------|--------------|
| `init.sql` | Fresh database | Schema through migration 004 (all tables up to `email_ingest_log`, including the base `households` and `household_members` tables and the `share_with_household` / `household_id` columns on accounts). It does **not** contain 005 to 007, so apply those afterwards |
| `002_rules_import_review.sql` | Database created before rules/review existed | Adds `transactions.needs_review`, `financial_accounts.last_import_fingerprint`, `category_rules` and its index. All statements use `IF NOT EXISTS` |
| `003_grants_expense_role.sql` | Homebrew Postgres, run as a superuser | `GRANT ALL` on tables/sequences/schema to role `expense` and default privileges for future tables |
| `004_email_ingestion.sql` | Database created before email ingestion | Adds `users.inbound_email_token`, `users.email_default_account_id`, `email_ingest_log` and its index |
| `005_household.sql` | Before using households | Unique index `uq_household_members_user` (one household per user), `household_invites`, `household_budgets`, and the trigger `household_clear_sharing` (when a `household_members` row is deleted, that user's accounts get `share_with_household = false, household_id = NULL`). Idempotent; ends with grants for role `expense` |
| `006_investments.sql` | Before using the investments hub | Extra `holdings` columns (`holding_type`, `isin`, `cost_value_inr`, `amc_or_broker`, `folio_or_client_id`, `price_source`, `price_as_of`, `source`, `import_key`, `updated_at`) with CHECK constraints, back-fills `price_source = 'manual'` for old priced rows, partial unique index `holdings_import_key_uidx`, `price_refresh_log`. Idempotent and additive; grants |
| `007_parser_metadata.sql` | Before using re-check | `transactions.parser_bank`, `parser_version`, `prev_balance` and a partial index for `statement`/`email` rows. Nothing is back-filled. Idempotent; grants |
| `008_categorisation.sql` | `transactions.merchant_key` + index, unique category name per user/kind |
| `009_transfers_joint_personal.sql` | `is_transfer`, `transfer_pair_id`, `transfer_source`, `is_personal`; `joint_group_id`, `default_personal`; `personal_merchants` |
| `010_balance_snapshot_source.sql` | `balance_snapshots.source` (`import` / `manual`) |

There is no migration runner. Files are applied by hand with `psql`, as the table owner (`psql -d expense_tracker -f apps/api/db/005_household.sql`). `init.sql` contains the schema up to 004 only, so a fresh database applies `init.sql` and then 005, 006, 007. The household, investments and re-parse routes fail with a SQL error if their migration is missing; only `importStatementBatch` tolerates a missing 007 (it catches Postgres error `42703` when writing the parser metadata).

### 2.3 API environment

`apps/api/.env` (copy from `.env.example`). `index.js` starts with `import 'dotenv/config'`, so `.env` is read from the process working directory; `npm run dev:api` from the repo root runs the script inside `apps/api`.

| Variable | Used in | Default if unset |
|----------|---------|------------------|
| `PORT` | `index.js` | `4000` |
| `DATABASE_URL` | `db.js` | `postgres://expense:expense_dev@localhost:5433/expense_tracker` |
| `JWT_SECRET` | `middleware/auth.js` | `dev-secret-change-me` (change it outside local dev) |
| `ALLOW_REGISTRATION` | `routes/auth.js` | Registration allowed; the exact string `false` disables it |
| `INBOUND_EMAIL_DOMAIN` | `services/inboundEmail.js` | `alerts.expense-tracker.local` |
| `INBOUND_EMAIL_WEBHOOK_SECRET` | `routes/webhooks.js` | Empty, which means the webhook accepts any caller |

Start: `npm run dev:api` (runs `node --watch src/index.js`). Check `GET http://localhost:4000/health`.

### 2.4 Flutter client

```bash
cd apps/flutter
flutter pub get
flutter run -d chrome --dart-define=API_BASE=http://localhost:4000
# or, as a plain web server on a fixed port:
flutter run -d web-server --web-port=8088 --dart-define=API_BASE=http://localhost:4000
# Android emulator talking to the API on the host:
flutter run --dart-define=API_BASE=http://10.0.2.2:4000
```

`API_BASE` is read at compile time by `ApiConfig` (`String.fromEnvironment`), default `http://localhost:4000`. Because it is compiled in, changing it needs a full restart, not a hot reload.

### 2.5 Hot reload, restart, and the stale browser bundle

| Action | Key in `flutter run` | Use for |
|--------|----------------------|---------|
| Hot reload | `r` | Widget/UI edits that keep state |
| Hot restart | `R` | State-shape changes, `initState` changes, router changes |
| Full stop and start | quit, run again | `--dart-define` changes, new packages, new assets |

Gotcha seen during development of this project: with `flutter run -d web-server`, the browser can keep serving an old `main.dart.js` even after a restart, so UI changes appear to have no effect. Start a fresh `flutter run` process and open the app in a private/incognito window (or hard-reload with the cache disabled) before concluding a change did not work. This behaviour was observed in practice; it is not something the repository code controls.

For a reliably fresh UI, `apps/flutter/tool/serve_web.py` serves a release build with `Cache-Control: no-store` on `127.0.0.1` (default port 8088, or the first argument). Build with the flags from the script's docstring, then serve:

```bash
cd apps/flutter
flutter build web --release --pwa-strategy=none --no-web-resources-cdn \
  --dart-define=API_BASE=http://127.0.0.1:4000
python3 tool/serve_web.py 8088
```

`API_BASE` defaults to `http://localhost:4000` (`ApiConfig`), so the `--dart-define` can be omitted when the API runs there. Open `http://127.0.0.1:8088`. This is a release build, so there is no hot reload; rebuild after each change.

---

## 3. Database layer

The base DDL is in `apps/api/db/init.sql` (through migration 004); household, investment and parser-metadata additions are in `005`–`007` (section 2.2). Every id is a `UUID` with `gen_random_uuid()` (from the `pgcrypto` extension).

| Table | Purpose | Key columns and constraints |
|-------|---------|-----------------------------|
| `users` | Login identity | `email` UNIQUE; `password_hash`; `inbound_email_token` UNIQUE (forward address); `email_default_account_id` FK to `financial_accounts` ON DELETE SET NULL (added with `ALTER TABLE` at the end of the file because of the circular reference) |
| `households` | Shared group | `name`, `owner_user_id` FK. Used by `routes/household.js` (section 4.16) |
| `household_members` | Membership | PK `(household_id, user_id)`; `role` in `owner`/`member`; unique on `user_id` since 005; `AFTER DELETE` trigger clears the leaver's sharing flags |
| `household_invites` | Invite codes (005) | `code` UNIQUE (8 chars, no dash), `expires_at`, `used_by`/`used_at`, `revoked`, optional `invitee_email` |
| `household_budgets` | Shared monthly limits (005) | `category_slug` (not a category id, because categories are per user), `month_year`, `limit_amount`; `UNIQUE (household_id, category_slug, month_year)` |
| `categories` | Per-user categories | `UNIQUE (user_id, slug)`; `kind` CHECK in `expense`/`income`; `is_system` marks seeded rows; `icon` is an emoji string |
| `financial_accounts` | Bank/cash/investment/loan accounts | `kind` CHECK (savings, current, credit, upi, cash, mf, demat, fd, loan, other); `purpose` CHECK (`expense`, `investment`, `liability`); `last_import_fingerprint` is the incremental-import watermark; `share_with_household` and `household_id` are the household consent flags, now enforced by `routes/accounts.js` and `householdCore.js` (section 4.16) |
| `transactions` | Cashflow lines | See below |
| `budgets` | Monthly limit per category | `month_year DATE` (always the first of the month); `limit_amount NUMERIC(14,2) CHECK (> 0)`; `UNIQUE (user_id, category_id, month_year)` |
| `holdings` | Investment positions (manual or imported) | `quantity NUMERIC(18,6)`, `unit_price_inr NUMERIC(14,4)`; 006 adds type, ISIN, cost, AMC/broker, folio, price source and date, `source`, `import_key` (partial unique index per user and account). Section 4.17 |
| `price_refresh_log` | AMFI refresh audit (006) | per user: `status`, `nav_as_of`, `updated_count`, `not_found_count`, `message` |
| `balance_snapshots` | Point-in-time account balance for net worth | `UNIQUE (account_id, as_of_date)`, so posting again for the same date overwrites |
| `category_rules` | User auto-categorisation rules | `match_type` CHECK in `payee_contains`/`note_contains`/`raw_contains`; `priority INT`; index `(user_id, priority DESC)` |
| `email_ingest_log` | Audit row per processed alert email | `parsed_count`, `inserted_count`, `body_preview` |

### 3.1 `transactions` in detail

| Column | Notes |
|--------|-------|
| `amount NUMERIC(14,2) CHECK (amount > 0)` | Money is stored as an exact decimal, never a float. Direction is a separate column, so amounts are always positive. `NUMERIC(14,2)` holds up to 12 integer digits, i.e. 999,999,999,999.99, which is exactly `MAX_IMPORT_TXN_INR` in `rowUtils.js` |
| `direction` CHECK `debit`/`credit` | Debit is money out, credit is money in |
| `category_id` FK ON DELETE SET NULL | Deleting a category leaves the transaction uncategorised (it is not flagged `needs_review` automatically) |
| `source` CHECK | `manual`, `paste`, `sms`, `email`, `statement`, `import`. Code currently writes `manual` (default), `statement`, `email` |
| `dedupe_key` + `UNIQUE (user_id, dedupe_key)` | Idempotent imports. See section 5.4 |
| `raw_text` | The original line or email text (SCB: the collapsed row chunk, up to 1,500 characters; spreadsheet rows: `@xl {json}` with the header and cells; email: the first 4,000 characters of the body). Kept so rows can be re-derived later by the re-check job (section 4.18) |
| `parser_bank`, `parser_version`, `prev_balance` | Migration 007. Which parser read the row (`scb`, `hdfc`, `icici`, `sbi`, `axis`, `kotak`, `excel`, `email`), its `PARSER_VERSION` (2) and the running balance before the row (the chain anchor). NULL on older rows and on manual rows |
| `needs_review BOOLEAN` | True when no category could be resolved. Drives the review queue and the "Needs attention" tile |
| Indexes | `(user_id, booked_at DESC)` and `(account_id, booked_at DESC)` |

### 3.2 Why categories have a `kind`

`categories.kind` is `expense` or `income`. A debit must use an expense category and a credit an income category (enforced in `categoryValidation.js`, section 6.3). The dashboard relies on this: "Spending by category" only joins expense-kind categories with debit rows, "Income by category" only income-kind categories with credit rows.

### 3.3 Default categories

`defaultCategories.js` exports `SYSTEM_CATEGORIES` (13 expense + 2 income: `salary`, `other-income`) and `seedCategoriesForUser(queryFn, userId)`, which inserts them with `ON CONFLICT (user_id, slug) DO NOTHING`. It is called once in `POST /auth/register`. Slugs matter: `categoryHeuristics.js` looks categories up by slug.

---

## 4. API layer

### 4.1 `src/index.js`

Order matters in Express, and this file defines it:

1. `import 'dotenv/config'` (first import, so env is loaded before other modules read `process.env`).
2. `cors({ origin: true, credentials: true, exposedHeaders: ['X-Total-Count'] })` reflects any origin and lets browser code read the pagination header. Fine for development; tighten for production.
3. `express.json({ limit: '5mb' })`.
4. `GET /health` runs `SELECT 1`; returns `{ ok: true }` or 503.
5. Route mounting: `/auth`, `/me`, `/categories`, `/accounts`, `/household`, `/transactions`, `/budgets`, `/dashboard`, `/holdings`, `/investments`, `/category-rules`, `/imports/reparse`, `/imports`, `/webhooks`. `/imports/reparse` is mounted **before** `/imports` so the re-check router answers first.
6. Error handler `(err, req, res, next)` logs and returns `500 { error: 'Internal server error' }`.
7. `app.listen(PORT)`.

Caveat: Express 4 does not forward a rejected promise from an `async` handler to the error handler, and most handlers here have no `try/catch`. An unexpected database error inside such a handler becomes an unhandled promise rejection rather than a clean 500. I did not test how the process reacts; treat it as a known weakness.

### 4.2 `src/db.js`

Creates one `pg.Pool` from `DATABASE_URL` and exports `pool` and `query(text, params)`, a thin wrapper around `pool.query`.

**DATE columns are strings.** At load time it calls `types.setTypeParser(1082, (value) => value)` (OID 1082 is `date`). node-postgres' default turns a `DATE` into a JS `Date` at *local* midnight; serialised to JSON that is the previous day's evening in UTC for a server running in IST, so `bookedAt` on `/transactions`, `asOfDate` on holdings and similar fields came out one day early. With the parser every `DATE` stays `'YYYY-MM-DD'` exactly as Postgres prints it. Code that used to call `.toISOString()` on a date column therefore had to change (`PATCH /transactions/:id` now uses `String(cur.booked_at).slice(0, 10)`); queries that need other formats still use `to_char(col, 'YYYY-MM-DD')`. `timestamptz` columns are unaffected. All SQL is parameterised (`$1`, `$2`, …); dynamic SQL is only used to add fixed clauses (for example the optional filters in `GET /transactions` and the date range from `periodClause`).

### 4.3 `src/middleware/auth.js`

- `signToken(user)` signs `{ sub: user.id, email }` with `JWT_SECRET`, expiry **30 days**.
- `requireAuth` reads `Authorization: Bearer <token>`, verifies it, and sets `req.userId` and `req.userEmail`. Missing header returns `401 Unauthorized`; a bad or expired token returns `401 Invalid or expired token`.

### 4.4 `routes/auth.js`

`POST /auth/register`

1. If `ALLOW_REGISTRATION === 'false'`, return 403.
2. Validate with zod: email (max 320), password 8 to 128 chars, displayName 1 to 120. Failure returns 400.
3. Lower-case the email; if it exists return 409.
4. `bcrypt.hash(password, 12)`.
5. Generate the inbound-email token (`generateInboundToken()`: 16 random bytes, 32 hex chars).
6. Insert the user, seed the 15 default categories, sign a JWT, return `201 { token, user: { id, email, displayName } }`.

Registration does not create any account; the user adds one on the Accounts page before importing.

`POST /auth/login` validates input, loads the user by lower-cased email, compares with `bcrypt.compare`, and returns the same `{ token, user }` shape. Unknown email and wrong password both return `401 Invalid email or password` so the response does not reveal which one failed.

### 4.5 `routes/me.js`

`GET /me` returns `{ id, email, displayName, createdAt }`. The Flutter app calls it at start-up to check a stored token is still valid.

### 4.6 `routes/categories.js`

- `GET /categories` returns the user's categories ordered by `kind, name`, mapped to `{ id, slug, name, kind, icon, isSystem }`.
- `POST /categories` creates a custom category (name, slug matching `^[a-z0-9-]+$`, kind, optional icon). A duplicate slug returns 409 (Postgres error `23505`). The Flutter app has no screen for this yet.

### 4.7 `routes/accounts.js`

- `GET /accounts` ordered by `purpose, name`.
- `POST /accounts` validates `kind` against the same list as the DB CHECK and `purpose` (default `expense`).
- `PATCH /accounts/:id` builds an `UPDATE` from only the provided fields (numbered placeholders built in a loop), scoped to `user_id`; 404 if nothing matched, 400 if no fields. The Flutter app only uses it for the household share switch.
- **Sharing.** Both POST and PATCH pass the body through `resolveShareUpdate(input, membership)` (`householdCore.js`) with the caller's membership from `getMembership` (`householdService.js`). `household_id` is never taken from the client: with `shareWithHousehold: true` it is the caller's own household (409 when the caller has none; 403 if the client sent a different `householdId`); `shareWithHousehold: false` clears both fields (400 if a `householdId` is sent with it); a bare `householdId` is 400. `HouseholdError`s are turned into their status code.

### 4.8 `routes/transactions.js`

**`GET /transactions`** builds a `WHERE` string with optional clauses, always scoped to `t.user_id = $1`:

| Query param | Effect |
|-------------|--------|
| `needsReview=true` | `AND t.needs_review = true` |
| `period=month\|year\|all`, `month=YYYY-MM`, `year=YYYY` | Resolved by `resolvePeriod(req.query, { defaultKind: null })` (section 4.15) and applied with `periodClause`: `booked_at >= start AND booked_at < end`. With no period parameters the list is **unbounded** (all dates) |
| `categoryId=<uuid>` (regex `^[0-9a-f-]{36}$`) | `AND t.category_id = $n` |
| `limit` | Page size; default 200, clamped to 1..500 |
| `offset` | Rows to skip; default 0, minimum 0 |

The handler first runs `SELECT COUNT(*)` with the same `WHERE`, then the page query (`ORDER BY t.booked_at DESC, t.created_at DESC, t.id LIMIT $n OFFSET $m`, joined to `categories` LEFT and `financial_accounts`), and sets the **`X-Total-Count`** response header to the count before sending the array. The header is readable from browser code because `index.js` lists it in `exposedHeaders`. `mapTxn` shapes each row to camelCase, converts `amount` to a JS number, and adds `reviewReason` text when `needsReview` is true.

**`GET /transactions/review-count`** returns `{ count }` of rows with `needs_review = true`, across all months.

**`POST /transactions`** validates with zod (`accountId`, optional `categoryId`, `bookedAt` as `YYYY-MM-DD`, positive `amount`, `direction`, optional payee/note/source/rawText), checks the account belongs to the user, then calls `insertTransaction` (section 5.5). If a `categoryId` is given it is checked with `assertCategoryMatchesDirection` (400 with a readable message when a debit uses a non-expense category or a credit a non-income one), the same check the PATCH routes use. A duplicate returns 409.

**`PATCH /transactions/:id`** (general edit) loads the current row, merges the provided fields over it, and:

- if `categoryId` was not provided but `payee` or `note` was, re-runs `resolveCategory` (rules, then heuristics) with the existing `raw_text`;
- if a category is set, validates its kind against the direction;
- sets `needs_review = !categoryId`;
- runs one `UPDATE` (account/date/amount/direction use `COALESCE` so omitted fields keep their value). `dedupe_key` is not recomputed on edit.

**`PATCH /transactions/:id/category`** is the narrow endpoint the UI uses from the "assign category" dialog. Body: `{ categoryId | null, createRule?, matchValue? }`.

1. 404 if the transaction is not the user's.
2. If `categoryId` is set, validate kind against the transaction's direction (400 with a readable message if wrong).
3. Update `category_id` and set `needs_review = !categoryId`.
4. If `createRule` and `categoryId`: the needle is `matchValue` or the transaction's `payee` (trimmed); if it has at least 2 characters, insert a `payee_contains` rule with priority **10**. The rule is not applied to other transactions at that moment; it affects future inserts and `POST /category-rules/apply-all`.

**`DELETE /transactions/:id`** deletes the row if it belongs to the user.

### 4.9 `routes/budgets.js`

**`GET /budgets?month=YYYY-MM`** (month required, else 400). One query joins `budgets` to `categories` and LEFT JOINs `transactions` on `category_id`, `user_id`, and the budget's month window, summing only `direction = 'debit'` amounts as `spent`. Per row the handler computes:

| Field | Calculation |
|-------|-------------|
| `ratio` | `spent / limit` |
| `alert` | `'over'` if ratio >= 1, `'warning'` if ratio >= 0.8, otherwise `null` |
| `percentUsed` | `Math.round(ratio * 100)` |
| `remaining` | `max(0, limit - spent)` |

**`PUT /budgets`** (`{ categoryId, month, limitAmount }`) checks the category belongs to the user, then upserts with `ON CONFLICT (user_id, category_id, month_year) DO UPDATE SET limit_amount`. The month string is stored as `${month}-01`.

### 4.10 `routes/dashboard.js`

`GET /dashboard/summary` accepts `period=month|year|all` plus `month=YYYY-MM` / `year=YYYY`. It calls `resolvePeriod(req.query, { defaultKind: 'month' })`, so with no parameters it shows the current UTC month (the Flutter app always sends explicit parameters, computed in local time). The queries run one after another:

| # | Result field(s) | What the query does |
|---|-----------------|---------------------|
| 1 | `spendByCategory[]` | Helper `categoryTotals('debit', 'expense')`: expense-kind categories INNER JOIN debit transactions inside the period (`periodClause` on `t.booked_at`); `SUM(amount)` grouped by category, ordered by total desc. Each item: `{ categoryId, name, icon, total }` |
| 2 | `incomeByCategory[]` | Same helper with `('credit', 'income')` |
| 3 | `expenses`, `income`, `netCashflow`, `transactionCount` | One query over all the user's transactions in the period: sum of debits, sum of credits (including uncategorised rows, so these totals can be larger than the breakdown lists), and `COUNT(*)`; net = income minus expenses |
| 4 | `activeMonths[]`, `availableMonths[]`, `availableYears[]`, `monthlyTrend[]` | One query groups **all** the user's transactions by `to_char(booked_at, 'YYYY-MM')` with count, expenses and income (newest first). `availableMonths` is every month; `activeMonths` is the first 12 (kept for older callers and for the "your import is in another month" hint); `availableYears` is the distinct years; `monthlyTrend` is `[]` for `period=month`, otherwise the months inside the period (the whole year, or everything) in **oldest-first** order, each `{ month, count, expenses, income }` |
| 5 | `netWorthAssetsInr`, `netWorthLiabilitiesInr`, `netWorthInr` | Assets = sum of `quantity * unit_price_inr` over all holdings plus the latest balance snapshot of each account whose purpose is `expense` or `investment`. Liabilities = sum of `ABS(balance)` of the latest snapshot of `liability` accounts. Net worth = assets minus liabilities. Not affected by the period |
| 6 | `reviewQueueCount` | Count of `needs_review = true` across all months |
| 7 | `budgetAlertsCount` | Number of budgets for one month whose debit spending is at least 80% of the limit (`HAVING ... >= limit_amount * 0.8`). The month is the selected month, or the current month when the period is year or all time (`budgetMonthStart`) |

The response also echoes `period` (`month`/`year`/`all`), `month`, `year`, `rangeStart` and `rangeEnd` (end exclusive; both `null` for all time).

The "latest snapshot per account" is found with a sub-select of `MAX(as_of_date)` per account joined back to `balance_snapshots`.

### 4.11 `routes/holdings.js`

- `GET /holdings` returns holdings with the account name, `valueInr = quantity * unitPriceInr` (null when no price), `costValueInr`, `gainInr` / `gainPct` (only when value and cost are both known), `holdingType` (stored, else guessed from the ISIN by `effectiveHoldingType`), `isin`, `amcOrBroker`, `folioOrClientId`, `priceSource`, `priceAsOf`, `source`. `mapHolding` is exported. Dates are selected with `to_char(..., 'YYYY-MM-DD')`.
- `POST /holdings` verifies the account belongs to the user, then inserts a `source = 'manual'` row. An ISIN typed into `symbolOrIsin` also fills `isin`; a price given by hand sets `price_source = 'manual'` and `price_as_of` (the given date or today in IST).
- `PATCH /holdings/:id` (zod `partial`): name, quantity, `unitPriceInr` (a number marks the price `manual` and stamps today; `null` clears price, source and date), `costValueInr`, `holdingType`, `asOfDate`; sets `updated_at`; 404 for another user's holding, 400 when nothing was sent. `DELETE /holdings/:id` removes it.
- `POST /holdings/snapshots` upserts a balance snapshot with `ON CONFLICT (account_id, as_of_date) DO UPDATE`. Before inserting, the handler checks that `accountId` belongs to the caller (`SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2`, else 400 `Invalid account`), like the holdings POST. The Flutter app has no snapshot screen.

### 4.12 `routes/categoryRules.js`

- `GET /category-rules` lists rules with the category name/icon, ordered `priority DESC, created_at ASC`.
- `POST /category-rules` validates the category belongs to the user and inserts (`priority` default 0, range 0 to 1000).
- `DELETE /category-rules/:id`.
- `POST /category-rules/apply-all` re-runs categorisation over existing rows:
  1. `onlyUncategorized` defaults to true unless the body says `false`. When true, the SQL adds `AND (category_id IS NULL OR needs_review = true)`.
  2. It selects `id, category_id, direction, payee, note, raw_text` for the user. Selecting **`direction`** matters: the next step passes it to `resolveCategory`, and the salary heuristic only fires for credits. Before the fix the column was missing, so every row was treated as a debit.
  3. For each row it calls `resolveCategory(userId, { payee, note, rawText }, direction)`, which only considers categories of the matching kind (section 6.1). No match: counted as `unchanged`. Same category as before: `needs_review` is cleared and it is counted `unchanged`. Different category: updated, `needs_review = false`, counted `updated`.
  4. Responds `{ scanned, updated, unchanged }`.

Each row is a separate `UPDATE`; there is no surrounding transaction.

### 4.13 `routes/imports.js`

Uses `multer` with memory storage and a 12 MB file limit.

| Endpoint | Input | Behaviour |
|----------|-------|-----------|
| `GET /imports/inbound-email` | none | Ensures the user has a token (`ensureUserInboundToken`), returns `{ address, token, defaultAccountId, instructions }` |
| `PUT /imports/inbound-email/default-account` | `{ accountId \| null }` | Validates ownership, stores `users.email_default_account_id` |
| `POST /imports/email` | `{ accountId?, subject?, text, html?, incremental, dryRun }` | `parseEmailAlerts`; 422 if no rows. `dryRun` returns the first 10 rows without saving. Email rows are tagged `bank: 'email'`. Otherwise resolves the target account, runs `importStatementBatch` with `source: 'email'`, and writes an `email_ingest_log` row with `from_address = 'manual-paste'` |
| `POST /imports/statement` | `{ accountId, incremental, rows[1..5000] }` | JSON rows (used for CSV parsed in the client) straight into `importStatementBatch` with `source: 'statement'` |
| `POST /imports/statement/excel` | multipart `file`, `accountId`, `incremental`, `replace`, `dryRun` | `handleFileImport` with `parseExcelBufferDetailed` (CSV and `.xlsx`/`.xls`) |
| `POST /imports/statement/pdf` | same | `handleFileImport` with `parsePdfBuffer` |

`handleFileImport` (shared by Excel and PDF):

1. 400 if no file bytes or no valid `accountId`.
2. `incremental` is true unless the field is the string `'false'`; `replace` and `dryRun` are true only for the string `'true'`.
3. Call the parse function. Both return `{ rows, bank, summary?, format?, textPreview? }`. The route builds the response meta: `bank`, `bankLabel`, `summary` (the parser's `buildParseSummary` result; for spreadsheets the route builds one from the row confidences) and `textPreview`. A parser exception returns 422 `Could not parse PDF: …`.
4. Zero rows returns 422 `No rows found in …` plus meta (so the client can show `textPreview`).
5. `dryRun` returns `{ dryRun: true, parsed, rows: first 15, …meta }`.
6. Otherwise `importStatementBatch({ …, incremental, replace, source: 'statement' })` and `{ …result, …meta, fileName }`. `replace` is only read on these two file endpoints; the JSON `POST /imports/statement` (CSV from the client) does not use it. Rows that carry a `bank` (every parser sets it) get `parser_bank`, `parser_version` and `prev_balance` written right after the insert loop (one `UPDATE … FROM unnest(...)`), see section 5.2.

### 4.14 `routes/webhooks.js`

`POST /webhooks/inbound-email` is the only unauthenticated write endpoint. Covered in section 8.

### 4.15 `services/period.js`

Shared by `routes/dashboard.js` and `routes/transactions.js` so both interpret time ranges identically.

- **`resolvePeriod(q, { defaultKind = 'month' })`** reads `q.month` (must match `^\d{4}-\d{2}$`), `q.year` (`^\d{4}$`) and `q.period` (`month`, `year` or `all`). Kind selection: an explicit valid `period` wins; otherwise a valid `month` means `month`, a valid `year` means `year`, else `defaultKind`. It returns `{ kind, month, year, start, end }` where `start`/`end` are ISO dates and `end` is exclusive:
  - `month`: the given month or the current UTC month; `end` is the first day of the next month; `year` is that month's year.
  - `year`: the given year, else the year of `month`, else the current UTC year; `start = YYYY-01-01`, `end = (YYYY+1)-01-01`; `month` is null.
  - `all`: everything null.
  - `defaultKind: null` and nothing specified: kind `null` and no bounds (this is how `/transactions` stays unbounded when called without period parameters).
- **`periodClause(period, column, params)`** pushes the existing bounds onto `params` and returns the SQL fragment ` AND col >= $n::date AND col < $m::date` (either half is omitted when its bound is null). The caller concatenates it onto a `WHERE`, so placeholders stay in step with `params`.

Covered by `test/period.test.js` (section 9).

### 4.16 Household: `routes/household.js` and `services/household*.js`

Four files with a strict split:

| File | Role |
|------|------|
| `services/householdCore.js` | **Pure rules, no database.** `HOUSEHOLD_MAX_MEMBERS = 6`, `INVITE_TTL_DAYS = 7`, `HouseholdError(status, message)`, invite-code helpers (`generateInviteCode`, `normalizeInviteCode`, `formatInviteCode`, `inviteExpiry`, `inviteStatus`, `assertInviteRedeemable`, `assertCanAddMember`), `resolveShareUpdate`, **`sharedAccountsSql`**, `isAccountShared` (in-memory oracle), `buildNetWorth`, `budgetStatus` |
| `services/householdService.js` | Membership and invites against Postgres: `getMembership`, `requireMembership`, `requireOwner`, `createHousehold`, `getHouseholdOverview`, `createInvite`, `listInvites`, `revokeInvite`, `joinHousehold`, `leaveHousehold`, `removeMember`, `transferOwnership`, `deleteHousehold`. Multi-step changes run in a private `withTx` helper |
| `services/householdViews.js` | The merged read-only views: `householdSummary`, `householdTransactions`, `householdNetWorth`, `householdBudgets`, `setHouseholdBudget`, `deleteHouseholdBudget` |
| `routes/household.js` | HTTP: zod parsing, an `h()` wrapper that turns a `HouseholdError` into its status code (everything else goes to the Express error handler), the endpoint list in `IMPLEMENTATION.md` section 5.1 |

**The consent rule (`sharedAccountsSql`).** Every household query restricts accounts with `account_id IN (<sharedAccountsSql('$1')>)`, which expands to:

```sql
SELECT sa.id FROM financial_accounts sa
JOIN household_members sm ON sm.household_id = sa.household_id AND sm.user_id = sa.user_id
WHERE sa.household_id = $1::uuid AND sa.share_with_household = true
```

So an account is visible only if all three hold: the owner switched sharing on, the account points at this household, and its owner is a *current* member (the join to `household_members`). `householdParam` must look like `$1` (a regex guard, because the string is concatenated into SQL). Nothing else decides visibility, which is why leaving the household, being removed, or a stale `household_id` cannot leak data, and why `test/household.test.js` can check the SQL text against the in-memory oracle `isAccountShared`. Defence in depth: `leaveHousehold`, `removeMember` and `deleteHousehold` also call `clearUserSharing`, and the trigger in migration 005 clears the flags on **any** deletion of a membership row (including a user delete cascade).

**Sharing an account** (`routes/accounts.js`): `resolveShareUpdate` derives `household_id` from the caller's membership; the client can only say yes or no (section 4.7).

**Membership flows** (`householdService.js`):

- `createHousehold`: inserts `households` and an `owner` member in one transaction; the unique index on `household_members(user_id)` turns a race into a 409 (`23505` is caught).
- `createInvite` (owner): locks the household row `FOR UPDATE`, counts members and active invites (`NOT revoked AND used_by IS NULL AND expires_at > now()`); refuses when the household is full or when active invites already equal the free seats; retries up to 5 times on a code collision (`ON CONFLICT (code) DO NOTHING`). Codes are 8 characters from an alphabet without `0 O 1 I L`, stored without the dash and shown as `ABCD-EFGH`.
- `joinHousehold`: normalises the code (404 if the shape is impossible), checks the caller has no membership (409), locks the invite row `FOR UPDATE`, `assertInviteRedeemable` (404 unknown, 410 revoked/used/expired), locks the household, re-counts members (409 when full), inserts a `member` row and marks the invite used, all in one transaction.
- `leaveHousehold` (members only; the owner gets 409), `removeMember` (owner only, not yourself), `transferOwnership` (target must be a member; updates `households.owner_user_id` and flips the roles), `deleteHousehold` (owner only, 409 while others remain; clears the owner's sharing, deletes the household, cascades remove invites and budgets).
- `getHouseholdOverview` returns members with display name, role, join date and a **count** of shared accounts (never account names), plus `maxMembers`.

**Merged views** (`householdViews.js`), all taking the household id as `$1`:

- `householdSummary(householdId, period)`: totals (`spent`, `received`, `net`, `transactionCount`), `spendByCategory` / `incomeByCategory` grouped by category **slug** (each member has their own category rows, so slugs are what merge; uncategorised rows are grouped as "Uncategorised"), per-member totals, `monthlyTrend` (only for year/all, oldest first), `availableMonths` / `availableYears`, `sharedAccountCount`. The period uses `resolvePeriod` / `periodClause` like the personal dashboard.
- `householdTransactions`: filters by period, `memberId`, category slug or name; returns payee, note, category, account name and member name, no `raw_text`; the route sets `X-Total-Count`.
- `householdNetWorth`: per shared account, holdings value (`SUM(quantity * unit_price_inr)`) plus the latest balance snapshot, then `buildNetWorth` applies the personal-dashboard rules (holdings are assets; a snapshot is an asset, or a liability by absolute value for `purpose = 'liability'`) and totals per member.
- Budgets: `householdBudgets(householdId, month)` joins `household_budgets` to the spent amount of **shared** debit rows whose category slug matches (via LATERAL subqueries) and `budgetStatus` gives `percentUsed`, `remaining`, and `alert` (`warning` from 80 %, `over` from 100 %). `PUT`/`DELETE /household/budgets` require `requireOwner`; `setHouseholdBudget` only accepts a slug that is an expense category of some member.

### 4.17 Investments: `routes/investments.js` and `services/investments/`

All pure parsers sit in `services/investments/`; the only database code is `holdingsImport.js` and the route.

| File | What it does |
|------|--------------|
| `common.js` | `parseNumber` (Indian grouping, `Rs`, `(1,200.50)` negatives, `-`/`N/A` as null), `parseDateLoose` (`31-Dec-2023`, `31/12/2023`, ISO; a JS `Date` is formatted with `toISOString`), `normalizeName`, `normalizeFolio`, `importKeyFor`, `inferHoldingType` (ETF/BEES, SGB/NCD/bond words, ISIN prefix `INF` = fund, `INE` = stock, `IN0` = bond), `effectiveHoldingType`, `isIsin`, `round`, `istToday` |
| `pdfText.js` | `extractPdfText(buffer, { password })` with `pdfjs-dist` (legacy build). It exists because the `pdf-parse` used for bank statements cannot take a password. `itemsToLines` rebuilds lines from text-item coordinates and puts **two spaces between columns** so the parsers can split cells. A missing or wrong password raises `PdfPasswordError` with code `PDF_PASSWORD_REQUIRED` or `PDF_PASSWORD_INCORRECT` (status 422) |
| `casParser.js` | `detectCasType` (`cams_kfintech` if "Closing Unit Balance" and "Folio No", `nsdl_cdsl` for NSDL/CDSL text with ISINs), `parseCasText`. Parses by labels and ISIN anchors and validates units × price = value (`solveHoldingNumbers`), ignores transactions, merges rows with the same `importKey`. Returns `{ type, holdings[], periodFrom, periodTo, warnings[] }` |
| `brokerParser.js` | `mapHeader` finds the header row by synonym lists (name/symbol/ISIN, quantity, average cost, price/LTP, invested, current value, pledged quantities), `detectBroker` (preamble text or header signature: Zerodha, Groww, Upstox, ICICI Direct, HDFC Securities, else generic), `parseBrokerWorkbook(sheets, { brokerHint, today })` (ignores a "Combined" sheet when Equity and Mutual Funds sheets exist, skips total rows), `BROKER_LABELS` |
| `navRefresh.js` | `loadAmfiNavText` (memory cache, then a same-day file in `os.tmpdir()`, TTL 3 h, 30 s timeout, `AMFI_NAV_URL` override, `force` bypass), `parseAmfiNavFile` (works for the 6-column and the current 8-column layout because NAV and date are the last two columns), `matchAmfi` (ISIN first, normalised name only when the holding has no ISIN). Failures raise `AmfiUnavailableError` (`AMFI_UNAVAILABLE`, status 502) |
| `holdingsImport.js` | `loadOwnedInvestmentAccount`, `resolveAutoAccount` (find or create "Mutual funds (CAS)", "Demat (NSDL / CDSL CAS)" or "<Broker> (demat)"; in a dry run it only reports `willCreate`), `planHoldings` (pure), `previewImport`, `applyImport` (one transaction) |

**Idempotent import (`planHoldings`).** Identity is `holdings.import_key`: `<isin>|<folio>` for mutual funds (or `name:<normalised name>|<folio>` without an ISIN), `<isin>` or `sym:<symbol>` or `name:<name>` for everything else. For each parsed row: a stored row with the same key is *updated* (or `unchanged` when quantity, price and cost agree); otherwise a **manual** row (no key) in the same account with the same ISIN or normalised name is adopted instead of duplicated; otherwise a new row is inserted (zero balances are skipped). A file older than the stored `as_of_date` is skipped ("newer data already stored"); a price is only taken when its date is not older than the stored `price_as_of`. Rows are never deleted, so a holding missing from a newer file keeps its last values. The partial unique index `holdings_import_key_uidx` backs this at the database level.

**`routes/investments.js`:**

- `POST /import/cas`: multer (memory, 25 MB) → `extractPdfText` (`PDF_PASSWORD_*`, `PDF_UNREADABLE`, `PDF_NO_TEXT` for fewer than 40 non-space characters) → `parseCasText` (`CAS_NOT_RECOGNISED`, `CAS_NO_HOLDINGS`) → groups holdings per target account (`cas_mf` / `cas_demat`, or the chosen `accountId`) → `runImport` (dry run uses `previewImport`, otherwise `applyImport` with `source: 'cas'`). `asOfDate` is the statement's period end.
- `POST /import/broker`: reads every sheet with `xlsx` (CSV works too) → `parseBrokerWorkbook` (`BROKER_FILE_UNREADABLE`, `UNKNOWN_BROKER`, `BROKER_FORMAT_UNKNOWN`, `BROKER_NO_HOLDINGS`) → same `runImport` with `source: 'broker'` and today (IST) as `asOfDate`.
- `POST /refresh-prices`: loads and parses the AMFI file, selects the caller's `quantity > 0` holdings of type mutual fund (or untyped ones whose ISIN starts with `INF`), matches each, and updates price, `price_as_of`, `price_source = 'amfi'` (and fills a missing ISIN). A holding whose price is not manual and already newer than the NAV date is counted `unchanged`. A `price_refresh_log` row is written for success and for AMFI failure.
- `GET /summary`: one pass over the caller's holdings: value, cost, `unrealisedGainInr` / `Pct` over only the holdings that have both price and cost (`gainBasisCostInr`), `holdingsWithoutPrice`, allocation by type and account (`pct` of total value), oldest/latest price date, last successful refresh.
- Errors thrown with `status` and `code` (`ImportAccountError`, `PdfPasswordError`, `AmfiUnavailableError`) are answered as `{ error, code }` by the route's `handler` wrapper; anything else is logged and returns 500.

**What was and was not verified.** The parsers are covered by fixtures in `test/fixtures/investments/` (text files for CAMS/NSDL/AMFI, CSVs for Zerodha/Groww/generic holdings, a plain and a password-protected PDF generated by `make_cas_pdf.py`). No real CAS or broker export was available, so the layouts and the assumed PAN + date-of-birth password convention are unverified; only mutual funds are refreshed (AMFI); there is no stock/ETF quote source. The real AMFI download was tried once: the URL redirects to `portal.amfiindia.com` and the file has the 8-column layout, which the parser handles.

### 4.18 Re-parse: `routes/reparse.js`, `services/reparse.js`, `parsers/reparseRow.js`

**Why it works.** Every imported row keeps its source text in `raw_text`, and since migration 007 also `parser_bank`, `parser_version` and `prev_balance`. The balance-chain parsers decide the amount by the running balance, so re-deriving a row needs that row's text plus the balance before it.

- `routes/reparse.js`: `POST /imports/reparse`, body `{ accountId?, from?, to?, dryRun (default true), includePayee (default true) }`; 400 for a bad range or an account that is not the caller's.
- `parsers/reparseRow.js`: `inferParserBank` (stored `parser_bank`, else `email` for email rows, `excel` for raw text starting `@xl `, `scb` for the doubled-date SCB chunk shape, else `unknown`), `balanceCandidatesFromRaw` (the running balance(s) printed at the end of a stored row; glued text can give several readings), `rederiveRow` (dispatches to `rederiveScbChunk`, `rederiveFromTableRaw`, `rederiveFromChunk(cfg, …)` or `parseEmailAlerts`). It returns `trusted: true` only for a **chain**-validated amount (`confidence === 'chain'`), explicit spreadsheet columns, or an email re-read.
- `services/reparse.js`:
  - `evaluateRow(row, { includePayee })` (pure): picks the previous balance (stored `prev_balance`, else the candidates read from the previous row's raw text via `LAG(raw_text)`), keeps the reading that validates by the chain, compares amount (in paise), direction, payee and date with the stored values and returns `unchanged`, `change` or `skipped` with a reason. A different but untrusted reading is `skipped: unverified`, never applied.
  - `assignDedupeKey(userId, row, next, holders)` (pure): recomputes the key with `makeTransactionDedupeKey` and walks occurrence 0, 1, 2 … like the importer; a key held by another row with the **same raw text** is a `duplicate` collision; look-alikes with different text take the next free occurrence.
  - `categoryOutcome`: a row keeps its category when the category kind still fits the (possibly new) direction; otherwise `resolveCategory` is run again and the effect is reported as `replaced`, `cleared`, `assigned` or `still_uncategorised`.
  - `runReparse`: loads the caller's `statement`/`email` rows (optionally one account and a date range), evaluates them, and builds `changes[]` (old/new values, `fields`, `confidence`, `categoryImpact`), `skippedReasons[]` (with readable labels) and `collisionRows[]`. A dry run only returns that preview. Applying uses one client transaction with `SAVEPOINT reparse_row` per row: it updates date, amount, direction, payee, `dedupe_key`, category, `needs_review` and the parser metadata, moves the account's `last_import_fingerprint` if it pointed at the old key, and rolls back to the savepoint on a unique-key clash (counted as a collision). Unchanged rows that had no parser metadata are stamped with `parser_bank` / `parser_version` / `prev_balance`. Manual rows are never selected (`source IN ('statement','email')`).
- Limits: only trusted re-derivations are applied; rows from before migration 007 are recognised only when their raw text identifies the parser (SCB chunks, spreadsheets, emails); the preview is capped at 500 changes. `test/live/reparse_live.mjs` exercises it against a running API (section 9).

### 4.19 Categories, merchants and review: `routes/categories.js`, `services/merchant.js`, `services/categorize.js`

- `merchant.js`: `merchantKey(payee, rawText)` builds a stable lower-case key (reference segments and noise tokens stripped), `merchantLabel` for display, `isUsableMerchantKey` (an empty key `''` means unusable). Stored in `transactions.merchant_key` (migration 008, backfill with `scripts/backfill-merchant-keys.mjs`).
- `categorize.js`: order is user rules, then **history** (the user's earlier categorisation of the same merchant key, direction-aware), then `categoryHeuristics.js` keywords, else `needs_review`.
- `routes/categories.js`: list (with counts), create (emoji, kind, unique per user/kind/lower(name)), `PATCH`, `DELETE`. `defaultCategories.js` seeds the built-ins.
- `routes/transactions.js`: `review-count`, `review-groups` (uncategorised rows grouped by merchant key) and `review-groups/apply` (categorise a whole group, optionally creating a rule); `PATCH /:id/category` can apply to similar rows.
- `scripts/categorisation-eval.mjs` scores the pipeline on `categorisation-eval.data.json`; the data is synthetic, so the numbers are indicative only.
- Flutter: `features/categories/` (`categories_page.dart` at `/categories`, `review_merchants_page.dart` at `/review-merchants`, `category_picker`, `create_category_dialog`, `emoji_picker`).

### 4.20 Joint accounts, personal rows, transfers and balances

- **Joint accounts** (`routes/accounts.js`, `householdCore.js`): `joint-candidates`, `POST/DELETE /accounts/:id/link-joint` set a shared `joint_group_id` (migration 009). `householdTransactionsSql` collapses the copies of a joint account by date, amount, direction and payee, so a payee worded differently by each bank is not deduped.
- **Personal** (`PATCH /transactions/:id/personal`): sets `is_personal` and can remember the merchant in `personal_merchants`; `financial_accounts.default_personal` marks new rows personal. Personal rows are left out of household views; on a joint account only the marking partner's copy is hidden. `insertTransaction.js` applies both at insert.
- **Transfers** (`services/transfers.js`, `routes/transfers.js`): `detectTransferPairs` pairs opposite-direction rows of equal amount on different accounts within 2 days (`AUTO_WINDOW_DAYS`); `suggestTransfers` widens to 5 days for user confirmation; `looksLikeSelfTransfer` reads narration. Pairs share `transfer_pair_id` with `transfer_source` auto or manual; `setTransferFlag` toggles one row and a manual un-flag is not re-paired. `is_transfer` rows are excluded from dashboard totals, budgets and household views.
- **Account filter and balances**: `GET /transactions?accountId=`; `dashboard/summary` returns `byAccount` and `accountBalances`. `services/balances.js` records `balance_snapshots` with `source` (`import` from the last row's printed balance via `closingBalanceFromRows`, or `manual`; migration 010); routes in `routes/accountBalances.js` (`GET/POST /accounts/:id/balances`). Without a per-row balance the import records none.
- Flutter: `dashboard/bank_cards.dart`, `transactions/personal_dialog.dart`, `transfer_suggestions_dialog.dart`, the Transfer badge in `transaction_row_card.dart`, the joint picker in `accounts_page.dart`. These were not visually verified.

---

## 5. Ingestion pipeline end to end

```mermaid
flowchart TD
  A1[CSV file<br/>parsed in Flutter] -->|POST /imports/statement rows| IB
  A2[Excel file] -->|multipart| X[excelParser.js] --> IB
  A3[PDF file] -->|multipart| PD[pdfParser.js<br/>pdf-parse text, bank parsers] --> IB
  A4[Pasted or forwarded email] --> EP[emailParser.js] --> IB
  IB[importStatementBatch<br/>sort, watermark, plausibility] --> IT[insertTransaction<br/>category, dedupe key, INSERT]
  IT -->|23505| DUP[duplicate counted]
  IT -->|ok| T[(transactions)]
  IB --> W[update last_import_fingerprint]
```

### 5.1 The normalised row

Every parser outputs an `ImportRow` (documented as a JSDoc typedef in `rowUtils.js`):

```text
{ bookedAt: 'YYYY-MM-DD', amount: number > 0, direction: 'debit' | 'credit',
  payee?, note?, externalRef?, rawText?,
  bank?, parserVersion?, prevBalance?, balance?, confidence? }
```

The last five fields are parser provenance. `bank` is the parser id (`scb`, `hdfc`, `icici`, `sbi`, `axis`, `kotak`, `excel`, `email`, `legacy`), `prevBalance` / `balance` are the running balances around the row, and `confidence` says how the amount was decided: `chain` (agrees with the balance movement to the paisa), `movement` (taken from the balance movement), `printed` (printed amount that disagrees with the balance), `column` (column position only, no earlier balance), `explicit` (spreadsheet withdrawal/deposit cell), `heuristic` (line heuristics or a spreadsheet row without a balance check). Re-derivation from an email alert is reported as `email` by `reparseRow.js` only. `importStatementBatch` stores `bank`, `parserVersion` and `prevBalance` in `transactions.parser_bank` / `parser_version` / `prev_balance`.

Everything after the parser works only with this shape, which is why new bank formats only need a new parser.

### 5.2 `importStatementBatch` (`services/importBatch.js`)

Signature: `{ userId, accountId, rows, incremental = true, replace = false, source = 'statement' }`.

1. Verify the account belongs to the user (else throws an error with `status: 400`, which the routes turn into a 400 response).
2. Sort rows ascending by `bookedAt` (`localeCompare` on ISO dates; the sort is stable, so same-day rows keep file order), then run them through the private helper **`withOccurrences`**: rows with the same base fingerprint (user, account, date, amount, direction, payee or `externalRef`) get `occurrence` 0, 1, 2, … in file order, and each row carries its own `fingerprint` (the plain fingerprint for occurrence 0, otherwise the fingerprint with the `|#n` suffix, section 5.4). This is what lets two genuinely identical transactions in one file both be imported.
3. **Watermark.** If `incremental`, `replace` is false, and the account has `last_import_fingerprint`, find the first sorted row whose `fingerprint` equals it; start after it (`startIdx = idx + 1`). If no row matches, start from 0. With `replace` the watermark is ignored.
4. **Replace.** If `replace` and there are rows, the private helper **`removeEarlierStatementRows`** runs first: it deletes the account's transactions where `source = 'statement'` and `booked_at` is between the first and last `bookedAt` of the file (`DELETE … RETURNING`), and builds a map `date|direction|payee` to the list of category ids of the deleted rows that had one. The number of deleted rows becomes `replaced`. Rows from other sources (manual, email) are not touched.
5. For each remaining row:
   - if `isPlausibleTxnAmount(amount)` is false (not a finite number, <= 0, or above 999,999,999,999.99), count it in `rejected` and skip;
   - look up a carried-over category for the row (the first unused id under its `date|direction|payee` key; each id is used once);
   - call `insertTransaction` with that `categoryId` (when present, no rule/heuristic is run), the row's `occurrence`, and `rawText: row.rawText ?? row.note ?? row.payee`;
   - `inserted`: increment `inserted`, and `needsReview` if no category was resolved; `duplicate`: increment `duplicates`.
6. **Parser provenance.** For each inserted row that carries a `bank`, the batch remembers `(id, bank, parserVersion, prevBalance)`; after the loop one `UPDATE transactions … FROM unnest($1::uuid[], $2::text[], $3::int[], $4::numeric[])` writes `parser_bank`, `parser_version` and `prev_balance` (scoped to the user). If migration 007 has not been applied the update fails with Postgres error `42703` (undefined column), which is caught and ignored.
7. After that, set `lastFingerprint` to the `fingerprint` of the **last sorted row** (when there are rows) and store it in `financial_accounts.last_import_fingerprint`.
8. Return `{ inserted, replaced, duplicates, rejected, skippedBeforeWatermark, needsReview, processed, parsed }`.

The watermark only saves work and avoids re-inserting old rows after a user deleted them; the unique key is the real protection against duplicates, and it applies even when `incremental` is false. Because the fingerprint includes the amount, re-importing a statement whose amounts were corrected will not find the old watermark and will process every row, and the old wrong rows stay unless `replace` is used. `replace` is the supported way to correct rows an older parser got wrong: the file's date range is wiped for statement rows and re-imported, keeping manual category choices.

### 5.3 What the "Skip duplicates" switch really does

In the Import page the switch is labelled "Skip duplicates" and sent as `incremental`. It only controls the watermark skip (step 3). Duplicate rows are rejected by the database regardless. While "Replace my earlier import for these dates" is on, the Skip duplicates switch is shown off and disabled (the watermark is ignored in replace mode anyway).

### 5.4 `services/dedupe.js`

```js
const ref = externalRef || payee || '';
const suffix = occurrence > 0 ? `|#${occurrence}` : '';
const raw = `${userId}|${accountId}|${bookedAt}|${amount}|${direction}|${ref}${suffix}`;
return createHash('sha256').update(raw).digest('hex').slice(0, 32);
```

`occurrence` defaults to 0. `fingerprintFromRow` computes the same key from an `ImportRow` (including its `occurrence`), which is how the watermark and the stored `dedupe_key` stay comparable. Because the suffix is only added for occurrence > 0, keys of rows stored before this feature (all occurrence 0) are unchanged.

Consequences (all follow directly from the formula):

- Re-importing the same file is idempotent.
- The amount is part of the key. A row first imported with a wrong amount and later re-parsed correctly gets a different key, so it is inserted as a new row and the wrong one stays until deleted (or until the file is imported with `replace`).
- Two genuine identical transactions (same day, amount, direction, payee, no `externalRef`) **within one imported file** are both kept: the second gets occurrence 1 and a different key. Identical rows that arrive in *separate* operations (two imports, two emails, two manual entries) are all occurrence 0, so the later one is still counted as a duplicate and dropped. No parser currently sets `externalRef`.
- Editing a transaction does not change its stored `dedupe_key`.

### 5.5 `services/insertTransaction.js`

1. If the input has no `categoryId`, call `resolveCategory(userId, { payee, note, rawText }, direction ?? 'debit')`.
2. `needsReview = !categoryId`.
3. `dedupeKey = makeTransactionDedupeKey(userId, input)` (the input's optional `occurrence` is part of the key, section 5.4).
4. `INSERT … RETURNING id` with `payee`/`note` trimmed (empty becomes null) and `source` defaulting to `manual`.
5. On Postgres error code `23505` (unique violation) return `{ status: 'duplicate', dedupeKey }`; any other error is rethrown. Success returns `{ status: 'inserted', id, dedupeKey, categoryId }`.

---

## 6. Categorisation

### 6.1 Resolution order

`resolveCategory(userId, fields, direction)` in `services/categorize.js`:

1. **User rules.** Load the user's rules `ORDER BY r.priority DESC, r.created_at ASC`, joined to `categories` and restricted to categories whose `kind` equals `categoryKindForDirection(direction)` (`credit` gives `income`, anything else `expense`). A rule pointing at a category of the wrong kind is therefore ignored for that transaction. For each remaining rule, lower-case the needle and test `includes` against the payee (`payee_contains`), note (`note_contains`) or raw text (`raw_contains`). The first hit wins and returns its `category_id`.
2. **Built-in heuristics** (`resolveCategoryByHeuristic` in `categoryHeuristics.js`).
3. **No match** returns `null`, so the transaction is inserted with `category_id NULL` and `needs_review = true`. This includes credits that match nothing: they are never given an expense category, they go to the review queue.

### 6.2 `categoryHeuristics.js`

A fixed list of `{ slug, direction?, keywords[] }`. The haystack is `payee + note + rawText`, lower-cased. Entries are tried in list order and the first entry with a matching keyword whose category exists wins. The category lookup is by user, slug **and kind** (`income` for credits, `expense` for debits), so an expense-slug entry such as `transfer` cannot return an expense category for a credit. Only the `salary` entry has a `direction` (`credit`), so for a debit it is skipped.

| Slug | Direction | Example keywords |
|------|-----------|------------------|
| `salary` | credit only | amdocs, salary, payroll |
| `investment-out` | any | groww, nach dr, mutual fund, zerodha |
| `food-dining` | any | swiggy, zomato, restaurant, cafe, irctc |
| `groceries` | any | grocer, milk, bakery |
| `transport` | any | petrol, fuel, uber, metro |
| `health` | any | medico, pharma, hospital |
| `utilities` | any | jio, airtel, electric |
| `shopping` | any | amazon, flipkart, myntra |
| `entertainment` | any | netflix, spotify, bookmyshow |
| `fees` | any | atm withdrawal, card purchase, `purchase ` |
| `transfer` | any | `upi/`, `neft `, `imps `, transfer |
| `rent` | any | rent, housing, landlord |

The list order is the priority, so a specific merchant listed earlier beats a generic keyword listed later. Direction awareness: only `salary` is restricted by `direction`, but because the lookup also filters by category kind, the other entries (all expense-slug categories) simply find nothing for a credit, which then falls to the review queue.

### 6.3 `categoryValidation.js`

`assertCategoryMatchesDirection(userId, categoryId, direction)` loads the category (must belong to the user, else 400 `Invalid category`) and throws an error carrying `status: 400` if:

- the transaction is a **debit** and the category `kind` is not `expense` (message tells the user to use Transport, Food, etc.);
- the transaction is a **credit** and the category `kind` is not `income` (message tells the user to use Salary or Other income).

It is called by `POST /transactions`, `PATCH /transactions/:id` and `PATCH /transactions/:id/category`. The Flutter assign-category and add-transaction dialogs also filter the dropdown by kind, so the error is mostly a safety net.

### 6.4 Why salary shows under "Income by category", not "Spending"

A salary credit resolves (via the `salary` heuristic, credit only) to the `salary` category, whose kind is `income`. The spending query joins only expense-kind categories and debit rows, so the salary is excluded from "Spending by category". The income query joins income-kind categories and credit rows, so it appears under "Income by category" and in the **Received** total.

This is also why the `apply-all` direction fix mattered: without `direction`, the heuristic's `rule.direction !== direction` check compared `'credit'` against the default `'debit'`, so the salary rule never matched.

---

## 7. Parsers in detail

All parsers live in `apps/api/src/services/parsers/`.

### 7.1 `rowUtils.js`

| Export | Behaviour |
|--------|-----------|
| `normalizeDate(raw)` | Returns `YYYY-MM-DD` or `null`. Accepts: ISO `YYYY-MM-DD`; `DD Mon YYYY` (e.g. `02 Jun 2026`, month abbreviation case-insensitive); three-part dates split on `/` or `-` as `YYYY-MM-DD`, `DD-MM-YYYY`, or `DD-MM-YY` (two-digit year above 50 becomes 19xx, else 20xx); extra spreadsheet forms (see `parsing.reparse.test.js`, `normalizeDate: extra spreadsheet formats`); JS `Date` cells. Day-first is assumed for ambiguous forms |
| `MAX_IMPORT_TXN_INR` | `999_999_999_999.99`, the largest value `NUMERIC(14,2)` can hold |
| `isPlausibleTxnAmount(n)` | Finite number, `> 0`, `<= MAX_IMPORT_TXN_INR` |
| `parseAmount(raw)` | Strips commas, rupee sign, spaces and any non-numeric characters, `parseFloat`, returns the absolute value or `null` for NaN or non-positive |
| `directionFromText(text, amountRaw)` | Regex on the text: `cr`, `credit`, `credited`, `received`, `deposited` give `credit`; `dr`, `debit`, `debited`, `spent`, `paid`, `purchase` give `debit`. Otherwise a `-` in the raw amount means debit, `+` means credit, and the default is `debit` |
| `classifyHeader(h)` | Maps one header cell to a role (`date`, `valueDate`, `amount`, `withdrawal`, `deposit`, `combined` for "Withdrawal(Dr)/Deposit(Cr)" style columns, `balance`, `direction`, `payee`, `note`, `ref`) with whitespace and punctuation ignored, so `Withdrawal Amt.`, `Withdrawal Amount (INR)`, `Debit`, `Dr`, `Closing Balance`, `Txn Date`, `Tran Date`, `Transaction Remarks`, `Narration`, `Particulars` all work |
| `parseAmountCell(raw)` | `{ value, marker }` from `1,500.00`, `1,500.00(Dr)`, `-500`, numbers; the marker (`debit`/`credit`) comes from Dr/Cr text or a minus sign |
| `rowsFromTable(data, { prevBalance })` | Turns a spreadsheet-like table into rows (below) |
| `rowFromCells(row, map, prev, headerCells)` | Converts one table row into an `ImportRow` and returns the running balance; also used by the re-check |
| `rederiveFromTableRaw(rawText, prevBalance)` | Re-derives a spreadsheet row from its stored `@xl {json}` raw text |

**`rowsFromTable(data, { prevBalance })`** accepts either an array of arrays or an array of objects (objects are first converted to arrays with `objectsToArrays`, so both go through the same code and the object path now understands withdrawal/deposit/balance columns too).

1. **Header search.** The first of the first 40 rows whose cells map (through `classifyHeader`) to a usable header wins: a `date` column plus an amount source (`amount`, `withdrawal`, `deposit` or `combined`). Bank exports with title rows above the table therefore work. If no header is found, the first row is treated as data with a default layout (`date` = column 0, `amount` = 1, `payee` = 2).
2. **`rowFromCells`** per data row: the date goes through `normalizeDate` (rows with an unparseable date are skipped, which also drops header-like, blank and total lines). If a withdrawal or deposit value is present it decides amount and direction (both present: the larger wins) and the row is `explicit`. Otherwise the single `amount` / `combined` cell is used, with the direction from a direction cell (`directionFromText`) or from a Dr/Cr marker or minus sign in the cell.
3. **Balance check.** With a `balance` column and a previous balance: if the balance moved by exactly the amount, the *direction is taken from the movement* and the row is `chain`; if the amount is missing or unreadable the movement itself becomes the amount. Otherwise the direction falls back to `directionFromText` on the narration (`heuristic`).
4. `rawText` is `@xl {"h": [header cells], "r": [row cells]}` (cut to 1,800 characters), `prevBalance` and `balance` are carried on the row. This is what lets `rederiveFromTableRaw` rebuild the row later without the original file.

### 7.2 `emailParser.js`

`parseEmailAlerts({ subject, text, html })` joins subject, text and tag-stripped html into one body, then:

1. `parseSingleAlert(body)`: the first amount matched by `Rs.`/`INR`/`₹` followed by digits, or by `debited|credited|spent|paid [with|for|by] … digits`. Date: first `dd-mm-yy(yy)`/`dd/mm/yy(yy)` or ISO date, else **today (UTC)**. Direction from `directionFromText(body, …)`. Payee: `VPA: …` or `UPI-…`, else a capitalised phrase after `at`/`to`/`from`. `rawText` is the first 4000 characters.
2. If that produced at most one row, also scan line by line (`parseLine`, lines of at least 12 characters, amounts above 50,000,000 are ignored in this path), skipping lines already present.
3. At most 20 rows are returned.

### 7.3 `excelParser.js`

`parseExcelBufferDetailed(buffer)` is what the route calls (`parseExcelBuffer` is a thin wrapper that returns only the rows). It sniffs the bytes: ZIP (`PK`) or OLE2 signatures mean a real workbook (`cellDates: true`), anything else is CSV text, read as raw strings (`raw: true`) so `01/04/2023` is never reinterpreted as a US month/day date. It walks **every sheet** (no longer only the first), converts each to arrays and runs `rowsFromTable`; the first sheet that yields rows wins (arrays first, then objects as a fallback). The bank name comes from the 30 rows above the table (`detectBankFromSheetText`: SCB text or the `brand` pattern of any `BANK_FORMATS` entry, else `excel`). Rows are tagged `bank: 'excel'` and `parserVersion`. Returns `{ rows, bank, format: 'xlsx' | 'csv' }`; no rows gives `bank: 'unknown'`.

### 7.4 `pdfParser.js`

`parsePdfBuffer(buffer)` runs `pdf-parse` to get plain text, calls `parsePdfText(text)`, and returns `{ rows, bank, summary, detection, textPreview }` where `textPreview` is the first 500 characters (useful when parsing fails). (`pdf-parse` cannot open a password-protected file; the investments importer uses `pdfjs-dist` for that, see 4.17.)

`parsePdfText(text)` is synchronous and exported separately so tests can call it. It now works in three stages:

1. **Header-driven parse of the detected bank(s)** (`parseDetected`). `detectBanks(text)` (7.7) returns candidate banks sorted by score. For each one, in that order: `scb` goes to `parseScbStatement`, every other bank to `parseChainText(text, formatById(bank))` (7.6). A candidate is **accepted** when its table header was found and it produced at least 1 row, or, with branding only (no header), when at least 3 rows validated against the running balance (`stats.chain >= 3`). The first accepted candidate wins: `bank` is its id, and the return value carries its `detection` and a `summary` built by `buildParseSummary` (7.8).
2. **Legacy line heuristics**, only when no candidate was accepted. In order: `hdfc`, `icici`, `sbi`, `axis`, `generic`. The first one returning **at least 3 rows** wins; its rows are tagged `bank: 'legacy'`, `confidence: 'heuristic'` and the current `parserVersion`. The returned `bank` is the legacy parser's name (for example `axis`) while `summary.bank` is `legacy`.
3. **Last resort:** the generic line parser again with whatever it finds (`bank: 'generic'`), or `bank: 'unknown'` with no rows.

The legacy parsers are the old heuristics, kept as a fallback for layouts the header-driven parsers do not recognise:

| Parser | Gate (must match the text) | Line handling |
|--------|---------------------------|---------------|
| `parseHdfcText` | contains `hdfc` | lines with `hdfc`, `upi`, `neft`, `imps` or a `d/m/yy` date go to `parseBankLine` |
| `parseIciciText` | contains `icici` | lines with `icici`, `upi`, `debited`, `credited` |
| `parseSbiText` | `state bank`, `sbi`, `yono` or `sbiin` | `parseSbiLine` first (date + `amount Dr/Cr`), then `parseBankLine` |
| `parseAxisText` | `axis bank` or `axis` | lines with axis/upi/neft/imps/debited/credited or a date |
| `parseGenericTableText` | none | every line of 10+ characters through `parseBankLine` |

`parseBankLine` finds a date (numeric or `DD Mon YYYY`) and an amount (`1,234.56` with optional CR/DR, or `Rs./INR/₹ amount`), derives the direction with `directionFromText`, and uses the remaining text as payee. Each parser finishes with `dedupeRows`, which removes rows with identical date, amount, direction and payee within the file. Legacy rows carry no balance, so they are never validated and never re-derivable by the re-check (their `raw_text` is a single line, and `parser_bank` is `legacy`, which `rederiveRow` does not know).

The `axis` test in `parsers.test.js` shows the fallback in practice: "Axis Bank" branding with `Rs. … debited` lines and no table header is not accepted by stage 1 (no header, fewer than 3 chain rows), so the legacy Axis parser reads it.

### 7.5 `scbParser.js` deep dive (Standard Chartered savings statements)

#### Why PDF text is "glued"

`pdf-parse` returns the text of each table cell with no separators between columns. From the regexes and the test fixture in this repo, a statement row comes out like this:

- The **Date** and **Value Date** columns are printed back to back: `02 Jun 202602 Jun 2026`.
- The narration (which can span several lines), the cheque column, the amount column and the running balance are concatenated without spaces, e.g. `…SCBL003600120,550.00244,289.47`.
- Continuation lines of a narration appear on their own lines and have to be glued back onto the row above.

(This description is inferred from the parser code and the test fixture; I did not have the original PDF.)

The consequence is that the transaction amount cannot be found by "the last number on the line": digits from the narration or from the reference (`SCBL0036001`) run directly into the amount.

#### The pipeline in `parseScbStatement(text)`

`parseScbText(text)` is now a thin wrapper (`parseScbStatement(text).rows`). `parseScbStatement` returns `{ rows, stats, openingBalance, closingBalance }`, where `stats` counts how each row was validated (`chain`, `movement`, `printed`, `column`, `unreadable`) for the upload summary (7.8). The per-row work lives in the exported `deriveScbChunk(chunk, prevBalance)`, which the re-parse job reuses through `rederiveScbChunk(rawText, prevBalance)`; `scbBalanceCandidates(rawText)` returns the possible running balances printed at the end of a stored chunk.

1. **Gate.** Return an empty result unless the text contains `SCBL` followed by 7 digits (or "standard chartered") **and** the table header matches `SCB_TABLE_HEADER` (`Description Cheque`, `Deposit Withdrawal Balance`, or the glued `DepositWithdrawalBalance`, case-insensitive). Without the header the parser refuses to guess, so the next bank parser gets a chance.
2. **`collapseScbStatement(text)`** walks the lines. It drops blank lines and page furniture (`MR YASH…`, a lone `Date`/`Value`/`Balance`, lines starting `DescriptionCheque`, `Page  of N`). A line starting with the doubled date (`ROW_START`) begins a new chunk; any other line is appended to the current chunk with **no separator**. The result is one string per transaction. Note the filter for `MR YASH` is hard-coded to the account holder's name line.
3. For each chunk, read the booked date from the first date and take the rest as `body`.
4. **Balance forward.** A body containing `BALANCE FORWARD` is not a transaction: its trailing amount (`popBalanceFromEnd`) seeds `prevBalance`.
5. **`extractTxnAndBalance(body, prevBalance)`** (exported for tests), with **`extractFromBalanceMovement(body, prevBalance)`** (also exported) as the fallback when it returns `null`:
   - `popBalanceFromEnd` reads the running balance from the **right end**: the leftmost match of a grouped number `\d{1,3}(,\d{3})+\.\d{2}` anchored at the end, or else `\d{1,9}\.\d{2}`. Anchoring at the end and taking the leftmost valid start is what keeps the balance from swallowing digits to its left.
   - What remains is passed to `popWithdrawalOrDepositColumn`.
   - **Fallback:** if no amount candidate matches and `prevBalance` is known, `extractFromBalanceMovement` pops the balance and uses `|balance - prevBalance|` (rounded to paise) as the amount, with the rest of the body as the description. It returns `null` without a previous balance, without a readable balance, or when the movement is zero.
   - **Unreadable rows:** if both attempts fail, `prevBalance` is reset to the row's own trailing balance (or `null` if none can be read) instead of being left stale; if the amount is extracted but implausible, `prevBalance` is still advanced to the new balance. Either way the next row's delta is measured against the right balance.
6. **Direction** comes from the balance movement: `balance > prevBalance` is a credit, otherwise a debit; if the balance is unchanged, or there is no previous balance, it falls back to `directionFromText` on the description. Then `prevBalance` is advanced to the new balance.
7. **Confidence.** Each row is tagged: `chain` (the amount equals the balance movement to the paisa), `printed` (a printed candidate was accepted within the 3.5% tolerance but is not exactly the movement), `movement` (no candidate fit, the amount came from the balance movement) or `column` (no previous balance, so nothing to check against).
8. **Payee** is shortened by `shortenPayee` (below). `rawText` is the first **1,500** characters of the chunk (it was 500 before pass 6). The row also carries `bank: 'scb'`, `parserVersion`, `prevBalance` and `balance`.

#### Picking the amount: candidates and balance delta

`listWithdrawalDepositSuffixCandidates(s)` returns every plausible reading of the end of the remaining string, because the true boundary between narration digits and amount is ambiguous:

| Pattern at end of string | `kind` |
|--------------------------|--------|
| `SCBL` + 7 digits + `\d{1,2},\d{3}.\d{2}` | `scb` |
| `SCBL` + 7 digits + `\d,\d{3}.\d{2}` | `scb` |
| `\d,\d{3}.\d{2}` | `inr` |
| `\d{1,2},\d{3}.\d{2}` | `inr` |
| `\d{1,3}(,\d{3})+.\d{2}` | `grouped` |
| `\d{1,7}.\d{2}` | `plain` |

Candidates are de-duplicated by their raw matched text. Then `popWithdrawalOrDepositColumn`:

- **With a balance chain** (`prevBalance` known): compute `delta = |newBalance - prevBalance|`, choose the candidate whose value is closest to `delta`, and accept it only if the difference is within `max(0.05, delta * 0.035)`. Otherwise return `null` and the row is dropped. The 3.5% tolerance is in the code; the code does not say why that value was chosen.
- **Without a chain** (first row and no `BALANCE FORWARD`): prefer a candidate of kind `scb`; else accept the only candidate if there is exactly one; else `null`.

The real balance movement is the ground truth, so the amount is validated against arithmetic rather than against a guess about where digits end. When no candidate fits at all, the balance movement itself is used.

#### Worked example (the real bug)

Chunk body (after the dates): `…NACH DR IW:SCBL003600120,550.00244,289.47`, previous balance `264,839.47`.

1. Balance popped from the right: `244,289.47`. Remaining: `…SCBL003600120,550.00`.
2. Candidates from the remaining string:

| Candidate | Value | Kind |
|-----------|-------|------|
| `SCBL003600120,550.00` | 20,550.00 | `scb` |
| `20,550.00` | 20,550.00 | `inr` |
| `0,550.00` | 550.00 | `inr` |
| `120,550.00` | 120,550.00 | `grouped` |
| `550.00` | 550.00 | `plain` |

3. `delta = 264,839.47 - 244,289.47 = 20,550.00`.
4. The closest candidate is 20,550.00 (difference 0). `120,550.00` is off by 100,000 and is rejected. The balance went down, so the row is a **debit of 20,550.00**.

The unit test `extractTxnAndBalance reads Withdrawal column…` asserts exactly this. A second test shows the guard: with a previous balance of `100000` (delta 144,289.47 matches no candidate) the function returns `null`; with no previous balance it still returns 20,550 because the `scb` candidate is preferred.

#### The earlier failure mode, and why there is no amount cap

The first version matched the last two numbers on the row with a greedy pattern (`([\d,]+\.\d{2})([\d,]+\.\d{2})$`, visible in git history; commit `8571eaa` replaced it with balance-delta candidate picking). Because `[\d,]+` also matches the reference digits glued in front of the amount, the example row above was read as `003600120,550.00`, which `parseAmount` turns into 3,600,120,550.00: the "billions" bug. Values like that either landed in the table as nonsense or exceeded what `NUMERIC(14,2)` can store (the commit message for `8571eaa` cites the numeric overflow).

The history then went through a plausibility cap: `MAX_IMPORT_TXN_INR` was first set to the column bound, then lowered to 10,000,000 (1 crore) in commit `f4b7bf1` so that rows above it were rejected. That cap was **removed** when header-driven extraction arrived (commit `d2e35b3`):

- It rejected symptoms instead of fixing the cause. A misread such as 120,550 instead of 20,550 is far below any sensible cap and would pass it.
- A fixed cap also rejects legitimate large transactions (property payments, large transfers), which a personal finance tool must accept.

The current approach validates each amount against the running-balance arithmetic. `MAX_IMPORT_TXN_INR` now only guards the database column (999,999,999,999.99).

#### Payee shortening

`shortenPayee(description)` makes the narration readable. Checked in order: `UPI/<ref>/<name>/…` gives `<name>`; `ATM WITHDRAWAL` anywhere in the text gives `ATM withdrawal`; `PURCHASE <merchant> PUNE IN` gives the merchant (default `Card purchase`); text containing `GROWW PAY SERVICES` gives `GROWW (auto-debit)`; `NACH DR` (or `NACH  DR`) anywhere in the text gives `Indian Bank (NACH)` or `NACH debit`; starting with `NEFT ` extracts the name between the reference and `HSBC BANK`/`BATCHID:`/`/ACC/`; anything else is the first 120 characters after stripping a leading reference of 12 or more upper-case letters/digits. `tidyLabel` then inserts spaces at lower-to-upper case boundaries and caps the label at 80 characters. The `ATM WITHDRAWAL` and `NACH DR` patterns are no longer anchored to the start, so narrations that begin with a long reference number (as in the test fixture's Indian Bank row) still get the short label.

#### Known limits

- No header, no parse: statements whose table header is not found fall through to the other parsers.
- Chain dependence (reduced): a row whose amount fits no candidate now falls back to the balance movement, and a row that cannot be read at all resets the running balance, so neighbours are no longer dropped. A row whose trailing balance cannot be read is still skipped. I re-ran the fixture from the PDF test against the current code: it yields six rows (CAFE 100, `chain`; NACH 20,550, `printed`; GROWW 10,000, `chain`; `NEFT SALARY` as a 10,000 credit and the `PURCHASE` row as 20,786.88, both `movement`, because their glued amounts fit no candidate; ATM 2,500, `chain`). The upload summary for it reports `confidence: medium` and `reconciles: false`. The fixture's balance column is synthetic (the NACH row's balance does not follow from the CAFE row's), so those confidences and the non-reconciling total reflect made-up balances, not a real-statement result; the test only requires at least 3 rows.
- The tolerance means the accepted amount does not have to equal the balance change exactly: in the card purchase unit test the balance changes by 9,316.88 and the chosen amount is 9,066.88, which is within 3.5%.
- Hard-coded `MR YASH` line filter and Pune-specific purchase pattern.

### 7.6 `balanceChain.js` (shared engine for HDFC, ICICI, SBI, Axis, Kotak)

Exports `PARSER_VERSION = 2`. Every parsed row is stamped with it so the re-check can tell which parser produced a stored row. The engine reads statements whose table ends in `[Withdrawal | Deposit] + Balance` columns. PDF extraction either keeps columns apart (`1,500.00 51,234.12`) or glues them (`1,500.0051,234.12`, with narration digits in front), so every number at the end of a row is treated as a **candidate** and the running balance decides which one is the amount, the same idea as the SCB parser.

| Function | Behaviour |
|----------|-----------|
| `suffixAmountCandidates(text, { allowZero })` | Every suffix of the text (within the last 26 characters) that reads as an amount (`1,23,456.78` or `1,234.56` or `12.34`). Candidates that start at a boundary (not preceded by a digit, comma, dot or slash, or right after a date) come first; a candidate with a leading zero is rejected. Zero is rejected unless `allowZero` (balances can be zero) |
| `stripMarker(text)` | Pulls a trailing `(Dr)` / `Cr` marker off the text and returns it as `debit` / `credit` (Kotak, SBI, overdrawn balances) |
| `resolveTail(text, prev, { junkTail, exactOnly })` | Reads `[amount] + balance` from the end of a row. With a previous balance: for every balance candidate (and for the amount text with or without a trailing `0.00` / `-` placeholder for the empty column) it looks for an amount candidate equal to `abs(balance - prev)` in paise: method `chain`, direction from the movement. If none, and not `exactOnly`: the nearest balance, then a `printed` amount (a boundary candidate that disagrees with the movement, direction from its marker or the movement) or, with none printed, the movement itself (`movement`). A balance equal to the previous one gives `balance-only` (no amount). Without a previous balance: `column`, the first boundary candidate, direction only from a marker |
| `guessDirection(desc)` | Used only when neither movement nor marker gives a direction: credit words (`salary`, `refund`, `interest`, `cashback`, `NEFT CR`, `UPI CR`, `BY`, …) else `directionFromText` |
| `matchRowStart(line, cfg)` | Row start = a date token (`dd/mm/yy[yy]`, `dd-mm-yyyy`, `1 Apr 2023`, `01-Apr-2023`), optionally preceded by a serial number (`cfg.serial`, ICICI) and followed by a value date. With a serial the second date is the booked date |
| `chunkStatementLines(text, cfg)` | Splits the text into row chunks (date line plus continuation lines) and `opening` markers (`Opening Balance`, `B/F`, `Brought Forward` lines ending in an amount). Repeated table headers (`isHeaderLine`), page noise (`Page 1 of 3`, `***`, "computer generated") and the bank's `endLine` pattern switch to an "ignoring" state until the next dated row, so footers and page headers never glue onto a narration. A line that is only a date (a value date on its own line) is appended to the current row rather than starting a new one |
| `deriveRowFromLines(cfg, lines, prev)` | One chunk to `{ kind: 'row' \| 'opening' \| 'unreadable', row?, balance, prevUsed }`. First tries every prefix of the chunk (last line first) with `exactOnly` so a chain match anywhere wins (this is what handles "amounts on the first line, narration continues" and "narration wrapped, amounts on the last line"), then without `exactOnly`. Rejects implausible amounts (`isPlausibleTxnAmount`). The description is cleaned and `payeeFromNarration` (7.8) makes the payee. `confidence` is the `resolveTail` method |
| `parseChainText(text, cfg)` | Whole statement: opening balance from `cfg.summaryOpening` (HDFC reads the "Opening Balance … Closing Bal" summary box) or an opening marker; per row `deriveRowFromLines`, running balance carried forward; an unreadable row resets the running balance to its own trailing balance (or `null`) rather than leaving it stale; if the first row only validates without the summary balance, it is re-derived with no previous balance. Returns `{ rows, stats, openingBalance, closingBalance }`. `rawText` is `clipRawText(lines)`, at most 1,500 characters (the first 300 and the tail when it has to be cut) |
| `rederiveFromChunk(cfg, rawText, prevBalance)` / `balanceCandidatesFromChunk(cfg, rawText)` | The re-parse job's entry points: re-derive one stored chunk, and list the possible printed balances of a stored chunk (glued text can be ambiguous; the next row's chain decides) |

Amounts are never capped here; only `isPlausibleTxnAmount` (the `NUMERIC(14,2)` bound) applies (a crore-sized row has a test).

### 7.7 `bankFormats.js` (layouts and detection)

`BANK_FORMATS` has one entry per bank: `id`, `label`, a `brand` regex (name or IFSC prefix such as `HDFC0…`, `ICIC0…`, `SBIN0…`, `UTIB0…`, `KKBK0…`), `headerSets` (lists of compacted header words, with `needsBrand` for generic-looking headers), `headerTokens` (words used to recognise repeated headers), an `endLine` pattern, and optional extras: `serial: true` (ICICI "S No."), `junkTail` (Axis "Init. Br" column), `summaryOpening` (HDFC).

| Bank | Header word sets (any one) | Notes |
|------|---------------------------|-------|
| `hdfc` | narration + withdrawalamt + closingbalance; narration + chqrefno + depositamt | opening balance from the statement summary |
| `icici` | transactionremarks + withdrawalamount + depositamount; transactionremarks + chequenumber + balance; and two Transaction Date / Debit / Credit / Balance layouts that need the brand | `serial: true`; empty columns print `0.00` |
| `sbi` | txndate + valuedate + description + debit + credit + balance; txndate + description + refno + debit + credit; details + refno + debit + credit + balance (needs brand) | |
| `axis` | trandate + chqno + particulars + debit + credit + balance; particulars + debit + credit + balance + initbr | `junkTail` drops the branch code after the balance |
| `kotak` | narration + chqrefno + withdrawaldr + depositcr; narration + withdrawal + deposit + balance (needs brand) | `(Dr)` / `(Cr)` markers. **The Kotak header words are assumed**, not taken from a real statement |

`detectBanks(text)` scores each bank: brand present = +1, header set present = +2 (header matching ignores case, whitespace and punctuation). SCB is detected the same way (`SCBL\d{7}` or "standard chartered" for the brand, its own header regex). It returns `{ bank, label, score, brand, header, layout }` sorted by score; `layout` is `<bank>-<n>` for the matching header set. A bank needs the brand or the header to appear at all. `detectBank` returns the best one. `BANK_LABELS` maps ids to display names (also `generic`, `excel`, `email`, `unknown`) and `formatById(id)` looks up a format.

**What was and was not verified.** These layouts follow publicly known column layouts and are exercised with synthetic statements (`test/parsing.fixtures.js` renders spaced and glued text, wrapped narrations and page breaks). No real HDFC, ICICI, SBI, Axis or Kotak statement was available, so how `pdf-parse` actually emits those PDFs is unverified. Only the SCB parser was built against a real statement.

### 7.8 `narration.js`, `summary.js` and `reparseRow.js`

- **`payeeFromNarration(description)`** turns bank narrations into a short label. It strips a glued cheque/reference prefix, then recognises: ATM / NFS / cash withdrawal (`ATM withdrawal`), interest credit, `UPI` (first field that is not an IFSC, a reference number, a VPA or a note word like `Payment`; falls back to the VPA's local part, else `UPI payment`), IMPS / `MMT/` (`IMPS transfer`), NEFT / RTGS, ACH / NACH / ECS (`Auto-debit (ACH)`), `POS` (card number masks stripped), bill payments, cheques; anything else has leading references and trailing reference numbers removed. Labels are capped at 80 characters with lower-to-upper case boundaries spaced.
- **`buildParseSummary({ rows, bank, detection, stats, openingBalance, closingBalance, format })`** produces the object shown on the upload preview: `bank` and `bankLabel`, `detectedBy { brandText, tableHeader, layout }`, `confidence`, `parsed`, `debits` / `credits` (count and total, summed in paise), `firstDate` / `lastDate`, `openingBalance` / `closingBalance`, `balanceChecked` (`chain` rows), `balanceMismatches` (`movement` + `printed`), `withoutBalanceCheck` (`column`), `unreadable`, `reconciles` and `warnings[]`. `reconciles` is `true` when opening + credits - debits equals the closing balance, `false` when it does not, `null` when either balance is unknown (the opening balance falls back to the first row's `prevBalance`, then to the first row's balance minus its own movement). Warnings cover unreadable rows, balance mismatches, rows without an earlier balance, a non-reconciling total and an unrecognised layout (`generic` / `legacy`). `confidence` is `high` when at least 90% of the rows are chain-checked and the total does not fail to reconcile, `medium` when at least half are chain-checked or mismatched, else `low`.
- **`reparseRow.js`** is described in 4.18 (`inferParserBank`, `balanceCandidatesFromRaw`, `rederiveRow`). It dispatches to `rederiveScbChunk`, `rederiveFromTableRaw`, `rederiveFromChunk` or the email parser, and marks a result `trusted` only for a `chain` confidence, explicit spreadsheet columns, or an email re-read.

### 7.9 The DATE fix, from the parsers' side

The `bookedAt` values every parser produces are `'YYYY-MM-DD'` strings (`normalizeDate`), and since pass 6 the database layer hands `DATE` columns back in the same form (`types.setTypeParser(1082, …)` in `src/db.js`, explained in 4.2). Before that, a date read back from Postgres became a JS `Date` at local midnight and was serialised one day early for a server in IST. The parsers themselves did not need to change.

---

## 8. Inbound email

### 8.1 Per-user address

`inboundAddressForToken(token)` returns `alerts+<token>@<INBOUND_EMAIL_DOMAIN>` (default domain `alerts.expense-tracker.local`). The token is 32 hex characters generated at registration (`generateInboundToken`) and stored in `users.inbound_email_token`. `ensureUserInboundToken` creates one for older users who lack it. The Import page's Email tab shows the address through `GET /imports/inbound-email`.

### 8.2 Choosing the target account: `resolveEmailTargetAccount(userId, preferredAccountId)`

Fallback order:

1. `preferredAccountId` if given and owned by the user (the paste endpoint passes `accountId` from the UI).
2. `users.email_default_account_id` if set and still owned.
3. The user's **oldest account with `purpose = 'expense'`**.
4. `null`, which the callers turn into an error (400 for paste, 409 for the webhook).

### 8.3 The webhook (`routes/webhooks.js`)

`POST /webhooks/inbound-email` is meant to be called by a mail forwarder (Mailgun, a Cloudflare Email Routing worker, etc.; see `INBOUND_EMAIL_SETUP.md`).

1. **Secret.** `secret = req.query.secret || req.headers['x-webhook-secret']`. If `INBOUND_EMAIL_WEBHOOK_SECRET` is non-empty and does not match, return 401. If the env var is empty the check is skipped, so anyone can call the endpoint (development only).
2. Validate the JSON payload (`from`, `subject`, `text`, `html`, `to`, `recipient`, all optional).
3. **Find the user.** `extractTokenFromRecipient` lower-cases the string and matches `alerts\+([a-f0-9]{32})@`; it tries `to || recipient`, then `req.query.token`. Because the same regex is applied, the `token` query parameter must also look like `alerts+<token>@…`; a bare token would not match. Unknown token returns 404.
4. `parseEmailAlerts`. If no rows: write an `email_ingest_log` row with zero counts and return `{ ok: true, inserted: 0, parsed: 0, message: 'No transactions parsed' }`.
5. `resolveEmailTargetAccount(user.id, null)`; none returns 409.
6. `importStatementBatch` with `incremental: true`, `source: 'email'`.
7. Log to `email_ingest_log` (`from_address`, `subject`, first 500 characters of the body, `parsed_count`, `inserted_count`) and return `{ ok: true, …result, rowsDetected }`.

---

## 9. Tests

All API tests use Node's built-in test runner (`node:test` and `node:assert/strict`). There are **120 tests in 7 files** (`npm run test` runs `node --test test/*.test.js`, and all 120 passed under Node 22.14.0 with the API running on `:4000`). The runner needs Node 18 or newer; with the Node 14 that is the default in this machine's shell it fails with `bad option: --test`.

| File | Tests | Needs |
|------|-------|-------|
| `parsers.test.js` | 14 | nothing (pure functions) |
| `parsing.banks.test.js` | 36 | nothing |
| `parsing.reparse.test.js` | 21 | nothing |
| `period.test.js` | 4 | nothing |
| `household.test.js` | 10 | nothing |
| `investments.test.js` | 23 | nothing (fixtures; mocked `fetch` for AMFI) |
| `household.live.test.js` | 12 (1 top-level test with 11 subtests) | the running API and its Postgres; skips itself when `GET /health` is unreachable |

Supporting files: `parsing.fixtures.js` (synthetic statement renderers, not a test file), `fixtures/investments/` (CAS and broker samples) and `live/reparse_live.mjs` (a manual script, **not** part of `npm test`).

`parsers.test.js` (14 tests: the original 12 plus 2 for the SCB fallback):

| Test | What it checks |
|------|----------------|
| `normalizeDate handles DD/MM/YYYY and ISO` | `24/10/2026` becomes `2026-10-24`; ISO unchanged |
| `parseAmount strips INR formatting` | `1,234.50` and `₹ 450` |
| `parseEmailAlerts extracts HDFC-style debit` | amount 450, debit, date `2026-10-24` from a sample alert |
| `rowsFromTable maps header row` | Date/Amount/Description header |
| `rowsFromTable maps Deposit and Withdrawal columns` | credit from Deposit, debit from Withdrawal |
| `parsePdfText SBI Dr/Cr lines` | bank detected as `sbi`; debit/credit from `Dr`/`Cr` |
| `normalizeDate parses DD Mon YYYY` | `02 Jun 2026` |
| `extractTxnAndBalance reads Withdrawal column…` | the 20,550 worked example |
| `extractTxnAndBalance without balance chain…` | `scb` candidate preferred without a chain; `null` when a wrong chain is supplied |
| `parsePdfText SCB uses Deposit/Withdrawal/Balance header layout` | bank `scb`, at least 3 rows, a row of exactly 20,550 and never 120,550 |
| `extractTxnAndBalance handles card purchase and ATM` | 9,066.88 purchase (accepted through the 3.5% tolerance, balance change 9,316.88) and 2,500 ATM (exact balance change) |
| `parsePdfText Axis generic lines` | bank `axis`, at least 3 rows |
| `extractFromBalanceMovement uses the balance delta…` | `UPI/1/CAFE8,766.00` with previous balance 10,000 gives amount 1,234 and balance 8,766; `null` without a previous balance |
| `parseScbText keeps following rows when one row has no readable amount column` | a row with no amount column is read via the balance movement (1,234 debit) and the next row (100) is still parsed; 2 rows total |

`period.test.js`:

| Test | What it checks |
|------|----------------|
| `resolvePeriod month, year and all` | `2026-12` gives `2026-12-01`..`2027-01-01`; year 2025 gives `2025-01-01`..`2026-01-01`; `all` gives null bounds |
| `resolvePeriod defaults and unbounded mode` | default kind `month`; `defaultKind: null` gives kind `null`; `period=year` with `month=2024-05` gives year `2024` |
| `periodClause adds only the bounds that exist` | year range adds two params and the expected `>= $2::date AND … < $3::date` SQL; `all` adds nothing |
| `dedupe key differs per occurrence but occurrence 0 matches the legacy key` | `occurrence: 0` equals the key without it; occurrence 1 differs |

`parsing.banks.test.js` (36 tests). `parsing.fixtures.js` renders synthetic HDFC, ICICI, SBI, Axis and Kotak statements from one list of sample transactions, in spaced and glued form, and `checkBank` asserts for every row: date, amount, direction and balance equal the source item, `bank` is right, every row's confidence is `chain`, `summary.balanceChecked` equals the row count, the statement reconciles, and opening and closing balances match.

| Test group | What it checks |
|------------|----------------|
| `HDFC / ICICI / SBI / Axis / Kotak` × `spaced` / `glued` (22) | Single-line rows; narration wrapped with the amounts on the last line; amounts on the first line with the narration continuing; page breaks with repeated headers (HDFC); ICICI S No. layout with `0.00` in the empty column, ICICI Debit/Credit layout, repeated headers; SBI with `DD Mon YYYY` and `DD-MM-YYYY` dates; Axis with the Init. Br column ignored; Kotak with `(Dr)` / `(Cr)` markers |
| `ICICI without an opening row…` | the first row is still found and the rest are chain-validated |
| `glued amounts that look like Indian digits…` | the balance, not the digit shape, decides |
| `unreadable amount falls back to the balance movement` / `printed amount that disagrees…` | `movement` and `printed` confidences, counted in the summary as mismatches |
| `never caps amounts: crore-sized rows parse` | a 98,765,432.10 row |
| `suffixAmountCandidates…`, `detectBanks…`, `payee extraction…` | boundary-first candidates and leading-zero rejection; brand vs header detection (header-only Axis works, a generic Debit/Credit header alone is not attributed, HDFC beats an SBI IFSC in a narration); UPI payee names |
| `HDFC: value date and amounts on their own line…`, `rows with an unreadable amount column keep neighbours intact…`, `overdrawn balance with Dr marker…` | chunking edge cases |
| `statement without header text but with bank branding…` | branding plus a verifiable chain (3+ rows) is accepted without the header (`detectedBy.tableHeader === false`) |
| `unrelated text with dates is not mistaken for a bank statement` | an invoice gives `bank: 'unknown'` and no rows |
| `upload summary: bank, totals, reconciliation` | label, parsed count, first/last date, `confidence: high`, debit + credit counts, no warnings |

`parsing.reparse.test.js` (21 tests):

| Test | What it checks |
|------|----------------|
| `re-deriving stored rows reproduces the import (…)` × 7 | every bank/layout combination: `rederiveRow` on each stored `rawText` with the previous row's balance gives back the imported amount and direction, trusted |
| `without a previous balance a re-derived chain row is not trusted` | `trusted` needs a validated chain |
| `SCB rows: legacy raw text…` | with no stored `prev_balance`, the previous balance comes from the neighbour chunk; the 120,550 / 20,550 amount is re-derived, trusted |
| `evaluateRow: …` (3) | an older parser's 120,550 becomes a trusted 20,550; unchanged rows are stamped and unverifiable differences skipped; `includePayee: false` leaves the payee alone |
| `email rows are re-read without touching the date` | |
| `assignDedupeKey: …` | scheme matches the importer, look-alikes take the next occurrence, same-text rows collide |
| `classifyHeader…`, `rowsFromTable: …` (3), `Excel .xlsx…`, `spreadsheet rows can be re-derived…`, `normalizeDate: extra spreadsheet formats` | the spreadsheet side: header names, title rows above the table, movement-derived amount, real date cells vs `dd/mm` CSV, `@xl` re-derivation |

`household.test.js` (10 tests, pure): invite code shape, normalisation and the `ABCD-EFGH` display form; the injected random source; seven-day expiry; invite status precedence and redeemability; the six-member cap; `resolveShareUpdate` derives the household from membership and never from client input; `sharedAccountsSql` encodes all three consent conditions and rejects unsafe parameters; `isAccountShared` as an oracle; `buildNetWorth` per account and member; `budgetStatus` thresholds.

`investments.test.js` (23 tests, pure plus fixtures): `parseNumber` (Indian grouping, `Rs`, parentheses, dashes), `parseDateLoose` and ISIN helpers, `importKeyFor`, `detectCasType`; CAMS/KFintech CAS (folios, ISIN, closing units, NAV, cost, market value; transaction lines and the summary table ignored); `solveHoldingNumbers`; NSDL/CDSL CAS (equities, ETF, bond, CDSL account, MF folio section); unrecognised text gives a warning and no holdings; broker files (Zerodha Kite, Zerodha Console with preamble and pledged quantities, Groww with summary preamble and a zero-quantity row, a generic table, ICICI-Direct-style header synonyms with a broker hint, a workbook whose Combined sheet is ignored); AMFI (both layouts, `matchAmfi` ISIN first, mocked download with cache and clear errors); `planHoldings` (new, update, unchanged, older-statement skip, manual adoption); `itemsToLines`; and the PDF tests (a password-protected PDF: required, wrong, correct; an unprotected PDF). The PDFs come from `fixtures/investments/make_cas_pdf.py`, so the password path is verified against a **self-made** encrypted file, not a real CAS.

`household.live.test.js` (live) talks HTTP to the API (`API_URL`, default `http://localhost:4000`) and uses the database pool directly to delete the temporary users it creates (`hhlive<timestamp>-<label>@example.test`) after the run. Its subtests: create, invite, join, single use, revoke, expiry and roles; share validation; merged summary equals hand-computed sums and hides unshared data; the shared transactions list (paging, filters, no private rows); merged net worth counts shared accounts only; non-members get 404; unsharing removes the account from household views immediately; a stale flag of a non-member never leaks; budgets (owner writes, members read, spent counts shared accounts only); leave and removal clear sharing, owner transfer and delete; the six-member cap.

`test/live/reparse_live.mjs` is a manual end-to-end check of `POST /imports/reparse` (Node 22, API on `:4000`, `DATABASE_URL` in `.env`): it registers a user, inserts rows as an older parser would have stored them (including a duplicate-source row and a manual row), checks auth and validation (401, 400), that a dry run reports the expected changes and collisions and writes nothing, then applies it and checks the stored amount, direction, category handling, `parser_bank` / `parser_version` / `prev_balance`, the recomputed `dedupe_key`, that the manual row is untouched and that a second run changes nothing. It finishes with a spreadsheet upload (an HDFC-style CSV) to check bank detection in the preview, the persisted parser metadata and that a re-check leaves those rows unchanged. It deletes its user afterwards. It is not run by `npm test`, and I did not run it in this documentation pass.

Run:

```bash
cd apps/api
npm run test      # node --test test/*.test.js
node test/live/reparse_live.mjs   # manual, needs the API running
```

Not covered by automated tests: most routes' SQL (apart from the live household test), `importBatch` including `replace` and `withOccurrences`, `insertTransaction`, categorisation, the `reparse.js` apply path (only the manual script), and all Flutter code (`apps/flutter/test/widget_test.dart` is a placeholder). None of the parsers or importers have been run on a real bank statement, real CAS or real broker export other than the SCB statement and the single AMFI download.

---

## 10. Flutter app

Location: `apps/flutter/lib`. State management is deliberately light: `provider` for two app-wide objects, plain `StatefulWidget` state for everything else. No code generation.

### 10.1 `main.dart`

1. `WidgetsFlutterBinding.ensureInitialized()`.
2. Create `ApiClient()` and `AuthState(api)`; `await auth.bootstrap()` (so the first frame already knows whether the user is logged in).
3. `runApp(ExpenseTrackerApp(auth, api))`.
4. `ExpenseTrackerApp` builds the router once (`createRouter(auth)`), provides `Provider<ApiClient>` and `ChangeNotifierProvider<AuthState>`, and uses `MaterialApp.router` with `AppTheme.light()`.

Pages obtain the API with `context.read<ApiClient>()`.

### 10.2 `core/api/`

- **`api_config.dart`**: `ApiConfig.baseUrl` from `--dart-define=API_BASE`.
- **`api_client.dart`**:
  - `get`, `post`, `put`, `patch`, `delete` return `Map<String, dynamic>`; a JSON list body is wrapped as `{'data': list}`. `getList` expects a JSON array and throws `ApiException('Expected list response')` otherwise.
  - JSON requests set `Content-Type` and, when a token is set, `Authorization: Bearer`.
  - `_decode`: 2xx returns the body; otherwise it throws `ApiException` using `body['error']`. A non-JSON body gives `Invalid server response (status)`.
  - `formatApiError` turns the server's error into a single readable string. It understands plain strings and the zod `flatten()` shape (`fieldErrors` first message, else `formErrors`).
  - `getListWithTotal(path)` returns a record `(items, total)`: the decoded JSON array plus the `X-Total-Count` header (`res.headers['x-total-count']`, falling back to the array length when absent). Used for paginated transaction lists.
  - `uploadStatementFile(endpoint, fileName, bytes, accountId, incremental, replace, dryRun)` sends a multipart request with fields `accountId`, `incremental`, `replace`, `dryRun` and the file part named `file`.
  - `uploadMultipart(endpoint, fileName, bytes, fields)` is the generic version: one `file` part plus any text fields. The investments import uses it for `password`, `brokerHint`, `accountId` and `dryRun`.
  - `ApiException` now has an optional machine-readable `code` (`ApiException(message, {code})`), filled from the response body's `code`. The investments import dialog switches on `PDF_PASSWORD_REQUIRED` / `PDF_PASSWORD_INCORRECT` to show the error under the password field instead of as a general error.
  - There is no global handling of 401: an expired token just makes calls fail until the user signs out and in again.

### 10.3 `core/auth/auth_state.dart`

A `ChangeNotifier` holding `_user` (a map) and `_loading`.

- `bootstrap()`: read `expense_token` from `shared_preferences`; if absent, finish as logged out. Otherwise set it on the `ApiClient` and call `GET /me`; on any failure remove the token and log out.
- `login` / `register`: call the API, then `_persistSession` stores the token, sets it on `ApiClient`, stores `{ id, email, displayName }`, and notifies listeners.
- `logout`: remove the token, clear the client token and user.

`isAuthenticated` is simply `_user != null`.

### 10.4 `router/app_router.dart`

`createRouter(auth)` returns a `GoRouter`:

- `refreshListenable: auth` re-evaluates `redirect` whenever login state changes.
- `redirect`: while `auth.loading`, do nothing; unauthenticated users anywhere except `/login` and `/register` go to `/login`; authenticated users on those two go to `/`.
- Routes `/login` and `/register` sit outside the shell. Everything else is inside one `ShellRoute` whose builder wraps the page in `AdaptiveShell` (passing the display name and a sign-out callback that calls `auth.logout()` then `context.go('/login')`).
- Shell routes: `/` Dashboard, `/transactions`, `/accounts`, `/budgets`, `/household`, `/net-worth`, `/import`, `/rules`.
- `/transactions` reads query parameters and builds `TransactionsPage(key: ValueKey(state.uri.toString()), initialPeriod: Period.fromQuery(q), initialCategoryId: q['categoryId'], initialCategoryName: q['categoryName'], initialReviewOnly: q['needsReview'] == 'true')`. The `ValueKey` on the full URI is what makes the page rebuild its state (and re-run `initState`/`_load`) when navigation changes only the query string.
- `errorBuilder` shows `Not found: <uri>`.

### 10.5 `core/layout/`

**`breakpoints.dart`**

| Tier | Width | Content max width | Horizontal padding (`AdaptiveContent`) |
|------|-------|-------------------|-----------------------------------------|
| `compact` | up to 839 | 600 | 16 |
| `medium` | 840 to 1199 | 960 | 24 |
| `expanded` | 1200 and up | 1280 | 24 |

`layoutTierOf(context)` maps `MediaQuery` width to a tier. `AdaptiveContent` centres its child at the top, caps the width per tier, and pads (`top 20`, `bottom 40`). `ScrollableTableFrame` is a helper for wide tables; it is currently not used by any page.

**`adaptive_shell.dart`**

- `shellDestinations` (8 entries, in this order): Dashboard `/`, Transactions `/transactions`, Import `/import`, Accounts `/accounts`, Budgets `/budgets`, **Household `/household`**, Rules `/rules`, Net worth `/net-worth`.
- `_selectedIndex(location)` matches by `startsWith` (and exactly `/` for the dashboard) and **falls back to index 0** for an unknown location.
- Compact: `Scaffold` with an `AppBar` (title = selected label, sign-out icon) and the bottom **`_CompactNav`**. Eight items do not fit on a phone, so the bar shows three primary destinations (`_primaryPaths`: Dashboard, Transactions, Import) plus a fourth **More** item. Tapping More opens a modal bottom sheet (`showModalBottomSheet`, drag handle) with a `ListTile` for each remaining destination (Accounts, Budgets, Household, Rules, Net worth; the current one is highlighted), and tapping a tile closes the sheet and `context.go`s there. When the current page is one of the five, the More item is the selected one. Medium and expanded widths are unchanged and still list all eight in the side nav.
- Medium/expanded: a custom `_SideNav` (listing all eight destinations; replaced Flutter's `NavigationRail`, whose extended mode right-aligned labels away from icons). Expanded (`extended: true`, 248px): logo + app name, full-width `_NavItem` rows (icon + left-aligned label, tinted pill when selected), and a footer with user avatar, name and sign-out. Medium (`extended: false`, 76px): logo and the same items icon-only with tooltips, and a sign-out icon button in the footer.
- The body is wrapped in `SelectionArea` so text can be selected and copied on web.

### 10.6 `core/theme/`

- **`app_theme.dart`**: `AppTheme.light()` builds a Material 3 theme from seed teal `0xFF0D9488`, DM Sans via `google_fonts`, a slate scaffold background, flat bordered cards with radius 16, 12-radius buttons and inputs, and navigation themes.
- **`spacing.dart`**: `kSpaceSection = 28`, `kSpaceBlock = 20`, `kSpaceTight = 12`, `kSpaceListTop = 16`.

### 10.7 `core/utils/`

| File | Contents |
|------|----------|
| `format_inr.dart` | `formatInr(value)` with `NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0)` (no paise shown); `currentMonthKey()` returns local `YYYY-MM` |
| `json_parse.dart` | `asNum` / `asString` tolerant converters (Postgres numerics can arrive as strings) |
| `display_text.dart` | `formatPayeeLabel(raw, maxLen)` collapses whitespace/newlines, truncates with an ellipsis, returns an em dash for empty |
| `csv_statement_parser.dart` | Client-side CSV parser. Requires `date` and `amount` header columns; optional `direction`, `payee` (or `description`), `note`. Amount is made absolute; direction from the direction column (starts with `c`, or `in`/`income`, means credit) or the sign of the amount. Dates: ISO or `d/m/yyyy`-style (it does not understand `DD Mon YYYY`). Returns a list of maps in the server's row shape |

### 10.8 Shared widgets (`core/widgets/`)

| Widget | File | What it does |
|--------|------|--------------|
| `PageHeader` | `page_header.dart` | Title, optional subtitle, action buttons. On non-compact widths actions sit to the right in a `Row`; on compact they wrap below. Bottom padding `kSpaceBlock` (wide) or 16 |
| `PageSection` | `page_section.dart` | A titled block with optional subtitle and child, `bottomGap` defaulting to `kSpaceSection` |
| `EmptyState` | `empty_state.dart` | Card with an icon, title, optional message and action |
| `Period` / `PeriodKind` / `formatMonthKey` | `core/models/period.dart` (model, not a widget) | `Period` is one of month (`YYYY-MM`), year (`YYYY`) or all time. `Period.fromQuery(map)` parses router query parameters (explicit `period` wins; otherwise `month`, then `year`, else the current month). `toParams()` / `toQuery()` give `period=month&month=…`, `period=year&year=…` or `period=all` for API calls and URLs; `label` gives `Oct 2026`, `2026` or `all time`; `switchTo(kind, latestMonth, latestYear)` changes kind while keeping context (month to its year; year to the current month when it is the current year, else the latest month with data; anything to all). `formatMonthKey('2026-06')` returns `Jun 2026`. Mirrors `resolvePeriod` in the API |
| `PeriodBar` | `period_bar.dart` | "Time range" label with a `SegmentedButton` (Month / Year / All time), then up to 8 month `FilterChip`s plus a "Choose another month…" `ActionChip` (month), year `FilterChip`s (year), or an explanatory sentence (all time), and a "Showing: …" line. Inputs: `period`, `onChanged`, `availableMonths`, `availableYears` (from the summary response). Used by Dashboard and Transactions |
| `MonthChipBar` | `month_chips.dart` | Month-only version, now used by Budgets only: "Viewing month" label, up to 8 `FilterChip`s (the selected month plus months from `activeMonths`, newest first), a "Choose another month…" `ActionChip`, and a "Selected: …" label. Static `formatMonthLabel('2026-06')` returns `Jun 2026` and is reused by pages |
| `showMonthPickerDialog` | `month_picker.dart` | Dialog with a year dropdown (2020 to 2030) and a 3-column month grid; returns `YYYY-MM` or null |
| `TransactionRowCard` | `transaction_row_card.dart` | One transaction as a tappable card: day and month, payee, "icon category · account" (or "No category yet"), an orange "Tap to choose a category" pill when `needsReview`, signed amount coloured by direction, optional delete icon |
| `CategoryBreakdownList` | `category_breakdown_list.dart` | Rows of icon, name, amount and a progress bar scaled to the largest total. When `onCategoryTap` is provided each row is an `InkWell` with a chevron and calls back with `(categoryId, name)` |

### 10.9 Feature pages

All pages sit inside `AdaptiveContent` and load their data with `ApiClient` in `initState`.

#### Dashboard (`features/dashboard/dashboard_page.dart`)

- State: `_period` (a `Period`, starts at `Period.currentMonth()`), `_initialPeriodResolved`, `_data`, `_loading`, `_error`.
- `_load()` calls `GET /dashboard/summary?${_period.toQuery()}`. On the first load (`!_initialPeriodResolved`), if the current month has no transactions (`transactionCount == 0`) and `activeMonths` is non-empty, it automatically switches `_period` to `activeMonths.first['month']` and fetches that month's summary directly so the user lands on their latest month with data. `PeriodBar` (fed with `availableMonths` and `availableYears` from the last response) changes `_period` and reloads; the "Reload overview" button reloads.
- Layout by tier: compact is a single column (stat cards, trend panel, spending panel, sidebar); medium is a 2-column stat grid, the trend panel, then a 3:2 row (spending panel and sidebar); expanded is a 4-column stat grid, the trend panel, then a 3:2 row.
- Four stat cards: Spent (`expenses`), Received (`income`), Net (`netCashflow`), Net worth (`netWorthInr`, falling back to `netWorthAssetsInr`).
- **`_TrendPanel`** ("Month by month · <period label>") is shown when `monthlyTrend` is non-empty, i.e. for the year and all-time views. Each month is a `_TrendRow`: month label plus two `LinearProgressIndicator` bars (green received, orange spent) scaled to the largest monthly value in the list, with the amount at the right.
- `_MonthActivityHint` appears only in month view, when the selected month has no transactions but `activeMonths` is not empty; it suggests the most recent active month with a button to switch.
- `_SpendingPanel` renders `spendByCategory` with `CategoryBreakdownList` (orange bars); its empty message names the period (`No categorised spending in <label>…`).
- **Drill-down:** `_openCategoryTransactions(categoryId, name)` calls `context.push` with `Uri(path: '/transactions', queryParameters: { ..._period.toParams(), categoryId, categoryName })`, so the transactions page receives the **whole period** (a month, a year or all time), not just a month.

#### Dashboard sidebar (`features/dashboard/dashboard_sidebar.dart`)

Two stacked cards. "Income by category" renders `incomeByCategory` (green bars, compact rows, same tap callback). "Needs attention" shows an "All clear" tile when there are no budget alerts and no review items; otherwise a budget-alert tile ("View budgets" pushes `/budgets`) and an uncategorised tile ("Review transactions" pushes `/transactions?needsReview=true`).

#### Transactions (`features/transactions/transactions_page.dart` and `transaction_labels.dart`)

- Constructor arguments `initialPeriod` (a `Period`, default current month), `initialCategoryId`, `initialCategoryName`, `initialReviewOnly` seed the state in `initState` (this is how the router parameters reach the page).
- `_load()` runs five requests in parallel with `Future.wait`: the first page of transactions via `ApiClient.getListWithTotal(_buildTxnQueryPath(offset: 0))`, `/accounts`, `/categories`, `/transactions/review-count`, and `/dashboard/summary?<period>` (only to get `availableMonths` / `availableYears` for the `PeriodBar`). There is no `try/catch` here, so a failed request leaves the progress bar visible.
- `_buildTxnQueryPath({offset})`: always `limit=100` (`_pageSize`) and `offset`. In review-only mode it adds only `needsReview=true`, so the **uncategorised-only view ignores the period and category filter and spans all dates** (the chip says so: "Showing uncategorised only (all dates) — tap to return to the time range"). Otherwise it adds `_period.toParams()` and `categoryId` when a category filter is active, URL-encoded.
- **Pagination:** the page keeps `_items` and `_total` (from `X-Total-Count`). The section subtitle reads "Showing N of TOTAL". While `_items.length < _total` the list ends with a "Load more (N left)" button; `_loadMore()` requests the next page with `offset = _items.length` and appends it (errors show in a snackbar).
- UI order: `PageHeader` ("Import bank statement" and "Add transaction manually"), `ReviewQueueBanner` (from `transaction_labels.dart`, shown only when the global review count is above 0, with "Show uncategorised list" and "Apply saved category rules"), the category filter chip ("Category: X — tap to show all", which clears the filter), `PeriodBar` (hidden in review-only mode), the review-only chip, a progress bar, an `EmptyState` ("No transactions in <period label>") or the `ListView.builder` of `TransactionRowCard`s followed by the "Load more" button.
- "Apply saved category rules" (`_autoCategorise`) posts `/category-rules/apply-all` with `onlyUncategorized: true` and shows a snackbar "Auto-matched N of M uncategorised transactions".
- Tapping a row opens the assign-category dialog (`_fixCategory`): the dropdown lists only categories whose `kind` matches the direction (debit: expense, credit: income) plus "— Still uncategorised —", and a checkbox "Remember: auto-categorise similar descriptions". Save calls `PATCH /transactions/:id/category` with `{ categoryId, createRule }`. Errors show in a snackbar.
- The delete icon asks for confirmation, then `DELETE /transactions/:id`.
- `_AddTransactionDialog`: account, amount, Expense/Income, a date button ("Date: DD Mon YYYY (tap to change)" opening `showDatePicker`, from 2000 to tomorrow, default today), payee, and a category dropdown filtered by the selected type (changing the type clears the category; the dropdown has `key: ValueKey(_direction)` so it rebuilds). It posts `/transactions`; the server also validates the kind.
- `transaction_labels.dart` holds `ReviewQueueBanner` and `directionLabel` ("Received"/"Spent").

#### Import (`features/import/import_page.dart`, `parse_summary_card.dart`, `reparse_section.dart`, `reparse_change_card.dart`, `import_money.dart`)

- Three tabs (`TabController(length: 3)`): "Bank file", "Email alert" and "Re-check earlier imports". Above the first two: the account dropdown (only accounts with `purpose == 'expense'`), the "Skip duplicates" switch, the "Replace my earlier import for these dates" switch (`_replace`; while on, Skip duplicates is shown off and disabled), an error line, and a result card. These controls are hidden on the re-check tab.
- On start it loads accounts and `GET /imports/inbound-email` (if a default account is set it becomes the selected account).
- **Bank file tab.** `_pickFile` uses `file_picker` (extensions csv, txt, xlsx, xls, pdf, with bytes). By extension:
  - `.pdf` / `.xlsx` / `.xls`: immediately upload with `dryRun=true` to `/imports/statement/pdf` or `/imports/statement/excel`. The response's `summary` is shown by **`ParseSummaryCard`** above the usual preview list (first 5 of the up to 15 rows the server returns), and the result card says "Parse preview … rows parsed as <bank> (not saved yet)".
  - Anything else (CSV/TXT): decode as UTF-8 and parse locally with `CsvStatementParser` (no summary card; the client-side parser knows nothing about banks).
- **`ParseSummaryCard`** renders the server's `summary` (4.13, 7.8): "Detected bank: X" (or "Bank not recognised" for `unknown` / `generic` / `legacy`) with a confidence chip (High green, Medium amber, "Low confidence - check amounts" red), a sentence on how it was recognised (bank name and table columns / columns only / name only with the balance check / generic rules) plus the file type, stat tiles (Rows found, Money out and Money in with counts, Dates, Opening and Closing balance when known, "Balance check": "N of M rows match" and "Opening + in - out = closing" or "Does not add up to closing"), and one line per warning. Amounts use `formatMoney` from `import_money.dart` (whole rupees, paise only when present) and dates `formatIsoDate`.
- "Save transactions to account" (`_uploadFile`): PDF/Excel are uploaded again, this time without `dryRun` and with `replace` set from the switch; CSV rows are posted as JSON to `/imports/statement` (the replace option does not apply to CSV). The result card then shows "Replaced N earlier rows." (only when `replaced` > 0), "Inserted N, skipped N duplicates, rejected N" plus the detected bank, and a snackbar "Imported N new rows".
- **Email alert tab.** Shows the forward address with a copy button, subject/body fields, "Preview parsed rows (no save)" (`dryRun: true` to `/imports/email`) and "Save email transactions", plus a dropdown to set the default account for forwarded mail (`PUT /imports/inbound-email/default-account`).
- **Re-check earlier imports tab (`ReparseSection`).** Explains that every imported row remembers the bank text it came from and can be re-read with the latest reader. Controls: "Account to re-check" (All accounts or one), a `PeriodBar` (default all time; the month and year options come from `/dashboard/summary?period=all`) that becomes the `from`/`to` range, and the "Also refresh payee names" switch (`includePayee`). "Preview changes" calls `POST /imports/reparse` with `dryRun: true`. The preview shows tiles (Would be corrected, Already correct, Cannot be re-read, Would duplicate), a list of `ReparseChangeCard`s (payee, date, old and new amount and direction side by side, category impact) paged "Show N more", a note when the server truncated the list, and two expandable lists: why rows were left alone (`skippedReasons`) and the rows skipped to avoid duplicates (`collisionRows`). "Apply N corrections" asks for confirmation ("Manual entries are never touched and categories you chose are kept unless they no longer fit the corrected direction") and then posts the same request with `dryRun: false`, followed by a "Corrected N rows" card.
- The result card's hint for rows still needing categories says to open Transactions and tap "Apply saved category rules", or pick a category on each row. The account dropdowns use `initialValue` with a `ValueKey`.

#### Budgets (`features/budgets/budgets_page.dart`)

- Budgets stay **month-only**: the page keeps `_month` and uses `MonthChipBar`, not `PeriodBar`. `_load()` fetches expense categories, the dashboard summary (`/dashboard/summary?month=$_month`, only for `activeMonths`), and `GET /budgets?month=`.
- "Set monthly spending limit" opens a dialog (category dropdown of expense categories, limit) and sends `PUT /budgets` with the selected `_month`.
- Cards: stacked on compact, a `Wrap` of fixed-width cards (320 or 360) on wider tiers. The bar is red for `alert == 'over'`, orange for `'warning'`, otherwise the theme primary colour, with "Over budget" / "Approaching limit" text.

#### Accounts (`features/accounts/accounts_page.dart`)

- Lists `GET /accounts` in a grid of 1, 2 or 3 columns by tier (cards now have a fixed height, 214 compact / 196 otherwise, instead of an aspect ratio). "Create bank or wallet account" opens a dialog (name, type, purpose) that posts `/accounts`. The type list in the dialog omits `other`. There is no edit or delete UI.
- **Household sharing switch.** The page also calls `GET /household` (failure is treated as "no household"). Each card ends with `_ShareToggle`: a "Share this account with my household" `Switch` and a status line: "Create or join a household to share accounts." (switch disabled, with a "Set up a household" button that goes to `/household`), "Shared: members of <name> can see this account's transactions, balances and holdings." or "Private: only you can see this account.". It counts as shared only when the account has `shareWithHousehold == true` **and** a `householdId`. Flipping it sends `PATCH /accounts/:id` with `{ shareWithHousehold }`, replaces the card with the response, and shows a snackbar ("... is now shared with your household." / "... is private again - household members can no longer see it."); on error it shows the message and reloads.

#### Rules (`features/rules/rules_page.dart`)

- Route `/rules` (a navigation destination since pass 5). Loads rules and categories (expense only).
- "Create new matching rule" posts `{ matchType: 'payee_contains', matchValue, categoryId }`; the delete icon calls `DELETE /category-rules/:id`.
- "Re-run all rules on transactions" asks for scope: "Uncategorized only" (`onlyUncategorized: true`) or "All transactions" (`false`, which may override categories set by hand), then calls `apply-all` and shows "Updated N of M transactions".

#### Investments hub (`features/net_worth/`, route `/net-worth`)

The route and file names stay `net-worth` / `net_worth_page.dart`, but the page is titled **Investments** (the navigation label is still "Net worth"). Files: `net_worth_page.dart` (page), `investment_summary.dart` (stat cards and allocation bar), `investment_holdings_list.dart`, `holding_dialogs.dart` (add, edit, delete), `import_statement_dialog.dart` and `investment_format.dart` (labels and number formats: Indian grouping, units to 3 decimals, `AMFI` / `import` / manual price-source labels).

- `_load()` fetches `/holdings`, `/accounts` and `GET /investments/summary` in parallel; a failure shows an error card with "Try loading again".
- Header actions: "Import statement", "Refresh mutual fund prices (AMFI)" and "Add an investment holding".
- **Summary** (`InvestmentSummaryCards`): Current value, Invested (cost appears after a CAS or broker import), Gain / loss, Last price update; then `AllocationBar` ("Allocation by type", from `allocationByType`).
- **Holdings** (`InvestmentHoldingsList`): grouped by type (default) or by account with the "Group by type" / "Group by account" chips; groups are sorted by total value and rows by value; each row can be edited or deleted. With no holdings an `EmptyState` ("No investments yet") offers both import and add. The section subtitle says mutual fund prices come from AMFI and **stock prices come from your last import or what you enter** (there is no stock/ETF quote source).
- **Refresh** posts `/investments/refresh-prices` behind a "Downloading the latest NAVs from AMFI..." dialog and reports "Updated N mutual fund prices to the AMFI NAV of <date>", the count of funds not found, or that there are no mutual fund holdings to refresh.
- **`ImportStatementDialog`** (steps choose, preview, done): choose a source (CAS PDF from CAMS, KFintech, NSDL or CDSL, or a broker CSV/Excel file), pick the file, optionally a target account and, for brokers, a broker hint (default "Automatic (recommended)"), and for a CAS a **PDF password** field (obscured, with a show/hide toggle; helper text: leave empty if not protected, NSDL/CDSL use the PAN in capitals, CAMS/KFintech the password you chose). "Check" uploads with `uploadMultipart` and `dryRun=true` to `/investments/import/cas` or `/investments/import/broker`; `PDF_PASSWORD_REQUIRED` / `PDF_PASSWORD_INCORRECT` appear under the password field, every other error in a banner. The preview step shows the counts (added, updated, unchanged, skipped), the portfolio value in the file and a row preview, with the note that nothing is saved until you confirm and that importing the same file again only updates holdings; confirming repeats the upload without `dryRun`, and the done step shows the result. The dialog returns `true` when something was imported so the page reloads.
- **Holding dialogs**: add (optionally creating a new account: mutual fund folios, demat/broker, deposits or other; type, name or scheme, ISIN or symbol, units, price per unit, total invested), edit (name, type, units, price, invested) and a delete confirmation. These call `POST /holdings`, `PATCH /holdings/:id` and `DELETE /holdings/:id` (4.11).

**What was and was not verified.** None of this Flutter code was built or run in this documentation pass, and the CAS and broker layouts behind it are assumed (see 4.17).

#### Household (`features/household/`, route `/household`)

- `household_page.dart`: loads `GET /household`. With no household it shows `HouseholdSetup` (`household_setup.dart`): a "Create this household" card (`POST /household` with a name) and a "Join this household" card (`POST /household/join` with the invite code). With a household it shows a header card, the `HouseholdPrivacyNote` (a lock banner restating that only accounts members chose to share are visible, with a "Choose which accounts to share" button to `/accounts`), a section switcher with five sections, and, for the two period-based sections, a `PeriodBar`.
- Sections: **Spending together** (`household_spending_tab.dart`: merged stat cards, per-member split, the category breakdown with tap-to-drill, and a month trend for year / all-time; fed by `GET /household/summary?<period>`), **Shared transactions** (`household_transactions_tab.dart`: `GET /household/transactions` with paging, a member filter and the category filter set by tapping a category on the spending tab; read-only rows), **Shared net worth** (`household_net_worth_tab.dart`: `GET /household/net-worth`, per member and per shared account), **Household budgets** (`household_budgets_tab.dart`: `GET /household/budgets?month=`; only the owner sees the set / delete controls, which call `PUT` and `DELETE /household/budgets`; budgets are keyed by category slug) and **Members & invites** (`household_members_tab.dart`: member list with owner and member chips; only the owner sees the invites panel (create an invite, optionally for an email, and revoke it) and the remove-member and make-owner actions; a non-owner gets a "Leave household" button, and the owner a "Delete household" button that is enabled only when they are the only member, with a note that an owner cannot leave while others remain; destructive actions go through a confirmation dialog).
- `household_widgets.dart` holds the shared pieces (`HouseholdPrivacyNote`, `HouseholdStatCard`, `HouseholdPanel`, `MemberAvatar`, `RoleChip`, `ResponsiveSplit`) and the confirmation helper.
- Nothing on these pages lets one member see another member's unshared data: the server applies the consent rule (4.16), and the client only renders what it gets back.

#### Auth pages (`features/auth/`)

- `login_page.dart`: email/password form; on success `context.go('/')`. At widths of 900 and above it shows a split layout (hero plus form).
- `register_page.dart`: name, email, password (minimum 8 characters). Neither page is inside the shell.

---

## 11. Key end-to-end flows

### 11.1 Register and log in

1. User fills the form in `register_page.dart`; `AuthState.register` calls `POST /auth/register` (`routes/auth.js`).
2. Server validates, hashes the password (bcrypt, 12 rounds), generates the inbound token, inserts the user, seeds 15 categories, signs a 30-day JWT (`middleware/auth.js`).
3. `AuthState._persistSession` saves the token to `shared_preferences` and sets it on `ApiClient`; `notifyListeners()` fires.
4. The router's `redirect` (`refreshListenable: auth`) sends the now-authenticated user from `/register` to `/`.
5. Next launch: `main.dart` runs `auth.bootstrap()`, which validates the stored token with `GET /me`.
6. Login is the same from step 3 on, using `POST /auth/login`.

### 11.2 Import a PDF statement

1. Accounts page: create an account (purpose `expense`) if none exists.
2. Import page, "Bank file" tab: choose the account, press "Choose file on this device", pick a `.pdf`.
3. `_pickFile` calls `ApiClient.uploadStatementFile(endpoint: '/imports/statement/pdf', dryRun: true)`.
4. `routes/imports.js` `handleFileImport` runs `parsePdfBuffer`, which extracts text with `pdf-parse`, then `parsePdfText`: `detectBanks` scores the known banks, the header-driven parser of each candidate runs (`parseScbStatement` or `parseChainText`), and only if none is accepted do the legacy line parsers run (7.4).
5. The dry run returns `{ dryRun, parsed, rows (first 15), bank, bankLabel, summary, textPreview }`; the page shows the `ParseSummaryCard` (bank, confidence, balance check, warnings), a "Parse preview" and the first 5 rows.
6. User presses "Save transactions to account": same upload with `dryRun=false` (and `replace=true` if the "Replace my earlier import for these dates" switch is on).
7. `importStatementBatch` sorts rows and assigns occurrence indexes, then either applies the watermark or, in replace mode, first deletes the account's earlier statement rows in the file's date range; it rejects implausible amounts, and for each row calls `insertTransaction` (carried-over or resolved category, dedupe key, `INSERT`, `23505` handled as duplicate); each inserted row also gets `parser_bank`, `parser_version` and `prev_balance` from the parser's tags, which is what the re-check later relies on.
8. The account's `last_import_fingerprint` is updated and the counts return to the page: "Inserted N, skipped N duplicates, rejected N. Bank: scb." (prefixed by "Replaced N earlier rows." in replace mode).
9. Rows without a category have `needs_review = true`; they show up in the Transactions review banner and the dashboard "Needs attention" tile.

### 11.3 Categorise a transaction and create a rule

1. Transactions page: tap a row (often one marked "Tap to choose a category") to open the dialog (`_fixCategory`).
2. Pick a category from the list filtered by the row's direction; optionally tick "Remember: auto-categorise similar descriptions".
3. `PATCH /transactions/:id/category` with `{ categoryId, createRule }`.
4. The route validates the category kind against the direction (`categoryValidation.js`), updates `category_id`, sets `needs_review = false`.
5. If `createRule` was set, it inserts a `payee_contains` rule with the transaction's payee as the needle and priority 10.
6. The page reloads. To apply the new rule to other uncategorised rows, press "Apply saved category rules" (`POST /category-rules/apply-all`); future imports pick the rule up automatically through `resolveCategory`.

### 11.4 Dashboard drill-down from a category row to filtered transactions

1. `DashboardPage._load` gets `spendByCategory` / `incomeByCategory` items that include `categoryId`.
2. `CategoryBreakdownList` renders each row as tappable when `onCategoryTap` is given.
3. Tap calls `_openCategoryTransactions(categoryId, name)`, which pushes `/transactions?period=month&month=2026-06&categoryId=<uuid>&categoryName=Food%20%26%20Dining` (for a year view it is `period=year&year=2026`, for all time `period=all`).
4. In `app_router.dart` the `/transactions` builder reads the query parameters and builds `TransactionsPage` with `ValueKey(uri)`, `initialPeriod: Period.fromQuery(q)` and the other `initial*` arguments.
5. `TransactionsPage.initState` copies them into state and calls `_load()`; `_buildTxnQueryPath(offset: 0)` produces `/transactions?limit=100&offset=0&period=month&month=2026-06&categoryId=<uuid>`.
6. `GET /transactions` applies the period window and `t.category_id = $n`, returns the first 100 rows and `X-Total-Count`.
7. The page shows the "Category: Food & Dining — tap to show all" chip; tapping it clears `_categoryId` and reloads the whole period.

### 11.5 Switch the overview to a year or all time

1. On the Overview, the user taps "Year" in the `PeriodBar` segmented control. `Period.switchTo` turns the current month into its year (or the current year, if the selected month's year is the current one).
2. `DashboardPage` sets `_period` and calls `GET /dashboard/summary?period=year&year=2026`.
3. `routes/dashboard.js` resolves the range with `resolvePeriod` (`2026-01-01` to `2027-01-01`), fills the category and total queries through `periodClause`, and returns `monthlyTrend` for the months of 2026 plus `availableMonths` and `availableYears`.
4. The page shows the stat cards for the whole year and the "Month by month" `_TrendPanel`; the `PeriodBar` shows year chips from `availableYears`. "All time" works the same with `period=all` (no bounds).
5. Tapping a category row opens Transactions with the same period; there "Load more" appends further pages until `_items.length == _total`.

### 11.6 Fix rows from an older parser with "Replace my earlier import"

1. Import page, "Bank file" tab: choose the account and the same statement PDF again.
2. Turn on "Replace my earlier import for these dates"; "Skip duplicates" is disabled.
3. "Save transactions to account" uploads with `replace=true`; `handleFileImport` passes it to `importStatementBatch`.
4. `removeEarlierStatementRows` deletes the account's `source = 'statement'` rows between the file's first and last date and remembers their categories by `date|direction|payee`.
5. The file's rows are inserted (with occurrence indexes for identical rows), reusing the remembered categories where one matches; the result card says "Replaced N earlier rows. Inserted N, …".

### 11.7 Forwarded alert email via webhook

1. The user copies their address from Import, "Email alert" tab (`alerts+<token>@<domain>`) and sets up forwarding (`INBOUND_EMAIL_SETUP.md`).
2. The mail service calls `POST /webhooks/inbound-email?secret=…` with `from`, `to`, `subject`, `text`.
3. The route checks the secret, extracts the token from `to`, and loads the user (`resolveUserByInboundToken`).
4. `parseEmailAlerts` extracts amount, direction, date and payee. Zero rows: log and return `parsed: 0`.
5. `resolveEmailTargetAccount` picks the account (default account, else oldest expense account).
6. `importStatementBatch` (incremental, `source: 'email'`) inserts through the same `insertTransaction` path as statements.
7. An `email_ingest_log` row records parsed and inserted counts; the response is `{ ok: true, inserted, duplicates, needsReview, … }`.

### 11.8 Set up a household and share an account

1. Household page with no household: "Create this household" (`POST /household`, creator becomes `owner`).
2. Owner opens Members & invites and creates an invite (`POST /household/invites`): an 8-character code shown as `ABCD-EFGH`, single use, valid 7 days, refused when the household is full (6 members) or active invites already fill the free seats.
3. The other person (who must not already be in a household) enters the code under "Join this household" (`POST /household/join`): the invite row and the household are locked, the code is checked (unknown 404, revoked / used / expired 410), the member count re-checked, and the member row plus the used-invite mark are written in one transaction.
4. Nothing is visible yet. On the Accounts page each member flips "Share this account with my household" per account (`PATCH /accounts/:id` `{ shareWithHousehold: true }`); `resolveShareUpdate` sets `household_id` from the caller's membership, never from the request.
5. The Household page now shows merged spending, transactions, net worth and budgets built only from accounts matching `sharedAccountsSql` (shared flag on, account points at this household, owner is a current member). Members see names of members and shared accounts, never unshared accounts, and never raw statement text.
6. Un-sharing takes effect on the next request. Leaving, being removed or deleting the household also clears the member's flags (service code plus the migration 005 trigger).
7. The owner sets budgets (`PUT /household/budgets`, keyed by category slug); members can only read them.

### 11.9 Import a CAS PDF and refresh fund prices

1. Net worth (Investments) page: "Import statement", choose "Mutual fund / demat statement (CAS PDF)", pick the PDF and, if it is protected, type its password.
2. The dialog uploads with `dryRun=true` to `POST /investments/import/cas` through `ApiClient.uploadMultipart`. The route extracts text with `pdfjs-dist` (`PDF_PASSWORD_REQUIRED` / `PDF_PASSWORD_INCORRECT` come back with a code, and the dialog shows them under the password field), detects CAMS/KFintech or NSDL/CDSL, parses the holdings and plans the import with `planHoldings` without writing.
3. The preview shows the counts of holdings that would be added, updated, unchanged or skipped and the portfolio value in the file. The user confirms; the same upload runs without `dryRun` and `applyImport` writes everything in one transaction, setting `import_key` so that importing the file again only updates.
4. "Refresh mutual fund prices (AMFI)" calls `POST /investments/refresh-prices`: the NAV file is downloaded (or taken from the 3 h cache), funds are matched by ISIN, and price, `price_as_of` and `price_source = 'amfi'` are updated. Stocks, ETFs and bonds keep whatever price the last import or the user gave them.
5. `GET /investments/summary` feeds the summary cards and the allocation bar.

### 11.10 Re-check earlier imports after a parser fix

1. Import page, "Re-check earlier imports" tab: choose an account (or all) and a time range, then "Preview changes" (`POST /imports/reparse`, `dryRun: true`).
2. `runReparse` loads the caller's statement and email rows, re-derives each from its stored `raw_text` with the parser recorded in `parser_bank`, and validates the amount against the running balance (the stored `prev_balance`, else the balance printed on the previous row). Only chain-validated, explicit-column or email results count as trusted; anything else is reported as left alone with a reason.
3. The preview lists each correction (old and new amount, direction, payee, date), what would happen to its category, the rows skipped and the rows that would collide with an existing identical row. Nothing is written.
4. "Apply N corrections" repeats the call with `dryRun: false`: one transaction, a savepoint per row, `dedupe_key` recomputed, a clash rolled back and counted as a collision, categories kept unless the kind no longer fits the direction, manual rows never touched. Running it again then changes nothing.
5. Rows from before migration 007 have no `parser_bank`; they are recognised only when the shape of their raw text identifies the parser (SCB chunks, spreadsheet `@xl` rows, emails), and they are stamped with parser metadata on the first run.

---

## 12. Design decisions and gotchas

| Topic | Decision or behaviour | Why |
|-------|-----------------------|-----|
| Flutter, not React | One Flutter codebase for web, Android and iOS | Single client codebase and a path to Android SMS; the earlier React web scaffold was removed (see `IMPLEMENTATION.md` section 2.6) |
| Balance delta, not an amount cap | SCB amounts are validated against `abs(new balance - previous balance)` | A cap hides symptoms, still lets wrong amounts below the cap through, and rejects legitimate large transactions (section 7.5) |
| Whole-period ranges | Overview and Transactions use `PeriodBar` (month, year or all time) with chips and a year/month dialog; Budgets stay month-only. The only day-level picker is the date field in the manual add dialog | Ranges are always whole months or years; a day-range calendar suggested a filter the app does not offer. Year and all-time views were added because a single month hid the bigger picture |
| Card list, not `DataTable` | Transactions use `TransactionRowCard` on every tier | The wide `DataTable` wrapped payee text one letter per line on web |
| Dedupe includes the amount | Key = user, account, date, amount, direction, payee or `externalRef`, plus `\|#n` for the n-th identical row (n > 0) in one file | Distinguishes genuinely different same-day transactions. Cost: a corrected re-parse is not recognised as the same row (use replace-import), and identical rows arriving in separate operations still collapse (section 5.4) |
| Pagination | `GET /transactions` takes `limit` (default 200, max 500) and `offset` and returns `X-Total-Count`; the client loads 100 at a time | Year and all-time lists can be large. The uncategorised-only view spans all dates by design |
| Replace-import | `replace=true` deletes the account's `source = 'statement'` rows in the file's date range and carries categories over by `date\|direction\|payee` | Lets a corrected parser fix earlier rows without manual deletes; only statement rows in the file's range are touched |
| Categories have a `kind` | Debits need expense categories, credits income | Keeps salary out of spending and spending out of income breakdowns |
| Review queue | Unresolved rows get `needs_review = true` instead of a catch-all category | Charts stay accurate; the user decides once and can save a rule |
| Stale dev server | `flutter run -d web-server` can serve an old `main.dart.js` | Use a fresh process and a private window when a UI change "does nothing" (section 2.5) |
| Category kind is always checked | `POST /transactions` and both PATCH routes call `assertCategoryMatchesDirection`; rules and heuristics only match categories of the right kind | Keeps income and spending separate however a row was created |
| Numeric formatting | Money is `NUMERIC(14,2)` in Postgres, JS `number` in the API, and shown with zero decimals in the UI (`formatInr`) | Exact storage, simple transport; paise are not displayed |
| Period defaults | Server defaults (current month or year) use UTC; the Flutter month key is local time | Only matters if a caller omits the period parameters; the app always sends them |
| Email parser caps | `parseLine` ignores amounts above 50,000,000 | Separate from the statement path; the import cap is `MAX_IMPORT_TXN_INR` |
| Household consent per account | An account is visible to the household only if `share_with_household` is on, `household_id` matches and its owner is a current member (`sharedAccountsSql`). `household_id` is derived server-side from membership | Consent is explicit, per account and revocable; it cannot be forged by the client or survive leaving the household (a trigger and the service code both clear the flags) |
| Household views are read-only and merged by slug | Members cannot edit each other's data; categories merge by slug because every user has their own category rows; budgets are owner-only | Keeps one source of truth per transaction and a simple permission model |
| Household limits | 6 members, one household per user, invites single use and valid for 7 days, active invites never exceed free seats | Small family-sized groups, no invite spam, race-safe via row locks and a unique index |
| `pdfjs-dist` for CAS, `pdf-parse` for bank statements | Two PDF libraries | `pdf-parse` cannot take a password; CAS files are usually protected. `pdfjs-dist` gives text with coordinates, which lets columns be rebuilt (two spaces between cells) |
| Idempotent holdings import | `holdings.import_key` plus a partial unique index; update, never delete; manual rows adopted by ISIN or name | Re-importing the same or a newer statement is safe; a holding missing from a newer file keeps its last values |
| Only mutual funds get live prices | AMFI NAVAll refresh for mutual funds; stocks, ETFs and bonds keep imported or manual prices | No free quote source was wired in. A stock price can therefore be stale until the next import (open item) |
| Balance chain for every bank | One engine (`balanceChain.js`) validates `abs(balance - previous)` to the paisa for HDFC, ICICI, SBI, Axis and Kotak; per-bank files only describe layouts | The amount column is ambiguous in glued text; arithmetic is the only reliable check. Each row records how it was validated (`chain`, `movement`, `printed`, `column`) |
| Parser metadata on every row | `parser_bank`, `parser_version`, `prev_balance`, and `raw_text` kept (1,500 characters for statement rows) | Makes `POST /imports/reparse` possible without the original file; a parser fix can be applied to old rows |
| Re-parse applies only trusted results | Dry run by default; only chain-validated, explicit-column or email re-reads are applied; collisions are reported, not forced | A wrong "correction" is worse than a wrong original. Rows imported before migration 007 are limited to what their raw text reveals |
| Dates are strings | `pg` type parser for `DATE` returns `'YYYY-MM-DD'` (`db.js`) | Removes the IST one-day-early bug caused by `Date` objects at local midnight (4.2) |
| Compact navigation | Bottom bar = Dashboard, Transactions, Import and a **More** sheet for Accounts, Budgets, Household, Rules, Net worth | Eight destinations do not fit a phone bar; wider layouts keep the full side nav (10.5) |
| Statement layouts are unverified | Non-SCB bank layouts, the Kotak header words, CAS layouts and the PAN + DOB password convention are assumptions | No real documents were available; synthetic fixtures and one self-made encrypted PDF only. The upload summary (confidence, balance check, warnings) and the preview step exist so a wrong reading is visible before saving |

---

## 13. Per-file index

### 13.1 `apps/api/db/`

| Path | Purpose |
|------|---------|
| `init.sql` | Schema through migration 004 for a fresh database (apply 005 to 010 afterwards) |
| `002_rules_import_review.sql` | Adds `needs_review`, `last_import_fingerprint`, `category_rules` to an older database |
| `003_grants_expense_role.sql` | Grants for role `expense` (run as superuser on Homebrew Postgres) |
| `004_email_ingestion.sql` | Adds inbound email token, default account and `email_ingest_log` to an older database |
| `005_household.sql` | One household per user (unique index), `household_invites`, `household_budgets`, and the trigger that clears sharing when a membership row is deleted |
| `006_investments.sql` | New `holdings` columns (type, ISIN, cost, AMC/broker, folio, price source and date, source, `import_key`), the partial unique index on `import_key`, and the `price_refresh_log` table |
| `007_parser_metadata.sql` | `transactions.parser_bank`, `parser_version`, `prev_balance` for the re-check |

### 13.2 `apps/api/src/`

| Path | Purpose |
|------|---------|
| `index.js` | Express app: middleware, route mounting, `/health`, error handler, listen |
| `db.js` | `pg.Pool`, `query()` helper, and the `DATE`-as-string type parser |
| `defaultCategories.js` | Default category list and `seedCategoriesForUser` |
| `middleware/auth.js` | `signToken` (30-day JWT) and `requireAuth` |
| `routes/auth.js` | `POST /auth/register`, `POST /auth/login` |
| `routes/me.js` | `GET /me` |
| `routes/categories.js` | List and create categories |
| `routes/accounts.js` | List, create, patch accounts (patch accepts `shareWithHousehold`, with `household_id` derived from the caller's membership) |
| `routes/transactions.js` | List (period, category, review filters, pagination, `X-Total-Count`), review count, create (kind-checked), edit, assign category (+ rule), delete |
| `routes/budgets.js` | `GET /budgets` with spent and alert level; `PUT /budgets` upsert |
| `routes/dashboard.js` | `GET /dashboard/summary` for a month, year or all time (totals, category breakdowns, `monthlyTrend`, available months/years) |
| `routes/holdings.js` | Holdings list/create/patch/delete (investment fields: type, ISIN, cost, price source and date) and balance snapshots (snapshot account ownership checked) |
| `routes/household.js` | Household endpoints: create/join/leave, invites, members, ownership, delete, merged summary / transactions / net worth, budgets |
| `routes/investments.js` | `POST /investments/import/cas` and `/import/broker` (dry run or apply), `POST /refresh-prices` (AMFI), `GET /summary` |
| `routes/reparse.js` | `POST /imports/reparse` (dry run by default) |
| `routes/categoryRules.js` | Rules CRUD and `apply-all` |
| `routes/imports.js` | Inbound email info, email paste, JSON/Excel/PDF statement import (`replace` option on Excel/PDF; dry runs return the parse `summary`) |
| `routes/webhooks.js` | Public inbound-email webhook |
| `services/categorize.js` | `resolveCategory`: user rules then heuristics, both restricted to categories whose kind fits the direction (`categoryKindForDirection`) |
| `services/categoryHeuristics.js` | Built-in keyword to category-slug rules (lookup also filters by kind) |
| `services/categoryValidation.js` | Debit needs expense category; credit needs income category |
| `services/dedupe.js` | `makeTransactionDedupeKey` (with `occurrence` suffix for n > 0), `fingerprintFromRow` |
| `services/importBatch.js` | `importStatementBatch`: sort, `withOccurrences`, watermark, `removeEarlierStatementRows` (replace), plausibility, insert loop, counts, parser metadata (`parser_bank`, `parser_version`, `prev_balance`) written after the insert |
| `services/period.js` | `resolvePeriod` and `periodClause`: month/year/all to a half-open date range and SQL fragment |
| `services/insertTransaction.js` | Single insert with category resolution and duplicate handling |
| `services/inboundEmail.js` | Token generation, address formatting, recipient parsing, target account fallback |
| `services/householdCore.js` | Pure household rules: limits, invite codes, `resolveShareUpdate`, `sharedAccountsSql`, `isAccountShared`, `buildNetWorth`, `budgetStatus` |
| `services/householdService.js` | Membership and invite operations against Postgres |
| `services/householdViews.js` | Merged read-only household views and household budgets |
| `services/reparse.js` | `evaluateRow`, `assignDedupeKey`, `categoryOutcome`, `runReparse` |
| `services/investments/common.js` | Number/date/ISIN helpers, `importKeyFor`, holding type inference |
| `services/investments/pdfText.js` | Password-capable PDF text extraction (`pdfjs-dist`), `itemsToLines` |
| `services/investments/casParser.js` | CAMS/KFintech and NSDL/CDSL CAS text to holdings |
| `services/investments/brokerParser.js` | Zerodha, Groww, Upstox, ICICI Direct, HDFC Securities and generic holdings files |
| `services/investments/navRefresh.js` | AMFI NAVAll download (cached), parser and matcher |
| `services/investments/holdingsImport.js` | `planHoldings`, `previewImport`, `applyImport`, auto-account resolution |
| `services/parsers/rowUtils.js` | Dates, amounts, direction, header classification, table to rows (`rowsFromTable`, `rowFromCells`), `@xl` re-derivation, amount limits |
| `services/parsers/emailParser.js` | Bank alert email to rows |
| `services/parsers/excelParser.js` | Every sheet of an Excel/CSV file to rows, with bank detection |
| `services/parsers/pdfParser.js` | PDF text extraction, detection-driven parsing, legacy line parsers as fallback |
| `services/parsers/balanceChain.js` | Shared balance-chain engine for HDFC, ICICI, SBI, Axis, Kotak (candidates, chunking, `parseChainText`, re-derivation) |
| `services/parsers/bankFormats.js` | Per-bank layouts and `detectBanks` |
| `services/parsers/narration.js` | `payeeFromNarration` |
| `services/parsers/summary.js` | `buildParseSummary` for the upload preview |
| `services/parsers/reparseRow.js` | `inferParserBank`, `rederiveRow`, balance candidates for stored rows |
| `services/merchant.js` | `merchantKey`, `merchantLabel`, `isUsableMerchantKey` |
| `services/transfers.js` | Transfer pairing, suggestions, manual pair / flag |
| `services/balances.js` | Balance snapshots (import / manual), latest per account |
| `routes/transfers.js`, `routes/accountBalances.js` | `/transfers/*`, `/accounts/:id/balances` |
| `scripts/` | `backfill-merchant-keys.mjs`, `categorisation-eval.mjs` + synthetic data |
| `services/parsers/scbParser.js` | Standard Chartered statement parser (collapse, balance chain, balance-movement fallback, payee shortening, `deriveScbChunk` / `rederiveScbChunk`) |

### 13.3 `apps/api/test/` and config

| Path | Purpose |
|------|---------|
| `test/parsers.test.js` | 14 parser unit tests (`npm run test`, Node 18+) |
| `test/period.test.js` | 4 tests: `resolvePeriod`, `periodClause`, occurrence-aware dedupe key |
| `test/parsing.banks.test.js` | 36 tests: HDFC, ICICI, SBI, Axis, Kotak layouts (spaced and glued), detection, chain edge cases, summary |
| `test/parsing.reparse.test.js` | 21 tests: re-derivation, `evaluateRow`, `assignDedupeKey`, spreadsheet header mapping and `@xl` re-derivation |
| `test/parsing.fixtures.js` | Synthetic statement renderers used by the two files above (not a test file) |
| `test/household.test.js` | 10 pure tests of the household rules |
| `test/household.live.test.js` | 12 live tests against the running API (self-skips when `/health` is unreachable) |
| `test/investments.test.js` | 23 tests: CAS, broker, AMFI, `planHoldings`, PDF password handling |
| `test/fixtures/investments/` | CAS, broker and AMFI samples and `make_cas_pdf.py`, which builds the plain and password-protected PDFs |
| `test/live/reparse_live.mjs` | Manual end-to-end check of `POST /imports/reparse` (not part of `npm test`) |
| `package.json` | Scripts (`dev`, `start`, `test`) and dependencies |
| `.env.example` | Environment variable template |

### 13.4 `apps/flutter/lib/`

| Path | Purpose |
|------|---------|
| `main.dart` | Bootstrap auth, providers, `MaterialApp.router` |
| `router/app_router.dart` | GoRouter: auth redirect, shell route (including `/household`), `/transactions` query parameters (`Period.fromQuery`) |
| `core/api/api_config.dart` | `API_BASE` compile-time constant |
| `core/api/api_client.dart` | HTTP wrapper, error formatting (`ApiException.code`), `getListWithTotal` (`X-Total-Count`), multipart uploads (`uploadStatementFile`, generic `uploadMultipart`) |
| `core/auth/auth_state.dart` | Token storage, bootstrap, login/register/logout |
| `core/layout/breakpoints.dart` | Layout tiers, `AdaptiveContent`, `ScrollableTableFrame` |
| `core/layout/adaptive_shell.dart` | Navigation (compact: bottom bar `_CompactNav` with Dashboard, Transactions, Import and a More sheet; medium and expanded: custom `_SideNav` / `_NavItem` sidebar with all eight destinations) and sign-out |
| `core/theme/app_theme.dart` | Material 3 theme |
| `core/theme/spacing.dart` | Spacing tokens |
| `core/models/period.dart` | `Period`, `PeriodKind`, `formatMonthKey` |
| `core/utils/format_inr.dart` | Rupee formatting and `currentMonthKey` |
| `core/utils/json_parse.dart` | Safe number/string conversion |
| `core/utils/display_text.dart` | `formatPayeeLabel` |
| `core/utils/csv_statement_parser.dart` | Client-side CSV to import rows |
| `core/widgets/page_header.dart` | `PageHeader` |
| `core/widgets/page_section.dart` | `PageSection` |
| `core/widgets/empty_state.dart` | `EmptyState` |
| `core/widgets/period_bar.dart` | `PeriodBar`: Month / Year / All time control with chips |
| `core/widgets/month_chips.dart` | `MonthChipBar` (Budgets) and month label formatting |
| `core/widgets/month_picker.dart` | `showMonthPickerDialog` |
| `core/widgets/transaction_row_card.dart` | `TransactionRowCard` |
| `core/widgets/category_breakdown_list.dart` | `CategoryBreakdownList` (tappable rows) |
| `features/auth/login_page.dart` | Login screen |
| `features/auth/register_page.dart` | Registration screen |
| `features/dashboard/dashboard_page.dart` | Overview: `PeriodBar`, stat cards, `_TrendPanel` (year / all time), spending panel, drill-down |
| `features/dashboard/dashboard_sidebar.dart` | Income by category and "Needs attention" |
| `features/transactions/transactions_page.dart` | Transactions list, `PeriodBar`, filters, "Load more" pagination, assign-category dialog, add dialog (date picker, kind-filtered categories) |
| `features/transactions/transaction_labels.dart` | `ReviewQueueBanner`, `directionLabel` |
| `features/import/import_page.dart` | Bank file, email alert and re-check tabs (including the replace-earlier-import switch) |
| `features/import/attention_section.dart` | `AttentionSection`, `AttentionRow`: rows to check, include switch and edit dialog |
| `features/import/column_matcher.dart` | `ColumnMatcher` (say what each column holds) and `SavedColumns` (remembered on the device) |
| `features/import/parse_summary_card.dart` | `ParseSummaryCard`: detected bank, confidence, balance check, warnings |
| `features/import/reparse_section.dart` | "Re-check earlier imports" tab: filters, preview, confirm, apply |
| `features/import/reparse_change_card.dart` | One proposed correction (old versus new values) |
| `features/import/import_money.dart` | `formatMoney` (paise only when present) and `formatIsoDate` |
| `features/budgets/budgets_page.dart` | Budgets list and set-limit dialog |
| `features/accounts/accounts_page.dart` | Accounts grid, create dialog, per-account household share switch (`_ShareToggle`) |
| `features/rules/rules_page.dart` | Category rules list, create, delete, re-run |
| `features/net_worth/net_worth_page.dart` | Investments hub page: header actions, summary, grouped holdings, AMFI refresh |
| `features/net_worth/investment_summary.dart` | `InvestmentSummaryCards`, `AllocationBar` |
| `features/net_worth/investment_holdings_list.dart` | Holdings grouped by type or account |
| `features/net_worth/holding_dialogs.dart` | Add, edit and delete holding dialogs |
| `features/net_worth/import_statement_dialog.dart` | CAS / broker import flow with password field and dry-run preview |
| `features/net_worth/investment_format.dart` | Labels and number formats for investments |
| `features/household/household_page.dart` | Household page: setup or member view, five sections |
| `features/household/household_setup.dart` | Create or join a household |
| `features/household/household_spending_tab.dart`, `household_transactions_tab.dart`, `household_net_worth_tab.dart`, `household_budgets_tab.dart`, `household_members_tab.dart` | The five household sections |
| `features/household/household_widgets.dart` | Shared household widgets and the confirmation helper |
| `apps/flutter/test/widget_test.dart` | Placeholder test (outside `lib/`) |
| `apps/flutter/tool/serve_web.py` | Serves `build/web` with caching disabled for dev (outside `lib/`) |

---

## 14. Change log

| Date (IST) | Change to the code explanation |
|------------|--------------------------------|
| 2027-01-02 | `apps/flutter/lib/core/api/api_config.dart`: default `API_BASE` updated to `https://yashkulkarni.pythonanywhere.com`. |
| 2027-01-02 | Added `netlify.toml` at repo root so pushing to GitHub triggers Netlify to install Flutter stable, build `apps/flutter/build/web` (with `API_BASE` env override defaulting to `https://yashkulkarni.pythonanywhere.com`), and apply SPA fallback routing. |
| 2027-01-02 | `apps/flutter/lib/core/api/api_config.dart`: default `API_BASE` updated to `https://yashkulkarni.pythonanywhere.com`. |
| 2027-01-01 | Section 15 updated for dual SQLite / PostgreSQL support in `apps/api_django`: default `sqlite:///db.sqlite3` in `settings.py`, `DbUUIDField` in `models.py`, `schema_sqlite.sql`, SQL dialect helpers and placeholder/type conversion in `db.py`, portable raw SQL in services and views, and `psycopg[binary]` made optional in `requirements.txt`. |
| 2026-12-31 | New section 15.3 (statement import in Django: unfamiliar banks, passwords, column matching, row review, the Standard Chartered paise fix); per-file index updated. |
| 2026-12-31 | `import_page.dart`: "Preview (first 5)" now renders a compact `Table` (Date, Payee, Type, Amount) instead of stacked `Card`/`ListTile` rows. |
| 2026-12-31 | Added Google (Gmail) sign-in: `GET /auth/config` and `POST /auth/google` in `apps/api_django/expenses/views/auth.py` (`GOOGLE_CLIENT_ID`), and `GoogleSignInSection` (`google_sign_in_section.dart`, `google_button_web.dart`, `google_button_stub.dart`) on `LoginPage` and `RegisterPage`. |
| 2026-12-31 | New section 15: the Django REST Framework backend in `apps/api_django`, how a request flows, what must stay identical to Node, and its per-file index. Sections 4 to 9 still describe the Node code; the behaviour is the same apart from `IMPLEMENTATION.md` §5.6. |
| 2026-10-24 | Initial walkthrough covering the database, API, ingestion pipeline, categorisation, parsers (including the Standard Chartered deep dive), inbound email, tests, the Flutter app, end-to-end flows, design decisions and the per-file index, written against the code as of pass 4 (SCB column parser, UI/UX overhaul, category drill-down, apply-all direction fix). |
| 2026-10-24 | Pass 5. New section 4.15 (`services/period.js`); rewrote the `GET /transactions` (period, pagination, `X-Total-Count`) and `GET /dashboard/summary` (period, `monthlyTrend`, available months/years) descriptions; `importStatementBatch` now covers `replace` and occurrence indexes (5.2, 5.4); categorisation is direction/kind-aware (6.1–6.3); SCB balance-movement fallback and payee fixes (7.5, fixture now yields six rows); tests 12 to 18 (section 9, needs Node 18+); Flutter: `Period`, `PeriodBar`, `_TrendPanel`, transaction pagination, add-dialog date picker, replace switch, Rules in the nav, net worth on the design system, custom `_SideNav`; new flows 11.5 and 11.6; per-file index and design decisions updated. |
| 2026-10-24 | Pass 6 (commit `1c21c1f`). New sections 4.16 (household), 4.17 (investments), 4.18 (re-parse) and 7.6 to 7.9 (balance-chain engine, bank formats and detection, narration / summary / re-parse row, the DATE fix from the parsers' side); migrations 005 to 007 (2.2, 3) and the `DATE`-as-string parser (4.2); `GET /transactions` / accounts / holdings / imports route changes; parsing rewritten (`rowUtils` and `excelParser` for spreadsheets, `pdfParser` detection flow, SCB confidence tags and 1,500-character raw text); tests 18 to 120 across 7 files (section 9, including the live household test and the manual re-parse script); Flutter: `ApiException.code`, `uploadMultipart`, `/household` route, `_CompactNav` with a More sheet, Import tabs (parse summary, re-check), Accounts share switch, Investments hub and the five household sections; new flows 11.8 to 11.10; design decisions and the per-file index updated. Real bank, CAS and broker layouts, the Kotak header words and the CAS password convention could not be verified. |
| 2026-12-11 | Email alert ingestion removed: sections 4.14 (webhook), 8 (inbound email) and 11.7 are no longer in the code. The `/imports/email`, `/imports/inbound-email` and `/webhooks` routes, `services/inboundEmail.js` and `routes/webhooks.js` were deleted; the Import page has two tabs now. `services/parsers/emailParser.js` remains only for re-reading stored `bank = 'email'` rows. The old descriptions above are kept for history. |
| 2026-10-24 | Pass 7. New sections 4.19 (categories, merchant keys, history categorisation, review by merchant) and 4.20 (joint accounts, personal rows, transfers, account filter, bank balances); migrations 008 to 010 and new services / routes / scripts in the per-file index. Limitations: joint dedupe misses differently-worded payees, personal hides one copy, transfer pairing matches amount/date/account only, import balance needs a per-row balance, eval data is synthetic, new Flutter UI not visually verified. |
| 2026-12-14 | Dashboard initial load (`dashboard_page.dart`): when the current month has no transactions and `activeMonths` is non-empty, automatically resolves `_period` to the latest active month before rendering. |

---

## 15. Django REST Framework backend

`apps/api_django` is a port of the Node API. Sections 4 to 7 explain the behaviour; this section covers what is specific to Django.

### 15.1 Request flow

`config/urls.py` -> `expenses/urls.py` -> `JwtAuthentication` (sets `request.user`) -> a view in `expenses/views/` -> a serializer built from `fields.py` -> ORM or `db.query()` -> `ApiJsonRenderer`. Errors raised anywhere as `ApiError(status, message)` become `{"error": message}`.

Simple reads and writes use the ORM. Household, transfer and dashboard queries stay as parameterised SQL, so the consent rule and the totals are the same statements as in Node.

### 15.2 What must stay identical to Node

- **Dedupe key** (`services/dedupe.py`): the hash input must match byte for byte, including how JavaScript prints amounts. Otherwise re-importing an old file creates duplicates.
- **Merchant key** (`services/merchant.py`): history lookups compare it with stored values.
- **Dates** are `'YYYY-MM-DD'` strings and timestamps end in milliseconds plus `Z`.
- **Row order inside an import**: each row gets `created_at` from `db.utc_now()` (strictly increasing UTC timestamp in Python; previously `clock_timestamp()`). The whole import is one database transaction, so `now()` would give every row the same time and lose the file order that the list and the re-check rely on.
- **SQLite vs PostgreSQL**: `settings.py` parses `sqlite:` and `postgres:` `DATABASE_URL` values (defaulting to `sqlite:///db.sqlite3`). `models.DbUUIDField` keeps UUIDs as hyphenated 36-char `TEXT` on SQLite so ORM and raw SQL match. `db.py` translates `$N` placeholders to positional `%s` on SQLite, normalises boolean/timestamp columns, maps SQLite unique-constraint errors to `UNIQUE_VIOLATION` (`23505`), and exposes dialect helpers (`in_clause`, `month_expr`, `next_month_expr`, `days_diff_expr`, `contains_ci_expr`, `for_update_sql`, `distinct_latest_sql`).

### 15.3 Statement import in Django

1. `read_statement_pdf` / `parse_spreadsheet` open the file, with the password if given.
2. `parse_statement_pdf` tries the known bank parsers. It also reads the file by running balance and, when column titles are found, by table columns. An automatic reading replaces the known one only if more rows are confirmed by the balance (at least 3 rows and 60 %).
3. `attention_rows` lists rows the balance did not confirm and rows that could not be read. The page shows them above the Save button.
4. On save the file is read again and `apply_corrections` applies the user's edits by row id. Corrected rows get raw text starting with "Corrected at import: " and no parser details, so the re-check leaves them alone.

In `scb.py`, `_give_back_paise` handles an amount glued to a short balance: `50.509,950.00` is 50.50 and 9,950.00, not 50 and 509,950.00.

On the Import page `_readFile` does the dry run, `_upload` sends password, columns and corrections, and the column matcher opens by itself only when no column title is known and no balance confirms the reading.

### 15.4 Per-file index (`apps/api_django/`)

| Path | Purpose |
|------|---------|
| `config/settings.py`, `config/settings_test.py` | Settings; test settings that switch to a separate database |
| `config/urls.py`, `expenses/urls.py` | URL table, same paths as Node, no trailing slashes |
| `expenses/models.py` | ORM view of the existing tables (`managed = False`), with `DbUUIDField` for hyphenated UUIDs on SQLite |
| `expenses/migrations/0001_initial.py`, `expenses/sql/schema.sql`, `expenses/sql/schema_sqlite.sql` | Creates the full schema when the tables are missing (SQLite or PostgreSQL), otherwise does nothing |
| `expenses/auth.py` | JWT and bcrypt, interchangeable with Node |
| `expenses/http.py` | `{"error": ...}` bodies, JSON number and timestamp format, exception handler |
| `expenses/fields.py` | Strict serializer fields with zod's wording |
| `expenses/db.py` | Parameterised SQL with `$1` placeholders, SQLite/PostgreSQL dialect helpers, bool/timestamp normalisation |
| `expenses/jscompat.py`, `expenses/jsre.py` | JavaScript rounding, number text and regex meaning that stored data depends on |
| `expenses/views/` | One module per group of endpoints: `auth`, `accounts`, `categories` (and rules), `transactions` (and transfers), `budgets`, `dashboard`, `household`, `imports` (and re-check), `investments` (and holdings); `base` has shared helpers |
| `expenses/services/transactions.py`, `dedupe.py`, `import_batch.py` | Insert with dedupe; statement import and replace |
| `expenses/services/categorize.py`, `categories.py`, `category_data.py` | Rules, history, keywords; built-in categories |
| `expenses/services/merchant.py`, `merchant_words.py` | Merchant key |
| `expenses/services/transfers.py`, `balances.py`, `period.py`, `reparse.py` | Same roles as the Node services |
| `expenses/services/household_core.py`, `household.py`, `household_views.py` | Consent rule and pure logic; membership and invites; merged views |
| `expenses/services/import_review.py` | `attention_rows` (what to show the user) and `apply_corrections` (what they changed) |
| `expenses/parsers/` | `statement` (entry), `pdf_table` (text positions to table cells), `scb`, `balance_chain`, `bank_formats`, `spreadsheet`, `pdf_text`, `row_utils`, `narration`, `summary`, `reparse_row`, `email_alert` (re-reads stored rows only) |
| `expenses/investments/` | `cas`, `broker`, `broker_columns`, `amfi`, `holdings_import`, `common` |
| `expenses/management/commands/` | `backfill_merchant_keys`, `categorisation_eval` (replace the two Node scripts) |
| `tests/` | `test_parsers`, `test_spreadsheets_and_reparse`, `test_rules`, `test_investments`, `test_any_bank` (unfamiliar layouts, passwords, corrections; PDFs from `make_pdf.py`) and `test_api` (endpoints on a real test database); `statements.py` renders synthetic statements |
