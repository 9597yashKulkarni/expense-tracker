/**
 * AMFI NAV file (https://www.amfiindia.com/spages/NAVAll.txt) download, parse and matching.
 *
 * File format (semicolon separated, AMC / category heading lines in between):
 *   Scheme Code;ISIN Div Payout/ISIN Growth;ISIN Div Reinvestment;Scheme Name;Net Asset Value;Date
 */
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { isIsin, normalizeName, parseDateLoose, parseNumber } from './common.js';

export const AMFI_URL = 'https://www.amfiindia.com/spages/NAVAll.txt';
const CACHE_TTL_MS = 3 * 60 * 60 * 1000;
const FETCH_TIMEOUT_MS = 30_000;

export class AmfiUnavailableError extends Error {
  constructor(message) {
    super(message);
    this.name = 'AmfiUnavailableError';
    this.code = 'AMFI_UNAVAILABLE';
    this.status = 502;
  }
}

/**
 * Handles both layouts seen in the wild: the classic 6 columns
 * (code; isin; isin2; name; nav; date) and the current 8 columns where the plan and option were
 * split out (code; isin; isin2; name; plan; option; nav; date). NAV and date are always the last
 * two columns; anything between the name and NAV is appended to the name for name matching.
 * @param {string} text
 * @returns {{byIsin: Map<string, object>, byName: Map<string, object>, asOf: string|null, count: number}}
 */
export function parseAmfiNavFile(text) {
  const byIsin = new Map();
  const byName = new Map();
  const dateCounts = new Map();
  let count = 0;
  for (const raw of String(text || '').split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || !line.includes(';')) continue;
    const parts = line.split(';').map((p) => p.trim());
    if (parts.length < 6 || !/^\d+$/.test(parts[0])) continue;
    const nav = parseNumber(parts[parts.length - 2]);
    const date = parseDateLoose(parts[parts.length - 1]);
    if (nav == null || nav <= 0 || !date) continue;
    const extra = parts.slice(4, parts.length - 2).filter(Boolean);
    const name = [parts[3], ...extra].join(' - ');
    const entry = { code: parts[0], name, nav, date };
    count += 1;
    dateCounts.set(date, (dateCounts.get(date) || 0) + 1);
    for (const candidate of [parts[1], parts[2]]) {
      const isin = candidate.toUpperCase();
      if (isIsin(isin) && !byIsin.has(isin)) byIsin.set(isin, entry);
    }
    const key = normalizeName(name);
    if (key && !byName.has(key)) byName.set(key, entry);
  }
  // A few schemes publish a day ahead / behind; the most common date is the file's NAV date.
  let asOf = null;
  let best = 0;
  for (const [date, n] of dateCounts) {
    if (n > best || (n === best && date > asOf)) {
      asOf = date;
      best = n;
    }
  }
  return { byIsin, byName, asOf, count };
}

/**
 * ISIN first; a normalised scheme-name match only when the holding has no ISIN.
 * @returns {object|null} AMFI entry
 */
export function matchAmfi(holding, index) {
  const isin = String(holding.isin || '').toUpperCase();
  if (isIsin(isin)) return index.byIsin.get(isin) || null;
  const key = normalizeName(holding.name);
  return key ? index.byName.get(key) || null : null;
}

let memory = null;

function istDate() {
  return new Date(Date.now() + 5.5 * 3600 * 1000).toISOString().slice(0, 10);
}

function cachePath() {
  return path.join(os.tmpdir(), `expense-tracker-amfi-navall-${istDate()}.txt`);
}

/** Test hook. */
export function clearAmfiCache() {
  memory = null;
}

/**
 * Today's NAV file text: memory cache -> disk cache (same IST day, fresh enough) -> download.
 * @param {{force?: boolean, fetchImpl?: typeof fetch, url?: string}} [opts]
 * @returns {Promise<{text: string, fromCache: boolean, url: string}>}
 */
export async function loadAmfiNavText({ force = false, fetchImpl = fetch, url } = {}) {
  const target = url || process.env.AMFI_NAV_URL || AMFI_URL;
  const now = Date.now();
  if (!force && memory && memory.url === target && now - memory.at < CACHE_TTL_MS) {
    return { text: memory.text, fromCache: true, url: target };
  }
  const file = cachePath();
  if (!force && target === AMFI_URL) {
    try {
      const stat = await fs.stat(file);
      if (now - stat.mtimeMs < CACHE_TTL_MS) {
        const text = await fs.readFile(file, 'utf8');
        memory = { text, at: stat.mtimeMs, url: target };
        return { text, fromCache: true, url: target };
      }
    } catch {
      /* no disk cache yet */
    }
  }
  let res;
  try {
    res = await fetchImpl(target, {
      signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
      headers: { 'User-Agent': 'Mozilla/5.0 expense-tracker', Accept: 'text/plain,*/*' },
    });
  } catch (err) {
    const timedOut = err?.name === 'TimeoutError' || err?.name === 'AbortError';
    throw new AmfiUnavailableError(
      timedOut
        ? 'AMFI did not respond in time - check your internet connection and try again'
        : 'Could not reach AMFI (amfiindia.com) - check your internet connection and try again',
    );
  }
  if (!res.ok) {
    throw new AmfiUnavailableError(`AMFI returned HTTP ${res.status} - try again later`);
  }
  const text = await res.text();
  if (!/Scheme Code/i.test(text) || !text.includes(';')) {
    throw new AmfiUnavailableError('AMFI returned an unexpected response (not the NAV file)');
  }
  memory = { text, at: now, url: target };
  if (target === AMFI_URL) {
    try {
      await fs.writeFile(file, text, 'utf8');
    } catch {
      /* cache is best effort */
    }
  }
  return { text, fromCache: false, url: target };
}
