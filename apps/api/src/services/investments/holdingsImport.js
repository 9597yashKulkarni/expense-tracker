/**
 * Persist parsed holdings idempotently.
 *
 * Identity is `holdings.import_key` (see migration 006): the same CAS / broker file imported twice
 * UPDATES the existing rows. Manual rows (import_key NULL) with the same ISIN or name in the same
 * account are adopted by the import instead of being duplicated. Rows are never deleted by an
 * import (a holding missing from a newer file simply keeps its last values).
 */
import { pool, query } from '../../db.js';
import { normalizeName, round } from './common.js';

const ACCOUNT_TARGETS = {
  cas_mf: { kind: 'mf', name: 'Mutual funds (CAS)', institution: 'CAMS / KFintech' },
  cas_demat: { kind: 'demat', name: 'Demat (NSDL / CDSL CAS)', institution: 'NSDL / CDSL' },
};

export class ImportAccountError extends Error {
  constructor(message) {
    super(message);
    this.status = 400;
    this.code = 'INVALID_ACCOUNT';
  }
}

/** Account given by the user must be one of their investment accounts. */
export async function loadOwnedInvestmentAccount(userId, accountId) {
  const res = await query(
    `SELECT id, name, kind, purpose, institution FROM financial_accounts WHERE id = $1 AND user_id = $2`,
    [accountId, userId],
  );
  const acc = res.rows[0];
  if (!acc) throw new ImportAccountError('Invalid account');
  if (acc.purpose !== 'investment') {
    throw new ImportAccountError('Choose an investment account (type Mutual fund or Demat) for holdings');
  }
  return acc;
}

/**
 * Find (or describe, in dry-run) the account for an automatically routed import.
 * @param {'cas_mf'|'cas_demat'|'broker'} target
 * @param {{broker?: string}} [opts]
 * @returns {Promise<{id: string|null, name: string, kind: string, created: boolean, willCreate: boolean}>}
 */
export async function resolveAutoAccount(userId, target, { broker, dryRun = false } = {}) {
  let spec;
  if (target === 'broker') {
    const label = broker || 'Broker';
    spec = { kind: 'demat', name: `${label} (demat)`, institution: label };
  } else {
    spec = ACCOUNT_TARGETS[target];
  }
  const existing = await query(
    `SELECT id, name, kind, institution FROM financial_accounts
     WHERE user_id = $1 AND purpose = 'investment' AND kind = $2
     ORDER BY created_at`,
    [userId, spec.kind],
  );
  let match;
  if (target === 'cas_mf') {
    match = existing.rows[0];
  } else {
    const needle = spec.institution.toLowerCase().split(/\s*\/\s*/)[0];
    match = existing.rows.find(
      (a) =>
        a.name.toLowerCase().includes(needle) ||
        (a.institution || '').toLowerCase().includes(needle),
    );
  }
  if (match) {
    return { id: match.id, name: match.name, kind: match.kind, created: false, willCreate: false };
  }
  if (dryRun) {
    return { id: null, name: spec.name, kind: spec.kind, created: false, willCreate: true };
  }
  const created = await query(
    `INSERT INTO financial_accounts (user_id, name, kind, purpose, institution)
     VALUES ($1, $2, $3, 'investment', $4) RETURNING id, name, kind`,
    [userId, spec.name, spec.kind, spec.institution],
  );
  const row = created.rows[0];
  return { id: row.id, name: row.name, kind: row.kind, created: true, willCreate: false };
}

const sameNumber = (a, b, dp = 4) =>
  (a == null && b == null) || (a != null && b != null && round(Number(a), dp) === round(Number(b), dp));

/**
 * Decide what an import would do for each row, given the account's existing holdings.
 * @param {object[]} existing  holdings rows of the account (db column names)
 * @param {object[]} rows      parsed holdings
 * @param {string} asOfDate    statement date (YYYY-MM-DD)
 */
export function planHoldings(existing, rows, asOfDate) {
  const byKey = new Map(existing.filter((e) => e.import_key).map((e) => [e.import_key, e]));
  const manual = existing.filter((e) => !e.import_key);
  const claimed = new Set();
  return rows.map((row) => {
    let current = byKey.get(row.importKey) || null;
    if (!current) {
      const nameKey = normalizeName(row.name);
      current =
        manual.find(
          (m) =>
            !claimed.has(m.id) &&
            ((row.isin && (m.isin === row.isin || m.symbol_or_isin === row.isin)) ||
              (nameKey && normalizeName(m.name) === nameKey)),
        ) || null;
      if (current) claimed.add(current.id);
    }
    if (!current) {
      return { row, action: row.quantity > 0 ? 'new' : 'skipped', existing: null, reason: row.quantity > 0 ? null : 'zero balance' };
    }
    const curDate = current.as_of_date ? String(current.as_of_date).slice(0, 10) : null;
    if (curDate && asOfDate && curDate > asOfDate && current.import_key) {
      return { row, action: 'skipped', existing: current, reason: 'newer data already stored' };
    }
    const priceUsable =
      row.unitPriceInr != null &&
      (!current.price_as_of ||
        !row.priceAsOf ||
        row.priceAsOf >= String(current.price_as_of).slice(0, 10));
    const nextPrice = priceUsable ? row.unitPriceInr : current.unit_price_inr;
    const nextCost = row.costValueInr ?? current.cost_value_inr;
    const unchanged =
      sameNumber(current.quantity, row.quantity, 6) &&
      sameNumber(current.unit_price_inr, nextPrice) &&
      sameNumber(current.cost_value_inr, nextCost, 2) &&
      current.import_key === row.importKey;
    return {
      row,
      action: unchanged ? 'unchanged' : 'update',
      existing: current,
      priceUsable,
    };
  });
}

export function previewRow(plan) {
  const r = plan.row;
  const price = plan.action === 'update' && !plan.priceUsable ? plan.existing?.unit_price_inr : r.unitPriceInr;
  return {
    name: r.name,
    isin: r.isin,
    holdingType: r.holdingType,
    quantity: r.quantity,
    unitPriceInr: price != null ? Number(price) : null,
    valueInr: price != null ? round(Number(price) * r.quantity) : r.marketValueInr,
    costValueInr: r.costValueInr,
    amcOrBroker: r.amcOrBroker,
    folioOrClientId: r.folioOrClientId,
    priceAsOf: r.priceAsOf,
    action: plan.action,
    reason: plan.reason || null,
  };
}

async function loadExisting(client, userId, accountId) {
  const res = await client.query(
    `SELECT id, name, symbol_or_isin, isin, quantity, unit_price_inr,
            to_char(as_of_date, 'YYYY-MM-DD') AS as_of_date,
            to_char(price_as_of, 'YYYY-MM-DD') AS price_as_of,
            cost_value_inr, import_key
     FROM holdings WHERE user_id = $1 AND account_id = $2`,
    [userId, accountId],
  );
  return res.rows;
}

/** Dry run: plan against an account that may not exist yet (then everything is new). */
export async function previewImport(userId, accountId, rows, asOfDate) {
  const existing = accountId ? await loadExisting({ query }, userId, accountId) : [];
  const plans = planHoldings(existing, rows, asOfDate);
  return summarize(plans);
}

function summarize(plans) {
  const counts = { found: plans.length, inserted: 0, updated: 0, unchanged: 0, skipped: 0 };
  for (const p of plans) {
    if (p.action === 'new') counts.inserted += 1;
    else if (p.action === 'update') counts.updated += 1;
    else if (p.action === 'unchanged') counts.unchanged += 1;
    else counts.skipped += 1;
  }
  return { counts, holdings: plans.map(previewRow) };
}

/**
 * Apply an import in one transaction.
 * @param {'cas'|'broker'} source
 */
export async function applyImport(userId, accountId, rows, { asOfDate, source }) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const existing = await loadExisting(client, userId, accountId);
    const plans = planHoldings(existing, rows, asOfDate);
    for (const plan of plans) {
      const r = plan.row;
      if (plan.action === 'new') {
        await client.query(
          `INSERT INTO holdings
             (user_id, account_id, name, symbol_or_isin, quantity, unit_price_inr, as_of_date,
              holding_type, isin, cost_value_inr, amc_or_broker, folio_or_client_id,
              price_source, price_as_of, source, import_key)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16)`,
          [
            userId,
            accountId,
            r.name,
            r.isin || r.symbol || null,
            r.quantity,
            r.unitPriceInr,
            asOfDate,
            r.holdingType,
            r.isin,
            r.costValueInr,
            r.amcOrBroker,
            r.folioOrClientId,
            r.unitPriceInr != null ? 'import' : null,
            r.unitPriceInr != null ? r.priceAsOf || asOfDate : null,
            source,
            r.importKey,
          ],
        );
      } else if (plan.action === 'update') {
        await client.query(
          `UPDATE holdings SET
             name = $3,
             symbol_or_isin = COALESCE($4, symbol_or_isin),
             quantity = $5,
             unit_price_inr = CASE WHEN $6::boolean THEN $7::numeric ELSE unit_price_inr END,
             price_source = CASE WHEN $6::boolean THEN 'import' ELSE price_source END,
             price_as_of = CASE WHEN $6::boolean THEN COALESCE($8::date, $9::date) ELSE price_as_of END,
             as_of_date = $9,
             holding_type = $10,
             isin = COALESCE($11, isin),
             cost_value_inr = COALESCE($12, cost_value_inr),
             amc_or_broker = COALESCE($13, amc_or_broker),
             folio_or_client_id = COALESCE($14, folio_or_client_id),
             source = $15,
             import_key = $16,
             updated_at = now()
           WHERE id = $1 AND user_id = $2`,
          [
            plan.existing.id,
            userId,
            r.name,
            r.isin || r.symbol || null,
            r.quantity,
            Boolean(plan.priceUsable),
            r.unitPriceInr,
            r.priceAsOf,
            asOfDate,
            r.holdingType,
            r.isin,
            r.costValueInr,
            r.amcOrBroker,
            r.folioOrClientId,
            source,
            r.importKey,
          ],
        );
      }
    }
    await client.query('COMMIT');
    return summarize(plans);
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }
}
