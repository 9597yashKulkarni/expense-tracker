import test from 'node:test';
import assert from 'node:assert/strict';
import { detectTransferPairs, isPairable, matchNameHint, suggestTransfers } from '../src/services/transfers.js';

const row = (id, userId, accountId, bookedAt, amount, direction, extra = {}) =>
  ({ id, userId, accountId, bookedAt, amount, direction, shared: true, ...extra });

test('pairs opposite rows across two users when both accounts are shared', () => {
  const pairs = detectTransferPairs([
    row('d', 'u1', 'A', '2026-10-01', 327000, 'debit'),
    row('c', 'u2', 'B', '2026-10-02', 327000, 'credit'),
  ]);
  assert.deepEqual(pairs.map((p) => [p.debitId, p.creditId]), [['d', 'c']]);
});

test('does not pair across users when either account is not shared', () => {
  assert.equal(detectTransferPairs([
    row('d', 'u1', 'A', '2026-10-01', 500, 'debit', { shared: false }),
    row('c', 'u2', 'B', '2026-10-01', 500, 'credit'),
  ]).length, 0);
  assert.equal(suggestTransfers([
    row('d', 'u1', 'A', '2026-10-01', 500, 'debit'),
    row('c', 'u2', 'B', '2026-10-04', 500, 'credit', { shared: false }),
  ]).pairs.length, 0);
});

test('same-user pairs ignore the shared flag', () => {
  assert.equal(detectTransferPairs([
    row('d', 'u1', 'A', '2026-10-01', 500, 'debit', { shared: false }),
    row('c', 'u1', 'B', '2026-10-01', 500, 'credit', { shared: false }),
  ]).length, 1);
});

test('3-5 day cross-user gap is a suggestion, not an auto pair', () => {
  const rows = [
    row('d', 'u1', 'A', '2026-10-01', 900, 'debit'),
    row('c', 'u2', 'B', '2026-10-05', 900, 'credit'),
  ];
  assert.equal(detectTransferPairs(rows).length, 0);
  assert.equal(suggestTransfers(rows).pairs.length, 1);
});

test('ten equal credits from the partner pair one-to-one with ten debits', () => {
  const rows = [];
  for (let i = 0; i < 10; i += 1) {
    const day = String(i + 1).padStart(2, '0');
    rows.push(row(`d${i}`, 'u1', 'A', `2026-10-${day}`, 32700, 'debit'));
    rows.push(row(`c${i}`, 'u2', 'B', `2026-10-${day}`, 32700, 'credit'));
  }
  assert.equal(detectTransferPairs(rows).length, 10);
});

test('flagged-but-unlinked transfers can still be paired; unflagged-manual rows cannot', () => {
  assert.equal(isPairable({ isTransfer: true, transferSource: 'manual' }), true);
  assert.equal(isPairable({ isTransfer: false, transferSource: 'manual' }), false);
  assert.equal(isPairable({ isTransfer: true, transferPairId: 'x', transferSource: 'auto' }), false);
});

test('name hint matches fuzzy household member names', () => {
  const names = [{ label: 'Gauri Vivek Ballal', kind: 'member' }, { label: 'SCB Savings', kind: 'account' }];
  assert.equal(matchNameHint({ payee: 'GAURI VIVEK BALLAL' }, names)?.kind, 'member');
  assert.equal(matchNameHint({ payee: 'UPI/Gauri V Ballal/okaxis' }, names)?.label, 'Gauri Vivek Ballal');
  assert.equal(matchNameHint({ payee: 'Vivek Traders' }, names), null);
  assert.equal(matchNameHint({ payee: 'Gauri Stores' }, names), null);
});

test('singles get a "Looks like money from" reason and skip flagged rows', () => {
  const names = [{ label: 'Gauri Vivek Ballal', kind: 'member' }];
  const s = suggestTransfers([
    row('a', 'u1', 'A', '2026-10-01', 1000, 'credit', { payee: 'GAURI VIVEK BALLAL' }),
    row('b', 'u1', 'A', '2026-10-02', 1000, 'credit', { payee: 'GAURI VIVEK BALLAL', isTransfer: true, transferSource: 'manual' }),
  ], { names });
  assert.equal(s.singles.length, 1);
  assert.equal(s.singles[0].reason, 'Looks like money from Gauri Vivek Ballal');
});
