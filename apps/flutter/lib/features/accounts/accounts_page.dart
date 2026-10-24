import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/widgets/page_header.dart';

class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key});

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  List<dynamic> _items = [];
  Map<String, dynamic>? _household;
  final Set<String> _sharingBusy = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final api = context.read<ApiClient>();
      _items = await api.getList('/accounts');
      try {
        _household = (await api.get('/household'))['household'] as Map<String, dynamic>?;
      } catch (_) {
        _household = null;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setShared(Map<String, dynamic> account, bool share) async {
    final id = account['id'] as String;
    setState(() => _sharingBusy.add(id));
    try {
      final updated = await context.read<ApiClient>().patch('/accounts/$id', {'shareWithHousehold': share});
      if (!mounted) return;
      setState(() {
        final i = _items.indexWhere((a) => a['id'] == id);
        if (i >= 0) _items[i] = updated;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            share
                ? '"${account['name']}" is now shared with your household.'
                : '"${account['name']}" is private again - household members can no longer see it.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: Theme.of(context).colorScheme.error),
        );
        _load();
      }
    } finally {
      if (mounted) setState(() => _sharingBusy.remove(id));
    }
  }

  Future<void> _setDefaultPersonal(Map<String, dynamic> account, bool v) async {
    final id = account['id'] as String;
    try {
      final updated = await context.read<ApiClient>().patch('/accounts/$id', {'defaultPersonal': v});
      if (!mounted) return;
      setState(() {
        final i = _items.indexWhere((a) => a['id'] == id);
        if (i >= 0) _items[i] = updated;
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _linkJoint(Map<String, dynamic> account) async {
    final api = context.read<ApiClient>();
    final messenger = ScaffoldMessenger.of(context);
    final id = account['id'] as String;
    try {
      if (account['jointGroupId'] != null) {
        await api.delete('/accounts/$id/link-joint');
        messenger.showSnackBar(SnackBar(content: Text('"${account['name']}" is no longer a joint account.')));
      } else {
        final candidates = await api.getList('/accounts/joint-candidates');
        if (!mounted) return;
        if (candidates.isEmpty) {
          messenger.showSnackBar(const SnackBar(
            content: Text('No household member has shared an account yet. Ask your partner to share their copy of the account first.'),
          ));
          return;
        }
        final picked = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: const Text('Which account is the same joint account?'),
            children: [
              for (final c in candidates.cast<Map<String, dynamic>>())
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, c),
                  child: Text('${c['memberName']} - ${c['name']}${c['institution'] != null ? ' (${c['institution']})' : ''}'),
                ),
            ],
          ),
        );
        if (picked == null) return;
        await api.post('/accounts/$id/link-joint', {'withAccountId': picked['id']});
        messenger.showSnackBar(const SnackBar(
          content: Text('Linked. Household views now count this joint account once.'),
        ));
      }
      _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _add() async {
    final ok = await showDialog<bool>(context: context, builder: (_) => const _AddAccountDialog());
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final crossAxisCount = tier == LayoutTier.expanded ? 3 : (tier == LayoutTier.medium ? 2 : 1);

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Accounts',
            subtitle: 'Bank accounts and wallets you import statements into.',
            actions: [
              FilledButton.icon(
                onPressed: _add,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Create bank or wallet account'),
              ),
            ],
          ),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading)
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                mainAxisExtent: tier == LayoutTier.compact ? 300 : 280,
              ),
              itemCount: _items.length,
              itemBuilder: (context, i) {
                final a = _items[i] as Map<String, dynamic>;
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(a['name'] as String, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Text('${a['kind']} · ${a['purpose']}', style: Theme.of(context).textTheme.bodySmall),
                        if (a['institution'] != null)
                          Text('${a['institution']}', style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(height: 4),
                        const Divider(height: 16),
                        _ShareToggle(
                          account: a,
                          hasHousehold: _household != null,
                          householdName: _household?['name'] as String?,
                          busy: _sharingBusy.contains(a['id']),
                          onChanged: (v) => _setShared(a, v),
                          onOpenHousehold: () => context.go('/household'),
                        ),
                        _PersonalAndJointRow(
                          account: a,
                          canLink: _household != null && a['shareWithHousehold'] == true,
                          onPersonal: (v) => _setDefaultPersonal(a, v),
                          onLink: () => _linkJoint(a),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// Per-account consent switch for household sharing.
class _ShareToggle extends StatelessWidget {
  const _ShareToggle({
    required this.account,
    required this.hasHousehold,
    required this.householdName,
    required this.busy,
    required this.onChanged,
    required this.onOpenHousehold,
  });

  final Map<String, dynamic> account;
  final bool hasHousehold;
  final String? householdName;
  final bool busy;
  final ValueChanged<bool> onChanged;
  final VoidCallback onOpenHousehold;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final shared = account['shareWithHousehold'] == true && account['householdId'] != null;
    final String status;
    if (!hasHousehold) {
      status = 'Create or join a household to share accounts.';
    } else if (shared) {
      status = 'Shared: members of ${householdName ?? 'your household'} can see this account\'s transactions, balances and holdings.';
    } else {
      status = 'Private: only you can see this account.';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Share this account with my household',
                style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Switch(
              value: shared,
              onChanged: hasHousehold && !busy ? onChanged : null,
            ),
          ],
        ),
        Row(
          children: [
            Icon(
              shared ? Icons.group_outlined : Icons.lock_outline,
              size: 14,
              color: shared ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                status,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: shared ? scheme.primary : scheme.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ),
          ],
        ),
        if (!hasHousehold)
          SizedBox(
            height: 28,
            child: TextButton(
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: onOpenHousehold,
              child: const Text('Set up a household'),
            ),
          ),
      ],
    );
  }
}

class _PersonalAndJointRow extends StatelessWidget {
  const _PersonalAndJointRow({
    required this.account,
    required this.canLink,
    required this.onPersonal,
    required this.onLink,
  });

  final Map<String, dynamic> account;
  final bool canLink;
  final ValueChanged<bool> onPersonal;
  final VoidCallback onLink;

  @override
  Widget build(BuildContext context) {
    final joint = account['jointGroupId'] != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: Text('Treat all transactions as personal')),
            Switch(value: account['defaultPersonal'] == true, onChanged: onPersonal),
          ],
        ),
        if (canLink || joint)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 28)),
              onPressed: onLink,
              icon: Icon(joint ? Icons.link_off : Icons.link, size: 16),
              label: Text(joint ? 'Joint account - unlink' : 'Link as joint account with a partner'),
            ),
          ),
      ],
    );
  }
}

class _AddAccountDialog extends StatefulWidget {
  const _AddAccountDialog();

  @override
  State<_AddAccountDialog> createState() => _AddAccountDialogState();
}

class _AddAccountDialogState extends State<_AddAccountDialog> {
  final _name = TextEditingController();
  String _kind = 'savings';
  String _purpose = 'expense';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return;
    try {
      await context.read<ApiClient>().post('/accounts', {
        'name': _name.text.trim(),
        'kind': _kind,
        'purpose': _purpose,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: Theme.of(context).colorScheme.error),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New account'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Type'),
            items: const [
              DropdownMenuItem(value: 'savings', child: Text('Savings')),
              DropdownMenuItem(value: 'current', child: Text('Current')),
              DropdownMenuItem(value: 'credit', child: Text('Credit card')),
              DropdownMenuItem(value: 'upi', child: Text('UPI')),
              DropdownMenuItem(value: 'cash', child: Text('Cash')),
              DropdownMenuItem(value: 'mf', child: Text('Mutual funds')),
              DropdownMenuItem(value: 'demat', child: Text('Demat')),
              DropdownMenuItem(value: 'fd', child: Text('Fixed deposit')),
              DropdownMenuItem(value: 'loan', child: Text('Loan')),
            ],
            onChanged: (v) => setState(() => _kind = v!),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _purpose,
            decoration: const InputDecoration(labelText: 'Purpose'),
            items: const [
              DropdownMenuItem(value: 'expense', child: Text('Day-to-day / expense')),
              DropdownMenuItem(value: 'investment', child: Text('Investment')),
              DropdownMenuItem(value: 'liability', child: Text('Liability')),
            ],
            onChanged: (v) => setState(() => _purpose = v!),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
