/**
 * Normalise a bank narration / payee into a stable, lowercase merchant key.
 * Deterministic and pure: "UPI/412345678901/SWIGGY/swiggy@icici/Payment" -> "swiggy".
 * Returns '' when nothing usable is left.
 */

const CHANNEL_PREFIX = new Set([
  'upi', 'neft', 'imps', 'rtgs', 'pos', 'nach', 'ach', 'ecs', 'atm', 'ib', 'mb', 'mmt', 'bil', 'bill', 'bbps',
  'tpt', 'nfs', 'eaw', 'cash', 'wdl', 'purchase', 'ref', 'txn', 'tp', 'si', 'emi',
]);
const NOISE_SEGMENT = new Set([
  'dr', 'cr', 'd', 'c', 'payment', 'paymt', 'pay', 'paid', 'sent', 'upi', 'p2a', 'p2m', 'p2p', 'p2b', 'na', 'nil',
  'collect', 'mandate', 'transfer', 'trf', 'ref', 'reference', 'from', 'to', 'by', 'upi payment', 'payment from phone',
  'payment from phonepe', 'upi mandate', 'autopay', 'oid', 'in', 'ind',
]);
const TITLES = new Set(['mr', 'mrs', 'ms', 'shri', 'smt', 'sri', 'shree', 'miss']);
const PLACES = new Set([
  'in', 'ind', 'india', 'bangalore', 'bengaluru', 'blr', 'mumbai', 'mum', 'pune', 'delhi', 'gurgaon', 'gurugram',
  'noida', 'hyderabad', 'chennai', 'kolkata', 'ahmedabad', 'thane', 'jaipur', 'lucknow', 'indore', 'surat', 'nagpur',
  'kochi', 'chandigarh', 'goa', 'mahape', 'andheri', 'bandra', 'new', 'navi', 'ghaziabad', 'faridabad', 'ny', 'usa',
  'us', 'sg', 'singapore', 'ie', 'ireland', 'gb', 'uk', 'ae', 'dubai',
]);
const COMPANY_SUFFIX = new Set([
  'pvt', 'ltd', 'limited', 'private', 'llp', 'inc', 'india', 'technologies', 'technology', 'services', 'solutions',
  'systems', 'corp', 'co', 'company', 'enterprises', 'the',
]);

const IFSC = /^[a-z]{4}0[a-z0-9]{6}$/;
const VPA = /\S+@\S+/g;
const DATE_RES = [
  /\b\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}\b/g,
  /\b\d{1,2}\s?[a-z]{3}\s?\d{2,4}\b/g,
  /\b\d{4}-\d{2}-\d{2}\b/g,
];
const MASKED = /\b\d{0,6}[x*]{2,}\d{2,6}\b/g;

const INTEREST = /^(?:\d+\s*)?(?:int\.?\s*pd|int\.?\s*paid|interest|int\.?\s*cr|int\.?\s*credit|credit interest|savings interest|sb int)/;
const ATM = /^(?:atm|nfs|eaw|cash\s*(?:wdl|withdrawal|withdrawl)|self\s+cash)/;

function isRefSegment(seg) {
  const t = seg.replace(/\s+/g, '');
  if (/^\d{5,}$/.test(t)) return true;
  if (/\d/.test(t) && t.length >= 8 && /^[a-z0-9]+$/.test(t)) return true;
  if (IFSC.test(t)) return true;
  if (/^[x*]{2,}\d+$/.test(t)) return true;
  return false;
}

function cleanText(s) {
  let t = s.toLowerCase().replace(/_/g, ' ');
  t = t.replace(VPA, ' ');
  for (const re of DATE_RES) t = t.replace(re, ' ');
  t = t.replace(MASKED, ' ');
  t = t.replace(/\b[a-z]*\d[a-z0-9]*\b/g, (m) => (m.length >= 5 && /\d{3,}/.test(m) ? ' ' : m));
  t = t.replace(/\d{5,}/g, ' ');
  t = t.replace(/['’.]/g, '');
  t = t.replace(/[^a-z0-9&]+/g, ' ').replace(/&/g, ' and ');
  return t.replace(/\s+/g, ' ').trim();
}

function trimTokens(tokens) {
  let t = [...tokens];
  while (t.length && (CHANNEL_PREFIX.has(t[0]) || NOISE_SEGMENT.has(t[0]) || TITLES.has(t[0]) || /^\d{1,4}$/.test(t[0]))) {
    if (t.length === 1) break;
    t.shift();
  }
  while (t.length > 1 && t[t.length - 2] !== 'of' && (/^\d{1,4}$/.test(t[t.length - 1]) || PLACES.has(t[t.length - 1]) || COMPANY_SUFFIX.has(t[t.length - 1]) || NOISE_SEGMENT.has(t[t.length - 1]))) {
    t.pop();
  }
  return t;
}

function fromSegments(text) {
  const segs = text.split(/\/|\*|(?<=\S)-(?=\S)|\s-\s|\|/).map((s) => s.trim()).filter(Boolean);
  for (const seg of segs) {
    const low = seg.toLowerCase().replace(/\s+/g, ' ');
    if (NOISE_SEGMENT.has(low) || CHANNEL_PREFIX.has(low)) continue;
    if (/@/.test(low) && !/\s/.test(low)) continue;
    if (isRefSegment(low)) continue;
    const cleaned = cleanText(seg);
    if (!cleaned || !/[a-z]{2}/.test(cleaned)) continue;
    const tokens = trimTokens(cleaned.split(' '));
    if (tokens.length === 1 && (CHANNEL_PREFIX.has(tokens[0]) || NOISE_SEGMENT.has(tokens[0]))) continue;
    return tokens;
  }
  return null;
}

function keyFrom(source) {
  if (!source) return '';
  const raw = String(source).replace(/\s+/g, ' ').trim();
  if (!raw) return '';
  const low = raw.toLowerCase();
  if (INTEREST.test(low)) return 'interest credit';
  if (ATM.test(low)) return 'atm cash withdrawal';

  let tokens = null;
  const first = low.split(/[\s/*-]/)[0];
  if (/[/*]/.test(raw) || (CHANNEL_PREFIX.has(first) && /\S-\S/.test(raw))) {
    tokens = fromSegments(raw);
  }
  if (!tokens) {
    const cleaned = cleanText(raw);
    if (!cleaned) return '';
    tokens = trimTokens(cleaned.split(' '));
  }
  tokens = tokens.filter((t) => t && !/^\d{5,}$/.test(t));
  if (!tokens.length) return '';
  const key = tokens.slice(0, 3).join(' ').trim();
  if (!/[a-z]{2}/.test(key)) return '';
  return key;
}

export function merchantKey(payee, rawText) {
  const fromPayee = keyFrom(payee);
  if (fromPayee && fromPayee !== 'upi') return fromPayee;
  return keyFrom(rawText);
}

/** Readable label for a key ("hdfc life" -> "Hdfc Life"). */
export function merchantLabel(key, fallback) {
  const k = String(key || '').trim();
  if (!k) return fallback ? String(fallback).trim().slice(0, 60) || 'Unknown' : 'Unknown';
  return k
    .split(' ')
    .map((w) => (/^(lic|hdfc|icici|sbi|irctc|dmart|upi|atm|kfc|bsnl|mtnl|act|emi|ola)$/.test(w) ? w.toUpperCase() : w.charAt(0).toUpperCase() + w.slice(1)))
    .join(' ');
}

/** Keys too generic to learn from or to apply to "similar" rows. */
export function isUsableMerchantKey(key) {
  return typeof key === 'string' && key.length >= 3 && /[a-z]{3}/.test(key);
}
