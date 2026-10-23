import { Router } from 'express';
import bcrypt from 'bcryptjs';
import { z } from 'zod';
import { query } from '../db.js';
import { seedCategoriesForUser } from '../defaultCategories.js';
import { signToken } from '../middleware/auth.js';
import { generateInboundToken } from '../services/inboundEmail.js';

const router = Router();

const registerSchema = z.object({
  email: z.string().email().max(320),
  password: z.string().min(8).max(128),
  displayName: z.string().min(1).max(120),
});

const loginSchema = z.object({
  email: z.string().email(),
  password: z.string().min(1),
});

router.post('/register', async (req, res) => {
  if (process.env.ALLOW_REGISTRATION === 'false') {
    return res.status(403).json({ error: 'Registration is disabled' });
  }
  const parsed = registerSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'Invalid registration details' });
  }
  const { email, password, displayName } = parsed.data;
  const existing = await query('SELECT id FROM users WHERE email = $1', [
    email.toLowerCase(),
  ]);
  if (existing.rows.length) {
    return res.status(409).json({ error: 'Email already registered' });
  }
  const passwordHash = await bcrypt.hash(password, 12);
  const inboundToken = generateInboundToken();
  const result = await query(
    `INSERT INTO users (email, password_hash, display_name, inbound_email_token)
     VALUES ($1, $2, $3, $4)
     RETURNING id, email, display_name, created_at`,
    [email.toLowerCase(), passwordHash, displayName.trim(), inboundToken],
  );
  const user = result.rows[0];
  await seedCategoriesForUser(query, user.id);
  const token = signToken(user);
  res.status(201).json({ token, user: { id: user.id, email: user.email, displayName: user.display_name } });
});

router.post('/login', async (req, res) => {
  const parsed = loginSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'Invalid email or password' });
  }
  const { email, password } = parsed.data;
  const result = await query(
    'SELECT id, email, display_name, password_hash FROM users WHERE email = $1',
    [email.toLowerCase()],
  );
  const row = result.rows[0];
  if (!row || !(await bcrypt.compare(password, row.password_hash))) {
    return res.status(401).json({ error: 'Invalid email or password' });
  }
  const token = signToken(row);
  res.json({
    token,
    user: { id: row.id, email: row.email, displayName: row.display_name },
  });
});

export default router;
