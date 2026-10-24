import test from 'node:test';
import assert from 'node:assert/strict';
import {
  acceptableSuggestions,
  detectTransferPairs,
  looksLikeSelfTransfer,
  suggestTransfers,
} from '../src/services/transfers.js';
import { closingBalanceFromRows } from '../src/services/balances.js';

const row = (id, accountId, bookedAt, amount, direction, extra = {}) => ({ id, accountId, bookedAt, amount, direction, ...extra });

test('pairs opposite rows in different accounts within 2 days', () => {
  const pairs = detectTransferPairs([
    row('d1', 'A', '2026-10-01', 5000, 'debit'),
    row('c1', 'B', '2026-10-03', 5000, 'credit'),
  ]);
  assert.deepEqual(pairs.map((p) => [p.debitId, p.creditId]), [['d1', 'c1']]);
});

test('does not pair same account, same direction, other amount or beyond window', () => {
  assert.equal(detectTransferPairs([row('d', 'A', '2026-10-01', 100, 'debit'), row('c', 'A', '2026-10-01', 100, 'credit')]).length, 0);
  assert.equal(detectTransferPairs([row('d', 'A', '2026-10-01', 100, 'debit'), row('c', 'B', '2026-10-01', 100, 'debit')]).length, 0);
  assert.equal(detectTransferPairs([row('d', 'A', '2026-10-01', 100, 'debit'), row('c', 'B', '2026-10-01', 100.5, 'credit')]).length, 0);
  assert.equal(detectTransferPairs([row('d', 'A', '2026-10-01', 100, 'debit'), row('c', 'B', '2026-10-04', 100, 'credit')]).length, 0);
});

test('month boundary dates are compared as real days', () => {
  assert.equal(detectTransferPairs([row('d', 'A', '2026-09-30', 10, 'debit'), row('c', 'B', '2026-10-02', 10, 'credit')]).length, 1);
});

test('ambiguous candidates in different accounts are not auto-paired but suggested', () => {
  const rows = [
    row('d', 'A', '2026-10-01', 700, 'debit'),
    row('c1', 'B', '2026-10-01', 700, 'credit'),
    row('c2', 'C', '2026-10-01', 700, 'credit'),
  ];
  assert.equal(detectTransferPairs(rows).length, 0);
  const s = suggestTransfers(rows);
  assert.equal(s.pairs.length, 2);
  assert.equal(acceptableSuggestions(s.pairs).length, 0);
});

test('prefers the closest date', () => {
  const pairs = detectTransferPairs([
    row('d', 'A', '2026-10-05', 900, 'debit'),
    row('c1', 'B', '2026-10-03', 900, 'credit'),
    row('c2', 'B', '2026-10-05', 900, 'credit'),
  ]);
  assert.deepEqual(pairs.map((p) => p.creditId), ['c2']);
});

test('identical repeated transfers pair one-to-one', () => {
  const pairs = detectTransferPairs([
    row('d1', 'A', '2026-10-01', 50, 'debit'), row('d2', 'A', '2026-10-01', 50, 'debit'),
    row('c1', 'B', '2026-10-01', 50, 'credit'), row('c2', 'B', '2026-10-01', 50, 'credit'),
  ]);
  assert.equal(pairs.length, 2);
  assert.equal(new Set(pairs.flatMap((p) => [p.debitId, p.creditId])).size, 4);
});

test('already paired or manually decided rows are skipped', () => {
  const rows = [
    row('d', 'A', '2026-10-01', 5, 'debit', { transferSource: 'manual' }),
    row('c', 'B', '2026-10-01', 5, 'credit'),
  ];
  assert.equal(detectTransferPairs(rows).length, 0);
});

test('suggestions: 3-5 day gap and one-sided self-transfer narration', () => {
  const s = suggestTransfers([
    row('d', 'A', '2026-10-01', 300, 'debit'),
    row('c', 'B', '2026-10-05', 300, 'credit'),
    row('x', 'A', '2026-10-09', 1234, 'debit', { payee: 'NEFT to own account' }),
    row('y', 'A', '2026-10-10', 77, 'debit', { payee: 'Swiggy' }),
  ]);
  assert.equal(s.pairs.length, 1);
  assert.equal(s.pairs[0].days, 4);
  assert.deepEqual(s.singles.map((x) => x.txnId), ['x']);
  assert.equal(acceptableSuggestions(s.pairs).length, 1);
});

test('self-transfer narration detection', () => {
  assert.ok(looksLikeSelfTransfer('FUND TRANSFER SELF TRANSFER'));
  assert.ok(!looksLikeSelfTransfer('UPI/Swiggy'));
});

test('closing balance comes from the latest dated row carrying a balance', () => {
  assert.deepEqual(
    closingBalanceFromRows([
      { bookedAt: '2026-10-01', balance: 100 },
      { bookedAt: '2026-10-03', balance: 250.5 },
      { bookedAt: '2026-10-03', balance: 300 },
      { bookedAt: '2026-10-02', balance: 1 },
    ]),
    { asOf: '2026-10-03', balance: 300 },
  );
  assert.equal(closingBalanceFromRows([{ bookedAt: '2026-10-01' }]), null);
});
