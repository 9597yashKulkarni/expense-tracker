import 'dotenv/config';
import assert from 'node:assert/strict';
import test, { after } from 'node:test';
import { pool } from '../src/db.js';

/** Live two-user household transfer pairing. Self-skips without the API; deletes its temporary users. */
const API = process.env.API_URL || 'http://localhost:4000';
const RUN = `xferlive${Date.now()}`;
const emails = [];
const live = await fetch(`${API}/health`, { signal: AbortSignal.timeout(1500) }).then((r) => r.ok).catch(() => false);

async function call(u, method, path, body) {
  const res = await fetch(`${API}${path}`, {
    method,
    headers: { 'Content-Type': 'application/json', ...(u ? { Authorization: `Bearer ${u.token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  return { status: res.status, body: text ? JSON.parse(text) : null };
}
async function makeUser(label, displayName) {
  const email = `${RUN}-${label}@example.test`;
  emails.push(email);
  const r = await call(null, 'POST', '/auth/register', { email, password: 'password-123', displayName });
  assert.equal(r.status, 201);
  return { token: r.body.token, id: r.body.user.id };
}
const acct = async (u, name, extra = {}) => (await call(u, 'POST', '/accounts', { name, kind: 'savings', ...extra })).body;
const txn = async (u, accountId, amount, direction, bookedAt, payee) => {
  const r = await call(u, 'POST', '/transactions', { accountId, amount, direction, bookedAt, payee });
  assert.equal(r.status, 201, JSON.stringify(r.body));
  return r.body;
};

after(async () => {
  if (live && emails.length) await pool.query('DELETE FROM users WHERE email = ANY($1)', [emails]);
  await pool.end();
});

test('cross-user household transfer pairing (live)', { skip: !live && 'API not reachable' }, async () => {
  const A = await makeUser('a', 'Yash Test');
  const B = await makeUser('b', 'Gauri Vivek Ballal');
  await call(A, 'POST', '/household', { name: 'Xfer family' });
  const inv = (await call(A, 'POST', '/household/invites', {})).body;
  assert.equal((await call(B, 'POST', '/household/join', { code: inv.code })).status, 200);

  const a1 = await acct(A, 'A main');
  const b1 = await acct(B, 'B main');
  const d = await txn(A, a1.id, 327000, 'credit', '2026-10-03', 'GAURI VIVEK BALLAL');
  const e = await txn(A, a1.id, 4100, 'credit', '2026-10-04', 'GAURI VIVEK BALLAL');
  const c = await txn(B, b1.id, 327000, 'debit', '2026-10-02', 'YASH TEST');

  // Not shared yet: nothing pairs, nothing is exposed, but the name hint appears.
  assert.equal((await call(A, 'POST', '/transfers/detect')).body.crossUserPaired, 0);
  assert.equal((await call(A, 'GET', `/transactions/${d.id}/link-candidates`)).body.length, 0);
  const sug0 = (await call(A, 'GET', '/transfers/suggestions')).body;
  assert.ok(sug0.singles.some((s) => s.transaction.id === d.id && s.reason === 'Looks like money from Gauri Vivek Ballal'));
  const g0 = (await call(A, 'GET', '/transactions/review-groups')).body;
  assert.equal(g0.find((g) => g.direction === 'credit').transferHint.name, 'Gauri Vivek Ballal');

  for (const [u, a] of [[A, a1], [B, b1]]) {
    assert.equal((await call(u, 'PATCH', `/accounts/${a.id}`, { shareWithHousehold: true })).status, 200);
  }
  assert.equal((await call(A, 'GET', `/transactions/${d.id}/link-candidates`)).body[0].id, c.id);
  const det = (await call(A, 'POST', '/transfers/detect')).body;
  assert.equal(det.crossUserPaired, 0);
  assert.equal((await call(A, 'POST', '/transfers/pair', { txnIdA: d.id, txnIdB: c.id })).status, 200);
  const aRow = (await call(A, 'GET', '/transactions?limit=50')).body.find((t) => t.id === d.id);
  const bRow = (await call(B, 'GET', '/transactions?limit=50')).body.find((t) => t.id === c.id);
  assert.equal(aRow.isTransfer, true);
  assert.equal(bRow.isTransfer, true);
  assert.equal(aRow.transferPairId, bRow.transferPairId);
  assert.equal(aRow.transferPartner.accountName, 'B main');
  assert.equal(aRow.transferPartner.ownerName, 'Gauri Vivek Ballal');

  // Single-sided row marked as an unlinked transfer, then released with its partner.
  assert.equal((await call(A, 'PATCH', `/transactions/${e.id}/transfer`, { isTransfer: true })).status, 200);
  assert.equal((await call(A, 'PATCH', `/transactions/${d.id}/transfer`, { isTransfer: false })).status, 200);
  const bAfter = (await call(B, 'GET', '/transactions?limit=50')).body.find((t) => t.id === c.id);
  assert.equal(bAfter.isTransfer, false);
  assert.equal(bAfter.transferPairId, null);

  // Manual pair with the partner's row, then the group action path.
  assert.equal((await call(A, 'POST', '/transfers/pair', { txnIdA: d.id, txnIdB: c.id })).status, 200);
  const grp = (await call(A, 'POST', '/transactions/review-groups/mark-transfers', { merchantKey: 'gauri vivek ballal', direction: 'credit' })).body;
  assert.ok(grp.total >= 0);

  // Privacy: unsharing the partner account removes their row from candidates.
  const f = await txn(A, a1.id, 999, 'credit', '2026-10-10', 'X');
  await txn(B, b1.id, 999, 'debit', '2026-10-10', 'Y');
  assert.equal((await call(A, 'GET', `/transactions/${f.id}/link-candidates`)).body.length, 1);
  await call(B, 'PATCH', `/accounts/${b1.id}`, { shareWithHousehold: false });
  assert.equal((await call(A, 'GET', `/transactions/${f.id}/link-candidates`)).body.length, 0);
});
