import '../../core/models.dart';

/// A numbered entry in an editor grid.
class Slot {
  Slot(this.number, this.direction, this.cells);

  final int number;
  final Direction direction;
  final List<int> cells;

  int get start => cells.first;

  /// Stable across renumbering as long as the entry's first cell is unchanged,
  /// so clue text survives block edits elsewhere in the grid.
  String get key => '$start:${direction.name}';
  String get label => '$number${direction == Direction.across ? 'A' : 'D'}';
}

/// Same numbering rule as the server: an entry is a run of two or more
/// open cells; numbered cells start an across or down entry.
List<Slot> numberGrid(int width, int height, bool Function(int index) isBlock) {
  bool open(int r, int c) => r >= 0 && c >= 0 && r < height && c < width && !isBlock(r * width + c);
  final slots = <Slot>[];
  var n = 0;
  for (var r = 0; r < height; r++) {
    for (var c = 0; c < width; c++) {
      if (!open(r, c)) continue;
      final across = !open(r, c - 1) && open(r, c + 1);
      final down = !open(r - 1, c) && open(r + 1, c);
      if (!across && !down) continue;
      n++;
      if (across) {
        slots.add(Slot(n, Direction.across, [for (var cc = c; open(r, cc); cc++) r * width + cc]));
      }
      if (down) {
        slots.add(Slot(n, Direction.down, [for (var rr = r; open(rr, c); rr++) rr * width + c]));
      }
    }
  }
  return slots;
}

enum IssueLevel { error, warning }

class EditorIssue {
  EditorIssue(this.level, this.message, {this.cells = const []});

  final IssueLevel level;
  final String message;
  final List<int> cells;
}

/// Mutable-by-copy editor document.
class EditorModel {
  EditorModel({
    required this.width,
    required this.height,
    required this.cells,
    required this.clues,
    this.symmetric = true,
  }) : slots = numberGrid(width, height, (i) => cells[i] == '#');

  factory EditorModel.blank(int width, int height) =>
      EditorModel(width: width, height: height, cells: List.filled(width * height, ''), clues: const {});

  factory EditorModel.fromPuzzle(AdminPuzzle p) {
    final cells = [
      for (final row in p.grid)
        for (final ch in row.split('')) ch == '#' ? '#' : (RegExp(r'[A-Za-z0-9]').hasMatch(ch) ? ch.toUpperCase() : ''),
    ];
    final slots = numberGrid(p.width, p.height, (i) => cells[i] == '#');
    final clues = <String, String>{};
    for (final s in slots) {
      final list = s.direction == Direction.across ? p.across : p.down;
      final text = list.where((c) => c.number == s.number).firstOrNull?.clue;
      if (text != null) clues[s.key] = text;
    }
    final symmetric = _isSymmetric(cells);
    return EditorModel(width: p.width, height: p.height, cells: cells, clues: clues, symmetric: symmetric);
  }

  final int width;
  final int height;

  /// '#' block, '' empty, or an upper-case letter/digit.
  final List<String> cells;

  /// Clue text keyed by [Slot.key].
  final Map<String, String> clues;
  final bool symmetric;
  final List<Slot> slots;

  bool isBlock(int i) => cells[i] == '#';

  int mirror(int i) => cells.length - 1 - i;

  EditorModel copyWith({List<String>? cells, Map<String, String>? clues, bool? symmetric}) => EditorModel(
        width: width,
        height: height,
        cells: cells ?? this.cells,
        clues: clues ?? this.clues,
        symmetric: symmetric ?? this.symmetric,
      );

  EditorModel toggleBlock(int i) {
    final makeBlock = !isBlock(i);
    final next = List<String>.of(cells);
    next[i] = makeBlock ? '#' : '';
    if (symmetric) next[mirror(i)] = makeBlock ? '#' : (isBlock(mirror(i)) ? '' : next[mirror(i)]);
    return copyWith(cells: next);
  }

  EditorModel setLetter(int i, String letter) {
    final next = List<String>.of(cells);
    final wasBlock = isBlock(i);
    next[i] = letter.toUpperCase();
    if (wasBlock && symmetric && isBlock(mirror(i)) && mirror(i) != i) next[mirror(i)] = '';
    return copyWith(cells: next);
  }

  EditorModel setClue(Slot slot, String text) => copyWith(clues: {...clues, slot.key: text});

  EditorModel fillSlot(Slot slot, String word) {
    final next = List<String>.of(cells);
    for (var k = 0; k < slot.cells.length && k < word.length; k++) {
      next[slot.cells[k]] = word[k].toUpperCase();
    }
    return copyWith(cells: next);
  }

  Slot? slotAt(int cell, Direction d) =>
      slots.where((s) => s.direction == d && s.cells.contains(cell)).firstOrNull;

  String pattern(Slot s) => s.cells.map((i) => cells[i].isEmpty ? '.' : cells[i]).join();

  List<String> get rows => [
        for (var r = 0; r < height; r++)
          cells.sublist(r * width, (r + 1) * width).map((c) => c.isEmpty ? '.' : c).join(),
      ];

  ({List<ClueText> across, List<ClueText> down}) get clueLists => (
        across: [
          for (final s in slots.where((s) => s.direction == Direction.across)) ClueText(s.number, clues[s.key] ?? ''),
        ],
        down: [
          for (final s in slots.where((s) => s.direction == Direction.down)) ClueText(s.number, clues[s.key] ?? ''),
        ],
      );

  List<int?> get numbers {
    final out = List<int?>.filled(cells.length, null);
    for (final s in slots) {
      out[s.start] = s.number;
    }
    return out;
  }

  static bool _isSymmetric(List<String> cells) {
    for (var i = 0; i < cells.length; i++) {
      if ((cells[i] == '#') != (cells[cells.length - 1 - i] == '#')) return false;
    }
    return true;
  }

  /// Live validation mirroring the server's rules. Errors block
  /// scheduling/publishing; warnings are house-style advice.
  List<EditorIssue> validate() {
    final issues = <EditorIssue>[];
    final unfilled = [for (var i = 0; i < cells.length; i++) if (cells[i].isEmpty) i];
    if (unfilled.isNotEmpty) {
      issues.add(EditorIssue(IssueLevel.error, '${unfilled.length} unfilled square(s)', cells: unfilled));
    }
    if (slots.isEmpty) issues.add(EditorIssue(IssueLevel.error, 'Grid has no entries'));
    for (final s in slots) {
      if ((clues[s.key] ?? '').trim().isEmpty) {
        issues.add(EditorIssue(IssueLevel.error, '${s.label} needs a clue', cells: s.cells));
      }
      if (s.cells.length == 2) {
        issues.add(EditorIssue(IssueLevel.warning, '${s.label} is only two letters', cells: s.cells));
      }
    }
    final coverage = List.filled(cells.length, 0);
    for (final s in slots) {
      for (final i in s.cells) {
        coverage[i]++;
      }
    }
    final unchecked = [for (var i = 0; i < cells.length; i++) if (!isBlock(i) && coverage[i] < 2) i];
    if (unchecked.isNotEmpty) {
      issues.add(EditorIssue(IssueLevel.warning, '${unchecked.length} unchecked square(s)', cells: unchecked));
    }
    if (!_isSymmetric(cells)) issues.add(EditorIssue(IssueLevel.warning, 'Block pattern is not symmetric'));
    final island = _disconnected();
    if (island.isNotEmpty) {
      issues.add(EditorIssue(IssueLevel.warning, 'Part of the grid is cut off', cells: island));
    }
    final seen = <String>{};
    for (final s in slots) {
      final p = pattern(s);
      if (!p.contains('.') && !seen.add(p)) {
        issues.add(EditorIssue(IssueLevel.warning, '$p is used twice', cells: s.cells));
      }
    }
    return issues;
  }

  List<int> _disconnected() {
    final start = cells.indexWhere((c) => c != '#');
    if (start < 0) return const [];
    final seen = {start};
    final stack = [start];
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      final r = i ~/ width, c = i % width;
      for (final (dr, dc) in const [(-1, 0), (1, 0), (0, -1), (0, 1)]) {
        final rr = r + dr, cc = c + dc;
        if (rr < 0 || cc < 0 || rr >= height || cc >= width) continue;
        final j = rr * width + cc;
        if (!isBlock(j) && seen.add(j)) stack.add(j);
      }
    }
    return [for (var i = 0; i < cells.length; i++) if (!isBlock(i) && !seen.contains(i)) i];
  }
}
