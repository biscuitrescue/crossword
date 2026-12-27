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
| `ADMIN_EMAIL` | no | — | When this and `ADMIN_PASSWORD` are both set, this account is created as admin on start. If a player account already uses the address, it's promoted, its password is replaced with `ADMIN_PASSWORD` and its sessions are revoked, so nobody can claim admin by registering the address first. |
| `ADMIN_PASSWORD` | no | — | The admin's initial password. Once the admin exists, a password changed in the app is kept across restarts. |
| `ADMIN_RESET_PASSWORD` | no | `false` | When `true`, re-applies `ADMIN_PASSWORD` to the existing admin on start and logs it out everywhere. Use it for one start to recover access, then remove it. |
| `BIND_ADDR` | no | `0.0.0.0:8080` | Listen address. |
| `PUZZLE_TIMEZONE` | no | `UTC` | IANA timezone that decides which puzzle is "today" and how streak days are counted (e.g. `America/New_York`). |
| `CORS_ORIGINS` | no | `*` | Comma-separated list of allowed origins. |
| `ACCESS_TOKEN_TTL_MINUTES` | no | `15` | Access-token lifetime. |
| `REFRESH_TOKEN_TTL_DAYS` | no | `30` | Refresh-token lifetime. Refresh tokens are single-use and rotate on each refresh. |
| `SEED_ON_START` | no | `false` | When `true`, loads the seed file on start if the database has no puzzles. |
| `SEED_FILE` | no | `seed/puzzles.json` | Seed file that `SEED_ON_START` uses. |
| `WORDLIST_PATH` | no | bundled list | Word list for admin fill suggestions. One word per line; an optional `;score` suffix is ignored. |
| `WEB_DIR` | no | — | Folder with the built web app (`app/build/web`). When set, the server serves it at `/`, so the app and the API share one origin. |
| `PUBLIC_URL` | with `SMTP_URL` | `http://localhost:<port>` | The server's public base URL, e.g. `https://crossword.example.com`. Used in emailed links. When it starts with `https://`, responses also carry HSTS. |
| `SMTP_URL` | no | — | Mail server for verification and password-reset emails: `smtps://user:pass@host:465`, or `smtp://user:pass@host:587?tls=required` for STARTTLS. Without it, emails, links included, are only written to the log. |
| `MAIL_FROM` | no | `Crossword Daily <no-reply@localhost>` | Sender of those emails. |
| `OPERATOR_NAME` | no | generic text | Who runs the service, shown in the privacy policy. |
| `CONTACT_EMAIL` | no | — | Contact address shown in the privacy policy. |
| `AUTH_RATE_LIMIT_PER_MINUTE` | no | `20` | Requests per minute per client IP to the endpoints that check a password or send email (register, login, refresh, password change/reset, email verification, account deletion, and their web pages). Over the limit: `429` with `Retry-After`. |
| `TRUST_PROXY_HEADERS` | no | `false` | Take the client IP from the last `X-Forwarded-For` entry. Set it only when the server is reachable solely through a proxy that sets that header, or clients could fake their IP. |
| `BACKUP_DIR` | no | — | Folder for database snapshots. When set, one is written at start and then every `BACKUP_INTERVAL_HOURS`. |
| `BACKUP_INTERVAL_HOURS` | no | `24` | Time between snapshots. |
| `BACKUP_KEEP` | no | `14` | Snapshots to keep; older ones are deleted. |
| `LOG_FORMAT` | no | text | `json` writes one JSON object per log line, for log collectors. |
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
cargo run -- backup               # snapshot into BACKUP_DIR
cargo run -- backup /path/dir     # dated snapshot in that folder; a path ending in .db writes exactly that file
cargo run -- healthcheck          # exit 0 if GET /health on this machine answers 200 (used by Docker)
cargo test                        # unit + HTTP integration tests (in-memory SQLite)
```

- API docs: `http://localhost:8080/docs` (Swagger UI). The raw spec is at `/openapi.json`.
- Health check: `GET /health` answers `200` when the database responds and `503` when it doesn't.
- The server stops cleanly on Ctrl+C and on `SIGTERM`, finishing open requests first.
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

The image stores the database at `/data/crossword.db`, seeds an empty database on first start (`SEED_ON_START=true`) and writes daily snapshots to `/data/backups` (`BACKUP_DIR`). It has a `HEALTHCHECK` that runs `crossword-server healthcheck`, and `docker stop` shuts it down cleanly.

### Production deploy

`deploy/` has a Docker Compose stack: the server, which also serves the web app, behind [Caddy](https://caddyserver.com), which gets and renews HTTPS certificates by itself.

1. Point your domain's DNS at the machine, and open ports 80 and 443.
2. Build the web app against that domain:
   ```sh
   cd app && flutter build web --release --no-web-resources-cdn --dart-define=API_BASE_URL=https://crossword.example.com
   ```
3. Create the settings file and fill it in. `JWT_SECRET`, `ADMIN_EMAIL` and `ADMIN_PASSWORD` are required; set `SMTP_URL`, `OPERATOR_NAME` and `CONTACT_EMAIL` too.
   ```sh
   cp deploy/.env.example deploy/.env   # git-ignored
   ```
4. Start it:
   ```sh
   cd deploy && docker compose up -d --build
   ```

Compose sets `PUBLIC_URL` and `CORS_ORIGINS` to `https://$DOMAIN`, turns on `TRUST_PROXY_HEADERS` (the server has no published port, so only Caddy can reach it) and JSON logs. Build the mobile and desktop apps with the same `API_BASE_URL`.

On a platform that terminates HTTPS for you (Fly.io, Render, Railway and the like), run the server image alone. Set `PUBLIC_URL` and `CORS_ORIGINS` to your HTTPS origin, and set `TRUST_PROXY_HEADERS=true` only if the platform's proxy is the sole way in.

The server sends these headers on every response: `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy`, `Permissions-Policy`, `Cross-Origin-Opener-Policy`, a Content Security Policy limited to `frame-ancestors 'none'; object-src 'none'; base-uri 'self'` (CanvasKit needs WebAssembly and inline bootstrap code, so scripts aren't restricted), and `Strict-Transport-Security` when `PUBLIC_URL` is HTTPS.

### Backups

SQLite keeps everything in one file, so back it up:

- **Snapshots:** with `BACKUP_DIR` set, the server writes `crossword-<UTC time>.db` with `VACUUM INTO`, which is consistent while the server runs. It keeps the newest `BACKUP_KEEP`. The Docker image does this daily in `/data/backups`.
- **Copy them off the machine.** Snapshots in the same volume don't survive losing the disk. Sync the folder to object storage on a schedule, for example `rclone sync /var/lib/docker/volumes/deploy_crossword-data/_data/backups remote:crossword-backups`. For continuous replication, run [Litestream](https://litestream.io) next to the server instead.
- **Restore:** stop the server, replace the database file with a snapshot, delete any `crossword.db-wal` and `crossword.db-shm` next to it, and start the server again.

The SQLite database also means one server instance. To run several, move to Postgres (below).

### Monitoring

- Point an uptime monitor (UptimeRobot, Better Stack, Healthchecks.io or similar) at `https://<domain>/health`.
- Each request is logged with its method, path (never the query string, which can hold one-time tokens), status, duration and an `x-request-id`. The same id is returned in the response header, so a user's report can be matched to the log. Server errors are logged at `ERROR` with the cause.
- Set `LOG_FORMAT=json` to send logs to a collector.
- Error tracking such as Sentry isn't built in. It needs an account and a DSN.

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
| DELETE | `/auth/me` (body `{"password"}`): deletes the account and all its data | user |
| POST | `/auth/password/change` (logs out other devices, returns a new session), `/auth/email/resend` | user |
| POST | `/auth/password/forgot` (always `202`), `/auth/password/reset`, `/auth/email/verify` | — |
| GET | `/categories`, `/puzzles?category=&difficulty=&page=&limit=`, `/puzzles/today`, `/puzzles/{id}` | — (admins can also preview unpublished puzzles) |
| POST | `/puzzles/{id}/check`, `/puzzles/{id}/reveal` | — |
| PUT / GET | `/progress/{puzzleId}`, `GET /progress`, `GET /stats` | user |
| GET / POST | `/admin/puzzles` | admin |
| GET / PUT / DELETE | `/admin/puzzles/{id}` | admin |
| POST | `/admin/puzzles/{id}/duplicate`, `/admin/puzzles/import`, `/admin/puzzles/import/crosswordlabs`, `/admin/puzzles/validate` | admin |
| GET | `/admin/puzzles/export`, `/admin/analytics`, `/admin/words?pattern=C.T` | admin |

**Pages outside `/v1`** (server-rendered HTML, no app needed):

| Path | Purpose |
| --- | --- |
| `/privacy` | Privacy policy. Use this URL in the App Store and Play Console. |
| `/account/delete` | Delete an account with email and password. Use this URL for Google Play's account-deletion link. |
| `/account/verify-email?token=` | Opened from the confirmation email. |
| `/account/reset-password?token=` | Opened from the reset email; sets a new password. |
| `/account/forgot-password` | Asks for a reset email. |

**Accounts.**

- Registering sends a confirmation link, valid for 3 days. Accounts work before they're confirmed; the app shows the status under *Account*.
- *Forgot password?* on the login screen emails a reset link, valid for 1 hour and only once. The answer is the same whether or not the address has an account. Resetting logs the account out everywhere and also confirms the email.
- *Account > Delete account* asks for the password, then deletes the user. The database cascades to progress, streaks, sessions and email tokens. The app also clears the progress it saved on the device. Admin accounts can't be deleted this way.
- Roles are read from the database on every request, so demoting an admin or deleting an account takes effect at once, without waiting for the access token to expire.
- Expired sessions and email tokens are deleted hourly.
- Before publishing, read `/privacy` and check that it matches how you run the service: your hosting and email providers, and whether you need to add anything for your jurisdiction or for children. The text lives in `server/src/pages.rs`.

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
flutter build web      --release --no-web-resources-cdn --dart-define=API_BASE_URL=https://api.example.com   # → build/web
flutter build apk      --release --dart-define=API_BASE_URL=https://api.example.com
flutter build appbundle --release --dart-define=API_BASE_URL=https://api.example.com
flutter build ipa      --release --dart-define=API_BASE_URL=https://api.example.com   # needs signing in Xcode
flutter build macos    --release --dart-define=API_BASE_URL=https://api.example.com
flutter build windows  --release --dart-define=API_BASE_URL=https://api.example.com
flutter build linux    --release --dart-define=API_BASE_URL=https://api.example.com
```

On the web, the server's `CORS_ORIGINS` must include the site's origin. Drift needs `sqlite3.wasm` and `drift_worker.js` next to `index.html`. They are already in `app/web/`.

#### Installable web app

The web build is a Progressive Web App: people open the site and install it to their home screen or desktop, with no app store. Once installed it opens in its own window and starts offline.

- **Install:** Chrome, Edge and Android browsers show an "Install" banner (or the install icon in the address bar). On iPhone and iPad, the banner explains Safari's Share > Add to Home Screen.
- **Requirements:** the site must be served over HTTPS (`localhost` is fine for testing).
- **Offline:** `app/web/sw.js` caches the app's files (network first, so a new deploy shows up on the next launch). Puzzles and progress are already stored offline by the app itself.
- **Build with `--no-web-resources-cdn`** so CanvasKit is served from your site and can be cached for offline use.
- **Updates:** deploy a new build. Installed apps pick it up the next time they open online.

The simplest deploy is one server for both: build the web app with `API_BASE_URL` set to the site's own URL, then start the server with `WEB_DIR` pointing at `app/build/web`. Put it behind an HTTPS proxy such as Caddy, or a host that provides HTTPS.

```sh
cd app && flutter build web --release --no-web-resources-cdn --dart-define=API_BASE_URL=https://crossword.example.com
cd ../server && WEB_DIR=../app/build/web cargo run --release
# Docker: docker run ... -v "$PWD/app/build/web:/app/web:ro" -e WEB_DIR=/app/web crossword-server
```

#### Android

Needs JDK 17 or newer (21 recommended) and the Android SDK with platform 36 and NDK `28.2.13676358`. The NDK is required because SQLite is compiled from source by the `sqlite3` package's build hook. Run `flutter config --android-sdk <sdk> --jdk-dir <jdk>` once.

Release builds are signed with `android/key.properties` when that file exists. Both the file and the keystore are git-ignored. Without it, release builds fall back to the debug key, which is fine for testing but not accepted by the Play Store. To create an upload key:

```sh
keytool -genkey -v -keystore app/android/upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
cat > app/android/key.properties <<'EOF'
storeFile=../upload.jks
storePassword=...
keyAlias=upload
keyPassword=...
EOF
```

Release builds block plain HTTP, so point `API_BASE_URL` at an HTTPS server. Debug builds allow HTTP; use `http://10.0.2.2:8080` from the emulator.

#### iOS and macOS

Apple builds need a Mac with Xcode. Flutter resolves the plugins through Swift Package Manager, so CocoaPods isn't needed. Minimum versions are iOS 15 and macOS 12.

```sh
flutter build ios --release --no-codesign      # unsigned build, to verify it compiles
flutter build ipa --release                     # signed archive: set your Team in ios/Runner.xcworkspace first
flutter build macos --release
```

- iOS permits plain HTTP only to `localhost` and `.local` hosts (`NSAllowsLocalNetworking`). Production needs HTTPS.
- The macOS app has the `network.client` entitlement. It stores tokens in the legacy keychain, so it needs no keychain-sharing entitlement or provisioning profile.

### CI

`.github/workflows/build.yml` builds everything on each push to `main`:

| Job | Runner | What it does |
| --- | --- | --- |
| Server | Linux | clippy, tests, the Docker image, and a check that the container turns healthy and stops on `SIGTERM` |
| App checks | Linux | `flutter analyze --no-fatal-infos` (infos such as deprecations are listed but don't fail the build) and `flutter test` |
| Android | Linux | APK and AAB |
| iOS | macOS | Unsigned device build and simulator `.app` |
| macOS | macOS | `.app` |
| Web, Linux | Linux | Web and Linux bundles |
| Windows | Windows | Windows build |

Each job uploads its builds as artifacts.

Optional settings:

- **Repository variable `API_BASE_URL`:** the API URL baked into the builds. Without it, pushes get a warning and builds point at `http://localhost:8080`.
- **Repository secrets** `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`: used for Play-ready signing.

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
- **Crossword Labs import:** Import > *From a Crossword Labs link*. Paste the puzzle's link (`https://crosswordlabs.com/view/...`) and choose a category and difficulty. The server fetches the public page and saves the grid, clues and title as a new draft, then opens it in the editor. Set the publish date and status there and save.
  - Clues are renumbered in this app's reading order, so the numbers can differ from Crossword Labs'.
  - Crossword Labs grids are freeform, so the Checks tab warns about asymmetry and unchecked squares. These are warnings only and don't block publishing.
  - Grids larger than 25×25, or answers with characters other than A–Z and 0–9, are rejected.
  - Importing the same link twice makes two drafts. To fix a published puzzle, edit it in the editor, or import again and delete the old one.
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
cd server && cargo test        # 9 unit + 18 HTTP integration tests
cd app && flutter test         # 20 tests: game logic, hashing parity with the server, numbering, streaks, levels, editor, account deletion
```
