import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import 'emoji_picker.dart';

/// Opens the "Create category" dialog. Returns the created category map
/// (as returned by the API) or null when cancelled.
Future<Map<String, dynamic>?> showCreateCategoryDialog(
  BuildContext context, {
  String initialKind = 'expense',
}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (_) => _CreateCategoryDialog(initialKind: initialKind),
  );
}

class _CreateCategoryDialog extends StatefulWidget {
  const _CreateCategoryDialog({required this.initialKind});
  final String initialKind;

  @override
  State<_CreateCategoryDialog> createState() => _CreateCategoryDialogState();
}

class _CreateCategoryDialogState extends State<_CreateCategoryDialog> {
  final _name = TextEditingController();
  final _icon = TextEditingController(text: '📦');
  final _keywords = TextEditingController();
  late String _kind = widget.initialKind;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _icon.dispose();
    _keywords.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the category a name.');
      return;
    }
    final keywords = _keywords.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      final res = await context.read<ApiClient>().post('/categories', {
        'name': name,
        'kind': _kind,
        if (_icon.text.trim().isNotEmpty) 'icon': _icon.text.trim(),
        if (keywords.isNotEmpty) 'keywords': keywords,
      });
      final matched = (res['retaggedCount'] as num?)?.toInt() ?? 0;
      messenger.showSnackBar(SnackBar(
        content: Text(matched > 0
            ? 'Created. $matched uncategorised transaction${matched == 1 ? ' was' : 's were'} matched.'
            : 'Created “$name”.'),
      ));
      if (mounted) Navigator.pop(context, res);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create a custom category'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Category name'),
              ),
              const SizedBox(height: 16),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'expense', label: Text('Expense')),
                  ButtonSegment(value: 'income', label: Text('Income')),
                ],
                selected: {_kind},
                onSelectionChanged: (s) => setState(() => _kind = s.first),
              ),
              const SizedBox(height: 16),
              Text('Icon', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              EmojiPicker(controller: _icon, onChanged: () => setState(() {})),
              const SizedBox(height: 16),
              TextField(
                controller: _keywords,
                decoration: const InputDecoration(
                  labelText: 'Auto-assign when the payee contains',
                  helperText:
                      'Optional, comma-separated words, e.g. “zerodha, groww”. Matching uncategorised transactions are tagged now and future imports too.',
                  helperMaxLines: 3,
                ),
                minLines: 1,
                maxLines: 3,
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Creating…' : 'Create category'),
        ),
      ],
    );
  }
}
