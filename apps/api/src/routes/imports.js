import { Router } from 'express';
import multer from 'multer';
import { z } from 'zod';
import { requireAuth } from '../middleware/auth.js';
import { importStatementBatch } from '../services/importBatch.js';
import { parseExcelBufferDetailed } from '../services/parsers/excelParser.js';
import { parsePdfBuffer } from '../services/parsers/pdfParser.js';
import { buildParseSummary } from '../services/parsers/summary.js';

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
