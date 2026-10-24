import 'package:flutter/material.dart';

import 'create_category_dialog.dart';

/// Result of [showCategoryPicker]. [category] null means "no category".
class CategoryPick {
  const CategoryPick(this.category, {this.created = false});
  final Map<String, dynamic>? category;
  final bool created;
}

String categoryLabel(Map<String, dynamic>? c) =>
    c == null ? '' : '${c['icon'] ?? ''} ${c['name']}'.trim();

/// Searchable, kind-filtered category picker with an always-present
/// "Create new category..." action. Returns null when dismissed.
Future<CategoryPick?> showCategoryPicker(
  BuildContext context, {
  required List<dynamic> categories,
  required String kind,
  String? selectedId,
  String? noneLabel,
}) {
  return showDialog<CategoryPick>(
    context: context,
    builder: (_) => _CategoryPickerDialog(
      categories: categories,
      kind: kind,
      selectedId: selectedId,
      noneLabel: noneLabel,
    ),
  );
}

class _CategoryPickerDialog extends StatefulWidget {
  const _CategoryPickerDialog({
    required this.categories,
    required this.kind,
    this.selectedId,
    this.noneLabel,
  });

  final List<dynamic> categories;
  final String kind;
  final String? selectedId;
  final String? noneLabel;

  @override
  State<_CategoryPickerDialog> createState() => _CategoryPickerDialogState();
}

class _CategoryPickerDialogState extends State<_CategoryPickerDialog> {
  String _q = '';

  Future<void> _create() async {
    final created = await showCreateCategoryDialog(context, initialKind: widget.kind);
    if (created != null && mounted) Navigator.pop(context, CategoryPick(created, created: true));
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final all = widget.categories
        .cast<Map<String, dynamic>>()
        .where((c) => c['kind'] == widget.kind)
        .where((c) => q.isEmpty || '${c['name']}'.toLowerCase().contains(q))
        .toList()
      ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    final custom = all.where((c) => c['isSystem'] != true).toList();
    final builtIn = all.where((c) => c['isSystem'] == true).toList();
    final theme = Theme.of(context);

    Widget header(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(t, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
        );

    Widget tile(Map<String, dynamic> c) => ListTile(
          dense: true,
          leading: Text('${c['icon'] ?? '•'}', style: const TextStyle(fontSize: 20)),
          title: Text('${c['name']}'),
          trailing: c['id'] == widget.selectedId
              ? Icon(Icons.check, color: theme.colorScheme.primary)
              : (c['isSystem'] != true
                  ? Text('custom', style: theme.textTheme.labelSmall)
                  : null),
          onTap: () => Navigator.pop(context, CategoryPick(c)),
        );

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 620),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                autofocus: true,
                onChanged: (v) => setState(() => _q = v),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: widget.kind == 'income' ? 'Search income categories' : 'Search expense categories',
                ),
              ),
            ),
            ListTile(
              dense: true,
              leading: Icon(Icons.add_circle_outline, color: theme.colorScheme.primary),
              title: Text('+ Create new category…',
                  style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
              onTap: _create,
            ),
            if (widget.noneLabel != null)
              ListTile(
                dense: true,
                leading: const Icon(Icons.remove_circle_outline),
                title: Text(widget.noneLabel!),
                onTap: () => Navigator.pop(context, const CategoryPick(null)),
              ),
            const Divider(height: 1),
            Expanded(
              child: all.isEmpty
                  ? const Center(child: Text('No matching category. Create a new one above.'))
                  : ListView(
                      children: [
                        if (custom.isNotEmpty) header('YOUR CATEGORIES'),
                        for (final c in custom) tile(c),
                        if (builtIn.isNotEmpty) header('BUILT-IN'),
                        for (final c in builtIn) tile(c),
                      ],
                    ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Form-field style button that opens [showCategoryPicker].
class CategoryPickerField extends StatelessWidget {
  const CategoryPickerField({
    super.key,
    required this.categories,
    required this.kind,
    required this.selectedId,
    required this.onPicked,
    this.label = 'Category',
    this.helperText,
    this.noneLabel,
  });

  final List<dynamic> categories;
  final String kind;
  final String? selectedId;
  final String label;
  final String? helperText;

  /// When non-null the picker offers a "no category" row with this text.
  final String? noneLabel;

  /// Called with the chosen category (null = none). When `created` is true the
  /// category is new and the caller should add it to its own list.
  final void Function(Map<String, dynamic>? category, bool created) onPicked;

  @override
  Widget build(BuildContext context) {
    Map<String, dynamic>? sel;
    for (final c in categories) {
      if (c['id'] == selectedId) sel = c as Map<String, dynamic>;
    }
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () async {
        final r = await showCategoryPicker(
          context,
          categories: categories,
          kind: kind,
          selectedId: selectedId,
          noneLabel: noneLabel,
        );
        if (r != null) onPicked(r.category, r.created);
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          helperText: helperText,
          suffixIcon: const Icon(Icons.arrow_drop_down),
        ),
        child: Text(sel == null ? (noneLabel ?? 'Choose a category') : categoryLabel(sel)),
      ),
    );
  }
}
