/**
 * Narration -> short payee label for Indian bank statements (UPI / NEFT / IMPS / ACH / POS / ATM ...).
 * Works on text where fields are separated by "/", "-" or "*" (HDFC, ICICI, SBI, Axis, Kotak all differ).
 */

const IFSC = /^[A-Z]{4}0[A-Z0-9]{6}$/i;
const VPA = /^[A-Za-z0-9._-]{2,}@[A-Za-z0-9.-]{2,}$/;
const NOTE_WORDS =
  /^(payment|pay|paid|sent|send|transfer|collect|mandate|refund|upi|na|n\/a|nil|dr|cr|p2a|p2m|p2p|p2b|imps|neft|rtgs|mb|ib|ref|reference|from|to)\b/i;
const BANK_WORDS = /\b(bank|bnk|ltd|limited)\b/i;

function isNumberishRef(tok) {
  const t = tok.replace(/\s+/g, '');
  return /^[A-Z]{0,6}\d{6,}$/i.test(t) || /^[X*]{2,}\d{2,}$/i.test(t) || /^\d{6}X+\d{4}$/i.test(t);
}

function tidy(raw, max = 80) {
  if (!raw) return undefined;
  let s = String(raw)
    .replace(/\s+/g, ' ')
    .replace(/([a-z])([A-Z])/g, '$1 $2')
    .trim();
  if (s.length > max) s = `${s.slice(0, max - 1)}…`;
  return s || undefined;
}

function splitFields(d) {
  return d
    .split(/[/*]|(?<=\S)-(?=\S)|\s-\s/)
    .map((t) => t.trim())
    .filter(Boolean);
}

function pickName(tokens, { skipFirst = 0 } = {}) {
  const rest = tokens.slice(skipFirst);
  const names = rest.filter(
    (t) =>
      !IFSC.test(t) &&
      !isNumberishRef(t) &&
      !VPA.test(t) &&
      !NOTE_WORDS.test(t) &&
      !BANK_WORDS.test(t) &&
      /[A-Za-z]{2}/.test(t),
  );
  if (names.length) return names[0];
  const vpa = rest.find((t) => VPA.test(t));
  if (vpa) return vpa.split('@')[0];
  return null;
}

export function payeeFromNarration(description) {
  if (!description) return undefined;
  let d = String(description).replace(/\s+/g, ' ').trim();
  if (!d) return undefined;

  d = d.replace(/^(?:TO|BY)\s+TRANSFER\s*[-:]?\s*/i, '').trim();

  // Cheque / reference column glued in front of the narration ("000030UPI-...", "ICICN2NEFT CR-...").
  const kw = d.match(/(?:UPI[-/]|NEFT[\s-]|IMPS[-/]|RTGS|ACH |NACH|POS |ATM[- ]|MMT\/|BIL\/)/i);
  if (kw && kw.index > 0 && kw.index <= 14 && /^[A-Z0-9]+$/i.test(d.slice(0, kw.index))) {
    d = d.slice(kw.index);
  }

  if (/\b(?:ATM|NFS|CASH\s*WD?L|CASH WITHDRAWAL)\b/i.test(d) && !/^UPI/i.test(d)) return 'ATM withdrawal';
  if (/\bINT\.?\s*(?:PD|PAID|CREDIT)|INTEREST\s*(?:PAID|CREDIT|CR)|\bINT\.?CR\b/i.test(d)) return 'Interest credit';

  if (/^UPI\b/i.test(d)) {
    const name = pickName(splitFields(d), { skipFirst: 1 });
    return tidy(name || 'UPI payment');
  }

  if (/^(?:MMT\/)?IMPS\b/i.test(d) || /^MMT\//i.test(d)) {
    const toks = splitFields(d).filter((t) => !/^(?:MMT|IMPS)$/i.test(t));
    const good = toks.filter((t) => !isNumberishRef(t) && !IFSC.test(t) && !BANK_WORDS.test(t));
    const name = /^MMT\//i.test(d) && good.length > 1 ? good[1] : good[0];
    return tidy(name || 'IMPS transfer');
  }

  if (/^(?:NEFT|RTGS)\b/i.test(d)) {
    const name = pickName(splitFields(d), { skipFirst: 1 });
    return tidy(name || (/^RTGS/i.test(d) ? 'RTGS transfer' : 'NEFT transfer'));
  }

  if (/^ACH\b|^NACH\b|\bECS\b/i.test(d)) {
    const toks = splitFields(d.replace(/^N?ACH\s*[DC]?\s*[-/]?\s*/i, ''));
    const name = pickName(toks);
    return tidy(name || 'Auto-debit (ACH)');
  }

  if (/^POS\b/i.test(d)) {
    const m = d.replace(/^POS\s*/i, '').replace(/^\d{6}X+\d{4}\s*/i, '').replace(/^[X\d]{10,}\s*/i, '');
    return tidy(pickName(splitFields(m)) || m || 'Card purchase');
  }

  if (/^(?:BIL|BILLPAY|BILL)\b/i.test(d)) {
    const name = pickName(splitFields(d), { skipFirst: 1 });
    return tidy(name || 'Bill payment');
  }

  if (/^(?:CHQ|CHEQUE|CLG|CLEARING)\b/i.test(d)) return 'Cheque';

  const cleaned = d
    .replace(/^[A-Z0-9]{12,}[-\s]*/i, '')
    .replace(/\s*[A-Z]{0,4}\d{9,}\s*$/i, '')
    .trim();
  return tidy(cleaned || d);
}
