import 'package:flutter/material.dart';

import '../../core/theme/spacing.dart';
import 'import_money.dart';

/// Upload preview summary: which bank the file was recognised as and how well the rows check out.
class ParseSummaryCard extends StatelessWidget {
  const ParseSummaryCard({
    super.key,
    required this.summary,
    required this.parsedCount,
  });

  final Map<String, dynamic> summary;
  final int parsedCount;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final bankLabel = '${summary['bankLabel'] ?? summary['bank'] ?? 'Unknown'}';
    final unknown =
        summary['bank'] == 'unknown' ||
        summary['bank'] == 'generic' ||
        summary['bank'] == 'legacy';
    final confidence = '${summary['confidence'] ?? 'low'}';
    final detected = summary['detectedBy'] as Map?;
    final warnings =
        (summary['warnings'] as List?)?.cast<String>() ?? const <String>[];
    final debits = summary['debits'] as Map? ?? const {};
    final credits = summary['credits'] as Map? ?? const {};
    final checked = (summary['balanceChecked'] as num?)?.toInt() ?? 0;
    final parsed = (summary['parsed'] as num?)?.toInt() ?? parsedCount;
    final reconciles = summary['reconciles'];

    final (confColor, confLabel) = switch (confidence) {
      'high' => (const Color(0xFF15803D), 'High confidence'),
      'medium' => (const Color(0xFFB45309), 'Medium confidence'),
      _ => (cs.error, 'Low confidence — check amounts'),
    };

    String foundBy() {
      if (detected == null) return 'Read from the file’s column names.';
      final brand = detected['brandText'] == true;
      final header = detected['tableHeader'] == true;
      if (brand && header) {
        return 'Recognised from the bank name and the table columns.';
      }
      if (detected['layout'] == 'matched columns') {
        return 'Read with the columns you matched.';
      }
      if (detected['layout'] == 'running balance') {
        return 'Read by checking each row against the running balance.';
      }
      if (header) {
        return 'Recognised from the table columns (no bank name found).';
      }
      if (brand) {
        return 'Recognised from the bank name; table columns checked against the running balance.';
      }
      return 'Read with generic rules.';
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(
                  unknown ? Icons.help_outline : Icons.account_balance_outlined,
                  color: cs.primary,
                ),
                Text(
                  unknown
                      ? 'Bank not recognised'
                      : bankLabel == 'Other bank'
                      ? 'Other bank'
                      : 'Detected bank: $bankLabel',
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: confColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    confLabel,
                    style: text.labelMedium?.copyWith(
                      color: confColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '${foundBy()}${summary['format'] != null ? ' File type: ${('${summary['format']}').toUpperCase()}.' : ''}',
              style: text.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: kSpaceTight),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _Stat(label: 'Rows found', value: '$parsed'),
                _Stat(
                  label: 'Money out',
                  value: formatMoney(debits['total'] ?? 0),
                  hint: '${debits['count'] ?? 0} rows',
                  color: const Color(0xFFC2410C),
                ),
                _Stat(
                  label: 'Money in',
                  value: formatMoney(credits['total'] ?? 0),
                  hint: '${credits['count'] ?? 0} rows',
                  color: const Color(0xFF15803D),
                ),
                if (summary['firstDate'] != null)
                  _Stat(
                    label: 'Dates',
                    value:
                        '${formatIsoDate(summary['firstDate'])} – ${formatIsoDate(summary['lastDate'])}',
                  ),
                if (summary['openingBalance'] != null)
                  _Stat(
                    label: 'Opening balance',
                    value: formatMoney(summary['openingBalance']),
                  ),
                if (summary['closingBalance'] != null)
                  _Stat(
                    label: 'Closing balance',
                    value: formatMoney(summary['closingBalance']),
                  ),
                _Stat(
                  label: 'Balance check',
                  value: checked > 0
                      ? '$checked of $parsed rows match'
                      : 'Not available',
                  hint: reconciles == true
                      ? 'Opening + in − out = closing'
                      : reconciles == false
                      ? 'Does not add up to closing'
                      : null,
                  color: reconciles == false ? cs.error : null,
                ),
              ],
            ),
            if (warnings.isNotEmpty) ...[
              const SizedBox(height: kSpaceTight),
              for (final w in warnings)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: cs.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(w, style: text.bodySmall)),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.label,
    required this.value,
    this.hint,
    this.color,
  });

  final String label;
  final String value;
  final String? hint;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 260),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: text.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: text.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            if (hint != null)
              Text(
                hint!,
                style: text.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
  }
}
