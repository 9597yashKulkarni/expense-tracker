import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/category_breakdown_list.dart';
import '../../core/widgets/month_chips.dart';
import '../../core/widgets/page_header.dart';
import 'dashboard_sidebar.dart';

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

  void _openCategoryTransactions(String categoryId, String name) {
    final month = _data?['month'] as String? ?? _month;
    context.push(
      Uri(
        path: '/transactions',
        queryParameters: {
          'month': month,
          'categoryId': categoryId,
          'categoryName': name,
        },
      ).toString(),
    );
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
            subtitle: 'Cashflow and categories for the month you select. Tap a category to see its transactions.',
            actions: [
              OutlinedButton.icon(
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Reload overview'),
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
          ),
          const SizedBox(height: kSpaceSection),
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
                    child: _DashboardBody(
                      data: _data!,
                      tier: tier,
                      onCategoryTap: _openCategoryTransactions,
                    ),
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
                        'Your bank import is likely in $suggestedLabel ($suggestedCount transactions).',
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
              child: Text('Show $suggestedLabel statement month'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DashboardBody extends StatelessWidget {
  const _DashboardBody({
    required this.data,
    required this.tier,
    required this.onCategoryTap,
  });

  final Map<String, dynamic> data;
  final LayoutTier tier;
  final void Function(String categoryId, String name) onCategoryTap;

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
      _StatCard(label: 'Net worth', value: formatInr(nw), icon: Icons.diamond_outlined, color: _DashboardBody.seedTeal),
    ];

    final spendingPanel = _SpendingPanel(
      categories: categories,
      onCategoryTap: onCategoryTap,
    );
    final sidebar = DashboardSidebar(
      incomeCategories: incomeCategories,
      budgetAlertCount: alerts,
      reviewCount: review,
      onCategoryTap: onCategoryTap,
    );

    if (tier == LayoutTier.compact) {
      return Column(
        children: [
          ...statCards.map((c) => Padding(padding: const EdgeInsets.only(bottom: kSpaceTight), child: c)),
          const SizedBox(height: kSpaceBlock),
          spendingPanel,
          const SizedBox(height: kSpaceSection),
          sidebar,
          const SizedBox(height: kSpaceBlock),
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
          const SizedBox(height: kSpaceSection),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: spendingPanel),
              const SizedBox(width: kSpaceBlock),
              Expanded(flex: 2, child: sidebar),
            ],
          ),
          const SizedBox(height: kSpaceBlock),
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
        const SizedBox(height: kSpaceSection),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: spendingPanel),
            const SizedBox(width: kSpaceSection),
            Expanded(flex: 2, child: sidebar),
          ],
        ),
        const SizedBox(height: kSpaceBlock),
      ],
    );
  }

  static const seedTeal = Color(0xFF0D9488);
}

class _SpendingPanel extends StatelessWidget {
  const _SpendingPanel({required this.categories, required this.onCategoryTap});

  final List<dynamic> categories;
  final void Function(String categoryId, String name) onCategoryTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.arrow_circle_down_outlined, color: Theme.of(context).colorScheme.error, size: 22),
                const SizedBox(width: 10),
                Text(
                  'Spending by category',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Debits grouped for budgets. Tap a row to open matching transactions.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
            ),
            const SizedBox(height: kSpaceTight),
            CategoryBreakdownList(
              categories: categories,
              barColor: const Color(0xFFEA580C),
              emptyMessage: 'No categorised spending this month. Try another month or import a statement.',
              onCategoryTap: onCategoryTap,
            ),
          ],
        ),
      ),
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
