import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  String _month = currentMonthKey();
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = true;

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
      final api = context.read<ApiClient>();
      final data = await api.get('/dashboard/summary?month=$_month');
      setState(() => _data = data);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(month: _month, onMonthChanged: (m) {
            setState(() => _month = m);
            _load();
          }, onRefresh: _load),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_data != null && !_loading)
            _MonthActivityHint(
              data: _data!,
              onPickMonth: (m) {
                setState(() => _month = m);
                _load();
              },
            ),
          if (_data != null && !_loading) _DashboardBody(data: _data!, tier: tier),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.month, required this.onMonthChanged, required this.onRefresh});

  final String month;
  final ValueChanged<String> onMonthChanged;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final title = Text(
      'Overview',
      style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
    );
    final monthField = SizedBox(
      width: tier == LayoutTier.compact ? double.infinity : 180,
      child: TextFormField(
        initialValue: month,
        decoration: const InputDecoration(labelText: 'Month', isDense: true),
        readOnly: true,
        onTap: () async {
          final parts = month.split('-');
          final picked = await showDatePicker(
            context: context,
            initialDate: DateTime(int.parse(parts[0]), int.parse(parts[1])),
            firstDate: DateTime(2020),
            lastDate: DateTime(2030),
          );
          if (picked != null) {
            onMonthChanged('${picked.year}-${picked.month.toString().padLeft(2, '0')}');
          }
        },
      ),
    );

    if (tier == LayoutTier.compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [Expanded(child: title), IconButton(onPressed: onRefresh, icon: const Icon(Icons.refresh))]),
          monthField,
        ],
      );
    }

    return Row(
      children: [
        title,
        const Spacer(),
        monthField,
        const SizedBox(width: 8),
        IconButton(tooltip: 'Refresh', onPressed: onRefresh, icon: const Icon(Icons.refresh)),
      ],
    );
  }
}

class _MonthActivityHint extends StatelessWidget {
  const _MonthActivityHint({required this.data, required this.onPickMonth});

  final Map<String, dynamic> data;
  final void Function(String month) onPickMonth;

  @override
  Widget build(BuildContext context) {
    final count = (data['transactionCount'] as num?)?.toInt() ?? 0;
    final month = data['month'] as String? ?? '';
    final active = (data['activeMonths'] as List?) ?? [];
    if (count > 0 || active.isEmpty) return const SizedBox.shrink();
    final first = active.first as Map<String, dynamic>;
    final suggested = first['month'] as String;
    final suggestedCount = first['count'];
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: ListTile(
        leading: const Icon(Icons.calendar_month),
        title: Text('No activity in $month'),
        subtitle: Text(
          'Your imported statement is probably under $suggested ($suggestedCount transactions). '
          'Salary and petrol categories only show for the month they were booked.',
        ),
        trailing: FilledButton(
          onPressed: () => onPickMonth(suggested),
          child: Text('View $suggested'),
        ),
      ),
    );
  }
}

class _DashboardBody extends StatelessWidget {
  const _DashboardBody({required this.data, required this.tier});

  final Map<String, dynamic> data;
  final LayoutTier tier;

  @override
  Widget build(BuildContext context) {
    final expenses = (data['expenses'] as num?) ?? 0;
    final income = (data['income'] as num?) ?? 0;
    final net = (data['netCashflow'] as num?) ?? 0;
    final nw = (data['netWorthInr'] as num?) ?? (data['netWorthAssetsInr'] as num?) ?? 0;
    final review = (data['reviewQueueCount'] as num?)?.toInt() ?? 0;
    final alerts = (data['budgetAlertsCount'] as num?)?.toInt() ?? 0;
    final categories = (data['spendByCategory'] as List?) ?? [];
    final incomeCategories = (data['incomeByCategory'] as List?) ?? [];

    final statCards = [
      _StatCard(label: 'Expenses', value: formatInr(expenses), icon: Icons.arrow_downward, color: Colors.orange),
      _StatCard(label: 'Income', value: formatInr(income), icon: Icons.arrow_upward, color: Colors.green),
      _StatCard(label: 'Net cashflow', value: formatInr(net), icon: Icons.swap_horiz, color: Colors.blue),
      _StatCard(label: 'Net worth', value: formatInr(nw), icon: Icons.diamond, color: Colors.teal),
    ];

    final categoryPanel = _CategoryPanel(
      title: 'Spending by category',
      emptyMessage: 'No categorised spending this month. Pick month 2026-06 if you imported June.',
      categories: categories,
    );
    final incomePanel = _CategoryPanel(
      title: 'Income by category',
      emptyMessage: 'Salary and other credits appear here once categorised (not under spending).',
      categories: incomeCategories,
    );
    final alertsPanel = _AlertsPanel(count: alerts, reviewCount: review);

    if (tier == LayoutTier.compact) {
      return Column(
        children: [
          ...statCards.map((c) => Padding(padding: const EdgeInsets.only(bottom: 12), child: c)),
          const SizedBox(height: 8),
          categoryPanel,
          const SizedBox(height: 12),
          incomePanel,
          const SizedBox(height: 12),
          alertsPanel,
        ],
      );
    }

    if (tier == LayoutTier.medium) {
      return Column(
        children: [
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 2.2,
            children: statCards,
          ),
          const SizedBox(height: 20),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: categoryPanel),
              const SizedBox(width: 16),
              Expanded(flex: 2, child: Column(children: [incomePanel, const SizedBox(height: 12), alertsPanel])),
            ],
          ),
        ],
      );
    }

    // Expanded: 4-column stats + 2/1 split below
    return Column(
      children: [
        GridView.count(
          crossAxisCount: 4,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 1.8,
          children: statCards,
        ),
        const SizedBox(height: 24),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 2, child: categoryPanel),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  children: [
                    incomePanel,
                    const SizedBox(height: 20),
                    Expanded(child: alertsPanel),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(backgroundColor: color.withValues(alpha: 0.15), child: Icon(icon, color: color, size: 20)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(label, style: Theme.of(context).textTheme.bodySmall),
                  Text(value, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryPanel extends StatelessWidget {
  const _CategoryPanel({
    required this.title,
    required this.emptyMessage,
    required this.categories,
  });

  final String title;
  final String emptyMessage;
  final List<dynamic> categories;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            if (categories.isEmpty)
              Text(emptyMessage, style: Theme.of(context).textTheme.bodyMedium)
            else
              ...categories.map((c) {
                final m = c as Map<String, dynamic>;
                final total = (m['total'] as num?) ?? 0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      Text('${m['icon'] ?? ''} ', style: const TextStyle(fontSize: 18)),
                      Expanded(child: Text('${m['name']}')),
                      Text(formatInr(total), style: const TextStyle(fontWeight: FontWeight.w600)),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

class _AlertsPanel extends StatelessWidget {
  const _AlertsPanel({required this.count, required this.reviewCount});

  final int count;
  final int reviewCount;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Alerts & review', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            if (count == 0 && reviewCount == 0)
              const Text('Budgets on track; nothing to review.')
            else ...[
              if (count > 0)
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.error),
                    const SizedBox(width: 8),
                    Expanded(child: Text('$count categor${count == 1 ? 'y' : 'ies'} at 80%+ of budget')),
                  ],
                ),
              if (reviewCount > 0) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.flag_outlined, color: Colors.orange.shade800),
                    const SizedBox(width: 8),
                    Expanded(child: Text('$reviewCount transaction${reviewCount == 1 ? '' : 's'} need categorisation')),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 8),
            Text(
              'Warnings appear in-app only.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
