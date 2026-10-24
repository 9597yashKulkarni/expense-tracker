const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String formatDmy(dynamic value) {
  final parts = '$value'.split('T').first.split('-');
  final m = parts.length == 3 ? int.tryParse(parts[1]) : null;
  if (m == null || m < 1 || m > 12) return '$value';
  return '${parts[2]}-${_months[m - 1]}-${parts[0]}';
}
