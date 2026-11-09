# Crossword Daily

A cross-platform crossword app in the NYT style, with an admin panel for building and scheduling puzzles.

```
/app      Flutter client (iOS, Android, web, macOS, Windows, Linux) with the player app and the /admin panel
/server   Rust API (Axum, SQLx, SQLite, JWT auth, OpenAPI docs)
/schema   Shared JSON Schemas: puzzle (authoring/import), public puzzle (player), progress state
```

## Server

### Requirements

- Rust stable, 1.85 or newer (tested with 1.101).
- SQLite is bundled through SQLx, so you don't need to install it.

### Environment variables

| Variable | Required | Default | Purpose |
| --- | --- | --- | --- |
| `DATABASE_URL` | no | `sqlite://crossword.db?mode=rwc` | SQLite database URL. `mode=rwc` creates the file if it's missing. |
| `JWT_SECRET` | **yes** | — | HMAC key for access tokens. Must be at least 16 characters (`openssl rand -hex 32`). |
| `ADMIN_EMAIL` | no | — | When this and `ADMIN_PASSWORD` are both set, this account is created or promoted to admin on every start. |
| `ADMIN_PASSWORD` | no | — | The admin's password. It's re-applied on every start, so the environment is the source of truth. |
| `BIND_ADDR` | no | `0.0.0.0:8080` | Listen address. |
| `PUZZLE_TIMEZONE` | no | `UTC` | IANA timezone that decides which puzzle is "today" and how streak days are counted (e.g. `America/New_York`). |
| `CORS_ORIGINS` | no | `*` | Comma-separated list of allowed origins. |
| `ACCESS_TOKEN_TTL_MINUTES` | no | `15` | Access-token lifetime. |
| `REFRESH_TOKEN_TTL_DAYS` | no | `30` | Refresh-token lifetime. Refresh tokens are single-use and rotate on each refresh. |
| `SEED_ON_START` | no | `false` | When `true`, loads the seed file on start if the database has no puzzles. |
| `SEED_FILE` | no | `seed/puzzles.json` | Seed file that `SEED_ON_START` uses. |
| `WORDLIST_PATH` | no | bundled list | Word list for admin fill suggestions. One word per line; an optional `;score` suffix is ignored. |
| `RUST_LOG` | no | `info` | Tracing filter. |

`server/.env.example` contains every variable. A `.env` file in `server/` is loaded automatically.

### Run

```sh
cd server
cp .env.example .env              # then set JWT_SECRET and ADMIN_PASSWORD
cargo run                         # migrates, ensures the admin exists, serves on :8080
cargo run -- seed                 # load seed/puzzles.json (idempotent; stable ids)
cargo run -- seed path/to/file.json
cargo run -- migrate              # only apply migrations
cargo test                        # unit + HTTP integration tests (in-memory SQLite)
```

- API docs: `http://localhost:8080/docs` (Swagger UI). The raw spec is at `/openapi.json`.
- Health check: `GET /health`.
- Migrations live in `server/migrations` and are embedded in the binary. They run automatically on start.

The seed contains 6 puzzles in 3 categories (Mini, Science, Tech) covering every difficulty. Their publish dates are relative to the day you seed: the newest is dated today, so `/v1/puzzles/today` works right away.

| Title | Category | Difficulty | Size |
| --- | --- | --- | --- |
| Morning Mini | Mini | Easy | 5×5 |
| Short Stripes | Mini | Medium | 5×5 |
| Lab Notes | Science | Easy | 9×9 |
| Elemental | Science | Hard | 9×9 |
| Under the Hood | Tech | Expert | 9×9 |
| Log In | Tech | Easy | 5×5 (today, `scheduled`) |

### Docker

```sh
cd server
docker build -t crossword-server .
docker run -p 8080:8080 -v crossword-data:/data \
  -e JWT_SECRET=$(openssl rand -hex 32) \
  -e ADMIN_EMAIL=admin@example.com -e ADMIN_PASSWORD=change-me \
  crossword-server
```

The image stores the database at `/data/crossword.db` and seeds an empty database on first start (`SEED_ON_START=true`).

### Postgres

The SQL is written to be portable: TEXT ids and dates, `$n` placeholders, and `ON CONFLICT` upserts. To move to Postgres:

1. Enable the `postgres` feature of `sqlx`.
2. Change `Db` in `server/src/db.rs` to `sqlx::Postgres` and swap the SQLite connect options for `PgPoolOptions`.
3. Point `DATABASE_URL` at your database.

This path has not been tested yet.

### API summary (all under `/v1`)

| Method | Path | Auth |
| --- | --- | --- |
| POST | `/auth/register`, `/auth/login`, `/auth/refresh`, `/auth/logout` | — |
| GET | `/auth/me` | user |
| GET | `/categories`, `/puzzles?category=&difficulty=&page=&limit=`, `/puzzles/today`, `/puzzles/{id}` | — (admins can also preview unpublished puzzles) |
| POST | `/puzzles/{id}/check`, `/puzzles/{id}/reveal` | — |
| PUT / GET | `/progress/{puzzleId}`, `GET /progress`, `GET /stats` | user |
| GET / POST | `/admin/puzzles` | admin |
| GET / PUT / DELETE | `/admin/puzzles/{id}` | admin |
| POST | `/admin/puzzles/{id}/duplicate`, `/admin/puzzles/import`, `/admin/puzzles/validate` | admin |
| GET | `/admin/puzzles/export`, `/admin/analytics`, `/admin/words?pattern=C.T` | admin |

**Answer protection.** Players never receive answer letters. Each open cell is sent as `cellHashes[i]`, the first 16 hex characters of `SHA-256("{salt}:{i}:{LETTER}")`, using a random salt per puzzle that rotates whenever the grid changes.

- **Check** hashes the player's entry locally, so it works offline.
- **Reveal** asks the server (`POST /puzzles/{id}/reveal`).
- **Completion** is verified server-side before it counts toward stats or streaks (`PUT /progress` rejects wrong solutions with 422).
- **Limitation:** each cell has only 36 possible values, so a determined user can brute-force a hash. The offline Reveal fallback relies on exactly this. Hashing keeps the answers out of the payload and out of casual inspection. It is not cryptographic secrecy.

**Scheduling.** A puzzle is live when its status is `published` or `scheduled` and its publish date is today or earlier in `PUZZLE_TIMEZONE`. So `scheduled` means "goes live automatically on its date." `/puzzles/today` returns the live puzzle dated today, preferring the Daily category. If nothing is dated today, it returns the most recent dated live puzzle. Drafts are never visible to players. A puzzle can only be saved as scheduled or published if it passes validation (all cells filled, every entry clued).

## App

### Requirements

- Flutter stable 3.47 or newer (Dart 3.13). The committed `pubspec.lock` requires this; tested with 3.47.9.
- Platform toolchains for the targets you build: Xcode for iOS and macOS, the Android SDK, Visual Studio for Windows, and clang/cmake/GTK 3/libsecret for Linux.

### Setup

```sh
cd app
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # regenerates lib/data/database.g.dart (Drift)
./tool/fetch_web_assets.sh                                  # web only: sqlite3.wasm + drift_worker.js (already committed)
```

The API URL is set at build time with `--dart-define=API_BASE_URL=...` and defaults to `http://localhost:8080`.

### Run

```sh
flutter run -d chrome  --dart-define=API_BASE_URL=http://localhost:8080
flutter run -d macos   --dart-define=API_BASE_URL=http://localhost:8080
flutter run -d linux   --dart-define=API_BASE_URL=http://localhost:8080
flutter run -d windows --dart-define=API_BASE_URL=http://localhost:8080
flutter run -d <android-emulator> --dart-define=API_BASE_URL=http://10.0.2.2:8080   # emulator's alias for the host
flutter run -d <ios-simulator>    --dart-define=API_BASE_URL=http://localhost:8080
flutter test
```

Debug Android builds allow cleartext HTTP. Release builds expect HTTPS.

### Platform builds

```sh
flutter build web      --release --dart-define=API_BASE_URL=https://api.example.com   # → build/web
flutter build apk      --release --dart-define=API_BASE_URL=https://api.example.com
flutter build appbundle --release --dart-define=API_BASE_URL=https://api.example.com
flutter build ipa      --release --dart-define=API_BASE_URL=https://api.example.com   # needs signing in Xcode
flutter build macos    --release --dart-define=API_BASE_URL=https://api.example.com
flutter build windows  --release --dart-define=API_BASE_URL=https://api.example.com
flutter build linux    --release --dart-define=API_BASE_URL=https://api.example.com
```

On the web, the server's `CORS_ORIGINS` must include the site's origin. Drift needs `sqlite3.wasm` and `drift_worker.js` next to `index.html`. They are already in `app/web/`.

### How it works

- **Layout:**
  - Width of 720 px or more (tablet, web, desktop): grid and clue lists side by side. From 1,100 px the Across and Down lists sit in two columns.
  - Narrower (phone): grid, then the clue bar, then a custom on-screen keyboard.
- **Controls:**

  | Input | Action |
  | --- | --- |
  | Letters A–Z, digits | Fill the selected square |
  | Arrow keys or swipes | Move. An arrow across the current direction first turns the cursor, as on nytimes.com |
  | Tap the selected cell | Switch between Across and Down |
  | Tab, Space or Enter | Next clue (with Shift: previous) |
  | Backspace / Delete | Erase |
  | Shift+P | Toggle pencil |
  | Esc | Pause (the grid is hidden while paused) |

- **Pencil:** pencil entries are drawn in graphite gray in Caveat, with a slight per-cell tilt and a grain shader (`app/shaders/pencil.frag`). Pen entries are solid black. Check and Reveal turn pencil cells into pen.
- **Hints:** Check, Reveal and Clear each work on a letter, a word or the whole puzzle. Revealed cells get a red corner mark. Each Check or Reveal adds one to "hints used".
- **Offline-first:** progress is saved to Drift (SQLite, or IndexedDB/OPFS on web) as you type. Opened puzzles and the catalog are cached so they can be played offline. When you're logged in, changed rows sync to the server:
  - Sync runs about 2 s after a change, on app start and resume, after login, and on pull-to-refresh.
  - Conflicts are last-write-wins, and a completed solve is never undone.
  - Guests keep everything on the device. When a guest logs in, their local progress is uploaded to the account.
- **Levels:** Easy is always open. Each later difficulty unlocks after you solve 3 puzzles at the previous one, or every available puzzle at it if fewer than 3 exist. Today's puzzle is always playable.
- **Streaks:** consecutive days with at least one solve. The server counts days in `PUZZLE_TIMEZONE`. Guests' streaks are counted locally in device time.

### Admin panel

Log in as the `ADMIN_EMAIL` account. The admin icon then appears on the home screen, or you can go to `/admin` (on web: `#/admin`). Everything under `/admin` redirects to the login page for guests and to the home screen for players.

- **Dashboard:** puzzle counts by status, players, plays and solves; upcoming dated puzzles; days in the next two weeks with nothing scheduled; most played puzzles; and a breakdown by category and difficulty.
- **Puzzles:** search and filter by status or category; edit, play-test (admins can open drafts), duplicate, delete, and export one puzzle; import or export in bulk. Import accepts a JSON file or pasted JSON: an array, or `{"puzzles": [...]}`. Puzzles whose `id` already exists are updated. If any puzzle in the batch fails validation, nothing is imported.
- **Editor:**
  - Choose the grid size: presets from 5×5 to 21×21, or any size from 3 to 25.
  - Two tools: *Type letters*, and *Toggle blocks* (clicking a cell toggles a block). Typing `.` or `#` also toggles a block.
  - The symmetry toggle keeps blocks rotationally symmetric.
  - Entries are numbered automatically, and clue text stays attached to an entry while you edit other parts of the grid.
  - The Checks tab validates live: unfilled squares, missing clues, two-letter entries, unchecked squares, asymmetry, cut-off regions and duplicate entries.
  - "Check entries against the word list" flags entries missing from the word list.
  - Fill suggestions for the selected entry come from `/admin/words`.
  - Metadata: title, author, category, difficulty, publish date and status.
- **Calendar:** month view of dated puzzles. Click a day to open a puzzle, unschedule it, schedule an existing draft, or create a new puzzle pre-dated to that day.

The admin panel is built for web and desktop. It also works on tablets.

## Tests

```sh
cd server && cargo test        # 4 unit + 7 HTTP integration tests
cd app && flutter test         # 18 tests: game logic, hashing parity with the server, numbering, streaks, levels, editor
```
