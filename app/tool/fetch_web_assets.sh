#!/usr/bin/env sh
# Downloads the SQLite WASM build and drift web worker used by Drift on the
# web target. Versions must match the resolved sqlite3 / drift packages
# (see pubspec.lock); re-run after upgrading either.
set -eu
cd "$(dirname "$0")/.."
SQLITE3_VERSION=$(awk '/^  sqlite3:/{f=1} f&&/version:/{gsub(/"/,"",$2);print $2;exit}' pubspec.lock)
DRIFT_VERSION=$(awk '/^  drift:/{f=1} f&&/version:/{gsub(/"/,"",$2);print $2;exit}' pubspec.lock)
echo "sqlite3 $SQLITE3_VERSION, drift $DRIFT_VERSION"
curl -fsSL -o web/sqlite3.wasm "https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-$SQLITE3_VERSION/sqlite3.wasm"
curl -fsSL -o web/drift_worker.js "https://github.com/simolus3/drift/releases/download/drift-$DRIFT_VERSION/drift_worker.js"
ls -l web/sqlite3.wasm web/drift_worker.js
