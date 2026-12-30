import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/category_breakdown_list.dart';
import '../../core/widgets/page_header.dart';
import '../../core/widgets/period_bar.dart';
import 'bank_cards.dart';
import 'dashboard_sidebar.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  Period _period = Period.currentMonth();
  bool _initialPeriodResolved = false;
  String? _accountId;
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
      var period = _period;
      var data = await api.get(
        '/dashboard/summary?${period.toQuery()}${_accountId != null ? '&accountId=$_accountId' : ''}',
      );
      if (!_initialPeriodResolved) {
        _initialPeriodResolved = true;
        final count = (data['transactionCount'] as num?)?.toInt() ?? 0;
        final active = (data['activeMonths'] as List?) ?? [];
        if (period.kind == PeriodKind.month && count == 0 && active.isNotEmpty) {
          final latestMonth = (active.first as Map<String, dynamic>)['month'] as String?;
          if (latestMonth != null && latestMonth != period.month) {
            period = Period.month(latestMonth);
            data = await api.get(
              '/dashboard/summary?${period.toQuery()}${_accountId != null ? '&accountId=$_accountId' : ''}',
            );
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _period = period;
        _data = data;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _selectAccount(String? id) {
    setState(() => _accountId = id);
    _load();
  }

  void _openCategoryTransactions(String categoryId, String name) {
    context.push(
      Uri(
        path: '/transactions',
        queryParameters: {
          ..._period.toParams(),
          'categoryId': categoryId,
          'categoryName': name,
          'accountId': ?_accountId,
        },
      ).toString(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final availableMonths = (_data?['availableMonths'] as List?) ?? [];
    final availableYears = (_data?['availableYears'] as List?) ?? [];

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Overview',
            subtitle: 'Income and spending for the selected period.',
            actions: [
              OutlinedButton.icon(
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Reload overview'),
              ),
            ],
          ),
          PeriodBar(
            period: _period,
            availableMonths: availableMonths,
            availableYears: availableYears,
            onChanged: (p) {
              setState(() {
                _initialPeriodResolved = true;
                _period = p;
              });
              _load();
            },
          ),
          const SizedBox(height: kSpaceTight),
          AccountSelector(
            accounts: (_data?['byAccount'] as List?) ?? [],
            selectedId: _accountId,
            onChanged: _selectAccount,
          ),
          const SizedBox(height: kSpaceTight),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_data != null && !_loading && _period.kind == PeriodKind.month)
            _MonthActivityHint(
              data: _data!,
              onPickMonth: (m) {
                setState(() => _period = Period.month(m));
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
                      period: _period,
                      onCategoryTap: _openCategoryTransactions,
                      accountId: _accountId,
                      onSelectAccount: _selectAccount,
                      onBalancesChanged: _load,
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
    final suggestedLabel = formatMonthKey(suggested);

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
                        'No transactions in ${formatMonthKey(month)}',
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
    required this.period,
    required this.onCategoryTap,
    required this.accountId,
    required this.onSelectAccount,
    required this.onBalancesChanged,
  });

  final Map<String, dynamic> data;
  final LayoutTier tier;
  final Period period;
  final void Function(String categoryId, String name) onCategoryTap;
  final String? accountId;
  final ValueChanged<String?> onSelectAccount;
  final VoidCallback onBalancesChanged;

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

    final trend = (data['monthlyTrend'] as List?) ?? [];
    final trendPanel = trend.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: kSpaceSection),
            child: _TrendPanel(period: period, months: trend),
          );
    final spendingPanel = _SpendingPanel(
      period: period,
      categories: categories,
      onCategoryTap: onCategoryTap,
    );
    final bankCards = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BankBalancesCard(
          balances: (data['accountBalances'] as Map<String, dynamic>?) ?? const {},
          onChanged: onBalancesChanged,
        ),
        const SizedBox(height: kSpaceSection),
        ByBankCard(
          accounts: (data['byAccount'] as List?) ?? [],
          period: period,
          selectedId: accountId,
          onSelect: onSelectAccount,
        ),
      ],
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
          Row(
            children: [
              Expanded(child: statCards[0]),
              const SizedBox(width: kSpaceTight),
              Expanded(child: statCards[1]),
            ],
          ),
          const SizedBox(height: kSpaceTight),
          Row(
            children: [
              Expanded(child: statCards[2]),
              const SizedBox(width: kSpaceTight),
              Expanded(child: statCards[3]),
            ],
          ),
          const SizedBox(height: kSpaceBlock),
          trendPanel,
          spendingPanel,
          const SizedBox(height: kSpaceSection),
          bankCards,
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
          trendPanel,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: spendingPanel),
              const SizedBox(width: kSpaceBlock),
              Expanded(flex: 2, child: sidebar),
            ],
          ),
          const SizedBox(height: kSpaceBlock),
          bankCards,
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
        trendPanel,
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: spendingPanel),
            const SizedBox(width: kSpaceSection),
            Expanded(flex: 2, child: sidebar),
          ],
        ),
        const SizedBox(height: kSpaceSection),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: BankBalancesCard(
                balances: (data['accountBalances'] as Map<String, dynamic>?) ?? const {},
                onChanged: onBalancesChanged,
              ),
            ),
            const SizedBox(width: kSpaceSection),
            Expanded(
              child: ByBankCard(
                accounts: (data['byAccount'] as List?) ?? [],
                period: period,
                selectedId: accountId,
                onSelect: onSelectAccount,
              ),
            ),
          ],
        ),
        const SizedBox(height: kSpaceBlock),
      ],
    );
  }

  static const seedTeal = Color(0xFF0D9488);
}

class _TrendPanel extends StatelessWidget {
  const _TrendPanel({required this.period, required this.months});

  final Period period;
  final List<dynamic> months;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    var maxValue = 1.0;
    for (final m in months) {
      final map = m as Map<String, dynamic>;
      maxValue = [maxValue, (map['expenses'] as num).toDouble(), (map['income'] as num).toDouble()].reduce(
        (a, b) => a > b ? a : b,
      );
    }
    const spentColor = Color(0xFFEA580C);
    const receivedColor = Color(0xFF16A34A);

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.stacked_bar_chart, color: scheme.primary, size: 22),
                const SizedBox(width: 10),
                Text(
                  'Month by month · ${period.label}',
                  style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Money received (green) and spent (orange) in each month of this range.',
              style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: kSpaceTight),
            for (final m in months) ...[
              _TrendRow(
                month: (m as Map<String, dynamic>)['month'] as String,
                income: (m['income'] as num).toDouble(),
                expenses: (m['expenses'] as num).toDouble(),
                maxValue: maxValue,
                incomeColor: receivedColor,
                spentColor: spentColor,
              ),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrendRow extends StatelessWidget {
  const _TrendRow({
    required this.month,
    required this.income,
    required this.expenses,
    required this.maxValue,
    required this.incomeColor,
    required this.spentColor,
  });

  final String month;
  final double income;
  final double expenses;
  final double maxValue;
  final Color incomeColor;
  final Color spentColor;

  Widget _bar(BuildContext context, double value, Color color) {
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: maxValue == 0 ? 0 : value / maxValue,
              minHeight: 8,
              color: color,
              backgroundColor: color.withValues(alpha: 0.1),
            ),
          ),
        ),
        SizedBox(
          width: 96,
          child: Text(
            formatInr(value),
            textAlign: TextAlign.right,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            formatMonthKey(month),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: Column(
            children: [
              _bar(context, income, incomeColor),
              const SizedBox(height: 4),
              _bar(context, expenses, spentColor),
            ],
          ),
        ),
      ],
    );
  }
}

class _SpendingPanel extends StatelessWidget {
  const _SpendingPanel({required this.period, required this.categories, required this.onCategoryTap});

  final Period period;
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
              emptyMessage: 'No categorised spending in ${period.label}. Try another range or import a statement.',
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
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      value,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                      maxLines: 1,
                    ),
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
