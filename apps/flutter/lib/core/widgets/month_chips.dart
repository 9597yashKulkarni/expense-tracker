import 'package:flutter/material.dart';

import '../theme/spacing.dart';
import 'month_picker.dart';

/// Month switcher: quick chips from imported data + month-only picker (no day calendar).
class MonthChipBar extends StatelessWidget {
  const MonthChipBar({
    super.key,
    required this.selectedMonth,
    required this.onSelected,
    this.activeMonths = const [],
    this.showPickOther = true,
  });

  final String selectedMonth;
  final ValueChanged<String> onSelected;
  final List<dynamic> activeMonths;
  final bool showPickOther;

  Future<void> _pickOther(BuildContext context) async {
    final picked = await showMonthPickerDialog(
      context,
      initialMonthKey: selectedMonth,
    );
    if (picked != null) onSelected(picked);
  }

  @override
  Widget build(BuildContext context) {
    final chips = <String>{selectedMonth};
    for (final m in activeMonths) {
      if (m is Map && m['month'] is String) chips.add(m['month'] as String);
    }
    final sorted = chips.toList()..sort((a, b) => b.compareTo(a));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Viewing month',
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          'Tap a month that has bank activity. Charts and lists below use this month only.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: kSpaceTight),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final m in sorted.take(8))
              FilterChip(
                label: Text(_label(m)),
                selected: m == selectedMonth,
                onSelected: (_) => onSelected(m),
                showCheckmark: false,
              ),
            if (showPickOther)
              ActionChip(
                avatar: const Icon(Icons.calendar_month, size: 18),
                label: const Text('Choose another month…'),
                onPressed: () => _pickOther(context),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Selected: ${formatMonthLabel(selectedMonth)}',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  static String formatMonthLabel(String yyyyMm) => _label(yyyyMm);

  static String _label(String yyyyMm) {
    final p = yyyyMm.split('-');
    if (p.length != 2) return yyyyMm;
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
    final mi = int.tryParse(p[1]) ?? 0;
    return mi >= 1 && mi <= 12 ? '${names[mi]} ${p[0]}' : yyyyMm;
  }
}
