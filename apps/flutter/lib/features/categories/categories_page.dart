import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/page_header.dart';
import 'create_category_dialog.dart';
import 'emoji_picker.dart';

class CategoriesPage extends StatefulWidget {
  const CategoriesPage({super.key});

  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final list = await context.read<ApiClient>().getList('/categories');
      _items = list.cast<Map<String, dynamic>>();
      _error = null;
    } catch (e) {
      _error = e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _create([String kind = 'expense']) async {
    final c = await showCreateCategoryDialog(context, initialKind: kind);
    if (c != null) _load();
  }

  Future<void> _edit(Map<String, dynamic> c) async {
    final name = TextEditingController(text: '${c['name']}');
    final icon = TextEditingController(text: '${c['icon'] ?? ''}');
    String? error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Edit “${c['name']}”'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(controller: name, decoration: const InputDecoration(labelText: 'Category name')),
                  const SizedBox(height: 16),
                  EmojiPicker(controller: icon, onChanged: () => setS(() {})),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                if (name.text.trim().isEmpty) {
                  setS(() => error = 'Name cannot be empty.');
                  return;
                }
                try {
                  await context.read<ApiClient>().patch('/categories/${c['id']}', {
                    'name': name.text.trim(),
                    'icon': icon.text.trim(),
                  });
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  setS(() => error = e.toString());
                }
              },
              child: const Text('Save changes'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) _load();
  }

  Future<void> _delete(Map<String, dynamic> c) async {
    final count = (c['txnCount'] as num?)?.toInt() ?? 0;
    final others = _items.where((o) => o['kind'] == c['kind'] && o['id'] != c['id']).toList()
      ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    String target = 'none';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Delete “${c['name']}”?'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (count == 0)
                  const Text('No transactions use this category.')
                else ...[
                  Text('$count transaction${count == 1 ? '' : 's'} use this category.'),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: target,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: 'Move its $count transactions to…'),
                    items: [
                      const DropdownMenuItem(value: 'none', child: Text('Leave uncategorised')),
                      for (final o in others)
                        DropdownMenuItem(
                          value: o['id'] as String,
                          child: Text('${o['icon'] ?? ''} ${o['name']}', overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) => setS(() => target = v ?? 'none'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep category')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete category'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final res = await context.read<ApiClient>().delete(
            '/categories/${c['id']}?reassignTo=${Uri.encodeComponent(count == 0 ? 'none' : target)}',
          );
      final moved = (res['reassigned'] as num?)?.toInt() ?? 0;
      final un = (res['unassigned'] as num?)?.toInt() ?? 0;
      _snack('Deleted “${c['name']}”. $moved moved, $un left uncategorised.');
      _load();
    } catch (e) {
      _snack(e.toString());
    }
  }

  Widget _section(String title, String kind) {
    final list = _items.where((c) => c['kind'] == kind).toList()
      ..sort((a, b) {
        final cs = (a['isSystem'] == true ? 1 : 0) - (b['isSystem'] == true ? 1 : 0);
        return cs != 0 ? cs : '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase());
      });
    final w = MediaQuery.sizeOf(context).width;
    final tier = layoutTierOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('$title (${list.length})',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            ),
            TextButton.icon(
              onPressed: () => _create(kind),
              icon: const Icon(Icons.add, size: 18),
              label: Text('Add ${kind == 'income' ? 'income' : 'expense'} category'),
            ),
          ],
        ),
        const SizedBox(height: kSpaceTight),
        LayoutBuilder(builder: (context, box) {
          final cols = tier == LayoutTier.compact ? 1 : (box.maxWidth > 900 ? 3 : 2);
          const gap = 12.0;
          final cardW = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final c in list)
                SizedBox(
                  width: cardW.isFinite && w > 0 ? cardW : null,
                  child: _CategoryCard(
                    category: c,
                    onEdit: () => _edit(c),
                    onDelete: c['isSystem'] == true ? null : () => _delete(c),
                  ),
                ),
            ],
          );
        }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveContent(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Categories',
            subtitle: 'Built-in categories can be renamed; custom ones can also be deleted. '
                'Categories drive budgets and the spending charts.',
            actions: [
              OutlinedButton.icon(
                onPressed: () => context.push('/rules'),
                icon: const Icon(Icons.rule, size: 18),
                label: const Text('Open category rules'),
              ),
              FilledButton.icon(
                onPressed: () => _create(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Create a custom category'),
              ),
            ],
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            EmptyState(icon: Icons.error_outline, title: 'Could not load categories', message: _error),
          if (!_loading && _error == null)
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 24),
                children: [
                  _section('Expense categories', 'expense'),
                  const SizedBox(height: kSpaceSection),
                  _section('Income categories', 'income'),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _CategoryCard extends StatelessWidget {
  const _CategoryCard({required this.category, required this.onEdit, this.onDelete});

  final Map<String, dynamic> category;
  final VoidCallback onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final system = category['isSystem'] == true;
    final n = (category['txnCount'] as num?)?.toInt() ?? 0;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Row(
          children: [
            Text('${category['icon'] ?? '•'}', style: const TextStyle(fontSize: 26)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${category['name']}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text('$n transaction${n == 1 ? '' : 's'}',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: system ? theme.colorScheme.surfaceContainerHighest : theme.colorScheme.primaryContainer,
              ),
              child: Text(system ? 'built-in' : 'custom', style: theme.textTheme.labelSmall),
            ),
            IconButton(tooltip: 'Rename or change icon', icon: const Icon(Icons.edit_outlined, size: 20), onPressed: onEdit),
            if (onDelete != null)
              IconButton(tooltip: 'Delete this category', icon: const Icon(Icons.delete_outline, size: 20), onPressed: onDelete)
            else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}
