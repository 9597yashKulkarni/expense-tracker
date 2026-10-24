import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/layout/breakpoints.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/category_breakdown_list.dart';
import '../../core/widgets/empty_state.dart';
import 'household_widgets.dart';

/// "Spending together": combined totals, category and per-member breakdowns for shared accounts only.
class HouseholdSpendingTab extends StatelessWidget {
  const HouseholdSpendingTab({
    super.key,
    required this.data,
    required this.period,
    required this.onCategoryTap,
  });

  final Map<String, dynamic> data;
  final Period period;
  final void Function(String slug, String name) onCategoryTap;

  @override
  Widget build(BuildContext context) {
    final compact = layoutTierOf(context) == LayoutTier.compact;
    final sharedAccounts = (data['sharedAccountCount'] as num?)?.toInt() ?? 0;
    if (sharedAccounts == 0) {
      return EmptyState(
        icon: Icons.account_balance_outlined,
        title: 'No accounts are shared yet',
        message:
            'Nothing shows up here until someone in the household switches on "Share this account with my household" for an account. You decide per account.',
        action: FilledButton.icon(
          onPressed: () => context.go('/accounts'),
          icon: const Icon(Icons.tune, size: 18),
          label: const Text('Choose which accounts to share'),
        ),
      );
    }

    final spent = data['spent'] ?? 0;
    final received = data['received'] ?? 0;
    final net = data['net'] ?? 0;
    final stats = [
      HouseholdStatCard(
        label: compact ? 'Spent' : 'Spent together',
        value: formatInr(spent),
        icon: Icons.arrow_downward,
        color: kSpentColor,
        dense: compact,
        caption: compact ? null : '${data['transactionCount']} transactions',
      ),
      HouseholdStatCard(
        label: 'Received',
        value: formatInr(received),
        icon: Icons.arrow_upward,
        color: kReceivedColor,
        dense: compact,
        caption: compact ? null : 'into shared accounts',
      ),
      HouseholdStatCard(
        label: 'Net',
        value: formatInr(net),
        icon: Icons.swap_horiz,
        color: kNetColor,
        dense: compact,
        caption: compact ? null : 'received minus spent',
      ),
    ];

    final trend = (data['monthlyTrend'] as List?) ?? [];
    final categories = ((data['spendByCategory'] as List?) ?? [])
        .map((c) => {...(c as Map<String, dynamic>), 'categoryId': c['slug'] ?? 'uncategorised'})
        .toList();
    final incomeCategories = ((data['incomeByCategory'] as List?) ?? [])
        .map((c) => {...(c as Map<String, dynamic>), 'categoryId': c['slug'] ?? 'uncategorised'})
        .toList();

    final spendPanel = HouseholdPanel(
      icon: Icons.arrow_circle_down_outlined,
      iconColor: kSpentColor,
      title: 'Where the household money went',
      subtitle:
          'Spending from shared accounts, combined by category across everyone. Tap a category to see those transactions.',
      child: CategoryBreakdownList(
        categories: categories,
        barColor: kSpentColor,
        emptyMessage: 'No spending from shared accounts in ${period.label}.',
        onCategoryTap: onCategoryTap,
      ),
    );

    final members = (data['members'] as List?) ?? [];
    final memberPanel = HouseholdPanel(
      icon: Icons.pie_chart_outline,
      title: 'Who spent what',
      subtitle: 'Each person\'s spending from the accounts they chose to share.',
      child: _MemberSplit(members: members, totalSpent: (data['spent'] as num?) ?? 0),
    );
    final incomePanel = HouseholdPanel(
      icon: Icons.arrow_circle_up_outlined,
      iconColor: kReceivedColor,
      title: 'Money received',
      subtitle: 'Income into shared accounts by category.',
      child: CategoryBreakdownList(
        categories: incomeCategories,
        barColor: kReceivedColor,
        compact: true,
        emptyMessage: 'Nothing received in shared accounts in ${period.label}.',
        onCategoryTap: onCategoryTap,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact)
          Row(
            children: [
              for (var i = 0; i < stats.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: stats[i]),
              ],
            ],
          )
        else
          Row(
            children: [
              for (var i = 0; i < stats.length; i++) ...[
                if (i > 0) const SizedBox(width: 16),
                Expanded(child: stats[i]),
              ],
            ],
          ),
        const SizedBox(height: kSpaceBlock),
        if (trend.isNotEmpty) ...[
          _TrendPanel(period: period, months: trend),
          const SizedBox(height: kSpaceBlock),
        ],
        ResponsiveSplit(
          compact: compact,
          flex: const [3, 2],
          children: [
            spendPanel,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [memberPanel, const SizedBox(height: kSpaceBlock), incomePanel],
            ),
          ],
        ),
      ],
    );
  }
}

class _MemberSplit extends StatelessWidget {
  const _MemberSplit({required this.members, required this.totalSpent});

  final List<dynamic> members;
  final num totalSpent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (members.isEmpty) {
      return Text('No members.', style: textTheme.bodyMedium);
    }
    return Column(
      children: [
        for (final raw in members) ...[
          Builder(
            builder: (context) {
              final m = raw as Map<String, dynamic>;
              final spent = (m['spent'] as num?) ?? 0;
              final received = (m['received'] as num?) ?? 0;
              final shared = (m['sharedAccountCount'] as num?)?.toInt() ?? 0;
              final share = totalSpent > 0 ? spent / totalSpent : 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        MemberAvatar(name: m['memberName'] as String?, radius: 16),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${m['memberName']}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(formatInr(spent), style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: share.clamp(0.0, 1.0).toDouble(),
                        minHeight: 8,
                        color: kSpentColor,
                        backgroundColor: kSpentColor.withValues(alpha: 0.12),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      shared == 0
                          ? 'No shared accounts yet'
                          : '${(share * 100).round()}% of spending · received ${formatInr(received)} · $shared account${shared == 1 ? '' : 's'}',
                      style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _TrendPanel extends StatelessWidget {
  const _TrendPanel({required this.period, required this.months});

  final Period period;
  final List<dynamic> months;

  @override
  Widget build(BuildContext context) {
    var maxValue = 1.0;
    for (final m in months) {
      final map = m as Map<String, dynamic>;
      for (final key in ['spent', 'received']) {
        final v = (map[key] as num).toDouble();
        if (v > maxValue) maxValue = v;
      }
    }
    return HouseholdPanel(
      icon: Icons.stacked_bar_chart,
      title: 'Month by month · ${period.label}',
      subtitle: 'Money received (green) and spent (orange) in shared accounts, month by month.',
      child: Column(
        children: [
          for (final m in months) ...[
            _TrendRow(
              month: (m as Map<String, dynamic>)['month'] as String,
              received: (m['received'] as num).toDouble(),
              spent: (m['spent'] as num).toDouble(),
              maxValue: maxValue,
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}

class _TrendRow extends StatelessWidget {
  const _TrendRow({required this.month, required this.received, required this.spent, required this.maxValue});

  final String month;
  final double received;
  final double spent;
  final double maxValue;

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
          child: Text(formatInr(value), textAlign: TextAlign.right, style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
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
              _bar(context, received, kReceivedColor),
              const SizedBox(height: 4),
              _bar(context, spent, kSpentColor),
            ],
          ),
        ),
      ],
    );
  }
}
