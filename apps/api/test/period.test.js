import assert from 'node:assert/strict';
import test from 'node:test';
import { makeTransactionDedupeKey } from '../src/services/dedupe.js';
import { periodClause, resolvePeriod } from '../src/services/period.js';

test('resolvePeriod month, year and all', () => {
  const m = resolvePeriod({ month: '2026-12' });
  assert.deepEqual([m.kind, m.start, m.end], ['month', '2026-12-01', '2027-01-01']);
  const y = resolvePeriod({ period: 'year', year: '2025' });
  assert.deepEqual([y.kind, y.start, y.end], ['year', '2025-01-01', '2026-01-01']);
  const all = resolvePeriod({ period: 'all' });
  assert.deepEqual([all.kind, all.start, all.end], ['all', null, null]);
});

test('resolvePeriod defaults and unbounded mode', () => {
  assert.equal(resolvePeriod({}).kind, 'month');
  assert.equal(resolvePeriod({}, { defaultKind: null }).kind, null);
  assert.equal(resolvePeriod({ period: 'year', month: '2024-05' }).year, '2024');
});

test('periodClause adds only the bounds that exist', () => {
  const params = ['u'];
  const sql = periodClause(resolvePeriod({ period: 'year', year: '2026' }), 't.booked_at', params);
  assert.equal(params.length, 3);
  assert.match(sql, /t\.booked_at >= \$2::date AND t\.booked_at < \$3::date/);
  assert.equal(periodClause(resolvePeriod({ period: 'all' }), 't.booked_at', ['u']), '');
});

test('dedupe key differs per occurrence but occurrence 0 matches the legacy key', () => {
  const base = { accountId: 'a', bookedAt: '2026-01-01', amount: 10, direction: 'debit', payee: 'X' };
  const k0 = makeTransactionDedupeKey('u', base);
  assert.equal(makeTransactionDedupeKey('u', { ...base, occurrence: 0 }), k0);
  assert.notEqual(makeTransactionDedupeKey('u', { ...base, occurrence: 1 }), k0);
});
