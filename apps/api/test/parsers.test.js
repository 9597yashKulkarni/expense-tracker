import assert from 'node:assert/strict';
import test from 'node:test';
import { parseEmailAlerts } from '../src/services/parsers/emailParser.js';
import { parsePdfText } from '../src/services/parsers/pdfParser.js';
import { extractTxnAndBalance, extractFromBalanceMovement, parseScbText } from '../src/services/parsers/scbParser.js';
import { normalizeDate, parseAmount, rowsFromTable } from '../src/services/parsers/rowUtils.js';

test('normalizeDate handles DD/MM/YYYY and ISO', () => {
  assert.equal(normalizeDate('24/10/2026'), '2026-10-24');
  assert.equal(normalizeDate('2026-10-01'), '2026-10-01');
});

test('parseAmount strips INR formatting', () => {
  assert.equal(parseAmount('1,234.50'), 1234.5);
  assert.equal(parseAmount('₹ 450'), 450);
});

test('parseEmailAlerts extracts HDFC-style debit', () => {
  const rows = parseEmailAlerts({
    subject: 'Debit Alert',
    text: 'Rs. 450.00 debited on 24-10-2026 UPI-Swiggy VPA: swiggy@upi',
  });
  assert.ok(rows.length >= 1);
  assert.equal(rows[0].amount, 450);
  assert.equal(rows[0].direction, 'debit');
  assert.equal(rows[0].bookedAt, '2026-10-24');
});

test('rowsFromTable maps header row', () => {
  const rows = rowsFromTable([
    ['Date', 'Amount', 'Description'],
    ['01/10/2026', '500', 'Groceries'],
  ]);
  assert.equal(rows.length, 1);
  assert.equal(rows[0].bookedAt, '2026-10-01');
  assert.equal(rows[0].amount, 500);
});

test('rowsFromTable maps Deposit and Withdrawal columns', () => {
  const rows = rowsFromTable([
    ['Date', 'Description', 'Deposit', 'Withdrawal', 'Balance'],
    ['01/10/2026', 'Salary', '85000', '', '85000'],
    ['02/10/2026', 'Rent', '', '15000', '70000'],
  ]);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].direction, 'credit');
  assert.equal(rows[0].amount, 85000);
  assert.equal(rows[1].direction, 'debit');
  assert.equal(rows[1].amount, 15000);
});

test('parsePdfText SBI Dr/Cr lines', () => {
  const sample = `
State Bank of India
Account Statement
24-10-2026 UPI-SWIGGY 450.00 Dr
23-10-2026 NEFT SALARY 85000.00 Cr
22-10-2026 ATM CASH 2000.00 Dr
21-10-2026 IMPS RENT 15000.00 Dr
`;
  const { rows, bank } = parsePdfText(sample);
  assert.equal(bank, 'sbi');
  assert.ok(rows.length >= 3);
  assert.equal(rows[0].direction, 'debit');
  assert.equal(rows[1].direction, 'credit');
});

test('normalizeDate parses DD Mon YYYY', () => {
  assert.equal(normalizeDate('02 Jun 2026'), '2026-06-02');
});

test('extractTxnAndBalance reads Withdrawal column (SCBL ref glued, not narration)', () => {
  const r = extractTxnAndBalance('NACH DR IW:SCBL003600120,550.00244,289.47', 264839.47);
  assert.equal(r.amount, 20550);
  assert.equal(r.balance, 244289.47);
});

test('extractTxnAndBalance without balance chain requires SCBL column pattern', () => {
  const ok = extractTxnAndBalance('NACH DR IW:SCBL003600120,550.00244,289.47', null);
  assert.equal(ok?.amount, 20550);
  const bad = extractTxnAndBalance('NACH DR IW:SCBL003600120,550.00244,289.47', 100000);
  assert.equal(bad, null);
});

test('parsePdfText SCB uses Deposit/Withdrawal/Balance header layout', () => {
  const sample = `
Standard Chartered
SCBL0036001
Date Value Date DescriptionCheque DepositWithdrawalBalance
01 Jun 202601 Jun 2026BALANCE FORWARD264,839.47
02 Jun 202602 Jun 2026UPI/123/CAFE100.00264,739.47
06 Jun 202606 Jun 2026011640904255798NACH DR IW:SCBL7010804252000659INDIAN BANK IDIB00290000026898SCBL003600120,550.00244,289.47
08 Jun 202608 Jun 202607 Jun 20260000THW9M6MVY2JTZA261570527186NACH DR IW:SCBL7023003220000152GROWW PAY SERVICES PNACH00000000057795SCBL003600110,000.00234,289.47
09 Jun 202609 Jun 2026NEFT SALARY112275.00244,289.47
10 Jun 202610 Jun 2026PURCHASE RELIANCE RETAIL LTDPUNE6160216869829,066.88223,502.59
11 Jun 202611 Jun 2026ATM WITHDRAWAL32562,500.00221,002.59
`;
  const { rows, bank } = parsePdfText(sample);
  assert.equal(bank, 'scb');
  assert.ok(rows.length >= 3);
  const nach = rows.find((x) => x.amount === 20550);
  assert.ok(nach);
  assert.notEqual(nach.amount, 120550);
});

test('extractTxnAndBalance handles card purchase and ATM', () => {
  const purchase = extractTxnAndBalance(
    'PURCHASE RELIANCE RETAIL LTDPUNE6160216869829,066.88223,502.59',
    232819.47,
  );
  assert.equal(purchase.amount, 9066.88);
  const atm = extractTxnAndBalance('ATM WITHDRAWAL32562,500.00221,002.59', 223502.59);
  assert.equal(atm.amount, 2500);
});

test('parsePdfText Axis generic lines', () => {
  const sample = `
Axis Bank
01/10/2026 UPI ZOMATO Rs. 320.00 debited
02/10/2026 NEFT credited Rs. 5000.00
03/10/2026 POS AMAZON Rs. 1299.50 debited
04/10/2026 UPI IRCTC Rs. 450.00 debited
`;
  const { rows, bank } = parsePdfText(sample);
  assert.equal(bank, 'axis');
  assert.ok(rows.length >= 3);
});

test('extractFromBalanceMovement uses the balance delta when no amount column is readable', () => {
  const r = extractFromBalanceMovement('UPI/1/CAFE8,766.00', 10000);
  assert.equal(r.amount, 1234);
  assert.equal(r.balance, 8766);
  assert.equal(extractFromBalanceMovement('UPI/1/CAFE8,766.00', null), null);
});

test('parseScbText keeps following rows when one row has no readable amount column', () => {
  const sample = `
Standard Chartered
SCBL0036001
Date Value Date DescriptionCheque DepositWithdrawalBalance
01 Jun 202601 Jun 2026BALANCE FORWARD10,000.00
02 Jun 202602 Jun 2026UPI/1/CAFE8,766.00
03 Jun 202603 Jun 2026UPI/2/SHOP100.00 8,666.00
`;
  const rows = parseScbText(sample);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].amount, 1234);
  assert.equal(rows[0].direction, 'debit');
  assert.equal(rows[1].amount, 100);
});
