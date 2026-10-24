import 'package:flutter/material.dart';

import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';
import '../../core/utils/json_parse.dart';
import '../../core/widgets/page_section.dart';
import 'investment_format.dart';

/// Four headline cards: current value, invested, gain/loss, last price update.
class InvestmentSummaryCards extends StatelessWidget {
  const InvestmentSummaryCards({super.key, required this.summary});

  final Map<String, dynamic> summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = asNum(summary['totalValueInr']);
    final cost = asNum(summary['totalCostInr']);
    final count = asNum(summary['holdingCount']).toInt();
    final withCost = asNum(summary['holdingsWithCost']).toInt();
    final gain = asNum(summary['unrealisedGainInr']);
    final gainPct = summary['unrealisedGainPct'] as num?;
    final gainBasis = asNum(summary['gainBasisCostInr']);
    final hasGain = gainBasis > 0;
    final gainColor = !hasGain
        ? theme.colorScheme.onSurface
        : gain >= 0
        ? kGainColor
        : kLossColor;
    final refresh = summary['lastPriceRefresh'] as Map<String, dynamic>?;
    final latest = summary['latestPriceAsOf'];
    final oldest = summary['oldestPriceAsOf'];
    final unpriced = asNum(summary['holdingsWithoutPrice']).toInt();

    List<Widget> buildCards({required bool inlinePercent}) => <Widget>[
      _StatCard(
        label: 'Current value',
        value: formatInr(value),
        caption: count == 0
            ? 'No holdings yet'
            : '$count holding${count == 1 ? '' : 's'}'
                  '${unpriced > 0 ? ' · $unpriced without a price' : ''}',
        icon: Icons.account_balance_wallet_outlined,
        emphasised: true,
      ),
      _StatCard(
        label: 'Invested',
        value: withCost == 0 ? '-' : formatInr(cost),
        caption: withCost == 0
            ? 'Cost appears after a CAS or broker import'
            : '$withCost of $count holdings have a cost',
        icon: Icons.savings_outlined,
      ),
      _StatCard(
        label: 'Gain / loss',
        value: hasGain ? signedInr(gain, formatInr) : '-',
        valueColor: gainColor,
        trailing: inlinePercent && hasGain && gainPct != null
            ? formatPercent(gainPct)
            : null,
        caption: hasGain
            ? '${!inlinePercent && gainPct != null ? '${formatPercent(gainPct)} on ' : 'On '}'
                  '${formatInr(gainBasis)} of known cost'
            : 'Needs holdings with cost and price',
        icon: gain >= 0 || !hasGain
            ? Icons.trending_up
            : Icons.trending_down,
        iconColor: hasGain ? gainColor : null,
      ),
      _StatCard(
        label: 'Last price update',
        value: refresh != null
            ? formatDay(refresh['navAsOf'] ?? latest)
            : latest != null
            ? formatDay(latest)
            : '-',
        caption: refresh != null
            ? 'AMFI refresh ${formatDateTime(refresh['refreshedAt'])}'
            : oldest != null && oldest != latest
            ? 'Oldest price ${formatDay(oldest)}'
            : 'Not refreshed yet',
        icon: Icons.update,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 900
            ? 4
            : constraints.maxWidth >= 330
            ? 2
            : 1;
        const gap = 12.0;
        final width = (constraints.maxWidth - gap * (cols - 1)) / cols;
        final cards = buildCards(inlinePercent: width >= 220);
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final c in cards) SizedBox(width: width, child: c),
          ],
        );
      },
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.caption,
    required this.icon,
    this.valueColor,
    this.iconColor,
    this.trailing,
    this.emphasised = false,
  });

  final String label;
  final String value;
  final String caption;
  final IconData icon;
  final Color? valueColor;
  final Color? iconColor;
  final String? trailing;
  final bool emphasised;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      color: emphasised ? scheme.primaryContainer.withValues(alpha: 0.45) : null,
      child: Container(
        constraints: const BoxConstraints(minHeight: 124),
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: iconColor ?? scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      value,
                      maxLines: 1,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: valueColor,
                      ),
                    ),
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    trailing!,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: valueColor,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            Text(
              caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Segmented allocation bar by holding type with a legend.
class AllocationBar extends StatelessWidget {
  const AllocationBar({super.key, required this.byType});

  final List<dynamic> byType;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = byType
        .cast<Map<String, dynamic>>()
        .where((t) => asNum(t['valueInr']) > 0)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final compact = layoutTierOf(context) == LayoutTier.compact;

    return PageSection(
      title: 'Allocation by type',
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  height: 14,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final t in items)
                        Expanded(
                          flex: (asNum(t['valueInr']) * 100).round().clamp(
                            1,
                            1 << 30,
                          ),
                          child: Tooltip(
                            message:
                                '${holdingTypeLabel(t['type'] as String?, plural: true)} '
                                '${formatPercent(asNum(t['pct'])).replaceFirst('+', '')}',
                            child: ColoredBox(
                              color: holdingTypeColor(t['type'] as String?),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: compact ? 16 : 28,
                runSpacing: 10,
                children: [
                  for (final t in items)
                    _LegendItem(
                      color: holdingTypeColor(t['type'] as String?),
                      label: holdingTypeLabel(
                        t['type'] as String?,
                        plural: true,
                      ),
                      pct: asNum(t['pct']),
                      value: asNum(t['valueInr']),
                      theme: theme,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({
    required this.color,
    required this.label,
    required this.pct,
    required this.value,
    required this.theme,
  });

  final Color color;
  final String label;
  final num pct;
  final num value;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$label · ${pct.toStringAsFixed(1)}%',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              formatInr(value),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
