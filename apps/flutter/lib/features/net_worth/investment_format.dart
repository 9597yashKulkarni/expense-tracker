import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/utils/json_parse.dart';

const kGainColor = Color(0xFF15803D);
const kLossColor = Color(0xFFB91C1C);

const kHoldingTypes = ['mutual_fund', 'stock', 'etf', 'bond', 'other'];

String holdingTypeLabel(String? type, {bool plural = false}) {
  switch (type) {
    case 'mutual_fund':
      return plural ? 'Mutual funds' : 'Mutual fund';
    case 'stock':
      return plural ? 'Stocks' : 'Stock';
    case 'etf':
      return plural ? 'ETFs' : 'ETF';
    case 'bond':
      return plural ? 'Bonds' : 'Bond';
    default:
      return plural ? 'Other' : 'Other';
  }
}

IconData holdingTypeIcon(String? type) {
  switch (type) {
    case 'mutual_fund':
      return Icons.pie_chart_outline;
    case 'stock':
      return Icons.show_chart;
    case 'etf':
      return Icons.stacked_bar_chart;
    case 'bond':
      return Icons.account_balance_outlined;
    default:
      return Icons.category_outlined;
  }
}

Color holdingTypeColor(String? type) {
  switch (type) {
    case 'mutual_fund':
      return const Color(0xFF0D9488);
    case 'stock':
      return const Color(0xFF4F46E5);
    case 'etf':
      return const Color(0xFFF59E0B);
    case 'bond':
      return const Color(0xFF0EA5E9);
    default:
      return const Color(0xFF94A3B8);
  }
}

final _units = NumberFormat('#,##,##0.###', 'en_IN');
final _price = NumberFormat('#,##,##0.00##', 'en_IN');
final _percent = NumberFormat('0.0#', 'en_IN');

String formatUnits(dynamic value) => _units.format(asNum(value));

String formatPrice(dynamic value) => '₹${_price.format(asNum(value))}';

/// "+12.4%" / "-3.1%".
String formatPercent(num value) {
  final text = _percent.format(value.abs());
  return '${value < 0 ? '-' : '+'}$text%';
}

/// Rupee amount with an explicit sign for gains/losses.
String signedInr(num value, String Function(dynamic) inr) {
  if (value == 0) return inr(0);
  return '${value < 0 ? '-' : '+'}${inr(value.abs())}';
}

DateTime? parseDay(dynamic value) {
  if (value == null) return null;
  final s = value.toString();
  if (s.length < 10) return null;
  return DateTime.tryParse(s.substring(0, 10));
}

String formatDay(dynamic value) {
  final d = parseDay(value);
  return d == null ? '-' : DateFormat('d MMM yyyy').format(d);
}

String formatDateTime(dynamic value) {
  if (value == null) return '-';
  final d = DateTime.tryParse(value.toString())?.toLocal();
  return d == null ? '-' : DateFormat('d MMM, h:mm a').format(d);
}

/// Whole days between a price date and today (null if unknown).
int? priceAgeDays(dynamic value) {
  final d = parseDay(value);
  if (d == null) return null;
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day).difference(d).inDays;
}

String priceSourceLabel(String? source) {
  switch (source) {
    case 'amfi':
      return 'AMFI';
    case 'import':
      return 'statement';
    case 'manual':
      return 'entered by you';
    default:
      return '';
  }
}
