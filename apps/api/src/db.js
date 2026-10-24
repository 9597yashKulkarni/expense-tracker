import pg from 'pg';

const { Pool, types } = pg;

// DATE columns stay 'YYYY-MM-DD' strings; the default JS Date conversion shifts dates by a day in IST.
types.setTypeParser(1082, (value) => value);

const connectionString =
  process.env.DATABASE_URL ||
  'postgres://expense:expense_dev@localhost:5433/expense_tracker';

export const pool = new Pool({ connectionString });

export async function query(text, params) {
  return pool.query(text, params);
}
