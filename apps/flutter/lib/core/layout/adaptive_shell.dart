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
    label: 'Net worth',
    icon: Icons.diamond_outlined,
    selectedIcon: Icons.diamond,
    path: '/net-worth',
  ),
];

int _selectedIndex(String location) {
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
  const AdaptiveShell({super.key, required this.child, this.displayName, this.onSignOut});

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
          title: Text(shellDestinations[index].label),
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
        bottomNavigationBar: NavigationBar(
          selectedIndex: index,
          labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
          onDestinationSelected: (i) => context.go(shellDestinations[i].path),
          destinations: [
            for (final d in shellDestinations)
              NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selectedIcon), label: d.label),
          ],
        ),
      );
    }

    final extended = tier == LayoutTier.expanded;

    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            extended: extended,
            minWidth: extended ? 220 : 88,
            minExtendedWidth: 220,
            selectedIndex: index,
            onDestinationSelected: (i) => context.go(shellDestinations[i].path),
            // Full labels under every icon wrap one letter per line on web at ~72px rail width.
            labelType: extended ? NavigationRailLabelType.none : NavigationRailLabelType.selected,
            leading: extended
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Expense Tracker',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                        if (displayName != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            displayName!,
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  )
                : const SizedBox(height: 8),
            trailing: extended
                ? Expanded(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: TextButton.icon(
                          onPressed: onSignOut,
                          icon: const Icon(Icons.logout),
                          label: const Text('Sign out'),
                        ),
                      ),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: IconButton(
                      tooltip: 'Sign out of your account',
                      onPressed: onSignOut,
                      icon: const Icon(Icons.logout),
                    ),
                  ),
            destinations: [
              for (final d in shellDestinations)
                NavigationRailDestination(
                  icon: Tooltip(message: d.label, child: Icon(d.icon)),
                  selectedIcon: Tooltip(message: d.label, child: Icon(d.selectedIcon)),
                  label: Text(
                    d.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                  ),
                ),
            ],
          ),
          const VerticalDivider(width: 1, thickness: 1),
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
