import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/models.dart';
import 'api_client.dart';
import 'database.dart';
import 'progress_repository.dart';
import 'session.dart';

/// Overridden in main() with the instances created before runApp.
final databaseProvider = Provider<AppDatabase>((ref) => throw UnimplementedError('databaseProvider'));
final sessionStoreProvider = Provider<SessionStore>((ref) => throw UnimplementedError('sessionStoreProvider'));

final apiClientProvider = Provider<ApiClient>((ref) {
  final client = ApiClient(ref.watch(sessionStoreProvider));
  client.onSessionExpired = () => ref.read(authProvider.notifier).sessionExpired();
  return client;
});

class AuthState {
  const AuthState({this.user});

  final User? user;

  bool get loggedIn => user != null;
  bool get isAdmin => user?.isAdmin ?? false;
}

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() => AuthState(user: ref.read(sessionStoreProvider).current?.user);

  Future<void> login(String email, String password) async {
    final session = await ref.read(apiClientProvider).login(email.trim(), password);
    await ref.read(sessionStoreProvider).save(session);
    state = AuthState(user: session.user);
  }

  Future<void> register(String email, String password, String? displayName) async {
    final session = await ref.read(apiClientProvider).register(email.trim(), password, displayName);
    await ref.read(sessionStoreProvider).save(session);
    state = AuthState(user: session.user);
  }

  Future<void> logout() async {
    final store = ref.read(sessionStoreProvider);
    final refresh = store.current?.refreshToken;
    if (refresh != null) {
      try {
        await ref.read(apiClientProvider).logout(refresh);
      } catch (_) {
        // Offline logout still clears the local session.
      }
    }
    await store.clear();
    state = const AuthState();
  }

  /// Re-reads the account, e.g. after the user confirmed their email.
  Future<void> refreshUser() async {
    final store = ref.read(sessionStoreProvider);
    final session = store.current;
    if (session == null) return;
    final user = await ref.read(apiClientProvider).me();
    await store.save(session.withUser(user));
    state = AuthState(user: user);
  }

  Future<void> changePassword(String currentPassword, String newPassword) async {
    final session = await ref.read(apiClientProvider).changePassword(currentPassword, newPassword);
    await ref.read(sessionStoreProvider).save(session);
    state = AuthState(user: session.user);
  }

  /// Deletes the account on the server, then everything this device kept for
  /// it: the session, saved progress and the synced streak.
  Future<void> deleteAccount(String password) async {
    await ref.read(apiClientProvider).deleteAccount(password);
    await ref.read(sessionStoreProvider).clear();
    final db = ref.read(databaseProvider);
    await db.clearProgress();
    await db.deleteValue(ProgressRepository.streakKey);
    state = const AuthState();
  }

  void sessionExpired() => state = const AuthState();
}

final authProvider = NotifierProvider<AuthController, AuthState>(AuthController.new);
