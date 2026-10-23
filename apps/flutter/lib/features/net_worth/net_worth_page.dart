import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/page_header.dart';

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
    final results = await Future.wait([
      api.getList('/holdings'),
      api.getList('/accounts'),
    ]);
    setState(() {
      _holdings = results[0];
      _accounts = results[1]
          .where((a) => a['purpose'] == 'investment')
          .toList();
      _loading = false;
    });
  }

  Future<void> _addHolding() async {
    if (_accounts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Create an investment account first (e.g. MF, Demat).'),
        ),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _AddHoldingDialog(accounts: _accounts),
    );
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final total = _holdings.fold<double>(0, (sum, h) {
      final m = h as Map<String, dynamic>;
      return sum + ((m['valueInr'] as num?)?.toDouble() ?? 0);
    });

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Net worth',
            subtitle:
                'Investments you track by hand. Statement upload for mutual funds is planned.',
            actions: [
              FilledButton.icon(
                onPressed: _addHolding,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add an investment holding'),
              ),
            ],
          ),
          _SummaryCard(total: total),
          const SizedBox(height: kSpaceSection),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _holdings.isEmpty)
            const EmptyState(
              icon: Icons.diamond_outlined,
              title: 'No holdings yet',
              message:
                  'Add a mutual fund, stock or deposit to see your investments here.',
            ),
          if (!_loading && _holdings.isNotEmpty)
            Expanded(
              child: Card(
                clipBehavior: Clip.antiAlias,
                child: ListView.separated(
                  itemCount: _holdings.length,
                  separatorBuilder: (_, _) => const Divider(),
                  itemBuilder: (_, i) => _HoldingTile(holding: _holdings[i]),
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
      color: Theme.of(
        context,
      ).colorScheme.primaryContainer.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Investments (manual)',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            Text(
              formatInr(total),
              style: Theme.of(
                context,
              ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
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
      subtitle: Text('${m['accountName']} · ${m['quantity']} units'),
      trailing: Text(
        formatInr(m['valueInr'] ?? 0),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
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
      'unitPriceInr': ?p,
      'asOfDate': DateTime.now().toIso8601String().split('T').first,
    });
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add investment holding'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _accountId,
                decoration: const InputDecoration(labelText: 'Held in account'),
                items: [
                  for (final a in widget.accounts)
                    DropdownMenuItem(
                      value: a['id'] as String,
                      child: Text(a['name'] as String),
                    ),
                ],
                onChanged: (v) => setState(() => _accountId = v!),
              ),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name / scheme'),
              ),
              TextField(
                controller: _qty,
                decoration: const InputDecoration(labelText: 'Quantity'),
              ),
              TextField(
                controller: _price,
                decoration: const InputDecoration(
                  labelText: 'Price per unit (INR)',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
