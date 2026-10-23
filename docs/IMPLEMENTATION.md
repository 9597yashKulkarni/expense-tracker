# Expense Tracker — Implementation Document

> **Living document.** Update this file whenever requirements change or a phase ships.  
> **Last updated:** 2026-10-24 (IST, pass 4 — SCB column parser, UI/UX overhaul, category drill-down)  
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
│   │   ├── test/parsers.test.js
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
| GET/POST | `/transactions` | Done | GET filters: `?month=YYYY-MM`, `?needsReview=true`, `?categoryId=<uuid>` (combinable); max 500 rows, newest first |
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
| POST | `/imports/statement/excel` | Done | Multipart `.xlsx` |
| POST | `/imports/statement/pdf` | Done | Multipart PDF; Standard Chartered (header-driven columns), HDFC/ICICI/SBI/Axis heuristics, generic fallback. `dryRun=true` returns first 15 parsed rows without saving |
| POST | `/category-rules/apply-all` | Done | Re-run rules + built-in heuristics on uncategorized / needs_review; now passes each row's `direction` so credits (salary) resolve to income categories |
| GET/PUT | `/budgets` | Done | Spent + alert level in GET |
| GET | `/dashboard/summary` | Done | `?month=YYYY-MM`. Returns expenses, income, net, `spendByCategory[]` and `incomeByCategory[]` (each with `categoryId`), `transactionCount`, `activeMonths[]`, NW assets − liabilities, review count, budget alert count |
| GET/POST | `/holdings` | Done | |
| POST | `/holdings/snapshots` | Done | Balance snapshot for NW |

**Migrations:** `apps/api/db/init.sql` (greenfield); existing DBs run `002_rules_import_review.sql`.

**Not implemented:** household CRUD, invites, Android SMS, recurring detection, CAS/deep investment imports.

### 5.2 Flutter client

| Feature | Status | Notes |
|---------|--------|-------|
| Auth (login/register/logout) | Done | `shared_preferences` token |
| Adaptive shell | Done | Bottom nav / rail / extended rail |
| Dashboard (Overview) | Done | Month chips, 4 stat cards, spending + income breakdown, “Needs attention” sidebar; **category rows are tappable → filtered transactions** |
| Month selection | Done | Chips for months that have data + year/month dialog (`month_picker.dart`). **No day-level date picker anywhere** |
| Transactions | Done | Card list (`TransactionRowCard`); filters: month, uncategorised-only, category (from dashboard drill-down); assign category dialog with optional “remember as rule”; delete |
| CSV / Excel / PDF import | Done | `/import` “Bank file” tab; drop-zone card, preview of first 5 rows, result summary |
| Email forward + paste | Done | `/import` “Email alert” tab; copy forward address |
| Category rules | Done | `/rules` — list / create / delete / **Re-run all rules** (scope dialog) |
| Accounts | Done | Grid columns by width; add dialog |
| Budgets | Done | Month chips; progress + alerts; set monthly limit |
| Net worth | Done | Manual holdings; dashboard NW incl. liabilities |
| Design system | Done | `PageHeader`, `PageSection`, `EmptyState`, `MonthChipBar`, `CategoryBreakdownList`; spacing tokens in `core/theme/spacing.dart`. Action buttons use plain-language labels (see §5.5) |
| Android SMS | Not started | |
| iOS / web parity | Web + manual OK | |

### 5.3 Adaptive UI breakpoints

Implemented in `apps/flutter/lib/core/layout/breakpoints.dart` and `adaptive_shell.dart`.

| Tier | Width (px) | Navigation | Content max width |
|------|------------|------------|-------------------|
| Compact | ≤ 839 | Bottom `NavigationBar` | 600px centered |
| Medium | 840–1199 | Icon-only custom side nav (76px, tooltips) | 960px |
| Expanded | ≥ 1200 | Extended rail + sign-out footer | 1280px |

Additional UX:

- Wide **login**: split hero + form.
- **SelectionArea** on shell body (web copy/paste).
- Transactions use a **card list on every tier** (the wide `DataTable` was removed — it wrapped text one letter per line). Holdings still use a `DataTable` on non-compact tiers.
- Navigation: Dashboard, Transactions, **Import**, Accounts, Budgets, Net worth. Rail labels are hidden on the medium tier except the selected one to avoid vertical text wrap. `/rules` is reachable by route but not yet in the nav.

### 5.4 Local run (verified approach)

1. Postgres: `docker compose up -d db` **or** Homebrew `postgresql@16` on 5432.
2. Apply schema: `psql … -f apps/api/db/init.sql` (once per DB); upgrades: `002_rules_import_review.sql`.
3. `npm run dev:api` from `expense-tracker/`.
4. `flutter run -d chrome --dart-define=API_BASE=http://localhost:4000`  
   Web server example: `--web-port=8088`.

### 5.5 UX conventions

These conventions apply to every Flutter screen. New screens should follow them.

| Convention | Rule | Where it lives |
|------------|------|----------------|
| Plain-language action labels | Buttons say what will happen, not a generic verb. Examples in use: "Import bank statement", "Add transaction manually", "Apply saved category rules", "Show uncategorised list", "Reload overview", "Set monthly spending limit", "Create bank or wallet account", "Re-run all rules on transactions", "Save transactions to account", "Choose file on this device" | `transactions_page.dart`, `transaction_labels.dart`, `dashboard_page.dart`, `budgets_page.dart`, `accounts_page.dart`, `rules_page.dart`, `import_page.dart` |
| Month-only selection | Overview, budgets and transactions work on a whole calendar month (`YYYY-MM`). There is no day-level date picker anywhere. `MonthChipBar` shows chips for months that have data plus a "Choose another month…" chip that opens a year dropdown + 12-month grid dialog | `core/widgets/month_chips.dart`, `core/widgets/month_picker.dart` |
| Spacing tokens | `kSpaceSection = 28` (between major blocks), `kSpaceBlock = 20` (after the page title block / between related groups), `kSpaceTight = 12` (inside cards, label-to-control). A fourth token `kSpaceListTop = 16` also exists | `core/theme/spacing.dart` |
| Page header | Dashboard, Transactions, Import, Accounts, Budgets and Rules start with `PageHeader` (title, optional subtitle, trailing actions). Net worth and the login/register screens do **not** use it yet (see §9.1) | `core/widgets/page_header.dart` |
| Category drill-down | Category rows in "Spending by category" and "Income by category" are tappable and navigate to `/transactions?month=<YYYY-MM>&categoryId=<uuid>&categoryName=<name>`. The transactions page shows a "Category: … — tap to show all" chip to clear the filter | `dashboard_page.dart`, `category_breakdown_list.dart`, `app_router.dart`, `transactions_page.dart` |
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
- [x] Month-only picker (no day calendar)
- [x] Descriptive, plain-language action labels
- [x] Category drill-down from dashboard to filtered transactions (`categoryId` filter)
- [x] Import in main navigation
- [ ] Add `/rules` to navigation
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
| 1 | Rows from an older parser may be wrong | Earlier SCB parser versions could import wrong amounts. `dedupe_key` includes the amount (see §4.1), so re-importing the same PDF with the fixed parser inserts the corrected row as a new row instead of replacing the bad one. Delete the bad rows manually first. A re-parse job from `raw_text` is on the roadmap (Phase 1.5) |
| 2 | Transactions list capped at 500 rows | `GET /transactions` ends with `LIMIT 500`; there is no pagination. The uncategorised-only view ignores the month filter, so it can also hit the cap |
| 3 | SCB parser needs the table header and a balance chain | `scbParser.js` returns nothing unless the text contains the `Deposit Withdrawal Balance` / `Description Cheque` header. Amounts are validated against the running balance, so a row whose balance column cannot be read, or whose balance delta matches no candidate within 3.5%, is skipped. Other bank formats are heuristic only |
| 4 | `apply-all` direction bug (fixed) | `POST /category-rules/apply-all` did not select `direction`, so credits were treated as debits and the salary heuristic (credit only) never ran. Fixed in `categoryRules.js` |
| 5 | `/rules` not in navigation | Reachable only by URL. Add a destination to `shellDestinations` in `adaptive_shell.dart` |
| 6 | Flutter lint infos | `flutter analyze` reports 23 infos and no errors: 12 are the deprecated `value` parameter on `DropdownButtonFormField` (use `initialValue`), 8 are `unnecessary_underscores` in `app_router.dart`, and 3 are other style lints |
| 7 | Manual transaction date is always today | `_AddTransactionDialog` in `transactions_page.dart` keeps `_date = DateTime.now()` and has no date field (consistent with month-only UX, but backdated manual entries are not possible from the UI) |
| 8 | Manual create does not validate category kind | `POST /transactions` accepts any of the user's category ids; only `PATCH /transactions/:id` and `PATCH /transactions/:id/category` call `assertCategoryMatchesDirection`. The add dialog lists all categories |
| 9 | Import result text is stale | `import_page.dart` result card tells users to "tap Auto-match"; the button is now "Apply saved category rules" |
| 10 | Net worth page not on the design system | `net_worth_page.dart` has its own heading instead of `PageHeader` and still uses `DataTable` on wide tiers |
| 11 | Rules and heuristics are not direction-aware (except salary) | `resolveFromRules` ignores direction, and in `categoryHeuristics.js` only the `salary` entry is restricted to credits. A credit whose text matches e.g. `upi/` can be assigned the expense category `transfer`; it then appears in neither dashboard breakdown (spend needs `direction = 'debit'`, income needs an income category) |
| 12 | `POST /holdings/snapshots` has no account ownership check | `holdings.js` inserts the supplied `accountId` without verifying it belongs to the caller (holdings POST does verify). There is no Flutter UI for snapshots |
| 13 | Identical same-day lookalikes collapse | The dedupe key is user, account, date, amount, direction and `externalRef` or payee. No parser sets `externalRef`, so two real transactions with the same date, amount, direction and payee are treated as one |
| 14 | SCB parser cascade and long payees | A row whose amount fits no balance candidate is skipped without advancing the running balance, so following rows can be dropped too. Payee shortening is anchored (`^NACH DR`), so narrations that start with a long reference keep the raw text as payee |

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
| Code walkthrough | `docs/CODE_WALKTHROUGH.md` |
| Standard Chartered PDF parser | `apps/api/src/services/parsers/scbParser.js` |
| Shared Flutter widgets | `apps/flutter/lib/core/widgets/` |
| Spacing tokens | `apps/flutter/lib/core/theme/spacing.dart` |
| No-cache dev web server | `apps/flutter/tool/serve_web.py` |
