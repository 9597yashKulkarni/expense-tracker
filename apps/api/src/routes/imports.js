import { Router } from 'express';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { fingerprintFromRow } from '../services/dedupe.js';
import { insertTransaction } from '../services/insertTransaction.js';

const router = Router();

const rowSchema = z.object({
  bookedAt: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  amount: z.number().positive(),
  direction: z.enum(['debit', 'credit']),
  payee: z.string().max(200).optional(),
  note: z.string().max(500).optional(),
  externalRef: z.string().max(120).optional(),
  rawText: z.string().max(4000).optional(),
});

const importSchema = z.object({
  accountId: z.string().uuid(),
  incremental: z.boolean().optional().default(true),
  rows: z.array(rowSchema).min(1).max(5000),
});

router.post('/statement', requireAuth, async (req, res) => {
  const parsed = importSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  const { accountId, incremental, rows } = parsed.data;

  const acc = await query(
    'SELECT id, last_import_fingerprint FROM financial_accounts WHERE id = $1 AND user_id = $2',
    [accountId, req.userId],
  );
  if (!acc.rows.length) return res.status(400).json({ error: 'Invalid account' });

  const sorted = [...rows].sort((a, b) => a.bookedAt.localeCompare(b.bookedAt));
  let startIdx = 0;
  const watermark = acc.rows[0].last_import_fingerprint;
  if (incremental && watermark) {
    const idx = sorted.findIndex((row) => fingerprintFromRow(req.userId, accountId, row) === watermark);
    if (idx >= 0) startIdx = idx + 1;
  }

  const slice = sorted.slice(startIdx);
  let inserted = 0;
  let duplicates = 0;
  let skippedBeforeWatermark = startIdx;
  let needsReview = 0;
  let lastFingerprint = watermark;

  for (const row of slice) {
    const result = await insertTransaction(req.userId, {
      accountId,
      bookedAt: row.bookedAt,
      amount: row.amount,
      direction: row.direction,
      payee: row.payee,
      note: row.note,
      rawText: row.rawText ?? row.note,
      source: 'statement',
      externalRef: row.externalRef,
    });
    if (result.status === 'inserted') {
      inserted += 1;
      if (!result.categoryId) needsReview += 1;
      lastFingerprint = result.dedupeKey;
    } else if (result.status === 'duplicate') {
      duplicates += 1;
      lastFingerprint = result.dedupeKey;
    }
  }

  if (sorted.length) {
    const lastRow = sorted[sorted.length - 1];
    lastFingerprint = fingerprintFromRow(req.userId, accountId, lastRow);
  }

  if (lastFingerprint) {
    await query(
      'UPDATE financial_accounts SET last_import_fingerprint = $2 WHERE id = $1 AND user_id = $3',
      [accountId, lastFingerprint, req.userId],
    );
  }

  res.json({
    inserted,
    duplicates,
    skippedBeforeWatermark,
    needsReview,
    processed: slice.length,
  });
});

export default router;
