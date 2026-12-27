-- Email verification, password reset and token cleanup.

ALTER TABLE users ADD COLUMN email_verified_at TEXT;

-- One-time tokens sent by email. Only the SHA-256 of a token is stored.
CREATE TABLE user_tokens (
    token_hash TEXT PRIMARY KEY,
    user_id    TEXT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    purpose    TEXT NOT NULL CHECK (purpose IN ('verify_email', 'reset_password')),
    expires_at TEXT NOT NULL,
    created_at TEXT NOT NULL
);

CREATE INDEX idx_user_tokens_user ON user_tokens (user_id, purpose);
CREATE INDEX idx_user_tokens_expires ON user_tokens (expires_at);
CREATE INDEX idx_refresh_tokens_expires ON refresh_tokens (expires_at);

-- The admin account is configured by the operator, so its email counts as verified.
UPDATE users SET email_verified_at = created_at WHERE role = 'admin';
