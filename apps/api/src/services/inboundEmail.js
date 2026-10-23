import { randomBytes } from 'crypto';
import { query } from '../db.js';

export function generateInboundToken() {
  return randomBytes(16).toString('hex');
}

export function inboundAddressForToken(token) {
  const domain = process.env.INBOUND_EMAIL_DOMAIN || 'alerts.expense-tracker.local';
  return `alerts+${token}@${domain}`;
}

export async function ensureUserInboundToken(userId) {
  const existing = await query('SELECT inbound_email_token FROM users WHERE id = $1', [userId]);
  let token = existing.rows[0]?.inbound_email_token;
  if (!token) {
    token = generateInboundToken();
    await query('UPDATE users SET inbound_email_token = $2 WHERE id = $1', [userId, token]);
  }
  return token;
}

export async function resolveUserByInboundToken(token) {
  if (!token) return null;
  const result = await query(
    'SELECT id, email_default_account_id FROM users WHERE inbound_email_token = $1',
    [token],
  );
  return result.rows[0] || null;
}

export function extractTokenFromRecipient(recipient) {
  const s = String(recipient || '').toLowerCase();
  const match = s.match(/alerts\+([a-f0-9]{32})@/);
  return match?.[1] || null;
}

export async function resolveEmailTargetAccount(userId, preferredAccountId) {
  if (preferredAccountId) {
    const acc = await query(
      'SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2',
      [preferredAccountId, userId],
    );
    if (acc.rows.length) return acc.rows[0].id;
  }
  const user = await query('SELECT email_default_account_id FROM users WHERE id = $1', [userId]);
  const def = user.rows[0]?.email_default_account_id;
  if (def) {
    const acc = await query(
      'SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2',
      [def, userId],
    );
    if (acc.rows.length) return acc.rows[0].id;
  }
  const first = await query(
    `SELECT id FROM financial_accounts WHERE user_id = $1 AND purpose = 'expense'
     ORDER BY created_at ASC LIMIT 1`,
    [userId],
  );
  return first.rows[0]?.id || null;
}
