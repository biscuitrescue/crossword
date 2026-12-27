import 'package:crossword_daily/core/models.dart';
import 'package:crossword_daily/data/api_client.dart';
import 'package:crossword_daily/data/database.dart';
import 'package:crossword_daily/data/progress_repository.dart';
import 'package:crossword_daily/data/providers.dart';
import 'package:crossword_daily/data/session.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeApi extends ApiClient {
  _FakeApi(super.sessions);

  final deleted = <String>[];

  @override
  Future<void> deleteAccount(String password) async {
    if (password != 'right-password') throw ApiError('password is incorrect', code: 'invalid_credentials', status: 401);
    deleted.add(password);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('user keeps emailVerified through JSON, and older sessions read as unverified', () {
    final user = User(id: 'u1', email: 'a@b.c', displayName: 'A', role: Role.player, emailVerified: true);
    expect(User.fromJson(user.toJson()).emailVerified, isTrue);
    final stored = {'id': 'u1', 'email': 'a@b.c', 'displayName': 'A', 'role': 'player'};
    expect(User.fromJson(stored).emailVerified, isFalse);
  });

  test('deleting the account clears the session and local progress', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final sessions = SessionStore()
      ..current = Session(
        accessToken: 'a',
        refreshToken: 'r',
        user: User(id: 'u1', email: 'a@b.c', displayName: 'A', role: Role.player),
      );
    final api = _FakeApi(sessions);
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      sessionStoreProvider.overrideWithValue(sessions),
      apiClientProvider.overrideWithValue(api),
    ]);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    await db.upsertProgress(ProgressEntriesCompanion.insert(
      puzzleId: 'p1',
      state: '{}',
      updatedAt: '2026-01-01T00:00:00Z',
      completed: const Value(true),
    ));
    await db.writeValue(ProgressRepository.streakKey, '{"currentStreak":3}');
    expect(container.read(authProvider).loggedIn, isTrue);

    // A wrong password changes nothing.
    await expectLater(container.read(authProvider.notifier).deleteAccount('wrong'), throwsA(isA<ApiError>()));
    expect(container.read(authProvider).loggedIn, isTrue);
    expect(await db.allProgress(), hasLength(1));

    await container.read(authProvider.notifier).deleteAccount('right-password');
    expect(api.deleted, ['right-password']);
    expect(container.read(authProvider).loggedIn, isFalse);
    expect(sessions.current, isNull);
    expect(await db.allProgress(), isEmpty);
    expect(await db.readValue(ProgressRepository.streakKey), isNull);
  });
}
