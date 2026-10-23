# Expense Tracker — Implementation Document

> **Living document.** Update this file whenever requirements change or a phase ships.  
> **Last updated:** 2026-10-24 (IST, pass 5 — year / all-time views, pagination, replace-import, direction-aware categorisation, known-issue fixes)  
> **Branch reference:** `cursor/expense-tracker-2c67`  
> **Companion doc:** [`CODE_WALKTHROUGH.md`](CODE_WALKTHROUGH.md) — file-by-file explanation of how the code works. Update it in the same change as this file.  
> **Maintainers:** When you finish a feature, edit §5 (implemented), §6 (roadmap checkboxes), add a line to §10 (changelog), and update `CODE_WALKTHROUGH.md`.

---

## 1. Product summary

### 1.1 Problem

Users (starting with the owner) track money in **Excel manually** — every debit/credit typed by hand, categories summed by hand, no automatic bank/UPI feed, no shared household view, no structured net worth.

### 1.2 Solution

A **self-hostable** expense and net-worth platform for **India (INR)** that:

- Ingests spend from **SMS (Android)**, **bank email alerts**, **statement uploads**, and **manual/cash** entry (AA later, optional).
- **Categorises** transactions (rules + user corrections; ML/LLM later for ambiguous lines).
- Supports **monthly budgets** with **in-app** warnings (80% / 100%).
- Supports **multi-user** accounts, **households**, and a **merged household dashboard** (spend + net worth from consented accounts).
- Tracks **investments / net worth** via holdings and balance snapshots (CAS/statements later).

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
| Household size (proposed default) | Max **6** members (not enforced in code yet) |
| Revoked share (proposed default) | Stop new sync; **keep** historical rows tagged (not built yet) |

### 2.2 Money & accounts

| Type | In scope |
|------|----------|
| Savings, current, credit card, UPI, cash (manual) | Yes |
| Investments (MF, demat, FD, etc.) | Yes (manual holdings + snapshots) |
| Liabilities (loan, CC balance) | Schema supports; UI partial |

### 2.3 Ingestion strategy

| Source | Platform | Phase |
|--------|----------|-------|
| Manual / paste | All | **Done** |
| Bank/UPI **SMS** | Android only | Planned (Phase 2) |
| **Email** alerts | All (incl. iOS) | **Done** — per-user forward address + webhook + paste box |
| **CSV / Excel / PDF** statements | All | **Done** — incremental import after last row; PDF tuned for Standard Chartered, heuristics for HDFC/ICICI/SBI/Axis |
| **AA** | All | Deferred (paid/regulatory) |

**iOS:** No SMS inbox access; parity via email + upload + manual (+ AA later).

### 2.4 Budgets & alerts

- Per **category**, per **calendar month**, INR.
- Alerts: **in-app only** (80% approaching, 100% at/over limit).
- Dashboard surfaces **count** of categories in warning state.

### 2.5 Hosting

- **Self-hosted** initially (single operator).
- Design for **multi-tenant** (`user_id` on all rows) before public launch.
- Postgres required; Docker Compose provided; Homebrew Postgres also used in dev.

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
    API[Node API :4000]
    PG[(PostgreSQL)]
  end

  subgraph future
    SMS[SMS parser]
    MAIL[Inbound email]
    FILE[Statement parser]
  end

  WEB --> API
  AND --> API
  IOS --> API
  API --> PG
  SMS -.-> API
  MAIL -.-> API
  FILE -.-> API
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
│   ├── api/
│   │   ├── db/                    ← init.sql + numbered migrations 002–004
│   │   ├── test/                  ← parsers.test.js, period.test.js (18 tests)
│   │   └── src/
│   │       ├── index.js, db.js, defaultCategories.js
│   │       ├── middleware/auth.js
│   │       ├── routes/            ← one file per resource
│   │       └── services/          ← categorisation, dedupe, import, parsers/
│   └── flutter/
│       └── lib/
│           ├── core/              ← api, auth, theme, layout, utils, widgets
│           ├── features/          ← screens by domain
│           └── router/
```

### 3.2 Configuration

| Variable | Location | Purpose |
|----------|----------|---------|
| `DATABASE_URL` | `apps/api/.env` | Postgres connection |
| `JWT_SECRET` | `apps/api/.env` | Sign tokens |
| `ALLOW_REGISTRATION` | `apps/api/.env` | `false` for private deploy |
| `INBOUND_EMAIL_DOMAIN` | `apps/api/.env` | Per-user forward address domain |
| `INBOUND_EMAIL_WEBHOOK_SECRET` | `apps/api/.env` | Protects `POST /webhooks/inbound-email` |
| `API_BASE` | Flutter `--dart-define` | API origin (required on device/emulator) |

### 3.3 Security (current)

- Passwords: bcrypt (12 rounds).
- API: Bearer JWT on all routes except `/auth/*` and `/health`.
- CORS: `origin: true` (dev-friendly; tighten for public production).
- Raw SMS/email content: store in `transactions.raw_text` when ingested (future); encrypt at rest **not yet** implemented.

---

## 4. Data model

Defined in `apps/api/db/init.sql`.

| Table | Purpose |
|-------|---------|
| `users` | Account + profile |
| `households` | Shared group (schema only; **API/UI not wired**) |
| `household_members` | Membership roles |
| `categories` | Per-user categories; system set seeded on register |
| `financial_accounts` | Bank/cash/investment/loan accounts; `last_import_fingerprint` for incremental CSV |
| `category_rules` | Auto-categorise by payee/note/raw contains |
| `transactions` | Cashflow lines; `dedupe_key`; `needs_review` for review queue |
| `budgets` | Monthly limit per category |
| `holdings` | Investment positions (manual) |
| `balance_snapshots` | Point-in-time account balance for NW |
| `email_ingest_log` | Audit row per forwarded/pasted alert email (parsed vs inserted counts) |

`users` also carries `inbound_email_token` (forward address) and `email_default_account_id`. `transactions.amount` is `NUMERIC(14,2)` with `CHECK (amount > 0)`; direction is stored separately as `debit`/`credit`.

### 4.1 Dedupe

`transactions.dedupe_key` — first 32 hex chars of SHA-256 over `user | account | date | amount | direction | externalRef-or-payee`. `UNIQUE (user_id, dedupe_key)` makes re-imports idempotent. Because the **amount is part of the key**, a row re-parsed with a *different* (wrong) amount is not recognised as a duplicate — fix the parser and delete the bad row rather than relying on dedupe.

### 4.2 Default categories (seeded on register)

Food, Groceries, Transport, Rent, Utilities, Shopping, Health, Entertainment, Education, Fees, Transfer, Investments (outflow), Other; Salary + Other income. See `apps/api/src/defaultCategories.js`.

---

## 5. Implemented (as of last update)

### 5.1 Backend API

| Method | Path | Status | Notes |
|--------|------|--------|-------|
| GET | `/health` | Done | DB ping |
| POST | `/auth/register` | Done | Seeds categories |
| POST | `/auth/login` | Done | |
| GET | `/me` | Done | |
| GET/POST | `/categories` | Done | |
| GET/POST/PATCH | `/accounts` | Done | |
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
| POST | `/imports/statement/pdf` | Done | Multipart PDF; Standard Chartered (header-driven columns), HDFC/ICICI/SBI/Axis heuristics, generic fallback. `dryRun=true` returns first 15 parsed rows without saving. `replace=true` deletes the account's earlier `source='statement'` rows between the file's first and last date before importing (categories carried over by date, direction and payee); the response then includes `replaced` (rows deleted). Same option on `/imports/statement/excel` |
| POST | `/category-rules/apply-all` | Done | Re-run rules + built-in heuristics on uncategorized / needs_review; passes each row's `direction`. Rules and heuristics only match categories whose kind fits the direction (credits resolve to income categories, debits to expense categories) |
| GET/PUT | `/budgets` | Done | Spent + alert level in GET |
| GET | `/dashboard/summary` | Done | `?period=month\|year\|all` with `month=YYYY-MM` / `year=YYYY` (default: the current month). Returns `period`, `month`, `year`, `rangeStart`, `rangeEnd` (end exclusive, null when unbounded), expenses, income, net, `spendByCategory[]` and `incomeByCategory[]` (each with `categoryId`), `transactionCount`, `activeMonths[]` (latest 12), `availableMonths[]` (every month with data, newest first, each `{ month, count }`), `availableYears[]`, `monthlyTrend[]` (per-month `{ month, count, income, expenses }`, oldest first; empty for `period=month`), NW assets − liabilities, review count, budget alert count (for the selected month, or the current month when the period is year/all) |
| GET/POST | `/holdings` | Done | |
| POST | `/holdings/snapshots` | Done | Balance snapshot for NW; verifies the account belongs to the caller (400 `Invalid account` otherwise) |

**Period resolution** (`apps/api/src/services/period.js`): `resolvePeriod(query, { defaultKind })` turns `period` / `month` / `year` into a half-open range `{ kind, month, year, start, end }`; `periodClause(period, column, params)` appends `AND col >= $n::date AND col < $m::date` for the bounds that exist. Dashboard defaults to `month`; `/transactions` defaults to unbounded. Without an explicit `period`, a valid `month` implies month and a valid `year` implies year.

**Import deduplication of identical rows:** within one file, identical rows (same date, amount, direction, payee) get an occurrence index (`withOccurrences` in `importBatch.js`); the dedupe key gets a `|#n` suffix only for n > 0, so keys of existing rows are unchanged and the incremental-import watermark uses the occurrence-aware fingerprint.

**Migrations:** `apps/api/db/init.sql` (greenfield); existing DBs run `002_rules_import_review.sql`. No schema change in pass 5.

**Not implemented:** household CRUD, invites, Android SMS, recurring detection, CAS/deep investment imports.

### 5.2 Flutter client

| Feature | Status | Notes |
|---------|--------|-------|
| Auth (login/register/logout) | Done | `shared_preferences` token |
| Adaptive shell | Done | Bottom nav (compact) / custom `_SideNav` sidebar: icon-only 76px (medium), full 248px with avatar and sign-out (expanded) |
| Dashboard (Overview) | Done | `PeriodBar` (Month / Year / All time), 4 stat cards, a “Month by month” trend panel (`_TrendPanel`, year and all-time only: green received / orange spent bars per month), spending + income breakdown, “Needs attention” sidebar; **category rows are tappable → filtered transactions for the whole selected period** |
| Time range selection | Done | `Period` model (`core/models/period.dart`) + `PeriodBar` (`core/widgets/period_bar.dart`): Month / Year / All time segmented control, month chips (up to 8, plus “Choose another month…” dialog from `month_picker.dart`) or year chips, and a “Showing: …” line. Used by Dashboard and Transactions. Budgets still uses `MonthChipBar` (month only). The only date picker is in the manual-add dialog (below) |
| Transactions | Done | Card list (`TransactionRowCard`); `PeriodBar`; filters: uncategorised-only (all dates, labelled as such), category (from dashboard drill-down, carries the whole period); pagination of 100 rows with a “Load more (N left)” button (`ApiClient.getListWithTotal`, reads `X-Total-Count`); assign category dialog (categories filtered by kind) with optional “remember as rule”; delete; manual add dialog with a date picker (`showDatePicker`) and a category list filtered by Expense / Income |
| CSV / Excel / PDF import | Done | `/import` “Bank file” tab; drop-zone card, preview of first 5 rows, result summary. Switch “Replace my earlier import for these dates” (sends `replace=true` for PDF/Excel; disables “Skip duplicates” while on); result text reports `replaced` rows |
| Email forward + paste | Done | `/import` “Email alert” tab; copy forward address |
| Category rules | Done | `/rules` (in the navigation) — list / create / delete / **Re-run all rules** (scope dialog) |
| Accounts | Done | Grid columns by width; add dialog |
| Budgets | Done | Month chips; progress + alerts; set monthly limit |
| Net worth | Done | Manual holdings; dashboard NW incl. liabilities. Page uses `PageHeader` / `EmptyState` and a list of holding tiles (no `DataTable`) |
| Design system | Done | `PageHeader`, `PageSection`, `EmptyState`, `PeriodBar`, `MonthChipBar`, `CategoryBreakdownList`; spacing tokens in `core/theme/spacing.dart`. Action buttons use plain-language labels (see §5.5) |
| Android SMS | Not started | |
| iOS / web parity | Web + manual OK | |

### 5.3 Adaptive UI breakpoints

Implemented in `apps/flutter/lib/core/layout/breakpoints.dart` and `adaptive_shell.dart`.

| Tier | Width (px) | Navigation | Content max width |
|------|------------|------------|-------------------|
| Compact | ≤ 839 | Bottom `NavigationBar` | 600px centered |
| Medium | 840–1199 | Icon-only custom side nav (76px, tooltips, sign-out icon) | 960px |
| Expanded | ≥ 1200 | Full custom sidebar (248px: logo, labelled items, avatar + name + sign-out footer) | 1280px |

Additional UX:

- Wide **login**: split hero + form.
- **SelectionArea** on shell body (web copy/paste).
- Transactions use a **card list on every tier** (the wide `DataTable` was removed — it wrapped text one letter per line). Holdings (net worth page) are a list of tiles on every tier.
- Navigation (`shellDestinations`): Dashboard, Transactions, **Import**, Accounts, Budgets, **Rules**, Net worth. On medium and expanded widths the navigation is a custom `_SideNav` / `_NavItem` in `adaptive_shell.dart` (it replaced Flutter's `NavigationRail`, whose extended mode right-aligned labels away from the icons): 76px icon-only with tooltips on medium, 248px with left-aligned labels on expanded. Compact keeps the bottom `NavigationBar`.

### 5.4 Local run (verified approach)

1. Postgres: `docker compose up -d db` **or** Homebrew `postgresql@16` on 5432.
2. Apply schema: `psql … -f apps/api/db/init.sql` (once per DB); upgrades: `002_rules_import_review.sql`.
3. `npm run dev:api` from `expense-tracker/`.
4. `flutter run -d chrome --dart-define=API_BASE=http://localhost:4000`  
   Web server example: `--web-port=8088`.
5. Reliable fresh web UI (no stale bundle): `cd apps/flutter && flutter build web --release --pwa-strategy=none && python3 tool/serve_web.py 8088`, then open `http://127.0.0.1:8088` (see `README.md`).
6. API tests need Node 18+ (`node --test`): `cd apps/api && npm run test`.

### 5.5 UX conventions

These conventions apply to every Flutter screen. New screens should follow them.

| Convention | Rule | Where it lives |
|------------|------|----------------|
| Plain-language action labels | Buttons say what will happen, not a generic verb. Examples in use: "Import bank statement", "Add transaction manually", "Apply saved category rules", "Show uncategorised list", "Reload overview", "Set monthly spending limit", "Create bank or wallet account", "Re-run all rules on transactions", "Save transactions to account", "Choose file on this device" | `transactions_page.dart`, `transaction_labels.dart`, `dashboard_page.dart`, `budgets_page.dart`, `accounts_page.dart`, `rules_page.dart`, `import_page.dart` |
| Time range control | Overview and Transactions share `PeriodBar`: a "Time range" segmented control (Month / Year / All time), month chips (months that have data, plus "Choose another month…" opening a year dropdown + 12-month grid dialog) or year chips, and a "Showing: …" line (e.g. "Oct 2026 (whole month)", "Jan–Dec 2026", "All time (till date)"). Switching kind keeps the context (month → its year; year → latest month with data, or the current month for the current year). The period is a `Period` value (`core/models/period.dart`) that serialises to `period=…&month=…\|year=…` query parameters and is passed through the category drill-down. Budgets stay month-only (`MonthChipBar`). Ranges are always whole months/years; the one day-level picker is the date field in the manual add-transaction dialog | `core/widgets/period_bar.dart`, `core/models/period.dart`, `core/widgets/month_chips.dart`, `core/widgets/month_picker.dart` |
| Spacing tokens | `kSpaceSection = 28` (between major blocks), `kSpaceBlock = 20` (after the page title block / between related groups), `kSpaceTight = 12` (inside cards, label-to-control). A fourth token `kSpaceListTop = 16` also exists | `core/theme/spacing.dart` |
| Page header | Dashboard, Transactions, Import, Accounts, Budgets, Rules and Net worth start with `PageHeader` (title, optional subtitle, trailing actions). The login/register screens do not use it | `core/widgets/page_header.dart` |
| Category drill-down | Category rows in "Spending by category" and "Income by category" are tappable and navigate to `/transactions?period=…&month=<YYYY-MM>|year=<YYYY>&categoryId=<uuid>&categoryName=<name>` (the whole selected period; `period=all` for all time). The transactions page shows a "Category: … — tap to show all" chip to clear the filter | `dashboard_page.dart`, `category_breakdown_list.dart`, `app_router.dart`, `transactions_page.dart` |
| Pagination | Transaction lists load 100 rows at a time and show "Showing N of TOTAL" with a "Load more (N left)" button | `transactions_page.dart`, `api_client.dart` |
| Cards, not wide tables | Transactions render as `TransactionRowCard` list items on every width tier | `core/widgets/transaction_row_card.dart` |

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
- [ ] More bank-specific PDF tuning (other formats)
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
- [ ] One-off re-parse job that rebuilds rows from stored `transactions.raw_text` (so rows from an older parser can be corrected without deleting)

### Phase 2 — Android SMS

- [ ] SMS permission + template parsers (HDFC/ICICI/SBI/UPI)
- [ ] Dedupe SMS vs email vs statement
- [ ] Play policy compliance review

### Phase 3 — Household

- [ ] Create/join household, invites
- [ ] Per-account “share with household” enforcement
- [ ] Merged spend dashboard (consented accounts only)
- [ ] Merged net worth view
- [ ] Household budgets (optional)

### Phase 4 — Investments depth

- [ ] CAS (CDSL/NSDL) PDF import
- [ ] NAV/price refresh (AMFI / quotes) — manual refresh button
- [ ] Broker statement parsers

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

## 9. Open decisions

| # | Question | Default if unset |
|---|----------|------------------|
| 1 | Which banks to parse first (email/SMS)? | Owner’s personal banks |
| 2 | Enforce max 6 household members? | Yes at Phase 3 |
| 3 | Separate git repo vs monorepo folder? | Resolved: standalone repo at `/Users/yashkul/expense-tracker` (history extracted from `cursor-digest-dashboard`); no remote configured yet |

### 9.1 Known issues / follow-ups

| # | Item | Detail |
|---|------|--------|
| 1 | ~~Rows from an older parser may be wrong~~ **Fixed (2026-10-24)** | Import page option “Replace my earlier import for these dates” (`replace=true` on `/imports/statement/pdf` and `/excel`) calls `removeEarlierStatementRows` in `importBatch.js`: it deletes that account's `source = 'statement'` rows between the file's first and last date and carries categories over by `date\|direction\|payee`; the response has `replaced`. Rows from other sources (manual, email) are untouched. The `raw_text` re-parse job (Phase 1.5) is still an optional nice-to-have |
| 2 | ~~Transactions list capped at 500 rows~~ **Fixed (2026-10-24)** | `GET /transactions` paginates (`limit` default 200, max 500, `offset`) and returns `X-Total-Count`; the Flutter list loads 100 at a time with “Load more”. The uncategorised-only view intentionally still ignores the time range (it now says “all dates”) |
| 3 | SCB parser needs the table header and a balance chain — **open by design** | `scbParser.js` returns nothing unless the text contains the `Deposit Withdrawal Balance` / `Description Cheque` header, so other layouts fall through to the other parsers. Amounts are validated against the running balance; since #14 a row whose amount fits no candidate falls back to the balance movement instead of being skipped (only a row whose balance cannot be read is skipped). Other bank formats are heuristic only |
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

---

## 10. Changelog

| Date (IST) | Change |
|------------|--------|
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

Response includes `replaced` (earlier statement rows deleted in the file's date range) next to `inserted`, `duplicates`, `rejected`.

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
| DB schema | `apps/api/db/init.sql` |
| API entry | `apps/api/src/index.js` |
| Adaptive layout | `apps/flutter/lib/core/layout/` |
| Router | `apps/flutter/lib/router/app_router.dart` |
| Quick start | `README.md` |
| Inbound email | `docs/INBOUND_EMAIL_SETUP.md` |
| Parser tests | `apps/api/test/parsers.test.js` |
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
