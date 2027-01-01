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
import '../../core/widgets/page_header.dart';
import 'attention_section.dart';
import 'column_matcher.dart';
import 'import_money.dart';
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

  final _password = TextEditingController();
  bool _needsPassword = false;
  bool _showPassword = false;
  String? _passwordIssue;
  List<AttentionRow> _attention = [];

  /// Columns of a file without its own bank parser, and how they were matched.
  Map<String, dynamic>? _table;
  Map<String, int>? _columns;
  bool _matching = false;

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
    _password.dispose();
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
      _result = null;
      _preview = [];
      _attention = [];
      _password.clear();
      _needsPassword = false;
      _passwordIssue = null;
      _table = null;
      _columns = null;
      _matching = false;
    });

    try {
      if (_usesServerParser(name)) {
        await _readFile();
      } else {
        final text = utf8.decode(bytes);
        final rows = CsvStatementParser.parse(text);
        setState(() => _preview = rows);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  /// Reads the chosen file on the server without saving anything.
  Future<void> _readFile() async {
    if (_accountId == null) {
      setState(() => _error = 'Create a bank account first');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _passwordIssue = null;
    });
    try {
      var res = await _upload(dryRun: true);
      final table = res['table'] as Map<String, dynamic>?;
      if (table != null && _columns == null) {
        final saved = await SavedColumns.load(table);
        if (saved != null) {
          _columns = saved;
          res = await _upload(dryRun: true);
        }
      }
      if (!mounted) return;
      final found = res['table'] as Map<String, dynamic>?;
      setState(() {
        _result = res;
        _preview = (res['rows'] as List).cast<Map<String, dynamic>>();
        _attention = [
          for (final r in res['attention'] as List? ?? const [])
            AttentionRow(Map<String, dynamic>.from(r as Map)),
        ];
        _table = found;
        _needsPassword = false;
        // No known column titles and no balance to confirm the reading: a guess.
        _matching =
            found != null &&
            _columns == null &&
            (found['columns'] as Map).isEmpty &&
            ((res['summary'] as Map?)?['balanceChecked'] as num? ?? 0) == 0;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      final code = e.code ?? '';
      if (code == 'COLUMNS_NEEDED' && _columns == null) {
        final table = e.details['table'] as Map<String, dynamic>;
        final saved = await SavedColumns.load(table);
        if (!mounted) return;
        if (saved != null) {
          _columns = saved;
          return _readFile();
        }
      }
      setState(() {
        _result = null;
        _preview = [];
        _attention = [];
        if (code.endsWith('_PASSWORD_REQUIRED') ||
            code.endsWith('_PASSWORD_INCORRECT')) {
          _needsPassword = true;
          _passwordIssue = code.endsWith('_INCORRECT') ? e.message : null;
          return;
        }
        _error = e.message;
        if (e.details['table'] is Map<String, dynamic>) {
          _table = e.details['table'] as Map<String, dynamic>;
          _matching = true;
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<Map<String, dynamic>> _upload({required bool dryRun}) {
    return context.read<ApiClient>().uploadStatementFile(
      endpoint: _endpointFor(_fileName!),
      fileName: _fileName!,
      bytes: _pickedBytes!,
      accountId: _accountId!,
      incremental: _incremental,
      replace: _replace,
      dryRun: dryRun,
      password: _password.text,
      columns: _columns,
      corrections: dryRun
          ? const []
          : [for (final r in _attention) ?r.toCorrection()],
    );
  }

  Future<void> _applyColumns(Map<String, int> columns) async {
    final table = _table!;
    _columns = columns;
    await _readFile();
    if (!mounted || _result == null) return;
    setState(() => _matching = false);
    await SavedColumns.save(table, columns);
  }

  /// Rows that will be saved, counting the user's choices in the attention table.
  int get _rowsToSave {
    if (_result?['dryRun'] != true) return _preview.length;
    var n = (_result!['parsed'] as num).toInt();
    for (final r in _attention) {
      if (r.readable && !r.include) n--;
      if (!r.readable && r.include) n++;
    }
    return n;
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
        res = await _upload(dryRun: false);
      } else if (_preview.isNotEmpty) {
        res = await api.post('/imports/statement', {
          'accountId': _accountId,
          'incremental': _incremental,
          'rows': _preview,
        });
      } else {
        throw ApiException('Choose a CSV, Excel, or PDF file first');
      }
      if (mounted) {
        setState(() {
          _result = res;
          _preview = [];
          _attention = [];
          _table = null;
          _matching = false;
          _fileName = null;
          _pickedBytes = null;
          _password.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported ${res['inserted'] ?? 0} new rows')),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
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
        if (_result?['dryRun'] == true && _result?['summary'] is Map) ...[
          ParseSummaryCard(
            summary: Map<String, dynamic>.from(_result!['summary'] as Map),
            parsedCount: _preview.length,
          ),
          const SizedBox(height: 12),
        ],
        if (_needsPassword) ...[_passwordCard(), const SizedBox(height: 12)],
        if (_table != null) ...[
          if (_matching)
            ColumnMatcher(
              key: ObjectKey(_table),
              table: _table!,
              initial:
                  _columns ?? (_table!['columns'] as Map).cast<String, int>(),
              busy: _busy,
              onApply: _applyColumns,
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _matching = true),
                icon: const Icon(Icons.table_chart_outlined, size: 18),
                label: const Text('Columns read wrongly? Match them yourself'),
              ),
            ),
          const SizedBox(height: 12),
        ],
        if (_attention.isNotEmpty) ...[
          AttentionSection(
            key: ObjectKey(_attention),
            rows: _attention,
            onChanged: () => setState(() {}),
          ),
          const SizedBox(height: 12),
        ],
        _UploadDropCard(
          fileName: _fileName,
          rowCount: _rowsToSave,
          busy: _busy,
          onPick: _pickFile,
          onImport: _uploadFile,
        ),
        const SizedBox(height: 8),
        Text(
          'PDF, Excel or CSV statements, including password-protected files. Scanned PDFs cannot be read.',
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
            'First ${_preview.length} rows as read from the file',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          _previewTable(_preview.take(5).toList()),
        ],
      ],
    );
  }

  Widget _passwordCard() {
    final text = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'This file is password protected',
              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              'Banks usually explain the password in the email that came with the statement. It is not saved.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: TextField(
                controller: _password,
                obscureText: !_showPassword,
                autofocus: true,
                // Keeps the cursor in the box, ready for another try.
                onEditingComplete: () {},
                onSubmitted: (_) => _busy ? null : _readFile(),
                decoration: InputDecoration(
                  labelText: 'File password',
                  errorText: _passwordIssue,
                  errorMaxLines: 3,
                  suffixIcon: IconButton(
                    tooltip: _showPassword ? 'Hide password' : 'Show password',
                    icon: Icon(
                      _showPassword ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () =>
                        setState(() => _showPassword = !_showPassword),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : _readFile,
              icon: const Icon(Icons.lock_open_outlined, size: 18),
              label: const Text('Open file with this password'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewTable(List<Map<String, dynamic>> rows) {
    final cs = Theme.of(context).colorScheme;
    // On phones the type sits under the payee, leaving room for the name.
    final compact = layoutTierOf(context) == LayoutTier.compact;
    final headerStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: cs.onSurfaceVariant,
        );
    final cellStyle = Theme.of(context).textTheme.bodyMedium;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        columnWidths: const {1: FlexColumnWidth()},
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        border: TableBorder(
          horizontalInside: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
        ),
        children: [
          TableRow(
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text('Date', style: headerStyle),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text('Payee', style: headerStyle),
              ),
              if (!compact) Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text('Type', style: headerStyle),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text('Amount', textAlign: TextAlign.right, style: headerStyle),
              ),
            ],
          ),
          ...rows.map((r) {
            final debit = r['direction'] == 'debit';
            return TableRow(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Text(formatIsoDate(r['bookedAt']), style: cellStyle),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Text(
                    formatPayeeLabel(r['payee'], maxLen: 60) +
                        (compact ? '\n${debit ? 'Spent' : 'Received'}' : ''),
                    maxLines: compact ? 3 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: cellStyle,
                  ),
                ),
                if (!compact) Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Text(debit ? 'Spent' : 'Received', style: cellStyle),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Text(
                    formatMoney(r['amount']),
                    textAlign: TextAlign.right,
                    style: cellStyle?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: debit
                          ? const Color(0xFFC2410C)
                          : const Color(0xFF15803D),
                    ),
                  ),
                ),
              ],
            );
          }),
        ],
      ),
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
                  ? '${r['parsed']} rows read. Nothing is saved yet.'
                  : '${(r['replaced'] ?? 0) > 0 ? 'Replaced ${r['replaced']} earlier rows. ' : ''}'
                        'Inserted ${r['inserted'] ?? 0}, skipped ${r['duplicates'] ?? 0} duplicates, '
                        'rejected ${r['rejected'] ?? 0}.',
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
                    onPressed: busy || rowCount == 0 ? null : onImport,
                    child: Text(
                      busy
                          ? 'Working…'
                          : rowCount > 0
                          ? 'Save $rowCount transactions to account'
                          : 'Save transactions to account',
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
