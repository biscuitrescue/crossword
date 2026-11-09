//! Seed loader: `crossword-server seed [file]`.
//!
//! The file is a JSON array of puzzles in the import format plus an optional
//! `publishOffsetDays` (relative to today in the configured timezone), so a
//! fresh database always has a puzzle for today. Puzzles have stable ids, so
//! re-seeding updates them in place.

use anyhow::{bail, Context};
use chrono::Duration;
use serde::Deserialize;

use crate::{
    db::now,
    models::PuzzleInput,
    puzzle::{new_salt, validate, Grid},
    AppState,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SeedPuzzle {
    #[serde(flatten)]
    input: PuzzleInput,
    publish_offset_days: Option<i64>,
}

pub async fn run(state: &AppState, path: &str) -> anyhow::Result<usize> {
    let text = std::fs::read_to_string(path).with_context(|| format!("reading {path}"))?;
    let puzzles: Vec<SeedPuzzle> = serde_json::from_str(&text).with_context(|| format!("parsing {path}"))?;
    let today = state.config.today();

    for p in &puzzles {
        let report = validate(&p.input.grid, &p.input.clues);
        if !report.valid {
            bail!("seed puzzle '{}' is invalid: {:?}", p.input.title, report.errors);
        }
    }

    let mut tx = state.db.begin().await?;
    for p in &puzzles {
        let input = &p.input;
        let id = input.id.clone().context("seed puzzles need an id")?;
        let grid = Grid::parse(&input.grid).map_err(anyhow::Error::msg)?;
        let publish_date = match p.publish_offset_days {
            Some(offset) => Some(today + Duration::days(offset)),
            None => input.publish_date,
        };
        let ts = now();
        sqlx::query(
            "INSERT INTO puzzles (id, title, author, category, difficulty, width, height, grid, clues, salt,
                                  publish_date, status, created_by, created_at, updated_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NULL, $13, $13)
             ON CONFLICT (id) DO UPDATE SET
                title = excluded.title, author = excluded.author, category = excluded.category,
                difficulty = excluded.difficulty, width = excluded.width, height = excluded.height,
                grid = excluded.grid, clues = excluded.clues, publish_date = excluded.publish_date,
                status = excluded.status, updated_at = excluded.updated_at",
        )
        .bind(&id)
        .bind(&input.title)
        .bind(&input.author)
        .bind(&input.category)
        .bind(input.difficulty.as_str())
        .bind(grid.width as i64)
        .bind(grid.height as i64)
        .bind(serde_json::to_string(&grid.rows())?)
        .bind(serde_json::to_string(&input.clues)?)
        .bind(new_salt())
        .bind(publish_date.map(|d| d.to_string()))
        .bind(input.status.as_str())
        .bind(&ts)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(puzzles.len())
}

/// Seeds only when the puzzles table is empty (used by `SEED_ON_START`).
pub async fn run_if_empty(state: &AppState, path: &str) -> anyhow::Result<Option<usize>> {
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM puzzles").fetch_one(&state.db).await?;
    if count > 0 {
        return Ok(None);
    }
    run(state, path).await.map(Some)
}
