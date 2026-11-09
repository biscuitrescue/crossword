import 'package:crossword_daily/core/answer_hash.dart';
import 'package:crossword_daily/core/models.dart';
import 'package:crossword_daily/data/database.dart';
import 'package:crossword_daily/data/progress_repository.dart';
import 'package:crossword_daily/features/admin/editor_model.dart';
import 'package:crossword_daily/features/home/catalog.dart';
import 'package:crossword_daily/features/puzzle/game_state.dart';
import 'package:flutter_test/flutter_test.dart';

const _answers = ['#FEED', 'BLADE', 'LOGIN', 'ERECT', 'WART#'];
const _salt = 'test-salt';

/// Builds a player-format puzzle the way the server does.
PublicPuzzle buildPuzzle(List<String> rows) {
  final w = rows.first.length, h = rows.length;
  final cells = rows.join().split('');
  final slots = numberGrid(w, h, (i) => cells[i] == '#');
  Map<String, dynamic> clue(Slot s) =>
      {'number': s.number, 'text': 'clue ${s.label}', 'row': s.start ~/ w, 'col': s.start % w, 'cells': s.cells};
  return PublicPuzzle.fromJson({
    'id': 'p1',
    'title': 'Test',
    'author': '',
    'category': 'tech',
    'difficulty': 'easy',
    'width': w,
    'height': h,
    'layout': [for (final r in rows) r.replaceAll(RegExp('[^#]'), '.')],
    'salt': _salt,
    'cellHashes': [for (var i = 0; i < cells.length; i++) cells[i] == '#' ? null : cellHash(_salt, i, cells[i])],
    'clues': {
      'across': [for (final s in slots.where((s) => s.direction == Direction.across)) clue(s)],
      'down': [for (final s in slots.where((s) => s.direction == Direction.down)) clue(s)],
    },
  });
}

GameState typeAll(GameState g, String text) => text.split('').fold(g, (s, ch) => s.type(ch));

void main() {
  final puzzle = buildPuzzle(_answers);

  test('hash matches the server scheme', () {
    // Same vector as sha256("s:3:A")[:16] on the server.
    expect(cellHash('s', 3, 'a'), '5e29a9cf7a3536dc');
    expect(solveCellOffline('s', 3, '5e29a9cf7a3536dc'), 'A');
  });

  test('numbering matches the server', () {
    final cells = '#CATDOGSARE#BEE#'.split('');
    final slots = numberGrid(4, 4, (i) => cells[i] == '#');
    expect(slots.map((s) => '${s.label}:${s.cells.map((i) => cells[i]).join()}'),
        ['1A:CAT', '1D:CORE', '2D:AGEE', '3D:TS', '4A:DOGS', '4D:DAB', '5A:ARE', '6A:BEE']);
  });

  test('starts on first open cell going across', () {
    final g = GameState.fresh(puzzle);
    expect(g.cursor, 1);
    expect(g.direction, Direction.across);
    expect(g.currentClue!.label, '1A');
  });

  test('tapping the selected cell toggles direction', () {
    final g = GameState.fresh(puzzle).select(1);
    expect(g.direction, Direction.down);
    expect(g.currentClue!.label, '1D');
    expect(g.select(1).direction, Direction.across);
  });

  test('typing advances within the word, then to the next clue', () {
    var g = typeAll(GameState.fresh(puzzle), 'feed');
    expect(g.letters.sublist(1, 5), ['F', 'E', 'E', 'D']);
    expect(g.currentClue!.label, '5A');
    expect(g.cursor, 5);
  });

  test('typing skips filled squares', () {
    var g = GameState.fresh(puzzle).select(3).type('E');
    g = g.selectClue(puzzle.across.first);
    g = typeAll(g, 'FE');
    expect(g.cursor, 4, reason: 'cell 3 was already filled');
  });

  test('perpendicular arrow turns before moving', () {
    final g = GameState.fresh(puzzle);
    final turned = g.arrow(Direction.down, 1);
    expect(turned.cursor, 1);
    expect(turned.direction, Direction.down);
    final moved = turned.arrow(Direction.down, 1);
    expect(moved.cursor, 6);
  });

  test('arrows skip blocks and stop at edges', () {
    final g = GameState.fresh(puzzle).select(5); // B at row 1 col 0
    expect(g.arrow(Direction.down, -1).arrow(Direction.down, -1).cursor, 5, reason: 'block at 0, then edge');
    expect(GameState.fresh(puzzle).arrow(Direction.across, -1).cursor, 1);
  });

  test('tab moves to the next unfinished clue', () {
    final g = GameState.fresh(puzzle).nextClue();
    expect(g.currentClue!.label, '5A');
    expect(g.nextClue(backwards: true).nextClue(backwards: true).currentClue!.label, '5D');
  });

  test('backspace clears, then steps back', () {
    var g = typeAll(GameState.fresh(puzzle), 'FE');
    expect(g.cursor, 3);
    g = g.backspace();
    expect(g.cursor, 2);
    expect(g.letters[2], '');
    g = g.backspace();
    expect(g.letters[1], '');
  });

  test('pencil entries are tracked and converted to pen by check', () {
    var g = GameState.fresh(puzzle).togglePencil();
    g = typeAll(g, 'FX');
    expect(g.pencil, {1, 2});
    g = g.check(HintScope.word);
    expect(g.pencil, isEmpty);
    expect(g.verified, {1});
    expect(g.incorrect, {2});
    expect(g.hintsUsed, 1);
  });

  test('retyping clears the incorrect mark; verified cells are locked', () {
    var g = typeAll(GameState.fresh(puzzle), 'FX').check(HintScope.word);
    g = g.select(2).type('E');
    expect(g.incorrect, isEmpty);
    g = g.select(1).type('Z');
    expect(g.letters[1], 'F', reason: 'verified cell keeps its letter');
  });

  test('reveal fills, locks and converts pencil', () {
    var g = GameState.fresh(puzzle).togglePencil().type('F');
    g = g.reveal({1: 'F', 2: 'E'});
    expect(g.verified, {1});
    expect(g.revealed, {2});
    expect(g.pencil, isEmpty);
    expect(g.letters[2], 'E');
  });

  test('solving every square is detected', () {
    var g = GameState.fresh(puzzle);
    for (var i = 0; i < puzzle.cellCount; i++) {
      if (!puzzle.isBlock(i)) g = g.copyWith(letters: List.of(g.letters)..[i] = _answers.join()[i]);
    }
    expect(g.isFilled, isTrue);
    expect(g.isSolved, isTrue);
    expect(g.copyWith(letters: List.of(g.letters)..[1] = 'X').isSolved, isFalse);
  });

  test('state survives a JSON round trip', () {
    final g = typeAll(GameState.fresh(puzzle).togglePencil(), 'FE').check(HintScope.letter);
    final restored = GameState.fromJson(puzzle, g.toJson(), elapsed: 42, hintsUsed: g.hintsUsed);
    expect(restored.letters, g.letters);
    expect(restored.pencil, g.pencil);
    expect(restored.verified, g.verified);
    expect(restored.incorrect, g.incorrect);
    expect(restored.cursor, g.cursor);
    expect(restored.elapsed, 42);
  });

  test('local streak counts consecutive days', () {
    ProgressEntry solvedOn(String id, String date) => ProgressEntry(
          puzzleId: id,
          state: '{}',
          timeSeconds: 10,
          hintsUsed: 0,
          completed: true,
          completedAt: '${date}T12:00:00',
          updatedAt: '${date}T12:00:00',
          dirty: false,
          title: '',
          category: '',
          difficulty: 'easy',
          percentFilled: 100,
        );
    final entries = [
      solvedOn('a', '2026-11-01'),
      solvedOn('b', '2026-11-02'),
      solvedOn('c', '2026-11-05'),
      solvedOn('d', '2026-11-06'),
      solvedOn('e', '2026-11-07'),
    ];
    final s = localStreak(entries, now: DateTime(2026, 11, 8));
    expect(s.current, 3);
    expect(s.longest, 3);
    expect(localStreak(entries, now: DateTime(2026, 11, 10)).current, 0);
  });

  test('levels unlock after three solves or the whole tier', () {
    PuzzleSummary p(String id, Difficulty d) =>
        PuzzleSummary(id: id, title: id, author: '', category: 'mini', difficulty: d, width: 5, height: 5);
    final puzzles = [
      p('e1', Difficulty.easy),
      p('e2', Difficulty.easy),
      p('e3', Difficulty.easy),
      p('e4', Difficulty.easy),
      p('m1', Difficulty.medium),
      p('h1', Difficulty.hard),
    ];
    bool done(String id) => ['e1', 'e2'].contains(id);
    var levels = Levels({Difficulty.easy: puzzles.where((x) => done(x.id)).length}, {Difficulty.easy: 4, Difficulty.medium: 1});
    expect(levels.isUnlocked(Difficulty.easy), isTrue);
    expect(levels.isUnlocked(Difficulty.medium), isFalse);
    expect(levels.remainingFor(Difficulty.medium), 1);
    levels = Levels({Difficulty.easy: 3, Difficulty.medium: 1}, {Difficulty.easy: 4, Difficulty.medium: 1});
    expect(levels.isUnlocked(Difficulty.medium), isTrue);
    expect(levels.isUnlocked(Difficulty.hard), isTrue, reason: 'only one medium exists and it is solved');
    expect(levels.isUnlocked(Difficulty.expert), isFalse);
    expect(levels.canPlay(puzzles.last, todayId: 'h1'), isTrue);
  });

  test('editor applies symmetric blocks and renumbers', () {
    var m = EditorModel.blank(5, 5);
    final slot = m.slots.firstWhere((s) => s.label == '1A');
    m = m.setClue(slot, 'Top row');
    m = m.toggleBlock(24); // symmetric: also blocks cell 0
    expect(m.isBlock(0), isTrue);
    final moved = m.slots.firstWhere((s) => s.direction == Direction.across && s.start == 1);
    expect(moved.number, 1);
    expect(m.validate().any((i) => i.message.contains('unfilled')), isTrue);
  });
}
