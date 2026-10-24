import { pool, query } from '../db.js';
import {
  HOUSEHOLD_MAX_MEMBERS,
  HouseholdError,
  assertCanAddMember,
  assertInviteRedeemable,
  formatInviteCode,
  generateInviteCode,
  inviteExpiry,
  inviteStatus,
  normalizeInviteCode,
  sharedAccountsSql,
} from './householdCore.js';

async function withTx(fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    await client.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

/** The caller's household membership or null. */
export async function getMembership(userId, db = { query }) {
  const r = await db.query(
    `SELECT m.household_id, m.role, h.name, h.owner_user_id
     FROM household_members m JOIN households h ON h.id = m.household_id
     WHERE m.user_id = $1`,
    [userId],
  );
  if (!r.rows.length) return null;
  const row = r.rows[0];
  return {
    householdId: row.household_id,
    role: row.role,
    name: row.name,
    ownerUserId: row.owner_user_id,
  };
}

export async function requireMembership(userId) {
  const m = await getMembership(userId);
  if (!m) throw new HouseholdError(404, 'You are not in a household.');
  return m;
}

export async function requireOwner(userId) {
  const m = await requireMembership(userId);
  if (m.role !== 'owner') throw new HouseholdError(403, 'Only the household owner can do this.');
  return m;
}

/** Stop sharing every account of this user (leave / removal / delete). */
async function clearUserSharing(db, userId) {
  await db.query(
    `UPDATE financial_accounts SET share_with_household = false, household_id = NULL
     WHERE user_id = $1 AND (share_with_household = true OR household_id IS NOT NULL)`,
    [userId],
  );
}

export async function createHousehold(userId, name) {
  try {
    await withTx(async (db) => {
      if (await getMembership(userId, db)) {
        throw new HouseholdError(409, 'You are already in a household. Leave it before creating another.');
      }
      const h = await db.query(
        'INSERT INTO households (name, owner_user_id) VALUES ($1, $2) RETURNING id',
        [name.trim(), userId],
      );
      await db.query(
        `INSERT INTO household_members (household_id, user_id, role) VALUES ($1, $2, 'owner')`,
        [h.rows[0].id, userId],
      );
    });
  } catch (err) {
    if (err.code === '23505') throw new HouseholdError(409, 'You are already in a household.');
    throw err;
  }
}

/** My household with member display names, roles and shared-account COUNTS only. */
export async function getHouseholdOverview(userId) {
  const m = await getMembership(userId);
  if (!m) return null;
  const members = await query(
    `SELECT m.user_id, m.role, m.joined_at, u.display_name,
            (SELECT COUNT(*)::int FROM financial_accounts a
              WHERE a.id IN (${sharedAccountsSql('$1')}) AND a.user_id = m.user_id) AS shared_accounts
     FROM household_members m JOIN users u ON u.id = m.user_id
     WHERE m.household_id = $1
     ORDER BY (m.role = 'owner') DESC, m.joined_at, u.display_name`,
    [m.householdId],
  );
  const created = await query('SELECT created_at FROM households WHERE id = $1', [m.householdId]);
  return {
    id: m.householdId,
    name: m.name,
    role: m.role,
    ownerUserId: m.ownerUserId,
    createdAt: created.rows[0]?.created_at ?? null,
    maxMembers: HOUSEHOLD_MAX_MEMBERS,
    memberCount: members.rows.length,
    sharedAccountCount: members.rows.reduce((s, r) => s + r.shared_accounts, 0),
    members: members.rows.map((r) => ({
      userId: r.user_id,
      displayName: r.display_name,
      role: r.role,
      joinedAt: r.joined_at,
      sharedAccountCount: r.shared_accounts,
      isYou: r.user_id === userId,
    })),
  };
}

function mapInvite(row, now = new Date()) {
  return {
    id: row.id,
    code: formatInviteCode(row.code),
    inviteeEmail: row.invitee_email,
    createdAt: row.created_at,
    expiresAt: row.expires_at,
    status: inviteStatus(row, now),
    usedByName: row.used_by_name ?? null,
    usedAt: row.used_at,
  };
}

export async function createInvite(userId, inviteeEmail) {
  const m = await requireOwner(userId);
  return withTx(async (db) => {
    await db.query('SELECT id FROM households WHERE id = $1 FOR UPDATE', [m.householdId]);
    const members = await db.query(
      'SELECT COUNT(*)::int AS n FROM household_members WHERE household_id = $1',
      [m.householdId],
    );
    const active = await db.query(
      `SELECT COUNT(*)::int AS n FROM household_invites
       WHERE household_id = $1 AND NOT revoked AND used_by IS NULL AND expires_at > now()`,
      [m.householdId],
    );
    const free = HOUSEHOLD_MAX_MEMBERS - members.rows[0].n;
    if (free <= 0) assertCanAddMember(members.rows[0].n);
    if (active.rows[0].n >= free) {
      throw new HouseholdError(
        409,
        `You already have ${active.rows[0].n} active invite(s) for the ${free} free seat(s). Revoke one to create another.`,
      );
    }
    for (let attempt = 0; attempt < 5; attempt++) {
      const code = generateInviteCode();
      const ins = await db.query(
        `INSERT INTO household_invites (household_id, code, created_by, invitee_email, expires_at)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (code) DO NOTHING
         RETURNING id, code, invitee_email, created_at, expires_at, used_by, used_at, revoked`,
        [m.householdId, code, userId, inviteeEmail?.trim() || null, inviteExpiry()],
      );
      if (ins.rows.length) return mapInvite(ins.rows[0]);
    }
    throw new HouseholdError(500, 'Could not generate an invite code. Try again.');
  });
}

export async function listInvites(userId) {
  const m = await requireOwner(userId);
  const r = await query(
    `SELECT i.id, i.code, i.invitee_email, i.created_at, i.expires_at, i.used_by, i.used_at,
            i.revoked, u.display_name AS used_by_name
     FROM household_invites i LEFT JOIN users u ON u.id = i.used_by
     WHERE i.household_id = $1
     ORDER BY i.created_at DESC LIMIT 50`,
    [m.householdId],
  );
  return r.rows.map((row) => mapInvite(row));
}

export async function revokeInvite(userId, inviteId) {
  const m = await requireOwner(userId);
  const r = await query(
    `UPDATE household_invites SET revoked = true
     WHERE id = $1 AND household_id = $2 AND used_by IS NULL
     RETURNING id`,
    [inviteId, m.householdId],
  );
  if (!r.rows.length) throw new HouseholdError(404, 'Invite not found or already used.');
}

export async function joinHousehold(userId, rawCode) {
  const code = normalizeInviteCode(rawCode);
  if (!code) throw new HouseholdError(404, 'Invite code not found. Check the code and try again.');
  try {
    await withTx(async (db) => {
      if (await getMembership(userId, db)) {
        throw new HouseholdError(409, 'You are already in a household. Leave it before joining another.');
      }
      const inv = await db.query(
        `SELECT id, household_id, expires_at, used_by, used_at, revoked
         FROM household_invites WHERE code = $1 FOR UPDATE`,
        [code],
      );
      assertInviteRedeemable(inv.rows[0]);
      const invite = inv.rows[0];
      await db.query('SELECT id FROM households WHERE id = $1 FOR UPDATE', [invite.household_id]);
      const count = await db.query(
        'SELECT COUNT(*)::int AS n FROM household_members WHERE household_id = $1',
        [invite.household_id],
      );
      assertCanAddMember(count.rows[0].n);
      await db.query(
        `INSERT INTO household_members (household_id, user_id, role) VALUES ($1, $2, 'member')`,
        [invite.household_id, userId],
      );
      await db.query('UPDATE household_invites SET used_by = $2, used_at = now() WHERE id = $1', [
        invite.id,
        userId,
      ]);
    });
  } catch (err) {
    if (err.code === '23505') throw new HouseholdError(409, 'You are already in a household.');
    throw err;
  }
}

export async function leaveHousehold(userId) {
  const m = await requireMembership(userId);
  if (m.role === 'owner') {
    throw new HouseholdError(
      409,
      'The owner cannot leave. Transfer ownership to another member, or remove everyone and delete the household.',
    );
  }
  await withTx(async (db) => {
    await db.query('DELETE FROM household_members WHERE household_id = $1 AND user_id = $2', [
      m.householdId,
      userId,
    ]);
    await clearUserSharing(db, userId);
  });
}

export async function removeMember(ownerId, targetUserId) {
  const m = await requireOwner(ownerId);
  if (targetUserId === ownerId) {
    throw new HouseholdError(400, 'You cannot remove yourself. Delete the household instead.');
  }
  await withTx(async (db) => {
    const r = await db.query(
      'DELETE FROM household_members WHERE household_id = $1 AND user_id = $2 RETURNING user_id',
      [m.householdId, targetUserId],
    );
    if (!r.rows.length) throw new HouseholdError(404, 'That person is not a member of your household.');
    await clearUserSharing(db, targetUserId);
  });
}

export async function transferOwnership(ownerId, targetUserId) {
  const m = await requireOwner(ownerId);
  if (targetUserId === ownerId) throw new HouseholdError(400, 'You already own this household.');
  await withTx(async (db) => {
    const t = await db.query(
      'SELECT 1 FROM household_members WHERE household_id = $1 AND user_id = $2',
      [m.householdId, targetUserId],
    );
    if (!t.rows.length) throw new HouseholdError(404, 'That person is not a member of your household.');
    await db.query('UPDATE households SET owner_user_id = $2 WHERE id = $1', [m.householdId, targetUserId]);
    await db.query(
      `UPDATE household_members SET role = CASE WHEN user_id = $2 THEN 'owner' ELSE 'member' END
       WHERE household_id = $1`,
      [m.householdId, targetUserId],
    );
  });
}

export async function deleteHousehold(ownerId) {
  const m = await requireOwner(ownerId);
  await withTx(async (db) => {
    await db.query('SELECT id FROM households WHERE id = $1 FOR UPDATE', [m.householdId]);
    const others = await db.query(
      'SELECT COUNT(*)::int AS n FROM household_members WHERE household_id = $1 AND user_id <> $2',
      [m.householdId, ownerId],
    );
    if (others.rows[0].n > 0) {
      throw new HouseholdError(409, 'Remove the other members (or transfer ownership) before deleting the household.');
    }
    await clearUserSharing(db, ownerId);
    await db.query('DELETE FROM households WHERE id = $1', [m.householdId]);
  });
}
