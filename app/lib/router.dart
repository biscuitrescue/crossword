import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'data/providers.dart';
import 'features/account/account_screen.dart';
import 'features/admin/admin_common.dart';
import 'features/admin/calendar_screen.dart';
import 'features/admin/dashboard_screen.dart';
import 'features/admin/editor_screen.dart';
import 'features/admin/puzzle_list_screen.dart';
import 'features/auth/login_screen.dart';
import 'features/home/home_screen.dart';
import 'features/puzzle/puzzle_screen.dart';
import 'features/stats/stats_screen.dart';

/// Re-runs redirects whenever the login state changes.
class _AuthRefresh extends ChangeNotifier {
  void ping() => notifyListeners();
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _AuthRefresh();
  ref.listen(authProvider, (_, _) => refresh.ping());
  ref.onDispose(refresh.dispose);

  return GoRouter(
    refreshListenable: refresh,
    redirect: (context, state) {
      final path = state.uri.path;
      if (!path.startsWith('/admin')) return null;
      final auth = ref.read(authProvider);
      if (!auth.loggedIn) return Uri(path: '/login', queryParameters: {'redirect': state.uri.toString()}).toString();
      if (!auth.isAdmin) return '/';
      return null;
    },
    routes: [
      GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
      GoRoute(path: '/category/:slug', builder: (_, s) => CategoryScreen(slug: s.pathParameters['slug']!)),
      GoRoute(path: '/puzzle/:id', builder: (_, s) => PuzzleScreen(puzzleId: s.pathParameters['id']!)),
      GoRoute(path: '/stats', builder: (_, _) => const StatsScreen()),
      GoRoute(path: '/login', builder: (_, s) => LoginScreen(redirect: s.uri.queryParameters['redirect'])),
      GoRoute(path: '/account', builder: (_, _) => const AccountScreen()),
      ShellRoute(
        builder: (context, state, child) => AdminShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(path: '/admin', builder: (_, _) => const DashboardScreen()),
          GoRoute(path: '/admin/calendar', builder: (_, _) => const CalendarScreen()),
          GoRoute(
            path: '/admin/puzzles',
            builder: (_, _) => const PuzzleListScreen(),
            routes: [
              GoRoute(
                path: 'new',
                builder: (_, s) => EditorScreen(initialDate: s.uri.queryParameters['date']),
              ),
              GoRoute(path: ':id', builder: (_, s) => EditorScreen(puzzleId: s.pathParameters['id'])),
            ],
          ),
        ],
      ),
    ],
  );
});
