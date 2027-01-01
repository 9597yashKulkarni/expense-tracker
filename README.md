# Expense Tracker

Personal and household expense tracking (India / INR): categories, budgets, net worth, bank statement and email-alert import, household sharing and an investments hub (mutual funds, stocks, ETFs, bonds).

**Frontend:** Flutter — **one codebase** for **web**, **Android**, and **iOS**, with **adaptive layouts** (not a stretched phone UI on desktop).

**Backend:** Django REST Framework + PostgreSQL (`apps/api_django`). The original Node.js API (`apps/api`) is still here and interchangeable until it is removed.

**Implementation doc (requirements, architecture, status, changelog):** [`docs/IMPLEMENTATION.md`](docs/IMPLEMENTATION.md) — update this as features ship.

**Code walkthrough (how the code works, file by file):** [`docs/CODE_WALKTHROUGH.md`](docs/CODE_WALKTHROUGH.md) — update it in the same change as any code change.

## Quick start

Requires **Node 18 or newer** (the API tests use `node --test`).

### 1. Database

```bash
cd expense-tracker
npm install
npm run db:up
```

There is no migration runner. `apps/api/db/init.sql` (loaded automatically by the Docker container on first start) contains the schema only up to migration 004, so apply the later migrations by hand, in order, **as the database owner**:

```bash
cd apps/api/db
for f in 005_household.sql 006_investments.sql 007_parser_metadata.sql; do
  psql -d expense_tracker -f "$f"
done
```

For a database created before migrations 002 to 004 existed, apply `002` through `007` in order instead (`003_grants_expense_role.sql` is only for Homebrew Postgres and must be run as a superuser). The household, investments and re-check endpoints fail with a SQL error until their migration is applied.

### 2. API

```bash
cp apps/api/.env.example apps/api/.env
# If using Homebrew Postgres (not Docker), grant the API role once:
# psql -U "$(whoami)" -d expense_tracker -f apps/api/db/003_grants_expense_role.sql
npm run dev:api
```

API: `http://localhost:4000` — health: `GET /health`

Tests: `cd apps/api && npm run test` (120 tests). `household.live.test.js` talks to the running API and Postgres, creating and deleting temporary users, and skips itself when `GET /health` is unreachable.

### 2b. API on Django REST Framework (replaces step 2)

Same endpoints, database and logins as the Node API. Both use port 4000, so stop one before starting the other.

```bash
cd apps/api_django
python3.12 -m venv .venv && .venv/bin/pip install -r requirements.txt   # first time only
.venv/bin/python manage.py runserver 4000                               # or, from the repo root: npm run dev:django
.venv/bin/python -m pytest                                              # 258 tests, in their own test database
```

An existing database needs no migration. For a new one, `createdb -O expense expense_tracker` and then `.venv/bin/python manage.py migrate` create the full schema (001 to 010) in one go. The Docker database is not empty (it loads `init.sql`), so there apply 005 to 010 as in step 1. Settings come from `apps/api_django/.env`, then `apps/api/.env`.

### 3. Flutter app

Release web build served without caching (recommended; avoids stale-bundle problems):

```bash
cd apps/flutter
flutter pub get
flutter build web --release --pwa-strategy=none
python3 tool/serve_web.py 8088
```

Then open <http://127.0.0.1:8088>. `serve_web.py` sends `Cache-Control: no-store`, so every reload shows the latest build; rebuild after each code change. The API address defaults to `http://localhost:4000`; override it at build time with `--dart-define=API_BASE=...`.

For development with hot reload:

```bash
flutter run -d chrome --dart-define=API_BASE=http://localhost:4000
```

For Android emulator against host machine API:

```bash
flutter run --dart-define=API_BASE=http://10.0.2.2:4000
```

## Adaptive UI (web vs mobile)

| Width | Layout |
|-------|--------|
| &lt; 840px | Bottom navigation (Dashboard, Transactions, Import and a **More** sheet for the rest), single-column pages |
| 840–1199px | Custom sidebar, icon-only (76px, tooltips) + wider content (max ~960px) |
| ≥ 1200px | **Full custom sidebar** (248px: labels, user name, sign-out), multi-column dashboard, content capped at **1280px** centered |

Web uses hover-friendly controls and selectable text; it is **not** a fixed mobile width scaled up.

## Features

- **Import:** bank statements (PDF, Excel, CSV) with bank detection (Standard Chartered, HDFC, ICICI, SBI, Axis, Kotak), a parse summary and a running-balance check before anything is saved; forwarded bank-alert emails; a **re-check** of earlier imports against the latest parser.
- **Spending:** month, year and all-time views, categories and rules, budgets, a review queue for uncategorised rows.
- **Household:** up to 6 members, per-account sharing consent, merged spending, transactions and net worth, owner-set household budgets.
- **Categories:** custom categories with emoji, history-based categorisation per merchant, and a review-by-merchant screen.
- **Joint accounts and personal rows:** link a joint account so household totals count it once, mark transactions or merchants personal to keep them out of the household.
- **Internal transfers:** matching debit/credit pairs between your accounts are flagged and excluded from totals, budgets and household views; suggestions need your confirmation.
- **Bank balances:** per-account balances from imports or manual entry, shown as bank cards on the dashboard with a by-account view.
- **Investments:** import CAMS/KFintech and NSDL/CDSL CAS PDFs (password supported) and broker holdings files (Zerodha, Groww and others); mutual fund prices refresh from AMFI.

**Not yet verified on real documents:** the bank layouts other than Standard Chartered, the CAS layouts and password convention, and the broker export headers were built from public layouts and synthetic fixtures. Categorisation accuracy numbers are synthetic, joint-account dedupe misses differently-worded payees, and the new transfer, joint-picker and category screens were not visually checked. Stocks and ETFs have no live quote source; only mutual funds refresh (AMFI). Try your own files and check the parse summary.

## Roadmap

- [x] Phase 0: Auth, accounts, transactions, budgets, net worth (manual)
- [x] Email forward ingestion
- [x] Statement upload (Excel/PDF)
- [x] Year and all-time views (month / year / all-time overview, month-by-month trend, paginated transactions)
- [x] Household sharing (create/join with invite codes, per-account consent, merged views, household budgets) — covered by unit tests and a live test with temporary users
- [x] Investments hub (CAS and broker import, AMFI NAV refresh) — MVP, untested on real documents
- [x] More bank statement formats (HDFC, ICICI, SBI, Axis, Kotak) and re-check of earlier imports — MVP, untested on real statements
- [ ] Stock / ETF price source
- [ ] Production readiness (rate limits, backups, TLS)
- ~~Android SMS~~ — dropped for now: iOS cannot read SMS, so email forwarding and statement upload are the ingestion paths

Account Aggregator: out of scope until you choose a TSP/partner.

## Repo layout

```
apps/api_django/  Django REST Framework API
apps/api/      Node REST API (being replaced) + Postgres schema
apps/flutter/  Flutter client (web, Android, iOS)
```
