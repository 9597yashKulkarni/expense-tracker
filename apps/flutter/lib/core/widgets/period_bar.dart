import 'package:flutter/material.dart';

import '../models/period.dart';
import '../theme/spacing.dart';
import '../utils/format_inr.dart';
import 'month_picker.dart';

/// Time-range switcher: Month / Year / All time, with quick chips for months or years that have data.
class PeriodBar extends StatelessWidget {
  const PeriodBar({
    super.key,
    required this.period,
    required this.onChanged,
    this.availableMonths = const [],
    this.availableYears = const [],
  });

  final Period period;
  final ValueChanged<Period> onChanged;
  final List<dynamic> availableMonths;
  final List<dynamic> availableYears;

  String? get _latestMonth {
    for (final m in availableMonths) {
      if (m is Map && m['month'] is String) return m['month'] as String;
    }
    return null;
  }

  String? get _latestYear =>
      availableYears.isNotEmpty ? availableYears.first.toString() : null;

  Future<void> _pickOtherMonth(BuildContext context) async {
    final picked = await showMonthPickerDialog(
      context,
      initialMonthKey: period.month ?? currentMonthKey(),
    );
    if (picked != null) onChanged(Period.month(picked));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Time range',
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            SegmentedButton<PeriodKind>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: PeriodKind.month, label: Text('Month', maxLines: 1, softWrap: false)),
                ButtonSegment(value: PeriodKind.year, label: Text('Year', maxLines: 1, softWrap: false)),
                ButtonSegment(value: PeriodKind.all, label: Text('All time', maxLines: 1, softWrap: false)),
              ],
              selected: {period.kind},
              onSelectionChanged: (s) => onChanged(
                period.switchTo(
                  s.first,
                  latestMonth: _latestMonth,
                  latestYear: _latestYear,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: kSpaceTight),
        if (period.kind == PeriodKind.month) _monthChips(context),
        if (period.kind == PeriodKind.year) _yearChips(context),
        if (period.kind == PeriodKind.all)
          Text(
            'Everything you have imported, from your first transaction until today.',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Showing: ${_headline()}',
            style: textTheme.labelMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  String _headline() {
    switch (period.kind) {
      case PeriodKind.month:
        return '${formatMonthKey(period.month!)} (whole month)';
      case PeriodKind.year:
        return 'Jan–Dec ${period.year}';
      case PeriodKind.all:
        return 'All time (till date)';
    }
  }

  Widget _monthChips(BuildContext context) {
    final chips = <String>{period.month!};
    for (final m in availableMonths) {
      if (m is Map && m['month'] is String) chips.add(m['month'] as String);
    }
    final sorted = chips.toList()..sort((a, b) => b.compareTo(a));
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final m in sorted.take(8))
          FilterChip(
            label: Text(formatMonthKey(m)),
            selected: m == period.month,
            onSelected: (_) => onChanged(Period.month(m)),
            showCheckmark: false,
          ),
        ActionChip(
          avatar: const Icon(Icons.calendar_month, size: 18),
          label: const Text('Choose another month…'),
          onPressed: () => _pickOtherMonth(context),
        ),
      ],
    );
  }

  Widget _yearChips(BuildContext context) {
    final years = <String>{
      period.year!,
      ...availableYears.map((y) => y.toString()),
    }.toList()..sort((a, b) => b.compareTo(a));
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final y in years)
          FilterChip(
            label: Text(y),
            selected: y == period.year,
            onSelected: (_) => onChanged(Period.year(y)),
            showCheckmark: false,
          ),
      ],
    );
  }
}
