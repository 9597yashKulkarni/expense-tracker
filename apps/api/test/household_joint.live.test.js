import 'dotenv/config';
import assert from 'node:assert/strict';
import test, { after } from 'node:test';
import { pool } from '../src/db.js';

const API = process.env.API_URL || 'http://localhost:4000';
const RUN = `jointlive${Date.now()}`;
const emails = [];
const live = await fetch(`${API}/health`, { signal: AbortSignal.timeout(1500) }).then((r) => r.ok, () => false);

async function call(u, method, path, body) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...(u ? { Authorization: `Bearer ${u.token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  return { status: res.status, body: text ? JSON.parse(text) : null };
}
async function makeUser(label) {
  const email = `${RUN}-${label}@example.test`;
  emails.push(email);
  const r = await call(null, 'POST', '/auth/register', { email, password: 'password-123', displayName: `U${label}` });
  assert.equal(r.status, 201);
  return { token: r.body.token };
}
const mkAcct = async (u, name) =>
  (await call(u, 'POST', '/accounts', { name, kind: 'savings', shareWithHousehold: true })).body;
const mkTxn = async (u, accountId, amount, payee, date = '2026-03-05') =>
  (await call(u, 'POST', '/transactions', { accountId, amount, direction: 'debit', bookedAt: date, payee })).body;

after(async () => {
  if (live && emails.length) await pool.query('DELETE FROM users WHERE email = ANY($1)', [emails]);
  await pool.end();
});

test('joint accounts and personal rows in household views', { skip: !live && 'API not reachable' }, async () => {
  const A = await makeUser('a');
  const B = await makeUser('b');
  await call(A, 'POST', '/household', { name: 'Joint test' });
  const inv = await call(A, 'POST', '/household/invites', {});
  assert.equal((await call(B, 'POST', '/household/join', { code: inv.body.code })).status, 200);

  const a1 = await mkAcct(A, 'Joint at A');
  const b1 = await mkAcct(B, 'Joint at B');
  const a2 = await mkAcct(A, 'A solo');
  for (const [u, acc] of [[A, a1], [B, b1]]) await mkTxn(u, acc.id, 1000, 'Big Bazaar');
  for (const [u, acc] of [[A, a1], [B, b1]]) {
    const first = await mkTxn(u, acc.id, 200, 'Chai Point');
    // identical genuine repeat (statement imports give these distinct dedupe keys)
    await pool.query(
      `INSERT INTO transactions (user_id, account_id, booked_at, amount, direction, payee, source, dedupe_key, merchant_key)
       SELECT user_id, account_id, booked_at, amount, direction, payee, source, dedupe_key || '#2', merchant_key
       FROM transactions WHERE id = $1`,
      [first.id],
    );
  }
  const solo = await mkTxn(A, a2.id, 300, 'Solo Mart');

  const spent = async (u) => (await call(u, 'GET', '/household/summary?period=all')).body.spent;
  assert.equal(await spent(A), 1000 + 400 + 300 + 1000 + 400);

  assert.equal((await call(A, 'POST', `/accounts/${a1.id}/link-joint`, { withAccountId: a2.id })).status, 409);
  assert.equal((await call(A, 'POST', `/accounts/${a1.id}/link-joint`, { withAccountId: b1.id })).status, 200);
  assert.equal(await spent(A), 1000 + 400 + 300, 'joint counted once');
  assert.equal(await spent(B), 1000 + 400 + 300);

  const pers = await call(A, 'PATCH', `/transactions/${solo.id}/personal`, { isPersonal: true, applyToMerchant: true });
  assert.equal(pers.status, 200);
  assert.equal(pers.body.isPersonal, true);
  assert.equal(await spent(A), 1400, 'personal excluded from household');
  const own = await call(A, 'GET', '/dashboard/summary?period=all');
  if (own.status === 200 && own.body.spent !== undefined) assert.equal(own.body.spent, 1000 + 400 + 300 + 1000 + 400);

  await call(A, 'PATCH', `/accounts/${a2.id}`, { defaultPersonal: true });
  const t2 = await mkTxn(A, a2.id, 50, 'Other Shop');
  const list = await call(A, 'GET', '/transactions?period=all');
  assert.equal(list.body.find((t) => t.id === t2.id).isPersonal, true);

  assert.equal((await call(A, 'DELETE', `/accounts/${a1.id}/link-joint`)).status, 204);
  assert.equal(await spent(A), 1000 + 400 + 300 + 1000 + 400 - 300, 'unlinked counts both copies again');
});
