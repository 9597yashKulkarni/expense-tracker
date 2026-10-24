import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_date.dart';
import '../../core/utils/format_inr.dart';

/// Lets the user link a transfer row to its opposite row in their own or a shared household account.
/// Returns true when something changed.
Future<bool> showLinkCandidatesDialog(BuildContext context, Map<String, dynamic> txn) async {
  final r = await showDialog<bool>(context: context, builder: (_) => _LinkCandidatesDialog(txn: txn));
  return r == true;
}

class _LinkCandidatesDialog extends StatefulWidget {
  const _LinkCandidatesDialog({required this.txn});
  final Map<String, dynamic> txn;

  @override
  State<_LinkCandidatesDialog> createState() => _LinkCandidatesDialogState();
}

class _LinkCandidatesDialogState extends State<_LinkCandidatesDialog> {
  List<dynamic> _items = [];
  bool _loading = true;
  String? _busyId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await context.read<ApiClient>().getList('/transactions/${widget.txn['id']}/link-candidates');
      if (mounted) setState(() => _items = r);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _link(Map c) async {
    setState(() => _busyId = c['id'] as String);
    try {
      await context.read<ApiClient>().post('/transfers/pair', {'txnIdA': widget.txn['id'], 'txnIdB': c['id']});
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyId = null;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final t = widget.txn;
    final credit = t['direction'] == 'credit';
    return AlertDialog(
      title: Text(credit ? 'Link this money received to its sender' : 'Link this payment to where it landed'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${formatInr(t['amount'])} ${credit ? 'in' : 'out'} on ${formatDmy(t['bookedAt'])} · ${formatPayeeLabel(t['payee'], maxLen: 40)}',
                style: text.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                'Showing ${credit ? 'debits' : 'credits'} of the same amount within 7 days in your accounts and in accounts your household shares. Linked rows are left out of income and spending.',
                style: text.bodySmall,
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              if (_loading)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
              else if (_items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Text(
                    'No matching transaction found yet. If the other account has not been imported, it stays an unlinked transfer and still does not count as income or spending. Import it later and it links automatically.',
                  ),
                ),
              for (final c in _items.cast<Map>()) ...[
                const Divider(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${c['accountName']}${c['mine'] == false && c['ownerName'] != null ? " (${c['ownerName']})" : ''}',
                            style: text.titleSmall,
                          ),
                          Text(
                            '${formatDmy(c['bookedAt'])} · ${formatInr(c['amount'])} · ${formatPayeeLabel(c['payee'], maxLen: 36)}'
                            ' · ${c['days'] == 0 ? 'same day' : '${c['days']} day${c['days'] == 1 ? '' : 's'} apart'}',
                            style: text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: _busyId != null ? null : () => _link(c),
                      child: Text(_busyId == c['id'] ? 'Linking…' : 'Link these two'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Close'))],
    );
  }
}
