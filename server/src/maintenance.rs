//! Background jobs: removing expired tokens and taking database backups.

use std::{
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::Context;

use crate::{db::now, AppState};

/// Deletes expired sessions and email tokens, and forgets idle rate-limit
/// buckets. Returns how many rows were removed.
pub async fn cleanup(state: &AppState) -> anyhow::Result<u64> {
    let cutoff = now();
    let sessions = sqlx::query("DELETE FROM refresh_tokens WHERE expires_at < $1")
        .bind(&cutoff)
        .execute(&state.db)
        .await?
        .rows_affected();
    let tokens = sqlx::query("DELETE FROM user_tokens WHERE expires_at < $1")
        .bind(&cutoff)
        .execute(&state.db)
        .await?
        .rows_affected();
    state.rate_limiter.prune();
    Ok(sessions + tokens)
}

/// Writes a consistent copy of the SQLite database to `dir` with
/// `VACUUM INTO`, which is safe while the server is running, then keeps only
/// the newest `keep` backups. Returns the new file.
pub async fn backup(state: &AppState, dir: &Path, keep: usize) -> anyhow::Result<PathBuf> {
    tokio::fs::create_dir_all(dir).await.with_context(|| format!("creating {}", dir.display()))?;
    let stamp = chrono::Utc::now().format("%Y%m%dT%H%M%SZ");
    let path = dir.join(format!("crossword-{stamp}.db"));
    backup_to(state, &path).await?;
    prune_backups(dir, keep).await?;
    Ok(path)
}

/// Writes a copy of the database to `path`, which must not exist yet.
pub async fn backup_to(state: &AppState, path: &Path) -> anyhow::Result<()> {
    if state.config.database_url.contains(":memory:") {
        anyhow::bail!("an in-memory database can't be backed up");
    }
    let target = path.to_str().context("backup path is not valid UTF-8")?;
    sqlx::query("VACUUM INTO $1")
        .bind(target)
        .execute(&state.db)
        .await
        .with_context(|| format!("writing backup {target}"))?;
    Ok(())
}

async fn prune_backups(dir: &Path, keep: usize) -> anyhow::Result<()> {
    let mut backups = Vec::new();
    let mut entries = tokio::fs::read_dir(dir).await?;
    while let Some(entry) = entries.next_entry().await? {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with("crossword-") && name.ends_with(".db") {
            backups.push(entry.path());
        }
    }
    // Timestamps in the names sort chronologically.
    backups.sort();
    let excess = backups.len().saturating_sub(keep);
    for old in &backups[..excess] {
        tokio::fs::remove_file(old).await.with_context(|| format!("removing {}", old.display()))?;
    }
    Ok(())
}

/// Runs cleanup hourly and, when `BACKUP_DIR` is set, a backup every
/// `BACKUP_INTERVAL_HOURS` (the first one right after start).
pub fn spawn(state: AppState) {
    let cleanup_state = state.clone();
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(Duration::from_secs(3600));
        loop {
            tick.tick().await;
            match cleanup(&cleanup_state).await {
                Ok(0) => {}
                Ok(n) => tracing::info!(removed = n, "removed expired tokens"),
                Err(e) => tracing::error!(error = ?e, "token cleanup failed"),
            }
        }
    });
    if let Some(dir) = state.config.backup_dir.clone() {
        let (hours, keep) = (state.config.backup_interval_hours, state.config.backup_keep);
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(Duration::from_secs(hours * 3600));
            loop {
                tick.tick().await;
                match backup(&state, &dir, keep).await {
                    Ok(path) => tracing::info!(path = %path.display(), "database backup written"),
                    Err(e) => tracing::error!(error = ?e, "database backup failed"),
                }
            }
        });
    }
}
