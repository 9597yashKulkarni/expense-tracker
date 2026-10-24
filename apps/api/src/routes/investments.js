import { Router } from 'express';
import multer from 'multer';
import XLSX from 'xlsx';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { parseBrokerWorkbook, BROKER_LABELS } from '../services/investments/brokerParser.js';
import { parseCasText } from '../services/investments/casParser.js';
import { effectiveHoldingType, istToday, round } from '../services/investments/common.js';
import {
  applyImport,
  loadOwnedInvestmentAccount,
  previewImport,
  resolveAutoAccount,
} from '../services/investments/holdingsImport.js';
import {
  AmfiUnavailableError,
  loadAmfiNavText,
  matchAmfi,
  parseAmfiNavFile,
} from '../services/investments/navRefresh.js';
import { extractPdfText, PdfPasswordError } from '../services/investments/pdfText.js';

const router = Router();
const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 25 * 1024 * 1024 },
});

function handler(fn) {
  return (req, res) =>
    Promise.resolve(fn(req, res)).catch((err) => {
      if (err?.status && err?.code) {
        return res.status(err.status).json({ error: err.message, code: err.code });
      }
      console.error(err);
      return res.status(500).json({ error: 'Internal server error' });
    });
}

function uploadSingle(req, res, next) {
  upload.single('file')(req, res, (err) => {
    if (!err) return next();
    const tooBig = err.code === 'LIMIT_FILE_SIZE';
    return res.status(tooBig ? 413 : 400).json({
      error: tooBig ? 'File is larger than 25 MB' : 'Could not read the upload',
      code: tooBig ? 'FILE_TOO_LARGE' : 'UPLOAD_FAILED',
    });
  });
}

const importFieldsSchema = z.object({
  accountId: z.string().uuid().optional().or(z.literal('')),
  password: z.string().max(200).optional(),
  brokerHint: z.string().max(40).optional(),
  dryRun: z.string().optional(),
});

function flag(v) {
  return v === true || String(v).toLowerCase() === 'true';
}

function fail(status, code, message, extra = {}) {
  return { status, code, message, extra };
}

function sendFail(res, f) {
  return res.status(f.status).json({ error: f.message, code: f.code, ...f.extra });
}

/* ------------------------------------------------------------------ CAS import */

router.post(
  '/import/cas',
  requireAuth,
  uploadSingle,
  handler(async (req, res) => {
    const fields = importFieldsSchema.safeParse(req.body || {});
    if (!fields.success) return res.status(400).json({ error: 'Invalid form fields' });
    if (!req.file) {
      return res.status(400).json({ error: 'Attach the CAS PDF as "file"', code: 'FILE_REQUIRED' });
    }
    const dryRun = flag(fields.data.dryRun);
    const accountId = fields.data.accountId || null;
    if (accountId) await loadOwnedInvestmentAccount(req.userId, accountId);

    let text;
    try {
      ({ text } = await extractPdfText(req.file.buffer, { password: fields.data.password }));
    } catch (err) {
      if (err instanceof PdfPasswordError) {
        return res.status(422).json({ error: err.message, code: err.code });
      }
      console.error('CAS PDF read failed', err?.message);
      return res.status(422).json({
        error: 'This file could not be read as a PDF',
        code: 'PDF_UNREADABLE',
      });
    }
    if (text.replace(/\s/g, '').length < 40) {
      return res.status(422).json({
        error: 'No text found in this PDF (scanned image?). Download the CAS PDF again from CAMS/KFintech/NSDL/CDSL.',
        code: 'PDF_NO_TEXT',
      });
    }

    const parsed = parseCasText(text);
    if (parsed.type === 'unknown') {
      return sendFail(
        res,
        fail(422, 'CAS_NOT_RECOGNISED', 'This does not look like a CAMS / KFintech or NSDL / CDSL consolidated account statement', {
          warnings: parsed.warnings,
        }),
      );
    }
    if (!parsed.holdings.length) {
      return sendFail(
        res,
        fail(422, 'CAS_NO_HOLDINGS', 'The statement was recognised but no holdings could be read from it', {
          casType: parsed.type,
          warnings: parsed.warnings,
        }),
      );
    }

    const asOfDate = parsed.periodTo || parsed.holdings.find((h) => h.priceAsOf)?.priceAsOf || istToday();
    const groups = new Map();
    for (const h of parsed.holdings) {
      const target = accountId ? 'chosen' : h.section === 'mf' ? 'cas_mf' : 'cas_demat';
      if (!groups.has(target)) groups.set(target, []);
      groups.get(target).push(h);
    }
    const result = await runImport({
      userId: req.userId,
      groups,
      chosenAccountId: accountId,
      dryRun,
      asOfDate,
      source: 'cas',
    });
    res.json({
      dryRun,
      casType: parsed.type,
      periodFrom: parsed.periodFrom,
      periodTo: parsed.periodTo,
      asOfDate,
      warnings: parsed.warnings,
      ...result,
    });
  }),
);

/* ------------------------------------------------------------------ broker import */

function readSheets(buffer) {
  const wb = XLSX.read(buffer, { type: 'buffer', cellDates: false });
  return wb.SheetNames.map((name) => ({
    name,
    rows: XLSX.utils.sheet_to_json(wb.Sheets[name], { header: 1, defval: '', raw: true }),
  }));
}

router.post(
  '/import/broker',
  requireAuth,
  uploadSingle,
  handler(async (req, res) => {
    const fields = importFieldsSchema.safeParse(req.body || {});
    if (!fields.success) return res.status(400).json({ error: 'Invalid form fields' });
    if (!req.file) {
      return res.status(400).json({ error: 'Attach the holdings file as "file"', code: 'FILE_REQUIRED' });
    }
    const dryRun = flag(fields.data.dryRun);
    const accountId = fields.data.accountId || null;
    if (accountId) await loadOwnedInvestmentAccount(req.userId, accountId);

    let sheets;
    try {
      sheets = readSheets(req.file.buffer);
    } catch {
      return res.status(422).json({
        error: 'This file could not be read as CSV or Excel',
        code: 'BROKER_FILE_UNREADABLE',
      });
    }
    const hint = fields.data.brokerHint && fields.data.brokerHint !== 'auto' ? fields.data.brokerHint : undefined;
    if (hint && !BROKER_LABELS[hint]) {
      return res.status(400).json({ error: 'Unknown broker', code: 'UNKNOWN_BROKER' });
    }
    const parsed = parseBrokerWorkbook(sheets, { brokerHint: hint, today: istToday() });
    if (!parsed) {
      return res.status(422).json({
        error: 'Could not find a holdings table (needs a name / symbol / ISIN column and a quantity column with a price or value column)',
        code: 'BROKER_FORMAT_UNKNOWN',
      });
    }
    if (!parsed.holdings.length) {
      return res.status(422).json({
        error: 'The file has a holdings header but no holdings rows',
        code: 'BROKER_NO_HOLDINGS',
        warnings: parsed.warnings,
      });
    }
    const groups = new Map([[accountId ? 'chosen' : 'broker', parsed.holdings]]);
    const result = await runImport({
      userId: req.userId,
      groups,
      chosenAccountId: accountId,
      dryRun,
      asOfDate: istToday(),
      source: 'broker',
      broker: parsed.broker,
    });
    res.json({
      dryRun,
      broker: parsed.broker,
      brokerLabel: BROKER_LABELS[parsed.broker],
      sheets: parsed.sheets,
      skippedRows: parsed.skipped,
      warnings: parsed.warnings,
      ...result,
    });
  }),
);

/**
 * Resolve target accounts, then preview or apply each group.
 * @param {Map<string, object[]>} groups key: 'chosen' | 'cas_mf' | 'cas_demat' | 'broker'
 */
async function runImport({ userId, groups, chosenAccountId, dryRun, asOfDate, source, broker }) {
  const counts = { found: 0, inserted: 0, updated: 0, unchanged: 0, skipped: 0 };
  const accounts = [];
  const holdings = [];
  for (const [target, rows] of groups) {
    let account;
    if (target === 'chosen') {
      const acc = await loadOwnedInvestmentAccount(userId, chosenAccountId);
      account = { id: acc.id, name: acc.name, kind: acc.kind, created: false, willCreate: false };
    } else {
      account = await resolveAutoAccount(userId, target, {
        broker: broker ? BROKER_LABELS[broker] : undefined,
        dryRun,
      });
    }
    const out = dryRun
      ? await previewImport(userId, account.id, rows, asOfDate)
      : await applyImport(userId, account.id, rows, { asOfDate, source });
    for (const k of Object.keys(counts)) counts[k] += out.counts[k];
    accounts.push(account);
    holdings.push(...out.holdings.map((h) => ({ ...h, accountName: account.name })));
  }
  const totalValueInr = round(holdings.reduce((s, h) => s + (h.valueInr || 0), 0));
  return { counts, accounts, holdings, totalValueInr };
}

/* ------------------------------------------------------------------ AMFI refresh */

router.post(
  '/refresh-prices',
  requireAuth,
  handler(async (req, res) => {
    const force = flag(req.body?.force);
    let loaded;
    let index;
    try {
      loaded = await loadAmfiNavText({ force });
      index = parseAmfiNavFile(loaded.text);
      if (!index.count) throw new AmfiUnavailableError('AMFI returned a file without any NAV rows');
    } catch (err) {
      if (err instanceof AmfiUnavailableError) {
        await query(
          `INSERT INTO price_refresh_log (user_id, source, status, message) VALUES ($1, 'amfi', 'error', $2)`,
          [req.userId, err.message],
        );
        return res.status(502).json({ error: err.message, code: err.code });
      }
      throw err;
    }

    const held = await query(
      `SELECT id, name, isin, symbol_or_isin, quantity, unit_price_inr,
              to_char(price_as_of, 'YYYY-MM-DD') AS price_as_of, price_source
       FROM holdings
       WHERE user_id = $1 AND quantity > 0
         AND (holding_type = 'mutual_fund'
              OR (holding_type IS NULL AND (isin LIKE 'INF%' OR symbol_or_isin LIKE 'INF%')))`,
      [req.userId],
    );
    let updated = 0;
    let unchanged = 0;
    const notFound = [];
    for (const row of held.rows) {
      const code = row.isin || (/^INF/i.test(row.symbol_or_isin || '') ? row.symbol_or_isin : null);
      const entry = matchAmfi({ isin: code, name: row.name }, index);
      if (!entry) {
        notFound.push(row.name);
        continue;
      }
      if (row.price_source !== 'manual' && row.price_as_of && row.price_as_of > entry.date) {
        unchanged += 1;
        continue;
      }
      await query(
        `UPDATE holdings
         SET unit_price_inr = $3, price_as_of = $4, price_source = 'amfi',
             isin = COALESCE(isin, $5), updated_at = now()
         WHERE id = $1 AND user_id = $2`,
        [row.id, req.userId, entry.nav, entry.date, code && /^INF/i.test(code) ? code.toUpperCase() : null],
      );
      updated += 1;
    }
    await query(
      `INSERT INTO price_refresh_log (user_id, source, status, nav_as_of, updated_count, not_found_count)
       VALUES ($1, 'amfi', 'ok', $2, $3, $4)`,
      [req.userId, index.asOf, updated, notFound.length],
    );
    res.json({
      updated,
      unchanged,
      notFound,
      checked: held.rows.length,
      asOf: index.asOf,
      source: 'amfi',
      fromCache: loaded.fromCache,
      schemesInFile: index.count,
    });
  }),
);

/* ------------------------------------------------------------------ summary */

router.get(
  '/summary',
  requireAuth,
  handler(async (req, res) => {
    const result = await query(
      `SELECT h.id, h.account_id, h.name, h.symbol_or_isin, h.isin, h.holding_type, h.quantity,
              h.unit_price_inr, h.cost_value_inr, to_char(h.price_as_of, 'YYYY-MM-DD') AS price_as_of,
              a.name AS account_name, a.kind AS account_kind
       FROM holdings h JOIN financial_accounts a ON a.id = h.account_id
       WHERE h.user_id = $1`,
      [req.userId],
    );
    let value = 0;
    let cost = 0;
    let gainValue = 0;
    let gainCost = 0;
    let withCost = 0;
    let unpriced = 0;
    let latest = null;
    let oldest = null;
    const byType = new Map();
    const byAccount = new Map();
    for (const row of result.rows) {
      const qty = Number(row.quantity);
      const price = row.unit_price_inr != null ? Number(row.unit_price_inr) : null;
      const v = price != null ? qty * price : 0;
      const c = row.cost_value_inr != null ? Number(row.cost_value_inr) : null;
      if (price == null) unpriced += 1;
      value += v;
      if (c != null) {
        cost += c;
        withCost += 1;
        if (price != null) {
          gainValue += v;
          gainCost += c;
        }
      }
      if (row.price_as_of) {
        if (!latest || row.price_as_of > latest) latest = row.price_as_of;
        if (!oldest || row.price_as_of < oldest) oldest = row.price_as_of;
      }
      const type = effectiveHoldingType(row);
      const t = byType.get(type) || { type, valueInr: 0, count: 0 };
      t.valueInr += v;
      t.count += 1;
      byType.set(type, t);
      const a =
        byAccount.get(row.account_id) ||
        { accountId: row.account_id, name: row.account_name, kind: row.account_kind, valueInr: 0, count: 0 };
      a.valueInr += v;
      a.count += 1;
      byAccount.set(row.account_id, a);
    }
    const share = (x) => ({ ...x, valueInr: round(x.valueInr), pct: value > 0 ? round((x.valueInr / value) * 100, 1) : 0 });
    const lastRefresh = await query(
      `SELECT refreshed_at, to_char(nav_as_of, 'YYYY-MM-DD') AS nav_as_of, updated_count, not_found_count
       FROM price_refresh_log WHERE user_id = $1 AND status = 'ok'
       ORDER BY refreshed_at DESC LIMIT 1`,
      [req.userId],
    );
    const lr = lastRefresh.rows[0];
    const gain = gainValue - gainCost;
    res.json({
      holdingCount: result.rows.length,
      totalValueInr: round(value),
      totalCostInr: round(cost),
      holdingsWithCost: withCost,
      holdingsWithoutPrice: unpriced,
      unrealisedGainInr: round(gain),
      unrealisedGainPct: gainCost > 0 ? round((gain / gainCost) * 100, 2) : null,
      gainBasisCostInr: round(gainCost),
      allocationByType: [...byType.values()].map(share).sort((a, b) => b.valueInr - a.valueInr),
      allocationByAccount: [...byAccount.values()].map(share).sort((a, b) => b.valueInr - a.valueInr),
      latestPriceAsOf: latest,
      oldestPriceAsOf: oldest,
      lastPriceRefresh: lr
        ? {
            refreshedAt: lr.refreshed_at,
            navAsOf: lr.nav_as_of,
            updated: lr.updated_count,
            notFound: lr.not_found_count,
            source: 'amfi',
          }
        : null,
    });
  }),
);

export default router;
