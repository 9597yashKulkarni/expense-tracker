/// Collapse PDF/email noise and keep table cells readable (avoids one-letter-per-line wrap).
String formatPayeeLabel(Object? raw, {int maxLen = 72}) {
  if (raw == null) return '—';
  var s = raw
      .toString()
      .replaceAll(RegExp(r'[\n\r\t]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (s.isEmpty) return '—';
  if (s.length > maxLen) s = '${s.substring(0, maxLen - 1)}…';
  return s;
}
