import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/auth/auth_state.dart';
import '../core/layout/adaptive_shell.dart';
import '../core/models/period.dart';
import '../features/accounts/accounts_page.dart';
import '../features/auth/login_page.dart';
import '../features/auth/register_page.dart';
import '../features/budgets/budgets_page.dart';
import '../features/categories/categories_page.dart';
import '../features/categories/review_merchants_page.dart';
import '../features/dashboard/dashboard_page.dart';
import '../features/household/household_page.dart';
import '../features/net_worth/net_worth_page.dart';
import '../features/import/import_page.dart';
import '../features/rules/rules_page.dart';
import '../features/transactions/transactions_page.dart';

GoRouter createRouter(AuthState auth) {
  return GoRouter(
    initialLocation: '/',
    refreshListenable: auth,
    redirect: (context, state) {
      if (auth.loading) return null;
      final onAuth = state.matchedLocation == '/login' || state.matchedLocation == '/register';
      if (!auth.isAuthenticated && !onAuth) return '/login';
      if (auth.isAuthenticated && onAuth) return '/';
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
      GoRoute(path: '/register', builder: (_, _) => const RegisterPage()),
      ShellRoute(
        builder: (context, state, child) {
          final auth = context.read<AuthState>();
          return AdaptiveShell(
            displayName: auth.user?['displayName'] as String?,
            onSignOut: () async {
              await auth.logout();
              if (context.mounted) context.go('/login');
            },
            child: child,
          );
        },
        routes: [
          GoRoute(path: '/', builder: (_, _) => const DashboardPage()),
          GoRoute(
            path: '/transactions',
            builder: (context, state) {
              final q = state.uri.queryParameters;
              return TransactionsPage(
                key: ValueKey(state.uri.toString()),
                initialPeriod: Period.fromQuery(q),
                initialCategoryId: q['categoryId'],
                initialCategoryName: q['categoryName'],
                initialAccountId: q['accountId'],
                initialReviewOnly: q['needsReview'] == 'true',
              );
            },
          ),
          GoRoute(path: '/accounts', builder: (_, _) => const AccountsPage()),
          GoRoute(path: '/budgets', builder: (_, _) => const BudgetsPage()),
          GoRoute(path: '/household', builder: (_, _) => const HouseholdPage()),
          GoRoute(path: '/net-worth', builder: (_, _) => const NetWorthPage()),
          GoRoute(path: '/import', builder: (_, _) => const ImportPage()),
          GoRoute(path: '/rules', builder: (_, _) => const RulesPage()),
          GoRoute(path: '/categories', builder: (_, _) => const CategoriesPage()),
          GoRoute(path: '/review-merchants', builder: (_, _) => const ReviewMerchantsPage()),
        ],
      ),
    ],
    errorBuilder: (_, state) => Scaffold(body: Center(child: Text('Not found: ${state.uri}'))),
  );
}
