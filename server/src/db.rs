//! Database access. Queries use portable SQL with `$n` placeholders; switching
//! to Postgres means changing `Db` to `sqlx::Postgres` and enabling the
//! `postgres` feature.

use std::str::FromStr;

use anyhow::Context;
use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions};
use uuid::Uuid;

use crate::{auth::hash_password, config::Config};

pub type Db = sqlx::Sqlite;
pub type DbPool = sqlx::Pool<Db>;

pub async fn connect(url: &str) -> anyhow::Result<DbPool> {
    let in_memory = url.contains(":memory:");
    let mut options = SqliteConnectOptions::from_str(url)
        .with_context(|| format!("invalid DATABASE_URL '{url}'"))?
        .foreign_keys(true)
        .create_if_missing(true);
    if !in_memory {
        options = options.journal_mode(SqliteJournalMode::Wal);
    }
    let pool = SqlitePoolOptions::new()
        // An in-memory database exists per connection, so keep exactly one.
        .max_connections(if in_memory { 1 } else { 8 })
        .connect_with(options)
        .await
        .context("connecting to database")?;
    Ok(pool)
}

pub async fn migrate(pool: &DbPool) -> anyhow::Result<()> {
    sqlx::migrate!("./migrations").run(pool).await.context("running migrations")?;
    Ok(())
}

/// Creates the admin from ADMIN_EMAIL / ADMIN_PASSWORD on first start.
///
/// - No account with that email: it is created as admin with ADMIN_PASSWORD.
/// - A player account with that email: it is promoted and its password is
///   replaced with ADMIN_PASSWORD, and its sessions are revoked. Otherwise
///   whoever registered the address first would become admin.
/// - Already an admin: the password is left alone, so a password changed in
///   the app survives restarts. Set ADMIN_RESET_PASSWORD=true to re-apply it.
pub async fn ensure_admin(pool: &DbPool, config: &Config) -> anyhow::Result<()> {
    let (Some(email), Some(password)) = (&config.admin_email, &config.admin_password) else {
        return Ok(());
    };
    let email = email.trim().to_lowercase();
    let existing: Option<(String, String)> = sqlx::query_as("SELECT id, role FROM users WHERE email = $1")
        .bind(&email)
        .fetch_optional(pool)
        .await?;
    match existing {
        Some((_, role)) if role == "admin" && !config.admin_reset_password => {}
        Some((id, role)) => {
            let hash = hash_password(password)?;
            let mut tx = pool.begin().await?;
            sqlx::query(
                "UPDATE users SET role = 'admin', password_hash = $1, email_verified_at = COALESCE(email_verified_at, $2)
                 WHERE id = $3",
            )
            .bind(&hash)
            .bind(now())
            .bind(&id)
            .execute(&mut *tx)
            .await?;
            sqlx::query("DELETE FROM refresh_tokens WHERE user_id = $1").bind(&id).execute(&mut *tx).await?;
            tx.commit().await?;
            if role == "admin" {
                tracing::info!(%email, "ADMIN_RESET_PASSWORD: admin password re-applied, sessions revoked");
            } else {
                tracing::warn!(%email, "promoted existing account to admin and replaced its password");
            }
        }
        None => {
            let hash = hash_password(password)?;
            let created = now();
            sqlx::query(
                "INSERT INTO users (id, email, display_name, password_hash, role, created_at, email_verified_at)
                 VALUES ($1, $2, $3, $4, 'admin', $5, $5)",
            )
            .bind(Uuid::new_v4().to_string())
            .bind(&email)
            .bind("Admin")
            .bind(&hash)
            .bind(&created)
            .execute(pool)
            .await?;
            tracing::info!(%email, "created admin user");
        }
    }
    Ok(())
}

/// Checks that the database answers.
pub async fn ping(pool: &DbPool) -> bool {
    sqlx::query("SELECT 1").execute(pool).await.is_ok()
}

/// Current UTC time as RFC 3339 with millisecond precision, which sorts
/// lexically.
pub fn now() -> String {
    chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true)
}
