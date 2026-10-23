import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';

class NetWorthPage extends StatefulWidget {
  const NetWorthPage({super.key});

  @override
  State<NetWorthPage> createState() => _NetWorthPageState();
}

class _NetWorthPageState extends State<NetWorthPage> {
  List<dynamic> _holdings = [];
  List<dynamic> _accounts = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = context.read<ApiClient>();
    final results = await Future.wait([api.getList('/holdings'), api.getList('/accounts')]);
    setState(() {
      _holdings = results[0];
      _accounts = results[1].where((a) => a['purpose'] == 'investment').toList();
      _loading = false;
    });
  }

  Future<void> _addHolding() async {
    if (_accounts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Create an investment account first (e.g. MF, Demat).')),
      );
      return;
    }
    final ok = await showDialog<bool>(context: context, builder: (_) => _AddHoldingDialog(accounts: _accounts));
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final total = _holdings.fold<double>(0, (sum, h) {
      final m = h as Map<String, dynamic>;
      return sum + ((m['valueInr'] as num?)?.toDouble() ?? 0);
    });

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tier != LayoutTier.compact)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Net worth', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                      Text(
                        'Manual holdings for now — CAS upload coming later.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                _SummaryCard(total: total),
              ],
            )
          else ...[
            Text('Net worth', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            _SummaryCard(total: total),
          ],
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(onPressed: _addHolding, icon: const Icon(Icons.add), label: const Text('Add holding')),
          ),
          const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _holdings.isEmpty)
            const Card(child: Padding(padding: EdgeInsets.all(24), child: Text('No holdings yet.'))),
          if (!_loading && _holdings.isNotEmpty)
            Card(
              child: tier == LayoutTier.compact
                  ? Column(
                      children: [
                        for (final h in _holdings) _HoldingTile(holding: h),
                      ],
                    )
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        columns: const [
                          DataColumn(label: Text('Name')),
                          DataColumn(label: Text('Account')),
                          DataColumn(label: Text('Qty')),
                          DataColumn(label: Text('Value'), numeric: true),
                        ],
                        rows: [
                          for (final h in _holdings)
                            () {
                              final m = h as Map<String, dynamic>;
                              return DataRow(cells: [
                                DataCell(Text('${m['name']}')),
                                DataCell(Text('${m['accountName']}')),
                                DataCell(Text('${m['quantity']}')),
                                DataCell(Text(formatInr(m['valueInr'] ?? 0))),
                              ]);
                            }(),
                        ],
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.total});

  final double total;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Investments (manual)', style: Theme.of(context).textTheme.labelLarge),
            Text(formatInr(total), style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }
}

class _HoldingTile extends StatelessWidget {
  const _HoldingTile({required this.holding});

  final dynamic holding;

  @override
  Widget build(BuildContext context) {
    final m = holding as Map<String, dynamic>;
    return ListTile(
      title: Text('${m['name']}'),
      subtitle: Text('${m['accountName']}'),
      trailing: Text(formatInr(m['valueInr'] ?? 0), style: const TextStyle(fontWeight: FontWeight.w600)),
    );
  }
}

class _AddHoldingDialog extends StatefulWidget {
  const _AddHoldingDialog({required this.accounts});

  final List<dynamic> accounts;

  @override
  State<_AddHoldingDialog> createState() => _AddHoldingDialogState();
}

class _AddHoldingDialogState extends State<_AddHoldingDialog> {
  late String _accountId = widget.accounts.first['id'] as String;
  final _name = TextEditingController();
  final _qty = TextEditingController(text: '1');
  final _price = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _qty.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final q = double.tryParse(_qty.text) ?? 0;
    final p = double.tryParse(_price.text.replaceAll(',', ''));
    if (_name.text.trim().isEmpty) return;
    await context.read<ApiClient>().post('/holdings', {
      'accountId': _accountId,
      'name': _name.text.trim(),
      'quantity': q,
      if (p != null) 'unitPriceInr': p,
      'asOfDate': DateTime.now().toIso8601String().split('T').first,
    });
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add holding'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            value: _accountId,
            items: [
              for (final a in widget.accounts)
                DropdownMenuItem(value: a['id'] as String, child: Text(a['name'] as String)),
            ],
            onChanged: (v) => setState(() => _accountId = v!),
          ),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name / scheme')),
          TextField(controller: _qty, decoration: const InputDecoration(labelText: 'Quantity')),
          TextField(controller: _price, decoration: const InputDecoration(labelText: 'Price per unit (INR)')),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
