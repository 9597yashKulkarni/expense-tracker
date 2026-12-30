import 'package:flutter/material.dart';
import '../../core/utils/format_date.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/models/period.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/page_header.dart';
import '../../core/widgets/page_section.dart';
import '../../core/widgets/period_bar.dart';
import '../../core/widgets/transaction_row_card.dart';
import '../categories/category_picker.dart';
import 'add_menu.dart';
import 'personal_dialog.dart';
import 'transaction_labels.dart';
import 'link_candidates_dialog.dart';
import 'transfer_suggestions_dialog.dart';

class TransactionsPage extends StatefulWidget {
  const TransactionsPage({
    super.key,
    this.initialPeriod,
    this.initialCategoryId,
    this.initialCategoryName,
    this.initialAccountId,
    this.initialReviewOnly = false,
  });

  final Period? initialPeriod;
  final String? initialCategoryId;
  final String? initialCategoryName;
  final String? initialAccountId;
  final bool initialReviewOnly;

  @override
  State<TransactionsPage> createState() => _TransactionsPageState();
}

class _TransactionsPageState extends State<TransactionsPage> {
  static const _pageSize = 100;
  late Period _period;
  late bool _reviewOnly;
  String? _categoryId;
  String? _categoryName;
  String? _accountId;
  bool _transfersOnly = false;
  List<dynamic> _items = [];
  int _total = 0;
  bool _loadingMore = false;
  List<dynamic> _accounts = [];
  List<dynamic> _categories = [];
  bool _loading = true;
  int _reviewCount = 0;
  bool _autoBusy = false;
  List<dynamic> _availableMonths = [];
  List<dynamic> _availableYears = [];

  @override
  void initState() {
    super.initState();
    _period = widget.initialPeriod ?? Period.currentMonth();
    _reviewOnly = widget.initialReviewOnly;
    _categoryId = widget.initialCategoryId;
    _categoryName = widget.initialCategoryName;
    _accountId = widget.initialAccountId;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = context.read<ApiClient>();
    final txnPath = _buildTxnQueryPath(offset: 0);
    final results = await Future.wait([
      api.getListWithTotal(txnPath),
      api.getList('/accounts'),
      api.getList('/categories'),
      api.get('/transactions/review-count'),
      api.get('/dashboard/summary?${_period.toQuery()}'),
    ]);
    final dash = results[4] as Map<String, dynamic>;
    setState(() {
      final page = results[0] as ({List<dynamic> items, int total});
      _items = page.items;
      _total = page.total;
      _accounts = results[1] as List<dynamic>;
      _categories = results[2] as List<dynamic>;
      _reviewCount = (results[3] as Map<String, dynamic>)['count'] as int? ?? 0;
      _availableMonths = (dash['availableMonths'] as List?) ?? [];
      _availableYears = (dash['availableYears'] as List?) ?? [];
      _loading = false;
    });
  }

  String _buildTxnQueryPath({required int offset}) {
    final q = <String, String>{'limit': '$_pageSize', 'offset': '$offset'};
    if (_reviewOnly) {
      q['needsReview'] = 'true';
    } else {
      q.addAll(_period.toParams());
      if (_categoryId != null) q['categoryId'] = _categoryId!;
      if (_accountId != null) q['accountId'] = _accountId!;
      if (_transfersOnly) q['isTransfer'] = 'true';
    }
    final query = q.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&');
    return '/transactions?$query';
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    try {
      final page = await context.read<ApiClient>().getListWithTotal(_buildTxnQueryPath(offset: _items.length));
      setState(() {
        _items = [..._items, ...page.items];
        _total = page.total;
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _toggleTransfer(Map<String, dynamic> t) async {
    final now = t['isTransfer'] == true;
    try {
      await context.read<ApiClient>().patch('/transactions/${t['id']}/transfer', {'isTransfer': !now});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(now
              ? 'Back to normal spending/income (its matching row was released too).'
              : 'Marked as a transfer between your own accounts - excluded from spending and income.'),
        ));
      }
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _reviewTransfers() async {
    final changed = await showDialog<bool>(context: context, builder: (_) => const TransferSuggestionsDialog());
    if (changed == true) _load();
  }

  void _clearCategoryFilter() {
    setState(() {
      _categoryId = null;
      _categoryName = null;
    });
    _load();
  }

  Future<void> _autoCategorise() async {
    setState(() => _autoBusy = true);
    try {
      final res = await context.read<ApiClient>().post('/category-rules/apply-all', {
        'onlyUncategorized': true,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Auto-matched ${res['updated']} of ${res['scanned']} uncategorised transactions',
            ),
          ),
        );
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _autoBusy = false);
    }
  }

  Future<void> _addTransaction() async {
    if (_accounts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add an account first')),
      );
      return;
    }
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => _AddTransactionDialog(
        accounts: _accounts,
        categories: _categories,
      ),
    );
    if (created == true) _load();
  }

  Future<void> _deleteTxn(String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete transaction?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true && mounted) {
      await context.read<ApiClient>().delete('/transactions/$id');
      _load();
    }
  }

  Future<void> _fixCategory(Map<String, dynamic> t) async {
    String? catId = t['categoryId'] as String?;
    var createRule = false;
    var applyToSimilar = true;
    final debit = t['direction'] == 'debit';
    final kind = debit ? 'expense' : 'income';
    final messenger = ScaffoldMessenger.of(context);
    final api = context.read<ApiClient>();
    final similar = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          return AlertDialog(
            title: const Text('Assign budget category'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      formatPayeeLabel(t['payee'], maxLen: 100),
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${directionLabel(t['direction'] as String)} · ${formatInr(t['amount'])} · ${formatDmy(t['bookedAt'])}',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'This groups the transaction in budgets and “spend by category”.',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 16),
                    CategoryPickerField(
                      categories: _categories,
                      kind: kind,
                      selectedId: catId,
                      label: 'Budget category',
                      helperText: debit ? 'Used for expense budgets' : 'Use Salary / Other income for credits',
                      noneLabel: '— Still uncategorised —',
                      onPicked: (c, created) => setS(() {
                        if (created && c != null) _categories = [..._categories, c];
                        catId = c?['id'] as String?;
                      }),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Also categorise other uncategorised transactions from the same merchant'),
                      value: applyToSimilar,
                      onChanged: (v) => setS(() => applyToSimilar = v ?? true),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Remember: auto-categorise similar descriptions'),
                      subtitle: const Text('Creates a rule from this payee text'),
                      value: createRule,
                      onChanged: (v) => setS(() => createRule = v ?? false),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          context.push('/categories');
                        },
                        icon: const Icon(Icons.category_outlined, size: 18),
                        label: const Text('Manage categories'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () async {
                  try {
                    final res = await api.patch('/transactions/${t['id']}/category', {
                      'categoryId': catId,
                      'createRule': createRule,
                      'applyToSimilar': applyToSimilar,
                    });
                    if (ctx.mounted) Navigator.pop(ctx, (res['similarUpdated'] as num?)?.toInt() ?? 0);
                  } catch (e) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
                    }
                  }
                },
                child: const Text('Save category'),
              ),
            ],
          );
        },
      ),
    );
    if (similar != null) {
      if (similar > 0) {
        messenger.showSnackBar(SnackBar(
          content: Text('Saved. $similar other transaction${similar == 1 ? '' : 's'} from the same merchant also categorised.'),
        ));
      }
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = layoutTierOf(context) == LayoutTier.compact;
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.max,
        children: [
          PageHeader(
            title: 'Transactions',
            subtitle: 'Money in and out of your accounts. Categories drive budgets and the overview charts.',
            actions: [
              if (compact)
                AddMenu(
                  onAddManual: _addTransaction,
                  onImport: () => context.push('/import'),
                  onReviewTransfers: _reviewTransfers,
                )
              else ...[
                OutlinedButton.icon(
                  onPressed: () => context.push('/import'),
                  icon: const Icon(Icons.upload_file, size: 18),
                  label: const Text('Import bank statement'),
                ),
                FilledButton.icon(
                  onPressed: _addTransaction,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add transaction manually'),
                ),
              ],
            ],
          ),
          ReviewQueueBanner(
            count: _reviewCount,
            busy: _autoBusy,
            onShowQueue: () {
              setState(() => _reviewOnly = true);
              _load();
            },
            onAutoCategorise: _autoCategorise,
            onReviewByMerchant: () => context.push('/review-merchants'),
          ),
          if (_categoryId != null && _categoryName != null && !_reviewOnly)
            Padding(
              padding: const EdgeInsets.only(bottom: kSpaceTight),
              child: FilterChip(
                avatar: const Icon(Icons.category_outlined, size: 18),
                label: Text('Category: $_categoryName — tap to show all'),
                selected: true,
                onSelected: (_) => _clearCategoryFilter(),
              ),
            ),
          if (!_reviewOnly)
            Padding(
              padding: const EdgeInsets.only(bottom: kSpaceTight),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 240,
                    child: DropdownButtonFormField<String?>(
                      isExpanded: true,
                      initialValue: _accounts.any((a) => (a as Map)['id'] == _accountId) ? _accountId : null,
                      decoration: const InputDecoration(labelText: 'Account', isDense: true),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('All accounts')),
                        for (final a in _accounts)
                          DropdownMenuItem<String?>(
                            value: (a as Map)['id'] as String,
                            child: Text(a['name'] as String, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) {
                        setState(() => _accountId = v);
                        _load();
                      },
                    ),
                  ),
                  FilterChip(
                    avatar: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('Transfers between my accounts only'),
                    selected: _transfersOnly,
                    onSelected: (v) {
                      setState(() => _transfersOnly = v);
                      _load();
                    },
                  ),
                  if (!compact)
                    TextButton.icon(
                      onPressed: _reviewTransfers,
                      icon: const Icon(Icons.compare_arrows, size: 18),
                      label: const Text('Review possible transfers'),
                    ),
                ],
              ),
            ),
          if (!_reviewOnly) ...[
            PeriodBar(
              period: _period,
              availableMonths: _availableMonths,
              availableYears: _availableYears,
              onChanged: (p) {
                setState(() => _period = p);
                _load();
              },
            ),
            const SizedBox(height: kSpaceSection),
          ],
          if (_reviewOnly)
            Padding(
              padding: const EdgeInsets.only(bottom: kSpaceBlock),
              child: FilterChip(
                label: const Text('Showing uncategorised only (all dates) — tap to return to the time range'),
                selected: true,
                onSelected: (_) {
                  setState(() => _reviewOnly = false);
                  _load();
                },
              ),
            ),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _items.isEmpty)
            EmptyState(
              icon: Icons.receipt_long,
              title: _reviewOnly ? 'All categorised' : 'No transactions in ${_period.label}',
              message: _reviewOnly
                  ? 'Nothing left to review.'
                  : 'Import a bank PDF or pick another time range above.',
              action: _reviewOnly
                  ? null
                  : OutlinedButton.icon(
                      onPressed: () => context.push('/import'),
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('Go to bank file import'),
                    ),
            ),
          if (!_loading && _items.isNotEmpty) ...[
            PageSection(
              title: _reviewOnly
                  ? 'Uncategorised transactions'
                  : _categoryName != null
                      ? '${_categoryName!} · ${_period.label}'
                      : 'All transactions · ${_period.label}',
              subtitle: _reviewOnly
                  ? 'Showing ${_items.length} of $_total. Tap a row to assign a budget category.'
                  : 'Showing ${_items.length} of $_total. Tap a row to change its category.',
              bottomGap: kSpaceTight,
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 24),
                itemCount: _items.length + (_items.length < _total ? 1 : 0),
                itemBuilder: (context, i) {
                  if (i == _items.length) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Center(
                        child: OutlinedButton.icon(
                          onPressed: _loadingMore ? null : _loadMore,
                          icon: const Icon(Icons.expand_more, size: 18),
                          label: Text(_loadingMore ? 'Loading…' : 'Load more (${_total - _items.length} left)'),
                        ),
                      ),
                    );
                  }
                  final t = _items[i] as Map<String, dynamic>;
                  return TransactionRowCard(
                    transaction: t,
                    onTap: () => _fixCategory(t),
                    onDelete: () => _deleteTxn(t['id'] as String),
                    onToggleTransfer: () => _toggleTransfer(t),
                    onLinkTransfer: () async {
                      if (await showLinkCandidatesDialog(context, t)) _load();
                    },
                    onTogglePersonal: () async {
                      if (await showPersonalDialog(context, context.read<ApiClient>(), t)) _load();
                    },
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AddTransactionDialog extends StatefulWidget {
  const _AddTransactionDialog({required this.accounts, required this.categories});

  final List<dynamic> accounts;
  final List<dynamic> categories;

  @override
  State<_AddTransactionDialog> createState() => _AddTransactionDialogState();
}

class _AddTransactionDialogState extends State<_AddTransactionDialog> {
  late String _accountId = widget.accounts.first['id'] as String;
  String? _categoryId;
  late List<dynamic> _cats = widget.categories;
  final _amount = TextEditingController();
  final _payee = TextEditingController();
  DateTime _date = DateTime.now();
  String _direction = 'debit';

  @override
  void dispose() {
    _amount.dispose();
    _payee.dispose();
    super.dispose();
  }

  String? _error;

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      helpText: 'When did this happen?',
    );
    if (picked != null) setState(() => _date = picked);
  }

  String get _dateLabel {
    final d = _date;
    return '${d.day.toString().padLeft(2, '0')} ${formatMonthKey('${d.year}-${d.month.toString().padLeft(2, '0')}')}';
  }

  Future<void> _save() async {
    final amt = double.tryParse(_amount.text.replaceAll(',', ''));
    if (amt == null || amt <= 0) {
      setState(() => _error = 'Enter an amount greater than zero.');
      return;
    }
    final api = context.read<ApiClient>();
    try {
      await api.post('/transactions', {
        'accountId': _accountId,
        'categoryId': _categoryId,
        'bookedAt': '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}',
        'amount': amt,
        'direction': _direction,
        'payee': _payee.text.trim().isEmpty ? null : _payee.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 500;
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DropdownButtonFormField<String>(
          initialValue: _accountId,
          decoration: const InputDecoration(labelText: 'Account'),
          items: [
            for (final a in widget.accounts)
              DropdownMenuItem(value: a['id'] as String, child: Text(a['name'] as String)),
          ],
          onChanged: (v) => setState(() => _accountId = v!),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _amount,
                decoration: const InputDecoration(labelText: 'Amount (INR)'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _direction,
                decoration: const InputDecoration(labelText: 'Type'),
                items: const [
                  DropdownMenuItem(value: 'debit', child: Text('Expense')),
                  DropdownMenuItem(value: 'credit', child: Text('Income')),
                ],
                onChanged: (v) => setState(() {
                  _direction = v!;
                  _categoryId = null;
                }),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _pickDate,
          icon: const Icon(Icons.event, size: 18),
          label: Text('Date: $_dateLabel (tap to change)'),
        ),
        const SizedBox(height: 12),
        TextField(controller: _payee, decoration: const InputDecoration(labelText: 'Payee / note')),
        const SizedBox(height: 12),
        CategoryPickerField(
          key: ValueKey(_direction),
          categories: _cats,
          kind: _direction == 'debit' ? 'expense' : 'income',
          selectedId: _categoryId,
          noneLabel: 'Uncategorized',
          onPicked: (c, created) => setState(() {
            if (created && c != null) _cats = [..._cats, c];
            _categoryId = c?['id'] as String?;
          }),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
      ],
    );

    return AlertDialog(
      title: const Text('Add transaction'),
      content: SizedBox(
        width: wide ? 480 : double.maxFinite,
        child: SingleChildScrollView(child: fields),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
