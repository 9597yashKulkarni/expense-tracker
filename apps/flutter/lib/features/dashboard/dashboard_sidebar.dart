import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/spacing.dart';
import '../../core/widgets/category_breakdown_list.dart';

/// Right column on overview: income breakdown + attention items in one clear stack.
class DashboardSidebar extends StatelessWidget {
  const DashboardSidebar({
    super.key,
    required this.incomeCategories,
    required this.budgetAlertCount,
    required this.reviewCount,
    required this.onCategoryTap,
  });

  final String month;
  final List<dynamic> incomeCategories;
  final int budgetAlertCount;
  final int reviewCount;
  final void Function(String categoryId, String name) onCategoryTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.arrow_circle_up_outlined, color: cs.primary, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Income by category',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Salary and other credits. Tap a row to open those transactions.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.4),
                ),
                const SizedBox(height: kSpaceTight),
                CategoryBreakdownList(
                  categories: incomeCategories,
                  barColor: const Color(0xFF16A34A),
                  compact: true,
                  emptyMessage: 'No categorised income this month.',
                  onCategoryTap: onCategoryTap,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: kSpaceBlock),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.notifications_outlined, color: cs.tertiary, size: 22),
                    const SizedBox(width: 10),
                    Text(
                      'Needs attention',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: kSpaceTight),
                if (budgetAlertCount == 0 && reviewCount == 0)
                  _StatusTile(
                    icon: Icons.check_circle_outline,
                    iconColor: cs.primary,
                    title: 'All clear',
                    subtitle: 'Budgets on track and categories assigned.',
                  )
                else ...[
                  if (budgetAlertCount > 0)
                    _StatusTile(
                      icon: Icons.warning_amber_rounded,
                      iconColor: cs.error,
                      title: '$budgetAlertCount budget alert${budgetAlertCount == 1 ? '' : 's'}',
                      subtitle: 'Categories at 80% or more of their monthly limit.',
                      actionLabel: 'View budgets',
                      onAction: () => context.push('/budgets'),
                    ),
                  if (reviewCount > 0) ...[
                    if (budgetAlertCount > 0) const SizedBox(height: 12),
                    _StatusTile(
                      icon: Icons.label_off_outlined,
                      iconColor: const Color(0xFFEA580C),
                      title: '$reviewCount uncategorised',
                      subtitle: 'Imports need a budget label before charts are accurate.',
                      actionLabel: 'Review transactions',
                      onAction: () => context.push('/transactions?needsReview=true'),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StatusTile extends StatelessWidget {
  const _StatusTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: iconColor.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: iconColor.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: iconColor, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                            height: 1.4,
                          ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(
                onPressed: onAction,
                child: Text(actionLabel!),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
