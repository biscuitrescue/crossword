import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'database.g.dart';

/// Local solving progress. The source of truth while offline; rows with
/// `dirty` set are pushed to the server by the sync service.
class ProgressEntries extends Table {
  TextColumn get puzzleId => text()();

  /// JSON matching schema/progress-state.schema.json.
  TextColumn get state => text()();
  IntColumn get timeSeconds => integer().withDefault(const Constant(0))();
  IntColumn get hintsUsed => integer().withDefault(const Constant(0))();
  BoolColumn get completed => boolean().withDefault(const Constant(false))();

  /// RFC 3339; used for streaks and recent solves.
  TextColumn get completedAt => text().nullable()();

  /// RFC 3339 UTC; last-write-wins when syncing.
  TextColumn get updatedAt => text()();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  // Denormalised puzzle metadata so stats and levels work offline.
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant(''))();
  TextColumn get difficulty => text().withDefault(const Constant('easy'))();
  IntColumn get percentFilled => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {puzzleId};
}

/// Player-format puzzles kept for offline play.
class CachedPuzzles extends Table {
  TextColumn get id => text()();
  TextColumn get json => text()();
  TextColumn get fetchedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Small key/value store for cached lists and the last known streak.
class KeyValues extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [ProgressEntries, CachedPuzzles, KeyValues])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _open());

  @override
  int get schemaVersion => 1;

  static QueryExecutor _open() => driftDatabase(
        name: 'crossword_daily',
        web: DriftWebOptions(
          sqlite3Wasm: Uri.parse('sqlite3.wasm'),
          driftWorker: Uri.parse('drift_worker.js'),
        ),
      );

  // ---- progress ----

  Future<ProgressEntry?> progressFor(String puzzleId) =>
      (select(progressEntries)..where((p) => p.puzzleId.equals(puzzleId))).getSingleOrNull();

  Stream<List<ProgressEntry>> watchProgress() => select(progressEntries).watch();

  Future<List<ProgressEntry>> allProgress() => select(progressEntries).get();

  Future<List<ProgressEntry>> dirtyProgress() =>
      (select(progressEntries)..where((p) => p.dirty.equals(true))).get();

  Future<void> upsertProgress(ProgressEntriesCompanion entry) =>
      into(progressEntries).insertOnConflictUpdate(entry);

  Future<void> markClean(String puzzleId, String updatedAt) =>
      (update(progressEntries)..where((p) => p.puzzleId.equals(puzzleId) & p.updatedAt.equals(updatedAt)))
          .write(const ProgressEntriesCompanion(dirty: Value(false)));

  Future<void> clearProgress() => delete(progressEntries).go();

  // ---- puzzle cache ----

  Future<String?> cachedPuzzle(String id) async =>
      (await (select(cachedPuzzles)..where((p) => p.id.equals(id))).getSingleOrNull())?.json;

  Future<void> cachePuzzle(String id, String json) => into(cachedPuzzles).insertOnConflictUpdate(
        CachedPuzzlesCompanion.insert(id: id, json: json, fetchedAt: DateTime.now().toUtc().toIso8601String()),
      );

  // ---- key/value ----

  Future<String?> readValue(String key) async =>
      (await (select(keyValues)..where((k) => k.key.equals(key))).getSingleOrNull())?.value;

  Future<void> writeValue(String key, String value) =>
      into(keyValues).insertOnConflictUpdate(KeyValuesCompanion.insert(key: key, value: value));

  Future<void> deleteValue(String key) => (delete(keyValues)..where((k) => k.key.equals(key))).go();
}
