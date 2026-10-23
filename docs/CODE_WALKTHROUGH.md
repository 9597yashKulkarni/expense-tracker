# Expense Tracker — Code Walkthrough

> **Living document.** This is a guided tour of how the code works, from the database up to the Flutter screens.  
> **Last updated:** 2026-10-24 (IST, pass 4 — SCB column parser, UI/UX overhaul, category drill-down)  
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

---

## 1. Big picture

### 1.1 What the app does

A self-hosted personal expense tracker for India (INR). A user registers, creates one or more accounts (bank, wallet, investment), and gets transactions in by:

- typing them manually,
- importing a bank statement (CSV, Excel, or PDF),
- pasting or forwarding a bank alert email.

Each transaction is put into a category (by the user's own rules, then built-in keyword heuristics, otherwise it goes to a review queue). The dashboard summarises one calendar month: spent, received, net, spending by category, income by category, net worth. Budgets set a monthly limit per expense category and raise an in-app warning at 80% and 100%.

### 1.2 Two processes plus a database

| Process | Tech | Default address | Entry point |
|---------|------|-----------------|-------------|
| API | Node.js, Express 4, ES modules | `http://localhost:4000` | `apps/api/src/index.js` |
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

  UI->>AC: api.get('/dashboard/summary?month=2026-06')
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
  R[routes/*.js<br/>HTTP, zod validation] --> S[services/*.js<br/>categorise, dedupe, import batch]
  S --> P[services/parsers/*.js<br/>pure text to ImportRow]
  R --> Q[db.js query]
  S --> Q
  Q --> PG[(PostgreSQL)]
```

- **Routes** parse and validate input (zod), call `query()` or a service, and shape the JSON response (snake_case columns to camelCase fields).
- **Services** hold logic shared by several routes (category resolution, insert with dedupe, batch import).
- **Parsers** are pure functions with no database access, which is why `test/parsers.test.js` can test them without Postgres.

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
| `init.sql` | Fresh database | Complete current schema (all tables, including the columns that the later files add) |
| `002_rules_import_review.sql` | Database created before rules/review existed | Adds `transactions.needs_review`, `financial_accounts.last_import_fingerprint`, `category_rules` and its index. All statements use `IF NOT EXISTS` |
| `003_grants_expense_role.sql` | Homebrew Postgres, run as a superuser | `GRANT ALL` on tables/sequences/schema to role `expense` and default privileges for future tables |
| `004_email_ingestion.sql` | Database created before email ingestion | Adds `users.inbound_email_token`, `users.email_default_account_id`, `email_ingest_log` and its index |

There is no migration runner. Files are applied by hand with `psql`.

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

This is a release build, so there is no hot reload; rebuild after each change.

---

## 3. Database layer

All DDL is in `apps/api/db/init.sql`. Every id is a `UUID` with `gen_random_uuid()` (from the `pgcrypto` extension).

| Table | Purpose | Key columns and constraints |
|-------|---------|-----------------------------|
| `users` | Login identity | `email` UNIQUE; `password_hash`; `inbound_email_token` UNIQUE (forward address); `email_default_account_id` FK to `financial_accounts` ON DELETE SET NULL (added with `ALTER TABLE` at the end of the file because of the circular reference) |
| `households` | Shared group (schema only) | `owner_user_id` FK; no API or UI uses it yet |
| `household_members` | Membership | PK `(household_id, user_id)`; `role` in `owner`/`member` |
| `categories` | Per-user categories | `UNIQUE (user_id, slug)`; `kind` CHECK in `expense`/`income`; `is_system` marks seeded rows; `icon` is an emoji string |
| `financial_accounts` | Bank/cash/investment/loan accounts | `kind` CHECK (savings, current, credit, upi, cash, mf, demat, fd, loan, other); `purpose` CHECK (`expense`, `investment`, `liability`); `last_import_fingerprint` is the incremental-import watermark; `share_with_household` and `household_id` exist but are not enforced |
| `transactions` | Cashflow lines | See below |
| `budgets` | Monthly limit per category | `month_year DATE` (always the first of the month); `limit_amount NUMERIC(14,2) CHECK (> 0)`; `UNIQUE (user_id, category_id, month_year)` |
| `holdings` | Manual investment positions | `quantity NUMERIC(18,6)`, `unit_price_inr NUMERIC(14,4)` |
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
| `raw_text` | The original line or email text; kept so rows can be re-processed later |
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
2. `cors({ origin: true, credentials: true })` reflects any origin. Fine for development; tighten for production.
3. `express.json({ limit: '5mb' })`.
4. `GET /health` runs `SELECT 1`; returns `{ ok: true }` or 503.
5. Route mounting: `/auth`, `/me`, `/categories`, `/accounts`, `/transactions`, `/budgets`, `/dashboard`, `/holdings`, `/category-rules`, `/imports`, `/webhooks`.
6. Error handler `(err, req, res, next)` logs and returns `500 { error: 'Internal server error' }`.
7. `app.listen(PORT)`.

Caveat: Express 4 does not forward a rejected promise from an `async` handler to the error handler, and most handlers here have no `try/catch`. An unexpected database error inside such a handler becomes an unhandled promise rejection rather than a clean 500. I did not test how the process reacts; treat it as a known weakness.

### 4.2 `src/db.js`

Creates one `pg.Pool` from `DATABASE_URL` and exports `pool` and `query(text, params)`, a thin wrapper around `pool.query`. All SQL is parameterised (`$1`, `$2`, …); dynamic SQL is only used to add fixed clauses (for example the optional filters in `GET /transactions`).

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
- `PATCH /accounts/:id` builds an `UPDATE` from only the provided fields (numbered placeholders built in a loop), scoped to `user_id`; 404 if nothing matched, 400 if no fields. The Flutter app has no edit UI yet.

### 4.8 `routes/transactions.js`

**`GET /transactions`** builds one SQL string with optional clauses, always scoped to `t.user_id = $1`:

| Query param | Effect |
|-------------|--------|
| `needsReview=true` | `AND t.needs_review = true` |
| `month=YYYY-MM` (regex checked) | `booked_at >= month-01 AND booked_at < month-01 + 1 month` |
| `categoryId=<uuid>` (regex `^[0-9a-f-]{36}$`) | `AND t.category_id = $n` |

Results are `ORDER BY t.booked_at DESC, t.created_at DESC LIMIT 500` and joined to `categories` (LEFT) and `financial_accounts`. There is no pagination. `mapTxn` shapes each row to camelCase, converts `amount` to a JS number, and adds `reviewReason` text when `needsReview` is true.

**`GET /transactions/review-count`** returns `{ count }` of rows with `needs_review = true`, across all months.

**`POST /transactions`** validates with zod (`accountId`, optional `categoryId`, `bookedAt` as `YYYY-MM-DD`, positive `amount`, `direction`, optional payee/note/source/rawText), checks the account belongs to the user, then calls `insertTransaction` (section 5.5). A duplicate returns 409. Note: an explicit `categoryId` here is not checked against the direction; only the two PATCH routes below call `assertCategoryMatchesDirection`.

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

`GET /dashboard/summary?month=YYYY-MM` runs these queries one after another (the month defaults to the current UTC month from `new Date().toISOString().slice(0, 7)` when missing or malformed; the Flutter app always sends one, computed in local time):

| # | Result field(s) | What the query does |
|---|-----------------|---------------------|
| 1 | `spendByCategory[]` | Expense-kind categories INNER JOIN debit transactions in the month; `SUM(amount)` grouped by category, ordered by total desc. Each item: `{ categoryId, name, icon, total }` |
| 2 | `incomeByCategory[]` | Same shape for income-kind categories and credit transactions |
| 3 | `transactionCount` | `COUNT(*)` of all the user's transactions in the month |
| 4 | `activeMonths[]` | `to_char(booked_at, 'YYYY-MM')` with counts, newest first, `LIMIT 12`. Feeds the month chips and the "your import is in another month" hint |
| 5 | `expenses`, `income`, `netCashflow` | All debits / all credits in the month (including uncategorised rows, so these totals can be larger than the sum of the breakdown lists); net = income minus expenses |
| 6 | `netWorthAssetsInr`, `netWorthLiabilitiesInr`, `netWorthInr` | Assets = sum of `quantity * unit_price_inr` over all holdings plus the latest balance snapshot of each account whose purpose is `expense` or `investment`. Liabilities = sum of `ABS(balance)` of the latest snapshot of `liability` accounts. Net worth = assets minus liabilities |
| 7 | `reviewQueueCount` | Count of `needs_review = true` across all months |
| 8 | `budgetAlertsCount` | Number of budgets for the month whose debit spending is at least 80% of the limit (`HAVING ... >= limit_amount * 0.8`) |

The "latest snapshot per account" is found with a sub-select of `MAX(as_of_date)` per account joined back to `balance_snapshots`.

### 4.11 `routes/holdings.js`

- `GET /holdings` returns holdings with account name and a computed `valueInr = quantity * unitPriceInr` (null when no price).
- `POST /holdings` verifies the account belongs to the user, then inserts.
- `POST /holdings/snapshots` upserts a balance snapshot with `ON CONFLICT (account_id, as_of_date) DO UPDATE`. This handler does not check that `accountId` belongs to the caller (unlike the holdings POST); see `IMPLEMENTATION.md` section 9.1. The Flutter app has no snapshot screen.

### 4.12 `routes/categoryRules.js`

- `GET /category-rules` lists rules with the category name/icon, ordered `priority DESC, created_at ASC`.
- `POST /category-rules` validates the category belongs to the user and inserts (`priority` default 0, range 0 to 1000).
- `DELETE /category-rules/:id`.
- `POST /category-rules/apply-all` re-runs categorisation over existing rows:
  1. `onlyUncategorized` defaults to true unless the body says `false`. When true, the SQL adds `AND (category_id IS NULL OR needs_review = true)`.
  2. It selects `id, category_id, direction, payee, note, raw_text` for the user. Selecting **`direction`** matters: the next step passes it to `resolveCategory`, and the salary heuristic only fires for credits. Before the fix the column was missing, so every row was treated as a debit.
  3. For each row it calls `resolveCategory(userId, { payee, note, rawText }, direction)`. No match: counted as `unchanged`. Same category as before: `needs_review` is cleared and it is counted `unchanged`. Different category: updated, `needs_review = false`, counted `updated`.
  4. Responds `{ scanned, updated, unchanged }`.

Each row is a separate `UPDATE`; there is no surrounding transaction.

### 4.13 `routes/imports.js`

Uses `multer` with memory storage and a 12 MB file limit.

| Endpoint | Input | Behaviour |
|----------|-------|-----------|
| `GET /imports/inbound-email` | none | Ensures the user has a token (`ensureUserInboundToken`), returns `{ address, token, defaultAccountId, instructions }` |
| `PUT /imports/inbound-email/default-account` | `{ accountId \| null }` | Validates ownership, stores `users.email_default_account_id` |
| `POST /imports/email` | `{ accountId?, subject?, text, html?, incremental, dryRun }` | `parseEmailAlerts`; 422 if no rows. `dryRun` returns the first 10 rows without saving. Otherwise resolves the target account, runs `importStatementBatch` with `source: 'email'`, and writes an `email_ingest_log` row with `from_address = 'manual-paste'` |
| `POST /imports/statement` | `{ accountId, incremental, rows[1..5000] }` | JSON rows (used for CSV parsed in the client) straight into `importStatementBatch` with `source: 'statement'` |
| `POST /imports/statement/excel` | multipart `file`, `accountId`, `incremental`, `dryRun` | `handleFileImport` with `parseExcelBuffer` |
| `POST /imports/statement/pdf` | same | `handleFileImport` with `parsePdfBuffer` |

`handleFileImport` (shared by Excel and PDF):

1. 400 if no file bytes or no valid `accountId`.
2. `incremental` is true unless the field is the string `'false'`; `dryRun` only if `'true'`.
3. Call the parse function. Excel returns an array; PDF returns `{ rows, bank, textPreview }`, so `bank` and `textPreview` go into the response meta. A parser exception returns 422 `Could not parse PDF: …`.
4. Zero rows returns 422 `No rows found in …` plus meta (so the client can show `textPreview`).
5. `dryRun` returns `{ dryRun: true, parsed, rows: first 15, …meta }`.
6. Otherwise `importStatementBatch` and `{ …result, …meta, fileName }`.

### 4.14 `routes/webhooks.js`

`POST /webhooks/inbound-email` is the only unauthenticated write endpoint. Covered in section 8.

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
  payee?, note?, externalRef?, rawText? }
```

Everything after the parser works only with this shape, which is why new bank formats only need a new parser.

### 5.2 `importStatementBatch` (`services/importBatch.js`)

Signature: `{ userId, accountId, rows, incremental = true, source = 'statement' }`.

1. Verify the account belongs to the user (else throws an error with `status: 400`, which the routes turn into a 400 response).
2. Sort rows ascending by `bookedAt` (`localeCompare` on ISO dates; the sort is stable, so same-day rows keep file order).
3. **Watermark.** If `incremental` and the account has `last_import_fingerprint`, find the first sorted row whose fingerprint equals it; start after it (`startIdx = idx + 1`). If no row matches, start from 0.
4. For each remaining row:
   - if `isPlausibleTxnAmount(amount)` is false (not a finite number, <= 0, or above 999,999,999,999.99), count it in `rejected` and skip;
   - call `insertTransaction` with `rawText: row.rawText ?? row.note ?? row.payee`;
   - `inserted`: increment `inserted`, and `needsReview` if no category was resolved; `duplicate`: increment `duplicates`.
5. After the loop, set `lastFingerprint` to the fingerprint of the **last sorted row** (when there are rows) and store it in `financial_accounts.last_import_fingerprint`.
6. Return `{ inserted, duplicates, rejected, skippedBeforeWatermark, needsReview, processed, parsed }`.

The watermark only saves work and avoids re-inserting old rows after a user deleted them; the unique key is the real protection against duplicates, and it applies even when `incremental` is false. Because the fingerprint includes the amount, re-importing a statement whose amounts were corrected will not find the old watermark and will process every row.

### 5.3 What the "Skip duplicates" switch really does

In the Import page the switch is labelled "Skip duplicates" and sent as `incremental`. It only controls the watermark skip (step 3). Duplicate rows are rejected by the database regardless.

### 5.4 `services/dedupe.js`

```js
const raw = `${userId}|${accountId}|${bookedAt}|${amount}|${direction}|${ref}`;
return createHash('sha256').update(raw).digest('hex').slice(0, 32);
```

where `ref = externalRef || payee || ''`. `fingerprintFromRow` computes the same key from an `ImportRow`, which is how the watermark and the stored `dedupe_key` stay comparable.

Consequences (all follow directly from the formula):

- Re-importing the same file is idempotent.
- The amount is part of the key. A row first imported with a wrong amount and later re-parsed correctly gets a different key, so it is inserted as a new row and the wrong one stays until deleted.
- Two genuine transactions on the same day with the same amount, direction, and payee (and no `externalRef`) have the same key; the second is counted as a duplicate and dropped. No parser currently sets `externalRef`.
- Editing a transaction does not change its stored `dedupe_key`.

### 5.5 `services/insertTransaction.js`

1. If the input has no `categoryId`, call `resolveCategory(userId, { payee, note, rawText }, direction ?? 'debit')`.
2. `needsReview = !categoryId`.
3. `dedupeKey = makeTransactionDedupeKey(userId, input)`.
4. `INSERT … RETURNING id` with `payee`/`note` trimmed (empty becomes null) and `source` defaulting to `manual`.
5. On Postgres error code `23505` (unique violation) return `{ status: 'duplicate', dedupeKey }`; any other error is rethrown. Success returns `{ status: 'inserted', id, dedupeKey, categoryId }`.

---

## 6. Categorisation

### 6.1 Resolution order

`resolveCategory(userId, fields, direction)` in `services/categorize.js`:

1. **User rules.** Load all of the user's rules `ORDER BY priority DESC, created_at ASC`. For each, lower-case the needle and test `includes` against the payee (`payee_contains`), note (`note_contains`) or raw text (`raw_contains`). The first hit wins and returns its `category_id`.
2. **Built-in heuristics** (`resolveCategoryByHeuristic` in `categoryHeuristics.js`).
3. **No match** returns `null`, so the transaction is inserted with `category_id NULL` and `needs_review = true`.

### 6.2 `categoryHeuristics.js`

A fixed list of `{ slug, direction?, keywords[] }`. The haystack is `payee + note + rawText`, lower-cased. Entries are tried in list order and the first entry with a matching keyword whose category (looked up by slug for that user) exists wins. Only the `salary` entry has a `direction` (`credit`), so for a debit it is skipped.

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

The list order is the priority, so a specific merchant listed earlier beats a generic keyword listed later. Caveat: user rules and every heuristic except `salary` ignore direction, so a credit can be given an expense category (see `IMPLEMENTATION.md` section 9.1).

### 6.3 `categoryValidation.js`

`assertCategoryMatchesDirection(userId, categoryId, direction)` loads the category (must belong to the user, else 400 `Invalid category`) and throws an error carrying `status: 400` if:

- the transaction is a **debit** and the category `kind` is not `expense` (message tells the user to use Transport, Food, etc.);
- the transaction is a **credit** and the category `kind` is not `income` (message tells the user to use Salary or Other income).

It is called by `PATCH /transactions/:id` and `PATCH /transactions/:id/category`. The Flutter assign-category dialog also filters the dropdown by kind, so the error is mostly a safety net.

### 6.4 Why salary shows under "Income by category", not "Spending"

A salary credit resolves (via the `salary` heuristic, credit only) to the `salary` category, whose kind is `income`. The spending query joins only expense-kind categories and debit rows, so the salary is excluded from "Spending by category". The income query joins income-kind categories and credit rows, so it appears under "Income by category" and in the **Received** total.

This is also why the `apply-all` direction fix mattered: without `direction`, the heuristic's `rule.direction !== direction` check compared `'credit'` against the default `'debit'`, so the salary rule never matched.

---

## 7. Parsers in detail

All parsers live in `apps/api/src/services/parsers/`.

### 7.1 `rowUtils.js`

| Export | Behaviour |
|--------|-----------|
| `normalizeDate(raw)` | Returns `YYYY-MM-DD` or `null`. Accepts: ISO `YYYY-MM-DD`; `DD Mon YYYY` (e.g. `02 Jun 2026`, month abbreviation case-insensitive); three-part dates split on `/` or `-` as `YYYY-MM-DD`, `DD-MM-YYYY`, or `DD-MM-YY` (two-digit year above 50 becomes 19xx, else 20xx). Day-first is assumed for ambiguous forms |
| `MAX_IMPORT_TXN_INR` | `999_999_999_999.99`, the largest value `NUMERIC(14,2)` can hold |
| `isPlausibleTxnAmount(n)` | Finite number, `> 0`, `<= MAX_IMPORT_TXN_INR` |
| `parseAmount(raw)` | Strips commas, rupee sign, spaces and any non-numeric characters, `parseFloat`, returns the absolute value or `null` for NaN or non-positive |
| `directionFromText(text, amountRaw)` | Regex on the text: `cr`, `credit`, `credited`, `received`, `deposited` give `credit`; `dr`, `debit`, `debited`, `spent`, `paid`, `purchase` give `debit`. Otherwise a `-` in the raw amount means debit, `+` means credit, and the default is `debit` |
| `rowsFromTable(data)` | Turns a spreadsheet-like table into rows (below) |
| `pushRow` (private) | Converts one table row into an `ImportRow` |

**`rowsFromTable`** accepts either an array of arrays (first row is the header) or an array of objects.

For arrays, the header row is lower-cased and each cell is matched by substring to a role:

| Header contains | Role |
|-----------------|------|
| `date` (but not `value`) | `date` |
| `value` and `date` | `valueDate` (recognised, not used further) |
| `amount` or `amt` | `amount` |
| `withdrawal` / `withdraw` | `withdrawal` |
| `deposit` | `deposit` |
| `balance` | `balance` (recognised, not used further) |
| `direction` or exactly `dr/cr` | `direction` |
| `payee`, `description`, `narration`, `particular` | `payee` |
| `note`, `remark` | `note` |

If there is no `date` column, or neither an `amount` column nor a withdrawal/deposit column, the first row is treated as data and a default layout is assumed (`date` = column 0, `amount` = 1, `payee` = 2).

`pushRow`: the date goes through `normalizeDate` (rows with an unparseable date are skipped, which also drops header-like or total lines). If a withdrawal or deposit value is present, it decides both amount and direction (withdrawal means debit, deposit means credit; if both are present the larger one wins). Otherwise the single `amount` column is used and the direction comes from `directionFromText` on the direction cell and payee. `rawText` is `date | payee | amount`.

For arrays of objects it finds the date, amount, payee and direction keys by substring on the key names and delegates to the same `pushRow`. Note the object path does not look for withdrawal/deposit keys.

### 7.2 `emailParser.js`

`parseEmailAlerts({ subject, text, html })` joins subject, text and tag-stripped html into one body, then:

1. `parseSingleAlert(body)`: the first amount matched by `Rs.`/`INR`/`₹` followed by digits, or by `debited|credited|spent|paid [with|for|by] … digits`. Date: first `dd-mm-yy(yy)`/`dd/mm/yy(yy)` or ISO date, else **today (UTC)**. Direction from `directionFromText(body, …)`. Payee: `VPA: …` or `UPI-…`, else a capitalised phrase after `at`/`to`/`from`. `rawText` is the first 4000 characters.
2. If that produced at most one row, also scan line by line (`parseLine`, lines of at least 12 characters, amounts above 50,000,000 are ignored in this path), skipping lines already present.
3. At most 20 rows are returned.

### 7.3 `excelParser.js`

`parseExcelBuffer(buffer)` uses the `xlsx` package (`cellDates: true`), takes the **first sheet only**, converts it to arrays (`header: 1`) and calls `rowsFromTable`. If that yields nothing it retries with the sheet as objects.

### 7.4 `pdfParser.js`

`parsePdfBuffer(buffer)` runs `pdf-parse` to get plain text, calls `parsePdfText(text)`, and returns `{ rows, bank, textPreview }` where `textPreview` is the first 500 characters (useful when parsing fails).

`parsePdfText(text)` is synchronous and exported separately so tests can call it. It tries bank parsers **in this order**: `scb`, `hdfc`, `icici`, `sbi`, `axis`, `generic`. The first parser that returns **at least 3 rows** wins and its name is reported as `bank`. If none reaches 3 rows, it runs the generic parser again and returns whatever it finds (`bank: 'generic'`), or `bank: 'unknown'` with no rows.

The non-SCB parsers are line-based heuristics:

| Parser | Gate (must match the text) | Line handling |
|--------|---------------------------|---------------|
| `parseHdfcText` | contains `hdfc` | lines with `hdfc`, `upi`, `neft`, `imps` or a `d/m/yy` date go to `parseBankLine` |
| `parseIciciText` | contains `icici` | lines with `icici`, `upi`, `debited`, `credited` |
| `parseSbiText` | `state bank`, `sbi`, `yono` or `sbiin` | `parseSbiLine` first (date + `amount Dr/Cr`), then `parseBankLine` |
| `parseAxisText` | `axis bank` or `axis` | lines with axis/upi/neft/imps/debited/credited or a date |
| `parseGenericTableText` | none | every line of 10+ characters through `parseBankLine` |

`parseBankLine` finds a date (numeric or `DD Mon YYYY`) and an amount (`1,234.56` with optional CR/DR, or `Rs./INR/₹ amount`), derives the direction with `directionFromText`, and uses the remaining text as payee. Each parser finishes with `dedupeRows`, which removes rows with identical date, amount, direction and payee within the file.

### 7.5 `scbParser.js` deep dive (Standard Chartered savings statements)

#### Why PDF text is "glued"

`pdf-parse` returns the text of each table cell with no separators between columns. From the regexes and the test fixture in this repo, a statement row comes out like this:

- The **Date** and **Value Date** columns are printed back to back: `02 Jun 202602 Jun 2026`.
- The narration (which can span several lines), the cheque column, the amount column and the running balance are concatenated without spaces, e.g. `…SCBL003600120,550.00244,289.47`.
- Continuation lines of a narration appear on their own lines and have to be glued back onto the row above.

(This description is inferred from the parser code and the test fixture; I did not have the original PDF.)

The consequence is that the transaction amount cannot be found by "the last number on the line": digits from the narration or from the reference (`SCBL0036001`) run directly into the amount.

#### The pipeline in `parseScbText(text)`

1. **Gate.** Return `[]` unless the text contains `SCBL` followed by 7 digits (or "standard chartered") **and** the table header matches `SCB_TABLE_HEADER` (`Description Cheque`, `Deposit Withdrawal Balance`, or the glued `DepositWithdrawalBalance`, case-insensitive). Without the header the parser refuses to guess, so the next bank parser gets a chance.
2. **`collapseScbStatement(text)`** walks the lines. It drops blank lines and page furniture (`MR YASH…`, a lone `Date`/`Value`/`Balance`, lines starting `DescriptionCheque`, `Page  of N`). A line starting with the doubled date (`ROW_START`) begins a new chunk; any other line is appended to the current chunk with **no separator**. The result is one string per transaction. Note the filter for `MR YASH` is hard-coded to the account holder's name line.
3. For each chunk, read the booked date from the first date and take the rest as `body`.
4. **Balance forward.** A body containing `BALANCE FORWARD` is not a transaction: its trailing amount (`popBalanceFromEnd`) seeds `prevBalance`.
5. **`extractTxnAndBalance(body, prevBalance)`** (exported for tests):
   - `popBalanceFromEnd` reads the running balance from the **right end**: the leftmost match of a grouped number `\d{1,3}(,\d{3})+\.\d{2}` anchored at the end, or else `\d{1,9}\.\d{2}`. Anchoring at the end and taking the leftmost valid start is what keeps the balance from swallowing digits to its left.
   - What remains is passed to `popWithdrawalOrDepositColumn`.
6. **Direction** comes from the balance movement: `balance > prevBalance` is a credit, otherwise a debit; if the balance is unchanged, or there is no previous balance, it falls back to `directionFromText` on the description. Then `prevBalance` is advanced to the new balance.
7. **Payee** is shortened by `shortenPayee` (below). `rawText` is the first 500 characters of the chunk.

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

The real balance movement is the ground truth, so the amount is validated against arithmetic rather than against a guess about where digits end.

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

`shortenPayee(description)` makes the narration readable. Checked in order: `UPI/<ref>/<name>/…` gives `<name>`; `ATM WITHDRAWAL…` gives `ATM withdrawal`; `PURCHASE <merchant> PUNE IN` gives the merchant (default `Card purchase`); text containing `GROWW PAY SERVICES` gives `GROWW (auto-debit)`; starting with `NACH DR` gives `Indian Bank (NACH)` or `NACH debit`; starting with `NEFT ` extracts the name between the reference and `HSBC BANK`/`BATCHID:`/`/ACC/`; anything else is the first 120 characters. `tidyLabel` then inserts spaces at lower-to-upper case boundaries and caps the label at 80 characters. The patterns are anchored at the start (`^NACH DR`), so a narration that begins with a long reference number, as in the test fixture's Indian Bank row, keeps its long raw description as the payee.

#### Known limits

- No header, no parse: statements whose table header is not found fall through to the other parsers.
- Chain dependence: when a row cannot be resolved it is skipped **without** advancing `prevBalance`. The next rows are then checked against a stale balance and may be dropped too. I ran the fixture from the PDF test: it yields three rows (CAFE 100, the NACH row at 20,550, GROWW at 10,000). The `NEFT SALARY` row fits no candidate (its glued amount reads 112,275.00 against a balance change of 10,000), and the `PURCHASE` and `ATM` rows after it are then compared against the stale balance and dropped as well. The fixture's balance column is synthetic, so this shows the cascade behaviour rather than a real-statement failure; the test only requires at least 3 rows.
- The tolerance means the accepted amount does not have to equal the balance change exactly: in the card purchase unit test the balance changes by 9,316.88 and the chosen amount is 9,066.88, which is within 3.5%.
- Hard-coded `MR YASH` line filter and Pune-specific purchase pattern.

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

`apps/api/test/parsers.test.js` uses Node's built-in test runner (`node:test` and `node:assert/strict`). There are 12 tests, all on pure parser functions, no database:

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

Run:

```bash
cd apps/api
npm run test      # node --test test/*.test.js
```

Not covered by automated tests: routes, SQL, services that touch the database (`importBatch`, `insertTransaction`, categorisation), and all Flutter code (`apps/flutter/test/widget_test.dart` is a placeholder).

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
  - `uploadStatementFile(endpoint, fileName, bytes, accountId, incremental, dryRun)` sends a multipart request with fields `accountId`, `incremental`, `dryRun` and the file part named `file`.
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
- Shell routes: `/` Dashboard, `/transactions`, `/accounts`, `/budgets`, `/net-worth`, `/import`, `/rules`.
- `/transactions` reads query parameters and builds `TransactionsPage(key: ValueKey(state.uri.toString()), initialMonth: q['month'], initialCategoryId: q['categoryId'], initialCategoryName: q['categoryName'], initialReviewOnly: q['needsReview'] == 'true')`. The `ValueKey` on the full URI is what makes the page rebuild its state (and re-run `initState`/`_load`) when navigation changes only the query string.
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

- `shellDestinations`: Dashboard `/`, Transactions `/transactions`, Import `/import`, Accounts `/accounts`, Budgets `/budgets`, Net worth `/net-worth`.
- `_selectedIndex(location)` matches by `startsWith` (and exactly `/` for the dashboard) and **falls back to index 0**. `/rules` is not a destination, so on that page the Dashboard item is highlighted and the compact app bar title reads "Dashboard".
- Compact: `Scaffold` with an `AppBar` (title = selected label, sign-out icon) and a bottom `NavigationBar`.
- Medium/expanded: a custom `_SideNav` (replaced Flutter's `NavigationRail`, whose extended mode right-aligned labels away from icons). Expanded (248px): logo + app name, full-width `_NavItem` rows (icon + left-aligned label, tinted pill when selected), and a footer with user avatar, name and sign-out. Medium (76px): same items icon-only with tooltips.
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
| `MonthChipBar` | `month_chips.dart` | "Viewing month" label, up to 8 `FilterChip`s (the selected month plus months from `activeMonths`, newest first), a "Choose another month…" `ActionChip`, and a "Selected: …" label. Static `formatMonthLabel('2026-06')` returns `Jun 2026` and is reused by pages |
| `showMonthPickerDialog` | `month_picker.dart` | Dialog with a year dropdown (2020 to 2030) and a 3-column month grid; returns `YYYY-MM` or null |
| `TransactionRowCard` | `transaction_row_card.dart` | One transaction as a tappable card: day and month, payee, "icon category · account" (or "No category yet"), an orange "Tap to choose a category" pill when `needsReview`, signed amount coloured by direction, optional delete icon |
| `CategoryBreakdownList` | `category_breakdown_list.dart` | Rows of icon, name, amount and a progress bar scaled to the largest total. When `onCategoryTap` is provided each row is an `InkWell` with a chevron and calls back with `(categoryId, name)` |

### 10.9 Feature pages

All pages sit inside `AdaptiveContent` and load their data with `ApiClient` in `initState`.

#### Dashboard (`features/dashboard/dashboard_page.dart`)

- State: `_month` (starts at `currentMonthKey()`), `_data`, `_loading`, `_error`.
- `_load()` calls `GET /dashboard/summary?month=$_month`. Changing the month (chip or dialog) sets `_month` and reloads. The "Reload overview" button reloads.
- Layout by tier: compact is a single column (stat cards, spending panel, sidebar); medium is a 2-column stat grid then a 3:2 row (spending panel and sidebar); expanded is a 4-column stat grid then a 3:2 row.
- Four stat cards: Spent (`expenses`), Received (`income`), Net (`netCashflow`), Net worth (`netWorthInr`, falling back to `netWorthAssetsInr`).
- `_MonthActivityHint` appears only when the selected month has no transactions but `activeMonths` is not empty; it suggests the most recent active month with a button to switch.
- `_SpendingPanel` renders `spendByCategory` with `CategoryBreakdownList` (orange bars).
- **Drill-down:** `_openCategoryTransactions(categoryId, name)` calls `context.push` with `Uri(path: '/transactions', queryParameters: { month, categoryId, categoryName })`, using the month from the response (falling back to `_month`).

#### Dashboard sidebar (`features/dashboard/dashboard_sidebar.dart`)

Two stacked cards. "Income by category" renders `incomeByCategory` (green bars, compact rows, same tap callback). "Needs attention" shows an "All clear" tile when there are no budget alerts and no review items; otherwise a budget-alert tile ("View budgets" pushes `/budgets`) and an uncategorised tile ("Review transactions" pushes `/transactions?needsReview=true`).

#### Transactions (`features/transactions/transactions_page.dart` and `transaction_labels.dart`)

- Constructor arguments `initialMonth`, `initialCategoryId`, `initialCategoryName`, `initialReviewOnly` seed the state in `initState` (this is how the router parameters reach the page).
- `_load()` runs five requests in parallel with `Future.wait`: the transaction list (`_buildTxnQueryPath()`), `/accounts`, `/categories`, `/transactions/review-count`, and `/dashboard/summary?month=` (only to get `activeMonths` for the chips). There is no `try/catch` here, so a failed request leaves the progress bar visible.
- `_buildTxnQueryPath()`: in review-only mode it is `/transactions?needsReview=true` (month and category are ignored); otherwise `/transactions?month=<m>` plus `&categoryId=<id>` when a category filter is active, with URL encoding.
- UI order: `PageHeader` ("Import bank statement" and "Add transaction manually"), `ReviewQueueBanner` (from `transaction_labels.dart`, shown only when the global review count is above 0, with "Show uncategorised list" and "Apply saved category rules"), the category filter chip ("Category: X — tap to show all", which clears the filter), `MonthChipBar` (hidden in review-only mode), the review-only chip, a progress bar, an `EmptyState` or the `ListView.builder` of `TransactionRowCard`s.
- "Apply saved category rules" (`_autoCategorise`) posts `/category-rules/apply-all` with `onlyUncategorized: true` and shows a snackbar "Auto-matched N of M uncategorised transactions".
- Tapping a row opens the assign-category dialog (`_fixCategory`): the dropdown lists only categories whose `kind` matches the direction (debit: expense, credit: income) plus "— Still uncategorised —", and a checkbox "Remember: auto-categorise similar descriptions". Save calls `PATCH /transactions/:id/category` with `{ categoryId, createRule }`. Errors show in a snackbar.
- The delete icon asks for confirmation, then `DELETE /transactions/:id`.
- `_AddTransactionDialog`: account, amount, Expense/Income, payee, category (all categories, not filtered by kind). The booked date is always today (the dialog has no date field). It posts `/transactions`.
- `transaction_labels.dart` holds `ReviewQueueBanner` and `directionLabel` ("Received"/"Spent").

#### Import (`features/import/import_page.dart`)

- Two tabs (`TabController` with `SingleTickerProviderStateMixin`): "Bank file" and "Email alert". Above them: account dropdown (only accounts with `purpose == 'expense'`), the "Skip duplicates" switch, an error line, and a result card.
- On start it loads accounts and `GET /imports/inbound-email` (if a default account is set it becomes the selected account).
- **Bank file tab.** `_pickFile` uses `file_picker` (extensions csv, txt, xlsx, xls, pdf, with bytes). By extension:
  - `.pdf` / `.xlsx` / `.xls`: immediately upload with `dryRun=true` to `/imports/statement/pdf` or `/imports/statement/excel` to show a parse preview (the result card says "Parse preview … rows parsed (not saved yet)"). The preview list shows the first 5 of the up to 15 rows the server returns.
  - Anything else (CSV/TXT): decode as UTF-8 and parse locally with `CsvStatementParser`.
- "Save transactions to account" (`_uploadFile`): PDF/Excel are uploaded again, this time without `dryRun`; CSV rows are posted as JSON to `/imports/statement`. The result card then shows "Inserted N, skipped N duplicates, rejected N" plus the detected bank for PDFs, and a snackbar "Imported N new rows".
- **Email alert tab.** Shows the forward address with a copy button, subject/body fields, "Preview parsed rows (no save)" (`dryRun: true` to `/imports/email`) and "Save email transactions", plus a dropdown to set the default account for forwarded mail (`PUT /imports/inbound-email/default-account`).
- The result card's hint for rows still needing categories says "tap Auto-match", which predates the button rename to "Apply saved category rules".

#### Budgets (`features/budgets/budgets_page.dart`)

- `_load()` fetches expense categories, the dashboard summary (for `activeMonths`), and `GET /budgets?month=`.
- "Set monthly spending limit" opens a dialog (category dropdown of expense categories, limit) and sends `PUT /budgets` with the selected `_month`.
- Cards: stacked on compact, a `Wrap` of fixed-width cards (320 or 360) on wider tiers. The bar is red for `alert == 'over'`, orange for `'warning'`, otherwise the theme primary colour, with "Over budget" / "Approaching limit" text.

#### Accounts (`features/accounts/accounts_page.dart`)

- Lists `GET /accounts` in a grid of 1, 2 or 3 columns by tier. "Create bank or wallet account" opens a dialog (name, type, purpose) that posts `/accounts`. The type list in the dialog omits `other`. There is no edit or delete UI.

#### Rules (`features/rules/rules_page.dart`)

- Route `/rules` (not in the navigation). Loads rules and categories (expense only).
- "Create new matching rule" posts `{ matchType: 'payee_contains', matchValue, categoryId }`; the delete icon calls `DELETE /category-rules/:id`.
- "Re-run all rules on transactions" asks for scope: "Uncategorized only" (`onlyUncategorized: true`) or "All transactions" (`false`, which may override categories set by hand), then calls `apply-all` and shows "Updated N of M transactions".

#### Net worth (`features/net_worth/net_worth_page.dart`)

- Loads `/holdings` and the user's investment accounts. Shows a summary card ("Investments (manual)", the sum of holding values, which is not the same figure as the dashboard's net worth, since that also includes balance snapshots and liabilities), a card list on compact and a `DataTable` on wider tiers, and an "Add holding" dialog (`POST /holdings` with today as `asOfDate`). It does not use `PageHeader`.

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
4. `routes/imports.js` `handleFileImport` runs `parsePdfBuffer`, which extracts text with `pdf-parse`, then `parsePdfText` tries `scb`, `hdfc`, `icici`, `sbi`, `axis`, `generic` in order (`pdfParser.js`; SCB logic in `scbParser.js`).
5. The dry run returns `{ dryRun, parsed, rows (first 15), bank, textPreview }`; the page shows a "Parse preview" and the first 5 rows.
6. User presses "Save transactions to account": same upload with `dryRun=false`.
7. `importStatementBatch` sorts rows, applies the watermark, rejects implausible amounts, and for each row calls `insertTransaction` (category resolution, dedupe key, `INSERT`, `23505` handled as duplicate).
8. The account's `last_import_fingerprint` is updated and the counts return to the page: "Inserted N, skipped N duplicates, rejected N. Bank: scb."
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
3. Tap calls `_openCategoryTransactions(categoryId, name)`, which pushes `/transactions?month=2026-06&categoryId=<uuid>&categoryName=Food%20%26%20Dining`.
4. In `app_router.dart` the `/transactions` builder reads the query parameters and builds `TransactionsPage` with `ValueKey(uri)` and the `initial*` arguments.
5. `TransactionsPage.initState` copies them into state and calls `_load()`; `_buildTxnQueryPath()` produces `/transactions?month=2026-06&categoryId=<uuid>`.
6. `GET /transactions` applies the month window and `t.category_id = $n`.
7. The page shows the "Category: Food & Dining — tap to show all" chip; tapping it clears `_categoryId` and reloads the whole month.

### 11.5 Forwarded alert email via webhook

1. The user copies their address from Import, "Email alert" tab (`alerts+<token>@<domain>`) and sets up forwarding (`INBOUND_EMAIL_SETUP.md`).
2. The mail service calls `POST /webhooks/inbound-email?secret=…` with `from`, `to`, `subject`, `text`.
3. The route checks the secret, extracts the token from `to`, and loads the user (`resolveUserByInboundToken`).
4. `parseEmailAlerts` extracts amount, direction, date and payee. Zero rows: log and return `parsed: 0`.
5. `resolveEmailTargetAccount` picks the account (default account, else oldest expense account).
6. `importStatementBatch` (incremental, `source: 'email'`) inserts through the same `insertTransaction` path as statements.
7. An `email_ingest_log` row records parsed and inserted counts; the response is `{ ok: true, inserted, duplicates, needsReview, … }`.

---

## 12. Design decisions and gotchas

| Topic | Decision or behaviour | Why |
|-------|-----------------------|-----|
| Flutter, not React | One Flutter codebase for web, Android and iOS | Single client codebase and a path to Android SMS; the earlier React web scaffold was removed (see `IMPLEMENTATION.md` section 2.6) |
| Balance delta, not an amount cap | SCB amounts are validated against `|new balance - previous balance|` | A cap hides symptoms, still lets wrong amounts below the cap through, and rejects legitimate large transactions (section 7.5) |
| Month-only picker | Chips plus a year/month dialog; no day picker | Overview, budgets and lists are monthly; a day calendar suggested a filter the app does not offer |
| Card list, not `DataTable` | Transactions use `TransactionRowCard` on every tier | The wide `DataTable` wrapped payee text one letter per line on web |
| Dedupe includes the amount | Key = user, account, date, amount, direction, payee or `externalRef` | Distinguishes genuinely different same-day transactions. Cost: a corrected re-parse is not recognised as the same row, and identical same-day lookalikes collapse (section 5.4) |
| 500-row cap | `GET /transactions` has `LIMIT 500` and no pagination | Simple month-scoped lists; the uncategorised-only view spans all months and can hit the cap |
| Categories have a `kind` | Debits need expense categories, credits income | Keeps salary out of spending and spending out of income breakdowns |
| Review queue | Unresolved rows get `needs_review = true` instead of a catch-all category | Charts stay accurate; the user decides once and can save a rule |
| `/rules` not in navigation | Page exists but is only reachable by URL | Follow-up item; the nav highlights Dashboard on that route |
| Stale dev server | `flutter run -d web-server` can serve an old `main.dart.js` | Use a fresh process and a private window when a UI change "does nothing" (section 2.5) |
| Manual create is not kind-checked | `POST /transactions` accepts any owned category | Only the PATCH routes validate; the dialog does not filter by kind |
| Numeric formatting | Money is `NUMERIC(14,2)` in Postgres, JS `number` in the API, and shown with zero decimals in the UI (`formatInr`) | Exact storage, simple transport; paise are not displayed |
| Month defaults | Server default month is UTC; the Flutter month key is local time | Only matters if a caller omits `month`; the app always sends it |
| Email parser caps | `parseLine` ignores amounts above 50,000,000 | Separate from the statement path; the import cap is `MAX_IMPORT_TXN_INR` |

---

## 13. Per-file index

### 13.1 `apps/api/db/`

| Path | Purpose |
|------|---------|
| `init.sql` | Full current schema for a fresh database |
| `002_rules_import_review.sql` | Adds `needs_review`, `last_import_fingerprint`, `category_rules` to an older database |
| `003_grants_expense_role.sql` | Grants for role `expense` (run as superuser on Homebrew Postgres) |
| `004_email_ingestion.sql` | Adds inbound email token, default account and `email_ingest_log` to an older database |

### 13.2 `apps/api/src/`

| Path | Purpose |
|------|---------|
| `index.js` | Express app: middleware, route mounting, `/health`, error handler, listen |
| `db.js` | `pg.Pool` and `query()` helper |
| `defaultCategories.js` | Default category list and `seedCategoriesForUser` |
| `middleware/auth.js` | `signToken` (30-day JWT) and `requireAuth` |
| `routes/auth.js` | `POST /auth/register`, `POST /auth/login` |
| `routes/me.js` | `GET /me` |
| `routes/categories.js` | List and create categories |
| `routes/accounts.js` | List, create, patch accounts |
| `routes/transactions.js` | List (filters), review count, create, edit, assign category (+ rule), delete |
| `routes/budgets.js` | `GET /budgets` with spent and alert level; `PUT /budgets` upsert |
| `routes/dashboard.js` | `GET /dashboard/summary` |
| `routes/holdings.js` | Holdings list/create and balance snapshots |
| `routes/categoryRules.js` | Rules CRUD and `apply-all` |
| `routes/imports.js` | Inbound email info, email paste, JSON/Excel/PDF statement import |
| `routes/webhooks.js` | Public inbound-email webhook |
| `services/categorize.js` | `resolveCategory`: user rules then heuristics |
| `services/categoryHeuristics.js` | Built-in keyword to category-slug rules |
| `services/categoryValidation.js` | Debit needs expense category; credit needs income category |
| `services/dedupe.js` | `makeTransactionDedupeKey`, `fingerprintFromRow` |
| `services/importBatch.js` | `importStatementBatch`: sort, watermark, plausibility, insert loop, counts |
| `services/insertTransaction.js` | Single insert with category resolution and duplicate handling |
| `services/inboundEmail.js` | Token generation, address formatting, recipient parsing, target account fallback |
| `services/parsers/rowUtils.js` | Dates, amounts, direction, table to rows, amount limits |
| `services/parsers/emailParser.js` | Bank alert email to rows |
| `services/parsers/excelParser.js` | First sheet of an Excel file to rows |
| `services/parsers/pdfParser.js` | PDF text extraction and the ordered bank parsers |
| `services/parsers/scbParser.js` | Standard Chartered statement parser (collapse, balance chain, payee shortening) |

### 13.3 `apps/api/test/` and config

| Path | Purpose |
|------|---------|
| `test/parsers.test.js` | 12 parser unit tests (`npm run test`) |
| `package.json` | Scripts (`dev`, `start`, `test`) and dependencies |
| `.env.example` | Environment variable template |

### 13.4 `apps/flutter/lib/`

| Path | Purpose |
|------|---------|
| `main.dart` | Bootstrap auth, providers, `MaterialApp.router` |
| `router/app_router.dart` | GoRouter: auth redirect, shell route, `/transactions` query parameters |
| `core/api/api_config.dart` | `API_BASE` compile-time constant |
| `core/api/api_client.dart` | HTTP wrapper, error formatting, multipart upload |
| `core/auth/auth_state.dart` | Token storage, bootstrap, login/register/logout |
| `core/layout/breakpoints.dart` | Layout tiers, `AdaptiveContent`, `ScrollableTableFrame` |
| `core/layout/adaptive_shell.dart` | Navigation (bottom bar, rail, extended rail) and sign-out |
| `core/theme/app_theme.dart` | Material 3 theme |
| `core/theme/spacing.dart` | Spacing tokens |
| `core/utils/format_inr.dart` | Rupee formatting and `currentMonthKey` |
| `core/utils/json_parse.dart` | Safe number/string conversion |
| `core/utils/display_text.dart` | `formatPayeeLabel` |
| `core/utils/csv_statement_parser.dart` | Client-side CSV to import rows |
| `core/widgets/page_header.dart` | `PageHeader` |
| `core/widgets/page_section.dart` | `PageSection` |
| `core/widgets/empty_state.dart` | `EmptyState` |
| `core/widgets/month_chips.dart` | `MonthChipBar` and month label formatting |
| `core/widgets/month_picker.dart` | `showMonthPickerDialog` |
| `core/widgets/transaction_row_card.dart` | `TransactionRowCard` |
| `core/widgets/category_breakdown_list.dart` | `CategoryBreakdownList` (tappable rows) |
| `features/auth/login_page.dart` | Login screen |
| `features/auth/register_page.dart` | Registration screen |
| `features/dashboard/dashboard_page.dart` | Overview: stat cards, spending panel, drill-down |
| `features/dashboard/dashboard_sidebar.dart` | Income by category and "Needs attention" |
| `features/transactions/transactions_page.dart` | Transactions list, filters, assign-category dialog, add dialog |
| `features/transactions/transaction_labels.dart` | `ReviewQueueBanner`, `directionLabel` |
| `features/import/import_page.dart` | Bank file and email alert import |
| `features/budgets/budgets_page.dart` | Budgets list and set-limit dialog |
| `features/accounts/accounts_page.dart` | Accounts grid and create dialog |
| `features/rules/rules_page.dart` | Category rules list, create, delete, re-run |
| `features/net_worth/net_worth_page.dart` | Holdings and add-holding dialog |
| `apps/flutter/test/widget_test.dart` | Placeholder test (outside `lib/`) |
| `apps/flutter/tool/serve_web.py` | Serves `build/web` with caching disabled for dev (outside `lib/`) |

---

## 14. Change log

| Date (IST) | Change to the code explanation |
|------------|--------------------------------|
| 2026-10-24 | Initial walkthrough covering the database, API, ingestion pipeline, categorisation, parsers (including the Standard Chartered deep dive), inbound email, tests, the Flutter app, end-to-end flows, design decisions and the per-file index, written against the code as of pass 4 (SCB column parser, UI/UX overhaul, category drill-down, apply-all direction fix). |
