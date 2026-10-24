String formatDmy(dynamic value) {
  final parts = '$value'.split('T').first.split('-');
  if (parts.length != 3) return '$value';
  return '${parts[2]}-${parts[1]}-${parts[0]}';
}
