import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/models.dart';
import 'api_client.dart';
import 'database.dart';
import 'providers.dart';

String nowIso() => DateTime.now().toUtc().toIso8601String();

/// Local-first progress storage plus push/pull sync with the server.
class ProgressRepository {
  ProgressRepository(this._db, this._api, this._loggedIn);

  final AppDatabase _db;
  final ApiClient _api;
  final bool Function() _loggedIn;
  Timer? _debounce;
  Future<void>? _syncing;

  static const streakKey = 'streak';

  Future<ProgressEntry?> load(String puzzleId) => _db.progressFor(puzzleId);

  Future<void> save({
    required PuzzleSummary puzzle,
    required Map<String, dynamic> state,
    required int timeSeconds,
    required int hintsUsed,
    required bool completed,
    required int percentFilled,
    String? completedAt,
  }) async {
    await _db.upsertProgress(ProgressEntriesCompanion.insert(
      puzzleId: puzzle.id,
      state: jsonEncode(state),
      timeSeconds: Value(timeSeconds),
      hintsUsed: Value(hintsUsed),
      completed: Value(completed),
      completedAt: Value(completedAt),
      updatedAt: nowIso(),
      dirty: const Value(true),
      title: Value(puzzle.title),
      category: Value(puzzle.category),
      difficulty: Value(puzzle.difficulty.name),
      percentFilled: Value(percentFilled),
    ));
    scheduleSync();
  }

  void scheduleSync([Duration delay = const Duration(seconds: 2)]) {
    _debounce?.cancel();
    _debounce = Timer(delay, () => unawaited(sync()));
  }

  /// Pushes dirty rows, then pulls anything newer from the server.
  /// No-op for guests; failures leave rows dirty for the next attempt.
  Future<void> sync() => _syncing ??= _sync().whenComplete(() => _syncing = null);

  Future<void> _sync() async {
    if (!_loggedIn()) return;
    try {
      for (final entry in await _db.dirtyProgress()) {
        try {
          final res = await _api.putProgress(
            entry.puzzleId,
            state: jsonDecode(entry.state) as Map<String, dynamic>,
            timeSeconds: entry.timeSeconds,
            hintsUsed: entry.hintsUsed,
            completed: entry.completed,
            updatedAt: entry.updatedAt,
          );
          await _storeStreak(res.streak);
          if (res.applied) {
            await _db.markClean(entry.puzzleId, entry.updatedAt);
          } else {
            await _applyRemote(res.progress, entry);
          }
        } on ApiError catch (e) {
          // The puzzle was deleted/unpublished or the claim was rejected:
          // stop retrying this row.
          if (e.status == 404 || e.status == 422) {
            await _db.markClean(entry.puzzleId, entry.updatedAt);
          } else {
            rethrow;
          }
        }
      }
      for (final remote in await _api.progress()) {
        final local = await _db.progressFor(remote.puzzleId);
        final remoteNewer = local == null ||
            (!local.dirty && remote.updatedAt.compareTo(local.updatedAt) > 0) ||
            (remote.completed && !local.completed);
        if (remoteNewer) await _applyRemote(remote, local);
      }
    } on ApiError {
      // Offline or server error: try again on the next save or app start.
    }
  }

  Future<void> _applyRemote(ServerProgress remote, ProgressEntry? local) async {
    final letters = (remote.state['letters'] as List?)?.cast<String>() ?? const [];
    final open = letters.length;
    final filled = letters.where((l) => l.isNotEmpty).length;
    await _db.upsertProgress(ProgressEntriesCompanion.insert(
      puzzleId: remote.puzzleId,
      state: jsonEncode(remote.state),
      timeSeconds: Value(remote.timeSeconds),
      hintsUsed: Value(remote.hintsUsed),
      completed: Value(remote.completed),
      completedAt: Value(remote.completedAt),
      updatedAt: remote.updatedAt,
      dirty: const Value(false),
      title: Value(local?.title ?? ''),
      category: Value(local?.category ?? ''),
      difficulty: Value(local?.difficulty ?? 'easy'),
      percentFilled: Value(remote.completed ? 100 : (open == 0 ? 0 : (filled * 100 / open).round())),
    ));
  }

  Future<void> _storeStreak(Streak s) => _db.writeValue(
        streakKey,
        jsonEncode({'currentStreak': s.current, 'longestStreak': s.longest, 'lastSolvedDate': s.lastSolvedDate}),
      );

  Future<Streak?> serverStreak() async {
    final raw = await _db.readValue(streakKey);
    return raw == null ? null : Streak.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }
}

final progressRepositoryProvider = Provider<ProgressRepository>((ref) {
  return ProgressRepository(
    ref.watch(databaseProvider),
    ref.watch(apiClientProvider),
    () => ref.read(authProvider).loggedIn,
  );
});

/// Live view of every local progress row, keyed by puzzle id.
final progressMapProvider = StreamProvider<Map<String, ProgressEntry>>((ref) {
  return ref.watch(databaseProvider).watchProgress().map((rows) => {for (final r in rows) r.puzzleId: r});
});

/// Consecutive days (local time) with at least one solve, counting back
/// from today or yesterday. Used for guests and as an offline fallback.
Streak localStreak(Iterable<ProgressEntry> entries, {DateTime? now}) {
  final days = <DateTime>{
    for (final e in entries)
      if (e.completed && e.completedAt != null)
        if (DateTime.tryParse(e.completedAt!) case final t?) DateTime(t.toLocal().year, t.toLocal().month, t.toLocal().day),
  }.toList()
    ..sort();
  if (days.isEmpty) return const Streak();
  var longest = 1, run = 1;
  for (var i = 1; i < days.length; i++) {
    run = days[i].difference(days[i - 1]).inDays == 1 ? run + 1 : 1;
    if (run > longest) longest = run;
  }
  final today = now ?? DateTime.now();
  final todayDate = DateTime(today.year, today.month, today.day);
  final gap = todayDate.difference(days.last).inDays;
  return Streak(current: gap <= 1 ? run : 0, longest: longest, lastSolvedDate: days.last.toIso8601String().substring(0, 10));
}
