import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/widgets/page_header.dart';
import '../categories/category_picker.dart';

class RulesPage extends StatefulWidget {
  const RulesPage({super.key});

  @override
  State<RulesPage> createState() => _RulesPageState();
}

class _RulesPageState extends State<RulesPage> {
  List<dynamic> _rules = [];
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
    final results = await Future.wait([api.getList('/category-rules'), api.getList('/categories')]);
    setState(() {
      _rules = results[0];
      _categories = results[1].where((c) => c['kind'] == 'expense').toList();
      _loading = false;
    });
  }

  Future<void> _addRule() async {
    if (_categories.isEmpty) return;
    String catId = _categories.first['id'] as String;
    final match = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => AlertDialog(
        title: const Text('New categorisation rule'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: match,
              decoration: const InputDecoration(labelText: 'If payee contains…'),
            ),
            const SizedBox(height: 12),
            CategoryPickerField(
              categories: _categories,
              kind: 'expense',
              selectedId: catId,
              onPicked: (c, created) => setS(() {
                if (c == null) return;
                if (created) _categories = [..._categories, c];
                catId = c['id'] as String;
              }),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (match.text.trim().length < 2) return;
              await context.read<ApiClient>().post('/category-rules', {
                'matchType': 'payee_contains',
                'matchValue': match.text.trim(),
                'categoryId': catId,
              });
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('Save'),
          ),
        ],
      )),
    );
    if (ok == true) _load();
  }

  Future<void> _deleteRule(String id) async {
    await context.read<ApiClient>().delete('/category-rules/$id');
    _load();
  }

  Future<void> _applyAll() async {
    final scope = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apply all rules'),
        content: const Text(
          'Re-run every categorisation rule against your transactions.\n\n'
          '• Uncategorized only — rows with no category or still in review\n'
          '• All transactions — may override categories you set manually',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Uncategorized only'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('All transactions'),
          ),
        ],
      ),
    );
    if (scope == null || !mounted) return;

    setState(() => _loading = true);
    try {
      final res = await context.read<ApiClient>().post('/category-rules/apply-all', {
        'onlyUncategorized': scope,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Updated ${res['updated']} of ${res['scanned']} transactions')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Category rules',
            subtitle: 'When payee text matches, transactions get the category you choose — useful after bank imports.',
            actions: [
              OutlinedButton.icon(
                onPressed: () => context.push('/categories'),
                icon: const Icon(Icons.category_outlined, size: 18),
                label: const Text('Manage categories'),
              ),
              OutlinedButton(
                onPressed: _loading ? null : _applyAll,
                child: const Text('Re-run all rules on transactions'),
              ),
              FilledButton.icon(
                onPressed: _addRule,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Create new matching rule'),
              ),
            ],
          ),
          const SizedBox(height: kSpaceBlock),
          if (_loading) const LinearProgressIndicator(),
          if (!_loading && _rules.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(24), child: Text('No rules yet.'))),
          ..._rules.map((r) {
            final m = r as Map<String, dynamic>;
            return Card(
              child: ListTile(
                title: Text('Payee contains "${m['matchValue']}"'),
                subtitle: Text('→ ${m['categoryIcon'] ?? ''} ${m['categoryName']}'),
                trailing: IconButton(
                  tooltip: 'Delete this rule',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteRule(m['id'] as String),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}
