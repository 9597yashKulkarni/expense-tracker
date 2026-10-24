import assert from 'node:assert/strict';
import test from 'node:test';
import {
  HOUSEHOLD_MAX_MEMBERS,
  HouseholdError,
  assertCanAddMember,
  assertInviteRedeemable,
  budgetStatus,
  buildNetWorth,
  formatInviteCode,
  generateInviteCode,
  inviteExpiry,
  inviteStatus,
  isAccountShared,
  normalizeInviteCode,
  resolveShareUpdate,
  sharedAccountsSql,
} from '../src/services/householdCore.js';

const NOW = new Date('2026-10-24T10:00:00Z');
const future = new Date(NOW.getTime() + 86400000).toISOString();
const past = new Date(NOW.getTime() - 86400000).toISOString();

test('invite codes: generated shape, normalisation and display format', () => {
  const code = generateInviteCode();
  assert.equal(code.length, 8);
  assert.match(code, /^[A-HJKMNP-Z2-9]{8}$/);
  assert.equal(normalizeInviteCode(formatInviteCode(code)), code);
  assert.equal(normalizeInviteCode(' abcd-efgh '), 'ABCDEFGH');
  assert.equal(normalizeInviteCode('ABCD-EFG'), null);
  assert.equal(normalizeInviteCode('ABCD-EFG0'), null); // 0 is not in the alphabet
  assert.equal(normalizeInviteCode(null), null);
  assert.equal(formatInviteCode('ABCDEFGH'), 'ABCD-EFGH');
});

test('invite codes use the injected random source', () => {
  assert.equal(generateInviteCode(() => 0), 'AAAAAAAA');
});

test('invite expiry is seven days out', () => {
  assert.equal(inviteExpiry(NOW).toISOString(), '2026-10-31T10:00:00.000Z');
});

test('inviteStatus precedence and redeemability', () => {
  assert.equal(inviteStatus({ expires_at: future }, NOW), 'active');
  assert.equal(inviteStatus({ expires_at: past }, NOW), 'expired');
  assert.equal(inviteStatus({ expires_at: future, used_by: 'u1', used_at: past }, NOW), 'used');
  assert.equal(inviteStatus({ expires_at: past, revoked: true }, NOW), 'revoked');
  assert.doesNotThrow(() => assertInviteRedeemable({ expires_at: future }, NOW));
  assert.throws(() => assertInviteRedeemable(undefined, NOW), (e) => e instanceof HouseholdError && e.status === 404);
  for (const invite of [
    { expires_at: past },
    { expires_at: future, used_by: 'u' },
    { expires_at: future, revoked: true },
  ]) {
    assert.throws(() => assertInviteRedeemable(invite, NOW), (e) => e.status === 410);
  }
});

test('six member cap', () => {
  assert.equal(HOUSEHOLD_MAX_MEMBERS, 6);
  assert.doesNotThrow(() => assertCanAddMember(5));
  assert.throws(() => assertCanAddMember(6), (e) => e.status === 409);
});

test('resolveShareUpdate derives household from membership, never from client input', () => {
  const member = { householdId: 'h1' };
  assert.equal(resolveShareUpdate({}, member), null);
  assert.deepEqual(resolveShareUpdate({ shareWithHousehold: true }, member), { share: true, householdId: 'h1' });
  assert.deepEqual(resolveShareUpdate({ shareWithHousehold: true, householdId: 'h1' }, member), {
    share: true,
    householdId: 'h1',
  });
  assert.throws(() => resolveShareUpdate({ shareWithHousehold: true, householdId: 'other' }, member), (e) => e.status === 403);
  assert.throws(() => resolveShareUpdate({ shareWithHousehold: true }, null), (e) => e.status === 409);
  assert.deepEqual(resolveShareUpdate({ shareWithHousehold: false }, null), { share: false, householdId: null });
  assert.deepEqual(resolveShareUpdate({ shareWithHousehold: false, householdId: null }, member), {
    share: false,
    householdId: null,
  });
  assert.throws(() => resolveShareUpdate({ shareWithHousehold: false, householdId: 'h1' }, member), (e) => e.status === 400);
  assert.throws(() => resolveShareUpdate({ householdId: 'h1' }, member), (e) => e.status === 400);
});

test('sharedAccountsSql encodes all three consent conditions and rejects unsafe params', () => {
  const sql = sharedAccountsSql('$3');
  assert.match(sql, /sa\.share_with_household = true/);
  assert.match(sql, /sa\.household_id = \$3::uuid/);
  assert.match(sql, /JOIN household_members sm ON sm\.household_id = sa\.household_id AND sm\.user_id = sa\.user_id/);
  assert.throws(() => sharedAccountsSql("$1; DROP TABLE users"));
  assert.throws(() => sharedAccountsSql('abc'));
});

test('isAccountShared oracle', () => {
  const members = ['a', 'b'];
  const acc = (o) => ({ share_with_household: true, household_id: 'h', user_id: 'a', ...o });
  assert.equal(isAccountShared(acc({}), 'h', members), true);
  assert.equal(isAccountShared(acc({ share_with_household: false }), 'h', members), false);
  assert.equal(isAccountShared(acc({ household_id: 'x' }), 'h', members), false);
  assert.equal(isAccountShared(acc({ household_id: null }), 'h', members), false);
  assert.equal(isAccountShared(acc({ user_id: 'gone' }), 'h', members), false);
});

test('buildNetWorth mirrors the personal net worth rules per account and member', () => {
  const nw = buildNetWorth([
    { account_id: '1', account_name: 'Savings', kind: 'savings', purpose: 'expense', user_id: 'a', display_name: 'Asha', holdings_value: '0', snapshot_balance: '50000.50', snapshot_date: '2026-10-01' },
    { account_id: '2', account_name: 'Demat', kind: 'demat', purpose: 'investment', user_id: 'a', display_name: 'Asha', holdings_value: '120000', snapshot_balance: null, snapshot_date: null },
    { account_id: '3', account_name: 'Car loan', kind: 'loan', purpose: 'liability', user_id: 'b', display_name: 'Ben', holdings_value: '0', snapshot_balance: '-30000', snapshot_date: '2026-09-30' },
    { account_id: '4', account_name: 'Card', kind: 'credit', purpose: 'liability', user_id: 'b', display_name: 'Ben', holdings_value: '0', snapshot_balance: '5000', snapshot_date: '2026-09-30' },
  ]);
  assert.equal(nw.assets, 170000.5);
  assert.equal(nw.liabilities, 35000);
  assert.equal(nw.netWorth, 135000.5);
  assert.equal(nw.accountCount, 4);
  const asha = nw.members.find((m) => m.memberId === 'a');
  const ben = nw.members.find((m) => m.memberId === 'b');
  assert.equal(asha.netWorth, 170000.5);
  assert.equal(ben.netWorth, -35000);
  assert.equal(nw.accounts[1].balance, null);
  assert.deepEqual(buildNetWorth([]).accounts, []);
});

test('budgetStatus thresholds', () => {
  assert.deepEqual(budgetStatus(1000, 500), { limitAmount: 1000, spent: 500, remaining: 500, percentUsed: 50, alert: null });
  assert.equal(budgetStatus(1000, 800).alert, 'warning');
  const over = budgetStatus(1000, 1500);
  assert.equal(over.alert, 'over');
  assert.equal(over.remaining, 0);
  assert.equal(over.percentUsed, 150);
});
