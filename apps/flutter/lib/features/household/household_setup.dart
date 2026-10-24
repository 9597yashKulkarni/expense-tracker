import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api/api_client.dart';
import '../../core/layout/breakpoints.dart';
import '../../core/theme/spacing.dart';
import 'household_widgets.dart';

/// Shown when the signed-in user is not in a household yet: create one or join with a code.
class HouseholdSetup extends StatelessWidget {
  const HouseholdSetup({super.key, required this.onJoined});

  /// Called with the household payload after a successful create or join.
  final void Function(Map<String, dynamic> household, {required bool created}) onJoined;

  @override
  Widget build(BuildContext context) {
    final compact = layoutTierOf(context) == LayoutTier.compact;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const HouseholdPrivacyNote(),
        const SizedBox(height: kSpaceBlock),
        ResponsiveSplit(
          compact: compact,
          equalHeight: true,
          children: [
            _CreateCard(onDone: (h) => onJoined(h, created: true)),
            _JoinCard(onDone: (h) => onJoined(h, created: false)),
          ],
        ),
        const SizedBox(height: kSpaceBlock),
        Text(
          'A household has up to 6 people. You can only be in one household at a time, and you can leave whenever you like - '
          'leaving immediately stops sharing all of your accounts.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            height: 1.45,
          ),
        ),
      ],
    );
  }
}

class _CreateCard extends StatefulWidget {
  const _CreateCard({required this.onDone});

  final ValueChanged<Map<String, dynamic>> onDone;

  @override
  State<_CreateCard> createState() => _CreateCardState();
}

class _CreateCardState extends State<_CreateCard> {
  final _name = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      showHouseholdSnack(context, 'Give your household a name first.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await context.read<ApiClient>().post('/household', {'name': name});
      widget.onDone(res['household'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) showHouseholdSnack(context, e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return HouseholdPanel(
      icon: Icons.add_home_outlined,
      title: 'Create a household',
      subtitle: 'Start a household and invite your partner, family or flatmates. You become its owner.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _create(),
            maxLength: 80,
            decoration: const InputDecoration(
              labelText: 'Household name',
              hintText: 'e.g. Sharma family',
              counterText: '',
            ),
          ),
          const SizedBox(height: kSpaceTight),
          FilledButton.icon(
            onPressed: _busy ? null : _create,
            icon: const Icon(Icons.home_outlined, size: 18),
            label: const Text('Create this household'),
          ),
        ],
      ),
    );
  }
}

class _JoinCard extends StatefulWidget {
  const _JoinCard({required this.onDone});

  final ValueChanged<Map<String, dynamic>> onDone;

  @override
  State<_JoinCard> createState() => _JoinCardState();
}

class _JoinCardState extends State<_JoinCard> {
  final _code = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    final code = _code.text.trim();
    if (code.isEmpty) {
      showHouseholdSnack(context, 'Enter the invite code you were given.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await context.read<ApiClient>().post('/household/join', {'code': code});
      widget.onDone(res['household'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) showHouseholdSnack(context, e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return HouseholdPanel(
      icon: Icons.vpn_key_outlined,
      title: 'Join with an invite code',
      subtitle: 'Ask the household owner for an invite code. Codes work once and expire after 7 days.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _code,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _join(),
            decoration: const InputDecoration(
              labelText: 'Invite code',
              hintText: 'ABCD-EFGH',
            ),
          ),
          const SizedBox(height: kSpaceTight),
          FilledButton.icon(
            onPressed: _busy ? null : _join,
            icon: const Icon(Icons.group_add_outlined, size: 18),
            label: const Text('Join this household'),
          ),
        ],
      ),
    );
  }
}
