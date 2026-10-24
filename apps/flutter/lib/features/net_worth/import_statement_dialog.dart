import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';
import '../../core/utils/json_parse.dart';
import 'investment_format.dart';

enum _Source { cas, broker }

enum _Step { choose, preview, done }

const _brokers = <String, String>{
  'auto': 'Detect automatically',
  'zerodha': 'Zerodha',
  'groww': 'Groww',
  'upstox': 'Upstox',
  'icici_direct': 'ICICI Direct',
  'hdfc_securities': 'HDFC Securities',
  'other': 'Other broker',
};

/// Import flow: pick source -> pick file (+ password) -> dry-run preview -> confirm -> result.
class ImportStatementDialog extends StatefulWidget {
  const ImportStatementDialog({super.key, required this.accounts});

  /// The user's investment accounts (target choices).
  final List<dynamic> accounts;

  @override
  State<ImportStatementDialog> createState() => _ImportStatementDialogState();
}

class _ImportStatementDialogState extends State<ImportStatementDialog> {
  _Source? _source;
  _Step _step = _Step.choose;
  String? _fileName;
  List<int>? _bytes;
  final _password = TextEditingController();
  bool _showPassword = false;
  String _broker = 'auto';
  String? _accountId;
  bool _busy = false;
  String? _error;
  String? _passwordIssue;
  Map<String, dynamic>? _preview;
  Map<String, dynamic>? _result;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  String get _endpoint => _source == _Source.cas
      ? '/investments/import/cas'
      : '/investments/import/broker';

  Future<void> _pickFile() async {
    final pick = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: _source == _Source.cas
          ? ['pdf']
          : ['csv', 'xlsx', 'xls'],
      withData: true,
    );
    if (pick == null || pick.files.isEmpty) return;
    final file = pick.files.first;
    if (file.bytes == null) {
      setState(() => _error = 'Could not read that file');
      return;
    }
    setState(() {
      _fileName = file.name;
      _bytes = file.bytes;
      _error = null;
      _passwordIssue = null;
      _preview = null;
    });
  }

  Map<String, String> _fields({required bool dryRun}) => {
    'dryRun': dryRun.toString(),
    'accountId': ?_accountId,
    if (_source == _Source.cas && _password.text.isNotEmpty)
      'password': _password.text,
    if (_source == _Source.broker && _broker != 'auto') 'brokerHint': _broker,
  };

  Future<void> _runPreview() async {
    if (_bytes == null || _source == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _passwordIssue = null;
    });
    try {
      final res = await context.read<ApiClient>().uploadMultipart(
        endpoint: _endpoint,
        fileName: _fileName ?? 'statement',
        bytes: _bytes!,
        fields: _fields(dryRun: true),
      );
      if (!mounted) return;
      setState(() {
        _preview = res;
        _step = _Step.preview;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.code == 'PDF_PASSWORD_REQUIRED' ||
            e.code == 'PDF_PASSWORD_INCORRECT') {
          _passwordIssue = e.message;
        } else {
          _error = e.message;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await context.read<ApiClient>().uploadMultipart(
        endpoint: _endpoint,
        fileName: _fileName ?? 'statement',
        bytes: _bytes!,
        fields: _fields(dryRun: false),
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _step = _Step.done;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = layoutTierOf(context) == LayoutTier.compact;
    final theme = Theme.of(context);
    final title = switch (_step) {
      _Step.choose => 'Import investments',
      _Step.preview => 'Check before importing',
      _Step.done => 'Import finished',
    };
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 40,
        vertical: compact ? 16 : 32,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close without importing',
                    onPressed: _busy
                        ? null
                        : () => Navigator.pop(context, _step == _Step.done),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            if (_busy) const LinearProgressIndicator(minHeight: 3),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                child: switch (_step) {
                  _Step.choose => _buildChoose(context),
                  _Step.preview => _buildPreview(context),
                  _Step.done => _buildDone(context),
                },
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
              child: _buildActions(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChoose(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'What are you importing?',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        _SourceCard(
          icon: Icons.picture_as_pdf_outlined,
          title: 'Mutual fund / demat statement (CAS PDF)',
          subtitle:
              'Consolidated account statement from CAMS, KFintech, NSDL or CDSL. '
              'Imports every folio and demat holding with units, NAV and cost.',
          selected: _source == _Source.cas,
          onTap: () => setState(() {
            _source = _Source.cas;
            _fileName = null;
            _bytes = null;
            _error = null;
            _passwordIssue = null;
          }),
        ),
        const SizedBox(height: 10),
        _SourceCard(
          icon: Icons.table_chart_outlined,
          title: 'Broker holdings file (Zerodha, Groww, others)',
          subtitle:
              'The holdings CSV or Excel export from your broker. Stocks and ETFs '
              'are added with quantity, average cost and last price.',
          selected: _source == _Source.broker,
          onTap: () => setState(() {
            _source = _Source.broker;
            _fileName = null;
            _bytes = null;
            _error = null;
            _passwordIssue = null;
          }),
        ),
        if (_source != null) ...[
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pickFile,
            icon: const Icon(Icons.upload_file),
            label: Text(
              _fileName ??
                  (_source == _Source.cas
                      ? 'Choose the CAS PDF'
                      : 'Choose the holdings file (CSV or Excel)'),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(height: 14),
          if (_source == _Source.cas)
            TextField(
              controller: _password,
              obscureText: !_showPassword,
              enabled: !_busy,
              autocorrect: false,
              onChanged: (_) {
                if (_passwordIssue != null) setState(() => _passwordIssue = null);
              },
              decoration: InputDecoration(
                labelText: 'PDF password',
                helperText:
                    'Leave empty if the PDF is not protected. CAS files are usually '
                    'protected (NSDL/CDSL: your PAN in capitals; CAMS/KFintech: the '
                    'password you chose).',
                helperMaxLines: 3,
                errorText: _passwordIssue,
                errorMaxLines: 2,
                suffixIcon: IconButton(
                  tooltip: _showPassword ? 'Hide password' : 'Show password',
                  icon: Icon(
                    _showPassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () =>
                      setState(() => _showPassword = !_showPassword),
                ),
              ),
            )
          else
            DropdownButtonFormField<String>(
              initialValue: _broker,
              decoration: const InputDecoration(labelText: 'Broker'),
              items: [
                for (final e in _brokers.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: _busy ? null : (v) => setState(() => _broker = v!),
            ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String?>(
            initialValue: _accountId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Add holdings to',
              helperText:
                  'Automatic reuses or creates the right investment account',
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Automatic (recommended)'),
              ),
              for (final a in widget.accounts)
                DropdownMenuItem<String?>(
                  value: a['id'] as String,
                  child: Text(a['name'] as String, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _busy ? null : (v) => setState(() => _accountId = v),
          ),
        ],
        if (_error != null) _ErrorBanner(message: _error!),
      ],
    );
  }

  Widget _buildPreview(BuildContext context) {
    final theme = Theme.of(context);
    final p = _preview!;
    final counts = (p['counts'] as Map?)?.cast<String, dynamic>() ?? {};
    final holdings = (p['holdings'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final warnings = (p['warnings'] as List?)?.cast<dynamic>() ?? [];
    final accounts = (p['accounts'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    final kind = p['casType'] != null
        ? (p['casType'] == 'cams_kfintech'
              ? 'CAMS / KFintech statement'
              : 'NSDL / CDSL statement')
        : '${p['brokerLabel'] ?? 'Broker'} holdings file';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '$kind${p['asOfDate'] != null ? ' as of ${formatDay(p['asOfDate'])}' : ''}',
          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          accounts
              .map(
                (a) => a['willCreate'] == true
                    ? '${a['name']} (new account)'
                    : '${a['name']}',
              )
              .join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _CountChip('${counts['inserted'] ?? 0} new', _actionColor('new')),
            _CountChip(
              '${counts['updated'] ?? 0} updated',
              _actionColor('update'),
            ),
            _CountChip(
              '${counts['unchanged'] ?? 0} unchanged',
              _actionColor('unchanged'),
            ),
            if ((counts['skipped'] ?? 0) != 0)
              _CountChip('${counts['skipped']} skipped', _actionColor('skipped')),
            _CountChip(
              'Total ${formatInr(p['totalValueInr'])}',
              theme.colorScheme.primary,
            ),
          ],
        ),
        for (final w in warnings)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline, size: 16, color: Color(0xFFB45309)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    w.toString(),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: const Color(0xFF92400E),
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        Text(
          'Nothing is saved until you confirm.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            children: [
              for (var i = 0; i < holdings.length; i++) ...[
                if (i > 0) const Divider(),
                _PreviewRow(holding: holdings[i]),
              ],
            ],
          ),
        ),
        if (_error != null) _ErrorBanner(message: _error!),
      ],
    );
  }

  Widget _buildDone(BuildContext context) {
    final theme = Theme.of(context);
    final r = _result!;
    final counts = (r['counts'] as Map?)?.cast<String, dynamic>() ?? {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const SizedBox(height: 8),
        const Icon(Icons.check_circle, size: 52, color: kGainColor),
        const SizedBox(height: 12),
        Text(
          '${asNum(counts['inserted']).toInt()} added, '
          '${asNum(counts['updated']).toInt()} updated',
          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          '${asNum(counts['unchanged']).toInt()} unchanged'
          '${asNum(counts['skipped']) > 0 ? ' · ${asNum(counts['skipped']).toInt()} skipped' : ''}'
          ' · portfolio value in this file ${formatInr(r['totalValueInr'])}',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Importing the same file again only updates these holdings - it never '
          'creates duplicates.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildActions(BuildContext context) {
    switch (_step) {
      case _Step.choose:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: (_busy || _bytes == null) ? null : _runPreview,
              icon: const Icon(Icons.visibility_outlined, size: 18),
              label: const Text('Preview what will be imported'),
            ),
          ],
        );
      case _Step.preview:
        final counts = (_preview?['counts'] as Map?)?.cast<String, dynamic>() ?? {};
        final n = asNum(counts['inserted']).toInt() + asNum(counts['updated']).toInt();
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _busy ? null : () => setState(() => _step = _Step.choose),
              child: const Text('Back to file'),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: FilledButton.icon(
                onPressed: (_busy || n == 0) ? null : _apply,
                icon: const Icon(Icons.download_done, size: 18),
                label: Text(
                  n == 0
                      ? 'Nothing new to import'
                      : layoutTierOf(context) == LayoutTier.compact
                      ? 'Import $n holding${n == 1 ? '' : 's'}'
                      : 'Import $n holding${n == 1 ? '' : 's'} into my portfolio',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        );
      case _Step.done:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Back to investments'),
            ),
          ],
        );
    }
  }
}

Color _actionColor(String action) {
  switch (action) {
    case 'new':
      return const Color(0xFF0D9488);
    case 'update':
      return const Color(0xFF4F46E5);
    case 'unchanged':
      return const Color(0xFF64748B);
    default:
      return const Color(0xFFB45309);
  }
}

String _actionLabel(String action) {
  switch (action) {
    case 'new':
      return 'New';
    case 'update':
      return 'Update';
    case 'unchanged':
      return 'No change';
    default:
      return 'Skipped';
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: selected ? scheme.primaryContainer.withValues(alpha: 0.4) : null,
          border: Border.all(
            color: selected ? scheme.primary : Colors.black.withValues(alpha: 0.1),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: selected ? scheme.primary : scheme.outline,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip(this.label, this.color);

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow({required this.holding});

  final Map<String, dynamic> holding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = asString(holding['action'], 'new');
    final price = holding['unitPriceInr'] as num?;
    final value = holding['valueInr'] as num?;
    final meta = <String>[
      holdingTypeLabel(holding['holdingType'] as String?),
      if (holding['folioOrClientId'] != null &&
          holding['holdingType'] == 'mutual_fund')
        'Folio ${holding['folioOrClientId']}',
      if (holding['accountName'] != null) asString(holding['accountName']),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  asString(holding['name']),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  price == null
                      ? '${formatUnits(holding['quantity'])} units · no price'
                      : '${formatUnits(holding['quantity'])} × ${formatPrice(price)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  meta.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (holding['reason'] != null)
                  Text(
                    asString(holding['reason']),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: _actionColor('skipped'),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value == null ? '-' : formatInr(value),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              _CountChip(_actionLabel(action), _actionColor(action)),
            ],
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, size: 18, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
