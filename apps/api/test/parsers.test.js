import assert from 'node:assert/strict';
import test from 'node:test';
import { parseEmailAlerts } from '../src/services/parsers/emailParser.js';
import { parsePdfText } from '../src/services/parsers/pdfParser.js';
import { extractTxnAndBalance } from '../src/services/parsers/scbParser.js';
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

test('extractTxnAndBalance handles glued SCBL prefix', () => {
  const r = extractTxnAndBalance('NACH DR IW:SCBL003600120,550.00244,289.47', 264839.47);
  assert.equal(r.amount, 20550);
  assert.equal(r.balance, 244289.47);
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
