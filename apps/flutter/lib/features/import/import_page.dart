import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/csv_statement_parser.dart';
import '../../core/utils/display_text.dart';

class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  List<dynamic> _accounts = [];
  String? _accountId;
  bool _incremental = true;
  String? _fileName;
  List<int>? _pickedBytes;
  List<Map<String, dynamic>> _preview = [];
  String? _error;
  bool _busy = false;
  Map<String, dynamic>? _result;

  Map<String, dynamic>? _inboundEmail;
  final _emailSubject = TextEditingController();
  final _emailBody = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadAccounts();
    _loadInboundEmail();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _emailSubject.dispose();
    _emailBody.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts() async {
    final list = await context.read<ApiClient>().getList('/accounts');
    setState(() {
      _accounts = list.where((a) => a['purpose'] == 'expense').toList();
      if (_accounts.isNotEmpty) _accountId = _accounts.first['id'] as String;
    });
  }

  Future<void> _loadInboundEmail() async {
    try {
      final info = await context.read<ApiClient>().get('/imports/inbound-email');
      setState(() => _inboundEmail = info);
      final def = info['defaultAccountId'] as String?;
      if (def != null) _accountId = def;
    } catch (_) {}
  }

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
      if (name.endsWith('.pdf') || name.endsWith('.xlsx') || name.endsWith('.xls')) {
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

  Future<void> _previewUpload(List<int> bytes, String fileName, {required bool dryRun}) async {
    if (_accountId == null) return;
    final api = context.read<ApiClient>();
    final ext = fileName.toLowerCase();
    final endpoint = ext.endsWith('.pdf') ? '/imports/statement/pdf' : '/imports/statement/excel';
    final res = await api.uploadStatementFile(
      endpoint: endpoint,
      fileName: fileName,
      bytes: bytes,
      accountId: _accountId!,
      incremental: _incremental,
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
      if (name.endsWith('.pdf') || name.endsWith('.xlsx') || name.endsWith('.xls')) {
        if (_pickedBytes == null || _fileName == null) {
          throw ApiException('Choose a file first');
        }
        res = await api.uploadStatementFile(
          endpoint: name.endsWith('.pdf') ? '/imports/statement/pdf' : '/imports/statement/excel',
          fileName: _fileName!,
          bytes: _pickedBytes!,
          accountId: _accountId!,
          incremental: _incremental,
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
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _importEmail({bool dryRun = false}) async {
    if (_emailBody.text.trim().length < 10) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await context.read<ApiClient>().post('/imports/email', {
        'accountId': _accountId,
        'subject': _emailSubject.text.trim(),
        'text': _emailBody.text,
        'incremental': _incremental,
        'dryRun': dryRun,
      });
      setState(() {
        _result = res;
        if (dryRun && res['rows'] is List) {
          _preview = (res['rows'] as List).cast<Map<String, dynamic>>();
        }
      });
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _setEmailDefaultAccount(String? id) async {
    await context.read<ApiClient>().put('/imports/inbound-email/default-account', {'accountId': id});
    await _loadInboundEmail();
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.max,
        children: [
          Text('Import', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          TabBar(
            controller: _tabs,
            tabs: const [
              Tab(text: 'Files', icon: Icon(Icons.upload_file)),
              Tab(text: 'Email', icon: Icon(Icons.mail_outline)),
            ],
          ),
          const SizedBox(height: 12),
          _accountPicker(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Incremental import'),
            subtitle: const Text('Skip rows already imported for this account'),
            value: _incremental,
            onChanged: (v) => setState(() => _incremental = v),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _filesTab(),
                _emailTab(),
              ],
            ),
          ),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_result != null) _resultCard(),
        ],
      ),
    );
  }

  Widget _accountPicker() {
    return DropdownButtonFormField<String>(
      value: _accountId,
      decoration: const InputDecoration(labelText: 'Target account'),
      items: [
        for (final a in _accounts)
          DropdownMenuItem(value: a['id'] as String, child: Text(a['name'] as String)),
      ],
      onChanged: (v) => setState(() => _accountId = v),
    );
  }

  Widget _filesTab() {
    return ListView(
      children: [
        Text(
          'CSV (client parse), Excel (.xlsx), or bank PDF (server parse). PDF: HDFC, ICICI, SBI, Axis, Standard Chartered (SCBL).',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: _pickFile, icon: const Icon(Icons.folder_open), label: Text(_fileName ?? 'Choose file')),
        if (_preview.isNotEmpty) Text('${_preview.length} rows ready'),
        const SizedBox(height: 8),
        FilledButton(onPressed: _busy ? null : _uploadFile, child: Text(_busy ? 'Working…' : 'Import file')),
        if (_preview.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Preview', style: Theme.of(context).textTheme.titleSmall),
          ..._preview.take(5).map(
                (r) => Text(
                  '${r['bookedAt']} ${r['direction']} ${r['amount']} ${formatPayeeLabel(r['payee'])}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
        ],
      ],
    );
  }

  Widget _emailTab() {
    final address = _inboundEmail?['address'] as String?;
    return ListView(
      children: [
        if (address != null) ...[
          Text('Forward bank alerts to:', style: Theme.of(context).textTheme.titleSmall),
          SelectableText(address, style: const TextStyle(fontWeight: FontWeight.w600)),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: address));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Address copied')));
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy address'),
          ),
          const SizedBox(height: 8),
          Text(
            'Hook up Cloudflare Email Routing / Mailgun to POST parsed mail to '
            'POST /webhooks/inbound-email with secret (see IMPLEMENTATION.md).',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const Divider(height: 32),
        ],
        Text('Or paste an alert email now', style: Theme.of(context).textTheme.titleSmall),
        TextField(controller: _emailSubject, decoration: const InputDecoration(labelText: 'Subject')),
        const SizedBox(height: 8),
        TextField(
          controller: _emailBody,
          decoration: const InputDecoration(labelText: 'Email body', alignLabelWithHint: true),
          maxLines: 8,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(onPressed: _busy ? null : () => _importEmail(dryRun: true), child: const Text('Preview parse')),
            FilledButton(onPressed: _busy ? null : () => _importEmail(), child: const Text('Import email')),
          ],
        ),
        if (_inboundEmail != null) ...[
          const SizedBox(height: 16),
          Text('Default account for forwarded mail', style: Theme.of(context).textTheme.titleSmall),
          DropdownButtonFormField<String?>(
            value: _inboundEmail!['defaultAccountId'] as String? ?? _accountId,
            items: [
              for (final a in _accounts)
                DropdownMenuItem(value: a['id'] as String, child: Text(a['name'] as String)),
            ],
            onChanged: (v) => _setEmailDefaultAccount(v),
          ),
        ],
      ],
    );
  }

  Widget _resultCard() {
    final r = _result!;
    return Card(
      child: ListTile(
        title: const Text('Last operation'),
        subtitle: Text(
          r['dryRun'] == true
              ? 'Parsed ${r['parsed']} rows (preview only)'
              : 'Inserted ${r['inserted'] ?? 0}, duplicates ${r['duplicates'] ?? 0}, '
                  'rejected ${r['rejected'] ?? 0}. '
                  '${r['needsReview'] ?? 0} still need a budget category — open Transactions and use Auto-match or assign manually.'
                  '${r['bank'] != null ? ' · PDF: ${r['bank']}' : ''}',
        ),
      ),
    );
  }
}
