import 'package:flutter/material.dart';

/// Phone header action: one "Add" button that opens the import, manual-add
/// and transfer-review actions, instead of three buttons in a row.
class AddMenu extends StatelessWidget {
  const AddMenu({
    super.key,
    required this.onAddManual,
    required this.onImport,
    required this.onReviewTransfers,
  });

  final VoidCallback onAddManual;
  final VoidCallback onImport;
  final VoidCallback onReviewTransfers;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      tooltip: 'Add or import',
      onSelected: (v) {
        switch (v) {
          case 'add':
            onAddManual();
          case 'import':
            onImport();
          case 'transfers':
            onReviewTransfers();
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'add', child: Text('Add transaction')),
        PopupMenuItem(value: 'import', child: Text('Import bank statement')),
        PopupMenuItem(value: 'transfers', child: Text('Review possible transfers')),
      ],
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.primary,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add, size: 18, color: scheme.onPrimary),
              const SizedBox(width: 4),
              Text(
                'Add',
                style: TextStyle(color: scheme.onPrimary, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
