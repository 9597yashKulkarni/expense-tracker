import assert from 'node:assert/strict';
import test, { after } from 'node:test';
import { pool } from '../src/db.js';
import { matchHeuristicSlug } from '../src/services/categoryHeuristics.js';
import { merchantKey, merchantLabel } from '../src/services/merchant.js';
import { pickFromHistory } from '../src/services/categorize.js';
import { slugify, uniqueSlug } from '../src/routes/categories.js';

after(() => pool.end());

const NARRATIONS = [
  ['UPI/412345678901/SWIGGY/swiggy@icici/Payment', 'swiggy'],
  ['UPI/DR/412345678901/ZOMATO/zomato@hdfcbank/Payment', 'zomato'],
  ['UPI-SWIGGY-swiggy@icici-ICIC0000007-412345678901-UPI', 'swiggy'],
  ['UPI/412345678901/MR RAHUL KUMAR/rahul@okaxis/Sent', 'rahul kumar'],
  ['UPI/CR/412345678901/Priya Sharma/priya@ybl/Rent', 'priya sharma'],
  ['POS 437546XXXXXX1234 SWIGGY BANGALORE IN', 'swiggy'],
  ['POS 437546XXXXXX1234 AMAZON PAY INDIA MUMBAI', 'amazon'],
  ['NEFT-HDFCN52026012345678-AMDOCS DEVELOPMENT CENTRE INDIA PVT LTD-SALARY', 'amdocs development centre'],
  ['IMPS-412345678901-RAHUL KUMAR-HDFC-XXXXXXXX1234-rent', 'rahul kumar'],
  ['NACH-DR-HDFC LIFE INSURANCE CO-123456', 'hdfc life insurance'],
  ['ACH D- TP ACH GROWW-1234567', 'groww'],
  ['ATM WDL 437546XXXXXX1234 BANGALORE', 'atm cash withdrawal'],
  ['NFS CASH WITHDRAWAL 12345678', 'atm cash withdrawal'],
  ['INT.PD:01-04-2026 TO 30-06-2026', 'interest credit'],
  ['Interest credited for the quarter', 'interest credit'],
  ['ECS/ICICI PRU LIFE/123456789', 'icici pru life'],
  ['UBER INDIA SYSTEMS PVT LTD', 'uber'],
  ['UPI/412345678901/OLA/olacabs@axl/Payment', 'ola'],
  ['BIGBASKET 1234', 'bigbasket'],
  ['UPI/412345678901/Blinkit/blinkitt@paytm/UPI', 'blinkit'],
  ['UPI/412345678901/Zepto/zepto@ybl/', 'zepto'],
  ['IRCTC 123456789', 'irctc'],
  ['UPI/412345678901/DMART AVENUE SUPERMARTS/dmart@hdfcbank/pay', 'dmart avenue supermarts'],
  ['Bharti Airtel Limited', 'bharti airtel'],
  ['UPI-JIO PREPAID-jio@sbi-SBIN0000001-5555-Recharge', 'jio prepaid'],
  ['UPI/412345678901/Flipkart Payments/flipkart@axisbank/Pay', 'flipkart payments'],
  ['UPI/412345678901/ZEROTHA BROKING LTD/zerodha@hdfcbank/', 'zerotha broking'],
  ['Zerodha Broking Ltd', 'zerodha broking'],
  ['UPI/412345678901/LIC OF INDIA/lic@icici/premium', 'lic of india'],
  ['NACH-DR-BAJAJ FINANCE LTD-98765432', 'bajaj finance'],
  ['POS 437546XXXXXX1234 DOMINOS PIZZA PUNE IN', 'dominos pizza'],
  ['UPI/CR/412345678901/AMAZON PAY/refund@apl/Refund', 'amazon'],
  ['NEFT CR-SBIN0001234-ACME TECHNOLOGIES PVT LTD-SALARY-N123456789', 'acme'],
  ['Swiggy', 'swiggy'],
  ['SWIGGY LIMITED', 'swiggy'],
  ['  swiggy   ', 'swiggy'],
  ['UPI/412345678901/Uber/uber.payu@hdfcbank/Payment', 'uber'],
  ['UPI/412345678901/MAKEMYTRIP INDIA PVT LTD/mmt@icici/pay', 'makemytrip'],
  ['UPI/412345678901/Netflix Entertainment Services/netflix@ybl/mandate', 'netflix entertainment'],
  ['POS 437546XXXXXX1234 STARBUCKS 12345 MUMBAI IN', 'starbucks'],
  ['UPI/DR/412345678901/PHONEPE RECHARGE/phonepe@ybl/Pay', 'phonepe recharge'],
  ['RTGS-HDFCR52026010100001-BUILDER CONSTRUCTIONS LTD', 'builder constructions'],
  ['UPI/DR/412345678901/Mrs Anita Verma/anita@oksbi/Gift', 'anita verma'],
  ['UPI/DR/412345678901/SRI SAI MEDICALS/paytm.s1@paytm/Pay', 'sai medicals'],
  ['BillDesk BBPS BESCOM ELECTRICITY 5551234567', 'billdesk bbps bescom'],
];

test('merchantKey normalises realistic Indian narrations', async (t) => {
  assert.ok(NARRATIONS.length >= 40);
  for (const [text, expected] of NARRATIONS) {
    await t.test(text, () => assert.equal(merchantKey(text), expected));
  }
});

test('merchantKey: payee wins, raw text is the fallback, junk gives empty', () => {
  assert.equal(merchantKey('Swiggy', 'UPI/1/ZOMATO/z@icici'), 'swiggy');
  assert.equal(merchantKey('', 'UPI/412345678901/ZOMATO/zomato@icici/Payment'), 'zomato');
  assert.equal(merchantKey(null, null), '');
  assert.equal(merchantKey('1234567890', null), '');
  assert.equal(merchantKey('x', 'UPI/412345678901/BIGBASKET/bb@ybl/p'), 'bigbasket');
});

test('merchantKey is stable across reference numbers, VPAs and cities', () => {
  const a = merchantKey('UPI/111111111111/SWIGGY/swiggy@icici/Payment');
  const b = merchantKey('UPI/999999999999/SWIGGY/swiggy.stores@axisbank/Payment');
  const c = merchantKey('POS 437546XXXXXX9999 SWIGGY MUMBAI IN');
  assert.equal(a, b);
  assert.equal(a, c);
});

test('merchantLabel is readable', () => {
  assert.equal(merchantLabel('swiggy'), 'Swiggy');
  assert.equal(merchantLabel('hdfc life insurance'), 'HDFC Life Insurance');
  assert.equal(merchantLabel('', 'Some Payee'), 'Some Payee');
});

test('heuristics: specific beats generic, direction-aware, bare upi/ does not categorise', () => {
  const h = (payee, direction = 'debit') => matchHeuristicSlug({ payee, rawText: payee }, direction);
  assert.equal(h('UPI/123/Swiggy Instamart/x@ybl'), 'groceries');
  assert.equal(h('UPI/123/Swiggy/x@ybl'), 'food-dining');
  assert.equal(h('Amazon Prime Membership'), 'subscriptions');
  assert.equal(h('Amazon Seller Services'), 'shopping');
  assert.equal(h('LIC Housing Finance'), 'emi-loans');
  assert.equal(h('LIC of India premium'), 'insurance');
  assert.equal(h('IRCTC'), 'travel');
  assert.equal(h('UPI/412345678901/Some Person/x@ybl/Pay'), null);
  assert.equal(h('NEFT-ABC-Some Person'), null);
  assert.equal(h('Barbeque Nation Hospitality'), 'food-dining');
  assert.equal(h('ATM WDL 1234'), 'cash-withdrawal');
  assert.equal(h('Cola Shop'), null, 'ola must not match inside another word');
  assert.equal(h('Refund from Amazon', 'credit'), 'refunds-cashback');
  assert.equal(h('INT.PD:01-04-2026 TO 30-06-2026', 'credit'), 'interest');
  assert.equal(h('Dividend INFOSYS', 'credit'), 'investment-returns');
  assert.equal(h('MF Redemption', 'credit'), 'investment-returns');
  assert.equal(h('Rent received tenant', 'credit'), 'rental-income');
  assert.equal(h('Expense reimbursement', 'credit'), 'reimbursements');
  assert.equal(h('Amdocs salary', 'credit'), 'salary');
  assert.equal(h('Swiggy', 'credit'), null, 'expense keyword never files a credit');
  assert.equal(h('Salary', 'debit'), null, 'income keyword never files a debit');
  assert.equal(h('Rent', 'debit'), 'rent');
  assert.equal(h('', 'debit'), null);
});

test('pickFromHistory: 60% threshold, tie goes to most recent', () => {
  assert.equal(pickFromHistory([]), null);
  assert.deepEqual(pickFromHistory([{ categoryId: 'a', n: 1, last: '2026-01-01' }]), { categoryId: 'a', share: 1 });
  assert.equal(pickFromHistory([{ categoryId: 'a', n: 3, last: '2026-01-01' }, { categoryId: 'b', n: 2, last: '2026-02-01' }])?.categoryId, 'a');
  assert.equal(pickFromHistory([{ categoryId: 'a', n: 2, last: '2026-01-01' }, { categoryId: 'b', n: 2, last: '2026-02-01' }]), null, '50% < 60%');
  assert.equal(pickFromHistory([{ categoryId: 'a', n: 2, last: '2026-01-01' }, { categoryId: 'b', n: 1, last: '2026-02-01' }])?.categoryId, 'a');
  assert.equal(pickFromHistory([{ categoryId: 'a', n: 2, last: '2026-01-01' }, { categoryId: 'b', n: 2, last: '2026-02-01' }], 0.5)?.categoryId, 'b', 'tie prefers most recent');
});

test('slug generation', () => {
  assert.equal(slugify('Pet Care & Vet'), 'pet-care-and-vet');
  assert.equal(slugify('  Café   Runs! '), 'cafe-runs');
  assert.equal(slugify('!!!'), 'category');
  assert.equal(uniqueSlug('pets', new Set(['food']), 'x'), 'pets');
  assert.equal(uniqueSlug('pets', new Set(['pets'])), 'pets-2');
  assert.equal(uniqueSlug('pets', ['pets', 'pets-2', 'pets-3']), 'pets-4');
});
