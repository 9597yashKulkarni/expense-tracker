import { normalizeDate, isPlausibleTxnAmount, directionFromText } from './rowUtils.js';
import { payeeFromNarration } from './narration.js';

/**
 * Shared "balance-chain table parser" for bank statements whose table ends in
 * [Withdrawal | Deposit] + Balance columns (HDFC, ICICI, SBI, Axis, Kotak).
 *
 * PDF text extraction either keeps columns apart ("1,500.00 51,234.12") or glues them
 * ("1,500.0051,234.12", narration digits included). Every number at the end of a row is therefore
 * treated as a *candidate*; the running balance decides which candidate is the real amount
 * (|balance - previousBalance| must equal the amount to the paisa). When no candidate fits, the
 * balance movement itself is the amount (same idea as scbParser.extractFromBalanceMovement).
 */

export const PARSER_VERSION = 2;

const AMOUNT_RE = /^(?:\d{1,3}(?:,\d{2,3})*,\d{3}|\d+)\.\d{2}$/;
const DATE_END_RE = /\d{2}[/-]\d{2}[/-](?:(?:19|20)\d{2}|\d{2})$/;

const MONTHS = 'Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec';
/** One date token. Numeric dates are zero padded (dd/mm/yy[yy]); text dates are "1 Apr 2023" / "01-Apr-2023". */
export const DATE_TOKEN =
  `(?:\\d{2}[/-]\\d{2}[/-](?:(?:19|20)\\d{2}|\\d{2})|\\d{1,2}[ /-]?(?:${MONTHS})[a-z]*[ /,-]*\\d{4})`;

const toCents = (n) => Math.round(n * 100);
const numFrom = (s) => parseFloat(String(s).replace(/,/g, ''));

/** All suffixes of `text` that read as an amount. Unambiguous (delimited) candidates come first. */
export function suffixAmountCandidates(text, { allowZero = false } = {}) {
  const s = text.replace(/\s+$/, '');
  /** @type {{ val: number, raw: string, start: number, boundary: boolean }[]} */
  const out = [];
  const minStart = Math.max(0, s.length - 26);
  for (let i = minStart; i < s.length - 3; i++) {
    if (!/\d/.test(s[i])) continue;
    const raw = s.slice(i);
    if (!AMOUNT_RE.test(raw) || /^0\d/.test(raw)) continue;
    const val = numFrom(raw);
    if (!Number.isFinite(val) || (!allowZero && val <= 0)) continue;
    const before = s.slice(0, i);
    const boundary = i === 0 || !/[\d,./]/.test(s[i - 1]) || DATE_END_RE.test(before);
    out.push({ val, raw, start: i, boundary });
  }
  return [...out.filter((c) => c.boundary), ...out.filter((c) => !c.boundary)];
}

/** "1,500.00(Dr)" / "1,500.00 Cr" -> marker + text without it. */
export function stripMarker(text) {
  const m = text.match(/(?<=\d)\s*\(?\s*(Cr|Dr)\s*\)?\.?\s*$/i);
  if (!m) return { text: text.replace(/\s+$/, ''), marker: null };
  return {
    text: text.slice(0, m.index).replace(/\s+$/, ''),
    marker: m[1].toLowerCase() === 'cr' ? 'credit' : 'debit',
  };
}

function stripZeroToken(rest) {
  const spaced = rest.match(/(?<![\d.,])0\.00\s*$/);
  if (spaced) return rest.slice(0, spaced.index).replace(/\s+$/, '');
  const glued = rest.match(/(?<=\.\d{2})0\.00\s*$/);
  if (glued) return rest.slice(0, glued.index);
  const dash = rest.match(/\s-\s*$/);
  if (dash) return rest.slice(0, dash.index);
  return null;
}

function amountVariants(rest) {
  const variants = [rest.replace(/\s+$/, '')];
  const z = stripZeroToken(variants[0]);
  if (z !== null) variants.unshift(z);
  return variants.map((base) => {
    const { text, marker } = stripMarker(base);
    return { base: text, marker, cands: suffixAmountCandidates(text) };
  });
}

/**
 * Read [amount] + balance from the end of `text`.
 * @param {string} text row text without the leading date(s)
 * @param {number|null} prev running balance before this row (null = unknown)
 * @param {{ junkTail?: RegExp, exactOnly?: boolean }} [opts]
 * @returns {null | { amount: number|null, balance: number, direction: 'debit'|'credit'|null,
 *   method: 'chain'|'movement'|'printed'|'column'|'balance-only', desc: string }}
 */
export function resolveTail(text, prev, opts = {}) {
  let t = text.replace(/\s+$/, '');
  if (opts.junkTail) t = t.replace(opts.junkTail, '');
  const bm = stripMarker(t);
  const balCands = suffixAmountCandidates(bm.text, { allowZero: true });
  if (!balCands.length) return null;
  const sign = bm.marker === 'debit' ? -1 : 1;
  const prevC = prev == null ? null : toCents(prev);

  const withVariants = balCands.map((b) => ({
    b,
    variants: amountVariants(bm.text.slice(0, b.start)),
  }));

  if (prevC != null) {
    for (const { b, variants } of withVariants) {
      const balC = toCents(b.val * sign);
      const deltaC = Math.abs(balC - prevC);
      if (deltaC === 0) continue;
      for (const v of variants) {
        const hit = v.cands.find((a) => toCents(a.val) === deltaC);
        if (hit) {
          return {
            amount: hit.val,
            balance: b.val * sign,
            direction: balC > prevC ? 'credit' : 'debit',
            method: 'chain',
            desc: v.base.slice(0, hit.start),
          };
        }
      }
    }
    if (opts.exactOnly) return null;

    const near = [...withVariants].sort((x, y) => {
      if (x.b.boundary !== y.b.boundary) return x.b.boundary ? -1 : 1;
      return Math.abs(toCents(x.b.val * sign) - prevC) - Math.abs(toCents(y.b.val * sign) - prevC);
    })[0];
    const balC = toCents(near.b.val * sign);
    const deltaC = Math.abs(balC - prevC);
    const direction = balC > prevC ? 'credit' : 'debit';
    const v = near.variants.find((x) => x.cands.some((c) => c.boundary)) ?? near.variants[0];
    const printed = v.cands.find((c) => c.boundary);
    if (deltaC === 0) {
      return { amount: null, balance: near.b.val * sign, direction: null, method: 'balance-only', desc: v.base };
    }
    if (printed) {
      return {
        amount: printed.val,
        balance: near.b.val * sign,
        direction: v.marker ?? direction,
        method: 'printed',
        desc: v.base.slice(0, printed.start),
      };
    }
    return {
      amount: deltaC / 100,
      balance: near.b.val * sign,
      direction,
      method: 'movement',
      desc: v.base,
    };
  }

  const first = withVariants[0];
  const v = first.variants.find((x) => x.cands.some((c) => c.boundary)) ?? first.variants[0];
  const a = v.cands.find((c) => c.boundary) ?? v.cands[0];
  if (!a) {
    return { amount: null, balance: first.b.val * sign, direction: null, method: 'balance-only', desc: v.base };
  }
  return {
    amount: a.val,
    balance: first.b.val * sign,
    direction: v.marker,
    method: 'column',
    desc: v.base.slice(0, a.start),
  };
}

const CREDIT_HINT =
  /\b(?:salary|refund|reversal|interest|int\.?\s*pd|cashback|dividend|deposit|received|credited|credit)\b|^(?:BY|CR)\b|NEFT\s*CR|\bUPI[-/]?CR\b|\bCR\b/i;

export function guessDirection(desc) {
  if (CREDIT_HINT.test(desc || '')) return 'credit';
  return directionFromText(desc, '');
}

const OPENING_RE =
  /^\W*(?:opening\s*bal(?:ance)?|balance\s*(?:b\/?f|brought\s*forward|forward|c\/?f|carried\s*forward)|(?:bal\s*)?b\/?f\b|brought\s*forward|balance\s*b\/?d)/i;

const PAGE_NOISE =
  /^(?:page\s*(?:no\.?)?\s*[:.]?\s*\d+|\d+\s*(?:of|\/)\s*\d+$|\*{3,}|-{4,}|_{4,}|this is a (?:computer|system)[- ]generated|registered office|customer care|toll free|www\.)/i;

function compact(s) {
  return s.toLowerCase().replace(/[^a-z0-9]/g, '');
}

/** True when a line looks like the repeated table header ("Date Narration Chq./Ref.No. ..."). */
export function isHeaderLine(line, headerTokens) {
  const c = compact(line);
  if (headerTokens.includes(c)) return true;
  let hits = 0;
  for (const tok of headerTokens) if (c.includes(tok)) hits += 1;
  return hits >= Math.min(3, headerTokens.length);
}

/**
 * Detect the start of a row. Returns the booked date, the text after the leading date(s)/serial.
 * @param {string} line
 * @param {BankFormat} cfg
 */
export function matchRowStart(line, cfg) {
  const lead = cfg.serial ? '(?:(\\d{1,5})\\s*)?' : '()';
  const re = new RegExp(`^${lead}(${DATE_TOKEN})(?:\\s*(${DATE_TOKEN}))?`, 'i');
  const m = line.match(re);
  if (!m) return null;
  const serial = m[1] ? Number(m[1]) : null;
  const first = m[2];
  const second = m[3] ?? null;
  const preferSecond = cfg.serial && serial != null && second;
  let bookedRaw = preferSecond ? second : first;
  let bookedAt = normalizeDate(bookedRaw);
  if (!bookedAt) {
    bookedAt = normalizeDate(first);
    bookedRaw = first;
  }
  if (!bookedAt) return null;
  return { bookedAt, serial, rest: line.slice(m[0].length).trim(), leadLength: m[0].length };
}

/**
 * Split statement text into row chunks (date line + continuation lines) and opening-balance markers.
 * @returns {({ type: 'row', lines: string[] } | { type: 'opening', text: string })[]}
 */
export function chunkStatementLines(text, cfg) {
  const items = [];
  let buf = null;
  let ignoring = false;
  const flush = () => {
    if (buf) items.push({ type: 'row', lines: buf });
    buf = null;
  };

  for (const raw of String(text).split(/\r?\n/)) {
    const line = raw.replace(/\s+/g, ' ').trim();
    if (!line) continue;

    const start = matchRowStart(line, cfg);
    const valueDateLine =
      start && buf && !/[A-Za-z]/.test(start.rest) && start.rest && !hasTailAmount(joinBody(buf));
    if (valueDateLine) {
      buf.push(line);
      continue;
    }
    if (start) {
      if (OPENING_RE.test(start.rest) && /\d\.\d{2}\s*(?:\(?(?:Cr|Dr)\)?)?\s*$/i.test(start.rest)) {
        flush();
        items.push({ type: 'opening', text: start.rest });
        ignoring = false;
        continue;
      }
      flush();
      ignoring = false;
      buf = [line];
      continue;
    }

    if (isHeaderLine(line, cfg.headerTokens) || PAGE_NOISE.test(line)) {
      flush();
      ignoring = true;
      continue;
    }
    if (cfg.endLine?.test(line)) {
      flush();
      ignoring = true;
      continue;
    }
    if (OPENING_RE.test(line) && /\d\.\d{2}\s*(?:\(?(?:Cr|Dr)\)?)?\s*$/i.test(line) && !buf) {
      items.push({ type: 'opening', text: line });
      continue;
    }
    if (buf && !ignoring) buf.push(line);
  }
  flush();
  return items;
}

/** Join wrapped lines; a line ending in "-" or "/" continues without a space. */
function joinBody(lines) {
  let acc = '';
  for (const l of lines) {
    if (!acc) acc = l;
    else acc += /[-/]$/.test(acc) ? l : ` ${l}`;
  }
  return acc;
}

function hasTailAmount(text) {
  return suffixAmountCandidates(stripMarker(text).text, { allowZero: true }).length > 0;
}

function cleanDescription(desc) {
  return desc
    .replace(/(?<![\d.,])0\.00\s*$/, '')
    .replace(new RegExp(`\\s*${DATE_TOKEN}\\s*$`, 'i'), '')
    .replace(/\s+/g, ' ')
    .trim();
}

export function clipRawText(lines, max = 1500) {
  const s = lines.join('\n');
  if (s.length <= max) return s;
  return `${s.slice(0, 300)} … ${s.slice(s.length - (max - 304))}`;
}

/**
 * Derive one row from a stored/extracted chunk.
 * @param {BankFormat} cfg
 * @param {string[]} lines chunk lines, first line includes the leading date(s)
 * @param {number|null} prev previous running balance
 * @returns {null | { kind: 'opening'|'row'|'unreadable', row?: object, balance?: number|null, prevUsed: number|null }}
 */
export function deriveRowFromLines(cfg, lines, prev) {
  const start = matchRowStart(lines[0], cfg);
  if (!start) return null;
  const body = [start.rest, ...lines.slice(1)].filter((x) => x !== '');
  if (!body.length) return { kind: 'unreadable', balance: null, prevUsed: prev };

  const joined = joinBody(body);
  if (OPENING_RE.test(joined) && /\d\.\d{2}\s*(?:\(?(?:Cr|Dr)\)?)?\s*$/i.test(joined)) {
    const b = suffixAmountCandidates(stripMarker(joined).text, { allowZero: true })[0];
    return b ? { kind: 'opening', balance: b.val, prevUsed: prev } : { kind: 'unreadable', balance: null, prevUsed: prev };
  }

  const tailOpts = { junkTail: cfg.junkTail };
  let found = null;
  let foundIdx = -1;
  const prefixText = (k) => joinBody(body.slice(0, k + 1));

  if (prev != null) {
    for (let k = body.length - 1; k >= 0 && !found; k--) {
      const r = resolveTail(prefixText(k), prev, { ...tailOpts, exactOnly: true });
      if (r) {
        found = r;
        foundIdx = k;
      }
    }
  }
  if (!found) {
    for (let k = body.length - 1; k >= 0 && !found; k--) {
      const r = resolveTail(prefixText(k), prev, tailOpts);
      if (r) {
        found = r;
        foundIdx = k;
      }
    }
  }
  if (!found) return { kind: 'unreadable', balance: null, prevUsed: prev };

  if (found.amount == null) {
    return { kind: 'unreadable', balance: found.balance, prevUsed: prev };
  }

  const extras = joinBody(body.slice(foundIdx + 1));
  const description = cleanDescription(`${found.desc} ${extras}`.trim());
  const direction = found.direction ?? guessDirection(description);
  if (!isPlausibleTxnAmount(found.amount)) {
    return { kind: 'unreadable', balance: found.balance, prevUsed: prev };
  }
  return {
    kind: 'row',
    prevUsed: prev,
    balance: found.balance,
    row: {
      bookedAt: start.bookedAt,
      amount: found.amount,
      direction,
      payee: payeeFromNarration(description),
      description,
      confidence: found.method,
      balance: found.balance,
    },
  };
}

/**
 * Parse a whole statement text with a bank format.
 * @param {string} text
 * @param {BankFormat} cfg
 */
export function parseChainText(text, cfg) {
  const items = chunkStatementLines(text, cfg);
  let prev = cfg.summaryOpening ? cfg.summaryOpening(text) : null;
  let prevFromSummary = prev != null;
  let openingBalance = prev;
  const rows = [];
  const stats = { chain: 0, movement: 0, printed: 0, column: 0, unreadable: 0 };
  let firstBalance = null;
  let lastBalance = null;
  let seenRow = false;

  for (const item of items) {
    if (item.type === 'opening') {
      const b = suffixAmountCandidates(stripMarker(item.text).text, { allowZero: true })[0];
      if (b) {
        prev = b.val;
        prevFromSummary = false;
        if (openingBalance == null) openingBalance = b.val;
      }
      continue;
    }

    let res = deriveRowFromLines(cfg, item.lines, prev);
    if (!res) continue;
    if (!seenRow && prevFromSummary && res.kind === 'row' && res.row.confidence !== 'chain') {
      res = deriveRowFromLines(cfg, item.lines, null) ?? res;
    }
    if (res.kind === 'opening') {
      prev = res.balance;
      prevFromSummary = false;
      if (openingBalance == null) openingBalance = res.balance;
      continue;
    }
    if (res.kind === 'unreadable') {
      stats.unreadable += 1;
      prev = res.balance ?? null;
      prevFromSummary = false;
      continue;
    }

    seenRow = true;
    const { row } = res;
    if (row.confidence === 'chain') stats.chain += 1;
    else if (row.confidence === 'movement') stats.movement += 1;
    else if (row.confidence === 'printed') stats.printed += 1;
    else stats.column += 1;

    if (firstBalance == null) firstBalance = row.balance;
    lastBalance = row.balance;
    rows.push({
      bookedAt: row.bookedAt,
      amount: row.amount,
      direction: row.direction,
      payee: row.payee,
      rawText: clipRawText(item.lines),
      bank: cfg.id,
      parserVersion: PARSER_VERSION,
      prevBalance: res.prevUsed,
      balance: row.balance,
      confidence: row.confidence,
    });
    prev = row.balance;
    prevFromSummary = false;
  }

  return { rows, stats, openingBalance, closingBalance: lastBalance };
}

/**
 * Re-derive {amount, direction, payee, bookedAt} from a stored chunk (raw_text) with the current parser.
 * @param {BankFormat} cfg
 * @param {string} rawText
 * @param {number|null} prevBalance
 */
export function rederiveFromChunk(cfg, rawText, prevBalance) {
  const lines = String(rawText).split(/\r?\n/).map((l) => l.replace(/\s+/g, ' ').trim()).filter(Boolean);
  if (!lines.length) return { ok: false, reason: 'empty_raw_text' };
  const res = deriveRowFromLines(cfg, lines, prevBalance);
  if (!res) return { ok: false, reason: 'no_row_start' };
  if (res.kind !== 'row') return { ok: false, reason: 'unreadable' };
  const { row } = res;
  return {
    ok: true,
    amount: row.amount,
    direction: row.direction,
    payee: row.payee,
    bookedAt: row.bookedAt,
    balance: row.balance,
    confidence: row.confidence,
  };
}

/**
 * Every reading of the running balance printed at the end of a stored chunk, most likely first. Glued
 * text can be ambiguous ("1,299.502,96,707.28" could end in 2,96,707.28 or 502,96,707.28), so the next
 * row's balance chain decides which candidate is right.
 */
export function balanceCandidatesFromChunk(cfg, rawText) {
  const lines = String(rawText).split(/\r?\n/).map((l) => l.replace(/\s+/g, ' ').trim()).filter(Boolean);
  if (!lines.length) return [];
  const start = matchRowStart(lines[0], cfg);
  if (!start) return [];
  const body = [start.rest, ...lines.slice(1)].filter(Boolean);
  for (let k = body.length - 1; k >= 0; k--) {
    let t = joinBody(body.slice(0, k + 1));
    if (cfg.junkTail) t = t.replace(cfg.junkTail, '');
    const bm = stripMarker(t);
    const cands = suffixAmountCandidates(bm.text, { allowZero: true });
    if (cands.length) {
      const sign = bm.marker === 'debit' ? -1 : 1;
      return [...new Set(cands.map((c) => c.val * sign))];
    }
  }
  return [];
}

/**
 * @typedef {object} BankFormat
 * @property {string} id
 * @property {string} label
 * @property {boolean} [serial] rows start with a serial number (ICICI "S No.")
 * @property {string[]} headerTokens compacted lowercase header words used to skip repeated headers
 * @property {RegExp} [endLine] lines that end the table until the next dated row
 * @property {RegExp} [junkTail] trailing columns to ignore (Axis "Init. Br")
 * @property {(text: string) => number|null} [summaryOpening]
 */
