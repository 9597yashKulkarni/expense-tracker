import assert from 'node:assert/strict';
import test from 'node:test';
import XLSX from 'xlsx';
import { parsePdfText } from '../src/services/parsers/pdfParser.js';
import { rederiveRow, balanceCandidatesFromRaw, inferParserBank } from '../src/services/parsers/reparseRow.js';
import { rowsFromTable, normalizeDate, classifyHeader } from '../src/services/parsers/rowUtils.js';
import { parseExcelBufferDetailed } from '../src/services/parsers/excelParser.js';
import { evaluateRow, assignDedupeKey } from '../src/services/reparse.js';
import { makeTransactionDedupeKey } from '../src/services/dedupe.js';
import { SAMPLE_ITEMS, renderHdfc, renderIcici, renderSbi, renderAxis, renderKotak } from './parsing.fixtures.js';

const OPENING = 123456.78;

const RENDERERS = [
  ['hdfc', renderHdfc, { glued: true, wrap: 'tail' }],
  ['hdfc', renderHdfc, {}],
  ['icici', renderIcici, { glued: true, layout: 'B' }],
  ['icici', renderIcici, { layout: 'A' }],
  ['sbi', renderSbi, { glued: true }],
  ['axis', renderAxis, { glued: true }],
  ['kotak', renderKotak, { glued: true }],
];

for (const [bank, render, opts] of RENDERERS) {
  test(`re-deriving stored rows reproduces the import (${bank} ${JSON.stringify(opts)})`, () => {
    const { text } = render(OPENING, SAMPLE_ITEMS, opts);
    const { rows } = parsePdfText(text);
    assert.ok(rows.length > 5);
    rows.forEach((r, i) => {
      assert.equal(r.parserVersion, 2);
      const again = rederiveRow({ bank: r.bank, source: 'statement', rawText: r.rawText, prevBalance: r.prevBalance });
      assert.equal(again.ok, true, `row ${i}`);
      assert.equal(again.amount, r.amount);
      assert.equal(again.direction, r.direction);
      assert.equal(again.bookedAt, r.bookedAt);
      assert.equal(again.payee, r.payee);
      assert.equal(again.trusted, true);
      assert.equal(again.balance, r.balance);
    });
    // the previous balance of row n is the balance printed in row n-1's raw text
    for (let i = 1; i < rows.length; i++) {
      assert.ok(
        balanceCandidatesFromRaw(rows[i].bank, rows[i - 1].rawText).includes(rows[i].prevBalance),
        `prev balance of row ${i}`,
      );
    }
  });
}

test('without a previous balance a re-derived chain row is not trusted', () => {
  const { text } = renderIcici(OPENING, SAMPLE_ITEMS, { layout: 'B' });
  const { rows } = parsePdfText(text);
  const again = rederiveRow({ bank: 'icici', source: 'statement', rawText: rows[2].rawText, prevBalance: null });
  assert.equal(again.ok, true);
  assert.equal(again.trusted, false);
});

const SCB_SAMPLE = `
Standard Chartered
SCBL0036001
Date Value Date DescriptionCheque DepositWithdrawalBalance
01 Jun 202601 Jun 2026BALANCE FORWARD264,839.47
02 Jun 202602 Jun 2026UPI/123/CAFE100.00264,739.47
06 Jun 202606 Jun 2026011640904255798NACH DR IW:SCBL7010804252000659INDIAN BANK IDIB00290000026898SCBL003600120,550.00244,189.47
09 Jun 202609 Jun 2026NEFT SALARY112275.00356,464.47
`;

test('SCB rows: legacy raw text (no stored previous balance) is re-derived from the neighbour chunk', () => {
  const { rows, bank } = parsePdfText(SCB_SAMPLE);
  assert.equal(bank, 'scb');
  assert.equal(rows.length, 3);
  assert.equal(rows[0].prevBalance, 264839.47);
  assert.equal(inferParserBank({ parserBank: null, source: 'statement', rawText: rows[1].rawText }), 'scb');
  const prev = balanceCandidatesFromRaw('scb', rows[0].rawText)[0];
  assert.equal(prev, 264739.47);
  const again = rederiveRow({ bank: 'scb', source: 'statement', rawText: rows[1].rawText, prevBalance: prev });
  assert.equal(again.amount, 20550);
  assert.equal(again.direction, 'debit');
  assert.equal(again.trusted, true);
  assert.equal(rows[2].amount, 112275);
  assert.equal(rows[2].direction, 'credit');
});

function dbRow(over) {
  return {
    id: 'r1',
    account_id: 'a1',
    booked_at: '2026-06-06',
    amount: 120550,
    direction: 'debit',
    payee: 'Indian Bank (NACH)',
    note: null,
    source: 'statement',
    dedupe_key: 'old',
    raw_text: null,
    category_id: null,
    needs_review: true,
    parser_bank: null,
    parser_version: null,
    prev_balance: null,
    prev_raw: null,
    ...over,
  };
}

test('evaluateRow: an older parser read 1,20,550 instead of 20,550 -> trusted correction', () => {
  const { rows } = parsePdfText(SCB_SAMPLE);
  const ev = evaluateRow(
    dbRow({ raw_text: rows[1].rawText, prev_raw: rows[0].rawText }),
  );
  assert.equal(ev.status, 'change');
  assert.deepEqual(ev.fields, ['amount']);
  assert.equal(ev.next.amount, 20550);
  assert.equal(ev.next.direction, 'debit');
});

test('evaluateRow: unchanged rows are stamped, unverifiable differences are skipped', () => {
  const { rows } = parsePdfText(SCB_SAMPLE);
  const same = evaluateRow(
    dbRow({ raw_text: rows[1].rawText, prev_raw: rows[0].rawText, amount: 20550, payee: rows[1].payee }),
  );
  assert.equal(same.status, 'unchanged');
  assert.equal(same.stamp.bank, 'scb');
  const noPrev = evaluateRow(dbRow({ raw_text: rows[1].rawText, prev_raw: null }));
  assert.equal(noPrev.status, 'skipped');
  assert.equal(noPrev.reason, 'unverified');
  const manualLooking = evaluateRow(dbRow({ raw_text: 'Lunch with team', prev_raw: null }));
  assert.equal(manualLooking.status, 'skipped');
  assert.equal(manualLooking.reason, 'no_reparse_support');
});

test('evaluateRow: includePayee=false leaves the payee alone', () => {
  const { rows } = parsePdfText(SCB_SAMPLE);
  const ev = evaluateRow(
    dbRow({ raw_text: rows[1].rawText, prev_raw: rows[0].rawText, amount: 20550, payee: 'My own label' }),
    { includePayee: false },
  );
  assert.equal(ev.status, 'unchanged');
  const withPayee = evaluateRow(
    dbRow({ raw_text: rows[1].rawText, prev_raw: rows[0].rawText, amount: 20550, payee: 'My own label' }),
  );
  assert.equal(withPayee.status, 'change');
  assert.deepEqual(withPayee.fields, ['payee']);
});

test('email rows are re-read without touching the date', () => {
  const ev = evaluateRow(
    dbRow({
      source: 'email',
      amount: 4500,
      direction: 'debit',
      payee: 'swiggy@upi',
      booked_at: '2026-10-24',
      raw_text: 'Rs. 450.00 debited on 24-10-2026 UPI-Swiggy VPA: swiggy@upi',
    }),
  );
  assert.equal(ev.status, 'change');
  assert.equal(ev.next.amount, 450);
  assert.equal(ev.next.bookedAt, '2026-10-24');
});

test('assignDedupeKey: scheme matches the importer, look-alikes get the next occurrence, duplicates collide', () => {
  const next = { bookedAt: '2026-06-06', amount: 20550, direction: 'debit', payee: 'Indian Bank (NACH)' };
  const row = { id: 'x', account_id: 'acc', raw_text: 'RAW-X' };
  const base = makeTransactionDedupeKey('u1', { accountId: 'acc', ...next });
  const first = assignDedupeKey('u1', row, next, new Map());
  assert.equal(first.key, base);

  const lookalike = new Map([[base, { id: 'other', raw: 'RAW-OTHER' }]]);
  const second = assignDedupeKey('u1', row, next, lookalike);
  assert.equal(second.key, makeTransactionDedupeKey('u1', { accountId: 'acc', ...next, occurrence: 1 }));
  assert.ok(second.key.length === 32 && second.key !== base);

  const duplicate = new Map([[base, { id: 'other', raw: 'RAW-X' }]]);
  const third = assignDedupeKey('u1', row, next, duplicate);
  assert.equal(third.collision.reason, 'duplicate');
  assert.equal(third.collision.conflictsWith, 'other');

  const self = new Map([[base, { id: 'x', raw: 'RAW-X' }]]);
  assert.equal(assignDedupeKey('u1', row, next, self).key, base);
});

// ---- spreadsheet exports ---------------------------------------------------------------------

test('classifyHeader recognises bank export column names', () => {
  const cases = {
    'Withdrawal Amt.': 'withdrawal',
    'Deposit Amt.': 'deposit',
    'Closing Balance': 'balance',
    'Chq./Ref.No.': 'ref',
    'Value Dt': 'valueDate',
    'Narration': 'payee',
    'Withdrawal Amount (INR)': 'withdrawal',
    'Deposit Amount (INR)': 'deposit',
    'Balance (INR)': 'balance',
    'Transaction Remarks': 'payee',
    'Txn Date': 'date',
    'Value Date': 'valueDate',
    Debit: 'withdrawal',
    Credit: 'deposit',
    'Tran Date': 'date',
    Particulars: 'payee',
    'Withdrawal(Dr)/Deposit(Cr)': 'combined',
    'Dr/Cr': 'direction',
    'Init. Br': null,
    'S No.': null,
  };
  for (const [h, role] of Object.entries(cases)) assert.equal(classifyHeader(h), role, h);
});

test('rowsFromTable: HDFC export with title rows, Withdrawal Amt. / Deposit Amt. / Closing Balance', () => {
  const rows = rowsFromTable([
    ['HDFC BANK Ltd.', '', '', '', '', '', ''],
    ['Account Statement', '', '', '', '', '', ''],
    ['Date', 'Narration', 'Chq./Ref.No.', 'Value Dt', 'Withdrawal Amt.', 'Deposit Amt.', 'Closing Balance'],
    ['01/04/23', 'UPI-SWIGGY-SWIGGY@ICICI', '0000309012345678', '01/04/23', '450.00', '', '1,23,006.78'],
    ['03/04/23', 'NEFT CR-AMDOCS', 'N1', '03/04/23', '', '1,85,000.00', '3,08,006.78'],
  ]);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].bookedAt, '2023-04-01');
  assert.equal(rows[0].amount, 450);
  assert.equal(rows[0].direction, 'debit');
  assert.equal(rows[1].direction, 'credit');
  assert.equal(rows[1].amount, 185000);
  assert.equal(rows[1].confidence, 'chain');
});

test('rowsFromTable: ICICI Withdrawal/Deposit (INR), SBI Debit/Credit, Axis Particulars, Kotak Dr/Cr', () => {
  const icici = rowsFromTable([
    ['S No.', 'Value Date', 'Transaction Date', 'Cheque Number', 'Transaction Remarks', 'Withdrawal Amount (INR)', 'Deposit Amount (INR)', 'Balance (INR)'],
    [1, '01/04/2023', '01/04/2023', '-', 'UPI/309/x', 450, 0, 1000],
    [2, '02/04/2023', '02/04/2023', '-', 'SALARY', 0, 5000, 6000],
  ]);
  assert.deepEqual(icici.map((r) => [r.amount, r.direction]), [[450, 'debit'], [5000, 'credit']]);

  const sbi = rowsFromTable([
    ['Txn Date', 'Value Date', 'Description', 'Ref No./Cheque No.', 'Debit', 'Credit', 'Balance'],
    ['1 Apr 2023', '1 Apr 2023', 'TO TRANSFER', '', '450.00', '', '1,23,006.78'],
    ['3 Apr 2023', '3 Apr 2023', 'BY TRANSFER', '', '', '1,85,000.00', '3,08,006.78'],
  ]);
  assert.deepEqual(sbi.map((r) => [r.bookedAt, r.amount, r.direction]), [
    ['2023-04-01', 450, 'debit'],
    ['2023-04-03', 185000, 'credit'],
  ]);

  const axis = rowsFromTable([
    ['Tran Date', 'Chq No', 'Particulars', 'Debit', 'Credit', 'Balance', 'Init. Br'],
    ['01-04-2023', '', 'UPI/P2A/309/NAME', '450.00', '', '1,23,006.78', '6012'],
  ]);
  assert.equal(axis[0].amount, 450);
  assert.equal(axis[0].payee, 'UPI/P2A/309/NAME');

  const kotak = rowsFromTable([
    ['Date', 'Narration', 'Chq/Ref No.', 'Withdrawal (Dr)/ Deposit (Cr)', 'Balance'],
    ['01-04-2023', 'UPI/SWIGGY', '309', '450.00(Dr)', '1,23,006.78(Cr)'],
    ['03-04-2023', 'SALARY', '1', '1,85,000.00(Cr)', '3,08,006.78(Cr)'],
  ]);
  assert.deepEqual(kotak.map((r) => [r.amount, r.direction]), [[450, 'debit'], [185000, 'credit']]);

  const drcr = rowsFromTable([
    ['Date', 'Description', 'Amount', 'Dr/Cr'],
    ['01/04/2023', 'Rent', '15,000.00', 'Dr'],
    ['02/04/2023', 'Refund', '500.00', 'Cr'],
  ]);
  assert.deepEqual(drcr.map((r) => r.direction), ['debit', 'credit']);
});

test('rowsFromTable: balance movement supplies a missing amount and decides direction', () => {
  const rows = rowsFromTable([
    ['Date', 'Narration', 'Closing Balance', 'Withdrawal Amt.', 'Deposit Amt.'],
    ['01/04/23', 'Opening', '1000.00', '', ''],
    ['02/04/23', 'Something', '750.00', '', ''],
    ['03/04/23', 'Something else', '1,750.00', '', ''],
  ]);
  assert.deepEqual(rows.map((r) => [r.amount, r.direction]), [[250, 'debit'], [1000, 'credit']]);
});

test('Excel .xlsx with real date cells and CSV with dd/mm dates both import correctly', () => {
  const aoa = [
    ['Kotak Mahindra Bank', '', '', '', ''],
    ['Date', 'Narration', 'Chq/Ref No.', 'Withdrawal (Dr)/ Deposit (Cr)', 'Balance'],
    [new Date(2023, 3, 1), 'UPI/SWIGGY', '309', '450.00(Dr)', '1,23,006.78(Cr)'],
    [new Date(2023, 3, 3), 'SALARY', '1', '1,85,000.00(Cr)', '3,08,006.78(Cr)'],
  ];
  const ws = XLSX.utils.aoa_to_sheet(aoa, { cellDates: true });
  const wb = XLSX.utils.book_new();
  XLSX.utils.book_append_sheet(wb, ws, 'Statement');
  const xlsx = XLSX.write(wb, { type: 'buffer', bookType: 'xlsx', cellDates: true });
  const res = parseExcelBufferDetailed(xlsx);
  assert.equal(res.bank, 'kotak');
  assert.equal(res.format, 'xlsx');
  assert.deepEqual(res.rows.map((r) => [r.bookedAt, r.amount, r.direction]), [
    ['2023-04-01', 450, 'debit'],
    ['2023-04-03', 185000, 'credit'],
  ]);

  const csv = Buffer.from(
    'HDFC BANK Ltd.\nDate,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance\n' +
      '01/04/23,UPI-SWIGGY,309,01/04/23,450.00,,"1,23,006.78"\n' +
      '03/04/23,NEFT CR-AMDOCS,N1,03/04/23,,"1,85,000.00","3,08,006.78"\n',
  );
  const c = parseExcelBufferDetailed(csv);
  assert.equal(c.bank, 'hdfc');
  assert.equal(c.format, 'csv');
  assert.deepEqual(c.rows.map((r) => [r.bookedAt, r.amount, r.direction]), [
    ['2023-04-01', 450, 'debit'],
    ['2023-04-03', 185000, 'credit'],
  ]);
});

test('spreadsheet rows can be re-derived from their stored raw text', () => {
  const rows = rowsFromTable([
    ['Date', 'Narration', 'Withdrawal Amt.', 'Deposit Amt.', 'Closing Balance'],
    ['01/04/23', 'UPI-SWIGGY', '450.00', '', '1,000.00'],
  ]);
  const again = rederiveRow({ bank: 'excel', source: 'statement', rawText: rows[0].rawText, prevBalance: null });
  assert.equal(again.ok, true);
  assert.equal(again.amount, 450);
  assert.equal(again.direction, 'debit');
  assert.equal(again.trusted, true);
  assert.equal(inferParserBank({ source: 'statement', rawText: rows[0].rawText }), 'excel');
});

test('normalizeDate: extra spreadsheet formats', () => {
  assert.equal(normalizeDate('01-Apr-2023'), '2023-04-01');
  assert.equal(normalizeDate('1 Apr 2023'), '2023-04-01');
  assert.equal(normalizeDate('Apr 1, 2023'), '2023-04-01');
  assert.equal(normalizeDate('2023-04-01T00:00:00.000Z'), '2023-04-01');
  assert.equal(normalizeDate(new Date(2023, 3, 1)), '2023-04-01');
  assert.equal(normalizeDate('01/04/23'), '2023-04-01');
  assert.equal(normalizeDate('nonsense'), null);
});
