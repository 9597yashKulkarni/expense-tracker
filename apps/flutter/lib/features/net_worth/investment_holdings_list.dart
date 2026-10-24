import 'package:flutter/material.dart';

import '../../core/utils/format_inr.dart';
import '../../core/utils/json_parse.dart';
import 'investment_format.dart';

enum HoldingGrouping { type, account }

/// Holdings grouped by type or account, as cards with list rows (no wide tables).
class InvestmentHoldingsList extends StatelessWidget {
  const InvestmentHoldingsList({
    super.key,
    required this.holdings,
    required this.grouping,
    required this.onEdit,
    required this.onDelete,
  });

  final List<Map<String, dynamic>> holdings;
  final HoldingGrouping grouping;
  final void Function(Map<String, dynamic>) onEdit;
  final void Function(Map<String, dynamic>) onDelete;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final h in holdings) {
      final key = grouping == HoldingGrouping.type
          ? (h['holdingType'] as String? ?? 'other')
          : (h['accountName'] as String? ?? 'Account');
      groups.putIfAbsent(key, () => []).add(h);
    }
    double total(List<Map<String, dynamic>> l) =>
        l.fold(0, (s, h) => s + asNum(h['valueInr']).toDouble());
    final keys = groups.keys.toList()
      ..sort((a, b) => total(groups[b]!).compareTo(total(groups[a]!)));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final key in keys) ...[
          _GroupCard(
            title: grouping == HoldingGrouping.type
                ? holdingTypeLabel(key, plural: true)
                : key,
            leadingType: grouping == HoldingGrouping.type ? key : null,
            items: groups[key]!
              ..sort(
                (a, b) => asNum(
                  b['valueInr'],
                ).compareTo(asNum(a['valueInr'])),
              ),
            total: total(groups[key]!),
            showAccount: grouping == HoldingGrouping.type,
            onEdit: onEdit,
            onDelete: onDelete,
          ),
          const SizedBox(height: 14),
        ],
      ],
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.title,
    required this.leadingType,
    required this.items,
    required this.total,
    required this.showAccount,
    required this.onEdit,
    required this.onDelete,
  });

  final String title;
  final String? leadingType;
  final List<Map<String, dynamic>> items;
  final double total;
  final bool showAccount;
  final void Function(Map<String, dynamic>) onEdit;
  final void Function(Map<String, dynamic>) onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.5,
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Row(
              children: [
                if (leadingType != null) ...[
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: holdingTypeColor(leadingType),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    '$title · ${items.length}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  formatInr(total),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(),
            _HoldingRow(
              holding: items[i],
              showAccount: showAccount,
              onEdit: onEdit,
              onDelete: onDelete,
            ),
          ],
        ],
      ),
    );
  }
}

class _HoldingRow extends StatelessWidget {
  const _HoldingRow({
    required this.holding,
    required this.showAccount,
    required this.onEdit,
    required this.onDelete,
  });

  final Map<String, dynamic> holding;
  final bool showAccount;
  final void Function(Map<String, dynamic>) onEdit;
  final void Function(Map<String, dynamic>) onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final type = holding['holdingType'] as String?;
    final price = holding['unitPriceInr'] as num?;
    final value = holding['valueInr'] as num?;
    final gain = holding['gainInr'] as num?;
    final gainPct = holding['gainPct'] as num?;
    final age = priceAgeDays(holding['priceAsOf']);
    final stale = age != null && age > 7;
    final source = priceSourceLabel(holding['priceSource'] as String?);
    final detail = <String>[
      if (showAccount) asString(holding['accountName']),
      if (holding['folioOrClientId'] != null &&
          type == 'mutual_fund')
        'Folio ${holding['folioOrClientId']}',
      if (holding['amcOrBroker'] != null && type != 'mutual_fund')
        asString(holding['amcOrBroker']),
    ].where((s) => s.isNotEmpty).toList();

    final priceText = price == null
        ? 'No price yet - tap edit to add one'
        : '${formatUnits(holding['quantity'])} × ${formatPrice(price)}';
    final freshness = holding['priceAsOf'] == null
        ? null
        : 'Price as of ${formatDay(holding['priceAsOf'])}'
              '${source.isEmpty ? '' : ' · $source'}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            margin: const EdgeInsets.only(top: 2),
            decoration: BoxDecoration(
              color: holdingTypeColor(type).withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              holdingTypeIcon(type),
              size: 19,
              color: holdingTypeColor(type),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  asString(holding['name']),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  priceText,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail.join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (freshness != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          stale ? Icons.history_toggle_off : Icons.check_circle,
                          size: 13,
                          color: stale
                              ? const Color(0xFFB45309)
                              : const Color(0xFF15803D),
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            stale ? '$freshness · $age days old' : freshness,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: stale
                                  ? const Color(0xFFB45309)
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value == null ? '-' : formatInr(value),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (gain != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '${signedInr(gain, formatInr)}'
                    '${gainPct != null ? ' (${formatPercent(gainPct)})' : ''}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: gain >= 0 ? kGainColor : kLossColor,
                    ),
                  ),
                ),
              if (holding['costValueInr'] != null)
                Text(
                  'Cost ${formatInr(holding['costValueInr'])}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          PopupMenuButton<String>(
            tooltip: 'Holding actions',
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (v) =>
                v == 'edit' ? onEdit(holding) : onDelete(holding),
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'edit',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.edit_outlined),
                  title: Text('Edit quantity, price or cost'),
                ),
              ),
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.delete_outline),
                  title: Text('Delete this holding'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
