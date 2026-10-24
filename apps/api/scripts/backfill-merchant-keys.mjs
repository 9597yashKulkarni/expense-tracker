/**
 * Fill transactions.merchant_key for rows that have none (NULL). Idempotent: '' means "no usable key".
 * Usage: cd apps/api && node scripts/backfill-merchant-keys.mjs
 */
import 'dotenv/config';
import { pool } from '../src/db.js';
import { merchantKey } from '../src/services/merchant.js';

const BATCH = 1000;
let total = 0;
for (;;) {
  const res = await pool.query(
    'SELECT id, payee, raw_text FROM transactions WHERE merchant_key IS NULL LIMIT $1',
    [BATCH],
  );
  if (!res.rows.length) break;
  await pool.query(
    `UPDATE transactions t SET merchant_key = v.k
       FROM unnest($1::uuid[], $2::text[]) AS v(id, k) WHERE t.id = v.id`,
    [res.rows.map((r) => r.id), res.rows.map((r) => merchantKey(r.payee, r.raw_text))],
  );
  total += res.rows.length;
}
console.log(`merchant_key backfilled for ${total} transaction(s)`);
await pool.end();
