import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/answer_hash.dart';
import '../../core/models.dart';
import '../../data/progress_repository.dart';
import '../../data/providers.dart';
import 'game_state.dart';

/// Loads a puzzle (online, or from the offline cache), restores local
/// progress, runs the timer and autosaves to Drift.
class GameController extends AsyncNotifier<GameState> {
  GameController(this.puzzleId);

  /// A puzzle id, or `today`.
  final String puzzleId;

  Timer? _ticker;
  Timer? _saveTimer;
  String? _completedAt;
  int _ticksSinceSave = 0;

  @override
  Future<GameState> build() async {
    ref.onDispose(() {
      _ticker?.cancel();
      if (_saveTimer?.isActive ?? false) {
        _saveTimer!.cancel();
        unawaited(_save());
      }
    });
    final puzzle = await _loadPuzzle();
    final entry = await ref.read(progressRepositoryProvider).load(puzzle.id);
    _completedAt = entry?.completedAt;
    final game = entry == null
        ? GameState.fresh(puzzle)
        : GameState.fromJson(
            puzzle,
            jsonDecode(entry.state) as Map<String, dynamic>,
            elapsed: entry.timeSeconds,
            hintsUsed: entry.hintsUsed,
            completed: entry.completed,
          );
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    return game;
  }

  Future<PublicPuzzle> _loadPuzzle() async {
    final api = ref.read(apiClientProvider);
    final db = ref.read(databaseProvider);
    try {
      final json = puzzleId == 'today' ? await api.todayJson() : await api.puzzleJson(puzzleId);
      await db.cachePuzzle(json['id'] as String, jsonEncode(json));
      return PublicPuzzle.fromJson(json);
    } on ApiError catch (e) {
      if (!e.isOffline) rethrow;
      final cachedId = puzzleId == 'today' ? await _cachedTodayId() : puzzleId;
      final cached = cachedId == null ? null : await db.cachedPuzzle(cachedId);
      if (cached == null) {
        throw ApiError('This puzzle hasn\'t been downloaded yet. Connect to the internet to open it.');
      }
      return PublicPuzzle.fromJson(jsonDecode(cached) as Map<String, dynamic>);
    }
  }

  Future<String?> _cachedTodayId() async {
    final raw = await ref.read(databaseProvider).readValue('catalog');
    return raw == null ? null : (jsonDecode(raw) as Map<String, dynamic>)['todayId'] as String?;
  }

  GameState? get _game => state.value;

  void _set(GameState next, {bool save = true}) {
    final prev = _game;
    if (prev == null || identical(prev, next)) return;
    var result = next;
    if (!prev.completed && next.isFilled && next.isSolved) {
      result = next.copyWith(completed: true);
      _completedAt = nowIso();
      state = AsyncData(result);
      unawaited(_save().then((_) => ref.read(progressRepositoryProvider).sync()));
      return;
    }
    state = AsyncData(result);
    if (save) _scheduleSave();
  }

  void _tick() {
    final game = _game;
    if (game == null || game.paused || game.completed) return;
    state = AsyncData(game.copyWith(elapsed: game.elapsed + 1));
    if (++_ticksSinceSave >= 10) _scheduleSave(Duration.zero);
  }

  void _scheduleSave([Duration delay = const Duration(milliseconds: 600)]) {
    _saveTimer?.cancel();
    _saveTimer = Timer(delay, () => unawaited(_save()));
  }

  Future<void> _save() async {
    final game = _game;
    if (game == null) return;
    _ticksSinceSave = 0;
    await ref.read(progressRepositoryProvider).save(
          puzzle: game.puzzle.summary,
          state: game.toJson(),
          timeSeconds: game.elapsed,
          hintsUsed: game.hintsUsed,
          completed: game.completed,
          completedAt: _completedAt,
          percentFilled: game.completed ? 100 : game.percentFilled,
        );
  }

  // ---- input ----

  void tapCell(int i) => _apply((g) => g.select(i), save: false);
  void arrow(Direction axis, int delta) => _apply((g) => g.arrow(axis, delta), save: false);
  void nextClue({bool backwards = false}) => _apply((g) => g.nextClue(backwards: backwards), save: false);
  void selectClue(Clue clue) => _apply((g) => g.selectClue(clue), save: false);
  void type(String letter) => _apply((g) => g.type(letter));
  void backspace() => _apply((g) => g.backspace());
  void deleteForward() => _apply((g) => g.deleteForward());
  void togglePencil() => _apply((g) => g.togglePencil(), save: false);
  void check(HintScope scope) => _apply((g) => g.check(scope));
  void clear(HintScope scope) => _apply((g) => g.clear(scope));

  void reset() {
    _completedAt = null;
    _apply((g) => g.reset());
  }

  void setPaused(bool paused) {
    final game = _game;
    if (game == null || game.completed || game.paused == paused) return;
    state = AsyncData(game.copyWith(paused: paused));
    if (paused) _scheduleSave(Duration.zero);
  }

  void _apply(GameState Function(GameState) fn, {bool save = true}) {
    final game = _game;
    if (game == null) return;
    _set(fn(game), save: save);
  }

  /// Reveals via the server; falls back to matching the answer hashes when
  /// offline.
  Future<void> reveal(HintScope scope) async {
    final game = _game;
    if (game == null || game.completed) return;
    final cells = game.cellsFor(scope).where((i) => !game.isLocked(i)).toList();
    if (cells.isEmpty) return;
    final puzzle = game.puzzle;
    Map<int, String> answers;
    try {
      answers = await ref.read(apiClientProvider).reveal(puzzle.id, cells);
    } on ApiError catch (e) {
      if (!e.isOffline) rethrow;
      answers = {
        for (final i in cells) i: ?solveCellOffline(puzzle.salt, i, puzzle.cellHashes[i]),
      };
    }
    final current = _game;
    if (current != null) _set(current.reveal(answers));
  }
}

final gameProvider =
    AsyncNotifierProvider.autoDispose.family<GameController, GameState, String>(GameController.new);
