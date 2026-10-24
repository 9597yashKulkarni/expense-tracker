import { Router } from 'express';
import { z } from 'zod';
import { requireAuth } from '../middleware/auth.js';
import {
  acceptSuggestions,
  getTransferSuggestions,
  linkCandidates,
  pairTransactions,
  runTransferDetection,
  setTransferFlag,
} from '../services/transfers.js';

const router = Router();
export const transactionTransferRouter = Router();

const fail = (res, e) => {
  if (e.status) return res.status(e.status).json({ error: e.message });
  throw e;
};

router.post('/detect', requireAuth, async (req, res) => {
  res.json(await runTransferDetection(req.userId));
});

router.get('/suggestions', requireAuth, async (req, res) => {
  res.json(await getTransferSuggestions(req.userId));
});

router.post('/accept-suggestions', requireAuth, async (req, res) => {
  res.json(await acceptSuggestions(req.userId));
});

const pairSchema = z.object({ txnIdA: z.string().uuid(), txnIdB: z.string().uuid() });
router.post('/pair', requireAuth, async (req, res) => {
  const parsed = pairSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: parsed.error.flatten() });
  try {
    await pairTransactions(req.userId, parsed.data.txnIdA, parsed.data.txnIdB);
    res.json({ ok: true });
  } catch (e) {
    fail(res, e);
  }
});

transactionTransferRouter.get('/:id/link-candidates', requireAuth, async (req, res) => {
  if (!z.string().uuid().safeParse(req.params.id).success) return res.status(400).json({ error: 'Invalid request' });
  try {
    res.json(await linkCandidates(req.userId, req.params.id));
  } catch (e) {
    fail(res, e);
  }
});

transactionTransferRouter.patch('/:id/transfer', requireAuth, async (req, res) => {
  const parsed = z.object({ isTransfer: z.boolean() }).safeParse(req.body);
  if (!parsed.success || !z.string().uuid().safeParse(req.params.id).success) {
    return res.status(400).json({ error: 'Invalid request' });
  }
  try {
    await setTransferFlag(req.userId, req.params.id, parsed.data.isTransfer);
    res.json({ ok: true });
  } catch (e) {
    fail(res, e);
  }
});

export default router;
