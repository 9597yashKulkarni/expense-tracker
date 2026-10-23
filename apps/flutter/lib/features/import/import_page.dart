import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/csv_statement_parser.dart';

class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  List<dynamic> _accounts = [];
  String? _accountId;
  bool _incremental = true;
  String? _fileName;
  List<Map<String, dynamic>> _preview = [];
  String? _error;
  bool _busy = false;
  Map<String, dynamic>? _result;

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  Future<void> _loadAccounts() async {
    final list = await context.read<ApiClient>().getList('/accounts');
    setState(() {
      _accounts = list.where((a) => a['purpose'] == 'expense').toList();
      if (_accounts.isNotEmpty) _accountId = _accounts.first['id'] as String;
    });
  }

  Future<void> _pickFile() async {
    setState(() {
      _error = null;
      _result = null;
    });
    final pick = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['csv', 'txt'],
      withData: true,
    );
    if (pick == null || pick.files.isEmpty) return;
    final file = pick.files.first;
    final bytes = file.bytes;
    if (bytes == null) {
      setState(() => _error = 'Could not read file bytes');
      return;
    }
    try {
      final text = utf8.decode(bytes);
      final rows = CsvStatementParser.parse(text);
      setState(() {
        _fileName = file.name;
        _preview = rows;
      });
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _upload() async {
    if (_accountId == null || _preview.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await context.read<ApiClient>().post('/imports/statement', {
        'accountId': _accountId,
        'incremental': _incremental,
        'rows': _preview,
      });
      setState(() => _result = res);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Import statement', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(
            'Upload CSV with columns: date, amount, payee (or description). Optional: direction, note.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    value: _accountId,
                    decoration: const InputDecoration(labelText: 'Target account'),
                    items: [
                      for (final a in _accounts)
                        DropdownMenuItem(value: a['id'] as String, child: Text(a['name'] as String)),
                    ],
                    onChanged: (v) => setState(() => _accountId = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Incremental import'),
                    subtitle: const Text('Skip rows up to last imported entry on this account'),
                    value: _incremental,
                    onChanged: (v) => setState(() => _incremental = v),
                  ),
                  OutlinedButton.icon(onPressed: _pickFile, icon: const Icon(Icons.upload_file), label: Text(_fileName ?? 'Choose CSV')),
                  if (_preview.isNotEmpty) Text('${_preview.length} rows parsed', style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _busy || _preview.isEmpty ? null : _upload,
                    child: Text(_busy ? 'Importing…' : 'Import'),
                  ),
                ],
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          if (_result != null) ...[
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                title: const Text('Import complete'),
                subtitle: Text(
                  'Inserted ${_result!['inserted']}, duplicates ${_result!['duplicates']}, '
                  'skipped watermark ${_result!['skippedBeforeWatermark']}, '
                  'needs review ${_result!['needsReview']}',
                ),
              ),
            ),
          ],
          if (_preview.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Preview (first 5)', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            ..._preview.take(5).map(
                  (r) => Text('${r['bookedAt']} · ${r['direction']} · ${r['amount']} · ${r['payee'] ?? ''}'),
                ),
          ],
        ],
      ),
    );
  }
}
