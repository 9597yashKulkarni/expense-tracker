import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';
import 'transaction_labels.dart';

class TransactionsPage extends StatefulWidget {
  const TransactionsPage({super.key});

  @override
  State<TransactionsPage> createState() => _TransactionsPageState();
}

class _TransactionsPageState extends State<TransactionsPage> {
  String _month = currentMonthKey();
  bool _reviewOnly = false;
  List<dynamic> _items = [];
  List<dynamic> _accounts = [];
  List<dynamic> _categories = [];
  bool _loading = true;
  int _reviewCount = 0;
  bool _autoBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = context.read<ApiClient>();
    final txnPath = _reviewOnly ? '/transactions?needsReview=true' : '/transactions?month=$_month';
    final results = await Future.wait([
      api.getList(txnPath),
      api.getList('/accounts'),
      api.getList('/categories'),
      api.get('/transactions/review-count'),
    ]);
    setState(() {
      _items = results[0] as List<dynamic>;
      _accounts = results[1] as List<dynamic>;
      _categories = results[2] as List<dynamic>;
      _reviewCount = (results[3] as Map<String, dynamic>)['count'] as int? ?? 0;
      _loading = false;
    });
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

  Future<void> _pickMonth() async {
    final parts = _month.split('-');
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(int.parse(parts[0]), int.parse(parts[1])),
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
    );
    if (picked != null) {
      setState(() {
        _month = '${picked.year}-${picked.month.toString().padLeft(2, '0')}';
        _reviewOnly = false;
      });
      _load();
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
    final tier = layoutTierOf(context);
    final wide = tier != LayoutTier.compact;

    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.max,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Transactions',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'import') context.push('/import');
                  if (v == 'rules') context.push('/rules');
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'import', child: Text('Import')),
                  PopupMenuItem(value: 'rules', child: Text('Category rules')),
                ],
              ),
              FilledButton.icon(onPressed: _addTransaction, icon: const Icon(Icons.add), label: const Text('Add')),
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
          if (!_reviewOnly)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _pickMonth,
                icon: const Icon(Icons.calendar_month),
                label: Text('Month: $_month'),
              ),
            ),
          Wrap(
            spacing: 8,
            children: [
              FilterChip(
                label: Text(_reviewOnly ? 'Showing uncategorised only' : 'Uncategorised only'),
                selected: _reviewOnly,
                onSelected: (v) {
                  setState(() => _reviewOnly = v);
                  _load();
                },
              ),
              if (_reviewOnly)
                ActionChip(
                  label: const Text('Back to month view'),
                  onPressed: () {
                    setState(() => _reviewOnly = false);
                    _load();
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (wide && !_loading && _items.isNotEmpty) const TransactionColumnGuide(),
          if (wide && !_loading && _items.isNotEmpty) const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _items.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _reviewOnly
                      ? 'Nothing waiting for a category — nice work.'
                      : 'No transactions in $_month. Try another month or import a statement.',
                ),
              ),
            ),
          if (!_loading && _items.isNotEmpty && wide)
            Expanded(
              child: _TransactionTable(
                items: _items,
                onDelete: _deleteTxn,
                onFixCategory: _fixCategory,
              ),
            ),
          if (!_loading && _items.isNotEmpty && !wide)
            Expanded(
              child: ListView.builder(
                itemCount: _items.length,
                itemBuilder: (context, i) {
                  final t = _items[i] as Map<String, dynamic>;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _TransactionTile(
                      item: t,
                      onDelete: () => _deleteTxn(t['id'] as String),
                      onFix: () => _fixCategory(t),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _TransactionTable extends StatelessWidget {
  const _TransactionTable({required this.items, required this.onDelete, required this.onFixCategory});

  final List<dynamic> items;
  final void Function(String id) onDelete;
  final void Function(Map<String, dynamic> t) onFixCategory;

  @override
  Widget build(BuildContext context) {
    return ScrollableTableFrame(
      table: DataTable(
          showCheckboxColumn: false,
          columnSpacing: 20,
          horizontalMargin: 16,
          columns: [
            txnColumn('When', 'Bank booking date'),
            txnColumn('Description', 'Who you paid or who paid you'),
            txnColumn('Account', 'Your bank / wallet'),
            txnColumn('Budget category', 'Feeds budgets & charts'),
            txnColumn('Status', 'Whether you still need to categorise'),
            txnColumn('Amount', 'Spent (−) or received (+)'),
            const DataColumn(label: Text('Actions')),
          ],
          rows: [
            for (final raw in items)
              () {
                final t = raw as Map<String, dynamic>;
                final debit = t['direction'] == 'debit';
                return DataRow(
                  cells: [
                    DataCell(SizedBox(width: 96, child: Text('${t['bookedAt']}'.split('T').first))),
                    DataCell(
                      SizedBox(
                        width: 280,
                        child: Text(
                          formatPayeeLabel(t['payee']),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          softWrap: true,
                        ),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: 120,
                        child: Text(
                          formatPayeeLabel(t['accountName'], maxLen: 40),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: 140,
                        child: Text(
                          t['categoryName'] != null
                              ? '${t['categoryIcon'] ?? ''} ${t['categoryName']}'
                              : '—',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: 130,
                        child: t['needsReview'] == true
                            ? ActionChip(
                                label: const Text('Assign category'),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => onFixCategory(t),
                              )
                            : Chip(
                                label: const Text('OK'),
                                visualDensity: VisualDensity.compact,
                                backgroundColor: Colors.green.shade50,
                              ),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: 100,
                        child: Text(
                          '${debit ? '−' : '+'}${formatInr(t['amount'])}',
                          style: TextStyle(color: debit ? Colors.orange.shade800 : Colors.green.shade800),
                        ),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: 96,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Assign category',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.sell_outlined, size: 20),
                              onPressed: () => onFixCategory(t),
                            ),
                            IconButton(
                              tooltip: 'Delete',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: () => onDelete(t['id'] as String),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }(),
          ],
        ),
    );
  }
}

class _TransactionTile extends StatelessWidget {
  const _TransactionTile({required this.item, required this.onDelete, required this.onFix});

  final dynamic item;
  final VoidCallback onDelete;
  final VoidCallback onFix;

  @override
  Widget build(BuildContext context) {
    final t = item as Map<String, dynamic>;
    final debit = t['direction'] == 'debit';
    final needsReview = t['needsReview'] == true;
    return Card(
      child: ListTile(
        title: Text(formatPayeeLabel(t['payee'], maxLen: 120)),
        subtitle: Text(
          '${'${t['bookedAt']}'.split('T').first} · ${t['accountName'] ?? ''}\n'
          '${needsReview ? 'Needs budget category' : '${t['categoryName'] ?? 'Uncategorised'}'}',
        ),
        isThreeLine: true,
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              '${debit ? '−' : '+'}${formatInr(t['amount'])}',
              style: TextStyle(fontWeight: FontWeight.w600, color: debit ? Colors.orange.shade800 : Colors.green.shade800),
            ),
            if (needsReview)
              Text('Tap to categorise', style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
        onTap: onFix,
        onLongPress: onDelete,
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
