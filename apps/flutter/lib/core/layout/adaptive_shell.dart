import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'breakpoints.dart';

class ShellDestination {
  const ShellDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.path,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final String path;
}

const shellDestinations = [
  ShellDestination(
    label: 'Dashboard',
    icon: Icons.dashboard_outlined,
    selectedIcon: Icons.dashboard,
    path: '/',
  ),
  ShellDestination(
    label: 'Transactions',
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long,
    path: '/transactions',
  ),
  ShellDestination(
    label: 'Import',
    icon: Icons.upload_file_outlined,
    selectedIcon: Icons.upload_file,
    path: '/import',
  ),
  ShellDestination(
    label: 'Accounts',
    icon: Icons.account_balance_outlined,
    selectedIcon: Icons.account_balance,
    path: '/accounts',
  ),
  ShellDestination(
    label: 'Budgets',
    icon: Icons.track_changes_outlined,
    selectedIcon: Icons.track_changes,
    path: '/budgets',
  ),
  ShellDestination(
    label: 'Household',
    icon: Icons.family_restroom_outlined,
    selectedIcon: Icons.family_restroom,
    path: '/household',
  ),
  ShellDestination(
    label: 'Rules',
    icon: Icons.rule_outlined,
    selectedIcon: Icons.rule,
    path: '/rules',
  ),
  ShellDestination(
    label: 'Investments',
    icon: Icons.diamond_outlined,
    selectedIcon: Icons.diamond,
    path: '/net-worth',
  ),
];

int _selectedIndex(String location) {
  // Pages that are not in the nav highlight their parent section.
  if (location.startsWith('/categories')) {
    return shellDestinations.indexWhere((d) => d.path == '/rules');
  }
  if (location.startsWith('/review-merchants')) {
    return shellDestinations.indexWhere((d) => d.path == '/transactions');
  }
  for (var i = 0; i < shellDestinations.length; i++) {
    final p = shellDestinations[i].path;
    if (p == '/') {
      if (location == '/') return i;
    } else if (location.startsWith(p)) {
      return i;
    }
  }
  return 0;
}

class AdaptiveShell extends StatelessWidget {
  const AdaptiveShell({
    super.key,
    required this.child,
    this.displayName,
    this.onSignOut,
  });

  final Widget child;
  final String? displayName;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final location = GoRouterState.of(context).uri.toString();
    final index = _selectedIndex(location);

    if (tier == LayoutTier.compact) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Expense Tracker'),
          actions: [
            if (onSignOut != null)
              IconButton(
                tooltip: 'Sign out of your account',
                onPressed: onSignOut,
                icon: const Icon(Icons.logout),
              ),
          ],
        ),
        body: SelectionArea(child: child),
        bottomNavigationBar: _CompactNav(selectedIndex: index),
      );
    }

    final extended = tier == LayoutTier.expanded;

    return Scaffold(
      body: Row(
        children: [
          _SideNav(
            extended: extended,
            selectedIndex: index,
            displayName: displayName,
            onSignOut: onSignOut,
          ),
          Expanded(
            child: ColoredBox(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: SelectionArea(child: child),
            ),
          ),
        ],
      ),
    );
  }
}

class _SideNav extends StatelessWidget {
  const _SideNav({
    required this.extended,
    required this.selectedIndex,
    required this.displayName,
    required this.onSignOut,
  });

  final bool extended;
  final int selectedIndex;
  final String? displayName;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final initial = (displayName?.trim().isNotEmpty ?? false)
        ? displayName!.trim()[0].toUpperCase()
        : '?';

    return Container(
      width: extended ? 248 : 76,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          right: BorderSide(color: Colors.black.withValues(alpha: 0.06)),
        ),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: extended ? 16 : 12,
        vertical: 20,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: extended
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.account_balance_wallet_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              if (extended) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Expense Tracker',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 28),
          for (var i = 0; i < shellDestinations.length; i++) ...[
            _NavItem(
              destination: shellDestinations[i],
              selected: i == selectedIndex,
              extended: extended,
            ),
            const SizedBox(height: 4),
          ],
          const Spacer(),
          const Divider(),
          const SizedBox(height: 12),
          if (extended)
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: scheme.primary.withValues(alpha: 0.12),
                  child: Text(
                    initial,
                    style: TextStyle(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    displayName ?? 'Signed in',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Sign out of your account',
                  onPressed: onSignOut,
                  icon: const Icon(Icons.logout, size: 20),
                ),
              ],
            )
          else
            IconButton(
              tooltip: 'Sign out of your account',
              onPressed: onSignOut,
              icon: const Icon(Icons.logout),
            ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.extended,
  });

  final ShellDestination destination;
  final bool selected;
  final bool extended;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? scheme.primary : scheme.onSurfaceVariant;
    final item = Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.12)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.go(destination.path),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: extended ? 14 : 0,
            vertical: 12,
          ),
          child: Row(
            mainAxisAlignment: extended
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              Icon(
                selected ? destination.selectedIcon : destination.icon,
                color: color,
                size: 22,
              ),
              if (extended) ...[
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    destination.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: selected ? scheme.primary : scheme.onSurface,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return extended ? item : Tooltip(message: destination.label, child: item);
  }
}

const _primaryPaths = ['/', '/transactions', '/import'];

/// Bottom bar with the three most-used pages plus "More" (the full list does not fit on a phone).
class _CompactNav extends StatelessWidget {
  const _CompactNav({required this.selectedIndex});

  final int selectedIndex;

  List<ShellDestination> get _primary => [
    for (final p in _primaryPaths)
      shellDestinations.firstWhere((d) => d.path == p),
  ];

  List<ShellDestination> get _more => [
    for (final d in shellDestinations)
      if (!_primaryPaths.contains(d.path)) d,
  ];

  void _openMore(BuildContext context) {
    final selectedPath = shellDestinations[selectedIndex].path;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final d in _more)
              ListTile(
                leading: Icon(d.path == selectedPath ? d.selectedIcon : d.icon),
                title: Text(d.label),
                selected: d.path == selectedPath,
                onTap: () {
                  Navigator.pop(ctx);
                  context.go(d.path);
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final primary = _primary;
    final selectedPath = shellDestinations[selectedIndex].path;
    final primaryIndex = primary.indexWhere((d) => d.path == selectedPath);
    final current = primaryIndex >= 0 ? primaryIndex : primary.length;

    return NavigationBar(
      selectedIndex: current,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      onDestinationSelected: (i) {
        if (i < primary.length) {
          context.go(primary[i].path);
        } else {
          _openMore(context);
        }
      },
      destinations: [
        for (final d in primary)
          NavigationDestination(
            icon: Icon(d.icon),
            selectedIcon: Icon(d.selectedIcon),
            label: d.label,
          ),
        const NavigationDestination(
          icon: Icon(Icons.more_horiz),
          selectedIcon: Icon(Icons.more_horiz),
          label: 'More',
        ),
      ],
    );
  }
}
