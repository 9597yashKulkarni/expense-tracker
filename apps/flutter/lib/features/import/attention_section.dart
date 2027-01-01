import 'package:flutter/material.dart';

import '../../core/layout/breakpoints.dart';
import '../../core/utils/display_text.dart';
import 'import_money.dart';

/// One row of the uploaded file that did not check out, with the user's changes to it.
class AttentionRow {
  AttentionRow(Map<String, dynamic> json)
    : id = json['id'] as String,
      readable = json['included'] == true,
      reason = '${json['reason'] ?? ''}',
      rawText = '${json['rawText'] ?? ''}',
      balanceBefore = json['prevBalance'] as num?,
      balanceAfter = json['balance'] as num?,
      include = json['included'] == true,
      bookedAt = json['bookedAt'] as String?,
      payee = json['payee'] as String?,
      direction = json['direction'] as String?,
      amount = json['amount'] as num?;

  final String id;

  /// False when the row was left out because its amount or date could not be read.
  final bool readable;
  final String reason;
  final String rawText;
  final num? balanceBefore;
  final num? balanceAfter;
  bool include;
  bool edited = false;
  String? bookedAt;
  String? payee;
  String? direction;
  num? amount;

  bool get complete => bookedAt != null && direction != null && amount != null;

  /// What to send when saving; null when the row is kept (or left out) as it was read.
  Map<String, dynamic>? toCorrection() {
    if (!edited && include == readable) return null;
    if (!include) return {'id': id, 'include': false};
    return {
      'id': id,
      'include': true,
      'bookedAt': bookedAt,
      'direction': direction,
      'amount': amount,
      if (payee != null && payee!.isNotEmpty) 'payee': payee,
    };
  }
}

/// Table of rows to check before saving. Each can be corrected, included or left out.
class AttentionSection extends StatefulWidget {
  const AttentionSection({
    super.key,
    required this.rows,
    required this.onChanged,
  });

  final List<AttentionRow> rows;
  final VoidCallback onChanged;

  @override
  State<AttentionSection> createState() => _AttentionSectionState();
}

class _AttentionSectionState extends State<AttentionSection> {
  static const _pageSize = 25;
  int _shown = _pageSize;

  Future<void> _edit(AttentionRow row) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _EditRowDialog(row: row),
    );
    if (saved == true) widget.onChanged();
  }

  void _setIncluded(AttentionRow row, bool include) {
    if (include && !row.complete) {
      _edit(row);
      return;
    }
    row.include = include;
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final compact = layoutTierOf(context) == LayoutTier.compact;
    final rows = widget.rows.take(_shown).toList();
    final leftOut = widget.rows.where((r) => !r.include).length;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${widget.rows.length} ${widget.rows.length == 1 ? 'row needs' : 'rows need'} your attention',
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  'Compare these with your statement. Ticked rows are saved as shown; '
                  '${leftOut == 0 ? 'none are' : '$leftOut ${leftOut == 1 ? 'is' : 'are'}'} left out.',
                  style: muted,
                ),
              ],
            ),
          ),
          if (!compact) _headerRow(cs, text),
          for (final r in rows) ...[
            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.6)),
            compact ? _compactRow(r, text, muted) : _wideRow(r, text, muted),
          ],
          if (widget.rows.length > _shown)
            TextButton(
              onPressed: () => setState(() => _shown += _pageSize),
              child: Text('Show more (${widget.rows.length - _shown} left)'),
            ),
        ],
      ),
    );
  }

  Widget _headerRow(ColorScheme cs, TextTheme text) {
    final style = text.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
      color: cs.onSurfaceVariant,
    );
    return Container(
      color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: _columns([
        Text('Save', style: style),
        Text('Date', style: style),
        Text('Payee and original text', style: style),
        Text('Type', style: style),
        Text('Amount', style: style, textAlign: TextAlign.right),
        Text('Balance before / after', style: style, textAlign: TextAlign.right),
        Text('Why', style: style),
        const SizedBox.shrink(),
      ]),
    );
  }

  Widget _columns(List<Widget> c) {
    const gap = SizedBox(width: 12);
    return Row(
      children: [
        SizedBox(width: 40, child: c[0]),
        SizedBox(width: 92, child: c[1]),
        gap,
        Expanded(flex: 4, child: c[2]),
        gap,
        SizedBox(width: 66, child: c[3]),
        SizedBox(width: 96, child: c[4]),
        gap,
        SizedBox(width: 104, child: c[5]),
        gap,
        Expanded(flex: 3, child: c[6]),
        SizedBox(width: 40, child: c[7]),
      ],
    );
  }

  Color _amountColor(AttentionRow r) => r.direction == 'credit'
      ? const Color(0xFF15803D)
      : const Color(0xFFC2410C);

  String _typeLabel(AttentionRow r) => switch (r.direction) {
    'credit' => 'Received',
    'debit' => 'Spent',
    _ => '–',
  };

  String _why(AttentionRow r) =>
      r.edited && r.include ? 'Corrected by you' : r.reason;

  Widget _editButton(AttentionRow r) => IconButton(
    tooltip: r.complete ? 'Correct this row' : 'Fill in this row',
    icon: const Icon(Icons.edit_outlined, size: 18),
    onPressed: () => _edit(r),
  );

  Widget _checkbox(AttentionRow r) => Align(
    alignment: Alignment.centerLeft,
    child: Checkbox(
      value: r.include,
      semanticLabel: 'Save this row',
      onChanged: (v) => _setIncluded(r, v ?? false),
    ),
  );

  Widget _wideRow(AttentionRow r, TextTheme text, TextStyle? muted) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: _columns([
        _checkbox(r),
        Text(
          r.bookedAt == null ? 'No date' : formatIsoDate(r.bookedAt),
          style: text.bodySmall,
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (r.payee != null && r.payee!.isNotEmpty)
              Text(
                formatPayeeLabel(r.payee, maxLen: 60),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodyMedium,
              ),
            Text(
              r.rawText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: muted,
            ),
          ],
        ),
        Text(_typeLabel(r), style: text.bodySmall),
        Text(
          r.amount == null ? 'Not read' : formatMoney(r.amount),
          textAlign: TextAlign.right,
          style: text.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: r.amount == null ? null : _amountColor(r),
          ),
        ),
        Text(
          '${_balance(r.balanceBefore)}\n${_balance(r.balanceAfter)}',
          textAlign: TextAlign.right,
          style: muted,
        ),
        Text(_why(r), style: text.bodySmall),
        _editButton(r),
      ]),
    );
  }

  Widget _compactRow(AttentionRow r, TextTheme text, TextStyle? muted) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _checkbox(r),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${r.bookedAt == null ? 'No date' : formatIsoDate(r.bookedAt)} · ${_typeLabel(r)}',
                        style: text.bodySmall,
                      ),
                    ),
                    Text(
                      r.amount == null ? 'Not read' : formatMoney(r.amount),
                      style: text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: r.amount == null ? null : _amountColor(r),
                      ),
                    ),
                  ],
                ),
                if (r.payee != null && r.payee!.isNotEmpty)
                  Text(formatPayeeLabel(r.payee, maxLen: 60)),
                Text(
                  r.rawText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
                Text(
                  'Balance ${_balance(r.balanceBefore)} to ${_balance(r.balanceAfter)}',
                  style: muted,
                ),
                Text(_why(r), style: text.bodySmall),
              ],
            ),
          ),
          _editButton(r),
        ],
      ),
    );
  }

  String _balance(num? v) => v == null ? 'unknown' : formatMoney(v);
}

class _EditRowDialog extends StatefulWidget {
  const _EditRowDialog({required this.row});

  final AttentionRow row;

  @override
  State<_EditRowDialog> createState() => _EditRowDialogState();
}

class _EditRowDialogState extends State<_EditRowDialog> {
  late final _payee = TextEditingController(text: widget.row.payee ?? '');
  late final _amount = TextEditingController(
    text: widget.row.amount?.toString() ?? '',
  );
  late String? _date = widget.row.bookedAt;
  late String _direction = widget.row.direction ?? 'debit';
  String? _amountError;
  String? _dateError;

  @override
  void dispose() {
    _payee.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final last = now.add(const Duration(days: 1));
    final current = DateTime.tryParse(_date ?? '') ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isAfter(last) ? last : current,
      firstDate: DateTime(2000),
      lastDate: last,
    );
    if (picked == null) return;
    setState(() {
      _date = picked.toIso8601String().substring(0, 10);
      _dateError = null;
    });
  }

  void _save() {
    final clean = _amount.text.replaceAll(RegExp(r'[,₹\s]'), '');
    final amount = RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(clean)
        ? num.parse(clean)
        : null;
    setState(() {
      _amountError = amount == null || amount <= 0
          ? 'Enter an amount such as 1250.50'
          : null;
      _dateError = _date == null ? 'Choose the date' : null;
    });
    if (_amountError != null || _dateError != null) return;
    final payee = _payee.text.trim();
    widget.row
      ..bookedAt = _date
      ..direction = _direction
      ..amount = amount
      ..payee = payee.isEmpty ? null : payee
      ..include = true
      ..edited = true;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final row = widget.row;
    return AlertDialog(
      title: Text(row.complete ? 'Correct this row' : 'Fill in this row'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Original text', style: text.labelMedium),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(row.rawText, style: text.bodySmall),
              ),
              if (row.balanceBefore != null && row.balanceAfter != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Balance went from ${formatMoney(row.balanceBefore)} to ${formatMoney(row.balanceAfter)}.',
                  style: text.bodySmall,
                ),
              ],
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(
                  _date == null
                      ? 'Choose the date'
                      : 'Date: ${formatIsoDate(_date)} (tap to change)',
                ),
              ),
              if (_dateError != null)
                Text(
                  _dateError!,
                  style: text.bodySmall?.copyWith(color: cs.error),
                ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'debit', label: Text('Spent')),
                  ButtonSegment(value: 'credit', label: Text('Received')),
                ],
                selected: {_direction},
                onSelectionChanged: (s) => setState(() => _direction = s.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Amount (₹)',
                  errorText: _amountError,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _payee,
                maxLength: 200,
                decoration: const InputDecoration(
                  labelText: 'Payee',
                  counterText: '',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Use these details')),
      ],
    );
  }
}
