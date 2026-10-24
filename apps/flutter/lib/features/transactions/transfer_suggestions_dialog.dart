import 'package:flutter/material.dart';
import '../../core/utils/format_date.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';

/// Lists ambiguous / one-sided transfer candidates and lets the user pair them.
class TransferSuggestionsDialog extends StatefulWidget {
  const TransferSuggestionsDialog({super.key});

  @override
  State<TransferSuggestionsDialog> createState() => _TransferSuggestionsDialogState();
}

class _TransferSuggestionsDialogState extends State<TransferSuggestionsDialog> {
  List<dynamic> _pairs = [];
  List<dynamic> _singles = [];
  bool _loading = true;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await context.read<ApiClient>().get('/transfers/suggestions');
      setState(() {
        _pairs = (r['pairs'] as List?) ?? [];
        _singles = (r['singles'] as List?) ?? [];
        _error = null;
      });
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _run(Future<void> Function(ApiClient api) action) async {
    try {
      await action(context.read<ApiClient>());
      _changed = true;
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  String _line(Map t) =>
      '${formatDmy(t['bookedAt'])} · ${t['accountName'] ?? 'Account'}${t['mine'] == false && t['ownerName'] != null ? " (${t['ownerName']})" : ''} · ${formatPayeeLabel(t['payee'], maxLen: 40)}';

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Possible transfers between your accounts and shared household accounts'),
      content: SizedBox(
        width: 560,
        child: _loading
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Matching amounts that were not paired automatically (more than 2 days apart, or several equal candidates). Paired rows no longer count as spending or income.',
                      style: text.bodySmall,
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                      ),
                    if (_pairs.isEmpty && _singles.isEmpty)
                      const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Text('No suggestions right now.')),
                    for (final p in _pairs) ...[
                      const Divider(height: 20),
                      Text(formatInr((p['debit'] as Map)['amount']), style: text.titleSmall),
                      Text('Out: ${_line(p['debit'] as Map)}', style: text.bodySmall),
                      Text('In: ${_line(p['credit'] as Map)}', style: text.bodySmall),
                      Row(children: [
                        Expanded(child: Text(p['reason'] as String? ?? '', style: text.labelSmall)),
                        TextButton(
                          onPressed: () => _run((api) async {
                            await api.post('/transfers/pair', {
                              'txnIdA': (p['debit'] as Map)['id'],
                              'txnIdB': (p['credit'] as Map)['id'],
                            });
                          }),
                          child: const Text('Pair these two as a transfer'),
                        ),
                      ]),
                    ],
                    for (final s in _singles) ...[
                      const Divider(height: 20),
                      Text(formatInr((s['transaction'] as Map)['amount']), style: text.titleSmall),
                      Text(_line(s['transaction'] as Map), style: text.bodySmall),
                      Row(children: [
                        Expanded(child: Text(s['reason'] as String? ?? '', style: text.labelSmall)),
                        TextButton(
                          onPressed: () => _run((api) async {
                            await api.patch('/transactions/${(s['transaction'] as Map)['id']}/transfer', {'isTransfer': true});
                          }),
                          child: const Text('Mark as transfer'),
                        ),
                      ]),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        if (_pairs.isNotEmpty)
          TextButton(
            onPressed: () => _run((api) async {
              await api.post('/transfers/accept-suggestions', {});
            }),
            child: const Text('Pair all unambiguous suggestions'),
          ),
        FilledButton(onPressed: () => Navigator.pop(context, _changed), child: const Text('Done')),
      ],
    );
  }
}
