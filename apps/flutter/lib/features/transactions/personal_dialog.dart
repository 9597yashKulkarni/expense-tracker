import 'package:flutter/material.dart';

import '../../core/api/api_client.dart';
import '../../core/utils/display_text.dart';

/// Lets the user mark one transaction (optionally every one from the same merchant) as personal,
/// i.e. hidden from household views. Returns true when something changed.
Future<bool> showPersonalDialog(BuildContext context, ApiClient api, Map<String, dynamic> t) async {
  var personal = t['isPersonal'] != true;
  var allMerchant = false;
  final messenger = ScaffoldMessenger.of(context);
  final changed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Household visibility'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(formatPayeeLabel(t['payee'], maxLen: 100), style: Theme.of(ctx).textTheme.titleSmall),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Mark as personal (not household)'),
                subtitle: const Text(
                  'Personal transactions stay in your own dashboard but are left out of the shared household spending, budgets and lists.',
                ),
                value: personal,
                onChanged: (v) => setS(() => personal = v),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(personal
                    ? 'Also mark all from this merchant (including future imports)'
                    : 'Also unmark all from this merchant'),
                value: allMerchant,
                onChanged: (v) => setS(() => allMerchant = v ?? false),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save household visibility'),
          ),
        ],
      ),
    ),
  );
  if (changed != true) return false;
  try {
    await api.patch('/transactions/${t['id']}/personal', {
      'isPersonal': personal,
      'applyToMerchant': allMerchant,
    });
    messenger.showSnackBar(SnackBar(
      content: Text(personal ? 'Marked as personal - hidden from household views.' : 'Now included in household views.'),
    ));
    return true;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    return false;
  }
}
