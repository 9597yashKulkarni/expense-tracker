import 'package:flutter/material.dart';

import '../utils/display_text.dart';
import '../utils/format_date.dart';
import '../utils/format_inr.dart';

class TransactionRowCard extends StatelessWidget {
  const TransactionRowCard({
    super.key,
    required this.transaction,
    required this.onTap,
    this.onDelete,
    this.onToggleTransfer,
    this.onLinkTransfer,
    this.onTogglePersonal,
  });

  final Map<String, dynamic> transaction;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final VoidCallback? onToggleTransfer;
  final VoidCallback? onLinkTransfer;
  final VoidCallback? onTogglePersonal;

  @override
  Widget build(BuildContext context) {
    final t = transaction;
    final debit = t['direction'] == 'debit';
    final needsReview = t['needsReview'] == true;
    final isTransfer = t['isTransfer'] == true;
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
                    if (t['isPersonal'] == true) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.lock_outline, size: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Text('Personal - not in household',
                                style: Theme.of(context).textTheme.labelSmall),
                          ],
                        ),
                      ),
                    ],
                    if (isTransfer) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.blue.shade200),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.swap_horiz, size: 14, color: Colors.blue.shade900),
                            const SizedBox(width: 4),
                            Text(
                              t['transferPartner'] != null ? 'Transfer' : 'Transfer (unlinked)',
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.blue.shade900),
                            ),
                          ],
                        ),
                      ),
                      if (t['transferPartner'] is Map)
                        Text(
                          'Linked: ${_partnerLabel(t['transferPartner'] as Map)} on ${formatDmy((t['transferPartner'] as Map)['bookedAt'])}',
                          style: Theme.of(context).textTheme.labelSmall,
                        )
                      else if (onLinkTransfer != null)
                        InkWell(
                          onTap: onLinkTransfer,
                          child: Text(
                            'Unlinked transfer - Link',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: Theme.of(context).colorScheme.primary,
                                  decoration: TextDecoration.underline,
                                ),
                          ),
                        ),
                        ],
                      ),
                    ],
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
                  if (onTogglePersonal != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      tooltip: t['isPersonal'] == true
                          ? 'Include in household views'
                          : 'Mark as personal (not household)',
                      onPressed: onTogglePersonal,
                      icon: Icon(
                        t['isPersonal'] == true ? Icons.person : Icons.person_outline,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  if (onToggleTransfer != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 20,
                      tooltip: isTransfer
                          ? 'Not a transfer - count it as normal spending/income'
                          : 'Mark as transfer between my own accounts',
                      onPressed: onToggleTransfer,
                      icon: Icon(
                        Icons.swap_horiz,
                        color: isTransfer ? Colors.blue.shade700 : Theme.of(context).colorScheme.outline,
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

String _partnerLabel(Map p) {
  final owner = p['ownerName'];
  return owner == null ? '${p['accountName']}' : '${p['accountName']} ($owner)';
}
