import { randomInt } from 'node:crypto';

/** Pure household rules (no DB access) so they can be unit-tested with synthetic data. */

export const HOUSEHOLD_MAX_MEMBERS = 6;
export const INVITE_TTL_DAYS = 7;

/** No 0/O/1/I/L so codes can be read out loud or typed from a screenshot. */
const CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const CODE_LENGTH = 8;

export class HouseholdError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

export function generateInviteCode(randomIntFn = randomInt) {
  let code = '';
  for (let i = 0; i < CODE_LENGTH; i++) {
    code += CODE_ALPHABET[randomIntFn(CODE_ALPHABET.length)];
  }
  return code;
}

/** Stored form: upper-case, no spaces or dashes. Returns null when the shape is impossible. */
export function normalizeInviteCode(input) {
  const code = String(input ?? '').toUpperCase().replace(/[\s-]+/g, '');
  if (code.length !== CODE_LENGTH) return null;
  for (const ch of code) if (!CODE_ALPHABET.includes(ch)) return null;
  return code;
}

/** Display form: ABCD-EFGH. */
export function formatInviteCode(code) {
  return code.length === CODE_LENGTH ? `${code.slice(0, 4)}-${code.slice(4)}` : code;
}

export function inviteExpiry(now = new Date()) {
  return new Date(now.getTime() + INVITE_TTL_DAYS * 24 * 60 * 60 * 1000);
}

/** 'active' | 'used' | 'revoked' | 'expired' (revoked wins over used wins over expired). */
export function inviteStatus(invite, now = new Date()) {
  if (invite.revoked) return 'revoked';
  if (invite.used_by || invite.used_at) return 'used';
  if (new Date(invite.expires_at).getTime() <= now.getTime()) return 'expired';
  return 'active';
}

const INVITE_PROBLEMS = {
  revoked: 'This invite was revoked by the household owner.',
  used: 'This invite code has already been used.',
  expired: 'This invite code has expired. Ask the owner for a new one.',
};

/** Throws HouseholdError unless the invite can be redeemed now. */
export function assertInviteRedeemable(invite, now = new Date()) {
  if (!invite) throw new HouseholdError(404, 'Invite code not found. Check the code and try again.');
  const status = inviteStatus(invite, now);
  if (status !== 'active') throw new HouseholdError(410, INVITE_PROBLEMS[status]);
}

export function assertCanAddMember(memberCount, max = HOUSEHOLD_MAX_MEMBERS) {
  if (memberCount >= max) {
    throw new HouseholdError(409, `This household already has the maximum of ${max} members.`);
  }
}

/**
 * Decide the (share_with_household, household_id) pair for an account create/update request.
 * `household_id` is always derived from the caller's own membership - never from client input -
 * so an account can only ever be shared into the household the caller currently belongs to.
 * Returns null when the request does not touch sharing.
 * @param {{ shareWithHousehold?: boolean, householdId?: string|null }} input
 * @param {{ householdId: string }|null} membership
 */
export function resolveShareUpdate(input, membership) {
  const { shareWithHousehold, householdId } = input;
  if (shareWithHousehold === undefined) {
    if (householdId === undefined) return null;
    throw new HouseholdError(400, 'Use shareWithHousehold to share or unshare an account.');
  }
  if (!shareWithHousehold) {
    if (householdId) throw new HouseholdError(400, 'An unshared account cannot belong to a household.');
    return { share: false, householdId: null };
  }
  if (!membership) {
    throw new HouseholdError(409, 'Create or join a household before sharing an account.');
  }
  if (householdId && householdId !== membership.householdId) {
    throw new HouseholdError(403, 'You can only share accounts with your own household.');
  }
  return { share: true, householdId: membership.householdId };
}

const SHARED_PARAM_RE = /^\$\d+$/;

/**
 * THE consent rule, in one place. SQL subquery returning the ids of accounts that are visible
 * in household views: share_with_household = true AND household_id = the household AND the
 * account's owner is a CURRENT member of that household. Every household query must restrict
 * accounts with `... IN (${sharedAccountsSql('$1')})`.
 * @param {string} householdParam positional parameter holding the household id, e.g. '$1'
 */
export function sharedAccountsSql(householdParam = '$1') {
  if (!SHARED_PARAM_RE.test(householdParam)) throw new Error('householdParam must look like $1');
  return `SELECT sa.id FROM financial_accounts sa
    JOIN household_members sm ON sm.household_id = sa.household_id AND sm.user_id = sa.user_id
    WHERE sa.household_id = ${householdParam}::uuid AND sa.share_with_household = true`;
}

/** Same rule evaluated in memory (used by tests as an oracle for the SQL). */
export function isAccountShared(account, householdId, memberUserIds) {
  return (
    account.share_with_household === true &&
    account.household_id === householdId &&
    memberUserIds.includes(account.user_id)
  );
}

/**
 * Net worth from per-account rows (shared accounts only), mirroring routes/dashboard.js:
 * holdings always count as assets, the latest balance snapshot counts as an asset for
 * expense/investment accounts and as a liability (absolute value) for liability accounts.
 */
export function buildNetWorth(rows) {
  const lines = [];
  const members = new Map();
  let assets = 0;
  let liabilities = 0;
  for (const r of rows) {
    const holdings = Number(r.holdings_value ?? 0);
    const hasSnapshot = r.snapshot_balance !== null && r.snapshot_balance !== undefined;
    const balance = hasSnapshot ? Number(r.snapshot_balance) : 0;
    const isLiability = r.purpose === 'liability';
    const lineAssets = holdings + (hasSnapshot && !isLiability ? balance : 0);
    const lineLiabilities = hasSnapshot && isLiability ? Math.abs(balance) : 0;
    assets += lineAssets;
    liabilities += lineLiabilities;
    lines.push({
      accountId: r.account_id,
      accountName: r.account_name,
      kind: r.kind,
      purpose: r.purpose,
      memberId: r.user_id,
      memberName: r.display_name,
      holdingsValue: holdings,
      balance: hasSnapshot ? balance : null,
      balanceAsOf: r.snapshot_date ?? null,
      assets: lineAssets,
      liabilities: lineLiabilities,
      netWorth: lineAssets - lineLiabilities,
    });
    const m = members.get(r.user_id) ?? {
      memberId: r.user_id,
      memberName: r.display_name,
      assets: 0,
      liabilities: 0,
      accountCount: 0,
    };
    m.assets += lineAssets;
    m.liabilities += lineLiabilities;
    m.accountCount += 1;
    members.set(r.user_id, m);
  }
  return {
    assets,
    liabilities,
    netWorth: assets - liabilities,
    accountCount: lines.length,
    members: [...members.values()].map((m) => ({ ...m, netWorth: m.assets - m.liabilities })),
    accounts: lines,
  };
}

/** Spent-vs-limit status shared with the personal budgets screen thresholds (80 % warning). */
export function budgetStatus(limit, spent) {
  const ratio = limit > 0 ? spent / limit : 0;
  let alert = null;
  if (ratio >= 1) alert = 'over';
  else if (ratio >= 0.8) alert = 'warning';
  return {
    limitAmount: limit,
    spent,
    remaining: Math.max(0, limit - spent),
    percentUsed: Math.round(ratio * 100),
    alert,
  };
}
