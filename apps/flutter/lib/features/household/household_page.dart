import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/widgets/page_header.dart';
import '../../core/widgets/period_bar.dart';
import 'household_budgets_tab.dart';
import 'household_members_tab.dart';
import 'household_net_worth_tab.dart';
import 'household_setup.dart';
import 'household_spending_tab.dart';
import 'household_transactions_tab.dart';
import 'household_widgets.dart';

enum _Section { spending, transactions, netWorth, budgets, members }

const _sectionMeta = {
  _Section.spending: ('Spending together', Icons.pie_chart_outline),
  _Section.transactions: ('Shared transactions', Icons.receipt_long_outlined),
  _Section.netWorth: ('Shared net worth', Icons.diamond_outlined),
  _Section.budgets: ('Household budgets', Icons.track_changes_outlined),
  _Section.members: ('Members & invites', Icons.groups_outlined),
};

class HouseholdPage extends StatefulWidget {
  const HouseholdPage({super.key});

  @override
  State<HouseholdPage> createState() => _HouseholdPageState();
}

class _HouseholdPageState extends State<HouseholdPage> {
  Map<String, dynamic>? _household;
  bool _loading = true;
  String? _error;

  _Section _section = _Section.spending;
  Period _period = Period.currentMonth();
  Map<String, dynamic>? _summary;
  bool _summaryLoading = false;

  String? _memberFilter;
  String? _categorySlug;
  String? _categoryLabel;

  @override
  void initState() {
    super.initState();
    _loadHousehold();
  }

  Future<void> _loadHousehold({_Section? openSection}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<ApiClient>().get('/household');
      final h = res['household'] as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _household = h;
        if (h == null) {
          _summary = null;
          _memberFilter = null;
          _categorySlug = null;
        } else if (openSection != null) {
          _section = openSection;
        }
      });
      if (h != null) await _loadSummary();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadSummary() async {
    setState(() => _summaryLoading = true);
    try {
      final s = await context.read<ApiClient>().get('/household/summary?${_period.toQuery()}');
      if (mounted) setState(() => _summary = s);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _summaryLoading = false);
    }
  }

  void _onJoined(Map<String, dynamic> household, {required bool created}) {
    setState(() => _household = household);
    _loadHousehold(openSection: created ? _Section.members : _Section.spending);
  }

  void _onCategoryTap(String slug, String name) {
    setState(() {
      _categorySlug = slug;
      _categoryLabel = name;
      _section = _Section.transactions;
    });
  }

  @override
  Widget build(BuildContext context) {
    final h = _household;
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Household',
            subtitle: h == null
                ? 'Track money together with people you trust - while keeping everything else private.'
                : 'Combined spending and net worth for the accounts household members have chosen to share. Joint accounts imported by two members are counted once; transactions marked personal and transfers between your own accounts are left out.',
            actions: [
              OutlinedButton.icon(
                onPressed: _loading ? null : () => _loadHousehold(),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Reload household data'),
              ),
            ],
          ),
          if (_loading && h == null) const LinearProgressIndicator(),
          if (_error != null && h == null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (!_loading && _error == null && h == null)
            Expanded(
              child: SingleChildScrollView(child: HouseholdSetup(onJoined: _onJoined)),
            ),
          if (h != null) Expanded(child: SingleChildScrollView(child: _memberView(context, h))),
        ],
      ),
    );
  }

  Widget _memberView(BuildContext context, Map<String, dynamic> h) {
    final isOwner = h['role'] == 'owner';
    final members = (_summary?['members'] as List?) ?? [];
    final needsPeriod = _section == _Section.spending || _section == _Section.transactions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _HouseholdHeaderCard(household: h),
        const SizedBox(height: kSpaceTight),
        HouseholdPrivacyNote(onManageAccounts: () => context.go('/accounts')),
        const SizedBox(height: kSpaceBlock),
        _SectionSwitcher(
          selected: _section,
          onSelected: (s) => setState(() => _section = s),
        ),
        const SizedBox(height: kSpaceBlock),
        if (needsPeriod) ...[
          PeriodBar(
            period: _period,
            availableMonths: (_summary?['availableMonths'] as List?) ?? [],
            availableYears: (_summary?['availableYears'] as List?) ?? [],
            onChanged: (p) {
              setState(() => _period = p);
              _loadSummary();
            },
          ),
          const SizedBox(height: kSpaceBlock),
          if (_summaryLoading) const LinearProgressIndicator(),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        switch (_section) {
          _Section.spending =>
            _summary == null
                ? const SizedBox.shrink()
                : Opacity(
                    opacity: _summaryLoading ? 0.5 : 1,
                    child: HouseholdSpendingTab(
                      data: _summary!,
                      period: _period,
                      onCategoryTap: _onCategoryTap,
                    ),
                  ),
          _Section.transactions => HouseholdTransactionsTab(
            period: _period,
            members: members,
            memberId: _memberFilter,
            categorySlug: _categorySlug,
            categoryLabel: _categoryLabel,
            onMemberChanged: (id) => setState(() => _memberFilter = id),
            onClearCategory: () => setState(() {
              _categorySlug = null;
              _categoryLabel = null;
            }),
          ),
          _Section.netWorth => const HouseholdNetWorthTab(),
          _Section.budgets => HouseholdBudgetsTab(
            isOwner: isOwner,
            activeMonths: (_summary?['availableMonths'] as List?) ?? [],
          ),
          _Section.members => HouseholdMembersTab(
            household: h,
            onChanged: () => _loadHousehold(),
          ),
        },
        const SizedBox(height: kSpaceSection),
      ],
    );
  }
}

class _HouseholdHeaderCard extends StatelessWidget {
  const _HouseholdHeaderCard({required this.household});

  final Map<String, dynamic> household;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final count = (household['memberCount'] as num?)?.toInt() ?? 0;
    final max = (household['maxMembers'] as num?)?.toInt() ?? 6;
    final shared = (household['sharedAccountCount'] as num?)?.toInt() ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              radius: 26,
              backgroundColor: scheme.primary,
              child: const Icon(Icons.home_rounded, color: Colors.white, size: 26),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${household['name']}',
                        style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      RoleChip(role: '${household['role']}'),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$count of $max members · $shared shared account${shared == 1 ? '' : 's'}',
                    style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionSwitcher extends StatelessWidget {
  const _SectionSwitcher({required this.selected, required this.onSelected});

  final _Section selected;
  final ValueChanged<_Section> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final s in _Section.values)
          ChoiceChip(
            avatar: Icon(_sectionMeta[s]!.$2, size: 18),
            label: Text(_sectionMeta[s]!.$1),
            selected: s == selected,
            showCheckmark: false,
            onSelected: (_) => onSelected(s),
          ),
      ],
    );
  }
}
