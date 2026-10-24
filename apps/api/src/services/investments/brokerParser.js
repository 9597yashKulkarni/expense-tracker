/**
 * Broker holdings export (CSV / XLSX rows) -> holdings.
 *
 * Header-driven: find the header row by synonyms (Zerodha Console / Kite, Groww, Upstox,
 * ICICI Direct, HDFC Securities, generic "name, ISIN/symbol, quantity, price"), then map each
 * row. Pure functions over arrays-of-arrays, so they are fixture-tested without files.
 */
import {
  importKeyFor,
  inferHoldingType,
  isIsin,
  parseNumber,
  round,
} from './common.js';

function norm(h) {
  return String(h ?? '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

const SYNONYMS = {
  name: ['stock name', 'company name', 'security name', 'scrip name', 'instrument name', 'name', 'scrip', 'stock', 'security', 'company', 'instrument'],
  symbol: ['symbol', 'stock symbol', 'trading symbol', 'ticker', 'scrip symbol', 'scrip code', 'instrument'],
  isin: ['isin', 'isin code', 'isin no', 'isin number'],
  qty: [
    'quantity available', 'qty', 'quantity', 'net qty', 'net quantity', 'total quantity', 'total qty',
    'holding qty', 'holding quantity', 'available quantity', 'available qty', 'balance qty', 'free qty', 'units',
  ],
  pledged: ['quantity pledged margin', 'quantity pledged loan', 'quantity pledged'],
  avg: [
    'avg cost', 'average price', 'average buy price', 'average cost price', 'avg price', 'avg buy price',
    'average cost', 'buy avg', 'buy average', 'avg buy', 'average price rs', 'avg cost price', 'purchase price',
  ],
  price: [
    'ltp', 'previous closing price', 'closing price', 'close price', 'current market price', 'market price',
    'cmp', 'last price', 'current price', 'prev close', 'market rate', 'nav', 'price', 'unit price', 'rate',
  ],
  cost: ['invested', 'buy value', 'value at cost', 'invested value', 'total cost', 'investment value', 'cost value', 'total investment', 'purchase value', 'cost'],
  value: ['cur val', 'closing value', 'value at market price', 'current value', 'market value', 'present value', 'value at market', 'current val', 'valuation'],
};

/**
 * Column index per field for a candidate header row, or null when it doesn't look like a
 * holdings table (needs a name/symbol/ISIN column and a quantity column).
 */
export function mapHeader(cells) {
  const cols = cells.map(norm);
  const find = (list, { exact = true } = {}) => {
    for (const syn of list) {
      const idx = cols.findIndex((c) => (exact ? c === syn : c.includes(syn)));
      if (idx >= 0) return idx;
    }
    return -1;
  };
  const used = new Set();
  const take = (idx) => {
    if (idx >= 0) used.add(idx);
    return idx;
  };
  const isin = take(find(SYNONYMS.isin));
  const qty = take(find(SYNONYMS.qty));
  const avg = take(find(SYNONYMS.avg));
  const price = take(find(SYNONYMS.price));
  const cost = take(find(SYNONYMS.cost));
  const value = take(find(SYNONYMS.value));
  let name = -1;
  for (const syn of SYNONYMS.name) {
    const idx = cols.findIndex((c, i) => c === syn && !used.has(i));
    if (idx >= 0) {
      name = idx;
      break;
    }
  }
  let symbol = -1;
  for (const syn of SYNONYMS.symbol) {
    const idx = cols.findIndex((c, i) => c === syn && i !== name);
    if (idx >= 0) {
      symbol = idx;
      break;
    }
  }
  if (name < 0 && symbol >= 0) name = symbol;
  const pledgedCols = cols
    .map((c, i) => (c.startsWith('quantity pledged') ? i : -1))
    .filter((i) => i >= 0);
  if (qty < 0 || (name < 0 && isin < 0 && symbol < 0)) return null;
  return { name, symbol, isin, qty, avg, price, cost, value, pledged: pledgedCols };
}

function findHeaderRow(rows) {
  const limit = Math.min(rows.length, 60);
  for (let i = 0; i < limit; i += 1) {
    const cells = rows[i] || [];
    if (cells.filter((c) => String(c ?? '').trim() !== '').length < 3) continue;
    const map = mapHeader(cells);
    if (map && (map.avg >= 0 || map.price >= 0 || map.value >= 0 || map.cost >= 0)) {
      return { index: i, map };
    }
  }
  return null;
}

export function detectBroker(headerCells, preambleText = '') {
  const cols = headerCells.map(norm);
  const pre = norm(preambleText);
  if (/zerodha|kite|console/.test(pre)) return 'zerodha';
  if (/groww/.test(pre)) return 'groww';
  if (/upstox/.test(pre)) return 'upstox';
  if (/icici direct|icicidirect/.test(pre)) return 'icici_direct';
  if (/hdfc securities/.test(pre)) return 'hdfc_securities';
  if (cols.includes('quantity available') || (cols.includes('instrument') && cols.includes('cur val'))) return 'zerodha';
  if (cols.includes('stock name') && cols.includes('average buy price')) return 'groww';
  if (cols.includes('stock symbol') && cols.includes('value at market price')) return 'icici_direct';
  return 'other';
}

export const BROKER_LABELS = {
  zerodha: 'Zerodha',
  groww: 'Groww',
  upstox: 'Upstox',
  icici_direct: 'ICICI Direct',
  hdfc_securities: 'HDFC Securities',
  other: 'Broker',
};

const TOTAL_ROW = /^(total|grand total|sub ?total|net|summary|equity|mutual funds?)$/i;

/**
 * @param {unknown[][]} rows  sheet as arrays of cells
 * @returns {{holdings: object[], broker: string, warnings: string[], skipped: number} | null}
 *   null when no holdings table was found in the sheet
 */
export function parseBrokerRows(rows, { brokerHint, today = new Date().toISOString().slice(0, 10) } = {}) {
  const found = findHeaderRow(rows);
  if (!found) return null;
  const { index, map } = found;
  const preamble = rows
    .slice(0, index)
    .flat()
    .map((c) => String(c ?? ''))
    .join(' ');
  const broker = brokerHint && brokerHint !== 'auto' ? brokerHint : detectBroker(rows[index], preamble);
  const warnings = [];
  const holdings = [];
  let skipped = 0;
  let pledgedUsed = false;

  for (let r = index + 1; r < rows.length; r += 1) {
    const row = rows[r] || [];
    const cell = (i) => (i >= 0 ? row[i] : undefined);
    const text = (i) => String(cell(i) ?? '').trim();
    if (row.every((c) => String(c ?? '').trim() === '')) continue;

    const rawIsin = text(map.isin).toUpperCase();
    const isin = isIsin(rawIsin) ? rawIsin : null;
    const symbol = map.symbol >= 0 ? text(map.symbol) : '';
    const name = text(map.name) || symbol || isin || '';
    if (!name || TOTAL_ROW.test(name)) {
      skipped += 1;
      continue;
    }
    let qty = parseNumber(cell(map.qty));
    if (qty == null) {
      skipped += 1;
      continue;
    }
    for (const pi of map.pledged) {
      const p = parseNumber(cell(pi));
      if (p) {
        qty += p;
        pledgedUsed = true;
      }
    }
    if (qty <= 0) {
      skipped += 1;
      continue;
    }

    const avg = parseNumber(cell(map.avg));
    const costCol = parseNumber(cell(map.cost));
    const valueCol = parseNumber(cell(map.value));
    let price = parseNumber(cell(map.price));
    if ((price == null || price <= 0) && valueCol != null && valueCol > 0) price = round(valueCol / qty, 4);
    const cost = costCol != null && costCol > 0 ? costCol : avg != null && avg > 0 ? round(avg * qty) : null;

    const holdingType = inferHoldingType({ isin, name, hasFolio: false });
    holdings.push({
      name,
      isin,
      symbol: symbol || null,
      holdingType: holdingType === 'other' ? 'stock' : holdingType,
      quantity: round(qty, 6),
      unitPriceInr: price != null && price > 0 ? price : null,
      priceAsOf: price != null && price > 0 ? today : null,
      costValueInr: cost,
      marketValueInr: price != null && price > 0 ? round(price * qty) : null,
      amcOrBroker: BROKER_LABELS[broker] || null,
      folioOrClientId: null,
      section: 'demat',
      importKey: importKeyFor({
        holdingType,
        isin,
        symbol: symbol && !isin ? symbol : null,
        name,
        folio: null,
      }),
    });
  }
  if (pledgedUsed) warnings.push('Pledged quantities were added to the available quantity');
  if (!holdings.length) warnings.push('The table had a header but no holdings rows');
  return { holdings, broker, warnings, skipped };
}

/**
 * Parse every sheet of a workbook (already read to arrays), skipping a 'Combined' sheet when
 * Equity / Mutual Funds sheets exist (Zerodha Console repeats the same rows there).
 * @param {{name: string, rows: unknown[][]}[]} sheets
 */
export function parseBrokerWorkbook(sheets, opts = {}) {
  const parsed = [];
  for (const sheet of sheets) {
    const res = parseBrokerRows(sheet.rows, opts);
    if (res) parsed.push({ ...res, sheetName: sheet.name });
  }
  if (!parsed.length) return null;
  const usable =
    parsed.length > 1 ? parsed.filter((p) => !/combined/i.test(p.sheetName)) : parsed;
  const chosen = usable.length ? usable : parsed;
  const byKey = new Map();
  for (const p of chosen) {
    for (const h of p.holdings) byKey.set(h.importKey, h);
  }
  return {
    holdings: [...byKey.values()],
    broker: chosen[0].broker,
    warnings: chosen.flatMap((p) => p.warnings),
    skipped: chosen.reduce((n, p) => n + p.skipped, 0),
    sheets: chosen.map((p) => p.sheetName),
  };
}
