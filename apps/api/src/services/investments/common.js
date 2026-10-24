const MONTHS = {
  jan: '01', feb: '02', mar: '03', apr: '04', may: '05', jun: '06',
  jul: '07', aug: '08', sep: '09', oct: '10', nov: '11', dec: '12',
};

export const ISIN_RE = /\bIN[A-Z0-9]{9}\d\b/;

export function isIsin(value) {
  return typeof value === 'string' && /^IN[A-Z0-9]{9}\d$/.test(value.trim().toUpperCase());
}

/**
 * Tolerant number parser for statement cells: "1,23,456.70", "Rs. 450", "(1,200.50)" (negative),
 * "1200 Cr", "-12.5". Returns null when nothing numeric is found.
 */
export function parseNumber(raw) {
  if (raw == null) return null;
  if (typeof raw === 'number') return Number.isFinite(raw) ? raw : null;
  let s = String(raw).trim();
  if (!s || /^(-+|n\/?a|nil|--)$/i.test(s)) return null;
  let negative = false;
  if (/^\(.*\)$/.test(s)) {
    negative = true;
    s = s.slice(1, -1);
  }
  s = s.replace(/(?:rs\.?|inr|₹)/gi, '').replace(/[,\s]/g, '');
  if (s.startsWith('-')) {
    negative = !negative;
    s = s.slice(1);
  }
  if (!/^\d*\.?\d+$/.test(s) && !/^\d+\.$/.test(s)) return null;
  const n = parseFloat(s);
  if (!Number.isFinite(n)) return null;
  return negative ? -n : n;
}

/** "31-Dec-2023", "31 Dec 2023", "31/12/2023", "2023-12-31" -> "2023-12-31" (or null). */
export function parseDateLoose(raw) {
  if (!raw) return null;
  if (raw instanceof Date && !Number.isNaN(raw.getTime())) {
    return raw.toISOString().slice(0, 10);
  }
  const s = String(raw).trim();
  let m = s.match(/^(\d{4})-(\d{2})-(\d{2})/);
  if (m) return `${m[1]}-${m[2]}-${m[3]}`;
  m = s.match(/^(\d{1,2})[-\s/]([A-Za-z]{3})[A-Za-z]*[-\s/,]*(\d{4})$/);
  if (m) {
    const mon = MONTHS[m[2].toLowerCase()];
    if (mon) return `${m[3]}-${mon}-${m[1].padStart(2, '0')}`;
  }
  m = s.match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$/);
  if (m) return `${m[3]}-${m[2].padStart(2, '0')}-${m[1].padStart(2, '0')}`;
  return null;
}

/** Lower-case, punctuation-free, single-spaced name for fuzzy equality. */
export function normalizeName(name) {
  return String(name || '')
    .toLowerCase()
    .replace(/&/g, ' and ')
    .replace(/\([^)]*\)/g, ' ')
    .replace(/[^a-z0-9]+/g, ' ')
    .replace(/\b(?:the|option|plan)\b/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function normalizeFolio(folio) {
  return String(folio || '').replace(/\s+/g, '').toUpperCase();
}

/**
 * Identity of a holding row for idempotent re-imports (see migration 006).
 */
export function importKeyFor({ holdingType, isin, symbol, name, folio }) {
  const f = normalizeFolio(folio);
  if (holdingType === 'mutual_fund' && f) {
    return isin ? `${isin}|${f}` : `name:${normalizeName(name)}|${f}`;
  }
  if (isin) return isin;
  if (symbol) return `sym:${String(symbol).trim().toUpperCase()}`;
  return `name:${normalizeName(name)}`;
}

export function inferHoldingType({ isin, name, hasFolio }) {
  const n = String(name || '').toUpperCase();
  const code = String(isin || '').toUpperCase();
  if (/\bETF\b|BEES|EXCHANGE TRADED/.test(n)) return 'etf';
  if (/\bSGB\b|GOLD BOND|\bNCD\b|DEBENTURE|\bBOND\b|G-?SEC|GOVT|GOVERNMENT SEC/.test(n)) return 'bond';
  if (code.startsWith('INF')) return hasFolio === false && /ETF/.test(n) ? 'etf' : 'mutual_fund';
  if (/^IN0/.test(code)) return 'bond';
  if (code.startsWith('INE')) return 'stock';
  return 'other';
}

export function round(n, dp = 2) {
  const f = 10 ** dp;
  return Math.round((n + Number.EPSILON) * f) / f;
}

export function istToday() {
  return new Date(Date.now() + 5.5 * 3600 * 1000).toISOString().slice(0, 10);
}

/** Stored type, else a best guess from the ISIN kept in symbol_or_isin (old manual rows). */
export function effectiveHoldingType(row) {
  if (row.holding_type) return row.holding_type;
  const code = row.isin || (isIsin(row.symbol_or_isin) ? row.symbol_or_isin : null);
  return code ? inferHoldingType({ isin: code, name: row.name }) : 'other';
}
