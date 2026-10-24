import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/month_chips.dart';
import 'household_widgets.dart';

/// Shared monthly limits per category. Only the owner can set them; spending counts shared accounts only.
class HouseholdBudgetsTab extends StatefulWidget {
  const HouseholdBudgetsTab({super.key, required this.isOwner, required this.activeMonths});

  final bool isOwner;
  final List<dynamic> activeMonths;

  @override
  State<HouseholdBudgetsTab> createState() => _HouseholdBudgetsTabState();
}

class _HouseholdBudgetsTabState extends State<HouseholdBudgetsTab> {
  String _month = currentMonthKey();
  List<dynamic> _budgets = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await context.read<ApiClient>().getList('/household/budgets?month=$_month');
      if (mounted) setState(() => _budgets = list);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setBudget() async {
    final api = context.read<ApiClient>();
    List<dynamic> categories;
    try {
      categories = (await api.getList('/categories')).where((c) => c['kind'] == 'expense').toList();
    } catch (e) {
      if (mounted) showHouseholdSnack(context, e.toString(), error: true);
      return;
    }
    if (!mounted || categories.isEmpty) return;
    var slug = categories.first['slug'] as String;
    final limit = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Set household limit for ${formatMonthKey(_month)}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: slug,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                for (final c in categories)
                  DropdownMenuItem(value: c['slug'] as String, child: Text('${c['icon'] ?? ''} ${c['name']}')),
              ],
              onChanged: (v) => slug = v!,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: limit,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Household limit for the month (INR)'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final v = double.tryParse(limit.text.replaceAll(',', ''));
              if (v == null || v <= 0) {
                showHouseholdSnack(ctx, 'Enter a limit greater than zero.', error: true);
                return;
              }
              try {
                await api.put('/household/budgets', {'categorySlug': slug, 'month': _month, 'limitAmount': v});
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) showHouseholdSnack(ctx, e.toString(), error: true);
              }
            },
            child: const Text('Save household limit'),
          ),
        ],
      ),
    );
    limit.dispose();
    if (saved == true) _load();
  }

  Future<void> _remove(Map<String, dynamic> b) async {
    final ok = await confirmHouseholdAction(
      context,
      title: 'Remove the ${b['categoryName']} limit?',
      message: 'The household limit for ${formatMonthKey(_month)} is deleted. Spending is not affected.',
      confirmLabel: 'Remove limit',
    );
    if (!ok || !mounted) return;
    try {
      await context.read<ApiClient>().delete(
        '/household/budgets?categorySlug=${Uri.encodeQueryComponent('${b['categorySlug']}')}&month=$_month',
      );
      _load();
    } catch (e) {
      if (mounted) showHouseholdSnack(context, e.toString(), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final tier = layoutTierOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.isOwner
              ? 'As the owner you set the limits. Spending counts only accounts that members chose to share.'
              : 'The household owner sets these limits. Spending counts only accounts that members chose to share.',
          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
        ),
        const SizedBox(height: kSpaceTight),
        MonthChipBar(
          selectedMonth: _month,
          activeMonths: widget.activeMonths,
          onSelected: (m) {
            setState(() => _month = m);
            _load();
          },
        ),
        if (widget.isOwner) ...[
          const SizedBox(height: kSpaceTight),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: _setBudget,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Set a household spending limit'),
            ),
          ),
        ],
        const SizedBox(height: kSpaceBlock),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) Text(_error!, style: TextStyle(color: scheme.error)),
        if (!_loading && _error == null && _budgets.isEmpty)
          EmptyState(
            icon: Icons.track_changes,
            title: 'No household limits for ${formatMonthKey(_month)}',
            message: widget.isOwner
                ? 'Set a limit on a category to track what the household spends together against it.'
                : 'The owner has not set any household limits for this month yet.',
          ),
        if (!_loading && _budgets.isNotEmpty)
          Wrap(
            spacing: 16,
            runSpacing: 16,
            children: [
              for (final b in _budgets)
                SizedBox(
                  width: tier == LayoutTier.compact
                      ? double.infinity
                      : (tier == LayoutTier.expanded ? 360 : 320),
                  child: _BudgetCard(
                    data: b as Map<String, dynamic>,
                    onRemove: widget.isOwner ? () => _remove(b) : null,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _BudgetCard extends StatelessWidget {
  const _BudgetCard({required this.data, this.onRemove});

  final Map<String, dynamic> data;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pct = (data['percentUsed'] as num?)?.toInt() ?? 0;
    final alert = data['alert'] as String?;
    final barColor = alert == 'over'
        ? scheme.error
        : (alert == 'warning' ? Colors.orange : scheme.primary);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${data['categoryIcon'] ?? ''} ${data['categoryName']}',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (onRemove != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Remove the ${data['categoryName']} limit',
                    onPressed: onRemove,
                    icon: Icon(Icons.delete_outline, size: 20, color: scheme.outline),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (pct / 100).clamp(0, 1).toDouble(),
                minHeight: 8,
                color: barColor,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${formatInr(data['spent'])} of ${formatInr(data['limitAmount'])} · $pct%',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (alert != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  alert == 'over' ? 'Over the household limit' : 'Approaching the household limit',
                  style: TextStyle(color: barColor, fontWeight: FontWeight.w600, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
