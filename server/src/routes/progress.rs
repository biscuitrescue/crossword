use axum::{
    extract::{Path, State},
    Json,
};
use chrono::{DateTime, NaiveDate};
use serde::{Deserialize, Serialize};
use serde_json::json;
use utoipa::ToSchema;

use crate::{
    auth::AuthUser,
    db::{now, DbPool},
    error::{AppError, AppResult},
    models::{Difficulty, ProgressOut, ProgressRow, Streak},
    puzzle::{Grid, BLOCK},
    routes::puzzles::{fetch_puzzle, is_live},
    AppState,
};

const PROGRESS_COLUMNS: &str =
    "user_id, puzzle_id, state, time_seconds, hints_used, completed, completed_at, updated_at";

#[derive(Deserialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct ProgressInput {
    /// Client state. The server reads `letters` (row-major array of
    /// single-letter strings, "" for empty) to verify completion.
    #[schema(value_type = Object)]
    pub state: serde_json::Value,
    pub time_seconds: i64,
    #[serde(default)]
    pub hints_used: i64,
    #[serde(default)]
    pub completed: bool,
    /// Client-side modification time (RFC 3339). Older writes than the
    /// stored copy are ignored (last write wins).
    pub updated_at: String,
}

#[derive(Serialize, ToSchema)]
pub struct ProgressSaved {
    pub progress: ProgressOut,
    pub streak: Streak,
    /// False when the stored copy was newer and the write was ignored.
    pub applied: bool,
}

#[utoipa::path(get, path = "/v1/progress", tag = "progress", security(("bearer" = [])),
    responses((status = 200, body = Vec<ProgressOut>)))]
pub async fn list(State(state): State<AppState>, user: AuthUser) -> AppResult<Json<Vec<ProgressOut>>> {
    let rows: Vec<ProgressRow> = sqlx::query_as(&format!(
        "SELECT {PROGRESS_COLUMNS} FROM progress WHERE user_id = $1 ORDER BY updated_at DESC"
    ))
    .bind(&user.id)
    .fetch_all(&state.db)
    .await?;
    let out = rows.into_iter().map(ProgressOut::try_from).collect::<Result<_, _>>()?;
    Ok(Json(out))
}

#[utoipa::path(get, path = "/v1/progress/{puzzle_id}", tag = "progress", security(("bearer" = [])),
    params(("puzzle_id" = String, Path)), responses((status = 200, body = ProgressOut), (status = 404)))]
pub async fn get_one(
    State(state): State<AppState>,
    user: AuthUser,
    Path(puzzle_id): Path<String>,
) -> AppResult<Json<ProgressOut>> {
    let row = fetch_progress(&state.db, &user.id, &puzzle_id)
        .await?
        .ok_or(AppError::NotFound("progress"))?;
    Ok(Json(row.try_into()?))
}

async fn fetch_progress(db: &DbPool, user_id: &str, puzzle_id: &str) -> AppResult<Option<ProgressRow>> {
    Ok(sqlx::query_as(&format!(
        "SELECT {PROGRESS_COLUMNS} FROM progress WHERE user_id = $1 AND puzzle_id = $2"
    ))
    .bind(user_id)
    .bind(puzzle_id)
    .fetch_optional(db)
    .await?)
}

/// Saves progress. Completion is verified against the answers and is sticky:
/// once solved, a puzzle stays solved and the first solve time is kept.
#[utoipa::path(put, path = "/v1/progress/{puzzle_id}", tag = "progress", security(("bearer" = [])),
    params(("puzzle_id" = String, Path)), request_body = ProgressInput,
    responses((status = 200, body = ProgressSaved), (status = 422, description = "Claimed completion is incorrect")))]
pub async fn upsert(
    State(state): State<AppState>,
    user: AuthUser,
    Path(puzzle_id): Path<String>,
    Json(input): Json<ProgressInput>,
) -> AppResult<Json<ProgressSaved>> {
    let puzzle = fetch_puzzle(&state.db, &puzzle_id).await?;
    if !user.is_admin() && !is_live(&puzzle, &state.config.today().to_string()) {
        return Err(AppError::NotFound("puzzle"));
    }
    DateTime::parse_from_rfc3339(&input.updated_at)
        .map_err(|_| AppError::BadRequest("updatedAt must be an RFC 3339 timestamp".into()))?;
    if input.time_seconds < 0 || input.hints_used < 0 {
        return Err(AppError::BadRequest("timeSeconds and hintsUsed must be non-negative".into()));
    }
    if input.completed && !solution_matches(&puzzle.grid()?, &input.state) {
        return Err(AppError::Validation(json!({ "code": "incorrect_solution" })));
    }

    let existing = fetch_progress(&state.db, &user.id, &puzzle_id).await?;
    let newly_completed = input.completed && !existing.as_ref().is_some_and(|e| e.completed);
    let stale = existing.as_ref().is_some_and(|e| e.updated_at.as_str() > input.updated_at.as_str());

    let applied = newly_completed || !stale;
    if applied {
        let (time_seconds, hints_used, completed_at) = match &existing {
            // Keep the original solve record once completed.
            Some(e) if e.completed => (e.time_seconds, e.hints_used, e.completed_at.clone()),
            _ => (input.time_seconds, input.hints_used, newly_completed.then(now)),
        };
        sqlx::query(
            "INSERT INTO progress (user_id, puzzle_id, state, time_seconds, hints_used, completed, completed_at, updated_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
             ON CONFLICT (user_id, puzzle_id) DO UPDATE SET
                state = excluded.state, time_seconds = excluded.time_seconds, hints_used = excluded.hints_used,
                completed = excluded.completed, completed_at = excluded.completed_at, updated_at = excluded.updated_at",
        )
        .bind(&user.id)
        .bind(&puzzle_id)
        .bind(serde_json::to_string(&input.state)?)
        .bind(time_seconds)
        .bind(hints_used)
        .bind(input.completed || existing.as_ref().is_some_and(|e| e.completed))
        .bind(completed_at)
        .bind(&input.updated_at)
        .execute(&state.db)
        .await?;
    }

    let streak = if newly_completed {
        record_solve(&state.db, &user.id, state.config.today()).await?
    } else {
        load_streak(&state.db, &user.id, state.config.today()).await?
    };
    let progress = fetch_progress(&state.db, &user.id, &puzzle_id)
        .await?
        .ok_or_else(|| anyhow::anyhow!("progress row vanished"))?;
    Ok(Json(ProgressSaved { progress: progress.try_into()?, streak, applied }))
}

/// True when `state.letters` fills every open cell with the right answer.
fn solution_matches(grid: &Grid, state: &serde_json::Value) -> bool {
    let Some(letters) = state.get("letters").and_then(|l| l.as_array()) else {
        return false;
    };
    letters.len() == grid.cells.len()
        && grid.cells.iter().zip(letters).all(|(&answer, entry)| {
            answer == BLOCK || entry.as_str().is_some_and(|s| s.eq_ignore_ascii_case(&answer.to_string()))
        })
}

/// Counts a solve on `today`: same day keeps the streak, the day after
/// extends it, any gap restarts it at 1.
async fn record_solve(db: &DbPool, user_id: &str, today: NaiveDate) -> AppResult<Streak> {
    let current = sqlx::query_as::<_, Streak>(
        "SELECT current_streak, longest_streak, last_solved_date FROM streaks WHERE user_id = $1",
    )
    .bind(user_id)
    .fetch_optional(db)
    .await?
    .unwrap_or_default();
    let last = current.last_solved_date.as_deref().and_then(|d| d.parse::<NaiveDate>().ok());
    let next = match last {
        Some(d) if d == today => current.current_streak.max(1),
        Some(d) if d.succ_opt() == Some(today) => current.current_streak + 1,
        _ => 1,
    };
    let streak = Streak {
        current_streak: next,
        longest_streak: current.longest_streak.max(next),
        last_solved_date: Some(today.to_string()),
    };
    sqlx::query(
        "INSERT INTO streaks (user_id, current_streak, longest_streak, last_solved_date) VALUES ($1, $2, $3, $4)
         ON CONFLICT (user_id) DO UPDATE SET current_streak = excluded.current_streak,
            longest_streak = excluded.longest_streak, last_solved_date = excluded.last_solved_date",
    )
    .bind(user_id)
    .bind(streak.current_streak)
    .bind(streak.longest_streak)
    .bind(&streak.last_solved_date)
    .execute(db)
    .await?;
    Ok(streak)
}

/// Stored streak, with the current run reported as 0 once a day is missed.
async fn load_streak(db: &DbPool, user_id: &str, today: NaiveDate) -> AppResult<Streak> {
    let mut streak = sqlx::query_as::<_, Streak>(
        "SELECT current_streak, longest_streak, last_solved_date FROM streaks WHERE user_id = $1",
    )
    .bind(user_id)
    .fetch_optional(db)
    .await?
    .unwrap_or_default();
    let alive = streak
        .last_solved_date
        .as_deref()
        .and_then(|d| d.parse::<NaiveDate>().ok())
        .is_some_and(|d| d == today || d.succ_opt() == Some(today));
    if !alive {
        streak.current_streak = 0;
    }
    Ok(streak)
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct DifficultyStats {
    pub difficulty: Difficulty,
    pub solved: i64,
    /// Live puzzles of this difficulty.
    pub available: i64,
    pub average_time_seconds: Option<f64>,
    pub best_time_seconds: Option<i64>,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct CategoryStats {
    pub category: String,
    pub solved: i64,
    pub available: i64,
}

#[derive(Serialize, ToSchema, sqlx::FromRow)]
#[serde(rename_all = "camelCase")]
pub struct RecentSolve {
    pub puzzle_id: String,
    pub title: String,
    pub category: String,
    pub difficulty: String,
    pub time_seconds: i64,
    pub hints_used: i64,
    pub completed_at: Option<String>,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct StatsOut {
    pub puzzles_started: i64,
    pub puzzles_solved: i64,
    pub average_time_seconds: Option<f64>,
    pub best_time_seconds: Option<i64>,
    pub total_hints_used: i64,
    pub current_streak: i64,
    pub longest_streak: i64,
    pub by_difficulty: Vec<DifficultyStats>,
    pub by_category: Vec<CategoryStats>,
    pub recent_solves: Vec<RecentSolve>,
}

/// (difficulty, solved, available, average time, best time)
type DifficultyRow = (String, i64, i64, Option<f64>, Option<i64>);

#[utoipa::path(get, path = "/v1/stats", tag = "progress", security(("bearer" = [])),
    responses((status = 200, body = StatsOut)))]
pub async fn stats(State(state): State<AppState>, user: AuthUser) -> AppResult<Json<StatsOut>> {
    let db = &state.db;
    let today = state.config.today();
    let today_str = today.to_string();
    let live = "p.status IN ('published', 'scheduled') AND (p.publish_date IS NULL OR p.publish_date <= $2)";

    let (started, solved, avg, best, hints): (i64, i64, Option<f64>, Option<i64>, i64) = sqlx::query_as(
        "SELECT COUNT(*),
                COALESCE(SUM(CASE WHEN completed THEN 1 ELSE 0 END), 0),
                AVG(CASE WHEN completed THEN time_seconds END),
                MIN(CASE WHEN completed THEN time_seconds END),
                COALESCE(SUM(hints_used), 0)
         FROM progress WHERE user_id = $1",
    )
    .bind(&user.id)
    .fetch_one(db)
    .await?;

    let diff_rows: Vec<DifficultyRow> = sqlx::query_as(&format!(
        "SELECT p.difficulty,
                COALESCE(SUM(CASE WHEN g.completed THEN 1 ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN {live} THEN 1 ELSE 0 END), 0),
                AVG(CASE WHEN g.completed THEN g.time_seconds END),
                MIN(CASE WHEN g.completed THEN g.time_seconds END)
         FROM puzzles p LEFT JOIN progress g ON g.puzzle_id = p.id AND g.user_id = $1
         GROUP BY p.difficulty"
    ))
    .bind(&user.id)
    .bind(&today_str)
    .fetch_all(db)
    .await?;
    let by_difficulty = Difficulty::ALL
        .iter()
        .map(|&d| {
            let row = diff_rows.iter().find(|r| r.0 == d.as_str());
            DifficultyStats {
                difficulty: d,
                solved: row.map_or(0, |r| r.1),
                available: row.map_or(0, |r| r.2),
                average_time_seconds: row.and_then(|r| r.3),
                best_time_seconds: row.and_then(|r| r.4),
            }
        })
        .collect();

    let cat_rows: Vec<(String, i64, i64)> = sqlx::query_as(&format!(
        "SELECT c.slug,
                COALESCE(SUM(CASE WHEN g.completed THEN 1 ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN p.id IS NOT NULL AND {live} THEN 1 ELSE 0 END), 0)
         FROM categories c
         LEFT JOIN puzzles p ON p.category = c.slug
         LEFT JOIN progress g ON g.puzzle_id = p.id AND g.user_id = $1
         GROUP BY c.slug, c.sort_order ORDER BY c.sort_order"
    ))
    .bind(&user.id)
    .bind(&today_str)
    .fetch_all(db)
    .await?;
    let by_category = cat_rows
        .into_iter()
        .map(|(category, solved, available)| CategoryStats { category, solved, available })
        .collect();

    let recent_solves: Vec<RecentSolve> = sqlx::query_as(
        "SELECT g.puzzle_id, p.title, p.category, p.difficulty, g.time_seconds, g.hints_used, g.completed_at
         FROM progress g JOIN puzzles p ON p.id = g.puzzle_id
         WHERE g.user_id = $1 AND g.completed
         ORDER BY g.completed_at DESC LIMIT 20",
    )
    .bind(&user.id)
    .fetch_all(db)
    .await?;

    let streak = load_streak(db, &user.id, today).await?;
    Ok(Json(StatsOut {
        puzzles_started: started,
        puzzles_solved: solved,
        average_time_seconds: avg,
        best_time_seconds: best,
        total_hints_used: hints,
        current_streak: streak.current_streak,
        longest_streak: streak.longest_streak,
        by_difficulty,
        by_category,
        recent_solves,
    }))
}
