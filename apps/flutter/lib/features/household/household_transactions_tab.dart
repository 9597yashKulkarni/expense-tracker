import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import 'household_widgets.dart';

const _pageSize = 50;

/// Read-only list of transactions from shared accounts, with member and category filters.
class HouseholdTransactionsTab extends StatefulWidget {
  const HouseholdTransactionsTab({
    super.key,
    required this.period,
    required this.members,
    required this.memberId,
    required this.categorySlug,
    required this.categoryLabel,
    required this.onMemberChanged,
    required this.onClearCategory,
  });

  final Period period;
  final List<dynamic> members;
  final String? memberId;
  final String? categorySlug;
  final String? categoryLabel;
  final ValueChanged<String?> onMemberChanged;
  final VoidCallback onClearCategory;

  @override
  State<HouseholdTransactionsTab> createState() => _HouseholdTransactionsTabState();
}

class _HouseholdTransactionsTabState extends State<HouseholdTransactionsTab> {
  final List<dynamic> _items = [];
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void didUpdateWidget(covariant HouseholdTransactionsTab old) {
    super.didUpdateWidget(old);
    if (old.period != widget.period ||
        old.memberId != widget.memberId ||
        old.categorySlug != widget.categorySlug) {
      _load(reset: true);
    }
  }

  String _path(int offset) {
    final q = <String, String>{
      ...widget.period.toParams(),
      'limit': '$_pageSize',
      'offset': '$offset',
      if (widget.memberId != null) 'memberId': widget.memberId!,
      if (widget.categorySlug != null) 'categorySlug': widget.categorySlug!,
    };
    return '/household/transactions?${Uri(queryParameters: q).query}';
  }

  Future<void> _load({required bool reset}) async {
    setState(() {
      if (reset) {
        _loading = true;
        _items.clear();
      } else {
        _loadingMore = true;
      }
      _error = null;
    });
    try {
      final res = await context.read<ApiClient>().getListWithTotal(_path(reset ? 0 : _items.length));
      if (!mounted) return;
      setState(() {
        _items.addAll(res.items);
        _total = res.total;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final filtered = widget.memberId != null || widget.categorySlug != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 260,
              child: DropdownButtonFormField<String?>(
                key: ValueKey('member-${widget.memberId}'),
                initialValue: widget.memberId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Whose transactions', isDense: true),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('All members')),
                  for (final m in widget.members)
                    DropdownMenuItem<String?>(
                      value: (m as Map<String, dynamic>)['memberId'] as String,
                      child: Text('${m['memberName']}', overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: widget.onMemberChanged,
              ),
            ),
            if (widget.categorySlug != null)
              InputChip(
                avatar: const Icon(Icons.category_outlined, size: 18),
                label: Text('Category: ${widget.categoryLabel ?? widget.categorySlug}'),
                onDeleted: widget.onClearCategory,
                deleteButtonTooltipMessage: 'Show all categories',
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _loading
              ? 'Loading shared transactions…'
              : '$_total transaction${_total == 1 ? '' : 's'} from shared accounts in ${widget.period.label} · read-only',
          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: kSpaceTight),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) Text(_error!, style: TextStyle(color: scheme.error)),
        if (!_loading && _error == null && _items.isEmpty)
          EmptyState(
            icon: Icons.receipt_long_outlined,
            title: filtered ? 'No matching shared transactions' : 'No shared transactions in ${widget.period.label}',
            message: filtered
                ? 'Try another person or category, or pick a wider time range.'
                : 'Only transactions from accounts that members chose to share are listed. Try another month, year or all time.',
          ),
        for (final t in _items) _SharedTxnRow(t: t as Map<String, dynamic>),
        if (!_loading && _items.length < _total)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Center(
              child: OutlinedButton.icon(
                onPressed: _loadingMore ? null : () => _load(reset: false),
                icon: _loadingMore
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.expand_more, size: 18),
                label: Text('Load ${_total - _items.length > _pageSize ? _pageSize : _total - _items.length} more transactions'),
              ),
            ),
          ),
      ],
    );
  }
}

class _SharedTxnRow extends StatelessWidget {
  const _SharedTxnRow({required this.t});

  final Map<String, dynamic> t;

  static const _months = ['', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final debit = t['direction'] == 'debit';
    final parts = '${t['bookedAt']}'.split('T').first.split('-');
    final day = parts.length == 3 ? parts[2] : '';
    final mi = parts.length == 3 ? int.tryParse(parts[1]) ?? 0 : 0;
    final category = t['categoryName'] as String?;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 40,
              child: Column(
                children: [
                  Text(day, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  Text(
                    mi >= 1 && mi <= 12 ? _months[mi] : '',
                    style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    formatPayeeLabel(t['payee'], maxLen: 80),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (category != null) '${t['categoryIcon'] ?? ''} $category' else 'No category yet',
                      '${t['accountName']}',
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      MemberAvatar(name: t['memberName'] as String?, radius: 9),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '${t['memberName']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelMedium?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '${debit ? '−' : '+'}${formatInr(t['amount'])}',
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: debit ? kSpentColor : kReceivedColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
