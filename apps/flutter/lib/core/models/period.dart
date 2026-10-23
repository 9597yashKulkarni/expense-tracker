import '../utils/format_inr.dart';

enum PeriodKind { month, year, all }

/// Time range used by the overview and transaction list: one calendar month, one calendar year,
/// or everything ("till date"). Mirrors `resolvePeriod` in the API.
class Period {
  const Period._(this.kind, this.month, this.year);

  factory Period.month(String yyyyMm) =>
      Period._(PeriodKind.month, yyyyMm, yyyyMm.substring(0, 4));
  factory Period.year(String yyyy) => Period._(PeriodKind.year, null, yyyy);
  const Period.all() : this._(PeriodKind.all, null, null);

  factory Period.currentMonth() => Period.month(currentMonthKey());

  factory Period.fromQuery(Map<String, String> q) {
    final month = q['month'];
    final year = q['year'];
    switch (q['period']) {
      case 'all':
        return const Period.all();
      case 'year':
        if (year != null && year.length == 4) return Period.year(year);
        if (month != null && month.length == 7) {
          return Period.year(month.substring(0, 4));
        }
        return Period.year(DateTime.now().year.toString());
      default:
        if (month != null && RegExp(r'^\d{4}-\d{2}$').hasMatch(month)) {
          return Period.month(month);
        }
        if (year != null && year.length == 4) return Period.year(year);
        return Period.currentMonth();
    }
  }

  final PeriodKind kind;
  final String? month;
  final String? year;

  Map<String, String> toParams() {
    switch (kind) {
      case PeriodKind.month:
        return {'period': 'month', 'month': month!};
      case PeriodKind.year:
        return {'period': 'year', 'year': year!};
      case PeriodKind.all:
        return {'period': 'all'};
    }
  }

  String toQuery() => toParams().entries
      .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
      .join('&');

  /// Short phrase for headings, e.g. "Oct 2026", "2026", "all time".
  String get label {
    switch (kind) {
      case PeriodKind.month:
        return formatMonthKey(month!);
      case PeriodKind.year:
        return year!;
      case PeriodKind.all:
        return 'all time';
    }
  }

  Period switchTo(
    PeriodKind target, {
    String? latestMonth,
    String? latestYear,
  }) {
    if (target == kind) return this;
    switch (target) {
      case PeriodKind.month:
        if (kind == PeriodKind.year &&
            year == currentMonthKey().substring(0, 4)) {
          return Period.currentMonth();
        }
        return Period.month(latestMonth ?? currentMonthKey());
      case PeriodKind.year:
        return Period.year(
          month?.substring(0, 4) ??
              latestYear ??
              DateTime.now().year.toString(),
        );
      case PeriodKind.all:
        return const Period.all();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is Period &&
      other.kind == kind &&
      other.month == month &&
      other.year == year;

  @override
  int get hashCode => Object.hash(kind, month, year);
}

String formatMonthKey(String yyyyMm) {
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
