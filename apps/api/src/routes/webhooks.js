import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { importStatementBatch } from '../services/importBatch.js';
import { parseEmailAlerts } from '../services/parsers/emailParser.js';
import {
  extractTokenFromRecipient,
  resolveEmailTargetAccount,
  resolveUserByInboundToken,
} from '../services/inboundEmail.js';

const router = Router();

const webhookSecret = process.env.INBOUND_EMAIL_WEBHOOK_SECRET || '';

const payloadSchema = z.object({
  from: z.string().optional(),
  subject: z.string().optional(),
  text: z.string().optional(),
  html: z.string().optional(),
  to: z.string().optional(),
  recipient: z.string().optional(),
});

/**
 * Public webhook for mail forwarders (Mailgun, Cloudflare Email Routing worker, etc.)
 * Auth: ?secret=INBOUND_EMAIL_WEBHOOK_SECRET or header x-webhook-secret
 * User resolved from `to` / `recipient` local part alerts+<token>@domain
 */
router.post('/inbound-email', async (req, res) => {
  const secret = req.query.secret || req.headers['x-webhook-secret'];
  if (webhookSecret && secret !== webhookSecret) {
    return res.status(401).json({ error: 'Unauthorized' });
  }

  const parsed = payloadSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'Invalid payload' });
  const d = parsed.data;
  const recipient = d.to || d.recipient || '';
  const token =
    extractTokenFromRecipient(recipient) ||
    extractTokenFromRecipient(req.query.token || '');

  const user = await resolveUserByInboundToken(token);
  if (!user) return res.status(404).json({ error: 'Unknown inbound address' });

  const rows = parseEmailAlerts({ subject: d.subject, text: d.text, html: d.html });
  if (!rows.length) {
    await query(
      `INSERT INTO email_ingest_log (user_id, from_address, subject, body_preview, parsed_count, inserted_count)
       VALUES ($1, $2, $3, $4, 0, 0)`,
      [user.id, d.from || null, d.subject || null, (d.text || '').slice(0, 500)],
    );
    return res.json({ ok: true, inserted: 0, parsed: 0, message: 'No transactions parsed' });
  }

  const accountId = await resolveEmailTargetAccount(user.id, null);
  if (!accountId) {
    return res.status(409).json({ error: 'User has no expense account for email import' });
  }

  const result = await importStatementBatch({
    userId: user.id,
    accountId,
    rows,
    incremental: true,
    source: 'email',
  });

  await query(
    `INSERT INTO email_ingest_log (user_id, from_address, subject, body_preview, parsed_count, inserted_count)
     VALUES ($1, $2, $3, $4, $5, $6)`,
    [
      user.id,
      d.from || null,
      d.subject || null,
      (d.text || d.subject || '').slice(0, 500),
      rows.length,
      result.inserted,
    ],
  );

  res.json({ ok: true, ...result, rowsDetected: rows.length });
});

export default router;
