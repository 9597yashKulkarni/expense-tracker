import 'package:flutter/material.dart';

import '../utils/format_inr.dart';

/// Tappable category rows for dashboard breakdown panels.
class CategoryBreakdownList extends StatelessWidget {
  const CategoryBreakdownList({
    super.key,
    required this.categories,
    required this.barColor,
    required this.emptyMessage,
    this.onCategoryTap,
    this.compact = false,
  });

  final List<dynamic> categories;
  final Color barColor;
  final String emptyMessage;
  final void Function(String categoryId, String name)? onCategoryTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (categories.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          emptyMessage,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    num maxTotal = 0;
    for (final c in categories) {
      final t = (c as Map<String, dynamic>)['total'] as num? ?? 0;
      if (t > maxTotal) maxTotal = t;
    }

    return Column(
      children: [
        for (final c in categories) ...[
          _CategoryRow(
            data: c as Map<String, dynamic>,
            maxTotal: maxTotal,
            barColor: barColor,
            compact: compact,
            onTap: onCategoryTap == null
                ? null
                : () {
                    final id = c['categoryId'] as String?;
                    final name = c['name'] as String? ?? 'Category';
                    if (id != null) onCategoryTap!(id, name);
                  },
          ),
        ],
      ],
    );
  }
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    required this.data,
    required this.maxTotal,
    required this.barColor,
    required this.compact,
    this.onTap,
  });

  final Map<String, dynamic> data;
  final num maxTotal;
  final Color barColor;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final total = (data['total'] as num?) ?? 0;
    final frac = maxTotal > 0 ? (total / maxTotal).clamp(0.0, 1.0) : 0.0;
    final name = '${data['name']}';
    final icon = '${data['icon'] ?? ''}';

    final content = Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 6 : 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(icon, style: const TextStyle(fontSize: 20)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  name,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatInr(total),
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right,
                  size: 22,
                  color: Theme.of(context).colorScheme.outline,
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: frac,
              minHeight: compact ? 5 : 6,
              backgroundColor: barColor.withValues(alpha: 0.12),
              color: barColor,
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return content;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: content,
        ),
      ),
    );
  }
}
