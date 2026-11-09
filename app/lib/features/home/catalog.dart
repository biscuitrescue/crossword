import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config.dart';
import '../../core/models.dart';
import '../../data/database.dart';
import '../../data/progress_repository.dart';
import '../../data/providers.dart';

class Catalog {
  Catalog({required this.categories, required this.puzzles, this.todayId, this.offline = false});

  final List<Category> categories;
  final List<PuzzleSummary> puzzles;
  final String? todayId;

  /// True when served from the local cache because the server was unreachable.
  final bool offline;

  PuzzleSummary? get today => puzzles.where((p) => p.id == todayId).firstOrNull;

  List<PuzzleSummary> inCategory(String slug) => puzzles.where((p) => p.category == slug).toList();

  PuzzleSummary? byId(String id) => puzzles.where((p) => p.id == id).firstOrNull;
}

const _catalogKey = 'catalog';

/// Categories + live puzzle list, cached in Drift for offline launches.
final catalogProvider = FutureProvider<Catalog>((ref) async {
  final api = ref.watch(apiClientProvider);
  final db = ref.watch(databaseProvider);
  try {
    final results = await Future.wait([api.categories(), api.puzzles()]);
    final categories = results[0] as List<Category>;
    final puzzles = results[1] as List<PuzzleSummary>;
    String? todayId;
    try {
      final today = await api.todayJson();
      todayId = today['id'] as String;
      await db.cachePuzzle(todayId, jsonEncode(today));
    } on ApiError catch (e) {
      if (e.status != 404) rethrow;
    }
    await db.writeValue(
      _catalogKey,
      jsonEncode({
        'categories': [for (final c in categories) c.toJson()],
        'puzzles': [for (final p in puzzles) p.toJson()],
        'todayId': todayId,
      }),
    );
    return Catalog(categories: categories, puzzles: puzzles, todayId: todayId);
  } on ApiError {
    final cached = await db.readValue(_catalogKey);
    if (cached == null) rethrow;
    final j = jsonDecode(cached) as Map<String, dynamic>;
    return Catalog(
      categories: [for (final c in j['categories'] as List) Category.fromJson(c as Map<String, dynamic>)],
      puzzles: [for (final p in j['puzzles'] as List) PuzzleSummary.fromJson(p as Map<String, dynamic>)],
      todayId: j['todayId'] as String?,
      offline: true,
    );
  }
});

/// Unlock ramp: Easy is always open; each later difficulty opens after
/// [AppConfig.unlockThreshold] solves at the previous one (or after solving
/// every available puzzle there, so a small catalog can't dead-end).
class Levels {
  Levels(this.solvedByDifficulty, this.availableByDifficulty);

  final Map<Difficulty, int> solvedByDifficulty;
  final Map<Difficulty, int> availableByDifficulty;

  bool isUnlocked(Difficulty d) {
    final prev = d.previous;
    if (prev == null) return true;
    if (!isUnlocked(prev)) return false;
    final solved = solvedByDifficulty[prev] ?? 0;
    final available = availableByDifficulty[prev] ?? 0;
    return solved >= AppConfig.unlockThreshold || (available > 0 && solved >= available);
  }

  /// Solves still needed at the previous level, for the lock hint.
  int remainingFor(Difficulty d) {
    final prev = d.previous;
    if (prev == null) return 0;
    final solved = solvedByDifficulty[prev] ?? 0;
    final available = availableByDifficulty[prev] ?? 0;
    final target = available > 0 && available < AppConfig.unlockThreshold ? available : AppConfig.unlockThreshold;
    return (target - solved).clamp(0, target);
  }

  bool canPlay(PuzzleSummary p, {String? todayId}) => p.id == todayId || isUnlocked(p.difficulty);
}

final levelsProvider = Provider<Levels?>((ref) {
  final catalog = ref.watch(catalogProvider).value;
  final progress = ref.watch(progressMapProvider).value;
  if (catalog == null) return null;
  return computeLevels(catalog.puzzles, progress ?? const {});
});

Levels computeLevels(List<PuzzleSummary> puzzles, Map<String, ProgressEntry> progress) {
  final solved = <Difficulty, int>{};
  final available = <Difficulty, int>{};
  for (final p in puzzles) {
    available[p.difficulty] = (available[p.difficulty] ?? 0) + 1;
    if (progress[p.id]?.completed ?? false) solved[p.difficulty] = (solved[p.difficulty] ?? 0) + 1;
  }
  return Levels(solved, available);
}
