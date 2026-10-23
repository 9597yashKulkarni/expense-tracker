import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';

class BudgetsPage extends StatefulWidget {
  const BudgetsPage({super.key});

  @override
  State<BudgetsPage> createState() => _BudgetsPageState();
}

class _BudgetsPageState extends State<BudgetsPage> {
  String _month = currentMonthKey();
  List<dynamic> _budgets = [];
  List<dynamic> _categories = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = context.read<ApiClient>();
    _categories = (await api.getList('/categories')).where((c) => c['kind'] == 'expense').toList();
    _budgets = await api.getList('/budgets?month=$_month');
    setState(() => _loading = false);
  }

  Future<void> _setBudget() async {
    if (_categories.isEmpty) return;
    String catId = _categories.first['id'] as String;
    final limit = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set monthly budget'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              value: catId,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                for (final c in _categories)
                  DropdownMenuItem(value: c['id'] as String, child: Text('${c['name']}')),
              ],
              onChanged: (v) => catId = v!,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: limit,
              decoration: const InputDecoration(labelText: 'Limit (INR)'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final v = double.tryParse(limit.text.replaceAll(',', ''));
              if (v == null) return;
              await context.read<ApiClient>().put('/budgets', {
                'categoryId': catId,
                'month': _month,
                'limitAmount': v,
              });
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('Budgets', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: () async {
                  final parts = _month.split('-');
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: DateTime(int.parse(parts[0]), int.parse(parts[1])),
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2030),
                  );
                  if (picked != null) {
                    setState(() {
                      _month = '${picked.year}-${picked.month.toString().padLeft(2, '0')}';
                    });
                    _load();
                  }
                },
                icon: const Icon(Icons.calendar_month),
                label: Text('Month: $_month'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(onPressed: _setBudget, icon: const Icon(Icons.add), label: const Text('Set budget')),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Budgets track spending (debits) per category for the selected month — match the month of your bank import (e.g. 2026-06).',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _budgets.isEmpty)
            const Card(child: Padding(padding: EdgeInsets.all(24), child: Text('No budgets for this month yet.'))),
          if (!_loading && _budgets.isNotEmpty)
            tier == LayoutTier.compact
                ? Column(
                    children: [
                      for (final b in _budgets)
                        Padding(padding: const EdgeInsets.only(bottom: 12), child: _BudgetCard(data: b)),
                    ],
                  )
                : Wrap(
                    spacing: 16,
                    runSpacing: 16,
                    children: [
                      for (final b in _budgets)
                        SizedBox(
                          width: tier == LayoutTier.expanded ? 360 : 320,
                          child: _BudgetCard(data: b),
                        ),
                    ],
                  ),
        ],
      ),
    );
  }
}

class _BudgetCard extends StatelessWidget {
  const _BudgetCard({required this.data});

  final dynamic data;

  @override
  Widget build(BuildContext context) {
    final m = data as Map<String, dynamic>;
    final pct = (m['percentUsed'] as num?)?.toInt() ?? 0;
    final alert = m['alert'] as String?;
    Color? barColor;
    if (alert == 'over') barColor = Theme.of(context).colorScheme.error;
    else if (alert == 'warning') barColor = Colors.orange;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${m['categoryIcon'] ?? ''} ${m['categoryName']}', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: (pct / 100).clamp(0, 1), color: barColor),
            const SizedBox(height: 8),
            Text('${formatInr(m['spent'])} of ${formatInr(m['limitAmount'])} ($pct%)'),
            if (alert != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  alert == 'over' ? 'Over budget' : 'Approaching limit',
                  style: TextStyle(color: barColor, fontWeight: FontWeight.w600, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
