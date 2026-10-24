import 'package:flutter/material.dart';

/// Compact banner when uncategorised imports remain.
class ReviewQueueBanner extends StatelessWidget {
  const ReviewQueueBanner({
    super.key,
    required this.count,
    required this.onShowQueue,
    required this.onAutoCategorise,
    this.onReviewByMerchant,
    this.busy = false,
  });

  final int count;
  final VoidCallback onShowQueue;
  final VoidCallback onAutoCategorise;
  final VoidCallback? onReviewByMerchant;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.only(bottom: 20),
      color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '$count need a category',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              'Imports don’t know your budget labels until you confirm once (or auto-match).',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (onReviewByMerchant != null)
                  FilledButton.icon(
                    onPressed: onReviewByMerchant,
                    icon: const Icon(Icons.bolt, size: 18),
                    label: const Text('Review by merchant (fastest)'),
                  ),
                OutlinedButton(
                  onPressed: onShowQueue,
                  child: const Text('Show uncategorised list'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : onAutoCategorise,
                  child: Text(busy ? 'Applying rules…' : 'Apply saved category rules'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String directionLabel(String direction) => direction == 'credit' ? 'Received' : 'Spent';
