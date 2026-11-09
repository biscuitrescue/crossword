-- Crossword Daily schema.
-- Kept to portable SQL (TEXT ids/dates, INTEGER, BOOLEAN) so it runs on SQLite
-- and on Postgres with only the pool type changed.

CREATE TABLE users (
    id            TEXT PRIMARY KEY,
    email         TEXT NOT NULL UNIQUE,
    display_name  TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    role          TEXT NOT NULL DEFAULT 'player' CHECK (role IN ('player', 'admin')),
    created_at    TEXT NOT NULL
);

CREATE TABLE refresh_tokens (
    token_hash TEXT PRIMARY KEY,
    user_id    TEXT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    expires_at TEXT NOT NULL,
    created_at TEXT NOT NULL
);

CREATE INDEX idx_refresh_tokens_user ON refresh_tokens (user_id);

CREATE TABLE categories (
    slug         TEXT PRIMARY KEY,
    name         TEXT NOT NULL,
    description  TEXT NOT NULL DEFAULT '',
    default_size INTEGER,
    sort_order   INTEGER NOT NULL DEFAULT 0
);

INSERT INTO categories (slug, name, description, default_size, sort_order) VALUES
    ('daily',   'Daily',       'The classic daily crossword.',          15,   0),
    ('mini',    'Mini 5x5',    'A quick five-by-five warm-up.',          5,    1),
    ('midi',    'Midi 9x9',    'Somewhere between a mini and a daily.',  9,    2),
    ('sunday',  'Sunday 15x15','The big weekend puzzle.',                15,   3),
    ('themed',  'Themed',      'Puzzles built around a theme.',          NULL, 4),
    ('science', 'Science',     'Atoms, organisms and orbits.',           NULL, 5),
    ('movies',  'Movies',      'Lights, camera, crossword.',             NULL, 6),
    ('tech',    'Tech',        'Bits, bytes and gadgets.',               NULL, 7);

CREATE TABLE puzzles (
    id           TEXT PRIMARY KEY,
    title        TEXT NOT NULL,
    author       TEXT NOT NULL DEFAULT '',
    category     TEXT NOT NULL REFERENCES categories (slug),
    difficulty   TEXT NOT NULL CHECK (difficulty IN ('easy', 'medium', 'hard', 'expert')),
    width        INTEGER NOT NULL,
    height       INTEGER NOT NULL,
    -- JSON array of row strings: '#' block, 'A'-'Z' answer letter, '.' unfilled (drafts only)
    grid         TEXT NOT NULL,
    -- JSON {"across":[{"number":1,"clue":"..."}],"down":[...]}
    clues        TEXT NOT NULL,
    -- Per-puzzle salt for the answer hashes sent to players
    salt         TEXT NOT NULL,
    publish_date TEXT,
    status       TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'scheduled', 'published')),
    created_by   TEXT REFERENCES users (id) ON DELETE SET NULL,
    created_at   TEXT NOT NULL,
    updated_at   TEXT NOT NULL
);

CREATE INDEX idx_puzzles_status_date ON puzzles (status, publish_date);
CREATE INDEX idx_puzzles_category ON puzzles (category, difficulty);

CREATE TABLE progress (
    user_id      TEXT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    puzzle_id    TEXT NOT NULL REFERENCES puzzles (id) ON DELETE CASCADE,
    -- Opaque client state JSON; the server only reads "letters" to verify completion
    state        TEXT NOT NULL,
    time_seconds INTEGER NOT NULL DEFAULT 0,
    hints_used   INTEGER NOT NULL DEFAULT 0,
    completed    BOOLEAN NOT NULL DEFAULT FALSE,
    completed_at TEXT,
    updated_at   TEXT NOT NULL,
    PRIMARY KEY (user_id, puzzle_id)
);

CREATE INDEX idx_progress_puzzle ON progress (puzzle_id);

CREATE TABLE streaks (
    user_id          TEXT PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    current_streak   INTEGER NOT NULL DEFAULT 0,
    longest_streak   INTEGER NOT NULL DEFAULT 0,
    last_solved_date TEXT
);
