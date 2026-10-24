import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/utils/json_parse.dart';
import 'investment_format.dart';

double? _parseNumber(String text) {
  final cleaned = text.replaceAll(',', '').replaceAll('₹', '').trim();
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

String _plain(num? value) {
  if (value == null) return '';
  final text = value.toStringAsFixed(6);
  return text.replaceFirst(RegExp(r'\.?0+$'), '');
}

final _decimalInput = FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'));

/// Adds a manual holding. With no investment account yet, also asks for one to create.
class AddHoldingDialog extends StatefulWidget {
  const AddHoldingDialog({super.key, required this.accounts});

  final List<dynamic> accounts;

  @override
  State<AddHoldingDialog> createState() => _AddHoldingDialogState();
}

class _AddHoldingDialogState extends State<AddHoldingDialog> {
  late String? _accountId = widget.accounts.isEmpty
      ? null
      : widget.accounts.first['id'] as String;
  String _newAccountKind = 'mf';
  final _newAccountName = TextEditingController(text: 'My investments');
  String _type = 'mutual_fund';
  final _name = TextEditingController();
  final _symbol = TextEditingController();
  final _qty = TextEditingController();
  final _price = TextEditingController();
  final _cost = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _newAccountName.dispose();
    _name.dispose();
    _symbol.dispose();
    _qty.dispose();
    _price.dispose();
    _cost.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = _parseNumber(_qty.text);
    final price = _parseNumber(_price.text);
    final cost = _parseNumber(_cost.text);
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Enter the name of the fund, stock or bond');
      return;
    }
    if (qty == null || qty < 0) {
      setState(() => _error = 'Enter how many units or shares you hold');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = context.read<ApiClient>();
      var accountId = _accountId;
      if (accountId == null) {
        final acc = await api.post('/accounts', {
          'name': _newAccountName.text.trim().isEmpty
              ? 'My investments'
              : _newAccountName.text.trim(),
          'kind': _newAccountKind,
          'purpose': 'investment',
        });
        accountId = acc['id'] as String;
      }
      await api.post('/holdings', {
        'accountId': accountId,
        'name': _name.text.trim(),
        'holdingType': _type,
        if (_symbol.text.trim().isNotEmpty) 'symbolOrIsin': _symbol.text.trim(),
        'quantity': qty,
        'unitPriceInr': ?price,
        'costValueInr': ?cost,
        'asOfDate': DateTime.now().toIso8601String().split('T').first,
      });
      if (mounted) Navigator.pop(context, true);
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
      title: const Text('Add an investment holding'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.accounts.isEmpty) ...[
                Text(
                  'You have no investment account yet - one will be created.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _newAccountName,
                  decoration: const InputDecoration(
                    labelText: 'New account name',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _newAccountKind,
                  decoration: const InputDecoration(labelText: 'Account type'),
                  items: const [
                    DropdownMenuItem(
                      value: 'mf',
                      child: Text('Mutual fund folios'),
                    ),
                    DropdownMenuItem(
                      value: 'demat',
                      child: Text('Demat / broker'),
                    ),
                    DropdownMenuItem(value: 'fd', child: Text('Deposits')),
                    DropdownMenuItem(value: 'other', child: Text('Other')),
                  ],
                  onChanged: (v) => setState(() => _newAccountKind = v!),
                ),
              ] else
                DropdownButtonFormField<String>(
                  initialValue: _accountId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Held in account'),
                  items: [
                    for (final a in widget.accounts)
                      DropdownMenuItem(
                        value: a['id'] as String,
                        child: Text(a['name'] as String),
                      ),
                  ],
                  onChanged: (v) => setState(() => _accountId = v),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _type,
                decoration: const InputDecoration(labelText: 'Type'),
                items: [
                  for (final t in kHoldingTypes)
                    DropdownMenuItem(value: t, child: Text(holdingTypeLabel(t))),
                ],
                onChanged: (v) => setState(() => _type = v!),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name / scheme'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _symbol,
                decoration: const InputDecoration(
                  labelText: 'ISIN or symbol (optional)',
                  helperText:
                      'A mutual fund ISIN (INF...) lets AMFI refresh its price',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _qty,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [_decimalInput],
                decoration: const InputDecoration(labelText: 'Units / quantity'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _price,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [_decimalInput],
                decoration: const InputDecoration(
                  labelText: 'Price per unit (INR, optional)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _cost,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [_decimalInput],
                decoration: const InputDecoration(
                  labelText: 'Total amount invested (INR, optional)',
                  helperText: 'Used to show your gain or loss',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving...' : 'Save this holding'),
        ),
      ],
    );
  }
}

/// Edit quantity, price, cost, name and type of an existing holding.
class EditHoldingDialog extends StatefulWidget {
  const EditHoldingDialog({super.key, required this.holding});

  final Map<String, dynamic> holding;

  @override
  State<EditHoldingDialog> createState() => _EditHoldingDialogState();
}

class _EditHoldingDialogState extends State<EditHoldingDialog> {
  late final _name = TextEditingController(text: asString(widget.holding['name']));
  late final _qty = TextEditingController(
    text: _plain(widget.holding['quantity'] as num?),
  );
  late final _price = TextEditingController(
    text: _plain(widget.holding['unitPriceInr'] as num?),
  );
  late final _cost = TextEditingController(
    text: _plain(widget.holding['costValueInr'] as num?),
  );
  late String _type = (widget.holding['holdingType'] as String?) ?? 'other';
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _qty.dispose();
    _price.dispose();
    _cost.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final qty = _parseNumber(_qty.text);
    if (_name.text.trim().isEmpty || qty == null || qty < 0) {
      setState(() => _error = 'Enter a name and a valid quantity');
      return;
    }
    final price = _parseNumber(_price.text);
    final cost = _parseNumber(_cost.text);
    final old = widget.holding;
    final body = <String, dynamic>{
      'name': _name.text.trim(),
      'quantity': qty,
      'holdingType': _type,
      'costValueInr': cost,
    };
    if (price != (old['unitPriceInr'] as num?)?.toDouble()) {
      body['unitPriceInr'] = price;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<ApiClient>().patch('/holdings/${old['id']}', body);
      if (mounted) Navigator.pop(context, true);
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
    final fromImport = widget.holding['source'] != 'manual';
    return AlertDialog(
      title: const Text('Edit holding'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (fromImport) ...[
                Text(
                  'This holding came from an imported statement. Importing a newer '
                  'statement will overwrite quantity and price again.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name / scheme'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _type,
                decoration: const InputDecoration(labelText: 'Type'),
                items: [
                  for (final t in kHoldingTypes)
                    DropdownMenuItem(value: t, child: Text(holdingTypeLabel(t))),
                ],
                onChanged: (v) => setState(() => _type = v!),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _qty,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [_decimalInput],
                decoration: const InputDecoration(labelText: 'Units / quantity'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _price,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [_decimalInput],
                decoration: const InputDecoration(
                  labelText: 'Price per unit (INR)',
                  helperText: 'Saving a new price marks it as entered by you today',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _cost,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [_decimalInput],
                decoration: const InputDecoration(
                  labelText: 'Total amount invested (INR)',
                  helperText: 'Leave empty if unknown',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Saving...' : 'Save changes'),
        ),
      ],
    );
  }
}

Future<bool> confirmDeleteHolding(
  BuildContext context,
  Map<String, dynamic> holding,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Delete this holding?'),
      content: Text(
        '"${holding['name']}" will be removed from your portfolio and net worth. '
        'Importing a statement that still lists it will add it back.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Keep holding'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(ctx).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Delete holding'),
        ),
      ],
    ),
  );
  return ok == true;
}
