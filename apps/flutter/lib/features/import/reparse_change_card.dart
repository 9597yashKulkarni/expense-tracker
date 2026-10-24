import 'package:flutter/material.dart';

import '../../core/utils/display_text.dart';
import 'import_money.dart';

const _debitColor = Color(0xFFC2410C);
const _creditColor = Color(0xFF15803D);

/// One row the re-check would correct: old values struck through, new values highlighted.
class ReparseChangeCard extends StatelessWidget {
  const ReparseChangeCard({super.key, required this.change});

  final Map<String, dynamic> change;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final old = Map<String, dynamic>.from(change['old'] as Map? ?? const {});
    final next = Map<String, dynamic>.from(change['new'] as Map? ?? const {});
    final fields =
        (change['fields'] as List?)?.cast<String>() ?? const <String>[];

    final oldDebit = old['direction'] == 'debit';
    final newDebit = next['direction'] == 'debit';
    final amountChanged =
        fields.contains('amount') || '${old['amount']}' != '${next['amount']}';
    final directionChanged = old['direction'] != next['direction'];
    final payeeChanged =
        fields.contains('payee') && '${old['payee']}' != '${next['payee']}';
    final dateChanged =
        fields.contains('bookedAt') &&
        '${old['bookedAt']}' != '${next['bookedAt']}';
    final newColor = newDebit ? _debitColor : _creditColor;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatPayeeLabel(
                          next['payee'] ?? old['payee'],
                          maxLen: 70,
                        ),
                        style: text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        formatIsoDate(next['bookedAt'] ?? change['bookedAt']),
                        style: text.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (amountChanged || directionChanged) ...[
                      Text(
                        '${oldDebit ? '−' : '+'}${formatMoney(old['amount'])}',
                        style: text.bodySmall?.copyWith(
                          decoration: TextDecoration.lineThrough,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                    ],
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: newColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${newDebit ? '−' : '+'}${formatMoney(next['amount'])}',
                        style: text.titleSmall?.copyWith(
                          color: newColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (directionChanged)
                  _tag(
                    context,
                    'Was ${oldDebit ? 'money out' : 'money in'}, now ${newDebit ? 'money out' : 'money in'}',
                    Icons.swap_vert,
                    cs.tertiary,
                  ),
                if (amountChanged && !directionChanged)
                  _tag(
                    context,
                    'Amount corrected',
                    Icons.currency_rupee,
                    cs.primary,
                  ),
                if (dateChanged)
                  _tag(
                    context,
                    'Date was ${formatIsoDate(old['bookedAt'])}',
                    Icons.event,
                    cs.primary,
                  ),
              ],
            ),
            if (payeeChanged) ...[
              const SizedBox(height: 8),
              Text(
                formatPayeeLabel(old['payee'], maxLen: 70),
                style: text.bodySmall?.copyWith(
                  decoration: TextDecoration.lineThrough,
                  color: cs.onSurfaceVariant,
                ),
              ),
              Text(
                '→ ${formatPayeeLabel(next['payee'], maxLen: 70)}',
                style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.label_outline, size: 16, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    categoryImpactText(change['categoryImpact'] as Map?),
                    style: text.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tag(BuildContext context, String label, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

/// Plain-language effect of a correction on the row's category.
String categoryImpactText(Map? impact) {
  if (impact == null) return 'Category stays as it is.';
  final from = (impact['from'] as Map?)?['name'];
  final to = (impact['to'] as Map?)?['name'];
  switch (impact['action']) {
    case 'assigned':
      return to != null
          ? 'Was uncategorised — will be filed under $to.'
          : 'Category stays as it is.';
    case 'replaced':
      return 'Category $from does not fit the corrected direction — will become $to.';
    case 'cleared':
      return 'Category $from no longer fits this direction — it will be cleared for you to pick again.';
    case 'still_uncategorised':
      return 'Still uncategorised — pick a category in Transactions afterwards.';
    case 'kept':
    default:
      return from != null
          ? 'Category stays as $from.'
          : 'Category stays as it is.';
  }
}
