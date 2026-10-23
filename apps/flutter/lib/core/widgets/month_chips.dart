import 'package:flutter/material.dart';

/// Quick month switcher from API `activeMonths` or manual pick.
class MonthChipBar extends StatelessWidget {
  const MonthChipBar({
    super.key,
    required this.selectedMonth,
    required this.onSelected,
    this.activeMonths = const [],
    this.onPickCustom,
  });

  final String selectedMonth;
  final ValueChanged<String> onSelected;
  final List<dynamic> activeMonths;
  final VoidCallback? onPickCustom;

  @override
  Widget build(BuildContext context) {
    final chips = <String>{selectedMonth};
    for (final m in activeMonths) {
      if (m is Map && m['month'] is String) chips.add(m['month'] as String);
    }
    final sorted = chips.toList()..sort((a, b) => b.compareTo(a));

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final m in sorted.take(6))
          FilterChip(
            label: Text(_label(m)),
            selected: m == selectedMonth,
            onSelected: (_) => onSelected(m),
          ),
        if (onPickCustom != null)
          ActionChip(
            avatar: const Icon(Icons.calendar_month, size: 18),
            label: const Text('Other month…'),
            onPressed: onPickCustom,
          ),
      ],
    );
  }

  static String formatMonthLabel(String yyyyMm) => _label(yyyyMm);

  static String _label(String yyyyMm) {
    final p = yyyyMm.split('-');
    if (p.length != 2) return yyyyMm;
    const names = ['', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final mi = int.tryParse(p[1]) ?? 0;
    return mi >= 1 && mi <= 12 ? '${names[mi]} ${p[0]}' : yyyyMm;
  }
}
