import 'dotenv/config';
import assert from 'node:assert/strict';
import test, { after } from 'node:test';
import { pool } from '../src/db.js';

/**
 * Live household test: needs the API (default http://localhost:4000) and its Postgres.
 * Creates temporary users, exercises create/invite/join/cap/leave/share/privacy/merged numbers,
 * and deletes every user it made. Skipped automatically when the API is not reachable.
 */
const API = process.env.API_URL || 'http://localhost:4000';
const RUN = `hhlive${Date.now()}`;
const emails = [];

async function reachable() {
  try {
    const r = await fetch(`${API}/health`, { signal: AbortSignal.timeout(1500) });
    return r.ok;
  } catch {
    return false;
  }
}
const live = await reachable();

async function call(user, method, path, body) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(user ? { Authorization: `Bearer ${user.token}` } : {}),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = text;
  }
  return { status: res.status, body: json, total: res.headers.get('x-total-count') };
}

async function makeUser(label) {
  const email = `${RUN}-${label}@example.test`;
  emails.push(email);
  const r = await call(null, 'POST', '/auth/register', {
    email,
    password: 'password-123',
    displayName: `User ${label.toUpperCase()}`,
  });
  assert.equal(r.status, 201, JSON.stringify(r.body));
  const u = { token: r.body.token, id: r.body.user.id, email, label };
  const cats = await call(u, 'GET', '/categories');
  u.cat = Object.fromEntries(cats.body.map((c) => [c.slug, c.id]));
  return u;
}

async function account(u, name, extra = {}) {
  const r = await call(u, 'POST', '/accounts', { name, kind: 'savings', ...extra });
  assert.equal(r.status, 201, JSON.stringify(r.body));
  return r.body;
}

async function txn(u, accountId, slug, amount, direction, bookedAt, payee) {
  const r = await call(u, 'POST', '/transactions', {
    accountId,
    categoryId: slug ? u.cat[slug] : undefined,
    amount,
    direction,
    bookedAt,
    payee,
  });
  assert.equal(r.status, 201, JSON.stringify(r.body));
}

after(async () => {
  if (live && emails.length) {
    await pool.query('DELETE FROM users WHERE email = ANY($1)', [emails]);
  }
  await pool.end();
});

test('household end to end (live API, temporary users)', { skip: !live && 'API not reachable' }, async (t) => {
  const [A, B, C, D] = [await makeUser('a'), await makeUser('b'), await makeUser('c'), await makeUser('d')];

  await t.test('create, invite, join, single-use, revoke, expiry, roles', async () => {
    assert.equal((await call(A, 'GET', '/household')).body.household, null);
    assert.equal((await call(A, 'POST', '/household', { name: '' })).status, 400);
    const created = await call(A, 'POST', '/household', { name: 'Test family' });
    assert.equal(created.status, 201);
    assert.equal(created.body.household.role, 'owner');
    assert.equal((await call(A, 'POST', '/household', { name: 'Again' })).status, 409);

    assert.equal((await call(B, 'POST', '/household/invites', {})).status, 404, 'not in a household');
    const inv = await call(A, 'POST', '/household/invites', { inviteeEmail: 'b@example.test' });
    assert.equal(inv.status, 201);
    assert.match(inv.body.code, /^[A-Z0-9]{4}-[A-Z0-9]{4}$/);
    assert.equal(inv.body.status, 'active');
    const days = (new Date(inv.body.expiresAt) - Date.now()) / 86400000;
    assert.ok(days > 6.9 && days <= 7.01);

    assert.equal((await call(B, 'POST', '/household/join', { code: 'ZZZZ-ZZZZ' })).status, 404);
    const joined = await call(B, 'POST', '/household/join', { code: inv.body.code.toLowerCase() });
    assert.equal(joined.status, 200, JSON.stringify(joined.body));
    assert.equal(joined.body.household.role, 'member');
    assert.equal(joined.body.household.memberCount, 2);
    assert.equal((await call(C, 'POST', '/household/join', { code: inv.body.code })).status, 410, 'single use');
    assert.equal((await call(B, 'POST', '/household/join', { code: inv.body.code })).status, 409, 'already in one');

    assert.equal((await call(B, 'POST', '/household/invites', {})).status, 403, 'members cannot invite');
    assert.equal((await call(B, 'GET', '/household/invites')).status, 403);

    const revoked = (await call(A, 'POST', '/household/invites', {})).body;
    assert.equal((await call(A, 'DELETE', `/household/invites/${revoked.id}`)).status, 200);
    assert.equal((await call(C, 'POST', '/household/join', { code: revoked.code })).status, 410, 'revoked');

    const expiring = (await call(A, 'POST', '/household/invites', {})).body;
    await pool.query(`UPDATE household_invites SET expires_at = now() - interval '1 minute' WHERE id = $1`, [expiring.id]);
    assert.equal((await call(C, 'POST', '/household/join', { code: expiring.code })).status, 410, 'expired');
    const list = await call(A, 'GET', '/household/invites');
    const statuses = Object.fromEntries(list.body.map((i) => [i.id, i.status]));
    assert.equal(statuses[inv.body.id], 'used');
    assert.equal(statuses[revoked.id], 'revoked');
    assert.equal(statuses[expiring.id], 'expired');

    const inv3 = (await call(A, 'POST', '/household/invites', {})).body;
    assert.equal((await call(C, 'POST', '/household/join', { code: inv3.code })).status, 200);
    assert.equal((await call(A, 'GET', '/household')).body.household.memberCount, 3);
    assert.equal((await call(A, 'POST', '/household/leave')).status, 409, 'owner cannot leave');
    assert.equal((await call(A, 'DELETE', '/household')).status, 409, 'not alone');
  });

  const a1 = await account(A, 'A private');
  const a2 = await account(A, 'A joint');
  const b1 = await account(B, 'B salary');
  const b2 = await account(B, 'B loan', { purpose: 'liability', kind: 'loan' });
  const c1 = await account(C, 'C private');

  await t.test('share validation', async () => {
    assert.equal((await call(D, 'POST', '/accounts', { name: 'D', kind: 'cash', shareWithHousehold: true })).status, 409);
    const d1 = await account(D, 'D acct');
    assert.equal((await call(D, 'PATCH', `/accounts/${d1.id}`, { shareWithHousehold: true })).status, 409);
    const fake = '00000000-0000-4000-8000-000000000000';
    assert.equal((await call(B, 'PATCH', `/accounts/${b1.id}`, { shareWithHousehold: true, householdId: fake })).status, 403);
    assert.equal((await call(B, 'PATCH', `/accounts/${b1.id}`, { householdId: fake })).status, 400);
    const ok = await call(A, 'PATCH', `/accounts/${a2.id}`, { shareWithHousehold: true });
    assert.equal(ok.status, 200);
    assert.equal(ok.body.shareWithHousehold, true);
    assert.ok(ok.body.householdId);
    assert.equal((await call(B, 'PATCH', `/accounts/${b1.id}`, { shareWithHousehold: true })).status, 200);
    assert.equal((await call(B, 'PATCH', `/accounts/${b2.id}`, { shareWithHousehold: true })).status, 200);
    assert.equal((await call(A, 'PATCH', `/accounts/${a1.id}`, { name: 'A private' })).status, 200);
  });

  // Hand-computed fixtures. Shared accounts: a2, b1 (+ b2 liability, no transactions).
  await txn(A, a1.id, 'food-dining', 999, 'debit', '2026-10-03', 'PRIVATE A');
  await txn(A, a2.id, 'groceries', 100, 'debit', '2026-10-05', 'zq a groceries');
  await txn(A, a2.id, 'food-dining', 250, 'debit', '2026-10-06', 'zq a food');
  await txn(A, a2.id, null, 15, 'debit', '2026-10-07', 'zq qq');
  await txn(A, a2.id, 'salary', 5000, 'credit', '2026-10-01', 'zq salary');
  await txn(B, b1.id, 'groceries', 300, 'debit', '2026-10-08', 'zq b groceries');
  await txn(B, b1.id, 'food-dining', 40, 'debit', '2026-10-09', 'zq b food');
  await txn(B, b1.id, 'other-income', 200, 'credit', '2026-10-10', 'zq b refund');
  await txn(B, b1.id, 'transport', 60, 'debit', '2026-09-15', 'zq b transport');
  await txn(C, c1.id, 'food-dining', 777, 'debit', '2026-10-04', 'PRIVATE C');

  await pool.query(
    `INSERT INTO balance_snapshots (user_id, account_id, as_of_date, balance_inr) VALUES
       ($1, $2, '2026-10-01', 1000000), ($1, $3, '2026-09-01', 11111), ($1, $3, '2026-10-02', 50000),
       ($4, $5, '2026-10-02', 10000), ($4, $6, '2026-10-02', -3000)`,
    [A.id, a1.id, a2.id, B.id, b1.id, b2.id],
  );
  await pool.query(
    `INSERT INTO holdings (user_id, account_id, name, quantity, unit_price_inr)
     VALUES ($1, $2, 'Test fund', 10, 200)`,
    [B.id, b1.id],
  );

  await t.test('merged summary equals hand-computed sums and hides unshared data', async () => {
    const s = await call(B, 'GET', '/household/summary?period=month&month=2026-10');
    assert.equal(s.status, 200);
    assert.equal(s.body.spent, 100 + 250 + 15 + 300 + 40);
    assert.equal(s.body.received, 5000 + 200);
    assert.equal(s.body.net, 5200 - 705);
    assert.equal(s.body.transactionCount, 7);
    assert.equal(s.body.sharedAccountCount, 3);
    const cat = Object.fromEntries(s.body.spendByCategory.map((c) => [c.name, c.total]));
    assert.equal(cat.Groceries, 400);
    assert.equal(cat['Food & Dining'], 290);
    assert.equal(cat.Uncategorised, 15);
    assert.equal(s.body.spendByCategory[0].name, 'Groceries');
    const inc = Object.fromEntries(s.body.incomeByCategory.map((c) => [c.name, c.total]));
    assert.deepEqual(inc, { Salary: 5000, 'Other income': 200 });
    const byMember = Object.fromEntries(s.body.members.map((m) => [m.memberName, m]));
    assert.equal(byMember['User A'].spent, 365);
    assert.equal(byMember['User A'].received, 5000);
    assert.equal(byMember['User B'].spent, 340);
    assert.equal(byMember['User B'].received, 200);
    assert.equal(byMember['User C'].spent, 0);
    assert.equal(byMember['User C'].sharedAccountCount, 0);
    assert.equal(s.body.monthlyTrend.length, 0);
    // Same numbers for every member.
    const viaA = await call(A, 'GET', '/household/summary?period=month&month=2026-10');
    assert.deepEqual(viaA.body, s.body);

    const y = await call(A, 'GET', '/household/summary?period=year&year=2026');
    assert.equal(y.body.spent, 705 + 60);
    assert.deepEqual(y.body.monthlyTrend.map((m) => [m.month, m.spent, m.received]), [
      ['2026-09', 60, 0],
      ['2026-10', 705, 5200],
    ]);
    const all = await call(A, 'GET', '/household/summary?period=all');
    assert.equal(all.body.spent, 765);
    assert.deepEqual(all.body.availableYears, ['2026']);
  });

  await t.test('shared transactions list: paging, filters, no private rows', async () => {
    const r = await call(B, 'GET', '/household/transactions?period=all&limit=100');
    assert.equal(r.status, 200);
    assert.equal(r.total, '8');
    assert.equal(r.body.length, 8);
    const payees = r.body.map((x) => x.payee).join('|');
    assert.ok(!payees.includes('PRIVATE'));
    assert.ok(r.body.every((x) => ['A joint', 'B salary'].includes(x.accountName)));
    assert.ok(r.body.every((x) => x.memberName && x.accountName));
    assert.equal(r.body[0].bookedAt, '2026-10-10');
    const page = await call(B, 'GET', '/household/transactions?period=all&limit=4&offset=4');
    assert.equal(page.body.length, 4);
    assert.equal(page.total, '8');
    const oct = await call(B, 'GET', '/household/transactions?period=month&month=2026-10');
    assert.equal(oct.total, '7');
    const mine = await call(B, 'GET', `/household/transactions?period=all&memberId=${A.id}`);
    assert.equal(mine.total, '4');
    const grocery = await call(B, 'GET', '/household/transactions?period=all&categorySlug=groceries');
    assert.equal(grocery.total, '2');
    const byName = await call(B, 'GET', '/household/transactions?period=all&categoryName=Food%20%26%20Dining');
    assert.equal(byName.total, '2');
    const unc = await call(B, 'GET', '/household/transactions?period=all&categoryName=Uncategorised');
    assert.equal(unc.total, '1');
    assert.equal((await call(B, 'GET', '/household/transactions?memberId=nope')).status, 400);
  });

  await t.test('merged net worth counts shared accounts only', async () => {
    const nw = (await call(B, 'GET', '/household/net-worth')).body;
    assert.equal(nw.assets, 50000 + 10000 + 2000);
    assert.equal(nw.liabilities, 3000);
    assert.equal(nw.netWorth, 59000);
    assert.equal(nw.accountCount, 3);
    const names = nw.accounts.map((a) => a.accountName).sort();
    assert.deepEqual(names, ['A joint', 'B loan', 'B salary']);
    assert.ok(!JSON.stringify(nw).includes('A private'));
    const a = nw.members.find((m) => m.memberName === 'User A');
    assert.equal(a.assets, 50000);
    const jointLine = nw.accounts.find((x) => x.accountName === 'A joint');
    assert.equal(jointLine.balance, 50000);
    assert.equal(jointLine.balanceAsOf, '2026-10-02');
  });

  await t.test('non-members get 404 and see nothing', async () => {
    for (const p of ['summary', 'transactions', 'net-worth', 'budgets?month=2026-10']) {
      assert.equal((await call(D, 'GET', `/household/${p}`)).status, 404, p);
    }
  });

  await t.test('unsharing removes the account from household views immediately', async () => {
    assert.equal((await call(A, 'PATCH', `/accounts/${a2.id}`, { shareWithHousehold: false })).body.householdId, null);
    const s = (await call(B, 'GET', '/household/summary?period=month&month=2026-10')).body;
    assert.equal(s.spent, 340);
    assert.equal(s.received, 200);
    assert.equal(s.sharedAccountCount, 2);
    const nw = (await call(B, 'GET', '/household/net-worth')).body;
    assert.equal(nw.assets, 12000);
    assert.ok(!nw.accounts.some((x) => x.accountName === 'A joint'));
    assert.equal((await call(B, 'GET', '/household/transactions?period=all')).total, '4');
    const overview = (await call(B, 'GET', '/household')).body.household;
    assert.equal(overview.members.find((m) => m.displayName === 'User A').sharedAccountCount, 0);
    assert.equal(overview.sharedAccountCount, 2);
    assert.equal((await call(A, 'PATCH', `/accounts/${a2.id}`, { shareWithHousehold: true })).status, 200);
    assert.equal((await call(B, 'GET', '/household/summary?period=month&month=2026-10')).body.spent, 705);
  });

  await t.test('stale flags of a non-member never leak (consent rule needs current membership)', async () => {
    const hh = (await call(A, 'GET', '/household')).body.household.id;
    // A non-member whose account row still carries share=true / household_id (corrupted or legacy data).
    const d = await account(D, 'D stale');
    await txn(D, d.id, 'food-dining', 5555, 'debit', '2026-10-11', 'D STALE');
    await pool.query(`UPDATE financial_accounts SET share_with_household = true, household_id = $2 WHERE id = $1`, [d.id, hh]);
    const s = (await call(A, 'GET', '/household/summary?period=month&month=2026-10')).body;
    assert.equal(s.spent, 705);
    assert.equal(s.sharedAccountCount, 3);
    assert.ok(!(await call(A, 'GET', '/household/transactions?period=all&limit=100')).body.some((x) => x.payee === 'D STALE'));
  });

  await t.test('budgets: owner writes, members read, spent counts shared accounts only', async () => {
    assert.equal((await call(B, 'PUT', '/household/budgets', { categorySlug: 'groceries', month: '2026-10', limitAmount: 1000 })).status, 403);
    assert.equal((await call(A, 'PUT', '/household/budgets', { categorySlug: 'nonsense', month: '2026-10', limitAmount: 1000 })).status, 400);
    assert.equal((await call(A, 'PUT', '/household/budgets', { categorySlug: 'groceries', month: '2026-10', limitAmount: 0 })).status, 400);
    assert.equal((await call(A, 'PUT', '/household/budgets', { categorySlug: 'groceries', month: '2026-10', limitAmount: 1000 })).status, 200);
    assert.equal((await call(A, 'PUT', '/household/budgets', { categorySlug: 'food-dining', month: '2026-10', limitAmount: 300 })).status, 200);
    assert.equal((await call(A, 'PUT', '/household/budgets', { categorySlug: 'food-dining', month: '2026-10', limitAmount: 290 })).status, 200);
    const list = (await call(B, 'GET', '/household/budgets?month=2026-10')).body;
    const g = list.find((x) => x.categorySlug === 'groceries');
    assert.equal(g.spent, 400);
    assert.equal(g.percentUsed, 40);
    assert.equal(g.categoryName, 'Groceries');
    const f = list.find((x) => x.categorySlug === 'food-dining');
    assert.equal(f.limitAmount, 290);
    assert.equal(f.spent, 290); // private 999 + 777 excluded
    assert.equal(f.alert, 'over');
    assert.equal((await call(B, 'DELETE', '/household/budgets?categorySlug=groceries&month=2026-10')).status, 403);
    assert.equal((await call(A, 'DELETE', '/household/budgets?categorySlug=groceries&month=2026-10')).status, 200);
    assert.equal((await call(B, 'GET', '/household/budgets?month=2026-10')).body.length, 1);
    assert.equal((await call(B, 'GET', '/household/budgets')).status, 400);
  });

  await t.test('leave and removal clear sharing; owner transfer; delete', async () => {
    assert.equal((await call(B, 'POST', '/household/leave')).status, 200);
    const bAccounts = (await call(B, 'GET', '/accounts')).body;
    assert.ok(bAccounts.every((a) => a.shareWithHousehold === false && a.householdId === null));
    assert.equal((await call(B, 'GET', '/household')).body.household, null);
    assert.equal((await call(B, 'GET', '/household/summary')).status, 404);
    const s = (await call(A, 'GET', '/household/summary?period=month&month=2026-10')).body;
    assert.equal(s.spent, 365);
    assert.equal(s.received, 5000);

    // C still has a private account; C is removed by the owner.
    assert.equal((await call(C, 'PATCH', `/accounts/${c1.id}`, { shareWithHousehold: true })).status, 200);
    assert.equal((await call(C, 'DELETE', `/household/members/${A.id}`)).status, 403);
    assert.equal((await call(A, 'DELETE', `/household/members/${A.id}`)).status, 400);
    assert.equal((await call(A, 'DELETE', `/household/members/${B.id}`)).status, 404);
    assert.equal((await call(A, 'DELETE', `/household/members/${C.id}`)).status, 200);
    assert.ok((await call(C, 'GET', '/accounts')).body.every((a) => !a.shareWithHousehold && !a.householdId));
    assert.equal((await call(A, 'GET', '/household/summary?period=all')).body.sharedAccountCount, 1);

    // Transfer ownership to C after re-joining, then A leaves and C deletes.
    const inv = (await call(A, 'POST', '/household/invites', {})).body;
    assert.equal((await call(C, 'POST', '/household/join', { code: inv.code })).status, 200);
    assert.equal((await call(C, 'POST', '/household/owner', { userId: C.id })).status, 403);
    assert.equal((await call(A, 'POST', '/household/owner', { userId: C.id })).status, 200);
    assert.equal((await call(A, 'GET', '/household')).body.household.role, 'member');
    assert.equal((await call(A, 'POST', '/household/leave')).status, 200);
    assert.ok((await call(A, 'GET', '/accounts')).body.every((a) => !a.shareWithHousehold && !a.householdId));
    assert.equal((await call(C, 'DELETE', '/household')).status, 200);
    assert.equal((await call(C, 'GET', '/household')).body.household, null);
    const left = await pool.query('SELECT COUNT(*)::int AS n FROM households WHERE name = $1', ['Test family']);
    assert.equal(left.rows[0].n, 0);
  });

  await t.test('six member cap', async () => {
    const extra = [];
    for (const l of ['e', 'f', 'g', 'h']) extra.push(await makeUser(l));
    assert.equal((await call(A, 'POST', '/household', { name: 'Cap house' })).status, 201);
    const everyone = [B, C, D, extra[0], extra[1]];
    for (const u of everyone) {
      const inv = (await call(A, 'POST', '/household/invites', {})).body;
      const j = await call(u, 'POST', '/household/join', { code: inv.code });
      assert.equal(j.status, 200, JSON.stringify(j.body));
    }
    assert.equal((await call(A, 'GET', '/household')).body.household.memberCount, 6);
    assert.equal((await call(A, 'POST', '/household/invites', {})).status, 409, 'no free seat');
    // Invite created while a seat was free, redeemed after the household filled up.
    await call(extra[0], 'POST', '/household/leave');
    const late = (await call(A, 'POST', '/household/invites', {})).body;
    assert.equal((await call(extra[2], 'POST', '/household/join', { code: late.code })).status, 200);
    await pool.query(
      `INSERT INTO household_invites (household_id, code, created_by, expires_at)
       SELECT household_id, 'ZZZZZZZZ', $1, now() + interval '1 day' FROM household_members WHERE user_id = $1`,
      [A.id],
    );
    const full = await call(extra[3], 'POST', '/household/join', { code: 'ZZZZ-ZZZZ' });
    assert.equal(full.status, 409);
    assert.match(full.body.error, /maximum of 6/);
  });
});
