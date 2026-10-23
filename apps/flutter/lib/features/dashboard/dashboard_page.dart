import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/month_chips.dart';
import '../../core/widgets/page_header.dart';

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

  Future<void> _pickMonth() async {
    final parts = _month.split('-');
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(int.parse(parts[0]), int.parse(parts[1])),
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
    );
    if (picked != null) {
      setState(() => _month = '${picked.year}-${picked.month.toString().padLeft(2, '0')}');
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final activeMonths = (_data?['activeMonths'] as List?) ?? [];

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Overview',
            subtitle: 'Cashflow and categories for the month you select. Imported statements often sit in an earlier month.',
            actions: [
              IconButton.filledTonal(
                tooltip: 'Refresh',
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          MonthChipBar(
            selectedMonth: _month,
            activeMonths: activeMonths,
            onSelected: (m) {
              setState(() => _month = m);
              _load();
            },
            onPickCustom: _pickMonth,
          ),
          const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_data != null && !_loading)
            _MonthActivityHint(
              data: _data!,
              onPickMonth: (m) {
                setState(() => _month = m);
                _load();
              },
            ),
          Expanded(
            child: _loading || _data == null
                ? const SizedBox.shrink()
                : SingleChildScrollView(
                    child: _DashboardBody(data: _data!, tier: tier),
                  ),
          ),
        ],
      ),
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
    final suggestedLabel = MonthChipBar.formatMonthLabel(suggested);

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lightbulb_outline, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'No transactions in ${MonthChipBar.formatMonthLabel(month)}',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Your bank import is likely in $suggestedLabel ($suggestedCount transactions). '
                        'Salary and petrol only appear under the month they were booked.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => onPickMonth(suggested),
              child: Text('Switch to $suggestedLabel'),
            ),
          ],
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
      _StatCard(label: 'Spent', value: formatInr(expenses), icon: Icons.arrow_downward, color: const Color(0xFFEA580C)),
      _StatCard(label: 'Received', value: formatInr(income), icon: Icons.arrow_upward, color: const Color(0xFF16A34A)),
      _StatCard(label: 'Net', value: formatInr(net), icon: Icons.swap_horiz, color: const Color(0xFF2563EB)),
      _StatCard(label: 'Net worth', value: formatInr(nw), icon: Icons.diamond_outlined, color: seedTeal),
    ];

    final categoryPanel = _CategoryPanel(
      title: 'Spending by category',
      emptyMessage: 'No categorised spending this month. Try another month chip above or import a statement.',
      categories: categories,
      barColor: const Color(0xFFEA580C),
    );
    final incomePanel = _CategoryPanel(
      title: 'Income by category',
      emptyMessage: 'Salary and other credits show here after you categorise them (not under spending).',
      categories: incomeCategories,
      barColor: const Color(0xFF16A34A),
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
          const SizedBox(height: 8),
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
            childAspectRatio: 2.4,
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
          const SizedBox(height: 8),
        ],
      );
    }

    return Column(
      children: [
        GridView.count(
          crossAxisCount: 4,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 2.0,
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
                    alertsPanel,
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  static const seedTeal = Color(0xFF0D9488);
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
            CircleAvatar(
              radius: 22,
              backgroundColor: color.withValues(alpha: 0.12),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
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

class _CategoryPanel extends StatelessWidget {
  const _CategoryPanel({
    required this.title,
    required this.emptyMessage,
    required this.categories,
    required this.barColor,
  });

  final String title;
  final String emptyMessage;
  final List<dynamic> categories;
  final Color barColor;

  @override
  Widget build(BuildContext context) {
    num maxTotal = 0;
    for (final c in categories) {
      final t = (c as Map<String, dynamic>)['total'] as num? ?? 0;
      if (t > maxTotal) maxTotal = t;
    }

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
                final frac = maxTotal > 0 ? (total / maxTotal).clamp(0.0, 1.0) : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('${m['icon'] ?? ''} ', style: const TextStyle(fontSize: 18)),
                          Expanded(child: Text('${m['name']}', style: Theme.of(context).textTheme.bodyLarge)),
                          Text(formatInr(total), style: const TextStyle(fontWeight: FontWeight.w700)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: frac,
                          minHeight: 6,
                          backgroundColor: barColor.withValues(alpha: 0.12),
                          color: barColor,
                        ),
                      ),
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
            Text('Needs attention', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            if (count == 0 && reviewCount == 0)
              Row(
                children: [
                  Icon(Icons.check_circle_outline, color: Theme.of(context).colorScheme.primary, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('Budgets on track; nothing to review.')),
                ],
              )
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
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.label_off_outlined, color: Colors.orange.shade800),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('$reviewCount transaction${reviewCount == 1 ? '' : 's'} need a category'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  onPressed: () => context.push('/transactions'),
                  child: const Text('Review transactions'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
