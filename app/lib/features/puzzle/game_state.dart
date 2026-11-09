import '../../core/answer_hash.dart';
import '../../core/models.dart';

enum HintScope { letter, word, puzzle }

/// Immutable lookup tables for one puzzle: which clue owns each cell and
/// which number is printed in it.
class PuzzleIndex {
  PuzzleIndex(this.puzzle)
      : acrossOf = List.filled(puzzle.cellCount, null),
        downOf = List.filled(puzzle.cellCount, null),
        numbers = List.filled(puzzle.cellCount, null) {
    for (final c in puzzle.across) {
      for (final i in c.cells) {
        acrossOf[i] = c;
      }
      numbers[c.cells.first] = c.number;
    }
    for (final c in puzzle.down) {
      for (final i in c.cells) {
        downOf[i] = c;
      }
      numbers[c.cells.first] = c.number;
    }
    ordered = [...puzzle.across, ...puzzle.down];
  }

  final PublicPuzzle puzzle;
  final List<Clue?> acrossOf;
  final List<Clue?> downOf;
  final List<int?> numbers;

  /// All clues in solving order: across then down.
  late final List<Clue> ordered;

  Clue? clueAt(int cell, Direction d) => d == Direction.across ? acrossOf[cell] : downOf[cell];

  int get firstOpenCell {
    for (var i = 0; i < puzzle.cellCount; i++) {
      if (!puzzle.isBlock(i)) return i;
    }
    return 0;
  }
}

/// Complete solving state for one puzzle. All transitions return a new
/// state, which keeps the controller and the tests simple.
class GameState {
  GameState({
    required this.index,
    required this.letters,
    this.pencil = const {},
    this.revealed = const {},
    this.incorrect = const {},
    this.verified = const {},
    required this.cursor,
    this.direction = Direction.across,
    this.pencilMode = false,
    this.elapsed = 0,
    this.paused = false,
    this.completed = false,
    this.hintsUsed = 0,
  });

  factory GameState.fresh(PublicPuzzle puzzle) {
    final index = PuzzleIndex(puzzle);
    final start = index.firstOpenCell;
    return GameState(
      index: index,
      letters: List.filled(puzzle.cellCount, ''),
      cursor: start,
      direction: index.acrossOf[start] != null ? Direction.across : Direction.down,
    );
  }

  /// Restores from the JSON in schema/progress-state.schema.json.
  factory GameState.fromJson(
    PublicPuzzle puzzle,
    Map<String, dynamic> state, {
    int elapsed = 0,
    int hintsUsed = 0,
    bool completed = false,
  }) {
    final fresh = GameState.fresh(puzzle);
    final raw = (state['letters'] as List?)?.cast<String>() ?? const [];
    final letters = raw.length == puzzle.cellCount ? List<String>.of(raw) : fresh.letters;
    Set<int> ints(String key) => {...((state[key] as List?) ?? const []).cast<int>()};
    final cursor = state['cursor'] as int?;
    return fresh.copyWith(
      letters: letters,
      pencil: ints('pencil'),
      revealed: ints('revealed'),
      incorrect: ints('incorrect'),
      verified: ints('verified'),
      cursor: cursor != null && cursor < puzzle.cellCount && !puzzle.isBlock(cursor) ? cursor : fresh.cursor,
      direction: state['direction'] == 'down' ? Direction.down : Direction.across,
      elapsed: elapsed,
      hintsUsed: hintsUsed,
      completed: completed,
    );
  }

  final PuzzleIndex index;
  final List<String> letters;
  final Set<int> pencil;
  final Set<int> revealed;
  final Set<int> incorrect;
  final Set<int> verified;
  final int cursor;
  final Direction direction;
  final bool pencilMode;
  final int elapsed;
  final bool paused;
  final bool completed;
  final int hintsUsed;

  PublicPuzzle get puzzle => index.puzzle;

  Map<String, dynamic> toJson() => {
        'letters': letters,
        'pencil': pencil.toList()..sort(),
        'revealed': revealed.toList()..sort(),
        'incorrect': incorrect.toList()..sort(),
        'verified': verified.toList()..sort(),
        'cursor': cursor,
        'direction': direction.name,
      };

  GameState copyWith({
    List<String>? letters,
    Set<int>? pencil,
    Set<int>? revealed,
    Set<int>? incorrect,
    Set<int>? verified,
    int? cursor,
    Direction? direction,
    bool? pencilMode,
    int? elapsed,
    bool? paused,
    bool? completed,
    int? hintsUsed,
  }) =>
      GameState(
        index: index,
        letters: letters ?? this.letters,
        pencil: pencil ?? this.pencil,
        revealed: revealed ?? this.revealed,
        incorrect: incorrect ?? this.incorrect,
        verified: verified ?? this.verified,
        cursor: cursor ?? this.cursor,
        direction: direction ?? this.direction,
        pencilMode: pencilMode ?? this.pencilMode,
        elapsed: elapsed ?? this.elapsed,
        paused: paused ?? this.paused,
        completed: completed ?? this.completed,
        hintsUsed: hintsUsed ?? this.hintsUsed,
      );

  // ---------- derived ----------

  Clue? get currentClue => index.clueAt(cursor, direction) ?? index.clueAt(cursor, direction.other);

  Set<int> get activeCells => {...?currentClue?.cells};

  bool isLocked(int cell) => verified.contains(cell) || revealed.contains(cell);

  Iterable<int> get openCells sync* {
    for (var i = 0; i < puzzle.cellCount; i++) {
      if (!puzzle.isBlock(i)) yield i;
    }
  }

  bool get isFilled => openCells.every((i) => letters[i].isNotEmpty);

  int get percentFilled {
    final open = openCells.toList();
    if (open.isEmpty) return 0;
    return (open.where((i) => letters[i].isNotEmpty).length * 100 / open.length).round();
  }

  bool isCorrect(int cell) => letterMatches(puzzle.salt, cell, letters[cell], puzzle.cellHashes[cell]);

  bool get isSolved => openCells.every(isCorrect);

  bool clueFilled(Clue clue) => clue.cells.every((i) => letters[i].isNotEmpty);

  // ---------- navigation ----------

  /// Tapping the selected cell flips direction; tapping another cell
  /// selects it, switching direction only if the current one has no entry.
  GameState select(int cell) {
    if (cell < 0 || cell >= puzzle.cellCount || puzzle.isBlock(cell)) return this;
    if (cell == cursor) {
      return index.clueAt(cell, direction.other) != null ? copyWith(direction: direction.other) : this;
    }
    final dir = index.clueAt(cell, direction) != null ? direction : direction.other;
    return copyWith(cursor: cell, direction: dir);
  }

  /// Arrow keys / swipes. An arrow across the current direction first
  /// turns the cursor (as on nytimes.com); otherwise it moves, skipping blocks.
  GameState arrow(Direction axis, int delta) {
    if (axis != direction && index.clueAt(cursor, axis) != null) {
      return copyWith(direction: axis);
    }
    final w = puzzle.width;
    var r = cursor ~/ w, c = cursor % w;
    while (true) {
      if (axis == Direction.across) {
        c += delta;
      } else {
        r += delta;
      }
      if (r < 0 || c < 0 || r >= puzzle.height || c >= w) return this;
      final i = r * w + c;
      if (!puzzle.isBlock(i)) {
        final dir = index.clueAt(i, direction) != null ? direction : direction.other;
        return copyWith(cursor: i, direction: dir);
      }
    }
  }

  GameState selectClue(Clue clue) {
    final firstEmpty = clue.cells.firstWhere((i) => letters[i].isEmpty, orElse: () => clue.cells.first);
    return copyWith(cursor: firstEmpty, direction: clue.direction);
  }

  /// Tab / Space / Enter: next (or previous) clue, landing on its first
  /// empty cell. Prefers clues that still have empty cells.
  GameState nextClue({bool backwards = false}) {
    final clues = index.ordered;
    if (clues.isEmpty) return this;
    final current = currentClue;
    final start = current == null ? 0 : clues.indexOf(current);
    final step = backwards ? -1 : 1;
    Clue? fallback;
    for (var k = 1; k <= clues.length; k++) {
      final candidate = clues[(start + step * k) % clues.length];
      fallback ??= candidate;
      if (!clueFilled(candidate)) return selectClue(candidate);
    }
    return selectClue(fallback!);
  }

  GameState togglePencil() => copyWith(pencilMode: !pencilMode);

  // ---------- editing ----------

  GameState type(String raw) {
    if (completed || paused) return this;
    final ch = raw.toUpperCase();
    if (!RegExp(r'^[A-Z0-9]$').hasMatch(ch)) return this;
    var next = this;
    if (!isLocked(cursor)) {
      final letters = List<String>.of(this.letters)..[cursor] = ch;
      final pencil = {...this.pencil};
      pencilMode ? pencil.add(cursor) : pencil.remove(cursor);
      next = copyWith(letters: letters, pencil: pencil, incorrect: {...incorrect}..remove(cursor));
    }
    return next._advance();
  }

  /// Moves to the next empty cell in the word, wrapping to the word's first
  /// empty cell, then to the next unfinished clue.
  GameState _advance() {
    final clue = currentClue;
    if (clue == null) return this;
    final pos = clue.cells.indexOf(cursor);
    for (final i in clue.cells.skip(pos + 1)) {
      if (letters[i].isEmpty) return copyWith(cursor: i);
    }
    for (final i in clue.cells.take(pos)) {
      if (letters[i].isEmpty) return copyWith(cursor: i);
    }
    if (isFilled) {
      return pos + 1 < clue.cells.length ? copyWith(cursor: clue.cells[pos + 1]) : this;
    }
    return copyWith(direction: clue.direction).nextClue();
  }

  GameState backspace() {
    if (completed || paused) return this;
    if (letters[cursor].isNotEmpty && !isLocked(cursor)) return _clearCell(cursor);
    final clue = currentClue;
    if (clue == null) return this;
    final pos = clue.cells.indexOf(cursor);
    if (pos <= 0) return this;
    final prev = clue.cells[pos - 1];
    final moved = copyWith(cursor: prev);
    return moved.isLocked(prev) ? moved : moved._clearCell(prev);
  }

  GameState deleteForward() => (completed || isLocked(cursor)) ? this : _clearCell(cursor);

  GameState _clearCell(int cell) => copyWith(
        letters: List<String>.of(letters)..[cell] = '',
        pencil: {...pencil}..remove(cell),
        incorrect: {...incorrect}..remove(cell),
      );

  // ---------- hints ----------

  List<int> cellsFor(HintScope scope) => switch (scope) {
        HintScope.letter => [cursor],
        HintScope.word => currentClue?.cells ?? [cursor],
        HintScope.puzzle => openCells.toList(),
      };

  /// Marks filled cells right or wrong using the answer hashes. Checked
  /// pencil entries become pen.
  GameState check(HintScope scope) {
    final verified = {...this.verified};
    final incorrect = {...this.incorrect};
    final pencil = {...this.pencil};
    for (final i in cellsFor(scope)) {
      if (letters[i].isEmpty) continue;
      pencil.remove(i);
      if (isCorrect(i)) {
        verified.add(i);
        incorrect.remove(i);
      } else {
        incorrect.add(i);
      }
    }
    return copyWith(verified: verified, incorrect: incorrect, pencil: pencil, hintsUsed: hintsUsed + 1);
  }

  /// Fills cells with known answers (from the server or offline hash
  /// lookup). Revealed cells are pen and locked.
  GameState reveal(Map<int, String> answers) {
    final letters = List<String>.of(this.letters);
    final revealed = {...this.revealed};
    final verified = {...this.verified};
    final incorrect = {...this.incorrect};
    final pencil = {...this.pencil};
    answers.forEach((i, letter) {
      if (verified.contains(i) || revealed.contains(i)) return;
      pencil.remove(i);
      incorrect.remove(i);
      if (letters[i] == letter) {
        // Already right: confirm it instead of marking it revealed.
        verified.add(i);
      } else {
        letters[i] = letter;
        revealed.add(i);
      }
    });
    return copyWith(
      letters: letters,
      revealed: revealed,
      verified: verified,
      incorrect: incorrect,
      pencil: pencil,
      hintsUsed: hintsUsed + 1,
    );
  }

  /// Clears the word or whole puzzle, keeping revealed/verified cells.
  GameState clear(HintScope scope) {
    final letters = List<String>.of(this.letters);
    final pencil = {...this.pencil};
    final incorrect = {...this.incorrect};
    for (final i in cellsFor(scope)) {
      if (isLocked(i)) continue;
      letters[i] = '';
      pencil.remove(i);
      incorrect.remove(i);
    }
    return copyWith(letters: letters, pencil: pencil, incorrect: incorrect);
  }

  /// Starts over completely: letters, marks, hints and timer.
  GameState reset() => GameState.fresh(puzzle).copyWith(pencilMode: pencilMode);
}
