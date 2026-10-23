import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/utils/display_text.dart';
import '../../core/utils/format_inr.dart';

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
    ]);
    setState(() {
      _items = results[0];
      _accounts = results[1];
      _categories = results[2].where((c) => c['kind'] == 'expense').toList();
      _loading = false;
    });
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
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Set category'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String?>(
                value: catId,
                decoration: const InputDecoration(labelText: 'Category'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Uncategorized')),
                  for (final c in _categories)
                    DropdownMenuItem(value: c['id'] as String, child: Text('${c['name']}')),
                ],
                onChanged: (v) => setS(() => catId = v),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Save rule for similar payees'),
                value: createRule,
                onChanged: (v) => setS(() => createRule = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                await context.read<ApiClient>().patch('/transactions/${t['id']}/category', {
                  'categoryId': catId,
                  'createRule': createRule,
                });
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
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
          Wrap(
            spacing: 8,
            children: [
              FilterChip(
                label: const Text('Needs review'),
                selected: _reviewOnly,
                onSelected: (v) {
                  setState(() => _reviewOnly = v);
                  _load();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _items.isEmpty)
            const Card(child: Padding(padding: EdgeInsets.all(24), child: Text('No transactions this month.'))),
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
          columns: const [
            DataColumn(label: Text('Date')),
            DataColumn(label: Text('Payee')),
            DataColumn(label: Text('Account')),
            DataColumn(label: Text('Category')),
            DataColumn(label: Text('Amount'), numeric: true),
            DataColumn(label: Text('')),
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
                          '${t['needsReview'] == true ? '⚑ ' : ''}${t['categoryName'] ?? 'Uncategorized'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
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
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.label_outline, size: 20),
                              onPressed: () => onFixCategory(t),
                            ),
                            IconButton(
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
    return Card(
      child: ListTile(
        title: Text(formatPayeeLabel(t['payee'], maxLen: 120)),
        subtitle: Text('${t['bookedAt']}'.split('T').first),
        trailing: Text(
          '${debit ? '−' : '+'}${formatInr(t['amount'])}',
          style: TextStyle(fontWeight: FontWeight.w600, color: debit ? Colors.orange.shade800 : Colors.green.shade800),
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
