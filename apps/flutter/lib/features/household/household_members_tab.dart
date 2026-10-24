import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import 'household_widgets.dart';

/// Members list, owner invite management and leave / delete actions.
class HouseholdMembersTab extends StatefulWidget {
  const HouseholdMembersTab({super.key, required this.household, required this.onChanged});

  final Map<String, dynamic> household;

  /// Called after anything that changes membership so the page can reload.
  final VoidCallback onChanged;

  @override
  State<HouseholdMembersTab> createState() => _HouseholdMembersTabState();
}

class _HouseholdMembersTabState extends State<HouseholdMembersTab> {
  List<dynamic> _invites = [];
  bool _loadingInvites = false;
  bool _busy = false;
  final _email = TextEditingController();

  bool get _isOwner => widget.household['role'] == 'owner';
  List<dynamic> get _members => (widget.household['members'] as List?) ?? [];
  int get _memberCount => (widget.household['memberCount'] as num?)?.toInt() ?? _members.length;
  int get _maxMembers => (widget.household['maxMembers'] as num?)?.toInt() ?? 6;

  @override
  void initState() {
    super.initState();
    if (_isOwner) _loadInvites();
  }

  @override
  void didUpdateWidget(covariant HouseholdMembersTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isOwner && oldWidget.household['memberCount'] != widget.household['memberCount']) {
      _loadInvites();
    }
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _loadInvites() async {
    setState(() => _loadingInvites = true);
    try {
      final list = await context.read<ApiClient>().getList('/household/invites');
      if (mounted) setState(() => _invites = list);
    } catch (e) {
      if (mounted) showHouseholdSnack(context, e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _loadingInvites = false);
    }
  }

  Future<void> _run(Future<void> Function(ApiClient api) action, {String? success}) async {
    setState(() => _busy = true);
    try {
      await action(context.read<ApiClient>());
      if (mounted && success != null) showHouseholdSnack(context, success);
    } catch (e) {
      if (mounted) showHouseholdSnack(context, e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createInvite() async {
    final email = _email.text.trim();
    await _run((api) async {
      await api.post('/household/invites', {if (email.isNotEmpty) 'inviteeEmail': email});
      _email.clear();
      await _loadInvites();
    }, success: 'Invite code created. Share it with the person you are inviting.');
  }

  Future<void> _revoke(Map<String, dynamic> invite) async {
    await _run((api) async {
      await api.delete('/household/invites/${invite['id']}');
      await _loadInvites();
    }, success: 'Invite ${invite['code']} can no longer be used.');
  }

  Future<void> _copy(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) showHouseholdSnack(context, 'Invite code $code copied to the clipboard.');
  }

  Future<void> _remove(Map<String, dynamic> member) async {
    final name = member['displayName'];
    final ok = await confirmHouseholdAction(
      context,
      title: 'Remove $name from the household?',
      message: '$name will lose access to the household views and all of their accounts stop being shared. Their own data is not deleted.',
      confirmLabel: 'Remove $name',
    );
    if (!ok) return;
    await _run((api) async {
      await api.delete('/household/members/${member['userId']}');
      widget.onChanged();
    }, success: '$name was removed.');
  }

  Future<void> _makeOwner(Map<String, dynamic> member) async {
    final name = member['displayName'];
    final ok = await confirmHouseholdAction(
      context,
      title: 'Make $name the owner?',
      message: 'You will become a regular member. Only the owner can invite people, remove members and set household budgets.',
      confirmLabel: 'Make $name the owner',
      destructive: false,
    );
    if (!ok) return;
    await _run((api) async {
      await api.post('/household/owner', {'userId': member['userId']});
      widget.onChanged();
    }, success: '$name is now the owner.');
  }

  Future<void> _leave() async {
    final ok = await confirmHouseholdAction(
      context,
      title: 'Leave this household?',
      message: 'All of your accounts immediately stop being shared and you lose access to the household views.',
      confirmLabel: 'Leave household',
    );
    if (!ok) return;
    await _run((api) async {
      await api.post('/household/leave', {});
      widget.onChanged();
    }, success: 'You left the household.');
  }

  Future<void> _delete() async {
    final ok = await confirmHouseholdAction(
      context,
      title: 'Delete "${widget.household['name']}"?',
      message: 'The household, its invites and household budgets are deleted. Your accounts and transactions are not affected.',
      confirmLabel: 'Delete household',
    );
    if (!ok) return;
    await _run((api) async {
      await api.delete('/household');
      widget.onChanged();
    }, success: 'Household deleted.');
  }

  @override
  Widget build(BuildContext context) {
    final compact = layoutTierOf(context) == LayoutTier.compact;
    final panels = <Widget>[
      _membersPanel(context),
      if (_isOwner) _invitesPanel(context),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResponsiveSplit(compact: compact, flex: const [3, 2], children: panels),
        const SizedBox(height: kSpaceBlock),
        _leavePanel(context),
      ],
    );
  }

  Widget _membersPanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return HouseholdPanel(
      icon: Icons.groups_outlined,
      title: 'Members ($_memberCount of $_maxMembers)',
      subtitle: 'Shared accounts is the number of accounts each person has chosen to share - never their balances or other accounts.',
      child: Column(
        children: [
          for (var i = 0; i < _members.length; i++) ...[
            if (i > 0) const Divider(height: 20),
            _memberRow(context, _members[i] as Map<String, dynamic>, scheme, textTheme),
          ],
        ],
      ),
    );
  }

  Widget _memberRow(BuildContext context, Map<String, dynamic> m, ColorScheme scheme, TextTheme textTheme) {
    final shared = (m['sharedAccountCount'] as num?)?.toInt() ?? 0;
    final isYou = m['isYou'] == true;
    final owner = m['role'] == 'owner';
    return Row(
      children: [
        MemberAvatar(name: m['displayName'] as String?, radius: 20),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    isYou ? '${m['displayName']} (you)' : '${m['displayName']}',
                    style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  RoleChip(role: '${m['role']}'),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                shared == 0
                    ? 'No shared accounts yet'
                    : '$shared shared account${shared == 1 ? '' : 's'}',
                style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (_isOwner && !owner)
          PopupMenuButton<String>(
            tooltip: 'Manage ${m['displayName']}',
            enabled: !_busy,
            onSelected: (v) => v == 'remove' ? _remove(m) : _makeOwner(m),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'owner', child: Text('Make ${m['displayName']} the owner')),
              PopupMenuItem(
                value: 'remove',
                child: Text('Remove ${m['displayName']} from the household', style: TextStyle(color: scheme.error)),
              ),
            ],
          ),
      ],
    );
  }

  Widget _invitesPanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final active = _invites.where((i) => i['status'] == 'active').toList();
    final past = _invites.where((i) => i['status'] != 'active').take(5).toList();
    final full = _memberCount >= _maxMembers;
    return HouseholdPanel(
      icon: Icons.mail_outline,
      title: 'Invite someone',
      subtitle: 'Each code works once, for one person, and expires after 7 days.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Their email (optional, just a reminder for you)',
              isDense: true,
            ),
          ),
          const SizedBox(height: kSpaceTight),
          FilledButton.icon(
            onPressed: _busy || full ? null : _createInvite,
            icon: const Icon(Icons.add_link, size: 18),
            label: const Text('Generate a new invite code'),
          ),
          if (full)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'The household is full ($_maxMembers members). Remove someone to invite another person.',
                style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          const SizedBox(height: kSpaceBlock),
          Text('Active invites', style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (_loadingInvites && _invites.isEmpty) const LinearProgressIndicator(),
          if (!_loadingInvites && active.isEmpty)
            Text(
              'No active invite codes.',
              style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          for (final i in active) _InviteTile(
            invite: i as Map<String, dynamic>,
            busy: _busy,
            onCopy: () => _copy('${i['code']}'),
            onRevoke: () => _revoke(i),
          ),
          if (past.isNotEmpty) ...[
            const SizedBox(height: kSpaceTight),
            Text('Earlier invites', style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            for (final i in past) _PastInviteLine(invite: i as Map<String, dynamic>),
          ],
        ],
      ),
    );
  }

  Widget _leavePanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final alone = _memberCount <= 1;
    return HouseholdPanel(
      icon: Icons.exit_to_app,
      iconColor: scheme.error,
      title: _isOwner ? 'Delete this household' : 'Leave this household',
      subtitle: _isOwner
          ? 'Deleting removes the household, its invites and household budgets. Your accounts and transactions stay yours.'
          : 'Leaving immediately stops sharing all of your accounts. You can join again later with a new invite.',
      child: Align(
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_isOwner)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                onPressed: _busy || !alone ? null : _delete,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Delete household'),
              )
            else
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                onPressed: _busy ? null : _leave,
                icon: const Icon(Icons.logout, size: 18),
                label: const Text('Leave household'),
              ),
            if (_isOwner && !alone)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Owners cannot leave while others are still in the household. Remove the other members or make one of them the owner first.',
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _InviteTile extends StatelessWidget {
  const _InviteTile({required this.invite, required this.busy, required this.onCopy, required this.onRevoke});

  final Map<String, dynamic> invite;
  final bool busy;
  final VoidCallback onCopy;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final expires = DateTime.tryParse('${invite['expiresAt']}')?.toLocal();
    final days = expires?.difference(DateTime.now()).inDays;
    final email = invite['inviteeEmail'] as String?;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  '${invite['code']}',
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (email != null) 'For $email',
                    if (days != null) (days >= 1 ? 'expires in $days day${days == 1 ? '' : 's'}' : 'expires today'),
                  ].join(' · '),
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Copy invite code ${invite['code']}',
            onPressed: onCopy,
            icon: const Icon(Icons.copy_outlined, size: 20),
          ),
          IconButton(
            tooltip: 'Revoke invite code ${invite['code']}',
            onPressed: busy ? null : onRevoke,
            icon: Icon(Icons.block, size: 20, color: scheme.error),
          ),
        ],
      ),
    );
  }
}

class _PastInviteLine extends StatelessWidget {
  const _PastInviteLine({required this.invite});

  final Map<String, dynamic> invite;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = '${invite['status']}';
    final label = switch (status) {
      'used' => 'joined: ${invite['usedByName'] ?? 'a member'}',
      'revoked' => 'revoked',
      _ => 'expired',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Text(
        '${invite['code']} · $label',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }
}
