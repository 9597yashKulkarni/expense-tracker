import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import 'household_widgets.dart';

/// Combined net worth of shared accounts with per-member and per-account breakdowns.
class HouseholdNetWorthTab extends StatefulWidget {
  const HouseholdNetWorthTab({super.key});

  @override
  State<HouseholdNetWorthTab> createState() => _HouseholdNetWorthTabState();
}

class _HouseholdNetWorthTabState extends State<HouseholdNetWorthTab> {
  Map<String, dynamic>? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await context.read<ApiClient>().get('/household/net-worth');
      if (mounted) setState(() => _data = d);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_error != null) return Text(_error!, style: TextStyle(color: scheme.error));
    final d = _data;
    if (d == null) return const LinearProgressIndicator();
    final compact = layoutTierOf(context) == LayoutTier.compact;
    final accounts = (d['accounts'] as List?) ?? [];
    if (accounts.isEmpty) {
      return EmptyState(
        icon: Icons.diamond_outlined,
        title: 'No shared accounts yet',
        message: 'Household net worth only adds up accounts that members chose to share, including their holdings and latest balances.',
        action: FilledButton.icon(
          onPressed: () => context.go('/accounts'),
          icon: const Icon(Icons.tune, size: 18),
          label: const Text('Choose which accounts to share'),
        ),
      );
    }
    final stats = [
      HouseholdStatCard(
        label: 'Assets',
        value: formatInr(d['assets']),
        icon: Icons.trending_up,
        color: kReceivedColor,
        dense: compact,
      ),
      HouseholdStatCard(
        label: 'Liabilities',
        value: formatInr(d['liabilities']),
        icon: Icons.trending_down,
        color: kSpentColor,
        dense: compact,
      ),
      HouseholdStatCard(
        label: compact ? 'Net worth' : 'Household net worth',
        value: formatInr(d['netWorth']),
        icon: Icons.diamond_outlined,
        color: kNetColor,
        dense: compact,
      ),
    ];
    final members = (d['members'] as List?) ?? [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (var i = 0; i < stats.length; i++) ...[
              if (i > 0) SizedBox(width: compact ? 8 : 16),
              Expanded(child: stats[i]),
            ],
          ],
        ),
        const SizedBox(height: kSpaceBlock),
        ResponsiveSplit(
          compact: compact,
          flex: const [2, 3],
          children: [
            HouseholdPanel(
              icon: Icons.groups_outlined,
              title: 'By member',
              subtitle: 'Net worth of the accounts each person shares.',
              child: Column(
                children: [
                  for (final raw in members)
                    _MemberNetWorthRow(m: raw as Map<String, dynamic>),
                ],
              ),
            ),
            HouseholdPanel(
              icon: Icons.account_balance_outlined,
              title: 'Shared accounts',
              subtitle: 'Holdings value plus the latest balance on record for each account.',
              child: Column(
                children: [
                  for (var i = 0; i < accounts.length; i++) ...[
                    if (i > 0) const Divider(height: 20),
                    _AccountLine(a: accounts[i] as Map<String, dynamic>),
                  ],
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MemberNetWorthRow extends StatelessWidget {
  const _MemberNetWorthRow({required this.m});

  final Map<String, dynamic> m;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final count = (m['accountCount'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          MemberAvatar(name: m['memberName'] as String?, radius: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${m['memberName']}', style: textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                Text(
                  '$count shared account${count == 1 ? '' : 's'}',
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                Text(
                  'Assets ${formatInr(m['assets'])} · Liabilities ${formatInr(m['liabilities'])}',
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(formatInr(m['netWorth']), style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _AccountLine extends StatelessWidget {
  const _AccountLine({required this.a});

  final Map<String, dynamic> a;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final holdings = (a['holdingsValue'] as num?) ?? 0;
    final balance = a['balance'] as num?;
    final asOf = a['balanceAsOf'] as String?;
    final liability = a['purpose'] == 'liability';
    final net = (a['netWorth'] as num?) ?? 0;
    final details = <String>[
      '${a['memberName']}',
      '${a['kind']} · ${a['purpose']}',
      if (holdings != 0) 'holdings ${formatInr(holdings)}',
      if (balance != null) 'balance ${formatInr(balance)}${asOf != null ? ' on $asOf' : ''}',
      if (balance == null && holdings == 0) 'no balance or holdings recorded yet',
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${a['accountName']}', style: textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(
                details.join(' · '),
                style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Text(
          formatInr(net),
          style: textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: liability ? kSpentColor : null,
          ),
        ),
      ],
    );
  }
}
