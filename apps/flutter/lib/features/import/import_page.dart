import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/csv_statement_parser.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/page_header.dart';
import 'parse_summary_card.dart';
import 'reparse_section.dart';

class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  List<dynamic> _accounts = [];
  String? _accountId;
  bool _incremental = true;
  bool _replace = false;
  String? _fileName;
  List<int>? _pickedBytes;
  List<Map<String, dynamic>> _preview = [];
  String? _error;
  bool _busy = false;
  Map<String, dynamic>? _result;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
    _loadAccounts();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    final list = await context.read<ApiClient>().getList('/accounts');
    setState(() {
      _accounts = list.where((a) => a['purpose'] == 'expense').toList();
      if (_accounts.isNotEmpty) _accountId = _accounts.first['id'] as String;
    });
  }

  bool _usesServerParser(String lowerName) =>
      lowerName.endsWith('.pdf') ||
      lowerName.endsWith('.xlsx') ||
      lowerName.endsWith('.xls') ||
      lowerName.endsWith('.csv');

  String _endpointFor(String fileName) =>
      fileName.toLowerCase().endsWith('.pdf')
      ? '/imports/statement/pdf'
      : '/imports/statement/excel';

  Future<void> _pickFile() async {
    setState(() {
      _error = null;
      _result = null;
      _preview = [];
    });
    final pick = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['csv', 'txt', 'xlsx', 'xls', 'pdf'],
      withData: true,
    );
    if (pick == null || pick.files.isEmpty) return;
    final file = pick.files.first;
    final bytes = file.bytes;
    if (bytes == null) {
      setState(() => _error = 'Could not read file bytes');
      return;
    }
    final name = file.name.toLowerCase();
    setState(() {
      _fileName = file.name;
      _pickedBytes = bytes;
    });

    try {
      if (_usesServerParser(name)) {
        await _previewUpload(bytes, file.name, dryRun: true);
      } else {
        final text = utf8.decode(bytes);
        final rows = CsvStatementParser.parse(text);
        setState(() => _preview = rows);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  Future<void> _previewUpload(
    List<int> bytes,
    String fileName, {
    required bool dryRun,
  }) async {
    if (_accountId == null) return;
    final api = context.read<ApiClient>();
    final endpoint = _endpointFor(fileName);
    final res = await api.uploadStatementFile(
      endpoint: endpoint,
      fileName: fileName,
      bytes: bytes,
      accountId: _accountId!,
      incremental: _incremental,
      replace: _replace,
      dryRun: dryRun,
    );
    final rows = (res['rows'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    setState(() {
      _preview = rows;
      if (dryRun) _result = res;
    });
  }

  Future<void> _uploadFile() async {
    if (_accountId == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = context.read<ApiClient>();
      Map<String, dynamic> res;
      final name = (_fileName ?? '').toLowerCase();
      if (_usesServerParser(name)) {
        if (_pickedBytes == null || _fileName == null) {
          throw ApiException('Choose a file first');
        }
        res = await api.uploadStatementFile(
          endpoint: _endpointFor(name),
          fileName: _fileName!,
          bytes: _pickedBytes!,
          accountId: _accountId!,
          incremental: _incremental,
          replace: _replace,
        );
      } else if (_preview.isNotEmpty) {
        res = await api.post('/imports/statement', {
          'accountId': _accountId,
          'incremental': _incremental,
          'rows': _preview,
        });
      } else {
        throw ApiException('Choose a CSV, Excel, or PDF file first');
      }
      setState(() => _result = res);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported ${res['inserted'] ?? 0} new rows')),
        );
      }
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _busy = false);
    }
  }

  bool get _onReparseTab => _tabs.index == 1;

  @override
  Widget build(BuildContext context) {
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeader(
            title: 'Import',
            subtitle: 'Upload a bank statement. Transactions appear under Transactions after import.',
          ),
          Card(
            child: TabBar(
              controller: _tabs,
              tabs: const [
                Tab(
                  text: 'Bank statement',
                  height: 48,
                  icon: Icon(Icons.upload_file_outlined),
                ),
                Tab(
                  text: 'Re-check',
                  height: 48,
                  icon: Icon(Icons.fact_check_outlined),
                ),
              ],
            ),
          ),
          const SizedBox(height: kSpaceBlock),
          if (!_onReparseTab) ...[
            _accountPicker(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Skip duplicates'),
              subtitle: const Text('Don’t add transactions that are already in this account'),
              value: _incremental && !_replace,
              onChanged: _replace
                  ? null
                  : (v) => setState(() => _incremental = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Replace earlier import for these dates'),
              subtitle: const Text(
                'Use this only to fix an earlier import that read amounts wrongly. Categories are kept.',
              ),
              value: _replace,
              onChanged: (v) => setState(() => _replace = v),
            ),
          ],
          if (_error != null && !_onReparseTab)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_result != null && !_onReparseTab) ...[
            _resultCard(),
            const SizedBox(height: 12),
          ],
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _filesTab(),
                ReparseSection(
                  accounts: _accounts,
                  initialAccountId: _accountId,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountPicker() {
    return DropdownButtonFormField<String>(
      key: ValueKey(_accountId),
      initialValue: _accountId,
      decoration: const InputDecoration(labelText: 'Import into account'),
      items: [
        for (final a in _accounts)
          DropdownMenuItem(
            value: a['id'] as String,
            child: Text(a['name'] as String),
          ),
      ],
      onChanged: (v) => setState(() => _accountId = v),
    );
  }

  Widget _filesTab() {
    return ListView(
      children: [
        if (_result?['summary'] is Map) ...[
          ParseSummaryCard(
            summary: Map<String, dynamic>.from(_result!['summary'] as Map),
            parsedCount: _preview.length,
          ),
          const SizedBox(height: 12),
        ],
        _UploadDropCard(
          fileName: _fileName,
          rowCount: _preview.length,
          busy: _busy,
          onPick: _pickFile,
          onImport: _uploadFile,
        ),
        const SizedBox(height: 8),
        Text(
          'PDF, Excel or CSV statements from HDFC, ICICI, SBI, Axis, Kotak or Standard Chartered.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _tabs.animateTo(1),
            icon: const Icon(Icons.fact_check_outlined, size: 18),
            label: const Text('Amounts look wrong? Fix earlier imports'),
          ),
        ),
        if (_preview.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(
            'Preview (first 5)',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          ..._preview.take(5).map((r) {
            final debit = r['direction'] == 'debit';
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                title: Text(
                  formatPayeeLabel(r['payee'], maxLen: 60),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${r['bookedAt']} · ${debit ? 'Spent' : 'Received'}',
                ),
                trailing: Text(
                  formatInr(r['amount']),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: debit
                        ? const Color(0xFFC2410C)
                        : const Color(0xFF15803D),
                  ),
                ),
              ),
            );
          }),
        ],
      ],
    );
  }

  Widget _resultCard() {
    final r = _result!;
    final dry = r['dryRun'] == true;
    return Card(
      color: Theme.of(
        context,
      ).colorScheme.primaryContainer.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              dry ? 'Parse preview' : 'Import complete',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              dry
                  ? '${r['parsed']} rows parsed${r['bank'] != null ? ' as ${r['bankLabel'] ?? r['bank']}' : ''} (not saved yet)'
                  : '${(r['replaced'] ?? 0) > 0 ? 'Replaced ${r['replaced']} earlier rows. ' : ''}'
                        'Inserted ${r['inserted'] ?? 0}, skipped ${r['duplicates'] ?? 0} duplicates, '
                        'rejected ${r['rejected'] ?? 0}.${r['bank'] != null ? ' Bank: ${r['bankLabel'] ?? r['bank']}.' : ''}',
            ),
            if (!dry && ((r['needsReview'] as num?) ?? 0) > 0) ...[
              const SizedBox(height: 8),
              Text(
                '${r['needsReview']} transactions still need a category.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: () => context.push('/review-merchants'),
                  icon: const Icon(Icons.bolt, size: 18),
                  label: Text('Review ${r['needsReview']} uncategorised by merchant'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _UploadDropCard extends StatelessWidget {
  const _UploadDropCard({
    required this.fileName,
    required this.rowCount,
    required this.busy,
    required this.onPick,
    required this.onImport,
  });

  final String? fileName;
  final int rowCount;
  final bool busy;
  final VoidCallback onPick;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: busy ? null : onPick,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outline.withValues(alpha: 0.35),
              width: 1.5,
            ),
          ),
          child: Column(
            children: [
              Icon(Icons.cloud_upload_outlined, size: 40, color: cs.primary),
              const SizedBox(height: 12),
              Text(
                fileName ?? 'Choose CSV, Excel, or PDF',
                style: Theme.of(
                  context,
                ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                textAlign: TextAlign.center,
              ),
              if (rowCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '$rowCount rows ready to import',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : onPick,
                    icon: const Icon(Icons.folder_open, size: 18),
                    label: Text(
                      fileName == null
                          ? 'Choose file on this device'
                          : 'Pick a different file',
                    ),
                  ),
                  FilledButton(
                    onPressed: busy || fileName == null ? null : onImport,
                    child: Text(
                      busy ? 'Importing…' : 'Save transactions to account',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
