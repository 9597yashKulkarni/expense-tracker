# Expense Tracker — agent context

Read this first when starting a new chat in this workspace. It carries the context from the session that built the app. Details live in `docs/IMPLEMENTATION.md` (requirements, status, roadmap, known issues, changelog) and `docs/CODE_WALKTHROUGH.md` (how the code works, file by file).

## What this is

A personal / household expense tracker for India (INR). Node/Express API + PostgreSQL, Flutter client for web and Android (iOS scaffolded). It started inside another repo and was extracted into this standalone repo at `/Users/yashkul/expense-tracker` with full history. No git remote is configured yet.

- Owner: Yash. Main data source today is Standard Chartered (SCBL) savings-account PDF statements, plus Excel/CSV and forwarded bank-alert emails. Household sharing and an investments hub (CAS / broker import, AMFI NAVs) were added in commit `1c21c1f`.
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

# Migrations: no runner. init.sql only has the schema through 004; apply 005 to 010 by hand as the DB owner:
#   psql -d expense_tracker -f apps/api/db/005_household.sql   (then 006 to 010; after 008 run node apps/api/scripts/backfill-merchant-keys.mjs)

# Tests (needs Node 18+; the default shell node may be v14 - use the nvm v22 one)
cd apps/api && npm run test           # node --test, 199 tests; household.live.test.js needs the API on :4000 and self-skips without it
cd apps/flutter && flutter analyze lib && flutter test
```

Why a release build and not `flutter run -d web-server`: the debug (DDC) server allows one browser connection and serves stale bundles, which looked like "changes not reflecting" and "blank in incognito". After every Flutter change, rebuild and hard-refresh (Cmd+Shift+R); `serve_web.py` disables caching so the new build shows.

Background processes are not persisted across agent sessions; check `curl localhost:4000/health` and `curl -I localhost:8088` and restart whichever is down.

### Django REST Framework backend (`apps/api_django`)

Port of the Node API with the same paths, JSON, JWTs, password hashes and database. Until the user approves removing `apps/api`, make backend changes in **both**, or ask which one is live.

```bash
cd apps/api_django
python3.12 -m venv .venv && .venv/bin/pip install -r requirements.txt   # first time only
.venv/bin/python manage.py runserver 4000                               # or, from the repo root: npm run dev:django
.venv/bin/python -m pytest                                              # 258 tests, in their own test database
```

- Layout mirrors Node: `expenses/views` = routes, `expenses/services`, `expenses/parsers`, `expenses/investments`. Per-file index: `docs/CODE_WALKTHROUGH.md` §15.
- Models are `managed = False`: change the schema with a new migration containing SQL, and update `models.py` to match. Leave `expenses/sql/schema.sql` alone; it is the starting point for migration 0001.
- `dedupe.py`, `jscompat.py` and `merchant.py` must keep producing the same values as Node, or re-imports create duplicates.
- Tests connect as your own PostgreSQL user (the `expense` role cannot create databases); override with `TEST_DATABASE_URL`.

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
                           budgets, holdings, imports, reparse (POST /imports/reparse), household,
                           investments, me, webhooks (inbound email)
  services/
    period.js              resolvePeriod / periodClause: ?period=month|year|all + month=YYYY-MM / year=YYYY
    importBatch.js         batch import: sort, occurrence index, watermark, replace mode, insert
    insertTransaction.js   categorise + dedupe + insert
    dedupe.js              sha256 key (user, account, date, amount, direction, ref|payee [, |#n])
    categorize.js          user rules (direction-aware via category kind) -> merchant history -> heuristics -> null (needs review)
    merchant.js            merchant_key for history lookups and review groups
    transfers.js, balances.js   internal-transfer pairing; balance snapshots (import/manual)
    categoryHeuristics.js  built-in keyword -> category slug (kind must match direction)
    categoryValidation.js  debit -> expense category, credit -> income category
    parsers/               pdfParser (detect bank -> header-driven parse -> legacy line fallback), balanceChain (shared
                           engine for HDFC/ICICI/SBI/Axis/Kotak), bankFormats (layouts + detectBanks), scbParser,
                           excelParser, emailParser, rowUtils, narration, summary (upload preview), reparseRow
    reparse.js             re-derive stored rows from raw_text (dry run by default, trusted results only)
    householdCore/Service/Views.js   household rules (sharedAccountsSql consent), membership + invites, merged views
    investments/           casParser, brokerParser, navRefresh (AMFI), holdingsImport (idempotent via import_key),
                           pdfText (pdfjs-dist, password PDFs), common
  db/                      init.sql (through 004) + 002..007 migrations applied by hand (through 010); db.js returns DATE as 'YYYY-MM-DD'
apps/flutter/lib
  core/                    api client, auth state, theme, layout (adaptive_shell, breakpoints), models/period.dart,
                           widgets (period_bar, page_header, category_breakdown_list, transaction_row_card, ...)
  features/                dashboard, transactions, import (bank file, email, re-check tabs), accounts (share switch),
                           budgets, rules, net_worth (= Investments hub), household (5 sections), auth
  router/app_router.dart   go_router: ShellRoute with sidebar; /transactions reads period/category from the query
  compact (<840px) nav     _CompactNav: Dashboard, Transactions, Import + a "More" bottom sheet (Accounts, Budgets,
                           Household, Rules, Net worth); wider layouts keep the full side nav
```

Key behaviours worth remembering:

- **Categorisation order:** user rules (by priority) -> built-in heuristics -> none (`needs_review = true`). Both rules and heuristics only consider categories whose kind matches the transaction direction (expense for debits, income for credits).
- **Dedupe:** unique on `(user_id, dedupe_key)`; the key includes the amount. Identical rows inside one file get an occurrence suffix so legitimate lookalikes are kept; re-importing the same file is idempotent.
- **Replace import:** `replace=true` on the PDF/Excel upload deletes that account's `source='statement'` rows between the file's first and last date, carries categories over by date|direction|payee, and re-imports. Use it to correct rows parsed by an older parser.
- **SCB PDF parsing:** header-driven; the amount is the suffix candidate nearest to the running-balance movement (tolerance max(0.05, 3.5 %)); if none fits, the balance movement itself is used; an unreadable row resets the running balance so neighbours are not corrupted. Direction comes from the balance movement.
- **Other banks (HDFC, ICICI, SBI, Axis, Kotak):** one shared engine (`balanceChain.js`) validates `|balance - previous balance|` to the paisa; the per-bank file only describes the layout. `detectBanks` scores brand text (+1) and table header (+2); a candidate is accepted with its header (1+ rows) or with branding only when at least 3 rows validate. Each row records `confidence` (`chain`, `movement`, `printed`, `column`; spreadsheets add `explicit`, legacy rows `heuristic`) and the dry run returns a `summary` (bank, confidence, balance check, reconciliation, warnings) that the Import page shows before saving.
- **Import review (Django only, not in Node):** unfamiliar banks are read by running balance or table columns (`auto`), else the user matches columns (remembered on the device by column titles). Locked PDF / Excel files take a `password` that is never stored. The dry run returns `attention` rows (flagged or unread) that the user can edit or skip; they come back as `corrections`.
- **Re-parse:** rows keep `raw_text` plus `parser_bank`, `parser_version` (2) and `prev_balance` (migration 007). `POST /imports/reparse` is a dry run unless `dryRun: false`; it applies only chain-validated, explicit-column or email re-reads, never touches manual rows, keeps categories unless the kind no longer fits the direction, and reports dedupe collisions instead of forcing them. Rows from before 007 are recognised only by the shape of their raw text.
- **Household:** max 6 members, one household per user; invite codes like `ABCD-EFGH` are single use and valid 7 days. An account is visible to the household only when `share_with_household` is on, `household_id` matches **and** its owner is a current member (`sharedAccountsSql`, the one place that decides this). `household_id` is derived server-side from membership, never from client input. Household views are read-only; budgets are keyed by category slug and only the owner can write them.
- **Investments:** CAS PDFs (CAMS/KFintech, NSDL/CDSL) go through `pdfjs-dist` so a password can be supplied (`PDF_PASSWORD_REQUIRED` / `PDF_PASSWORD_INCORRECT`); broker files cover Zerodha, Groww, Upstox, ICICI Direct, HDFC Securities and a generic table. Import is idempotent (`holdings.import_key`, update never delete, manual rows adopted). Only **mutual funds** refresh prices (AMFI NAVAll, cached 3 h); there is **no stock/ETF quote source**.
- **Categories and review:** custom categories (`/categories`), `merchant_key`-based history categorisation, review by merchant (`/review-merchants`). Eval numbers (`scripts/categorisation-eval.mjs`) are on synthetic data.
- **Joint / personal / transfers:** `link-joint` shares one `joint_group_id`; `householdTransactionsSql` dedupes joint copies (misses differently-worded payees). `is_personal` (+ `personal_merchants`, `default_personal`) hides a row from the household, only the marking partner's copy. `is_transfer` rows (auto pairing by amount/date/account only; manual un-flag sticks) are excluded from totals, budgets and household views.
- **Balances:** `balance_snapshots.source` import|manual; import balance needs the parser's per-row balance. Dashboard summary has `byAccount` and `accountBalances`.
- Not visually verified: Transfer badge, suggestions dialog, joint picker, categories pages.
- **Dates:** `DATE` columns are `'YYYY-MM-DD'` strings (pg type parser in `db.js`); do not turn them into `Date` objects server-side (that caused the IST one-day-early bug).
- **Periods:** dashboard defaults to the current month; transactions default to unbounded when called without parameters via the API, and to the current month in the Flutter page. Budgets are month-only.
- **Pagination:** `GET /transactions?limit=&offset=` plus the `X-Total-Count` header; the Flutter list has "Load more".
- **Review queue:** the "uncategorised only" view spans all dates on purpose.

## Priorities (set by the user on 2026-10-24)

1. **First priority (MVP built in `1c21c1f`, unverified on real documents):** re-parse job from stored raw text, more bank statement formats (HDFC, ICICI, SBI, Axis, Kotak), Phase 3 household (create/join/invites, per-account share consent, merged spending dashboard, merged net worth, optional household budgets), Phase 4 investments (CAS PDF import, manual NAV/price refresh, broker holdings import). Everything is covered by synthetic fixtures and tests (199 passing); none of the non-SCB bank layouts, CAS layouts or broker exports has been run on a real file. Ask the user to try real files and report mismatches.
2. **Second priority:** production readiness (Phase 5), Account Aggregator (Phase 6), monetisation.
3. **Dropped for now:** Android SMS ingestion (dropped for now - iOS cannot read SMS and the user wants iOS parity). Email forwarding and statement upload are the ingestion paths.

## Open items / ideas

See `docs/IMPLEMENTATION.md` §6 (roadmap) and §9 (open decisions, known issues). Still open at the time of writing:

- SCB parser depends on the table header text; real-world layouts of other banks/CAS files could not be checked without sample documents (parsers are built from known public layouts and synthetic fixtures; ask the user to try real files and report mismatches). Specifically unverified: the HDFC/ICICI/SBI/Axis layouts and how `pdf-parse` emits them, the Kotak header words (assumed), the CAMS/KFintech and NSDL/CDSL CAS layouts, the CAS password convention (PAN and date of birth, assumed; only a self-made encrypted PDF was tested) and the broker export headers. The AMFI NAV download was verified once for real (it redirects to `portal.amfiindia.com` and uses the 8-column layout).
- No stock/ETF price source: only mutual funds refresh (AMFI), so stock and ETF values go stale until the next broker import or a manual edit.
- The Flutter household and investments screens, the compact "More" nav and the re-check tab were not built or visually verified in the documentation pass; use the headless UI check before relying on them.
- Production hardening (rate limits, backups, TLS, encryption at rest), optional Account Aggregator.
- No git remote yet for this repo; add one before pushing.
- The old branch `cursor/expense-tracker-2c67` still exists on the original GitLab repo (`personal-daily-dashboard`) with the pre-extraction history.

- Transfers can link across household members: `transfer_pair_id` works across users when both accounts are shared (`services/transfers.js`, `/transfers/*`, `GET /transactions/:id/link-candidates`, review-groups `mark-transfers` / `find-matches`). Dates in UI text use `formatDmy` (DD-Mon-YYYY).
