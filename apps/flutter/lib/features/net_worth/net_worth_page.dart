import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/json_parse.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/page_header.dart';
import '../../core/widgets/page_section.dart';
import 'holding_dialogs.dart';
import 'import_statement_dialog.dart';
import 'investment_format.dart';
import 'investment_holdings_list.dart';
import 'investment_summary.dart';

/// "Net worth" in the sidebar: the investments hub (holdings, import, AMFI price refresh).
class NetWorthPage extends StatefulWidget {
  const NetWorthPage({super.key});

  @override
  State<NetWorthPage> createState() => _NetWorthPageState();
}

class _NetWorthPageState extends State<NetWorthPage> {
  List<Map<String, dynamic>> _holdings = [];
  List<dynamic> _accounts = [];
  Map<String, dynamic> _summary = {};
  HoldingGrouping _grouping = HoldingGrouping.type;
  bool _loading = true;
  bool _refreshing = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (showSpinner) setState(() => _loading = true);
    try {
      final api = context.read<ApiClient>();
      final results = await Future.wait([
        api.getList('/holdings'),
        api.getList('/accounts'),
        api.get('/investments/summary'),
      ]);
      if (!mounted) return;
      setState(() {
        _holdings = (results[0] as List).cast<Map<String, dynamic>>();
        _accounts = (results[1] as List)
            .where((a) => a['purpose'] == 'investment')
            .toList();
        _summary = results[2] as Map<String, dynamic>;
        _loadError = null;
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String message, {bool error = false, Duration? duration}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
        duration: duration ?? const Duration(seconds: 5),
      ),
    );
  }

  Future<void> _addHolding() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AddHoldingDialog(accounts: _accounts),
    );
    if (ok == true) {
      _snack('Holding added');
      _load(showSpinner: false);
    }
  }

  Future<void> _import() async {
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ImportStatementDialog(accounts: _accounts),
    );
    if (done == true) {
      _snack('Investments imported');
      _load(showSpinner: false);
    }
  }

  Future<void> _edit(Map<String, dynamic> holding) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => EditHoldingDialog(holding: holding),
    );
    if (ok == true) {
      _snack('Saved changes to "${holding['name']}"');
      _load(showSpinner: false);
    }
  }

  Future<void> _delete(Map<String, dynamic> holding) async {
    if (!await confirmDeleteHolding(context, holding)) return;
    if (!mounted) return;
    try {
      await context.read<ApiClient>().delete('/holdings/${holding['id']}');
      if (!mounted) return;
      _snack('Deleted "${holding['name']}"');
      _load(showSpinner: false);
    } catch (e) {
      if (mounted) _snack(e.toString(), error: true);
    }
  }

  Future<void> _refreshPrices() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      const SnackBar(
        duration: Duration(seconds: 40),
        content: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Expanded(child: Text('Downloading the latest NAVs from AMFI...')),
          ],
        ),
      ),
    );
    try {
      final res = await context.read<ApiClient>().post(
        '/investments/refresh-prices',
        {},
      );
      if (!mounted) return;
      final updated = asNum(res['updated']).toInt();
      final checked = asNum(res['checked']).toInt();
      final notFound = ((res['notFound'] as List?) ?? []).cast<dynamic>();
      final parts = <String>[];
      if (checked == 0) {
        parts.add(
          'No mutual fund holdings to refresh. Import a CAS or add a fund with its ISIN.',
        );
      } else {
        parts.add(
          'Updated $updated mutual fund price${updated == 1 ? '' : 's'} '
          'to the AMFI NAV of ${formatDay(res['asOf'])}.',
        );
        if (notFound.isNotEmpty) {
          final shown = notFound.take(3).join(', ');
          final more = notFound.length > 3 ? ' and ${notFound.length - 3} more' : '';
          parts.add('${notFound.length} not found in AMFI: $shown$more.');
        }
      }
      _snack(parts.join(' '), duration: const Duration(seconds: 9));
      await _load(showSpinner: false);
    } catch (e) {
      if (mounted) _snack(e.toString(), error: true, duration: const Duration(seconds: 9));
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasHoldings = _holdings.isNotEmpty;
    final hasFunds = _holdings.any((h) => h['holdingType'] == 'mutual_fund');

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Investments',
            subtitle:
                'Your net worth from mutual funds, stocks, ETFs and bonds. Import a '
                'statement, then refresh mutual fund prices from AMFI.',
            actions: [
              FilledButton.icon(
                onPressed: _import,
                icon: const Icon(Icons.upload_file, size: 18),
                label: const Text('Import statement'),
              ),
              OutlinedButton.icon(
                onPressed: _refreshing ? null : _refreshPrices,
                icon: _refreshing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync, size: 18),
                label: const Text('Refresh mutual fund prices (AMFI)'),
              ),
              OutlinedButton.icon(
                onPressed: _addHolding,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add an investment holding'),
              ),
            ],
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 3),
          Expanded(
            child: _loadError != null && !hasHoldings
                ? _ErrorCard(message: _loadError!, onRetry: _load)
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        InvestmentSummaryCards(summary: _summary),
                        const SizedBox(height: kSpaceSection),
                        if (!_loading && !hasHoldings)
                          EmptyState(
                            icon: Icons.diamond_outlined,
                            title: 'No investments yet',
                            message:
                                'Import your CAMS/KFintech or NSDL/CDSL statement (PDF) or a '
                                'Zerodha / Groww holdings file, or add a holding by hand. '
                                'Mutual fund prices refresh from AMFI with one tap.',
                            action: Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilledButton.icon(
                                  onPressed: _import,
                                  icon: const Icon(Icons.upload_file, size: 18),
                                  label: const Text('Import statement'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _addHolding,
                                  icon: const Icon(Icons.add, size: 18),
                                  label: const Text('Add an investment holding'),
                                ),
                              ],
                            ),
                          ),
                        if (hasHoldings) ...[
                          AllocationBar(
                            byType:
                                (_summary['allocationByType'] as List?) ?? const [],
                          ),
                          PageSection(
                            title: 'Holdings',
                            subtitle: hasFunds
                                ? 'Mutual fund prices come from AMFI; stock prices '
                                      'come from your last import or what you enter.'
                                : 'Prices come from your last import or what you enter.',
                            bottomGap: 12,
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('Group by type'),
                                selected: _grouping == HoldingGrouping.type,
                                onSelected: (_) => setState(
                                  () => _grouping = HoldingGrouping.type,
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('Group by account'),
                                selected: _grouping == HoldingGrouping.account,
                                onSelected: (_) => setState(
                                  () => _grouping = HoldingGrouping.account,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          InvestmentHoldingsList(
                            holdings: _holdings,
                            grouping: _grouping,
                            onEdit: _edit,
                            onDelete: _delete,
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function({bool showSpinner}) onRetry;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load your investments',
        message: message,
        action: FilledButton.icon(
          onPressed: () => onRetry(),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Try loading again'),
        ),
      ),
    );
  }
}
