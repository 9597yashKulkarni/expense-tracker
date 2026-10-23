import 'package:flutter/material.dart';

import '../utils/display_text.dart';
import '../utils/format_inr.dart';

class TransactionRowCard extends StatelessWidget {
  const TransactionRowCard({
    super.key,
    required this.transaction,
    required this.onTap,
    this.onDelete,
  });

  final Map<String, dynamic> transaction;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final t = transaction;
    final debit = t['direction'] == 'debit';
    final needsReview = t['needsReview'] == true;
    final dateStr = '${t['bookedAt']}'.split('T').first;
    final parts = dateStr.split('-');
    final dayLabel = parts.length == 3 ? parts[2] : '';
    final monthLabel = parts.length == 3 ? _monthShort(parts[1]) : '';

    final category = t['categoryName'] as String?;
    final categoryIcon = t['categoryIcon'] as String?;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 44,
                child: Column(
                  children: [
                    Text(
                      dayLabel,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      monthLabel,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatPayeeLabel(t['payee'], maxLen: 80),
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (category != null)
                          '$categoryIcon $category'
                        else
                          'No category yet',
                        if (t['accountName'] != null) '${t['accountName']}',
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (needsReview) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.orange.shade200),
                        ),
                        child: Text(
                          'Tap to choose a category',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: Colors.orange.shade900),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${debit ? '−' : '+'}${formatInr(t['amount'])}',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: debit
                          ? const Color(0xFFC2410C)
                          : const Color(0xFF15803D),
                    ),
                  ),
                  if (onDelete != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      tooltip: 'Remove this transaction',
                      onPressed: onDelete,
                      icon: Icon(
                        Icons.delete_outline,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _monthShort(String mm) {
    const names = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final i = int.tryParse(mm) ?? 0;
    return i >= 1 && i <= 12 ? names[i] : mm;
  }
}
