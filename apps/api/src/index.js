import 'dotenv/config';
import express from 'express';
import cors from 'cors';
import authRoutes from './routes/auth.js';
import meRoutes from './routes/me.js';
import categoryRoutes from './routes/categories.js';
import accountRoutes from './routes/accounts.js';
import householdRoutes from './routes/household.js';
import transactionRoutes from './routes/transactions.js';
import budgetRoutes from './routes/budgets.js';
import dashboardRoutes from './routes/dashboard.js';
import holdingRoutes from './routes/holdings.js';
import investmentRoutes from './routes/investments.js';
import categoryRuleRoutes from './routes/categoryRules.js';
import importRoutes from './routes/imports.js';
import reparseRoutes from './routes/reparse.js';
import webhookRoutes from './routes/webhooks.js';
import transferRoutes, { transactionTransferRouter } from './routes/transfers.js';
import accountBalanceRoutes from './routes/accountBalances.js';
import { pool } from './db.js';

const app = express();
const port = Number(process.env.PORT) || 4000;

app.use(cors({ origin: true, credentials: true, exposedHeaders: ['X-Total-Count'] }));
app.use(express.json({ limit: '5mb' }));

app.get('/health', async (_req, res) => {
  try {
    await pool.query('SELECT 1');
    res.json({ ok: true });
  } catch {
    res.status(503).json({ ok: false, error: 'Database unavailable' });
  }
});

app.use('/auth', authRoutes);
app.use('/me', meRoutes);
app.use('/categories', categoryRoutes);
app.use('/accounts', accountBalanceRoutes);
app.use('/accounts', accountRoutes);
app.use('/household', householdRoutes);
app.use('/transactions', transactionTransferRouter);
app.use('/transactions', transactionRoutes);
app.use('/transfers', transferRoutes);
app.use('/budgets', budgetRoutes);
app.use('/dashboard', dashboardRoutes);
app.use('/holdings', holdingRoutes);
app.use('/investments', investmentRoutes);
app.use('/category-rules', categoryRuleRoutes);
app.use('/imports/reparse', reparseRoutes);
app.use('/imports', importRoutes);
app.use('/webhooks', webhookRoutes);

app.use((err, _req, res, _next) => {
  console.error(err);
  res.status(500).json({ error: 'Internal server error' });
});

app.listen(port, () => {
  console.log(`Expense API listening on http://localhost:${port}`);
});
