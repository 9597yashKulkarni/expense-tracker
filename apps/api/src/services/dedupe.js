import { createHash } from 'crypto';

export function makeTransactionDedupeKey(userId, { accountId, bookedAt, amount, direction, payee, externalRef }) {
  const ref = externalRef || payee || '';
  const raw = `${userId}|${accountId}|${bookedAt}|${amount}|${direction}|${ref}`;
  return createHash('sha256').update(raw).digest('hex').slice(0, 32);
}

export function fingerprintFromRow(userId, accountId, row) {
  return makeTransactionDedupeKey(userId, {
    accountId,
    bookedAt: row.bookedAt,
    amount: row.amount,
    direction: row.direction,
    payee: row.payee,
    externalRef: row.externalRef,
  });
}
