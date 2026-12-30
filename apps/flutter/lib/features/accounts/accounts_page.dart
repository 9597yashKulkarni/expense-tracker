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

  Widget _accountCard(Map<String, dynamic> a) {
    final textTheme = Theme.of(context).textTheme;
    final details = [
      '${a['kind']}',
      if (a['institution'] != null) '${a['institution']}',
    ].join(' · ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              a['name'] as String,
              style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(details, style: textTheme.bodySmall),
            if (_household != null) ...[
              const Divider(height: 24),
              _ShareToggle(
                account: a,
                busy: _sharingBusy.contains(a['id']),
                onChanged: (v) => _setShared(a, v),
              ),
            ],
            const SizedBox(height: 8),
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
          if (!_loading && _household == null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Card(
                child: ListTile(
                  leading: const Icon(Icons.group_outlined),
                  title: const Text('Share accounts with family or flatmates'),
                  subtitle: const Text('Create a household to share accounts with members.'),
                  trailing: FilledButton.tonal(
                    onPressed: () => context.go('/household'),
                    child: const Text('Set up'),
                  ),
                ),
              ),
            ),
          if (!_loading)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const gap = 12.0;
                  final width = (constraints.maxWidth - gap * (crossAxisCount - 1)) / crossAxisCount;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final item in _items)
                        SizedBox(width: width, child: _accountCard(item as Map<String, dynamic>)),
                    ],
                  );
                },
              ),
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
    required this.busy,
    required this.onChanged,
  });

  final Map<String, dynamic> account;
  final bool busy;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final shared = account['shareWithHousehold'] == true && account['householdId'] != null;
    final status = shared ? 'Visible to household members' : 'Only you';
    return Row(
      children: [
        Icon(
          shared ? Icons.group_outlined : Icons.lock_outline,
          size: 16,
          color: shared ? scheme.primary : scheme.onSurfaceVariant,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Share with household',
                style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(status, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
        ),
        Switch(
          value: shared,
          onChanged: busy ? null : onChanged,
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
            const Expanded(child: Text('Keep all transactions private')),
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
