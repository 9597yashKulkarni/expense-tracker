import test from 'node:test';
import assert from 'node:assert/strict';
import { dedupeJointTransactions, dedupeJointNetWorthRows, householdTransactionsSql } from '../src/services/householdCore.js';

const row = (account_id, over = {}) => ({
  account_id, joint_group_id: 'g1', booked_at: '2026-03-01', amount: 500, direction: 'debit',
  merchant_key: 'swiggy', payee: 'Swiggy', ...over,
});

test('same joint txn imported by both partners is counted once', () => {
  const out = dedupeJointTransactions([row('a'), row('b')]);
  assert.equal(out.length, 1);
});

test('genuine repeats within one account are kept', () => {
  const out = dedupeJointTransactions([row('a'), row('a'), row('b'), row('b')]);
  assert.equal(out.length, 2);
  const three = dedupeJointTransactions([row('a'), row('a'), row('a'), row('b')]);
  assert.equal(three.length, 3);
});

test('rows only in one joint account survive; different amounts are distinct', () => {
  const out = dedupeJointTransactions([row('a'), row('b', { amount: 501 })]);
  assert.equal(out.length, 2);
});

test('non-joint accounts are untouched', () => {
  const rows = [row('a', { joint_group_id: null }), row('b', { joint_group_id: null })];
  assert.equal(dedupeJointTransactions(rows).length, 2);
});

test('payee fallback when merchant_key missing', () => {
  const out = dedupeJointTransactions([row('a', { merchant_key: null }), row('b', { merchant_key: '', payee: 'SWIGGY' })]);
  assert.equal(out.length, 1);
});

test('net worth keeps latest balance per joint group only', () => {
  const rows = [
    { account_id: 'a', joint_group_id: 'g1', snapshot_date: '2026-03-01' },
    { account_id: 'b', joint_group_id: 'g1', snapshot_date: '2026-03-10' },
    { account_id: 'c', joint_group_id: null, snapshot_date: '2026-01-01' },
  ];
  assert.deepEqual(dedupeJointNetWorthRows(rows).map((r) => r.account_id), ['b', 'c']);
});

test('household SQL excludes personal and transfer rows', () => {
  const sql = householdTransactionsSql('$1');
  assert.match(sql, /is_personal = false/);
  assert.match(sql, /is_transfer = false/);
});
