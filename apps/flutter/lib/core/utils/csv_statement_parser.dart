/// Parses a simple bank-export CSV for statement import.
///
/// Expected header (case-insensitive): date, amount, direction, payee, note
/// Direction optional — negative amount → debit, positive → credit.
class CsvStatementParser {
  static List<Map<String, dynamic>> parse(String text) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) return [];

    final header = _splitLine(
      lines.first,
    ).map((h) => h.toLowerCase().trim()).toList();
    final dateIdx = header.indexOf('date');
    final amountIdx = header.indexOf('amount');
    if (dateIdx < 0 || amountIdx < 0) {
      throw FormatException('CSV must include date and amount columns');
    }
    final dirIdx = header.indexOf('direction');
    final noteIdx = header.indexOf('note');
    var descIdx = header.indexOf('payee');
    if (descIdx < 0) descIdx = header.indexOf('description');

    final rows = <Map<String, dynamic>>[];
    for (var i = 1; i < lines.length; i++) {
      final cols = _splitLine(lines[i]);
      if (cols.length <= amountIdx) continue;
      final dateRaw = cols[dateIdx].trim();
      final bookedAt = _normalizeDate(dateRaw);
      if (bookedAt == null) continue;

      final amountRaw = cols[amountIdx].replaceAll(',', '').trim();
      var amount = double.tryParse(amountRaw);
      if (amount == null) continue;
      amount = amount.abs();

      var direction = 'debit';
      if (dirIdx >= 0 && cols.length > dirIdx) {
        final d = cols[dirIdx].toLowerCase();
        if (d.startsWith('c') || d == 'in' || d == 'income') {
          direction = 'credit';
        }
      } else if (double.tryParse(cols[amountIdx].replaceAll(',', '')) != null &&
          cols[amountIdx].contains('-')) {
        direction = 'debit';
      } else if (cols[amountIdx].trim().startsWith('-')) {
        direction = 'debit';
      } else if (cols[amountIdx].trim().startsWith('+')) {
        direction = 'credit';
      }

      final payee = descIdx >= 0 && cols.length > descIdx
          ? cols[descIdx].trim()
          : null;
      final note = noteIdx >= 0 && cols.length > noteIdx
          ? cols[noteIdx].trim()
          : null;

      rows.add({
        'bookedAt': bookedAt,
        'amount': amount,
        'direction': direction,
        if (payee != null && payee.isNotEmpty) 'payee': payee,
        if (note != null && note.isNotEmpty) 'note': note,
      });
    }
    return rows;
  }

  static List<String> _splitLine(String line) {
    if (line.contains('"')) {
      return RegExp(r'''("([^"]|"")*"|[^,]+)''')
          .allMatches(line)
          .map((m) => m.group(0)!.replaceAll('"', '').trim())
          .toList();
    }
    return line.split(',');
  }

  static String? _normalizeDate(String raw) {
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) return raw;
    final parts = raw.split(RegExp(r'[/-]'));
    if (parts.length == 3) {
      if (parts[0].length == 4) {
        return '${parts[0]}-${parts[1].padLeft(2, '0')}-${parts[2].padLeft(2, '0')}';
      }
      if (parts[2].length == 4) {
        return '${parts[2]}-${parts[1].padLeft(2, '0')}-${parts[0].padLeft(2, '0')}';
      }
    }
    return null;
  }
}
