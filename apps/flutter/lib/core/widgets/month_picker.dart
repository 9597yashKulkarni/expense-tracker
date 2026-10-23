import 'package:flutter/material.dart';

import 'month_chips.dart';

/// Opens a month-only picker (year + month). Returns `yyyy-MM` or null.
Future<String?> showMonthPickerDialog(
  BuildContext context, {
  required String initialMonthKey,
  int firstYear = 2020,
  int lastYear = 2030,
}) async {
  final parts = initialMonthKey.split('-');
  var year = int.tryParse(parts.first) ?? DateTime.now().year;
  var month =
      int.tryParse(parts.length > 1 ? parts[1] : '') ?? DateTime.now().month;

  return showDialog<String>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setState) {
          return AlertDialog(
            title: const Text('Choose month'),
            content: SizedBox(
              width: 320,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Overview, budgets, and transaction lists use a whole calendar month — not a single day.',
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<int>(
                    initialValue: year.clamp(firstYear, lastYear),
                    decoration: const InputDecoration(labelText: 'Year'),
                    items: [
                      for (var y = lastYear; y >= firstYear; y--)
                        DropdownMenuItem(value: y, child: Text('$y')),
                    ],
                    onChanged: (y) {
                      if (y != null) setState(() => year = y);
                    },
                  ),
                  const SizedBox(height: 16),
                  Text('Month', style: Theme.of(ctx).textTheme.labelLarge),
                  const SizedBox(height: 8),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 2.4,
                    children: [
                      for (var m = 1; m <= 12; m++)
                        FilledButton.tonal(
                          onPressed: () => setState(() => month = m),
                          style: FilledButton.styleFrom(
                            backgroundColor: m == month
                                ? Theme.of(ctx).colorScheme.primaryContainer
                                : null,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                          ),
                          child: Text(
                            _shortMonth(m),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: m == month
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.pop(
                    ctx,
                    '$year-${month.toString().padLeft(2, '0')}',
                  );
                },
                child: Text(
                  'Use ${MonthChipBar.formatMonthLabel('$year-${month.toString().padLeft(2, '0')}')}',
                ),
              ),
            ],
          );
        },
      );
    },
  );
}

String _shortMonth(int m) {
  const names = [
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
  return names[m - 1];
}
