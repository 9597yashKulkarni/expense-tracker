# Expense Tracker — Implementation Document

> **Living document.** Update this file whenever requirements change or a phase ships.  
> **Last updated:** 2027-01-01 (IST, SQLite support added to Django backend for zero-DB hosting such as PythonAnywhere free tier; previous pass 2026-12-31)  
> **Branch reference:** `cursor/expense-tracker-2c67`  
> **Companion doc:** [`CODE_WALKTHROUGH.md`](CODE_WALKTHROUGH.md) — file-by-file explanation of how the code works. Update it in the same change as this file.  
> **Maintainers:** When you finish a feature, edit §5 (implemented), §6 (roadmap checkboxes), add a line to §10 (changelog), and update `CODE_WALKTHROUGH.md`.

---

## 1. Product summary

### 1.1 Problem

Users (starting with the owner) track money in **Excel manually** — every debit/credit typed by hand, categories summed by hand, no automatic bank/UPI feed, no shared household view, no structured net worth.

### 1.2 Solution

A **self-hostable** expense and net-worth platform for **India (INR)** that:

- Ingests spend from **bank email alerts**, **statement uploads** (PDF / Excel / CSV for several banks) and **manual/cash** entry (AA later, optional). Android SMS was planned and is **dropped for now** (iOS cannot read SMS, and iOS parity matters).
- **Categorises** transactions (rules + user corrections; ML/LLM later for ambiguous lines).
- Supports **monthly budgets** with **in-app** warnings (80% / 100%).
- Supports **multi-user** accounts, **households**, and a **merged household dashboard** (spend + net worth from consented accounts only; optional household budgets set by the owner).
- Tracks **investments / net worth** via holdings: CAS (CAMS/KFintech, NSDL/CDSL) PDF import, broker holdings import, a manual AMFI NAV refresh for mutual funds, plus balance snapshots.
- Can **re-check earlier imports**: re-reads the stored bank text of old rows with the current parsers and corrects rows that were read wrongly.

### 1.3 Primary user today

- **Owner-only** deployment first; **public signup** later on the same codebase.
- Replaces personal Excel workflow before household automation is complete.

### 1.4 Explicit non-goals (current)

| Item | Status |
|------|--------|
| Account Aggregator (AA) | **Out of scope** until TSP/partner + budget |
| Tax export / capital gains | Out of scope |
| Bill reminders | Out of scope |
| Push notifications for budgets | Out of scope (in-app only) |
| Monetization / billing | Designed later, not implemented |
| Splitwise-style IOU settlement | Lower priority than merged household view |

---

## 2. Locked requirements

### 2.1 Users & households

| Requirement | Decision |
|-------------|----------|
| Authentication | Email + password; JWT session (~30 days) |
| Data isolation | Each user sees only their data by default |
| Sharing | Owner grants access; members join **households** |
| Household view | **Merged** view of **consented** linked accounts (spend + NW), not shared-bills-only |
| Household size | Max **6** members, **enforced** (`HOUSEHOLD_MAX_MEMBERS` in `householdCore.js`; checked on invite and on join). One household per user (unique index on `household_members(user_id)`) |
| Consent | Per **account**, never per person: an account is visible in household views only when `share_with_household = true` **and** its `household_id` is the household **and** its owner is a current member (`sharedAccountsSql`). Members see payee/note/amount/category of shared transactions plus the latest balance and the total holdings value of each shared account (not individual holdings); never `raw_text`, never private accounts |
| Revoked share | Immediate: un-sharing, leaving, removal or deleting the household clears the flags (a database trigger is the backstop), so the data disappears from the household views at once. Historical rows are **not deleted**; they stay in the owner's own account |

### 2.2 Money & accounts

| Type | In scope |
|------|----------|
| Savings, current, credit card, UPI, cash (manual) | Yes |
| Investments (MF, demat, FD, etc.) | Yes (manual holdings, CAS / broker import, AMFI NAV refresh for mutual funds, snapshots). Stocks / ETFs / bonds have no live quote source: their price is whatever the import or the user entered |
| Liabilities (loan, CC balance) | Schema supports; UI partial |

### 2.3 Ingestion strategy

| Source | Platform | Phase |
|--------|----------|-------|
| Manual / paste | All | **Done** |
| Bank/UPI **SMS** | Android only | **Dropped for now** — iOS cannot read SMS; email forwarding and statement upload are the ingestion paths |
| **Email** alerts | All (incl. iOS) | **Removed 2026-12-11** (not needed for now) |
| **CSV / Excel / PDF** statements | All | **Done** — incremental import after last row; header + running-balance parsers for Standard Chartered, HDFC, ICICI (two layouts), SBI, Axis and Kotak (built from known public layouts and synthetic fixtures, **not verified on real statements** except SCB), line heuristics as the last fallback; Excel/CSV header mapping covers the common bank export column names |
| **Re-check earlier imports** | All | **Done** — `POST /imports/reparse` (dry run first), see §5.1 |
| **CAS PDF / broker holdings** | All | **Done (MVP, unverified on real documents)** — §5.1 `/investments/*` |
| **AA** | All | Deferred (paid/regulatory) |

**iOS:** No SMS inbox access; parity via email + upload + manual (+ AA later).

### 2.4 Budgets & alerts

- Per **category**, per **calendar month**, INR.
- Alerts: **in-app only** (80% approaching, 100% at/over limit).
- Dashboard surfaces **count** of categories in warning state.

### 2.5 Hosting

- **Self-hosted** initially (single operator).
- Design for **multi-tenant** (`user_id` on all rows) before public launch.
- **Django backend (`apps/api_django`)** supports **SQLite by default** (`sqlite:///db.sqlite3`, no `psycopg` needed) and PostgreSQL when `DATABASE_URL=postgres://...` is set. Node backend (`apps/api`) still requires Postgres.

### 2.6 Client technology

| Layer | Choice | Notes |
|-------|--------|-------|
| Mobile + Web UI | **Flutter** (single codebase) | Web must **not** be a stretched phone UI |
| Web (rejected path) | ~~React~~ | Removed; do not revive unless product direction changes |
| API | Node.js (Express, ES modules) | |
| Database | PostgreSQL 16 | Schema in `apps/api/db/init.sql` |

---

## 3. Architecture

```mermaid
flowchart TB
  subgraph clients
    WEB[Flutter Web]
    AND[Flutter Android]
    IOS[Flutter iOS]
  end

  subgraph backend
    API[Django REST Framework or Node API :4000]
    PG[(PostgreSQL)]
  end

  subgraph ingestion
    MAIL[Inbound email]
    FILE[Statement and CAS parsers]
  end

  WEB --> API
  AND --> API
  IOS --> API
  API --> PG
  MAIL --> API
  FILE --> API
```

### 3.1 Repository layout

```
expense-tracker/
├── docs/
│   ├── IMPLEMENTATION.md          ← this file (requirements, status, changelog)
│   ├── CODE_WALKTHROUGH.md        ← how the code works, file by file
│   └── INBOUND_EMAIL_SETUP.md     ← mail forwarder setup
├── docker-compose.yml             ← Postgres (port 5433 on host)
├── package.json                   ← npm workspace (API only)
├── apps/
│   ├── api_django/                ← Django REST Framework port of the API (config/, expenses/, tests/)
│   ├── api/                       ← original Node API, kept until its removal is approved
│   │   ├── db/                    ← init.sql + numbered migrations 002–007
│   │   ├── test/                  ← 7 *.test.js files (120 tests), fixtures/, live/reparse_live.mjs
│   │   └── src/
│   │       ├── index.js, db.js, defaultCategories.js
│   │       ├── middleware/auth.js
│   │       ├── routes/            ← one file per resource (household, investments, reparse, ...)
│   │       └── services/          ← categorisation, dedupe, import, reparse, household*, investments/, parsers/
│   └── flutter/
│       └── lib/
│           ├── core/              ← api, auth, theme, layout, utils, widgets
│           ├── features/          ← screens by domain
│           └── router/
```

### 3.2 Configuration

The Django backend reads `apps/api_django/.env` first and then `apps/api/.env`. Extra variables: `DJANGO_SECRET_KEY` (defaults to `JWT_SECRET`), `DJANGO_DEBUG`, `ALLOWED_HOSTS`, `TEST_DATABASE_URL` (pytest).

| Variable | Location | Purpose |
|----------|----------|---------|
| `DATABASE_URL` | `apps/api/.env` | Postgres connection |
| `JWT_SECRET` | `apps/api/.env` | Sign tokens |
| `ALLOW_REGISTRATION` | `apps/api/.env` | `false` for private deploy |
| `INBOUND_EMAIL_DOMAIN` | `apps/api/.env` | Per-user forward address domain |
| `INBOUND_EMAIL_WEBHOOK_SECRET` | `apps/api/.env` | Protects `POST /webhooks/inbound-email` |
| `AMFI_NAV_URL` | `apps/api/.env` (optional) | Override the AMFI NAV file URL (default `https://www.amfiindia.com/spages/NAVAll.txt`; tests point it at fixtures) |
| `API_URL` | environment of the live tests (optional) | API origin for `test/household.live.test.js` and `test/live/reparse_live.mjs` (default `http://localhost:4000`) |
| `API_BASE` | Flutter `--dart-define` | API origin (required on device/emulator) |

### 3.3 Security (current)

- Passwords: bcrypt (12 rounds).
- API: Bearer JWT on all routes except `/auth/*`, `/health` and the secret-protected `/webhooks/inbound-email`.
- CORS: `origin: true` (dev-friendly; tighten for public production).
- Raw statement/email text is stored in `transactions.raw_text` (it is what the re-check job re-reads); encrypt at rest **not yet** implemented. Household views never return `raw_text`.
- CAS passwords (PAN / date of birth) are only used in memory to open the PDF; they are not stored or logged.

---

## 4. Data model

Defined in `apps/api/db/init.sql` (schema through migration 004) plus the numbered migrations `005_household.sql`, `006_investments.sql`, `007_parser_metadata.sql`, which are **not** folded into `init.sql` yet: a fresh database needs `init.sql` followed by 005, 006 and 007.

| Table | Purpose |
|-------|---------|
| `users` | Account + profile |
| `households` | Shared group (name, `owner_user_id`) |
| `household_members` | Membership roles (`owner` / `member`); **unique on `user_id`** (one household per user); an `AFTER DELETE` trigger (`household_clear_sharing`) sets `share_with_household = false, household_id = NULL` on that user's accounts |
| `household_invites` | Single-use invite codes: `code` UNIQUE (8 characters stored without the dash, shown as `ABCD-EFGH`), `expires_at` (7 days), optional `invitee_email` (informational only), `used_by` / `used_at`, `revoked` |
| `household_budgets` | Optional shared monthly limit per expense **category slug** (`UNIQUE (household_id, category_slug, month_year)`), set by the owner; spent is computed from shared accounts only |
| `categories` | Per-user categories; system set seeded on register |
| `financial_accounts` | Bank/cash/investment/loan accounts; `last_import_fingerprint` for incremental CSV |
| `category_rules` | Auto-categorise by payee/note/raw contains |
| `transactions` | Cashflow lines; `dedupe_key`; `needs_review` for review queue |
| `budgets` | Monthly limit per category |
| `holdings` | Investment positions: manual, or imported from a CAS / broker file. Migration 006 adds `holding_type` (`mutual_fund`/`stock`/`etf`/`bond`/`other`), `isin`, `cost_value_inr`, `amc_or_broker`, `folio_or_client_id`, `price_source` (`manual`/`amfi`/`import`), `price_as_of`, `source` (`manual`/`cas`/`broker`), `import_key`, `updated_at`; partial unique index `holdings_import_key_uidx` on `(user_id, account_id, import_key) WHERE import_key IS NOT NULL` |
| `price_refresh_log` | One row per AMFI refresh attempt per user (`status` ok/error, `nav_as_of`, `updated_count`, `not_found_count`, `message`) |
| `balance_snapshots` | Point-in-time account balance for NW |
| `email_ingest_log` | Audit row per forwarded/pasted alert email (parsed vs inserted counts) |

`users` also carries `inbound_email_token` (forward address) and `email_default_account_id`. `transactions.amount` is `NUMERIC(14,2)` with `CHECK (amount > 0)`; direction is stored separately as `debit`/`credit`. Migration 007 adds parser provenance to `transactions`: `parser_bank` (e.g. `scb`, `hdfc`, `excel`, `email`), `parser_version` (currently 2) and `prev_balance` (the running balance before the row), so a row can later be re-derived from its `raw_text` (§5.1 `POST /imports/reparse`). Nothing is back-filled; older rows have NULLs and are recognised from the shape of their `raw_text` where possible.

All `DATE` columns are returned to JavaScript as `'YYYY-MM-DD'` strings: `apps/api/src/db.js` registers a `pg` type parser for OID 1082. Before, node-postgres built a JS `Date` at local midnight, which became the previous day in UTC when serialised in IST (it affected `bookedAt` on `/transactions`, `asOfDate` on holdings and similar fields).

### 4.1 Dedupe

`transactions.dedupe_key` — first 32 hex chars of SHA-256 over `user | account | date | amount | direction | externalRef-or-payee`. `UNIQUE (user_id, dedupe_key)` makes re-imports idempotent. Because the **amount is part of the key**, a row re-parsed with a *different* (wrong) amount is not recognised as a duplicate — fix the parser and delete the bad row rather than relying on dedupe.

### 4.2 Default categories (seeded on register)

Food, Groceries, Transport, Rent, Utilities, Shopping, Health, Entertainment, Education, Fees, Transfer, Investments (outflow), Other; Salary + Other income. See `apps/api/src/defaultCategories.js`.

---

## 5. Implemented (as of last update)

### 5.1 Backend API

Both backends implement the endpoints below. File names in the notes refer to the Node code; the Django equivalents are listed in `CODE_WALKTHROUGH.md` §15.

| Method | Path | Status | Notes |
|--------|------|--------|-------|
| GET | `/health` | Done | DB ping |
| POST | `/auth/register` | Done | Seeds categories |
| POST | `/auth/login` | Done | |
| GET | `/me` | Done | |
| GET/POST | `/categories` | Done | |
| GET/POST/PATCH | `/accounts` | Done | Sharing: `shareWithHousehold: true` shares the account with the caller's household and sets `household_id` from the caller's **membership** (the client cannot choose it; a client-sent `householdId` for another household is 403, `householdId` without `shareWithHousehold` is 400). Sharing without a household returns 409 "Create or join a household before sharing an account." `shareWithHousehold: false` clears both fields |
| GET/POST | `/transactions` | Done | GET filters (combinable): `period=month\|year\|all` with `month=YYYY-MM` / `year=YYYY` (no period params = all dates), `needsReview=true`, `categoryId=<uuid>`. Paginated: `limit` (default 200, max 500) and `offset`; the full match count is returned in the `X-Total-Count` response header (exposed through CORS). Newest first. POST validates the category kind against the direction (debit needs an expense category, credit an income category) and returns 400 otherwise |
| GET | `/transactions/review-count` | Done | |
| PATCH | `/transactions/:id` | Done | Edit fields + re-run rules |
| DELETE | `/transactions/:id` | Done | |
| PATCH | `/transactions/:id/category` | Done | Optional `createRule` |
| GET/POST/DELETE | `/category-rules` | Done | Payee/note/raw contains |
| GET | `/imports/inbound-email` | Done | Per-user forward address + default account |
| PUT | `/imports/inbound-email/default-account` | Done | |
| POST | `/imports/email` | Done | Paste / test; `dryRun` preview |
| POST | `/webhooks/inbound-email` | Done | Mail forwarder webhook (`INBOUND_EMAIL_WEBHOOK_SECRET`) |
| POST | `/imports/statement` | Done | JSON rows; incremental fingerprint |
| POST | `/imports/statement/excel` | Done | Multipart `.xlsx`. Optional `replace=true` (see PDF row) |
| POST | `/imports/statement/pdf` | Done | Multipart PDF. Bank is detected from branding text and the table header (`detectBanks`); header + running-balance parsers for Standard Chartered, HDFC, ICICI (two layouts), SBI, Axis, Kotak; line heuristics and a generic table parser only when none of those accepts the text. `dryRun=true` returns the first 15 parsed rows without saving. `replace=true` deletes the account's earlier `source='statement'` rows between the file's first and last date before importing (categories carried over by date, direction and payee); the response then includes `replaced` (rows deleted). Same option on `/imports/statement/excel`. **Responses (dry run and real) now also carry `bank`, `bankLabel` and `summary`**: detected bank and how (`detectedBy`), `confidence` (high/medium/low), parsed counts, debit/credit totals, first/last date, opening/closing balance, `balanceChecked` / `balanceMismatches` / `withoutBalanceCheck` / `unreadable`, `reconciles` (opening + credits − debits = closing, or null) and `warnings[]`. Rows are stored with `parser_bank`, `parser_version`, `prev_balance` |
| POST | `/category-rules/apply-all` | Done | Re-run rules + built-in heuristics on uncategorized / needs_review; passes each row's `direction`. Rules and heuristics only match categories whose kind fits the direction (credits resolve to income categories, debits to expense categories) |
| GET/PUT | `/budgets` | Done | Spent + alert level in GET |
| GET | `/dashboard/summary` | Done | `?period=month\|year\|all` with `month=YYYY-MM` / `year=YYYY` (default: the current month). Returns `period`, `month`, `year`, `rangeStart`, `rangeEnd` (end exclusive, null when unbounded), expenses, income, net, `spendByCategory[]` and `incomeByCategory[]` (each with `categoryId`), `transactionCount`, `activeMonths[]` (latest 12), `availableMonths[]` (every month with data, newest first, each `{ month, count }`), `availableYears[]`, `monthlyTrend[]` (per-month `{ month, count, income, expenses }`, oldest first; empty for `period=month`), NW assets − liabilities, review count, budget alert count (for the selected month, or the current month when the period is year/all) |
| POST | `/imports/reparse` | Done | Body `{ accountId?, from?, to?, dryRun (default **true**), includePayee (default true) }`. Re-reads stored `raw_text` of the caller's `statement` and `email` rows with the current parsers. Dry run returns a preview; `dryRun:false` applies it. See "Re-parse" below |
| GET/POST | `/holdings` | Done | Holdings now carry `holdingType`, `isin`, `costValueInr`, `gainInr`, `gainPct`, `amcOrBroker`, `folioOrClientId`, `priceSource`, `priceAsOf`, `source`, `updatedAt`. POST accepts `holdingType`, `costValueInr`, `folioOrClientId`, `amcOrBroker`; a price entered by hand is stored as `price_source='manual'` |
| PATCH/DELETE | `/holdings/:id` | Done | PATCH: `name`, `quantity`, `unitPriceInr` (null clears; a number marks the price `manual` and stamps today), `costValueInr`, `holdingType`, `asOfDate`. DELETE removes the row. Both 404 for a holding that is not the caller's |
| POST | `/holdings/snapshots` | Done | Balance snapshot for NW; verifies the account belongs to the caller (400 `Invalid account` otherwise) |
| POST | `/investments/import/cas` | Done (unverified on real CAS) | Multipart: `file` (PDF, 25 MB max), optional `password`, `accountId`, `dryRun`. Opens password-protected PDFs with `pdfjs-dist`, parses CAMS/KFintech and NSDL/CDSL layouts, upserts holdings idempotently. Without `accountId` mutual-fund folios go to an auto-created/auto-found "Mutual funds (CAS)" account and demat rows to "Demat (NSDL / CDSL CAS)". Returns `{ dryRun, casType, periodFrom, periodTo, asOfDate, warnings, counts{found,inserted,updated,unchanged,skipped}, accounts[], holdings[], totalValueInr }` |
| POST | `/investments/import/broker` | Done (unverified on real exports) | Multipart: `file` (CSV/XLSX), optional `brokerHint` (`zerodha`/`groww`/`upstox`/`icici_direct`/`hdfc_securities`, default auto), `accountId`, `dryRun`. Header-driven parse of the holdings table; same upsert and response shape plus `broker`, `brokerLabel`, `sheets`, `skippedRows` |
| POST | `/investments/refresh-prices` | Done | Body `{ force? }`. Downloads the AMFI NAVAll file (cached ~3 h in memory and `os.tmpdir()`), matches the caller's **mutual fund** holdings by ISIN (by normalised scheme name only when the holding has no ISIN) and updates `unit_price_inr`, `price_as_of`, `price_source='amfi'`. Returns `{ updated, unchanged, notFound[], checked, asOf, source, fromCache, schemesInFile }`; AMFI down returns 502 `AMFI_UNAVAILABLE`. Writes `price_refresh_log`. Stocks/ETFs/bonds are **not** refreshed |
| GET | `/investments/summary` | Done | Total value, total cost, unrealised gain (only over holdings that have both price and cost), allocation by type and by account, oldest/latest price date, holdings without a price, last successful refresh |
| GET | `/household` | Done | `{ household }` with members (display name, role, shared-account **count**), `maxMembers`, or `{ household: null }` |
| POST | `/household` | Done | `{ name }` creates a household and makes the caller owner (409 if already in one) |
| DELETE | `/household` | Done | Owner only; 409 while other members remain. Clears the owner's sharing and deletes the household |
| POST | `/household/leave` | Done | Members only (the owner gets 409: transfer ownership or delete). Clears the caller's sharing |
| DELETE | `/household/members/:userId` | Done | Owner only; clears that member's sharing |
| POST | `/household/owner` | Done | Owner only; `{ userId }` transfers ownership to a current member |
| POST/GET | `/household/invites` | Done | Owner only. POST `{ inviteeEmail? }` creates a code (7 days, single use); refused when the household is full or when active invites already equal the free seats. GET lists the latest 50 with status `active`/`used`/`revoked`/`expired` |
| DELETE | `/household/invites/:id` | Done | Owner only; revokes an unused invite |
| POST | `/household/join` | Done | `{ code }` (case/dash insensitive). 404 unknown code, 410 used/revoked/expired, 409 already in a household or household full |
| GET | `/household/summary` | Done | Any member. `?period=month\|year\|all` with `month`/`year` (default current month). Combined spent/received/net, `spendByCategory[]`, `incomeByCategory[]` (by category slug, so categories of different members merge), per-member totals, `monthlyTrend[]`, `availableMonths[]`/`availableYears[]`, `sharedAccountCount` — shared accounts only |
| GET | `/household/transactions` | Done | Any member. Period filter (default unbounded), `memberId`, `categorySlug` / `categoryName`, `limit` (default 50, max 500), `offset`; `X-Total-Count` header. Read-only; no `raw_text` |
| GET | `/household/net-worth` | Done | Any member. Assets, liabilities, net worth with per-member and per-account lines (holdings value + latest snapshot, same rules as the personal net worth) for shared accounts |
| GET | `/household/budgets?month=YYYY-MM` | Done | Any member: limits with spent (shared accounts, debit, by category slug) and alert level (same 80 % / 100 % thresholds) |
| PUT/DELETE | `/household/budgets` | Done | **Owner only.** PUT `{ categorySlug, month, limitAmount }` upserts (the slug must be an expense category of some member); DELETE `?categorySlug=&month=` |

**Household rules.** One household per user; at most 6 members; invite codes look like `ABCD-EFGH` (alphabet without 0/O/1/I/L), are single-use and expire after 7 days; the owner cannot leave. The **single consent rule** lives in `sharedAccountsSql` (`services/householdCore.js`): only accounts with `share_with_household = true` AND `household_id` = the household AND an owner who is a *current* member appear in any merged view, and every household query restricts accounts through it. Errors are `HouseholdError`s with an HTTP status (400/403/404/409/410).

**Re-parse (`POST /imports/reparse`).** For each stored `statement`/`email` row the current parser for its bank re-derives amount, direction, payee and date from `raw_text` (the previous balance comes from `prev_balance`, else from the previous row's raw text). Only **trusted** re-derivations are applied: validated against the running balance, read from explicit spreadsheet columns, or re-read from an email alert; position-only or broken-chain readings are reported as skipped ("Re-read amount could not be checked against the running balance"). Manual rows are never touched; rows from parsers that cannot re-read (unknown layout, no stored text) are skipped with a reason. Dry run (the default) returns `{ dryRun, considered, updated, unchanged, skipped, collisions, changes[] (max 500, each with old/new values, `fields`, `confidence`, `categoryImpact`), changesTruncated, skippedReasons[], collisionRows[] }`. Applying runs in **one transaction with a savepoint per row**: the row keeps its category unless the category kind no longer fits the (changed) direction, in which case the category rules/heuristics are re-run; the `dedupe_key` is recomputed with the importer's scheme, a corrected row whose new key is already held by a row with the same source text is reported as a **collision** (duplicate) and left as is, and unchanged rows without parser metadata are stamped with `parser_bank` / `parser_version`.

**Period resolution** (`apps/api/src/services/period.js`): `resolvePeriod(query, { defaultKind })` turns `period` / `month` / `year` into a half-open range `{ kind, month, year, start, end }`; `periodClause(period, column, params)` appends `AND col >= $n::date AND col < $m::date` for the bounds that exist. Dashboard defaults to `month`; `/transactions` defaults to unbounded. Without an explicit `period`, a valid `month` implies month and a valid `year` implies year.

**Import deduplication of identical rows:** within one file, identical rows (same date, amount, direction, payee) get an occurrence index (`withOccurrences` in `importBatch.js`); the dedupe key gets a `|#n` suffix only for n > 0, so keys of existing rows are unchanged and the incremental-import watermark uses the occurrence-aware fingerprint.

**Investment imports.** `services/investments/`: `pdfText.js` extracts text with `pdfjs-dist` (the bank-statement path keeps using `pdf-parse`, which cannot open password-protected files) and rebuilds table columns from text coordinates; `casParser.js` detects CAMS/KFintech vs NSDL/CDSL and reads closing balances only (transactions are ignored), validating units × price = value; `brokerParser.js` finds the holdings header by synonyms (Zerodha Kite/Console, Groww, Upstox, ICICI Direct, HDFC Securities, generic); `holdingsImport.js` upserts by `import_key` (`<isin>|<folio>` for mutual funds, `<isin>` / `sym:<symbol>` / `name:<name>` otherwise) so re-importing the same statement updates rows instead of duplicating them, adopts a manual row with the same ISIN or name, skips a file older than the stored data ("newer data already stored") and never deletes holdings; `navRefresh.js` downloads and parses AMFI NAVAll (handles the old 6-column and the current 8-column layout). Errors carry a machine-readable `code` next to `error`: `PDF_PASSWORD_REQUIRED`, `PDF_PASSWORD_INCORRECT`, `PDF_UNREADABLE`, `PDF_NO_TEXT`, `CAS_NOT_RECOGNISED`, `CAS_NO_HOLDINGS`, `BROKER_FILE_UNREADABLE`, `BROKER_FORMAT_UNKNOWN`, `BROKER_NO_HOLDINGS`, `UNKNOWN_BROKER`, `FILE_REQUIRED`, `FILE_TOO_LARGE` (413), `UPLOAD_FAILED`, `INVALID_ACCOUNT`, `AMFI_UNAVAILABLE` (502). Import accounts must have `purpose = 'investment'`.

**Verification status of the new parsers (be honest about this):** everything is tested on **synthetic fixtures** and one self-made encrypted PDF. The CAS layouts and the PAN + date-of-birth password convention are **assumed** from public descriptions, no real CAS was available. The bank layouts (HDFC, ICICI, SBI, Axis, Kotak) are built from known public formats, the Kotak header words are assumed, and none was checked against a real statement (the SCB parser is the only one that was built from a real statement). The real AMFI download was exercised once and works (the URL redirects to `portal.amfiindia.com`; 8-column layout). There is **no stock/ETF quote source**: only mutual funds refresh from AMFI, everything else keeps the imported or hand-entered price.

**Migrations:** `apps/api/db/init.sql` (greenfield, contains the schema up to migration 004); existing DBs apply `002_rules_import_review.sql` … `007_parser_metadata.sql` in order. A fresh database applies `init.sql` and then `005`, `006`, `007`. Apply as the table owner with `psql -d expense_tracker -f apps/api/db/00N_….sql`; files 005–007 end with grants for role `expense`. The household, investment and re-parse routes need their migration; only the import batch tolerates a missing migration 007 (it skips writing parser metadata).

**Not implemented:** Android SMS (dropped for now), recurring detection, live stock/ETF prices, per-transaction household privacy, multiple households per user.

**Pass 7 additions (commits `5109269`, `60450247`).** Categories: `GET/POST/PATCH/DELETE /categories` (custom categories with emoji, unique per user/kind/lower(name)). Categorisation: `merchant_key` per transaction (`services/merchant.js`), history-based lookup then heuristics; `GET /transactions/review-count`, `GET /transactions/review-groups`, `POST /transactions/review-groups/apply` (review by merchant). Joint accounts: `GET /accounts/joint-candidates`, `POST/DELETE /accounts/:id/link-joint`, `default_personal` on accounts; `householdTransactionsSql` dedupes joint copies. Personal: `PATCH /transactions/:id/personal` (`is_personal`, `personal_merchants`). Transfers: `POST /transfers/detect`, `GET /transfers/suggestions`, `POST /transfers/accept-suggestions`, `POST /transfers/pair`; `is_transfer` rows are excluded from totals, budgets and household views. `GET /transactions` takes `accountId`; the dashboard summary adds `byAccount` and `accountBalances`; `GET/POST /accounts/:id/balances`. Migrations 008 to 010.

### 5.2 Flutter client

| Feature | Status | Notes |
|---------|--------|-------|
| Auth (login/register/logout) | Done | `shared_preferences` token |
| Adaptive shell | Done | Compact: `_CompactNav` bottom bar with Dashboard, Transactions, Import and a **More** button that opens a bottom sheet (Accounts, Budgets, Household, Rules, Net worth). Medium/expanded: custom `_SideNav` sidebar, icon-only 76px (medium), full 248px with avatar and sign-out (expanded). Eight destinations in all (`shellDestinations`) |
| Dashboard (Overview) | Done | `PeriodBar` (Month / Year / All time), 4 stat cards, a “Month by month” trend panel (`_TrendPanel`, year and all-time only: green received / orange spent bars per month), spending + income breakdown, “Needs attention” sidebar; **category rows are tappable → filtered transactions for the whole selected period** |
| Time range selection | Done | `Period` model (`core/models/period.dart`) + `PeriodBar` (`core/widgets/period_bar.dart`): Month / Year / All time segmented control, month chips (up to 8, plus “Choose another month…” dialog from `month_picker.dart`) or year chips, and a “Showing: …” line. Used by Dashboard and Transactions. Budgets still uses `MonthChipBar` (month only). The only date picker is in the manual-add dialog (below) |
| Transactions | Done | Card list (`TransactionRowCard`); `PeriodBar`; filters: uncategorised-only (all dates, labelled as such), category (from dashboard drill-down, carries the whole period); pagination of 100 rows with a “Load more (N left)” button (`ApiClient.getListWithTotal`, reads `X-Total-Count`); assign category dialog (categories filtered by kind) with optional “remember as rule”; delete; manual add dialog with a date picker (`showDatePicker`) and a category list filtered by Expense / Income |
| CSV / Excel / PDF import | Done | `/import` “Bank file” tab; drop-zone card, **parse summary card** (`ParseSummaryCard`: detected bank and how, confidence, debit/credit totals, date range, balance checks, reconciliation, warnings), preview of first 5 rows, result summary. Switch “Replace my earlier import for these dates” (sends `replace=true` for PDF/Excel; disables “Skip duplicates” while on); result text reports `replaced` rows |
| Re-check earlier imports | Done | `/import` third tab “Re-check earlier imports” (`ReparseSection`): choose an account (or all), optional “Also refresh payee names”, preview (each `ReparseChangeCard` shows old values struck through, new values, and the category effect), confirmation dialog “Correct N rows?”, then apply; collisions and skipped reasons are listed |
| Email forward + paste | Done | `/import` “Email alert” tab; copy forward address |
| Category rules | Done | `/rules` (in the navigation) — list / create / delete / **Re-run all rules** (scope dialog) |
| Accounts | Done | Grid columns by width; add dialog; each card has a **“Share this account with my household”** switch (`_ShareToggle`; disabled with a “Set up a household” link until the user is in one) |
| Budgets | Done | Month chips; progress + alerts; set monthly limit |
| Household | Done | `/household` (`features/household/`): set-up screen (create a household or join with a code) or, when in one, a header card with a consent reminder and five sections: Spending together, Shared transactions, Shared net worth, Household budgets (owner sets limits), Members (invites, make owner, remove, leave, delete) |
| Net worth (Investments hub) | Done | `/net-worth` is now the investments hub (`features/net_worth/`): summary cards (value, invested, gain/loss, last price update), allocation bar by type, holdings grouped by type or account, “Import statement” (CAS PDF with password prompt, or broker CSV/XLSX; dry-run preview then confirm), “Refresh mutual fund prices (AMFI)”, “Add an investment holding”, edit/delete holding dialogs. The dashboard NW figure (assets − liabilities incl. snapshots) is separate |
| Design system | Done | `PageHeader`, `PageSection`, `EmptyState`, `PeriodBar`, `MonthChipBar`, `CategoryBreakdownList`; spacing tokens in `core/theme/spacing.dart`. Action buttons use plain-language labels (see §5.5) |
| Android SMS | Dropped for now | iOS cannot read SMS; email forwarding and statement upload are the ingestion paths |
| iOS / web parity | Web + manual OK | |

### 5.3 Adaptive UI breakpoints

Implemented in `apps/flutter/lib/core/layout/breakpoints.dart` and `adaptive_shell.dart`.

| Tier | Width (px) | Navigation | Content max width |
|------|------------|------------|-------------------|
| Compact | ≤ 839 | Bottom `NavigationBar` (`_CompactNav`): Dashboard, Transactions, Import, **More** (bottom sheet with the other five pages) | 600px centered |
| Medium | 840–1199 | Icon-only custom side nav (76px, tooltips, sign-out icon) | 960px |
| Expanded | ≥ 1200 | Full custom sidebar (248px: logo, labelled items, avatar + name + sign-out footer) | 1280px |

Additional UX:

- Wide **login**: split hero + form.
- **SelectionArea** on shell body (web copy/paste).
- Transactions use a **card list on every tier** (the wide `DataTable` was removed — it wrapped text one letter per line). Holdings (net worth page) are a list of tiles on every tier.
- Navigation (`shellDestinations`): Dashboard, Transactions, **Import**, Accounts, Budgets, **Household**, **Rules**, Net worth. On medium and expanded widths the navigation is a custom `_SideNav` / `_NavItem` in `adaptive_shell.dart` (it replaced Flutter's `NavigationRail`, whose extended mode right-aligned labels away from the icons): 76px icon-only with tooltips on medium, 248px with left-aligned labels on expanded. Compact uses `_CompactNav`: eight destinations did not fit a phone bar, so it shows Dashboard, Transactions, Import and a “More” button whose bottom sheet lists Accounts, Budgets, Household, Rules and Net worth (the More item is highlighted while one of those pages is open).

### 5.4 Local run (verified approach)

1. Postgres: `docker compose up -d db` **or** Homebrew `postgresql@16` on 5432.
2. Apply schema: `psql … -f apps/api/db/init.sql` (once per DB), then `005_household.sql`, `006_investments.sql`, `007_parser_metadata.sql`; upgrading an older DB: apply `002` … `007` in order. Run them as the table owner (`psql -d expense_tracker -f apps/api/db/00N_….sql`).
3. `npm run dev:api` from `expense-tracker/`.
4. `flutter run -d chrome --dart-define=API_BASE=http://localhost:4000`  
   Web server example: `--web-port=8088`.
5. Reliable fresh web UI (no stale bundle): `cd apps/flutter && flutter build web --release --pwa-strategy=none && python3 tool/serve_web.py 8088`, then open `http://127.0.0.1:8088` (see `README.md`).
6. API tests need Node 18+ (`node --test`): `cd apps/api && npm run test`. 120 tests pass with the API running; `test/household.live.test.js` talks to the running API and Postgres (it creates temporary users and deletes them) and skips itself when `GET /health` is unreachable. `node test/live/reparse_live.mjs` (Node 22, API on :4000) is a manual end-to-end check of `POST /imports/reparse` and is **not** part of `npm test`.

### 5.5 UX conventions

These conventions apply to every Flutter screen. New screens should follow them.

| Convention | Rule | Where it lives |
|------------|------|----------------|
| Plain-language action labels | Buttons say what will happen, not a generic verb. Examples in use: "Import bank statement", "Add transaction manually", "Apply saved category rules", "Show uncategorised list", "Reload overview", "Set monthly spending limit", "Create bank or wallet account", "Re-run all rules on transactions", "Save transactions to account", "Choose file on this device" | `transactions_page.dart`, `transaction_labels.dart`, `dashboard_page.dart`, `budgets_page.dart`, `accounts_page.dart`, `rules_page.dart`, `import_page.dart` |
| Time range control | Overview and Transactions share `PeriodBar`: a "Time range" segmented control (Month / Year / All time), month chips (months that have data, plus "Choose another month…" opening a year dropdown + 12-month grid dialog) or year chips, and a "Showing: …" line (e.g. "Oct 2026 (whole month)", "Jan–Dec 2026", "All time (till date)"). Switching kind keeps the context (month → its year; year → latest month with data, or the current month for the current year). The period is a `Period` value (`core/models/period.dart`) that serialises to `period=…&month=…\|year=…` query parameters and is passed through the category drill-down. Budgets stay month-only (`MonthChipBar`). Ranges are always whole months/years; the one day-level picker is the date field in the manual add-transaction dialog | `core/widgets/period_bar.dart`, `core/models/period.dart`, `core/widgets/month_chips.dart`, `core/widgets/month_picker.dart` |
| Spacing tokens | `kSpaceSection = 28` (between major blocks), `kSpaceBlock = 20` (after the page title block / between related groups), `kSpaceTight = 12` (inside cards, label-to-control). A fourth token `kSpaceListTop = 16` also exists | `core/theme/spacing.dart` |
| Page header | Dashboard, Transactions, Import, Accounts, Budgets, Household, Rules and Net worth (Investments) start with `PageHeader` (title, optional subtitle, trailing actions). The login/register screens do not use it | `core/widgets/page_header.dart` |
| Category drill-down | Category rows in "Spending by category" and "Income by category" are tappable and navigate to `/transactions?period=…&month=<YYYY-MM>|year=<YYYY>&categoryId=<uuid>&categoryName=<name>` (the whole selected period; `period=all` for all time). The transactions page shows a "Category: … — tap to show all" chip to clear the filter | `dashboard_page.dart`, `category_breakdown_list.dart`, `app_router.dart`, `transactions_page.dart` |
| Pagination | Transaction lists load 100 rows at a time and show "Showing N of TOTAL" with a "Load more (N left)" button | `transactions_page.dart`, `api_client.dart` |
| Cards, not wide tables | Transactions render as `TransactionRowCard` list items on every width tier | `core/widgets/transaction_row_card.dart` |
| Consent is always visible | Every household screen starts with a privacy reminder (`HouseholdPrivacyNote`) that only accounts the owner switched on are shared; each account card shows whether it is Shared or Private | `features/household/household_widgets.dart`, `features/accounts/accounts_page.dart` |
| Preview, then apply | Imports that can change many rows (statement upload, CAS / broker import, re-check) show a dry-run preview first and only save on an explicit button; the re-check asks “Correct N rows?” | `import_page.dart`, `reparse_section.dart`, `import_statement_dialog.dart` |

---

## 6. Roadmap & requirement traceability

Use checkboxes here; mirror status in §5 when completing work.

### Phase 0 — Core ledger (manual)

- [x] User registration / login
- [x] Financial accounts CRUD (basic)
- [x] Manual transactions
- [x] Categories (system seed + list)
- [x] Monthly budgets + in-app alert fields
- [x] Dashboard summary
- [x] Manual holdings + balance snapshots (net worth v0)
- [x] Flutter adaptive web shell
- [x] User-defined categorisation rules (+ create rule on categorise)
- [x] Transaction edit/delete (delete + PATCH; full edit via PATCH)
- [x] Liability balances in NW total (snapshot on `purpose=liability`)
- [x] Retroactive “apply rules to existing transactions” (`POST /category-rules/apply-all`)

### Phase 1 — Personal automation

- [x] Inbound email (unique `alerts+<token>@domain` + webhook + paste UI)
- [x] Email parsers (Rs/INR, UPI, debited/credited, date)
- [x] Dedupe across statement vs manual (`dedupe_key`)
- [x] Review queue (`needs_review`, filter UI)
- [x] CSV statement upload (client parse → API)
- [x] Incremental import watermark per account (`last_import_fingerprint`)
- [x] Excel (.xlsx) upload (server `xlsx`)
- [x] PDF statements (HDFC / ICICI heuristics + generic lines)
- [x] Apply all category rules (bulk)
- [x] Standard Chartered (SCBL) PDF — Jun 2026 statement format
- [x] Standard Chartered PDF column/balance-based parsing (Deposit / Withdrawal / Balance header, balance-delta validation, no arbitrary amount cap)
- [x] More bank statement formats: HDFC, ICICI (two layouts), SBI, Axis, Kotak via the shared balance-chain parser (`balanceChain.js`, `bankFormats.js`), bank detection, parse summary on upload, extended Excel/CSV header mapping. **MVP: synthetic fixtures only, not verified on real statements** (Kotak header words assumed)
- [x] Production SMTP/Mailgun routing doc (`docs/INBOUND_EMAIL_SETUP.md`)

### Phase 1.5 — UX pass

- [x] UI/UX overhaul (`PageHeader`, `MonthChipBar`, `TransactionRowCard` card list, `EmptyState`, theme)
- [x] Month-only picker for ranges (no day-range calendar; superseded for Overview/Transactions by the period bar below)
- [x] Year and all-time views (`period=month|year|all` on dashboard and transactions, `PeriodBar`, month-by-month trend, pagination with `X-Total-Count`)
- [x] Replace-import option (`replace=true`) to correct rows imported by an older parser
- [x] Descriptive, plain-language action labels
- [x] Category drill-down from dashboard to filtered transactions (`categoryId` filter)
- [x] Import in main navigation
- [x] Add `/rules` to navigation
- [x] Re-parse job that rebuilds rows from stored `transactions.raw_text` (`POST /imports/reparse`, dry run by default, trusted re-derivations only, “Re-check earlier imports” tab)

### Phase 2 — Android SMS

**Dropped for now** — iOS cannot read SMS and the owner wants iOS parity; email forwarding and statement upload are the ingestion paths. Revisit only if the product direction changes.

- ~~SMS permission + template parsers (HDFC/ICICI/SBI/UPI)~~
- ~~Dedupe SMS vs email vs statement~~
- ~~Play policy compliance review~~

### Phase 3 — Household

- [x] Create/join household, invites (single-use `ABCD-EFGH` codes, 7 days, max 6 members, one household per user, owner transfer / removal / leave / delete)
- [x] Per-account “share with household” enforcement (single consent rule `sharedAccountsSql`, `household_id` derived from membership, trigger clears flags when a member row disappears)
- [x] Merged spend dashboard (consented accounts only)
- [x] Merged net worth view
- [x] Household budgets (optional; owner-only writes)

### Phase 4 — Investments depth

- [x] CAS (CAMS/KFintech and NSDL/CDSL) PDF import, including password-protected files — **MVP, tested on synthetic fixtures and a self-made encrypted PDF only; real CAS layouts and the PAN + DOB password convention are assumed**
- [x] NAV/price refresh — manual “Refresh mutual fund prices (AMFI)” button (`POST /investments/refresh-prices`); mutual funds only, no stock/ETF quote source (manual prices)
- [x] Broker statement parsers (Zerodha, Groww, Upstox, ICICI Direct, HDFC Securities, generic) — MVP, synthetic fixtures only

### Phase 5 — Production readiness

- [ ] `ALLOW_REGISTRATION=false` + admin bootstrap
- [ ] TLS, backups, privacy policy
- [ ] Encryption at rest for raw ingestion payloads
- [ ] Rate limiting / CAPTCHA for public signup

### Phase 6 — Account Aggregator (optional)

- [ ] TSP selection, consent UI, fetch pipeline
- [ ] Pro pricing model if monetized

---

## 7. Future: monetization (not implemented)

Documented for later; no code.

| Model | Notes |
|-------|-------|
| Freemium | Free manual tier; Pro for SMS/email/upload/household size |
| Household subscription | One plan covers N members |
| AA pass-through | Pro includes N syncs/month above TSP cost |

---

## 8. How to update this document

When **requirements change** (user decision, new phase, deferral):

1. Edit **§2 Locked requirements** — add a row or strike through deferred items.
2. Adjust **§6 Roadmap** checkboxes and phase descriptions.
3. If shipped, move details to **§5 Implemented** (API table + Flutter table).
4. Add a **§10 Changelog** entry with date (IST) and one-line summary.
5. Bump **Last updated** at the top.
6. Update [`CODE_WALKTHROUGH.md`](CODE_WALKTHROUGH.md) **in the same change** (affected section, per-file index, flow walkthroughs, and its change log).

When **adding API endpoints**, document Method, Path, request/response shape in §5.1 or a new appendix.

When **changing breakpoints or navigation**, update §5.3 and `breakpoints.dart` comment block.

**Prompt for agents:** “Update `expense-tracker/docs/IMPLEMENTATION.md` to reflect …”

---

### 5.6 Django REST Framework backend: parity and deliberate differences

Checked on 2026-12-31 with generated data and temporary users: 599 requests sent to both backends (14 differ, all explained below), the Node live tests run against Django, 242 pytest tests, and the main Flutter pages opened against Django.

| Area | Node | Django |
|------|------|--------|
| Malformed JSON | 500 | 400 |
| Unknown path / wrong method | HTML 404 | JSON 404 / 405 |
| Malformed ids, month such as `2026-13` | 500 | 404 or 400 |
| Upload too large | HTML error | JSON 413 |
| Non-ASCII text in UTF-8 CSV files | garbled (`CafÃ©`) | read correctly |
| Spreadsheet cells with an afternoon time | could move to the next day | keep their day |
| `PATCH /transactions/:id` with someone else's `accountId` | accepted | rejected |
| Failed "replace" import | old rows already deleted | nothing changes (one database transaction) |
| Damaged spreadsheets | library wording | different wording |
| Two holdings with the same name | order can vary | oldest first |

Because payee and date are part of the dedupe key, re-importing a file first imported through Node can add duplicates for rows affected by the CSV text or afternoon-time fix. Use "Replace earlier import for these dates" for such files.

### 5.7 Statement import: any bank, passwords and row review (Django only)

`POST /imports/statement/pdf` and `/excel` accept these extra form fields:

| Field | Meaning |
|-------|---------|
| `password` | Opens a locked PDF or Excel file. Never stored or logged |
| `columns` | JSON `{role: column index}`; roles `date`, `payee`, `withdrawal`, `deposit`, `amount`, `direction`, `balance` |
| `corrections` | JSON list of `{id, include, bookedAt, amount, direction, payee}` for rows from `attention` |

The dry run adds `attention` (each flagged or unread row with its original text, balance before and after, and reason) and, for files without their own bank parser, `table` (`titles`, `sample`, `columns`). Error codes: `PDF_PASSWORD_REQUIRED` / `_INCORRECT`, `FILE_PASSWORD_REQUIRED` / `_INCORRECT`, `COLUMNS_NEEDED` (with `table`), `PDF_NO_TEXT`.

## 9. Open decisions

| # | Question | Default if unset |
|---|----------|------------------|
| 1 | Which banks to parse first (email/SMS)? | Owner’s personal banks |
| 2 | Enforce max 6 household members? | Resolved: yes, enforced (invite and join) |
| 3 | Separate git repo vs monorepo folder? | Resolved: standalone repo at `/Users/yashkul/expense-tracker` (history extracted from `cursor-digest-dashboard`); no remote configured yet |

### 9.1 Known issues / follow-ups

| # | Item | Detail |
|---|------|--------|
| 1 | ~~Rows from an older parser may be wrong~~ **Fixed (2026-10-24)** | Import page option “Replace my earlier import for these dates” (`replace=true` on `/imports/statement/pdf` and `/excel`) calls `removeEarlierStatementRows` in `importBatch.js`: it deletes that account's `source = 'statement'` rows between the file's first and last date and carries categories over by `date\|direction\|payee`; the response has `replaced`. Rows from other sources (manual, email) are untouched. Since pass 6 the `raw_text` re-parse job (`POST /imports/reparse`, #18) can also correct rows in place without deleting them |
| 2 | ~~Transactions list capped at 500 rows~~ **Fixed (2026-10-24)** | `GET /transactions` paginates (`limit` default 200, max 500, `offset`) and returns `X-Total-Count`; the Flutter list loads 100 at a time with “Load more”. The uncategorised-only view intentionally still ignores the time range (it now says “all dates”) |
| 3 | SCB parser needs the table header and a balance chain — **open by design** | `scbParser.js` returns nothing unless the text contains the `Deposit Withdrawal Balance` / `Description Cheque` header, so other layouts fall through to the other parsers. Amounts are validated against the running balance; since #14 a row whose amount fits no candidate falls back to the balance movement instead of being skipped (only a row whose balance cannot be read is skipped). Other bank formats now have their own header + balance-chain parsers (#16) but were not checked on real statements |
| 4 | `apply-all` direction bug (fixed) | `POST /category-rules/apply-all` did not select `direction`, so credits were treated as debits and the salary heuristic (credit only) never ran. Fixed in `categoryRules.js` |
| 5 | ~~`/rules` not in navigation~~ **Fixed (2026-10-24)** | “Rules” added to `shellDestinations` in `adaptive_shell.dart` |
| 6 | ~~Flutter lint infos~~ **Fixed (2026-10-24)** | `flutter analyze` reports no issues. `DropdownButtonFormField` uses `initialValue` (with a `ValueKey` where the value is driven from outside, e.g. the add-transaction category and the import account pickers), and the router uses `(_, _)` |
| 7 | ~~Manual transaction date is always today~~ **Fixed (2026-10-24)** | The add-transaction dialog has a date picker (“Date: … (tap to change)”, `showDatePicker`, from 2000 to tomorrow) |
| 8 | ~~Manual create does not validate category kind~~ **Fixed (2026-10-24)** | `POST /transactions` calls `assertCategoryMatchesDirection` (400 on mismatch) and the dialog lists only Expense or Income categories according to the selected type |
| 9 | ~~Import result text is stale~~ **Fixed (2026-10-24)** | `import_page.dart` now points to “Apply saved category rules” |
| 10 | ~~Net worth page not on the design system~~ **Fixed (2026-10-24)** | `net_worth_page.dart` uses `PageHeader` and `EmptyState`, and a list of `_HoldingTile`s instead of a `DataTable` |
| 11 | ~~Rules and heuristics are not direction-aware~~ **Fixed (2026-10-24)** | `resolveFromRules` joins `categories` and only considers rules whose category kind matches the direction (`categoryKindForDirection`); the heuristics lookup also filters by kind. A credit that matches nothing goes to the review queue instead of getting an expense category |
| 12 | ~~`POST /holdings/snapshots` has no account ownership check~~ **Fixed (2026-10-24)** | `holdings.js` verifies the account belongs to the caller (400 `Invalid account`). There is still no Flutter UI for snapshots |
| 13 | ~~Identical same-day lookalikes collapse~~ **Fixed (2026-10-24)** | `withOccurrences` in `importBatch.js` gives identical rows within one file an occurrence index; the dedupe key adds a `\|#n` suffix only for n > 0 (existing keys unchanged), and the watermark uses the occurrence-aware fingerprint. Limit: identical rows that arrive in *separate* imports (e.g. two separate email alerts or manual entries) still share a key and the later one is dropped |
| 14 | ~~SCB parser cascade and long payees~~ **Fixed (2026-10-24)** | `extractFromBalanceMovement` uses `\|balance − previous balance\|` as the amount when no candidate matches; an unreadable or implausible row now resets/advances the running balance so neighbours are not dropped; `shortenPayee` patterns for `ATM WITHDRAWAL` and `NACH DR` are no longer anchored to `^`, and a leading reference of 12+ upper-case/digit characters is stripped from the fallback payee |
| 15 | ~~DATE columns came back as JS `Date` objects, one day early in IST~~ **Fixed (2026-10-24)** | `db.js` registers `types.setTypeParser(1082, v => v)` so every `DATE` is a `'YYYY-MM-DD'` string. Affected `bookedAt` on `GET /transactions`, holdings `asOfDate` and similar fields. `PATCH /transactions/:id` now reads the stored date with `String(cur.booked_at).slice(0, 10)` instead of `toISOString()` |
| 16 | Real bank statement layouts are **not verified** — open | HDFC, ICICI (two layouts), SBI, Axis, Kotak parsers come from publicly known layouts and synthetic fixtures (`parsing.fixtures.js`); the Kotak header words are assumed. Only SCB was built from a real statement. Expect to adjust `bankFormats.js` when a real file is tried: the upload summary card (confidence, balance checks, reconciliation, warnings) is the signal. Ask the user to try real files and report mismatches |
| 17 | CAS / broker layouts and the PDF password convention are **assumed** — open | CAMS/KFintech and NSDL/CDSL CAS parsing, the PAN + DOB password convention and the broker export headers were tested only on synthetic fixtures and a self-made encrypted PDF. Scanned PDFs return `PDF_NO_TEXT`. CAS import reads closing balances only (no transactions, no XIRR). The real AMFI download was tested once and works (redirects to `portal.amfiindia.com`, 8-column layout) |
| 18 | Re-parse limits | Only trusted re-derivations are applied (balance-chain validated, explicit spreadsheet columns, email re-read; email dates are never re-derived). Rows imported before migration 007 have no parser metadata: SCB chunks and `@xl` spreadsheet rows are recognised from their `raw_text`, HDFC/ICICI/SBI/Axis/Kotak PDF rows imported earlier are reported as “Imported by a parser that cannot re-read rows”. Rows whose stored text was cut short or whose amount cannot be checked against the balance are skipped, not guessed. A corrected row whose new `dedupe_key` is held by a row with the same source text is a reported collision and is not changed |
| 19 | No stock / ETF / bond quotes — open | `POST /investments/refresh-prices` only refreshes mutual funds from AMFI NAVAll. Other holdings keep the price from the import or the manual edit (`price_source`, `price_as_of` show where and when). Holdings missing from a newer file are not deleted or zeroed, and an older statement does not overwrite newer data |
| 20 | Household scope limits | One household per user; sharing is per account (all or nothing, no per-transaction hiding); household budgets are keyed by category slug and only count shared accounts; invite `inviteeEmail` is informational (anyone with the code can join); the owner cannot leave (transfer or delete first); deleting a household needs the other members removed first. Household views are read-only |
| 21 | Fresh-database setup needs the migrations | `init.sql` does not yet contain 005–007; run it, then `005`, `006`, `007` (as the table owner). Fold them into `init.sql` when convenient |
| 22 | Joint dedupe misses differently-worded payees | `householdTransactionsSql` collapses the two copies of a joint account by date, amount, direction and payee; the same payment worded differently by each partner's bank statement shows twice in household totals |
| 23 | Personal flag hides only one copy | A partner marking a joint-account transaction personal hides only their own copy from the household; the other partner's copy stays shared |
| 24 | Auto transfer pairing is shallow | Pairing matches amount, date window (2 days auto, 5 days suggestions) and different accounts only, no narration check beyond self-transfer wording. A manual un-flag (`PATCH /transactions/:id` `isTransfer:false`) sticks and is not re-paired |
| 25 | Import balance depends on parser | `balance_snapshots` rows with `source='import'` use the last row's printed balance; parsers or files without a per-row balance record none (enter one manually) |
| 26 | Categorisation eval is synthetic | `scripts/categorisation-eval.mjs` runs on `categorisation-eval.data.json` (synthetic); its accuracy numbers say nothing about real statements |
| 27 | New UI not visually verified | The Transfer badge, the transfer suggestions dialog, the joint-account picker, bank cards and the categories / review-by-merchant pages were analysed but not checked in a browser |
| 28 | Migrations 008 to 010 are by hand | Apply `008_categorisation.sql`, `009_transfers_joint_personal.sql`, `010_balance_snapshot_source.sql` as the table owner after 007; then run `node apps/api/scripts/backfill-merchant-keys.mjs` |

| 29 | Django backend not run on real documents — open | Real bank, CAS and broker files and old `.xls` files have only been replaced by generated ones. PDF text extraction uses pdfminer.six instead of `pdf-parse`; compare the preview of a real statement before saving |
| 31 | SCB amounts glued to a short balance — **fixed in Django only** | With fewer than three digits before the balance's comma, the balance took the amount's paise: ₹50.50 spent with balance 9,950.00 was read as ₹4,99,949.50 received. `apps/api` (Node) still has this fault. Rows imported before the fix may be wrong: import again with "Replace earlier import for these dates", or use Re-check |
| 32 | Correcting rows, then importing the file again — open | The dedupe key contains date, amount and payee, so the original version of a corrected row can be added as a new row |
| 33 | Import review limits — open | Tested on generated files only. Scanned PDFs are not read. Matched columns are remembered per device and only for files with column titles. Without an opening balance the first row cannot be checked, so it is flagged |
| 34 | Django SQLite mode diverges from shared Postgres DB — open | When running on SQLite (`DATABASE_URL` unset or `sqlite:///...`), `apps/api_django` uses its own `db.sqlite3` file and `expenses/sql/schema_sqlite.sql` instead of sharing Postgres with `apps/api` (Node). Outbound HTTP features (AMFI NAV refresh, Google sign-in) still depend on the host's outbound allowlist on free plans |
| 30 | Two backends to maintain — open | `apps/api` stays until its removal is approved. `runserver` is a development server; production needs gunicorn or similar (Phase 5) |

---

## 10. Changelog

| Date (IST) | Change |
|------------|--------|
| 2027-01-02 | **Flutter default API URL** (`api_config.dart`): set default `API_BASE` to `https://yashkulkarni.pythonanywhere.com` (still overridable via `--dart-define=API_BASE=...`). |
| 2027-01-02 | **Netlify auto-deploy config** (`netlify.toml`): installs Flutter stable, builds `apps/flutter/build/web` with `--pwa-strategy=none` and `API_BASE` (defaults to `https://yashkulkarni.pythonanywhere.com`), and configures SPA fallback redirect (`/* -> /index.html 200`). |
| 2027-01-02 | **Flutter default API URL** (`api_config.dart`): set default `API_BASE` to `https://yashkulkarni.pythonanywhere.com` (still overridable via `--dart-define=API_BASE=...`). |
| 2027-01-01 | **SQLite support in Django backend** (`apps/api_django`): defaults to `sqlite:///db.sqlite3` (keeps PostgreSQL support when `DATABASE_URL=postgres://...`). Added `expenses/sql/schema_sqlite.sql`, portable SQL helpers and bool/timestamp/placeholder handling in `db.py`, hyphenated `DbUUIDField` in `models.py`, updated `0001_initial.py` and rewrote Postgres-only SQL (`::casts`, `ANY()`, `unnest`, `LATERAL`, `DISTINCT ON`, `to_char`, `interval`, `FOR UPDATE`, `position`, date subtraction, `clock_timestamp`). `psycopg[binary]` made optional in `requirements.txt`. 258/258 pytest tests pass on SQLite. |
| 2026-12-31 | **Import: any bank, locked files, row review** (Django and Flutter, §5.7): rows that fail the balance check or cannot be read are listed for editing or skipping before saving; password box for PDF and Excel; unfamiliar layouts read automatically or by matching columns. Fixed a serious Standard Chartered misread (known issue 31). Preview table shows paise and full payees on phones. 258 pytest tests; checked in a browser at desktop and phone widths with generated files. |
| 2026-12-31 | **Import preview table** (`import_page.dart`): replaced the stacked preview cards ("Preview (first 5)") with a compact table showing Date, Payee, Type, and Amount. |
| 2026-12-31 | **Google (Gmail) sign-in added** to the Django backend (`GET /auth/config`, `POST /auth/google` verifying Google ID tokens with `google-auth`) and Flutter (`LoginPage` / `RegisterPage` via `GoogleSignInSection`, `google_sign_in` + `google_sign_in_web`). Configured via `GOOGLE_CLIENT_ID` in `.env`. |
| 2026-12-31 | **Backend ported to Django REST Framework** in `apps/api_django`: same endpoints, JSON, tokens, password hashes and database, so the Flutter app is unchanged. One migration builds the full schema on an empty database. 242 pytest tests. Differences from Node in §5.6; the Node API is kept for now. |
| 2026-10-24 | Initial implementation doc. Phase 0 API + Flutter adaptive client. Requirements consolidated from discovery (Excel manual user, INR, household merged view, budgets in-app, AA OOS, Flutter-only UI). React web scaffold removed. |
| 2026-10-24 | Category rules, review queue, transaction PATCH/DELETE, CSV statement import (incremental), dashboard NW liabilities + review count. Flutter: Import, Rules, transaction review UX. |
| 2026-10-24 | Phase 1 ingestion: email forward address + webhook + paste, Excel/PDF upload, apply-all rules. Parsers in `apps/api/src/services/parsers/`. |
| 2026-10-24 | SBI/Axis PDF heuristics, parser unit tests (`npm run test` in API), inbound email setup doc, apply-all scope dialog in Flutter. |
| 2026-10-24 | Standard Chartered PDF parser (`scbParser.js`) and `NUMERIC(14,2)` overflow fix (rows read from narration digits produced amounts in the billions and failed to insert). |
| 2026-10-24 | Review-queue UX (banner, "Show uncategorised list", "Apply saved category rules"); built-in merchant heuristics (`categoryHeuristics.js`); income-by-category on the dashboard; category kind validation (`categoryValidation.js`: debit needs an expense category, credit needs an income category). |
| 2026-10-24 | UI polish: `PageHeader`, `MonthChipBar`, `TransactionRowCard` card list (replaces wide `DataTable`), `EmptyState`, theme tweaks. |
| 2026-10-24 | Month-only picker, descriptive action labels, spacing tokens (`spacing.dart`). |
| 2026-10-24 | SCB amounts now come from the Deposit / Withdrawal / Balance columns validated by balance delta, replacing the fixed amount cap (the 1 crore cap was removed; `MAX_IMPORT_TXN_INR` is now 999,999,999,999.99 to match `NUMERIC(14,2)`). `rowsFromTable` gained Deposit / Withdrawal column support. |
| 2026-10-24 | Category drill-down (dashboard row to `/transactions?month=&categoryId=&categoryName=`), `categoryId` filter on `GET /transactions`, `DashboardSidebar` redesign. |
| 2026-10-24 | Fix: `POST /category-rules/apply-all` now selects and passes `direction`, so credits resolve to income categories (salary heuristic). |
| 2026-10-24 | Dev tooling: `apps/flutter/tool/serve_web.py` serves a release web build with caching disabled (avoids the stale `main.dart.js` problem); dashboard sidebar compile error fixed. |
| 2026-10-24 | Docs: added `CODE_WALKTHROUGH.md`; IMPLEMENTATION.md brought up to date (pass 4), UX conventions (§5.5), Phase 1.5 roadmap, known issues (§9.1). |
| 2026-10-24 | Custom `_SideNav` / `_NavItem` replaces `NavigationRail`; repo is now standalone at `/Users/yashkul/expense-tracker` (history extracted from `cursor-digest-dashboard`, no remote configured yet). |
| 2026-10-24 | Pass 5: **year and all-time views** (`period=month\|year\|all` on `GET /dashboard/summary` and `GET /transactions`, new `services/period.js`; `Period` model, `PeriodBar`, “Month by month” trend panel); `/transactions` pagination (`limit`/`offset`, `X-Total-Count`) with “Load more”; replace-import option (`replace=true`); direction-aware rules and heuristics; occurrence-aware dedupe for identical rows in one file; SCB balance-movement fallback and payee shortening fixes; `POST /transactions` kind validation; holdings snapshot ownership check; manual-add date picker; Rules in the nav; net worth page on the design system; `flutter analyze` clean. Known issues #1, #2, #5–#14 resolved (§9.1). API tests: 18 passing (`period.test.js`, extra SCB tests). |
| 2026-10-24 | Pass 6 (commit `1c21c1f`): **Household** (Phase 3: migration 005, `routes/household.js`, `householdCore/Service/Views`, invites, per-account consent via `sharedAccountsSql`, merged spend / transactions / net worth, owner-set household budgets, `/household` page and the share switch on Accounts); **Investments hub** (Phase 4: migration 006, `routes/investments.js`, `services/investments/*`, CAS and broker import, AMFI NAV refresh, holdings PATCH/DELETE and new fields, `/net-worth` is now the Investments hub); **Parsing**: migration 007 (`parser_bank`, `parser_version`, `prev_balance`), `POST /imports/reparse` and the “Re-check earlier imports” tab, shared balance-chain engine plus HDFC / ICICI / SBI / Axis / Kotak formats with bank detection, parse summary on uploads, extended Excel/CSV header mapping, `@xl` raw text for spreadsheet rows; **Fixes**: `DATE` columns now `'YYYY-MM-DD'` strings (IST one-day-early bug), compact bottom nav shows Dashboard / Transactions / Import / More. Android SMS marked dropped. Parsers for other banks, CAS and brokers are verified on synthetic fixtures only. API tests: 120 passing (7 files; includes the live household test, which skips itself when the API is down). |
| 2026-12-11 | **Second layout pass**: phone Transactions has one "Add" menu (add, import, review transfers) instead of two header buttons, and "Review possible transfers" moved into it on phone; phone top bar shows "Expense Tracker" (the page title carries the section name); Accounts cards size to their content, the "Share with household" row appears only when the user has a household (one banner covers the no-household case), and the status text sits under the label; household privacy banner shortened to one line with a "Manage sharing" link. Budgets, Rules and Household were checked with seeded data (budget, rule, household with an invited member). Temporary users deleted afterwards. |
| 2026-12-11 | **Layout pass from headless screenshots** (desktop 1440px and phone 390px, all 12 pages): sidebar highlights Rules for `/categories` and Transactions for `/review-merchants`; nav label "Net worth" renamed "Investments" to match the page; transaction rows use one overflow menu (⋮) instead of three stacked icons; phone dashboard summary cards in a 2×2 grid with values that shrink to fit; Import tab renamed "Re-check"; Accounts toggle renamed "Keep all transactions private". Screenshots were taken with a temporary user, which was deleted afterwards. |
| 2026-12-11 | **Email alerts removed** (not needed for now): Import page no longer has the "Email alert" tab; `GET/PUT /imports/inbound-email` and `POST /imports/email` removed; `POST /webhooks/inbound-email` unmounted and `routes/webhooks.js` + `services/inboundEmail.js` deleted; signup no longer generates an inbound token. `emailParser.js` is kept only to re-read rows already stored with `bank = 'email'`. Simplified copy on the Dashboard, Transactions, Household, transfer dialogs, Rules, Bank cards and Import pages. API tests 208 passing; `flutter analyze` clean; not visually verified. |
| 2026-10-24 | Pass 7: **custom categories CRUD**, `merchant_key` and history-based categorisation with extra heuristics, review-by-merchant (`/categories`, `/review-merchants`), migration 008, `scripts/` backfill and eval; **joint accounts** (link-joint, household dedupe), **personal transactions** (`is_personal`, `personal_merchants`, `default_personal`), **internal transfers** (`services/transfers.js`, `/transfers/*`, excluded from totals, budgets and household), `accountId` filter and `byAccount`, **bank balances** (`balance_snapshots.source`, `/accounts/:id/balances`, `accountBalances`), migrations 009 and 010. Known limitations: see §9.1 #22 to #28. |
| 2026-12-14 | Dashboard (`dashboard_page.dart`) now automatically switches to the most recent month with transactions on initial load when the current month has no entries, instead of showing an empty current month with the activity hint banner. |

---

## Appendix A — API request examples

### Register

```http
POST /auth/register
Content-Type: application/json

{
  "email": "you@example.com",
  "password": "minimum8",
  "displayName": "Yash"
}
```

### Create transaction

```http
POST /transactions
Authorization: Bearer <token>

{
  "accountId": "<uuid>",
  "categoryId": "<uuid>",
  "bookedAt": "2026-10-24",
  "amount": 450,
  "direction": "debit",
  "payee": "Swiggy"
}
```

### Set budget

```http
PUT /budgets
Authorization: Bearer <token>

{
  "categoryId": "<uuid>",
  "month": "2026-10",
  "limitAmount": 5000
}
```

### Import CSV (after client parses rows)

```http
POST /imports/statement
Authorization: Bearer <token>

{
  "accountId": "<uuid>",
  "incremental": true,
  "rows": [
    { "bookedAt": "2026-10-01", "amount": 450, "direction": "debit", "payee": "Swiggy" }
  ]
}
```

**Sample CSV:**

```csv
date,amount,direction,payee,note
2026-10-01,450,debit,Swiggy,
2026-10-02,85000,credit,Employer,Salary
```

### Period views (dashboard and transactions)

```http
GET /dashboard/summary?period=year&year=2026
GET /dashboard/summary?period=all
GET /dashboard/summary?period=month&month=2026-10
Authorization: Bearer <token>
```

Response fields that depend on the period: `period`, `month`, `year`, `rangeStart`, `rangeEnd` (exclusive; `null` for `all`), `availableMonths[]`, `availableYears[]`, and `monthlyTrend[]` (`{ month, count, income, expenses }` per month, oldest first; empty for `period=month`).

```http
GET /transactions?period=year&year=2026&limit=100&offset=0
GET /transactions?period=month&month=2026-10&categoryId=<uuid>
Authorization: Bearer <token>
```

The response body is the transaction array; the total number of matching rows is in the `X-Total-Count` header. Without period parameters all dates are returned.

### Replace an earlier statement import

```http
POST /imports/statement/pdf
Authorization: Bearer <token>
Content-Type: multipart/form-data

file=<statement.pdf>  accountId=<uuid>  replace=true
```

Response includes `replaced` (earlier statement rows deleted in the file's date range) next to `inserted`, `duplicates`, `rejected`, plus `bank`, `bankLabel` and `summary` (detected bank, confidence, totals, balance checks, `reconciles`, `warnings[]`).

### Household: create, invite, join, share

```http
POST /household
Authorization: Bearer <owner token>
{ "name": "Kulkarni family" }
→ 201 { "household": { "id": "<uuid>", "name": "Kulkarni family", "role": "owner", "maxMembers": 6, "memberCount": 1, "members": [ … ] } }

POST /household/invites
Authorization: Bearer <owner token>
{ "inviteeEmail": "partner@example.com" }      // optional, informational
→ 201 { "id": "<uuid>", "code": "K7MQ-4XRT", "status": "active", "expiresAt": "2026-10-31T…Z", … }

POST /household/join
Authorization: Bearer <partner token>
{ "code": "k7mq-4xrt" }
→ 200 { "household": { … "role": "member", "memberCount": 2 } }     // 410 used/revoked/expired, 409 full or already in one

PATCH /accounts/<account uuid>
Authorization: Bearer <partner token>
{ "shareWithHousehold": true }                 // household_id comes from the caller's membership
→ 200 { …, "shareWithHousehold": true, "householdId": "<uuid>" }
```

Merged read-only views (any member; shared accounts only):

```http
GET /household/summary?period=month&month=2026-10
GET /household/transactions?period=year&year=2026&memberId=<uuid>&limit=50&offset=0     (X-Total-Count header)
GET /household/net-worth
GET /household/budgets?month=2026-10
PUT /household/budgets        (owner only)   { "categorySlug": "groceries", "month": "2026-10", "limitAmount": 15000 }
```

### Investments: CAS import, broker import, AMFI refresh

```http
POST /investments/import/cas
Authorization: Bearer <token>
Content-Type: multipart/form-data

file=<cas.pdf>  password=<PAN+DOB as set by the user>  dryRun=true
```

Dry run returns `casType` (`cams_kfintech` or `nsdl_cdsl`), `asOfDate`, `counts` (`found`/`inserted`/`updated`/`unchanged`/`skipped`), the target `accounts[]` (`willCreate` when an account would be created) and `holdings[]` with the action for each row. Repeat without `dryRun` to save; importing the same file again reports `unchanged`. A protected PDF without a password returns 422 `{ "code": "PDF_PASSWORD_REQUIRED" }`.

```http
POST /investments/import/broker
file=<holdings.csv>  brokerHint=zerodha (optional)  dryRun=true

POST /investments/refresh-prices
{ "force": false }
→ { "updated": 7, "unchanged": 0, "notFound": ["…"], "checked": 8, "asOf": "2026-10-23", "source": "amfi", "fromCache": false, "schemesInFile": 14000 }

GET /investments/summary
→ { "totalValueInr": …, "totalCostInr": …, "unrealisedGainInr": …, "allocationByType": [ … ], "lastPriceRefresh": { … } }
```

### Re-check earlier imports (re-parse)

```http
POST /imports/reparse
Authorization: Bearer <token>
{ "accountId": "<uuid>", "from": "2026-06-01", "to": "2026-06-30" }     // dryRun defaults to true

→ { "dryRun": true, "considered": 41, "updated": 2, "unchanged": 36, "skipped": 3, "collisions": 0,
    "changes": [ { "id": "<uuid>", "fields": ["amount"], "confidence": "chain",
                   "old": { "bookedAt": "2026-06-06", "amount": 120550, "direction": "debit", "payee": "…" },
                   "new": { "bookedAt": "2026-06-06", "amount": 20550, "direction": "debit", "payee": "…" },
                   "categoryImpact": { "action": "kept", … } } ],
    "skippedReasons": [ { "reason": "no_reparse_support", "label": "Imported by a parser that cannot re-read rows", "count": 3 } ] }

POST /imports/reparse
{ "accountId": "<uuid>", "dryRun": false }       // apply: one transaction, savepoint per row
```

### Inbound email webhook (mail forwarder)

```http
POST /webhooks/inbound-email?secret=YOUR_WEBHOOK_SECRET
Content-Type: application/json

{
  "from": "alerts@hdfcbank.net",
  "to": "alerts+<user-token>@alerts.yourdomain.com",
  "subject": "Debit alert",
  "text": "Rs. 450 debited on 24-10-2026 UPI-Swiggy"
}
```

Env: `INBOUND_EMAIL_DOMAIN`, `INBOUND_EMAIL_WEBHOOK_SECRET`.

---

## Appendix B — Related files

| Topic | File |
|-------|------|
| DB schema | `apps/api/db/init.sql` (through 004) + `005_household.sql`, `006_investments.sql`, `007_parser_metadata.sql` |
| Household API | `apps/api/src/routes/household.js`, `services/householdCore.js` (rules, `sharedAccountsSql`), `householdService.js` (membership, invites), `householdViews.js` (merged views, budgets) |
| Investments API | `apps/api/src/routes/investments.js`, `routes/holdings.js`, `services/investments/` (`common`, `pdfText`, `casParser`, `brokerParser`, `navRefresh`, `holdingsImport`) |
| Re-parse | `apps/api/src/routes/reparse.js`, `services/reparse.js`, `services/parsers/reparseRow.js` |
| Bank statement parsers | `services/parsers/balanceChain.js` (shared engine), `bankFormats.js` (HDFC, ICICI, SBI, Axis, Kotak + detection), `narration.js`, `summary.js`, `scbParser.js`, `pdfParser.js`, `excelParser.js`, `rowUtils.js` |
| DATE string parser | `apps/api/src/db.js` |
| Household UI | `apps/flutter/lib/features/household/` |
| Investments hub UI | `apps/flutter/lib/features/net_worth/` |
| Import page, parse summary, re-check | `apps/flutter/lib/features/import/` (`import_page.dart`, `parse_summary_card.dart`, `reparse_section.dart`, `reparse_change_card.dart`) |
| New tests | `apps/api/test/household.test.js`, `household.live.test.js` (live), `investments.test.js`, `parsing.banks.test.js`, `parsing.reparse.test.js`, `parsing.fixtures.js`, `fixtures/investments/`, `test/live/reparse_live.mjs` (manual) |
| API entry | `apps/api/src/index.js` |
| Adaptive layout | `apps/flutter/lib/core/layout/` |
| Router | `apps/flutter/lib/router/app_router.dart` |
| Quick start | `README.md` |
| Inbound email | `docs/INBOUND_EMAIL_SETUP.md` |
| Parser tests (original) | `apps/api/test/parsers.test.js` |
| Period / dedupe tests | `apps/api/test/period.test.js` |
| Period resolution (API) | `apps/api/src/services/period.js` |
| Replace-import and occurrence dedupe | `apps/api/src/services/importBatch.js`, `apps/api/src/services/dedupe.js` |
| Period model (Flutter) | `apps/flutter/lib/core/models/period.dart` |
| Period bar widget | `apps/flutter/lib/core/widgets/period_bar.dart` |
| Custom side navigation | `apps/flutter/lib/core/layout/adaptive_shell.dart` (`_SideNav`, `_NavItem`) |
| Code walkthrough | `docs/CODE_WALKTHROUGH.md` |
| Standard Chartered PDF parser | `apps/api/src/services/parsers/scbParser.js` |
| Shared Flutter widgets | `apps/flutter/lib/core/widgets/` |
| Spacing tokens | `apps/flutter/lib/core/theme/spacing.dart` |
| No-cache dev web server | `apps/flutter/tool/serve_web.py` |
