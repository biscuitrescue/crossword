use axum::{
    extract::{Path, Query, State},
    Json,
};
use serde::{Deserialize, Serialize};
use sqlx::QueryBuilder;
use utoipa::{IntoParams, ToSchema};

use crate::{
    auth::MaybeUser,
    db::{Db, DbPool},
    error::{AppError, AppResult},
    models::{Category, Difficulty, PublicPuzzle, PuzzleRow, PuzzleSummary},
    puzzle::BLOCK,
    AppState,
};

pub const PUZZLE_COLUMNS: &str = "id, title, author, category, difficulty, width, height, grid, clues, salt, \
     publish_date, status, created_by, created_at, updated_at";

/// Appends the "visible to players" condition: published or scheduled, and
/// the publish date (if any) has arrived in the configured timezone.
pub fn push_live_filter(qb: &mut QueryBuilder<'_, Db>, today: String) {
    qb.push(" status IN ('published', 'scheduled') AND (publish_date IS NULL OR publish_date <= ");
    qb.push_bind(today);
    qb.push(")");
}

pub async fn fetch_puzzle(db: &DbPool, id: &str) -> AppResult<PuzzleRow> {
    sqlx::query_as(&format!("SELECT {PUZZLE_COLUMNS} FROM puzzles WHERE id = $1"))
        .bind(id)
        .fetch_optional(db)
        .await?
        .ok_or(AppError::NotFound("puzzle"))
}

/// Loads a puzzle the caller may play: live puzzles for everyone, any puzzle
/// for admins (so they can preview drafts).
async fn fetch_playable(state: &AppState, id: &str, user: &MaybeUser) -> AppResult<PuzzleRow> {
    let row = fetch_puzzle(&state.db, id).await?;
    let is_admin = user.0.as_ref().is_some_and(|u| u.is_admin());
    if is_admin || is_live(&row, &state.config.today().to_string()) {
        Ok(row)
    } else {
        Err(AppError::NotFound("puzzle"))
    }
}

pub fn is_live(row: &PuzzleRow, today: &str) -> bool {
    matches!(row.status.as_str(), "published" | "scheduled")
        && row.publish_date.as_deref().is_none_or(|d| d <= today)
}

#[utoipa::path(get, path = "/v1/categories", tag = "puzzles",
    responses((status = 200, body = Vec<Category>)))]
pub async fn categories(State(state): State<AppState>) -> AppResult<Json<Vec<Category>>> {
    let mut qb = QueryBuilder::<Db>::new(
        "SELECT c.slug, c.name, c.description, c.default_size, c.sort_order, \
         (SELECT COUNT(*) FROM puzzles p WHERE p.category = c.slug AND",
    );
    push_live_filter(&mut qb, state.config.today().to_string());
    qb.push(") AS puzzle_count FROM categories c ORDER BY c.sort_order");
    Ok(Json(qb.build_query_as().fetch_all(&state.db).await?))
}

#[derive(Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct ListQuery {
    pub category: Option<String>,
    pub difficulty: Option<Difficulty>,
    /// 1-based page number.
    pub page: Option<i64>,
    /// Page size, max 200.
    pub limit: Option<i64>,
}

#[derive(Serialize, ToSchema)]
pub struct PuzzleList {
    pub items: Vec<PuzzleSummary>,
    pub total: i64,
    pub page: i64,
    pub limit: i64,
}

#[utoipa::path(get, path = "/v1/puzzles", tag = "puzzles", params(ListQuery),
    responses((status = 200, body = PuzzleList)))]
pub async fn list(State(state): State<AppState>, Query(q): Query<ListQuery>) -> AppResult<Json<PuzzleList>> {
    let page = q.page.unwrap_or(1).max(1);
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let today = state.config.today().to_string();

    let filters = |qb: &mut QueryBuilder<'_, Db>| {
        qb.push(" WHERE");
        push_live_filter(qb, today.clone());
        if let Some(c) = &q.category {
            qb.push(" AND category = ").push_bind(c.clone());
        }
        if let Some(d) = q.difficulty {
            qb.push(" AND difficulty = ").push_bind(d.as_str());
        }
    };

    let mut count = QueryBuilder::<Db>::new("SELECT COUNT(*) FROM puzzles");
    filters(&mut count);
    let total: i64 = count.build_query_scalar().fetch_one(&state.db).await?;

    let mut qb = QueryBuilder::<Db>::new(format!("SELECT {PUZZLE_COLUMNS} FROM puzzles"));
    filters(&mut qb);
    qb.push(" ORDER BY publish_date DESC, created_at DESC LIMIT ")
        .push_bind(limit)
        .push(" OFFSET ")
        .push_bind((page - 1) * limit);
    let rows: Vec<PuzzleRow> = qb.build_query_as().fetch_all(&state.db).await?;
    Ok(Json(PuzzleList { items: rows.iter().map(PuzzleRow::summary).collect(), total, page, limit }))
}

/// Today's puzzle: a live puzzle dated today (preferring the Daily category),
/// falling back to the most recent live dated puzzle.
#[utoipa::path(get, path = "/v1/puzzles/today", tag = "puzzles",
    responses((status = 200, body = PublicPuzzle), (status = 404, description = "Nothing published yet")))]
pub async fn today(State(state): State<AppState>) -> AppResult<Json<PublicPuzzle>> {
    let today = state.config.today().to_string();
    let mut qb = QueryBuilder::<Db>::new(format!("SELECT {PUZZLE_COLUMNS} FROM puzzles WHERE"));
    push_live_filter(&mut qb, today);
    qb.push(
        " AND publish_date IS NOT NULL \
         ORDER BY publish_date DESC, CASE WHEN category = 'daily' THEN 0 ELSE 1 END, created_at LIMIT 1",
    );
    let row: PuzzleRow = qb
        .build_query_as()
        .fetch_optional(&state.db)
        .await?
        .ok_or(AppError::NotFound("puzzle"))?;
    Ok(Json(row.to_public()?))
}

#[utoipa::path(get, path = "/v1/puzzles/{id}", tag = "puzzles", params(("id" = String, Path)),
    responses((status = 200, body = PublicPuzzle), (status = 404, description = "Not found or not yet live")))]
pub async fn get_one(State(state): State<AppState>, user: MaybeUser, Path(id): Path<String>) -> AppResult<Json<PublicPuzzle>> {
    let row = fetch_playable(&state, &id, &user).await?;
    Ok(Json(row.to_public()?))
}

#[derive(Deserialize, ToSchema)]
pub struct CheckRequest {
    pub entries: Vec<CheckEntry>,
}

#[derive(Deserialize, ToSchema)]
pub struct CheckEntry {
    pub index: usize,
    pub letter: String,
}

#[derive(Serialize, ToSchema)]
pub struct CheckResponse {
    pub results: Vec<CheckResult>,
}

#[derive(Serialize, ToSchema)]
pub struct CheckResult {
    pub index: usize,
    pub correct: bool,
}

/// Server-side check of entered letters (clients can also check offline
/// against the cell hashes).
#[utoipa::path(post, path = "/v1/puzzles/{id}/check", tag = "puzzles", params(("id" = String, Path)),
    request_body = CheckRequest, responses((status = 200, body = CheckResponse)))]
pub async fn check(
    State(state): State<AppState>,
    user: MaybeUser,
    Path(id): Path<String>,
    Json(req): Json<CheckRequest>,
) -> AppResult<Json<CheckResponse>> {
    let grid = fetch_playable(&state, &id, &user).await?.grid()?;
    let mut results = Vec::with_capacity(req.entries.len());
    for entry in req.entries {
        let answer = answer_at(&grid.cells, entry.index)?;
        let correct = entry.letter.trim().eq_ignore_ascii_case(&answer.to_string());
        results.push(CheckResult { index: entry.index, correct });
    }
    Ok(Json(CheckResponse { results }))
}

#[derive(Deserialize, ToSchema)]
pub struct RevealRequest {
    /// Row-major cell indices to reveal.
    pub cells: Vec<usize>,
}

#[derive(Serialize, ToSchema)]
pub struct RevealResponse {
    pub cells: Vec<RevealedCell>,
}

#[derive(Serialize, ToSchema)]
pub struct RevealedCell {
    pub index: usize,
    pub letter: String,
}

#[utoipa::path(post, path = "/v1/puzzles/{id}/reveal", tag = "puzzles", params(("id" = String, Path)),
    request_body = RevealRequest, responses((status = 200, body = RevealResponse)))]
pub async fn reveal(
    State(state): State<AppState>,
    user: MaybeUser,
    Path(id): Path<String>,
    Json(req): Json<RevealRequest>,
) -> AppResult<Json<RevealResponse>> {
    let grid = fetch_playable(&state, &id, &user).await?.grid()?;
    let cells = req
        .cells
        .into_iter()
        .map(|index| Ok(RevealedCell { index, letter: answer_at(&grid.cells, index)?.to_string() }))
        .collect::<AppResult<_>>()?;
    Ok(Json(RevealResponse { cells }))
}

fn answer_at(cells: &[char], index: usize) -> AppResult<char> {
    match cells.get(index) {
        Some(&c) if c != BLOCK => Ok(c),
        _ => Err(AppError::BadRequest(format!("cell {index} is not an open cell"))),
    }
}
