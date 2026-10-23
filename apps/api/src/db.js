import pg from 'pg';

const { Pool } = pg;

const connectionString =
  process.env.DATABASE_URL ||
  'postgres://expense:expense_dev@localhost:5433/expense_tracker';

export const pool = new Pool({ connectionString });

export async function query(text, params) {
  return pool.query(text, params);
}
