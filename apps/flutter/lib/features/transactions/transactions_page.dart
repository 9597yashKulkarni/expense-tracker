import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/month_chips.dart';
import '../../core/widgets/page_header.dart';
import '../../core/widgets/page_section.dart';
import '../../core/widgets/transaction_row_card.dart';
import 'transaction_labels.dart';

class TransactionsPage extends StatefulWidget {
  const TransactionsPage({
    super.key,
    this.initialMonth,
    this.initialCategoryId,
    this.initialCategoryName,
    this.initialReviewOnly = false,
  });

  final String? initialMonth;
  final String? initialCategoryId;
  final String? initialCategoryName;
  final bool initialReviewOnly;

  @override
  State<TransactionsPage> createState() => _TransactionsPageState();
}

class _TransactionsPageState extends State<TransactionsPage> {
  late String _month;
  late bool _reviewOnly;
  String? _categoryId;
  String? _categoryName;
  List<dynamic> _items = [];
  List<dynamic> _accounts = [];
  List<dynamic> _categories = [];
  bool _loading = true;
  int _reviewCount = 0;
  bool _autoBusy = false;
  List<dynamic> _activeMonths = [];

  @override
  void initState() {
    super.initState();
    _month = widget.initialMonth ?? currentMonthKey();
    _reviewOnly = widget.initialReviewOnly;
    _categoryId = widget.initialCategoryId;
    _categoryName = widget.initialCategoryName;
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = context.read<ApiClient>();
    final txnPath = _buildTxnQueryPath();
    final results = await Future.wait([
      api.getList(txnPath),
      api.getList('/accounts'),
      api.getList('/categories'),
      api.get('/transactions/review-count'),
      api.get('/dashboard/summary?month=$_month'),
    ]);
    final dash = results[4] as Map<String, dynamic>;
    setState(() {
      _items = results[0] as List<dynamic>;
      _accounts = results[1] as List<dynamic>;
      _categories = results[2] as List<dynamic>;
      _reviewCount = (results[3] as Map<String, dynamic>)['count'] as int? ?? 0;
      _activeMonths = (dash['activeMonths'] as List?) ?? [];
      _loading = false;
    });
  }

  String _buildTxnQueryPath() {
    if (_reviewOnly) return '/transactions?needsReview=true';
    final q = <String, String>{'month': _month};
    if (_categoryId != null) q['categoryId'] = _categoryId!;
    final query = q.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&');
    return '/transactions?$query';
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
    if (ok == true) {
      await context.read<ApiClient>().delete('/transactions/$id');
      _load();
    }
  }

  Future<void> _fixCategory(Map<String, dynamic> t) async {
    String? catId = t['categoryId'] as String?;
    var createRule = false;
    final debit = t['direction'] == 'debit';
    final categoryChoices =
        _categories.where((c) => c['kind'] == (debit ? 'expense' : 'income')).toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          return AlertDialog(
            title: const Text('Assign budget category'),
            content: SizedBox(
              width: 420,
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
                    '${directionLabel(t['direction'] as String)} · ${formatInr(t['amount'])} · ${'${t['bookedAt']}'.split('T').first}',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'This groups the transaction in budgets and “spend by category”. '
                    'Optional: remember the rule for similar bank descriptions.',
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String?>(
                    value: catId,
                    decoration: InputDecoration(
                      labelText: 'Budget category',
                      helperText: debit ? 'Used for expense budgets' : 'Use Salary / Other income for credits',
                    ),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('— Still uncategorised —')),
                      for (final c in categoryChoices)
                        DropdownMenuItem(
                          value: c['id'] as String,
                          child: Text('${c['icon'] ?? ''} ${c['name']}'),
                        ),
                    ],
                    onChanged: (v) => setS(() => catId = v),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Remember: auto-categorise similar descriptions'),
                    subtitle: const Text('Creates a rule from this payee text'),
                    value: createRule,
                    onChanged: (v) => setS(() => createRule = v ?? false),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () async {
                  try {
                    await context.read<ApiClient>().patch('/transactions/${t['id']}/category', {
                      'categoryId': catId,
                      'createRule': createRule,
                    });
                    if (ctx.mounted) Navigator.pop(ctx, true);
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
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.max,
        children: [
          PageHeader(
            title: 'Transactions',
            subtitle: 'Money in and out of your accounts. Categories drive budgets and the overview charts.',
            actions: [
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
          ),
          ReviewQueueBanner(
            count: _reviewCount,
            busy: _autoBusy,
            onShowQueue: () {
              setState(() => _reviewOnly = true);
              _load();
            },
            onAutoCategorise: _autoCategorise,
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
          if (!_reviewOnly) ...[
            MonthChipBar(
              selectedMonth: _month,
              activeMonths: _activeMonths,
              onSelected: (m) {
                setState(() => _month = m);
                _load();
              },
            ),
            const SizedBox(height: kSpaceSection),
          ],
          if (_reviewOnly)
            Padding(
              padding: const EdgeInsets.only(bottom: kSpaceBlock),
              child: FilterChip(
                label: const Text('Showing uncategorised only — tap to return to month view'),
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
              title: _reviewOnly ? 'All categorised' : 'No transactions this month',
              message: _reviewOnly
                  ? 'Nothing left to review.'
                  : 'Import a bank PDF or pick another month above.',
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
                      ? '${_categoryName!} · ${MonthChipBar.formatMonthLabel(_month)}'
                      : 'All transactions in ${MonthChipBar.formatMonthLabel(_month)}',
              subtitle: _reviewOnly
                  ? 'Tap a row to assign a budget category.'
                  : 'Tap a row to change category or create a matching rule.',
              bottomGap: kSpaceTight,
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 24),
                itemCount: _items.length,
                itemBuilder: (context, i) {
                  final t = _items[i] as Map<String, dynamic>;
                  return TransactionRowCard(
                    transaction: t,
                    onTap: () => _fixCategory(t),
                    onDelete: () => _deleteTxn(t['id'] as String),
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

  Future<void> _save() async {
    final amt = double.tryParse(_amount.text.replaceAll(',', ''));
    if (amt == null || amt <= 0) return;
    final api = context.read<ApiClient>();
    await api.post('/transactions', {
      'accountId': _accountId,
      'categoryId': _categoryId,
      'bookedAt': '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}',
      'amount': amt,
      'direction': _direction,
      'payee': _payee.text.trim().isEmpty ? null : _payee.text.trim(),
    });
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 500;
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DropdownButtonFormField<String>(
          value: _accountId,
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
                value: _direction,
                decoration: const InputDecoration(labelText: 'Type'),
                items: const [
                  DropdownMenuItem(value: 'debit', child: Text('Expense')),
                  DropdownMenuItem(value: 'credit', child: Text('Income')),
                ],
                onChanged: (v) => setState(() => _direction = v!),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(controller: _payee, decoration: const InputDecoration(labelText: 'Payee / note')),
        const SizedBox(height: 12),
        DropdownButtonFormField<String?>(
          value: _categoryId,
          decoration: const InputDecoration(labelText: 'Category'),
          items: [
            const DropdownMenuItem(value: null, child: Text('Uncategorized')),
            for (final c in widget.categories)
              DropdownMenuItem(value: c['id'] as String, child: Text('${c['icon'] ?? ''} ${c['name']}')),
          ],
          onChanged: (v) => setState(() => _categoryId = v),
        ),
      ],
    );

    return AlertDialog(
      title: const Text('Add transaction'),
      content: SizedBox(
        width: wide ? 480 : double.maxFinite,
        child: fields,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
