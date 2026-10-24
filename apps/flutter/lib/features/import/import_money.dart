import 'package:intl/intl.dart';

final _whole = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 0,
);
final _paise = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 2,
);

/// Rupees with paise only when the amount has them (corrections often differ by a few paise).
String formatMoney(dynamic value) {
  final n = value is num ? value : num.tryParse('$value') ?? 0;
  final hasPaise = ((n.abs() * 100).round() % 100) != 0;
  return (hasPaise ? _paise : _whole).format(n);
}

/// "2026-06-06" -> "6 Jun 2026".
String formatIsoDate(dynamic iso) {
  final s = '$iso';
  final d = DateTime.tryParse(s);
  if (d == null) return s;
  return DateFormat('d MMM yyyy').format(d);
}
