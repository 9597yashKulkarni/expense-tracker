import 'dotenv/config';
import assert from 'node:assert/strict';
import test, { after } from 'node:test';
import { pool } from '../src/db.js';

/**
 * Live categorisation test: needs the API (default http://localhost:4000) and its Postgres with migration 008.
 * Uses a temporary user, removed afterwards. Skipped when the API is not reachable.
 */
const API = process.env.API_URL || 'http://localhost:4000';
const email = `catlive${Date.now()}@example.test`;

async function reachable() {
  try {
    return (await fetch(`${API}/health`, { signal: AbortSignal.timeout(1500) })).ok;
  } catch {
    return false;
  }
}
const live = await reachable();

async function call(token, method, path, body) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = text;
  }
  return { status: res.status, body: json };
}

after(async () => {
  if (live) await pool.query('DELETE FROM users WHERE email = $1', [email]);
  await pool.end();
});

test('categorisation end to end (live API, temporary user)', { skip: !live && 'API not reachable' }, async (t) => {
  const reg = await call(null, 'POST', '/auth/register', { email, password: 'password-123', displayName: 'Cat Live' });
  assert.equal(reg.status, 201, JSON.stringify(reg.body));
  const token = reg.body.token;
  const acc = (await call(token, 'POST', '/accounts', { name: 'Main', kind: 'savings' })).body;
  let day = 0;
  const txn = async (payee, direction = 'debit', categoryId, amount = 100 + ++day) => {
    const r = await call(token, 'POST', '/transactions', {
      accountId: acc.id,
      bookedAt: `2026-03-${String(1 + (day % 27)).padStart(2, '0')}`,
      amount,
      direction,
      payee,
      categoryId,
    });
    assert.equal(r.status, 201, JSON.stringify(r.body));
    return r.body;
  };
  const cats = async () => (await call(token, 'GET', '/categories')).body;
  const bySlug = (list, slug) => list.find((c) => c.slug === slug);

  await t.test('defaults are expanded and counted', async () => {
    const list = await cats();
    for (const s of ['subscriptions', 'insurance', 'travel', 'emi-loans', 'cash-withdrawal', 'interest', 'refunds-cashback', 'investment-returns', 'rental-income', 'reimbursements']) {
      assert.ok(bySlug(list, s), `missing ${s}`);
    }
    assert.equal(bySlug(list, 'salary').txnCount, 0);
  });

  await t.test('create, duplicates, slug uniqueness, rename, immutable slug', async () => {
    const a = await call(token, 'POST', '/categories', { name: 'Pet Care', kind: 'expense', icon: '🐶' });
    assert.equal(a.status, 201, JSON.stringify(a.body));
    assert.equal(a.body.slug, 'pet-care');
    assert.equal(a.body.isSystem, false);
    assert.equal(a.body.rulesCreated, 0);
    assert.equal((await call(token, 'POST', '/categories', { name: 'pet CARE', kind: 'expense' })).status, 409);
    const income = await call(token, 'POST', '/categories', { name: 'Pet Care', kind: 'income' });
    assert.equal(income.status, 201, 'same name allowed in the other kind');
    assert.equal(income.body.slug, 'pet-care-2');
    const dupSlug = await call(token, 'POST', '/categories', { name: 'Pet-Care!', kind: 'expense' });
    assert.equal(dupSlug.status, 201);
    assert.equal(dupSlug.body.slug, 'pet-care-3');
    assert.equal((await call(token, 'POST', '/categories', { name: 'X', kind: 'expense', keywords: ['a'] })).status, 400);

    const list = await cats();
    const food = bySlug(list, 'food-dining');
    const renamed = await call(token, 'PATCH', `/categories/${food.id}`, { name: 'Eating out', icon: '🍜' });
    assert.equal(renamed.status, 200);
    assert.equal(renamed.body.name, 'Eating out');
    assert.equal(renamed.body.slug, 'food-dining');
    assert.equal(renamed.body.kind, 'expense');
    assert.equal((await call(token, 'PATCH', `/categories/${a.body.id}`, { name: 'Eating out' })).status, 409);
    assert.equal((await call(token, 'PATCH', `/categories/${a.body.id}`, { name: 'Pet Care' })).status, 200, 'own name is fine');
    assert.equal((await call(token, 'PATCH', '/categories/00000000-0000-0000-0000-000000000000', { name: 'Z' })).status, 404);
  });

  await t.test('keywords create rules and retag only uncategorised rows of the right direction', async () => {
    const debit = await txn('Qwertyland Store');
    await txn('Qwertyland Store', 'credit');
    const already = await txn('Qwertyland Cafe', 'debit', bySlug(await cats(), 'shopping').id);
    assert.equal(debit.needsReview, true);
    const c = await call(token, 'POST', '/categories', { name: 'Hobbies', kind: 'expense', keywords: ['qwertyland', 'Qwertyland', 'ab'] });
    assert.equal(c.status, 201, JSON.stringify(c.body));
    assert.equal(c.body.rulesCreated, 2);
    assert.equal(c.body.retaggedCount, 1);
    const check = await call(token, 'GET', '/transactions?needsReview=true');
    assert.ok(!check.body.find((x) => x.id === debit.id));
    assert.ok(check.body.find((x) => x.payee === 'Qwertyland Store' && x.direction === 'credit'));
    const all = (await call(token, 'GET', '/transactions')).body;
    assert.equal(all.find((x) => x.id === already.id).categoryName, 'Shopping');
    assert.equal((await cats()).find((x) => x.id === c.body.id).txnCount, 1);
  });

  await t.test('history categorises later rows with the same merchant', async () => {
    const first = await txn('UPI/111111111111/FOOBARMART/foobar@ybl/Payment');
    assert.equal(first.needsReview, true);
    const hobbies = bySlug(await cats(), 'pet-care');
    await call(token, 'PATCH', `/transactions/${first.id}/category`, { categoryId: hobbies.id, applyToSimilar: false });
    const second = await txn('POS 437546XXXXXX1234 FOOBARMART MUMBAI IN');
    assert.equal(second.categoryName, 'Pet Care');
    assert.equal(second.needsReview, false);
    const credit = await txn('FOOBARMART', 'credit');
    assert.equal(credit.categoryId, null, 'history never crosses kinds');
  });

  await t.test('applyToSimilar fills only uncategorised same-direction rows', async () => {
    const a = await txn('Bazquxshop');
    await txn('UPI/222222222222/BAZQUXSHOP/bz@ybl/Payment');
    await txn('Bazquxshop', 'credit');
    const cat = bySlug(await cats(), 'pets');
    const other = bySlug(await cats(), 'gifts-donations');
    const pre = await txn('BAZQUXSHOP KOLKATA', 'debit', other.id);
    const r = await call(token, 'PATCH', `/transactions/${a.id}/category`, { categoryId: cat.id });
    assert.equal(r.status, 200);
    assert.equal(r.body.similarUpdated, 1);
    const all = (await call(token, 'GET', '/transactions')).body;
    assert.equal(all.find((x) => x.id === pre.id).categoryName, 'Gifts & Donations');
    assert.equal(all.find((x) => x.payee === 'Bazquxshop' && x.direction === 'credit').categoryId, null);
    assert.equal((await call(token, 'PATCH', `/transactions/${a.id}/category`, { categoryId: bySlug(await cats(), 'salary').id })).status, 400);
  });

  await t.test('review groups list and apply', async () => {
    for (let i = 0; i < 3; i += 1) await txn('Lorempay');
    await txn('Ipsumco');
    const groups = (await call(token, 'GET', '/transactions/review-groups?limit=50')).body;
    const g = groups.find((x) => x.merchantKey === 'lorempay');
    assert.ok(g, JSON.stringify(groups));
    assert.equal(g.count, 3);
    assert.equal(g.direction, 'debit');
    assert.equal(g.label, 'Lorempay');
    assert.equal(g.suggestedCategoryId, null);
    assert.ok(g.totalDebit > 0 && g.totalCredit === 0);
    assert.ok(g.sample.payee);
    assert.ok(groups.indexOf(g) < groups.findIndex((x) => x.merchantKey === 'ipsumco'), 'sorted by count');
    const income = bySlug(await cats(), 'other-income');
    const expense = bySlug(await cats(), 'shopping');
    assert.equal((await call(token, 'POST', '/transactions/review-groups/apply', { merchantKey: 'lorempay', direction: 'debit', categoryId: income.id })).status, 400);
    const done = await call(token, 'POST', '/transactions/review-groups/apply', { merchantKey: 'lorempay', direction: 'debit', categoryId: expense.id });
    assert.equal(done.body.updated, 3);
    const rules = (await call(token, 'GET', '/category-rules')).body;
    assert.ok(rules.find((r) => r.matchValue === 'Lorempay' && r.categoryId === expense.id));
    const again = await call(token, 'POST', '/transactions/review-groups/apply', { merchantKey: 'lorempay', direction: 'debit', categoryId: expense.id, createRule: false });
    assert.equal(again.body.updated, 0);
    const later = (await call(token, 'GET', '/transactions/review-groups')).body;
    assert.ok(!later.find((x) => x.merchantKey === 'lorempay'));
  });

  await t.test('apply-all uses the pipeline and reports sources', async () => {
    await txn('Netflix India');
    const r = await call(token, 'POST', '/category-rules/apply-all', {});
    assert.equal(r.status, 200);
    assert.ok(r.body.bySource && 'heuristic' in r.body.bySource);
  });

  await t.test('delete: built-ins protected, reassign and unassign', async () => {
    const list = await cats();
    assert.equal((await call(token, 'DELETE', `/categories/${bySlug(list, 'groceries').id}`)).status, 409);
    const x = (await call(token, 'POST', '/categories', { name: 'Temp A', kind: 'expense', keywords: ['tempapayee'] })).body;
    const y = (await call(token, 'POST', '/categories', { name: 'Temp B', kind: 'expense' })).body;
    const inc = (await call(token, 'POST', '/categories', { name: 'Temp I', kind: 'income' })).body;
    await txn('tempapayee one');
    await txn('tempapayee two');
    assert.equal((await call(token, 'DELETE', `/categories/${x.id}?reassignTo=${inc.id}`)).status, 400, 'kind mismatch');
    assert.equal((await call(token, 'DELETE', `/categories/${x.id}?reassignTo=${x.id}`)).status, 400);
    const moved = await call(token, 'DELETE', `/categories/${x.id}?reassignTo=${y.id}`);
    assert.deepEqual(moved.body, { deleted: true, reassigned: 2, unassigned: 0 });
    assert.equal((await cats()).find((c) => c.id === y.id).txnCount, 2);
    assert.ok(!(await call(token, 'GET', '/category-rules')).body.find((r) => r.matchValue === 'tempapayee'));
    const gone = await call(token, 'DELETE', `/categories/${y.id}`);
    assert.deepEqual(gone.body, { deleted: true, reassigned: 0, unassigned: 2 });
    const review = (await call(token, 'GET', '/transactions?needsReview=true')).body;
    assert.ok(review.filter((r) => r.payee.startsWith('tempapayee')).length === 2);
    assert.equal((await call(token, 'DELETE', `/categories/${y.id}`)).status, 404);
  });
});
