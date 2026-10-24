import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/display_text.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/period_bar.dart';
import 'import_money.dart';
import 'reparse_change_card.dart';

const _pageSize = 25;

/// "Re-check rows imported earlier": re-reads the stored bank text of past imports with the
/// current parser and offers to correct rows that were read wrongly. Previews first, applies on request.
class ReparseSection extends StatefulWidget {
  const ReparseSection({
    super.key,
    required this.accounts,
    this.initialAccountId,
  });

  final List<dynamic> accounts;
  final String? initialAccountId;

  @override
  State<ReparseSection> createState() => _ReparseSectionState();
}

class _ReparseSectionState extends State<ReparseSection> {
  String? _accountId;
  Period _period = const Period.all();
  bool _includePayee = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _preview;
  Map<String, dynamic>? _applied;
  int _shown = _pageSize;
  List<dynamic> _availableMonths = [];
  List<dynamic> _availableYears = [];

  @override
  void initState() {
    super.initState();
    _accountId = widget.initialAccountId;
    _loadPeriods();
  }

  Future<void> _loadPeriods() async {
    try {
      final dash = await context.read<ApiClient>().get(
        '/dashboard/summary?period=all',
      );
      if (!mounted) return;
      setState(() {
        _availableMonths = (dash['availableMonths'] as List?) ?? [];
        _availableYears = (dash['availableYears'] as List?) ?? [];
      });
    } catch (_) {}
  }

  void _resetResults() {
    _preview = null;
    _applied = null;
    _error = null;
    _shown = _pageSize;
  }

  ({String? from, String? to}) _range() {
    switch (_period.kind) {
      case PeriodKind.all:
        return (from: null, to: null);
      case PeriodKind.year:
        final y = _period.year!;
        return (from: '$y-01-01', to: '$y-12-31');
      case PeriodKind.month:
        final m = _period.month!;
        final y = int.parse(m.substring(0, 4));
        final mo = int.parse(m.substring(5, 7));
        final last = DateTime(y, mo + 1, 0).day;
        return (from: '$m-01', to: '$m-${last.toString().padLeft(2, '0')}');
    }
  }

  Future<Map<String, dynamic>> _call({required bool dryRun}) {
    final r = _range();
    return context.read<ApiClient>().post('/imports/reparse', {
      if (_accountId != null) 'accountId': _accountId,
      if (r.from != null) 'from': r.from,
      if (r.to != null) 'to': r.to,
      'dryRun': dryRun,
      'includePayee': _includePayee,
    });
  }

  Future<void> _runPreview() async {
    setState(() {
      _busy = true;
      _resetResults();
    });
    try {
      final res = await _call(dryRun: true);
      if (!mounted) return;
      setState(() => _preview = res);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final n = (_preview?['updated'] as num?)?.toInt() ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Correct $n ${n == 1 ? 'row' : 'rows'}?'),
        content: const Text(
          'The listed rows will be updated in place. Manual entries are never touched and categories '
          'you chose are kept unless they no longer fit the corrected direction.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not yet'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Correct $n ${n == 1 ? 'row' : 'rows'}'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await _call(dryRun: false);
      if (!mounted) return;
      setState(() {
        _applied = res;
        _preview = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.fact_check_outlined, color: cs.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Re-check rows imported earlier',
                        style: text.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Each imported row remembers the bank text it came from. This re-reads that text with the '
                  'latest statement reader and shows which rows were read wrongly (wrong amount, money in vs out, '
                  'or payee). Nothing changes until you apply, rows you added by hand are never touched, '
                  'and categories you chose are kept.',
                  style: text.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: kSpaceBlock),
                DropdownButtonFormField<String?>(
                  key: ValueKey('acct-$_accountId'),
                  initialValue: _accountId,
                  decoration: const InputDecoration(
                    labelText: 'Account to re-check',
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('All accounts'),
                    ),
                    for (final a in widget.accounts)
                      DropdownMenuItem<String?>(
                        value: a['id'] as String,
                        child: Text(a['name'] as String),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                          _accountId = v;
                          _resetResults();
                        }),
                ),
                const SizedBox(height: kSpaceBlock),
                PeriodBar(
                  period: _period,
                  availableMonths: _availableMonths,
                  availableYears: _availableYears,
                  onChanged: (p) => setState(() {
                    _period = p;
                    _resetResults();
                  }),
                ),
                const SizedBox(height: kSpaceTight),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Also refresh payee names'),
                  subtitle: const Text(
                    'Turn off if you renamed payees by hand and want to keep your wording',
                  ),
                  value: _includePayee,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                          _includePayee = v;
                          _resetResults();
                        }),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: _busy ? null : _runPreview,
                  icon: _busy && _preview == null && _applied == null
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.search, size: 18),
                  label: Text(
                    _busy && _preview == null && _applied == null
                        ? 'Checking…'
                        : 'Preview changes',
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: TextStyle(color: cs.error)),
          ),
        if (_applied != null) ..._appliedView(),
        if (_preview != null) ..._previewView(),
      ],
    );
  }

  List<Widget> _appliedView() {
    final r = _applied!;
    final cs = Theme.of(context).colorScheme;
    final updated = (r['updated'] as num?)?.toInt() ?? 0;
    final collisions = (r['collisions'] as num?)?.toInt() ?? 0;
    return [
      const SizedBox(height: kSpaceBlock),
      Card(
        color: cs.primaryContainer.withValues(alpha: 0.4),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.check_circle, color: Color(0xFF15803D)),
                  const SizedBox(width: 8),
                  Text(
                    updated == 0
                        ? 'No rows needed correcting'
                        : 'Corrected $updated ${updated == 1 ? 'row' : 'rows'}',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${r['unchanged'] ?? 0} were already correct, ${r['skipped'] ?? 0} could not be re-read'
                '${collisions > 0 ? ', $collisions left as they were to avoid duplicates' : ''}. '
                'Open Transactions to see the updated rows.',
              ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _previewView() {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final p = _preview!;
    final updated = (p['updated'] as num?)?.toInt() ?? 0;
    final unchanged = (p['unchanged'] as num?)?.toInt() ?? 0;
    final skipped = (p['skipped'] as num?)?.toInt() ?? 0;
    final collisions = (p['collisions'] as num?)?.toInt() ?? 0;
    final considered = (p['considered'] as num?)?.toInt() ?? 0;
    final changes =
        (p['changes'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final skippedReasons =
        (p['skippedReasons'] as List?)?.cast<Map<String, dynamic>>() ??
        const [];
    final collisionRows =
        (p['collisionRows'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final truncated = p['changesTruncated'] == true;
    final visible = changes.take(_shown).toList();

    return [
      const SizedBox(height: kSpaceBlock),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          _statTile(
            'Would be corrected',
            '$updated',
            updated > 0 ? const Color(0xFFB45309) : cs.onSurfaceVariant,
            Icons.edit_note,
          ),
          _statTile(
            'Already correct',
            '$unchanged',
            const Color(0xFF15803D),
            Icons.check_circle_outline,
          ),
          _statTile(
            'Cannot be re-read',
            '$skipped',
            cs.onSurfaceVariant,
            Icons.help_outline,
          ),
          if (collisions > 0)
            _statTile(
              'Would duplicate',
              '$collisions',
              cs.error,
              Icons.content_copy,
            ),
        ],
      ),
      const SizedBox(height: kSpaceTight),
      Text(
        'Looked at $considered imported ${considered == 1 ? 'row' : 'rows'} for ${_period.label}'
        '${_accountId == null ? ' across all accounts' : ''}.',
        style: text.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      ),
      const SizedBox(height: kSpaceTight),
      if (updated == 0)
        EmptyState(
          icon: Icons.task_alt,
          title: 'Nothing to correct',
          message: considered == 0
              ? 'There are no imported rows in this selection.'
              : 'Every row in this selection already matches what the current reader produces.',
        )
      else ...[
        Text(
          '$updated ${updated == 1 ? 'row' : 'rows'} would change',
          style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        for (final c in visible) ReparseChangeCard(change: c),
        if (changes.length > visible.length)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _shown += _pageSize),
              icon: const Icon(Icons.expand_more),
              label: Text(
                'Show ${(changes.length - visible.length).clamp(0, _pageSize)} more',
              ),
            ),
          ),
        if (truncated)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Only the first ${changes.length} changes are listed, but applying corrects all $updated.',
              style: text.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: _busy ? null : _apply,
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.done_all, size: 18),
            label: Text(
              _busy
                  ? 'Correcting…'
                  : 'Apply $updated ${updated == 1 ? 'correction' : 'corrections'}',
            ),
          ),
        ),
      ],
      if (skippedReasons.isNotEmpty) ...[
        const SizedBox(height: kSpaceTight),
        Card(
          child: ExpansionTile(
            title: Text(
              'Why $skipped ${skipped == 1 ? 'row was' : 'rows were'} left alone',
            ),
            children: [
              for (final s in skippedReasons)
                ListTile(
                  dense: true,
                  title: Text('${s['label']}'),
                  trailing: Text(
                    '${s['count']}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
            ],
          ),
        ),
      ],
      if (collisionRows.isNotEmpty) ...[
        const SizedBox(height: 8),
        Card(
          child: ExpansionTile(
            title: Text(
              '$collisions ${collisions == 1 ? 'row' : 'rows'} skipped to avoid duplicates',
            ),
            subtitle: const Text(
              'The corrected row would be identical to one already saved',
            ),
            children: [
              for (final c in collisionRows.take(20))
                ListTile(
                  dense: true,
                  title: Text(
                    formatPayeeLabel(c['payee'], maxLen: 50),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${formatIsoDate(c['bookedAt'])} · now ${formatMoney(c['amount'])}, '
                    'would be ${formatMoney(c['newAmount'])}',
                  ),
                ),
            ],
          ),
        ),
      ],
    ];
  }

  Widget _statTile(String label, String value, Color color, IconData icon) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                label,
                style: Theme.of(
                  context,
                ).textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
