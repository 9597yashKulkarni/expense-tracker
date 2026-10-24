import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';

const _spentColor = Color(0xFFEA580C);
const _receivedColor = Color(0xFF16A34A);

/// "All accounts" / one account chooser that filters the whole overview.
class AccountSelector extends StatelessWidget {
  const AccountSelector({super.key, required this.accounts, required this.selectedId, required this.onChanged});

  final List<dynamic> accounts;
  final String? selectedId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (accounts.length < 2 && selectedId == null) return const SizedBox.shrink();
    final known = accounts.any((a) => (a as Map)['accountId'] == selectedId);
    return Padding(
      padding: const EdgeInsets.only(bottom: kSpaceTight),
      child: Row(
        children: [
          const Icon(Icons.account_balance_outlined, size: 18),
          const SizedBox(width: 8),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: DropdownButtonFormField<String?>(
                isExpanded: true,
                initialValue: known ? selectedId : null,
                decoration: const InputDecoration(labelText: 'Show figures for', isDense: true),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('All accounts')),
                  for (final a in accounts)
                    DropdownMenuItem<String?>(
                      value: (a as Map)['accountId'] as String,
                      child: Text(_label(a), overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: onChanged,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _label(Map a) {
  final bank = a['bank'] as String?;
  final name = a['name'] as String? ?? '';
  return bank != null && bank.isNotEmpty && !name.toLowerCase().contains(bank.toLowerCase()) ? '$name · $bank' : name;
}

class ByBankCard extends StatelessWidget {
  const ByBankCard({super.key, required this.accounts, required this.period, required this.selectedId, required this.onSelect});

  final List<dynamic> accounts;
  final Period period;
  final String? selectedId;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    var maxValue = 1.0;
    for (final a in accounts) {
      final m = a as Map;
      for (final v in [(m['expense'] as num).toDouble(), (m['income'] as num).toDouble()]) {
        if (v > maxValue) maxValue = v;
      }
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.account_balance, color: scheme.primary, size: 22),
              const SizedBox(width: 10),
              Text('By bank · ${period.label}', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 6),
            Text(
              'Spent and received per account, excluding transfers between your own accounts. Tap a bank to filter the overview.',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
            ),
            const SizedBox(height: kSpaceTight),
            if (accounts.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('No account activity in ${period.label}.', style: text.bodySmall),
              ),
            for (final a in accounts) ...[
              _ByBankRow(
                account: a as Map<String, dynamic>,
                maxValue: maxValue,
                selected: a['accountId'] == selectedId,
                onTap: () => onSelect(a['accountId'] == selectedId ? null : a['accountId'] as String),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ByBankRow extends StatelessWidget {
  const _ByBankRow({required this.account, required this.maxValue, required this.selected, required this.onTap});

  final Map<String, dynamic> account;
  final double maxValue;
  final bool selected;
  final VoidCallback onTap;

  Widget _bar(BuildContext context, double v, Color c) => Row(children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: maxValue == 0 ? 0 : v / maxValue,
              minHeight: 6,
              color: c,
              backgroundColor: c.withValues(alpha: 0.1),
            ),
          ),
        ),
        SizedBox(
          width: 92,
          child: Text(formatInr(v), textAlign: TextAlign.right, style: Theme.of(context).textTheme.bodySmall),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = account['txnCount'] as int? ?? 0;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: selected ? scheme.primaryContainer.withValues(alpha: 0.35) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Text(
                  _label(account),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('$count txn${count == 1 ? '' : 's'}', style: Theme.of(context).textTheme.labelSmall),
            ]),
            const SizedBox(height: 6),
            _bar(context, (account['income'] as num).toDouble(), _receivedColor),
            const SizedBox(height: 3),
            _bar(context, (account['expense'] as num).toDouble(), _spentColor),
          ],
        ),
      ),
    );
  }
}

class BankBalancesCard extends StatelessWidget {
  const BankBalancesCard({super.key, required this.balances, required this.onChanged});

  final Map<String, dynamic> balances;
  final VoidCallback onChanged;

  static const staleAfterDays = 30;

  static bool isStale(String? asOf) {
    final d = asOf == null ? null : DateTime.tryParse(asOf);
    return d != null && DateTime.now().difference(d).inDays > staleAfterDays;
  }

  Future<void> _addBalance(BuildContext context, Map<String, dynamic> account) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _AddBalanceDialog(account: account));
    if (saved == true) onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final accounts = ((balances['accounts'] as List?) ?? []).cast<Map<String, dynamic>>();
    final total = (balances['total'] as num?) ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.savings_outlined, color: scheme.primary, size: 22),
              const SizedBox(width: 10),
              Expanded(child: Text('Bank balances', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
              Text(formatInr(total), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            ]),
            const SizedBox(height: 6),
            Text(
              'Latest closing balance read from each imported statement, or the figure you add yourself.',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
            ),
            const SizedBox(height: kSpaceTight),
            if (accounts.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text('Add a bank account and import a statement to see balances.', style: text.bodySmall),
              ),
            for (final a in accounts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_label(a), style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 2),
                          if (a['balance'] == null)
                            Text('No balance recorded yet', style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
                          else
                            Text(
                              'as of ${a['asOf']} · ${a['source'] == 'import' ? 'from statement' : 'entered manually'}',
                              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          if (isStale(a['asOf'] as String?))
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(Icons.schedule, size: 14, color: Colors.orange.shade800),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    'Older than $staleAfterDays days - import a newer statement or add a balance',
                                    style: text.labelSmall?.copyWith(color: Colors.orange.shade900),
                                  ),
                                ),
                              ]),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          a['balance'] == null ? '—' : formatInr(a['balance']),
                          style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () => _addBalance(context, a),
                          icon: const Icon(Icons.add, size: 16),
                          label: const Text('Add balance'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AddBalanceDialog extends StatefulWidget {
  const _AddBalanceDialog({required this.account});

  final Map<String, dynamic> account;

  @override
  State<_AddBalanceDialog> createState() => _AddBalanceDialogState();
}

class _AddBalanceDialogState extends State<_AddBalanceDialog> {
  final _amount = TextEditingController();
  DateTime _date = DateTime.now();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  String get _iso => '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}';

  Future<void> _pick() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
      helpText: 'Balance as of which date?',
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    final v = double.tryParse(_amount.text.replaceAll(',', '').trim());
    if (v == null) {
      setState(() => _error = 'Enter the balance as a number (negative for overdrawn).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<ApiClient>().post('/accounts/${widget.account['accountId']}/balances', {'asOf': _iso, 'balance': v});
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _busy = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Record balance · ${_label(widget.account)}'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _amount,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Balance (INR)'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _pick,
              icon: const Icon(Icons.event, size: 18),
              label: Text('As of $_iso (tap to change)'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save this balance')),
      ],
    );
  }
}
