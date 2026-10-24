/**
 * Consolidated Account Statement (CAS) text -> holdings.
 *
 * Pure functions: text in, rows out. Two families are supported:
 *  - CAMS / KFintech CAS ("Folio No", "Closing Unit Balance", "NAV on <date>", ...)
 *  - NSDL / CDSL demat CAS (holdings tables keyed by ISIN, plus the mutual-fund folio section)
 *
 * The layouts are parsed by labels / ISIN anchors and validated arithmetically
 * (units x price = value) rather than by fixed column positions, because the PDF text order
 * differs between statement versions. Transactions are ignored (closing balances only).
 *
 * @typedef {Object} CasHolding
 * @property {string} name
 * @property {string|null} isin
 * @property {'mutual_fund'|'stock'|'etf'|'bond'|'other'} holdingType
 * @property {number} quantity
 * @property {number|null} unitPriceInr
 * @property {string|null} priceAsOf        YYYY-MM-DD of the NAV / price in the statement
 * @property {number|null} costValueInr
 * @property {number|null} marketValueInr
 * @property {string|null} amcOrBroker
 * @property {string|null} folioOrClientId
 * @property {string} section               'mf' | 'demat' (decides the default account kind)
 * @property {string} importKey
 */
import {
  importKeyFor,
  inferHoldingType,
  normalizeName,
  parseDateLoose,
  parseNumber,
  round,
} from './common.js';

const ISIN_G = /\bIN[A-Z0-9]{9}\d\b/;
const DATE_PAT = '\\d{1,2}[-\\s][A-Za-z]{3}[-\\s]\\d{4}';
const MONEY_PAT = '(?:INR|Rs\\.?|₹)?\\s*(-?[\\d,]+(?:\\.\\d+)?)';

export function detectCasType(text) {
  const t = text || '';
  if (/Closing\s+Unit\s+Balance/i.test(t) && /Folio\s*No/i.test(t)) return 'cams_kfintech';
  if (/\bNSDL\b|\bCDSL\b|National\s+Securities\s+Depository|Central\s+Depository/i.test(t) && ISIN_G.test(t)) {
    return 'nsdl_cdsl';
  }
  if (/Folio\s*No/i.test(t) && /ISIN/i.test(t)) return 'cams_kfintech';
  if (ISIN_G.test(t) && /Demat|Depository|Holding/i.test(t)) return 'nsdl_cdsl';
  return 'unknown';
}

/**
 * @param {string} text
 * @returns {{type: string, holdings: CasHolding[], periodFrom: string|null, periodTo: string|null, warnings: string[]}}
 */
export function parseCasText(text) {
  const body = String(text || '').replace(/\r/g, '');
  const type = detectCasType(body);
  const period = parsePeriod(body);
  let result;
  if (type === 'cams_kfintech') result = parseCamsKfintech(body, period);
  else if (type === 'nsdl_cdsl') result = parseDepositoryCas(body, period);
  else result = { holdings: [], warnings: ['Could not recognise this as a CAMS/KFintech or NSDL/CDSL statement'] };
  return {
    type,
    holdings: mergeDuplicates(result.holdings),
    periodFrom: period.from,
    periodTo: period.to,
    warnings: result.warnings,
  };
}

function parsePeriod(text) {
  const m = text.match(new RegExp(`(${DATE_PAT})\\s*(?:To|-|–)\\s*(${DATE_PAT})`, 'i'));
  if (m) return { from: parseDateLoose(m[1]), to: parseDateLoose(m[2]) };
  const asOn = text.match(new RegExp(`(?:as\\s+on|as\\s+of)\\s*:?\\s*(${DATE_PAT})`, 'i'));
  return { from: null, to: asOn ? parseDateLoose(asOn[1]) : null };
}

function mergeDuplicates(rows) {
  const byKey = new Map();
  for (const row of rows) {
    const prev = byKey.get(row.importKey);
    if (!prev) {
      byKey.set(row.importKey, { ...row });
      continue;
    }
    prev.quantity = round(prev.quantity + row.quantity, 6);
    if (prev.costValueInr != null && row.costValueInr != null) {
      prev.costValueInr = round(prev.costValueInr + row.costValueInr);
    } else if (row.costValueInr != null && prev.costValueInr == null) {
      prev.costValueInr = row.costValueInr;
    }
    if (prev.marketValueInr != null && row.marketValueInr != null) {
      prev.marketValueInr = round(prev.marketValueInr + row.marketValueInr);
    }
  }
  return [...byKey.values()];
}

/* ------------------------------------------------------------------ CAMS / KFintech */

const FOLIO_RE = /Folio\s*No\.?\s*[:\-]?\s*(\d[\w]*(?:\s*\/\s*\w+)?)/i;
const AMC_RE = /^([A-Za-z][A-Za-z0-9 &.'()-]{2,80}?(?:Mutual\s+Fund|\bMF\b))\s*$/i;

function cleanSchemeName(raw) {
  let s = String(raw || '')
    .replace(/\((?:Non-?\s*Demat|Demat)\)/gi, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .replace(/[-–\s]+$/g, '')
    .trim();
  // Leading RTA scheme code: "P8087-Name" (has a digit) or "AXISBLUE-GR - Name" (spaced hyphen).
  const spaced = s.match(/^([A-Z0-9]{2,14}(?:-[A-Z0-9]{1,6})?)\s+-\s+([A-Za-z].*)$/);
  const tight = s.match(/^([A-Za-z0-9]{2,14})-([A-Za-z].*)$/);
  if (spaced) s = spaced[2].trim();
  else if (tight && /\d/.test(tight[1])) s = tight[2].trim();
  return s;
}

function parseCamsKfintech(text, period) {
  const lines = text
    .split('\n')
    .map((l) => l.trim())
    .filter(Boolean);
  const warnings = [];
  /** @type {CasHolding[]} */
  const holdings = [];

  let amc = null;
  let folio = null;
  let cur = null;
  let prevLine = '';

  const finish = () => {
    if (!cur) return;
    const block = cur.lines.join(' ');
    const closing = block.match(/Closing\s+Unit\s+Balance\s*:?\s*(-?[\d,]+(?:\.\d+)?)/i);
    if (!closing) {
      warnings.push(`No closing unit balance found for ${cur.name || cur.isin}`);
      cur = null;
      return;
    }
    const units = parseNumber(closing[1]);
    const nav = block.match(new RegExp(`NAV\\s+on\\s+(${DATE_PAT})\\s*:?\\s*${MONEY_PAT}`, 'i'));
    const cost = block.match(new RegExp(`Total\\s+Cost\\s+Value\\s*:?\\s*${MONEY_PAT}`, 'i'));
    const market = block.match(new RegExp(`Market\\s+Value\\s+on\\s+(${DATE_PAT})\\s*:?\\s*${MONEY_PAT}`, 'i'));
    let price = nav ? parseNumber(nav[2]) : null;
    const marketValue = market ? parseNumber(market[2]) : null;
    const priceDate = parseDateLoose(nav?.[1] || market?.[1]) || period.to;
    if ((price == null || price <= 0) && marketValue != null && units > 0) {
      price = round(marketValue / units, 4);
    }
    const costValue = cost ? parseNumber(cost[1]) : null;
    holdings.push({
      name: cur.name,
      isin: cur.isin,
      holdingType: 'mutual_fund',
      quantity: units,
      unitPriceInr: price != null && price > 0 ? price : null,
      priceAsOf: priceDate,
      costValueInr: costValue && costValue > 0 ? costValue : null,
      marketValueInr: marketValue,
      amcOrBroker: amc,
      folioOrClientId: cur.folio,
      section: 'mf',
      importKey: importKeyFor({
        holdingType: 'mutual_fund',
        isin: cur.isin,
        name: cur.name,
        folio: cur.folio,
      }),
    });
    cur = null;
  };

  for (const line of lines) {
    const folioMatch = line.match(FOLIO_RE);
    if (folioMatch) {
      finish();
      folio = folioMatch[1].replace(/\s+/g, '');
      prevLine = line;
      continue;
    }
    if (!/\d/.test(line) && !/:/.test(line) && AMC_RE.test(line)) {
      finish();
      amc = line.replace(/\s+/g, ' ').trim();
      prevLine = line;
      continue;
    }
    const isinMatch = line.match(/ISIN\s*:?\s*(IN[A-Z0-9]{9}\d)/i);
    if (isinMatch) {
      finish();
      const before = line.slice(0, isinMatch.index);
      let namePart = before;
      if (!/[A-Za-z]{4}/.test(before.replace(/Advisor|Registrar/gi, ''))) namePart = prevLine;
      const registrar = line.match(/Registrar\s*:?\s*([A-Za-z]+)/i);
      cur = {
        isin: isinMatch[1].toUpperCase(),
        name: cleanSchemeName(namePart),
        folio,
        registrar: registrar?.[1] || null,
        lines: [line.slice(isinMatch.index)],
      };
      prevLine = line;
      continue;
    }
    if (cur) cur.lines.push(line);
    prevLine = line;
  }
  finish();
  if (!holdings.length) warnings.push('No mutual-fund schemes found in this statement');
  return { holdings, warnings };
}

/* ------------------------------------------------------------------ NSDL / CDSL */

const NUM_TOKEN = /^\(?-?[\d,]*\.?\d+\)?$/;

function approxEqual(product, target) {
  return Math.abs(product - target) <= Math.max(1, Math.abs(target) * 0.005);
}

/**
 * Find (quantity, price, value) and optionally (quantity, avg cost, total cost) among the numeric
 * cells of a holdings row by checking quantity x price ~= value.
 * @param {number[]} nums
 */
export function solveHoldingNumbers(nums) {
  for (let k = nums.length - 1; k >= 2; k -= 1) {
    for (let j = k - 1; j >= 1; j -= 1) {
      for (let i = 0; i < j; i += 1) {
        if (nums[i] > 0 && nums[j] > 0 && nums[k] > 0 && approxEqual(nums[i] * nums[j], nums[k])) {
          let cost = null;
          for (let k2 = j - 1; k2 >= 2; k2 -= 1) {
            for (let j2 = k2 - 1; j2 > i; j2 -= 1) {
              if (nums[j2] > 0 && nums[k2] > 0 && approxEqual(nums[i] * nums[j2], nums[k2])) {
                cost = nums[k2];
                break;
              }
            }
            if (cost != null) break;
          }
          return { quantity: nums[i], price: nums[j], value: nums[k], cost, verified: true };
        }
      }
    }
  }
  return null;
}

function tokensOf(s) {
  return s
    .split(/\s+/)
    .map((t) => t.replace(/#+$/g, ''))
    .filter((t) => t !== '');
}

function parseDepositoryCas(text, period) {
  const lines = text
    .split('\n')
    .map((l) => l.trim())
    .filter(Boolean);
  const warnings = [];
  /** @type {CasHolding[]} */
  const holdings = [];

  let dp = null;
  let client = null;
  let mfSection = false;

  for (let li = 0; li < lines.length; li += 1) {
    const line = lines[li];

    const dpName = line.match(/DP\s*Name\s*:?\s*(.+?)(?=\s{2,}|\s+DP\s*ID|\s+Client|\s+BO\s*ID|$)/i);
    if (dpName) {
      dp = dpName[1].trim();
      client = null;
    }
    const bo = line.match(/BO\s*ID\s*:?\s*(\d{12,16})/i);
    const cl = line.match(/Client\s*ID\s*:?\s*(\d{6,})/i);
    if (bo) client = bo[1];
    else if (cl) {
      const dpId = line.match(/DP\s*ID\s*:?\s*(IN\d+|\d+)/i);
      client = dpId && /^\d+$/.test(cl[1]) && dpId[1].startsWith('IN') ? `${dpId[1]}${cl[1]}` : cl[1];
    }
    if (/^Mutual\s+Fund\s+Folios?\b/i.test(line)) mfSection = true;
    else if (/Demat\s+Account|Equities\s*\(E\)|Corporate\s+Bonds|Government\s+Securities|Holding\s+Statement/i.test(line) && !ISIN_G.test(line)) {
      mfSection = false;
    }

    const isinMatch = line.match(ISIN_G);
    if (!isinMatch) continue;
    if (/^ISIN\b/i.test(line) && !/\d{2,}/.test(line.replace(isinMatch[0], ''))) continue;

    const isin = isinMatch[0];
    const after = line.slice(isinMatch.index + isin.length).trim();
    const tokens = tokensOf(after);
    let nameEnd = tokens.findIndex((t) => NUM_TOKEN.test(t) && /[.]/.test(t));
    if (nameEnd < 0) nameEnd = tokens.findIndex((t, idx) => idx > 0 && NUM_TOKEN.test(t) && !/^\d{5,}$/.test(t));
    if (nameEnd < 0) nameEnd = tokens.length;
    const nameTokens = tokens.slice(0, nameEnd);
    let numTokens = tokens.slice(nameEnd);
    if (numTokens.filter((t) => NUM_TOKEN.test(t)).length < 2 && li + 1 < lines.length) {
      const next = tokensOf(lines[li + 1]);
      if (next.length && next.every((t) => NUM_TOKEN.test(t) || /^-+$/.test(t))) {
        numTokens = numTokens.concat(next);
      }
    }
    const nums = numTokens.filter((t) => NUM_TOKEN.test(t)).map(parseNumber).filter((n) => n != null);
    if (nums.length < 2) {
      warnings.push(`Could not read the numbers for ${isin}`);
      continue;
    }

    let folio = null;
    const folioIdx = nameTokens.map((t) => /^\d{4,}(?:\/\d+)?$/.test(t)).lastIndexOf(true);
    let nameWords = nameTokens;
    if (folioIdx >= 0 && isin.startsWith('INF')) {
      folio = nameTokens[folioIdx];
      nameWords = nameTokens.filter((_, idx) => idx !== folioIdx);
    }
    const name = nameWords
      .join(' ')
      .replace(/\b(?:NOT\s+AVAILABLE|N\/A)\b\s*$/i, '')
      .replace(/\s+/g, ' ')
      .trim();

    let solved = solveHoldingNumbers(nums);
    if (!solved) {
      const quantity = nums[0];
      const value = nums[nums.length - 1];
      solved = {
        quantity,
        value,
        price: quantity > 0 ? round(value / quantity, 4) : null,
        cost: null,
        verified: false,
      };
      warnings.push(`Quantity x price did not match value for ${isin}; used first and last numbers`);
    }

    const isMfFolio = isin.startsWith('INF') && (folio != null || mfSection);
    const holdingType = isMfFolio
      ? 'mutual_fund'
      : inferHoldingType({ isin, name, hasFolio: false });
    const row = {
      name: name || isin,
      isin,
      holdingType,
      quantity: solved.quantity,
      unitPriceInr: solved.price,
      priceAsOf: period.to,
      costValueInr: solved.cost && solved.cost > 0 ? solved.cost : null,
      marketValueInr: solved.value,
      amcOrBroker: isMfFolio ? null : dp,
      folioOrClientId: isMfFolio ? folio : client,
      section: isMfFolio ? 'mf' : 'demat',
      importKey: importKeyFor({
        holdingType,
        isin,
        name,
        folio: isMfFolio ? folio : null,
      }),
    };
    holdings.push(row);
  }
  if (!holdings.length) warnings.push('No holdings found in this statement');
  return { holdings, warnings };
}

export { normalizeName };
