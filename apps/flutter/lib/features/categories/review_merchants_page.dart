import 'package:flutter/material.dart';
import '../../core/utils/format_date.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/page_header.dart';
import 'category_picker.dart';

/// One actionable card: a merchant on one side (debit / credit).
class _Entry {
  _Entry(this.group, this.direction);
  final Map<String, dynamic> group;
  final String direction;
  String? pickedId;
  bool busy = false;

  String get key => '${group['merchantKey']}|$direction';
  bool get mixed => group['direction'] == 'mixed';
  int get count => (group['count'] as num?)?.toInt() ?? 0;
  num get amount => (direction == 'debit' ? group['totalDebit'] : group['totalCredit']) as num? ?? 0;
}

class ReviewMerchantsPage extends StatefulWidget {
  const ReviewMerchantsPage({super.key});

  @override
  State<ReviewMerchantsPage> createState() => _ReviewMerchantsPageState();
}

class _ReviewMerchantsPageState extends State<ReviewMerchantsPage> {
  static const _limit = 50;
  List<_Entry> _entries = [];
  List<dynamic> _categories = [];
  bool _loading = true;
  bool _bulkBusy = false;
  bool _hadFullPage = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = context.read<ApiClient>();
    try {
      final r = await Future.wait([
        api.getList('/transactions/review-groups?limit=$_limit'),
        api.getList('/categories'),
      ]);
      _categories = r[1];
      _hadFullPage = r[0].length >= _limit;
      _entries = [
        for (final g in r[0].cast<Map<String, dynamic>>())
          if (g['direction'] == 'mixed') ...[_Entry(g, 'debit'), _Entry(g, 'credit')] else _Entry(g, g['direction'] == 'credit' ? 'credit' : 'debit'),
      ];
      _error = null;
    } catch (e) {
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  Map<String, dynamic>? _cat(String? id) {
    for (final c in _categories) {
      if (c['id'] == id) return c as Map<String, dynamic>;
    }
    return null;
  }

  /// Suggested category id when it fits this entry's side.
  String? _suggestionFor(_Entry e) {
    final id = e.group['suggestedCategoryId'] as String?;
    if (id == null) return null;
    final c = _cat(id);
    final kind = e.direction == 'credit' ? 'income' : 'expense';
    if (c != null && c['kind'] != kind) return null;
    return id;
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<int?> _apply(_Entry e, String categoryId, {bool quiet = false}) async {
    setState(() => e.busy = true);
    try {
      final res = await context.read<ApiClient>().post('/transactions/review-groups/apply', {
        'merchantKey': e.group['merchantKey'],
        'direction': e.direction,
        'categoryId': categoryId,
        'createRule': true,
      });
      final n = (res['updated'] as num?)?.toInt() ?? e.count;
      if (!mounted) return n;
      setState(() => _entries.removeWhere((x) => x.key == e.key));
      if (!quiet) _snack('Categorised $n transaction${n == 1 ? '' : 's'}');
      if (!quiet && _entries.length < 5 && _hadFullPage) _load();
      return n;
    } catch (err) {
      if (mounted) {
        setState(() => e.busy = false);
        _snack(err.toString());
      }
      return null;
    }
  }

  Future<void> _markTransfers(_Entry e) async {
    setState(() => e.busy = true);
    try {
      final res = await context.read<ApiClient>().post('/transactions/review-groups/mark-transfers', {
        'merchantKey': e.group['merchantKey'],
        'direction': e.direction,
      });
      if (!mounted) return;
      final marked = (res['marked'] as num?)?.toInt() ?? 0;
      final linked = (res['linked'] as num?)?.toInt() ?? 0;
      setState(() => _entries.removeWhere((x) => x.key == e.key));
      _snack('Marked $marked as transfers - linked $linked of $marked to a matching row. '
          'The rest stay unlinked and out of income and spending.');
    } catch (err) {
      if (mounted) {
        setState(() => e.busy = false);
        _snack(err.toString());
      }
    }
  }

  Future<void> _findMatches(_Entry e) async {
    setState(() => e.busy = true);
    try {
      final res = await context.read<ApiClient>().post('/transactions/review-groups/find-matches', {
        'merchantKey': e.group['merchantKey'],
        'direction': e.direction,
      });
      if (!mounted) return;
      final linked = (res['linked'] as num?)?.toInt() ?? 0;
      final total = (res['total'] as num?)?.toInt() ?? e.count;
      _snack(linked == 0
          ? 'Linked 0 of $total - no matching transaction found in your accounts or shared household accounts.'
          : 'Linked $linked of $total as transfers.');
      await _load();
    } catch (err) {
      if (mounted) {
        setState(() => e.busy = false);
        _snack(err.toString());
      }
    }
  }

  Future<void> _applyAllSuggestions() async {
    final todo = [for (final e in _entries) if (_suggestionFor(e) != null) e];
    if (todo.isEmpty) {
      _snack('No merchants have a suggestion yet. Pick categories below.');
      return;
    }
    final txns = todo.fold<int>(0, (s, e) => s + e.count);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apply all suggestions?'),
        content: Text(
          'This categorises $txns transactions across ${todo.length} merchants using the suggested '
          'categories, and saves a rule for each merchant. You can still change any transaction later.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Categorise $txns transactions'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _bulkBusy = true);
    var total = 0;
    var failed = 0;
    for (final e in todo) {
      if (!mounted) return;
      final n = await _apply(e, _suggestionFor(e)!, quiet: true);
      if (n == null) {
        failed++;
      } else {
        total += n;
      }
    }
    if (!mounted) return;
    setState(() => _bulkBusy = false);
    _snack('Categorised $total transactions${failed > 0 ? ' ($failed merchants failed)' : ''}');
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = _entries.where((e) => _suggestionFor(e) != null).length;
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Review by merchant',
            subtitle: _loading
                ? 'Grouping your uncategorised transactions…'
                : '${_entries.length}${_hadFullPage ? '+' : ''} merchant${_entries.length == 1 ? '' : 's'} left. '
                    'One choice categorises every transaction from that merchant and remembers it.',
            actions: [
              OutlinedButton.icon(
                onPressed: () => context.push('/categories'),
                icon: const Icon(Icons.category_outlined, size: 18),
                label: const Text('Manage categories'),
              ),
              FilledButton.icon(
                onPressed: (_bulkBusy || suggestions == 0) ? null : _applyAllSuggestions,
                icon: const Icon(Icons.done_all, size: 18),
                label: Text(_bulkBusy ? 'Applying…' : 'Apply all suggestions'),
              ),
            ],
          ),
          if (_loading || _bulkBusy) const LinearProgressIndicator(),
          if (_error != null)
            EmptyState(icon: Icons.error_outline, title: 'Could not load merchants', message: _error),
          if (!_loading && _error == null && _entries.isEmpty)
            EmptyState(
              icon: Icons.check_circle_outline,
              title: 'Everything is categorised',
              message: 'No uncategorised transactions are left to review.',
              action: OutlinedButton(
                onPressed: () => context.go('/transactions'),
                child: const Text('Back to transactions'),
              ),
            ),
          if (!_loading && _entries.isNotEmpty)
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.only(bottom: 24),
                itemCount: _entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final e = _entries[i];
                  return _MerchantCard(
                    key: ValueKey(e.key),
                    entry: e,
                    categories: _categories,
                    suggestionId: _suggestionFor(e),
                    suggestion: _cat(_suggestionFor(e)),
                    disabled: _bulkBusy,
                    onPick: (c, created) {
                      setState(() {
                        if (created && c != null) _categories = [..._categories, c];
                        e.pickedId = c?['id'] as String?;
                      });
                    },
                    onApply: (id) => _apply(e, id),
                    onMarkTransfers: () => _markTransfers(e),
                    onFindMatches: () => _findMatches(e),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _MerchantCard extends StatelessWidget {
  const _MerchantCard({
    super.key,
    required this.entry,
    required this.categories,
    required this.suggestionId,
    required this.suggestion,
    required this.disabled,
    required this.onPick,
    required this.onApply,
    required this.onMarkTransfers,
    required this.onFindMatches,
  });

  final _Entry entry;
  final List<dynamic> categories;
  final String? suggestionId;
  final Map<String, dynamic>? suggestion;
  final bool disabled;
  final void Function(Map<String, dynamic>? c, bool created) onPick;
  final void Function(String categoryId) onApply;
  final VoidCallback onMarkTransfers;
  final VoidCallback onFindMatches;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final credit = entry.direction == 'credit';
    final sample = entry.group['sample'] as Map<String, dynamic>?;
    final side = credit ? 'received' : 'spent';
    final summary = entry.mixed
        ? '${formatInr(entry.amount)} $side (part of ${entry.count} transactions)'
        : '${entry.count} transaction${entry.count == 1 ? '' : 's'} · ${formatInr(entry.amount)} $side';
    final src = entry.group['suggestionSource'];
    final srcText = src == 'history' ? 'from your history' : (src == 'heuristic' ? 'from keywords' : null);
    final busy = entry.busy || disabled;
    final hint = entry.group['transferHint'] as Map?;
    final countLabel = entry.mixed ? 'all $side' : 'all ${entry.count}';

    final picker = CategoryPickerField(
      categories: categories,
      kind: credit ? 'income' : 'expense',
      selectedId: entry.pickedId,
      label: credit ? 'Income category' : 'Expense category',
      onPicked: onPick,
    );
    final applyBtn = FilledButton(
      onPressed: busy || entry.pickedId == null ? null : () => onApply(entry.pickedId!),
      child: Text(entry.busy ? 'Applying…' : 'Apply to $countLabel'),
    );
    final compact = layoutTierOf(context) == LayoutTier.compact;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${entry.group['label']}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                ),
                if (entry.mixed)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(credit ? 'Money in' : 'Money out'),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(summary, style: theme.textTheme.bodyMedium),
            if (sample != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'e.g. ${formatDmy(sample['bookedAt'])} · ${sample['payee'] ?? ''} · ${formatInr(sample['amount'])}'
                  '${(entry.group['accountNames'] as List?)?.isNotEmpty == true ? ' · From ${(entry.group['accountNames'] as List).join(', ')}' : ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            if (suggestion != null) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.auto_awesome, size: 16),
                    label: Text('Suggested: ${suggestion!['name']}${srcText != null ? ' - $srcText' : ''}'),
                    onPressed: busy ? null : () => onApply(suggestionId!),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => onApply(suggestionId!),
                    child: Text('Apply suggestion to $countLabel'),
                  ),
                ],
              ),
            ],
            if (hint != null) ...[
              const SizedBox(height: 10),
              ActionChip(
                avatar: const Icon(Icons.swap_horiz, size: 16),
                label: Text(hint['kind'] == 'match'
                    ? 'Looks like a self transfer (${hint['name']}) - mark $countLabel as transfers'
                    : 'Looks like a transfer from ${hint['name']} - mark $countLabel as transfers'),
                onPressed: busy ? null : onMarkTransfers,
              ),
            ],
            const SizedBox(height: 10),
            if (compact) ...[
              picker,
              const SizedBox(height: 8),
              applyBtn,
            ] else
              Row(
                children: [
                  Expanded(child: picker),
                  const SizedBox(width: 12),
                  applyBtn,
                ],
              ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : onMarkTransfers,
                  icon: const Icon(Icons.swap_horiz, size: 18),
                  label: Text(entry.mixed ? 'Mark all as transfers' : 'Mark all ${entry.count} as transfers'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : onFindMatches,
                  icon: const Icon(Icons.link, size: 18),
                  label: const Text('Find matching transactions'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
