import 'package:flutter/material.dart';

/// Column guide shown above the ledger table.
class TransactionColumnGuide extends StatelessWidget {
  const TransactionColumnGuide({super.key});

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('How to read this list', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Text(
              'Each row is money in or out of a bank account. '
              'Categories power your budget and “spend by category” charts — '
              'imports start as “needs a category” until you confirm or we auto-match a rule.',
              style: style,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _LegendItem(label: 'When', hint: 'Date the bank booked the txn'),
                _LegendItem(label: 'Description', hint: 'Merchant / UPI name from statement'),
                _LegendItem(label: 'Account', hint: 'Which wallet or bank account'),
                _LegendItem(label: 'Budget category', hint: 'Where it counts in your budget'),
                _LegendItem(label: 'Amount', hint: 'Red = spent, green = received'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.label, required this.hint});

  final String label;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: hint,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 4),
          Icon(Icons.info_outline, size: 14, color: Theme.of(context).colorScheme.outline),
        ],
      ),
    );
  }
}

class ReviewQueueBanner extends StatelessWidget {
  const ReviewQueueBanner({
    super.key,
    required this.count,
    required this.onShowQueue,
    required this.onAutoCategorise,
    this.busy = false,
  });

  final int count;
  final VoidCallback onShowQueue;
  final VoidCallback onAutoCategorise;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Card(
      color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.35),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.flag_outlined, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$count transaction${count == 1 ? '' : 's'} need a budget category',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'After a PDF import we don’t know your personal labels yet. '
              'Assign a category (or turn on “remember for similar descriptions”) so budgets and dashboards stay meaningful. '
              'You can also run auto-match for common merchants.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(onPressed: onShowQueue, child: const Text('Show these only')),
                OutlinedButton(
                  onPressed: busy ? null : onAutoCategorise,
                  child: Text(busy ? 'Matching…' : 'Auto-match categories'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

DataColumn txnColumn(String label, String tooltip) {
  return DataColumn(
    label: Tooltip(
      message: tooltip,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label),
          const SizedBox(width: 4),
          const Icon(Icons.info_outline, size: 14),
        ],
      ),
    ),
  );
}

String directionLabel(String direction) => direction == 'credit' ? 'Received' : 'Spent';
