# Expense Tracker

Personal and household expense tracking (India / INR): categories, budgets, net worth, and (later) SMS/email/statement import.

**Frontend:** Flutter — **one codebase** for **web**, **Android**, and **iOS**, with **adaptive layouts** (not a stretched phone UI on desktop).

**Backend:** Node.js API + PostgreSQL (self-host friendly).

**Implementation doc (requirements, architecture, status, changelog):** [`docs/IMPLEMENTATION.md`](docs/IMPLEMENTATION.md) — update this as features ship.

**Code walkthrough (how the code works, file by file):** [`docs/CODE_WALKTHROUGH.md`](docs/CODE_WALKTHROUGH.md) — update it in the same change as any code change.

## Quick start

### 1. Database

```bash
cd expense-tracker
npm install
npm run db:up
```

### 2. API

```bash
cp apps/api/.env.example apps/api/.env
# If using Homebrew Postgres (not Docker), grant the API role once:
# psql -U "$(whoami)" -d expense_tracker -f apps/api/db/003_grants_expense_role.sql
npm run dev:api
```

API: `http://localhost:4000` — health: `GET /health`

### 3. Flutter app

```bash
cd apps/flutter
flutter pub get
flutter run -d chrome \
  --dart-define=API_BASE=http://localhost:4000
```

For Android emulator against host machine API:

```bash
flutter run --dart-define=API_BASE=http://10.0.2.2:4000
```

## Adaptive UI (web vs mobile)

| Width | Layout |
|-------|--------|
| &lt; 840px | Bottom navigation, single-column pages |
| 840–1199px | Icon rail + wider content (max ~960px) |
| ≥ 1200px | **Extended side rail**, multi-column dashboard, content capped at **1280px** centered |

Web uses hover-friendly controls and selectable text; it is **not** a fixed mobile width scaled up.

## Roadmap

- [x] Phase 0: Auth, accounts, transactions, budgets, net worth (manual)
- [x] Email forward ingestion
- [x] Statement upload (Excel/PDF)
- [ ] Android SMS
- [ ] Household merged views

Account Aggregator: out of scope until you choose a TSP/partner.

## Repo layout

```
apps/api/      Node REST API + Postgres schema
apps/flutter/  Flutter client (web, Android, iOS)
```
