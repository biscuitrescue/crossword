// API models. Field names follow the server's camelCase JSON
// (see /schema and the OpenAPI document at /openapi.json).

enum Difficulty {
  easy('Easy'),
  medium('Medium'),
  hard('Hard'),
  expert('Expert');

  const Difficulty(this.label);
  final String label;

  static Difficulty parse(String? s) =>
      Difficulty.values.firstWhere((d) => d.name == s, orElse: () => Difficulty.easy);

  Difficulty? get next => index + 1 < Difficulty.values.length ? Difficulty.values[index + 1] : null;
  Difficulty? get previous => index > 0 ? Difficulty.values[index - 1] : null;
}

enum Direction {
  across,
  down;

  Direction get other => this == across ? down : across;
  String get label => this == across ? 'Across' : 'Down';
}

enum PuzzleStatus {
  draft('Draft'),
  scheduled('Scheduled'),
  published('Published');

  const PuzzleStatus(this.label);
  final String label;

  static PuzzleStatus parse(String? s) =>
      PuzzleStatus.values.firstWhere((d) => d.name == s, orElse: () => PuzzleStatus.draft);
}

enum Role { player, admin }

class User {
  User({
    required this.id,
    required this.email,
    required this.displayName,
    required this.role,
    this.emailVerified = false,
  });

  factory User.fromJson(Map<String, dynamic> j) => User(
        id: j['id'] as String,
        email: j['email'] as String,
        displayName: j['displayName'] as String,
        role: j['role'] == 'admin' ? Role.admin : Role.player,
        emailVerified: j['emailVerified'] as bool? ?? false,
      );

  final String id;
  final String email;
  final String displayName;
  final Role role;
  final bool emailVerified;

  bool get isAdmin => role == Role.admin;

  Map<String, dynamic> toJson() =>
      {'id': id, 'email': email, 'displayName': displayName, 'role': role.name, 'emailVerified': emailVerified};
}

class Category {
  Category({
    required this.slug,
    required this.name,
    required this.description,
    required this.defaultSize,
    required this.puzzleCount,
  });

  factory Category.fromJson(Map<String, dynamic> j) => Category(
        slug: j['slug'] as String,
        name: j['name'] as String,
        description: (j['description'] ?? '') as String,
        defaultSize: j['defaultSize'] as int?,
        puzzleCount: (j['puzzleCount'] ?? 0) as int,
      );

  final String slug;
  final String name;
  final String description;
  final int? defaultSize;
  final int puzzleCount;

  Map<String, dynamic> toJson() => {
        'slug': slug,
        'name': name,
        'description': description,
        'defaultSize': defaultSize,
        'puzzleCount': puzzleCount,
      };
}

class PuzzleSummary {
  PuzzleSummary({
    required this.id,
    required this.title,
    required this.author,
    required this.category,
    required this.difficulty,
    required this.width,
    required this.height,
    this.publishDate,
  });

  factory PuzzleSummary.fromJson(Map<String, dynamic> j) => PuzzleSummary(
        id: j['id'] as String,
        title: j['title'] as String,
        author: (j['author'] ?? '') as String,
        category: j['category'] as String,
        difficulty: Difficulty.parse(j['difficulty'] as String?),
        width: j['width'] as int,
        height: j['height'] as int,
        publishDate: j['publishDate'] as String?,
      );

  final String id;
  final String title;
  final String author;
  final String category;
  final Difficulty difficulty;
  final int width;
  final int height;
  final String? publishDate;

  String get sizeLabel => '$width×$height';

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'category': category,
        'difficulty': difficulty.name,
        'width': width,
        'height': height,
        'publishDate': publishDate,
      };
}

class Clue {
  Clue({
    required this.number,
    required this.direction,
    required this.text,
    required this.row,
    required this.col,
    required this.cells,
  });

  factory Clue.fromJson(Map<String, dynamic> j, Direction direction) => Clue(
        number: j['number'] as int,
        direction: direction,
        text: (j['text'] ?? '') as String,
        row: j['row'] as int,
        col: j['col'] as int,
        cells: (j['cells'] as List).cast<int>(),
      );

  final int number;
  final Direction direction;
  final String text;
  final int row;
  final int col;

  /// Row-major cell indices in reading order.
  final List<int> cells;

  String get label => '$number${direction == Direction.across ? 'A' : 'D'}';

  Map<String, dynamic> toJson() =>
      {'number': number, 'text': text, 'row': row, 'col': col, 'length': cells.length, 'cells': cells};
}

/// Player-facing puzzle. Holds hashes, never answers.
class PublicPuzzle {
  PublicPuzzle({
    required this.summary,
    required this.layout,
    required this.salt,
    required this.cellHashes,
    required this.across,
    required this.down,
  });

  factory PublicPuzzle.fromJson(Map<String, dynamic> j) {
    final clues = j['clues'] as Map<String, dynamic>;
    return PublicPuzzle(
      summary: PuzzleSummary.fromJson(j),
      layout: (j['layout'] as List).cast<String>(),
      salt: j['salt'] as String,
      cellHashes: (j['cellHashes'] as List).cast<String?>(),
      across: [for (final c in clues['across'] as List) Clue.fromJson(c as Map<String, dynamic>, Direction.across)],
      down: [for (final c in clues['down'] as List) Clue.fromJson(c as Map<String, dynamic>, Direction.down)],
    );
  }

  final PuzzleSummary summary;
  final List<String> layout;
  final String salt;
  final List<String?> cellHashes;
  final List<Clue> across;
  final List<Clue> down;

  String get id => summary.id;
  int get width => summary.width;
  int get height => summary.height;
  int get cellCount => width * height;

  bool isBlock(int index) => layout[index ~/ width][index % width] == '#';

  List<Clue> clues(Direction d) => d == Direction.across ? across : down;

  Map<String, dynamic> toJson() => {
        ...summary.toJson(),
        'layout': layout,
        'salt': salt,
        'cellHashes': cellHashes,
        'clues': {
          'across': [for (final c in across) c.toJson()],
          'down': [for (final c in down) c.toJson()],
        },
      };
}

class ClueText {
  ClueText(this.number, this.clue);

  factory ClueText.fromJson(Map<String, dynamic> j) => ClueText(j['number'] as int, (j['clue'] ?? '') as String);

  final int number;
  final String clue;

  Map<String, dynamic> toJson() => {'number': number, 'clue': clue};
}

/// Full puzzle as seen by admins (import/export format plus metadata).
class AdminPuzzle {
  AdminPuzzle({
    required this.id,
    required this.title,
    required this.author,
    required this.category,
    required this.difficulty,
    required this.grid,
    required this.across,
    required this.down,
    required this.status,
    this.publishDate,
    this.playCount = 0,
    this.updatedAt,
  });

  factory AdminPuzzle.fromJson(Map<String, dynamic> j) {
    final clues = (j['clues'] ?? const {}) as Map<String, dynamic>;
    List<ClueText> list(String key) =>
        [for (final c in (clues[key] ?? const []) as List) ClueText.fromJson(c as Map<String, dynamic>)];
    return AdminPuzzle(
      id: j['id'] as String?,
      title: (j['title'] ?? '') as String,
      author: (j['author'] ?? '') as String,
      category: (j['category'] ?? 'daily') as String,
      difficulty: Difficulty.parse(j['difficulty'] as String?),
      grid: (j['grid'] as List).cast<String>(),
      across: list('across'),
      down: list('down'),
      status: PuzzleStatus.parse(j['status'] as String?),
      publishDate: j['publishDate'] as String?,
      playCount: (j['playCount'] ?? 0) as int,
      updatedAt: j['updatedAt'] as String?,
    );
  }

  final String? id;
  final String title;
  final String author;
  final String category;
  final Difficulty difficulty;
  final List<String> grid;
  final List<ClueText> across;
  final List<ClueText> down;
  final PuzzleStatus status;
  final String? publishDate;
  final int playCount;
  final String? updatedAt;

  int get height => grid.length;
  int get width => grid.isEmpty ? 0 : grid.first.length;

  AdminPuzzle copyWith({String? publishDate, PuzzleStatus? status, bool clearDate = false}) => AdminPuzzle(
        id: id,
        title: title,
        author: author,
        category: category,
        difficulty: difficulty,
        grid: grid,
        across: across,
        down: down,
        status: status ?? this.status,
        publishDate: clearDate ? null : (publishDate ?? this.publishDate),
        playCount: playCount,
        updatedAt: updatedAt,
      );

  /// Body for create/update/import.
  Map<String, dynamic> toInput() => {
        if (id != null) 'id': id,
        'title': title,
        'author': author,
        'category': category,
        'difficulty': difficulty.name,
        'grid': grid,
        'clues': {
          'across': [for (final c in across) c.toJson()],
          'down': [for (final c in down) c.toJson()],
        },
        'publishDate': publishDate,
        'status': status.name,
      };
}

class ServerProgress {
  ServerProgress({
    required this.puzzleId,
    required this.state,
    required this.timeSeconds,
    required this.hintsUsed,
    required this.completed,
    required this.updatedAt,
    this.completedAt,
  });

  factory ServerProgress.fromJson(Map<String, dynamic> j) => ServerProgress(
        puzzleId: j['puzzleId'] as String,
        state: (j['state'] as Map).cast<String, dynamic>(),
        timeSeconds: j['timeSeconds'] as int,
        hintsUsed: j['hintsUsed'] as int,
        completed: j['completed'] as bool,
        completedAt: j['completedAt'] as String?,
        updatedAt: j['updatedAt'] as String,
      );

  final String puzzleId;
  final Map<String, dynamic> state;
  final int timeSeconds;
  final int hintsUsed;
  final bool completed;
  final String? completedAt;
  final String updatedAt;
}

class Streak {
  const Streak({this.current = 0, this.longest = 0, this.lastSolvedDate});

  factory Streak.fromJson(Map<String, dynamic> j) => Streak(
        current: (j['currentStreak'] ?? 0) as int,
        longest: (j['longestStreak'] ?? 0) as int,
        lastSolvedDate: j['lastSolvedDate'] as String?,
      );

  final int current;
  final int longest;
  final String? lastSolvedDate;
}

class ApiError implements Exception {
  ApiError(this.message, {this.code, this.status, this.details});

  final String message;
  final String? code;
  final int? status;
  final Object? details;

  bool get isOffline => status == null;

  @override
  String toString() => message;
}
