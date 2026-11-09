import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme.dart';
import 'data/database.dart';
import 'data/progress_repository.dart';
import 'data/providers.dart';
import 'data/session.dart';
import 'router.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = AppDatabase();
  final sessions = SessionStore();
  await sessions.load();
  runApp(
    ProviderScope(
      // Surface errors immediately instead of Riverpod's automatic retries.
      retry: (_, _) => null,
      overrides: [
        databaseProvider.overrideWithValue(db),
        sessionStoreProvider.overrideWithValue(sessions),
      ],
      child: const CrosswordApp(),
    ),
  );
}

class CrosswordApp extends ConsumerStatefulWidget {
  const CrosswordApp({super.key});

  @override
  ConsumerState<CrosswordApp> createState() => _CrosswordAppState();
}

class _CrosswordAppState extends ConsumerState<CrosswordApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Push offline progress on launch and whenever the app comes back.
    unawaited(ref.read(progressRepositoryProvider).sync());
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(ref.read(progressRepositoryProvider).sync()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Crossword Daily',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      routerConfig: ref.watch(routerProvider),
    );
  }
}
