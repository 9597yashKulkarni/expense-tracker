import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Column matches the user made, kept on this device per set of column titles.
class SavedColumns {
  static String? _key(Map<String, dynamic> table) {
    final titles = (table['titles'] as List).map((t) => '$t'.trim()).toList();
    // Without titles two different banks would look the same.
    if (titles.every((t) => t.isEmpty)) return null;
    return 'statement_columns:${jsonEncode(titles)}';
  }

  static Future<Map<String, int>?> load(Map<String, dynamic> table) async {
    final key = _key(table);
    if (key == null) return null;
    final saved = (await SharedPreferences.getInstance()).getString(key);
    return saved == null
        ? null
        : (jsonDecode(saved) as Map).cast<String, int>();
  }

  static Future<void> save(
    Map<String, dynamic> table,
    Map<String, int> columns,
  ) async {
    final key = _key(table);
    if (key == null) return;
    await (await SharedPreferences.getInstance()).setString(
      key,
      jsonEncode(columns),
    );
  }
}

/// Lets the user say what each column of an unfamiliar statement holds.
class ColumnMatcher extends StatefulWidget {
  const ColumnMatcher({
    super.key,
    required this.table,
    required this.initial,
    required this.busy,
    required this.onApply,
  });

  /// `{titles, sample, columns}` from the API.
  final Map<String, dynamic> table;
  final Map<String, int> initial;
  final bool busy;
  final void Function(Map<String, int> columns) onApply;

  @override
  State<ColumnMatcher> createState() => _ColumnMatcherState();
}

class _ColumnMatcherState extends State<ColumnMatcher> {
  static const _roles = {
    'date': 'Date',
    'payee': 'Payee / description',
    'withdrawal': 'Money out (debit)',
    'deposit': 'Money in (credit)',
    'amount': 'Amount (in or out)',
    'direction': 'Dr / Cr marker',
    'balance': 'Balance',
  };

  late final Map<int, String> _chosen = {
    for (final e in widget.initial.entries)
      if (_roles.containsKey(e.key)) e.value: e.key,
  };

  bool get _ready {
    final roles = _chosen.values.toSet();
    return roles.contains('date') &&
        roles.any((r) => const {'withdrawal', 'deposit', 'amount'}.contains(r));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final titles = widget.table['titles'] as List;
    final sample = (widget.table['sample'] as List).cast<List>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'What does each column hold?',
              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              'Choose the date and at least one amount column. Add the balance if there is one, so amounts can be checked.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 20,
                headingRowHeight: 84,
                columns: [
                  for (var i = 0; i < titles.length; i++)
                    DataColumn(label: _picker(i, '${titles[i]}')),
                ],
                rows: [
                  for (final r in sample)
                    DataRow(
                      cells: [
                        for (final c in r)
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Text(
                                '$c',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: widget.busy || !_ready
                  ? null
                  : () => widget.onApply({
                      for (final e in _chosen.entries) e.value: e.key,
                    }),
              icon: const Icon(Icons.table_chart_outlined, size: 18),
              label: const Text('Read the file with these columns'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _picker(int i, String title) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title.isEmpty ? 'Column ${i + 1}' : title),
        DropdownButton<String?>(
          value: _chosen[i],
          isDense: true,
          items: [
            const DropdownMenuItem(value: null, child: Text('Ignore')),
            for (final e in _roles.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: (role) => setState(() {
            _chosen.remove(i);
            if (role == null) return;
            _chosen.removeWhere((_, r) => r == role);
            _chosen[i] = role;
          }),
        ),
      ],
    );
  }
}
