import { Router } from 'express';
import multer from 'multer';
import { z } from 'zod';
import { query } from '../db.js';
import { requireAuth } from '../middleware/auth.js';
import { importStatementBatch } from '../services/importBatch.js';
import { parseEmailAlerts } from '../services/parsers/emailParser.js';
import { parseExcelBufferDetailed } from '../services/parsers/excelParser.js';
import { parsePdfBuffer } from '../services/parsers/pdfParser.js';
import { PARSER_VERSION } from '../services/parsers/balanceChain.js';
import { buildParseSummary } from '../services/parsers/summary.js';
import {
  ensureUserInboundToken,
  inboundAddressForToken,
  resolveEmailTargetAccount,
} from '../services/inboundEmail.js';

const router = Router();
const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 12 * 1024 * 1024 },
});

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

router.get('/inbound-email', requireAuth, async (req, res) => {
  const token = await ensureUserInboundToken(req.userId);
  const user = await query(
    'SELECT email_default_account_id FROM users WHERE id = $1',
    [req.userId],
  );
  res.json({
    address: inboundAddressForToken(token),
    token,
    defaultAccountId: user.rows[0]?.email_default_account_id || null,
    instructions:
      'Forward bank alert emails to this address. Use the first expense account or set a default below.',
  });
});

router.put('/inbound-email/default-account', requireAuth, async (req, res) => {
  const accountId = z.string().uuid().nullable().parse(req.body.accountId);
  if (accountId) {
    const acc = await query(
      'SELECT id FROM financial_accounts WHERE id = $1 AND user_id = $2',
      [accountId, req.userId],
    );
    if (!acc.rows.length) return res.status(400).json({ error: 'Invalid account' });
  }
  await query('UPDATE users SET email_default_account_id = $2 WHERE id = $1', [
    req.userId,
    accountId,
  ]);
  res.json({ ok: true, defaultAccountId: accountId });
});

const emailPasteSchema = z.object({
  accountId: z.string().uuid().optional(),
  subject: z.string().max(500).optional(),
  text: z.string().min(10).max(50000),
  html: z.string().max(100000).optional(),
  incremental: z.boolean().optional().default(true),
  dryRun: z.boolean().optional().default(false),
});

router.post('/email', requireAuth, async (req, res) => {
  const parsed = emailPasteSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'Invalid email payload' });
  const d = parsed.data;
  const rows = parseEmailAlerts({ subject: d.subject, text: d.text, html: d.html }).map((r) => ({
    ...r,
    bank: 'email',
    parserVersion: PARSER_VERSION,
  }));
  if (!rows.length) return res.status(422).json({ error: 'No transactions detected in email' });

  if (d.dryRun) {
    return res.json({ parsed: rows.length, rows: rows.slice(0, 10), dryRun: true });
  }

  const accountId = await resolveEmailTargetAccount(req.userId, d.accountId);
  if (!accountId) {
    return res.status(400).json({ error: 'Add an expense account or set email default account' });
  }

  const result = await importStatementBatch({
    userId: req.userId,
    accountId,
    rows,
    incremental: d.incremental,
    source: 'email',
  });

  await query(
    `INSERT INTO email_ingest_log (user_id, from_address, subject, body_preview, parsed_count, inserted_count)
     VALUES ($1, $2, $3, $4, $5, $6)`,
    [
      req.userId,
      'manual-paste',
      d.subject || null,
      d.text.slice(0, 500),
      rows.length,
      result.inserted,
    ],
  );

  res.json({ ...result, accountId, rowsDetected: rows.length });
});

router.post('/statement', requireAuth, async (req, res) => {
  const parsed = importSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'Invalid import payload' });
  const { accountId, incremental, rows } = parsed.data;
  try {
    const result = await importStatementBatch({
      userId: req.userId,
      accountId,
      rows,
      incremental,
      source: 'statement',
    });
    res.json(result);
  } catch (e) {
    res.status(e.status || 500).json({ error: e.message || 'Import failed' });
  }
});

async function handleFileImport(req, res, parseFn, sourceLabel) {
  if (!req.file?.buffer?.length) {
    return res.status(400).json({ error: 'File required' });
  }
  const accountId = req.body.accountId;
  if (!accountId || !z.string().uuid().safeParse(accountId).success) {
    return res.status(400).json({ error: 'accountId required' });
  }
  const incremental = req.body.incremental !== 'false';
  const replace = req.body.replace === 'true';
  const dryRun = req.body.dryRun === 'true';

  let rows;
  let meta = {};
  try {
    const parsed = await parseFn(req.file.buffer);
    rows = parsed.rows;
    const summary =
      parsed.summary ??
      buildParseSummary({
        rows,
        bank: parsed.bank,
        format: parsed.format,
        detection: { brand: parsed.bank !== 'excel', header: true, layout: 'spreadsheet columns' },
        stats: {
          chain: rows.filter((r) => r.confidence === 'chain').length,
          column: rows.filter((r) => r.confidence !== 'chain').length,
        },
        closingBalance: rows.length ? rows[rows.length - 1].balance ?? null : null,
      });
    meta = {
      bank: parsed.bank,
      bankLabel: summary.bankLabel,
      summary,
      textPreview: parsed.textPreview,
    };
  } catch (e) {
    return res.status(422).json({ error: `Could not parse ${sourceLabel}: ${e.message}` });
  }

  if (!rows?.length) {
    return res.status(422).json({ error: `No rows found in ${sourceLabel}`, ...meta });
  }

  if (dryRun) {
    return res.json({ dryRun: true, parsed: rows.length, rows: rows.slice(0, 15), ...meta });
  }

  try {
    const result = await importStatementBatch({
      userId: req.userId,
      accountId,
      rows,
      incremental,
      replace,
      source: 'statement',
    });
    res.json({ ...result, ...meta, fileName: req.file.originalname });
  } catch (e) {
    res.status(e.status || 500).json({ error: e.message || 'Import failed' });
  }
}

router.post('/statement/excel', requireAuth, upload.single('file'), (req, res) =>
  handleFileImport(req, res, async (buf) => parseExcelBufferDetailed(buf), 'Excel'),
);

router.post('/statement/pdf', requireAuth, upload.single('file'), (req, res) =>
  handleFileImport(req, res, parsePdfBuffer, 'PDF'),
);

export default router;
