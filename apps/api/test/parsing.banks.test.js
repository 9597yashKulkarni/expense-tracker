import assert from 'node:assert/strict';
import test from 'node:test';
import { parsePdfText } from '../src/services/parsers/pdfParser.js';
import { detectBanks } from '../src/services/parsers/bankFormats.js';
import { suffixAmountCandidates, resolveTail } from '../src/services/parsers/balanceChain.js';
import { payeeFromNarration } from '../src/services/parsers/narration.js';
import {
  SAMPLE_ITEMS,
  renderHdfc,
  renderIcici,
  renderSbi,
  renderAxis,
  renderKotak,
} from './parsing.fixtures.js';

const OPENING = 123456.78;

function assertRowsMatch(rows, items, label) {
  assert.equal(rows.length, items.length, `${label}: row count (got ${rows.length})`);
  items.forEach((it, i) => {
    const r = rows[i];
    assert.equal(r.bookedAt, it.date, `${label} #${i} date`);
    assert.equal(r.amount, it.amount, `${label} #${i} amount (${r.payee})`);
    assert.equal(r.direction, it.direction, `${label} #${i} direction`);
    assert.equal(r.balance, it.balance, `${label} #${i} balance`);
    assert.ok(r.rawText && r.rawText.length > 5, `${label} #${i} raw text`);
  });
}

function checkBank(name, render, opts, bank) {
  const { text, items } = render(OPENING, SAMPLE_ITEMS, opts);
  const res = parsePdfText(text);
  assert.equal(res.bank, bank, `${name}: bank`);
  assertRowsMatch(res.rows, items, name);
  assert.ok(res.rows.every((r) => r.bank === bank));
  assert.ok(res.rows.every((r) => r.confidence === 'chain'), `${name}: every row validated by the balance chain`);
  assert.equal(res.summary.bank, bank);
  assert.equal(res.summary.balanceChecked, items.length);
  assert.equal(res.summary.reconciles, true);
  assert.equal(res.summary.openingBalance, OPENING);
  assert.equal(res.summary.closingBalance, items.at(-1).balance);
  return res;
}

for (const glued of [false, true]) {
  const g = glued ? 'glued' : 'spaced';
  test(`HDFC ${g}: single-line rows`, () => checkBank(`hdfc ${g}`, renderHdfc, { glued }, 'hdfc'));
  test(`HDFC ${g}: narration wrapped, amounts on last line`, () =>
    checkBank(`hdfc wrap tail ${g}`, renderHdfc, { glued, wrap: 'tail' }, 'hdfc'));
  test(`HDFC ${g}: amounts on first line, narration continues`, () =>
    checkBank(`hdfc wrap head ${g}`, renderHdfc, { glued, wrap: 'head' }, 'hdfc'));
  test(`HDFC ${g}: page breaks with repeated headers`, () =>
    checkBank(`hdfc pages ${g}`, renderHdfc, { glued, pageEvery: 3 }, 'hdfc'));
  test(`ICICI ${g}: S No. layout with 0.00 in the empty column`, () =>
    checkBank(`icici B ${g}`, renderIcici, { glued, layout: 'B' }, 'icici'));
  test(`ICICI ${g}: Debit/Credit layout`, () =>
    checkBank(`icici A ${g}`, renderIcici, { glued, layout: 'A' }, 'icici'));
  test(`ICICI ${g}: repeated headers across pages`, () =>
    checkBank(`icici pages ${g}`, renderIcici, { glued, layout: 'B', pageEvery: 4 }, 'icici'));
  test(`SBI ${g}: DD Mon YYYY dates`, () => checkBank(`sbi ${g}`, renderSbi, { glued }, 'sbi'));
  test(`SBI ${g}: DD-MM-YYYY dates`, () =>
    checkBank(`sbi numeric ${g}`, renderSbi, { glued, textDate: false }, 'sbi'));
  test(`Axis ${g}: Init. Br column ignored`, () => checkBank(`axis ${g}`, renderAxis, { glued }, 'axis'));
  test(`Kotak ${g}: (Dr)/(Cr) markers`, () => checkBank(`kotak ${g}`, renderKotak, { glued }, 'kotak'));
}

test('ICICI without an opening row: first row still found, rest chain-validated', () => {
  const { text, items } = renderIcici(OPENING, SAMPLE_ITEMS, { layout: 'B', openingRow: false });
  const res = parsePdfText(text);
  assert.equal(res.bank, 'icici');
  assert.equal(res.rows.length, items.length);
  assert.equal(res.rows[0].confidence, 'column');
  assert.equal(res.rows[0].amount, items[0].amount);
  for (let i = 1; i < items.length; i++) {
    assert.equal(res.rows[i].confidence, 'chain');
    assert.equal(res.rows[i].amount, items[i].amount);
    assert.equal(res.rows[i].direction, items[i].direction);
  }
});

test('glued amounts that look like Indian digits are resolved by the balance, not by shape', () => {
  // withdrawal 1,500.00 glued to a value date ending in 22 -> "221,500.00" is a valid-looking amount.
  const r = resolveTail('UPI-X-309012345678 03/04/221,500.0098,500.00', 100000, {});
  assert.equal(r.amount, 1500);
  assert.equal(r.balance, 98500);
  assert.equal(r.direction, 'debit');
  assert.equal(r.method, 'chain');
});

test('unreadable amount falls back to the balance movement', () => {
  const r = resolveTail('SOME NARRATION WITHOUT AMOUNT COLUMN98,765.43', 100000, {});
  assert.equal(r.method, 'movement');
  assert.equal(r.amount, 1234.57);
  assert.equal(r.direction, 'debit');
});

test('printed amount that disagrees with the balance is reported as a chain break', () => {
  const r = resolveTail('UPI-X 500.00 90,000.00', 100000, {});
  assert.equal(r.method, 'printed');
  assert.equal(r.amount, 500);
});

test('never caps amounts: crore-sized rows parse', () => {
  const items = [{ date: '2023-04-01', narr: 'RTGS CR-HDFC0000001-BIG CLIENT LTD', amount: 98765432.1, direction: 'credit', ref: '' }];
  const { text } = renderAxis(1000, items);
  const res = parsePdfText(text);
  assert.equal(res.rows[0].amount, 98765432.1);
});

test('suffixAmountCandidates puts delimited numbers first and rejects leading zeros', () => {
  const c = suffixAmountCandidates('REF 03/04/221,500.00');
  assert.equal(c[0].raw, '1,500.00');
  assert.ok(c.some((x) => x.raw === '221,500.00'));
  assert.ok(!suffixAmountCandidates('X0.009,500.00').some((x) => x.raw.startsWith('0')));
});

test('detectBanks uses branding and table header', () => {
  const hdfc = detectBanks('HDFC BANK LIMITED\nDate Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance');
  assert.equal(hdfc[0].bank, 'hdfc');
  assert.equal(hdfc[0].brand, true);
  assert.equal(hdfc[0].header, true);
  // Header only, no branding: still detected from the bank-specific columns
  const axis = detectBanks('Tran Date Chq No Particulars Debit Credit Balance Init. Br');
  assert.equal(axis[0].bank, 'axis');
  assert.equal(axis[0].brand, false);
  // generic Debit/Credit header without branding is not attributed to a bank
  assert.equal(detectBanks('Date Description Debit Credit Balance').length, 0);
  // SBI branding in an HDFC narration does not outrank the HDFC header
  const mix = detectBanks('HDFC BANK\nNarration Withdrawal Amt. Deposit Amt. Closing Balance\nNEFT-SBIN0001-X');
  assert.equal(mix[0].bank, 'hdfc');
});

test('payee extraction for common narrations', () => {
  assert.equal(payeeFromNarration('UPI-SWIGGY-SWIGGY@ICICI-ICIC0000001-309012345678-ORDER'), 'SWIGGY');
  assert.equal(payeeFromNarration('UPI/309012345678/Payment from Ph/rahul@ybl/State Bank'), 'rahul');
  assert.equal(payeeFromNarration('TO TRANSFER-UPI/DR/309012345678/SWIGGY/YESB/swiggy@yesb/Pay'), 'SWIGGY');
  assert.equal(payeeFromNarration('UPI/P2A/309012345678/RAHUL SHARMA/HDFC Bank'), 'RAHUL SHARMA');
  assert.equal(payeeFromNarration('NEFT CR-ICIC0000104-AMDOCS DEVELOPMENT CENTRE INDIA-YASH-ICICN123'), 'AMDOCS DEVELOPMENT CENTRE INDIA');
  assert.equal(payeeFromNarration('IMPS-309812345678-RAHUL SHARMA-HDFC-XXXXXXXX5678-RENT'), 'RAHUL SHARMA');
  assert.equal(payeeFromNarration('ACH D- GROWW PAY SERVICES-123456789'), 'GROWW PAY SERVICES');
  assert.equal(payeeFromNarration('POS 416021XXXXXX1234 RELIANCE RETAIL LTD'), 'RELIANCE RETAIL LTD');
  assert.equal(payeeFromNarration('ATM-NFS CASH WITHDRAWAL 416021XXXXXX1234'), 'ATM withdrawal');
});

const HDFC_HEAD = `HDFC BANK LIMITED
Date Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance`;

test('HDFC: value date and amounts on their own line do not start a new row', () => {
  const text = `${HDFC_HEAD}
01/04/23UPI-SWIGGY-SWIGGY@ICICI-ICIC0000001-
309012345678-ORDER
0000309012345678
01/04/23 450.00 1,23,006.78
03/04/23NEFT CR-ICIC0000104-AMDOCS-YASH-N1
03/04/23 1,85,000.00 3,08,006.78
`;
  const { rows, bank } = parsePdfText(text);
  assert.equal(bank, 'hdfc');
  assert.equal(rows.length, 2);
  assert.deepEqual(rows.map((r) => [r.amount, r.direction, r.balance]), [
    [450, 'debit', 123006.78],
    [185000, 'credit', 308006.78],
  ]);
  assert.equal(rows[1].confidence, 'chain');
  assert.equal(rows[0].payee, 'SWIGGY');
});

test('rows with an unreadable amount column keep neighbours intact and use the balance movement', () => {
  const text = `${HDFC_HEAD}
01/04/23 OPENING BALANCE 1,00,000.00
02/04/23UPI-CAFE-CAFE@OKAXIS-UTIB0000001-111122223333-X98,765.43
03/04/23UPI-SHOP-SHOP@OKAXIS-UTIB0000001-111122223334-Y 03/04/23 500.00 98,265.43
`;
  const { rows } = parsePdfText(text);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].amount, 1234.57);
  assert.equal(rows[0].direction, 'debit');
  assert.equal(rows[0].confidence, 'movement');
  assert.equal(rows[1].amount, 500);
  assert.equal(rows[1].confidence, 'chain');
});

test('overdrawn balance with Dr marker keeps the chain intact', () => {
  const text = `Kotak Mahindra Bank
Date Narration Chq/Ref No. Withdrawal (Dr)/ Deposit (Cr) Balance
01-04-2023 Opening balance 1,000.00(Cr)
02-04-2023 UPI/SHOP/1 1,500.00(Dr) 500.00(Dr)
03-04-2023 SALARY 2,000.00(Cr) 1,500.00(Cr)
`;
  const { rows } = parsePdfText(text);
  assert.deepEqual(rows.map((r) => [r.amount, r.direction, r.balance, r.confidence]), [
    [1500, 'debit', -500, 'chain'],
    [2000, 'credit', 1500, 'chain'],
  ]);
});

test('statement without header text but with bank branding and a verifiable chain is still read', () => {
  const { text, items } = renderAxis(OPENING, SAMPLE_ITEMS);
  const stripped = text.split('\n').filter((l) => !/^Tran Date/.test(l)).join('\n');
  const res = parsePdfText(stripped);
  assert.equal(res.bank, 'axis');
  assert.equal(res.rows.length, items.length);
  assert.equal(res.summary.detectedBy.tableHeader, false);
});

test('unrelated text with dates is not mistaken for a bank statement', () => {
  const res = parsePdfText('Invoice 01/04/2023\nTotal due 1,200.00\nThanks');
  assert.equal(res.rows.length, 0);
  assert.equal(res.bank, 'unknown');
});

test('upload summary: bank, totals, reconciliation', () => {
  const { text, items } = renderHdfc(OPENING, SAMPLE_ITEMS, {});
  const { summary } = parsePdfText(text);
  assert.equal(summary.bankLabel, 'HDFC Bank');
  assert.equal(summary.parsed, items.length);
  assert.equal(summary.firstDate, '2023-04-01');
  assert.equal(summary.lastDate, '2023-04-28');
  assert.equal(summary.confidence, 'high');
  assert.equal(summary.debits.count + summary.credits.count, items.length);
  assert.deepEqual(summary.warnings, []);
});
