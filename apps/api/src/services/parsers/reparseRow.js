import { parseEmailAlerts } from './emailParser.js';
import { formatById } from './bankFormats.js';
import { rederiveFromChunk, balanceCandidatesFromChunk, PARSER_VERSION } from './balanceChain.js';
import { rederiveScbChunk, scbBalanceCandidates } from './scbParser.js';
import { rederiveFromTableRaw } from './rowUtils.js';

export { PARSER_VERSION };

const SCB_CHUNK = /^\d{1,2} [A-Za-z]{3} \d{4}\d{1,2} [A-Za-z]{3} \d{4}/;

/**
 * Which parser produced a stored row. Rows imported before parser_bank existed are recognised from
 * the shape of their raw_text (SCB glued chunk, spreadsheet JSON); anything else is not re-derivable.
 */
export function inferParserBank({ parserBank, source, rawText }) {
  if (parserBank) return parserBank;
  const raw = String(rawText || '');
  if (source === 'email') return 'email';
  if (raw.startsWith('@xl ')) return 'excel';
  if (SCB_CHUNK.test(raw.replace(/\r?\n/g, ''))) return 'scb';
  return 'unknown';
}

/**
 * Possible running balances printed in a stored row's raw_text (the next row's "previous balance").
 * Ambiguous glued text yields several; the caller picks the one that validates against the next row.
 */
export function balanceCandidatesFromRaw(bank, rawText) {
  if (!rawText) return [];
  if (bank === 'scb') return scbBalanceCandidates(rawText);
  const cfg = formatById(bank);
  if (cfg) return balanceCandidatesFromChunk(cfg, rawText);
  return [];
}

export function balanceFromRaw(bank, rawText) {
  return balanceCandidatesFromRaw(bank, rawText)[0] ?? null;
}

/**
 * Pure re-derivation of {amount, direction, payee, bookedAt?} from a stored raw_text with the current
 * parser of the row's bank.
 *
 * `trusted` is true when the result is safe to apply without a human check: the amount was validated
 * against the running balance (chain), read from explicit spreadsheet columns, or re-read from an
 * email alert. Results based only on column position or a broken chain are reported but not applied.
 *
 * @param {{ bank: string, source?: string, rawText: string, prevBalance?: number|null }} p
 * @returns {{ ok: true, bank: string, amount: number, direction: 'debit'|'credit', payee?: string,
 *   bookedAt?: string, balance?: number|null, confidence: string, trusted: boolean }
 *   | { ok: false, reason: string }}
 */
export function rederiveRow({ bank, source, rawText, prevBalance = null }) {
  if (!rawText) return { ok: false, reason: 'no_raw_text' };

  if (bank === 'email' || source === 'email') {
    const rows = parseEmailAlerts({ text: rawText });
    const r = rows[0];
    if (!r) return { ok: false, reason: 'unreadable' };
    // Emails without an explicit date are stamped with the import day, so the date is never re-derived.
    return {
      ok: true,
      bank: 'email',
      amount: r.amount,
      direction: r.direction,
      payee: r.payee,
      confidence: 'email',
      trusted: true,
    };
  }

  let res;
  if (bank === 'scb') res = rederiveScbChunk(rawText, prevBalance);
  else if (bank === 'excel') res = rederiveFromTableRaw(rawText, prevBalance);
  else {
    const cfg = formatById(bank);
    if (!cfg) return { ok: false, reason: 'no_parser_for_row' };
    res = rederiveFromChunk(cfg, rawText, prevBalance);
  }
  if (!res.ok) return { ok: false, reason: res.reason || 'unreadable' };

  const trusted = res.confidence === 'chain' || (bank === 'excel' && res.confidence === 'explicit');
  return {
    ok: true,
    bank,
    amount: res.amount,
    direction: res.direction,
    payee: res.payee,
    bookedAt: res.bookedAt,
    balance: res.balance ?? null,
    confidence: res.confidence,
    trusted,
  };
}
