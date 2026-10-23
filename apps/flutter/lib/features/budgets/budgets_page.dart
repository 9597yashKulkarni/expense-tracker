import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/month_chips.dart';
import '../../core/widgets/page_header.dart';

class BudgetsPage extends StatefulWidget {
  const BudgetsPage({super.key});

  @override
  State<BudgetsPage> createState() => _BudgetsPageState();
}

class _BudgetsPageState extends State<BudgetsPage> {
  String _month = currentMonthKey();
  List<dynamic> _budgets = [];
  List<dynamic> _categories = [];
  List<dynamic> _activeMonths = [];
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
    final dash = await api.get('/dashboard/summary?month=$_month');
    _activeMonths = (dash['activeMonths'] as List?) ?? [];
    _budgets = await api.getList('/budgets?month=$_month');
    setState(() => _loading = false);
  }

  Future<void> _pickMonth() async {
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
          PageHeader(
            title: 'Budgets',
            subtitle: 'Monthly spending limits by category. Match the month of your bank import.',
            actions: [
              FilledButton.icon(onPressed: _setBudget, icon: const Icon(Icons.add, size: 18), label: const Text('Set budget')),
            ],
          ),
          MonthChipBar(
            selectedMonth: _month,
            activeMonths: _activeMonths,
            onSelected: (m) {
              setState(() => _month = m);
              _load();
            },
            onPickCustom: _pickMonth,
          ),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _budgets.isEmpty)
            const EmptyState(
              icon: Icons.track_changes,
              title: 'No budgets this month',
              message: 'Set a limit on a category to track spending against it.',
            ),
          if (!_loading && _budgets.isNotEmpty)
            Expanded(
              child: SingleChildScrollView(
                child: tier == LayoutTier.compact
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
              ),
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
    if (alert == 'over') {
      barColor = Theme.of(context).colorScheme.error;
    } else if (alert == 'warning') {
      barColor = Colors.orange;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${m['categoryIcon'] ?? ''} ${m['categoryName']}', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (pct / 100).clamp(0, 1),
                minHeight: 8,
                color: barColor ?? Theme.of(context).colorScheme.primary,
                backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${formatInr(m['spent'])} of ${formatInr(m['limitAmount'])} · $pct%',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (alert != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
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
