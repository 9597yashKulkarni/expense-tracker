# Expense Tracker — agent context

Read this first when starting a new chat in this workspace. It carries the context from the session that built the app. Details live in `docs/IMPLEMENTATION.md` (requirements, status, roadmap, known issues, changelog) and `docs/CODE_WALKTHROUGH.md` (how the code works, file by file).

## What this is

A personal / household expense tracker for India (INR). Node/Express API + PostgreSQL, Flutter client for web and Android (iOS scaffolded). It started inside another repo and was extracted into this standalone repo at `/Users/yashkul/expense-tracker` with full history. No git remote is configured yet.

- Owner: Yash. Main data source today is Standard Chartered (SCBL) savings-account PDF statements, plus Excel/CSV and forwarded bank-alert emails.
- Not applicable here: the global Cursor rules about CDN3/`three.css`, Octane, Jenkins, SharePoint, etc. belong to other projects. This is a Flutter project; style it with Flutter widgets and the theme in `apps/flutter/lib/core/theme/`.

## Standing instructions from the user

1. **Keep both docs updated on every change.** Update `docs/IMPLEMENTATION.md` (status, known issues, changelog row with date in IST) and `docs/CODE_WALKTHROUGH.md` (explanation, per-file index, change-log row) in the same change as the code.
2. **Never guess amounts from arbitrary digits and never cap amounts at an arbitrary value.** Parse statement tables by their header and columns and validate against the running balance. The only bound is the `NUMERIC(14,2)` limit (`MAX_IMPORT_TXN_INR` in `parsers/rowUtils.js`).
3. **Month / year / all-time selection only — no single-day filters.** Single-date picking in filters confused the user. (A date picker is fine when *creating* a manual transaction.)
4. **Informative action labels.** Buttons and actions should say what they do ("Re-run all rules on transactions", "Import bank statement"), not just "Apply" or "Auto-match".
5. **UI quality matters.** The user has repeatedly called layouts "very bad". Verify visually (see "Verifying UI" below) and do not rely on analyze alone. The user rejected the stock `NavigationRail`; the sidebar is a custom `_SideNav`.
6. Make the app work for real data, not demo data: the user imports their own statements.

## Run it locally

Postgres on `localhost:5432` (the current local instance is not the Docker one; `docker-compose.yml` is available), database `expense_tracker`, role `expense` / `expense_dev`. API env is in `apps/api/.env` (git-ignored, copied during extraction).

```bash
# API (port 4000, auto-reload)
cd apps/api && npm run dev

# Flutter web: release build + no-cache static server (port 8088)
cd apps/flutter
flutter build web --release --pwa-strategy=none
python3 tool/serve_web.py 8088        # open http://127.0.0.1:8088

# Tests (needs Node 18+; the default shell node may be v14 - use the nvm v22 one)
cd apps/api && npm run test           # node --test, no DB needed
cd apps/flutter && flutter analyze lib && flutter test
```

Why a release build and not `flutter run -d web-server`: the debug (DDC) server allows one browser connection and serves stale bundles, which looked like "changes not reflecting" and "blank in incognito". After every Flutter change, rebuild and hard-refresh (Cmd+Shift+R); `serve_web.py` disables caching so the new build shows.

Background processes are not persisted across agent sessions; check `curl localhost:4000/health` and `curl -I localhost:8088` and restart whichever is down.

## Verifying UI (headless)

There is no `tmux`. To look at the real UI, register a temporary user through the API, put its token into the app's local storage, and screenshot with Playwright (Python, e.g. the venv at `/Users/yashkul/MCP Servers/Teams-MCP/.venv/bin/python`):

- Token key in the browser is `flutter.expense_token` (JSON-encoded string); set it on the origin, reload `http://127.0.0.1:8088/#/...`, wait ~8 s for CanvasKit, then `page.screenshot`.
- Launch chrome with `args=["--use-gl=swiftshader","--enable-unsafe-swiftshader"]`.
- Flutter paints to canvas, so click by coordinates (screenshot pixels x viewport/screenshot scale).
- Delete the temporary user afterwards: `psql postgres://expense:expense_dev@localhost:5432/expense_tracker -c "delete from users where email='...'"`. Cascades remove its data.

## Architecture in one screen

```
apps/api/src
  index.js                 Express app, CORS (exposes X-Total-Count), routes mounted at /auth, /accounts, ...
  routes/                  auth, accounts, categories, categoryRules, transactions, dashboard,
                           budgets, holdings, imports, me, webhooks (inbound email)
  services/
    period.js              resolvePeriod / periodClause: ?period=month|year|all + month=YYYY-MM / year=YYYY
    importBatch.js         batch import: sort, occurrence index, watermark, replace mode, insert
    insertTransaction.js   categorise + dedupe + insert
    dedupe.js              sha256 key (user, account, date, amount, direction, ref|payee [, |#n])
    categorize.js          user rules (direction-aware via category kind) -> heuristics -> null (needs review)
    categoryHeuristics.js  built-in keyword -> category slug (kind must match direction)
    categoryValidation.js  debit -> expense category, credit -> income category
    parsers/               pdfParser, scbParser (header/column + balance-chain), excelParser, emailParser, rowUtils
apps/flutter/lib
  core/                    api client, auth state, theme, layout (adaptive_shell, breakpoints), models/period.dart,
                           widgets (period_bar, page_header, category_breakdown_list, transaction_row_card, ...)
  features/                dashboard, transactions, import, accounts, budgets, rules, net_worth, auth
  router/app_router.dart   go_router: ShellRoute with sidebar; /transactions reads period/category from the query
```

Key behaviours worth remembering:

- **Categorisation order:** user rules (by priority) -> built-in heuristics -> none (`needs_review = true`). Both rules and heuristics only consider categories whose kind matches the transaction direction (expense for debits, income for credits).
- **Dedupe:** unique on `(user_id, dedupe_key)`; the key includes the amount. Identical rows inside one file get an occurrence suffix so legitimate lookalikes are kept; re-importing the same file is idempotent.
- **Replace import:** `replace=true` on the PDF/Excel upload deletes that account's `source='statement'` rows between the file's first and last date, carries categories over by date|direction|payee, and re-imports. Use it to correct rows parsed by an older parser.
- **SCB PDF parsing:** header-driven; the amount is the suffix candidate nearest to the running-balance movement (tolerance max(0.05, 3.5 %)); if none fits, the balance movement itself is used; an unreadable row resets the running balance so neighbours are not corrupted. Direction comes from the balance movement.
- **Periods:** dashboard defaults to the current month; transactions default to unbounded when called without parameters via the API, and to the current month in the Flutter page. Budgets are month-only.
- **Pagination:** `GET /transactions?limit=&offset=` plus the `X-Total-Count` header; the Flutter list has "Load more".
- **Review queue:** the "uncategorised only" view spans all dates on purpose.

## Priorities (set by the user on 2026-10-24)

1. **First priority (MVP in progress):** re-parse job from stored raw text, more bank statement formats (HDFC, ICICI, SBI, Axis, Kotak), Phase 3 household (create/join/invites, per-account share consent, merged spending dashboard, merged net worth, optional household budgets), Phase 4 investments (CAS PDF import, manual NAV/price refresh, broker holdings import).
2. **Second priority:** production readiness (Phase 5), Account Aggregator (Phase 6), monetisation.
3. **Dropped for now:** Android SMS ingestion (the user wants iOS parity and iOS cannot read SMS). Email forwarding and statement upload are the ingestion paths.

## Open items / ideas

See `docs/IMPLEMENTATION.md` §6 (roadmap) and §9 (open decisions, known issues). Still open at the time of writing:

- SCB parser depends on the table header text; real-world layouts of other banks/CAS files could not be checked without sample documents (parsers are built from known public layouts and synthetic fixtures; ask the user to try real files and report mismatches).
- Production hardening (rate limits, backups, TLS, encryption at rest), optional Account Aggregator.
- No git remote yet for this repo; add one before pushing.
- The old branch `cursor/expense-tracker-2c67` still exists on the original GitLab repo (`personal-daily-dashboard`) with the pre-extraction history.
