use std::collections::HashSet;

use axum::{
    extract::{Path, Query, State},
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use chrono::{Duration, NaiveDate};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sqlx::QueryBuilder;
use utoipa::{IntoParams, ToSchema};
use uuid::Uuid;

use crate::{
    auth::AdminUser,
    crosswordlabs,
    db::{now, Db, DbPool},
    error::{AppError, AppResult},
    models::{AdminPuzzle, Difficulty, PuzzleInput, PuzzleRow, PuzzleSummary, Status},
    puzzle::{new_salt, validate, ClueSet, Grid, ValidationReport},
    routes::puzzles::{fetch_puzzle, push_live_filter, PUZZLE_COLUMNS},
    AppState,
};

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/puzzles", get(list).post(create))
        .route("/puzzles/import", post(import))
        .route("/puzzles/import/crosswordlabs", post(import_crosswordlabs))
        .route("/puzzles/export", get(export))
        .route("/puzzles/validate", post(validate_puzzle))
        .route("/puzzles/{id}", get(get_one).put(update).delete(delete))
        .route("/puzzles/{id}/duplicate", post(duplicate))
        .route("/analytics", get(analytics))
        .route("/words", get(words))
}

#[derive(Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct AdminListQuery {
    pub status: Option<Status>,
    pub category: Option<String>,
    pub difficulty: Option<Difficulty>,
    /// Publish date range start (inclusive), YYYY-MM-DD.
    pub from: Option<NaiveDate>,
    /// Publish date range end (inclusive), YYYY-MM-DD.
    pub to: Option<NaiveDate>,
    /// Case-insensitive title search.
    pub q: Option<String>,
}

fn push_admin_filters(qb: &mut QueryBuilder<'_, Db>, q: &AdminListQuery) {
    qb.push(" WHERE 1 = 1");
    if let Some(s) = q.status {
        qb.push(" AND p.status = ").push_bind(s.as_str());
    }
    if let Some(c) = &q.category {
        qb.push(" AND p.category = ").push_bind(c.clone());
    }
    if let Some(d) = q.difficulty {
        qb.push(" AND p.difficulty = ").push_bind(d.as_str());
    }
    if let Some(f) = q.from {
        qb.push(" AND p.publish_date >= ").push_bind(f.to_string());
    }
    if let Some(t) = q.to {
        qb.push(" AND p.publish_date <= ").push_bind(t.to_string());
    }
    if let Some(text) = q.q.as_deref().map(str::trim).filter(|t| !t.is_empty()) {
        qb.push(" AND LOWER(p.title) LIKE ").push_bind(format!("%{}%", text.to_lowercase()));
    }
}

#[derive(sqlx::FromRow)]
struct RowWithPlays {
    #[sqlx(flatten)]
    row: PuzzleRow,
    plays: i64,
}

async fn query_admin(db: &DbPool, q: &AdminListQuery) -> AppResult<Vec<RowWithPlays>> {
    let cols: String = PUZZLE_COLUMNS.split(", ").map(|c| format!("p.{}", c.trim())).collect::<Vec<_>>().join(", ");
    let mut qb = QueryBuilder::<Db>::new(format!(
        "SELECT {cols}, (SELECT COUNT(*) FROM progress g WHERE g.puzzle_id = p.id) AS plays FROM puzzles p"
    ));
    push_admin_filters(&mut qb, q);
    qb.push(" ORDER BY p.publish_date IS NULL, p.publish_date DESC, p.updated_at DESC");
    Ok(qb.build_query_as().fetch_all(db).await?)
}

#[utoipa::path(get, path = "/v1/admin/puzzles", tag = "admin", security(("bearer" = [])), params(AdminListQuery),
    responses((status = 200, body = Vec<AdminPuzzle>), (status = 403)))]
pub async fn list(
    State(state): State<AppState>,
    _admin: AdminUser,
    Query(q): Query<AdminListQuery>,
) -> AppResult<Json<Vec<AdminPuzzle>>> {
    let rows = query_admin(&state.db, &q).await?;
    let out = rows.iter().map(|r| r.row.to_admin(r.plays)).collect::<anyhow::Result<_>>()?;
    Ok(Json(out))
}

async fn load_admin(db: &DbPool, id: &str) -> AppResult<AdminPuzzle> {
    let row = fetch_puzzle(db, id).await?;
    let plays: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM progress WHERE puzzle_id = $1")
        .bind(id)
        .fetch_one(db)
        .await?;
    Ok(row.to_admin(plays)?)
}

#[utoipa::path(get, path = "/v1/admin/puzzles/{id}", tag = "admin", security(("bearer" = [])),
    params(("id" = String, Path)), responses((status = 200, body = AdminPuzzle)))]
pub async fn get_one(State(state): State<AppState>, _admin: AdminUser, Path(id): Path<String>) -> AppResult<Json<AdminPuzzle>> {
    Ok(Json(load_admin(&state.db, &id).await?))
}

/// A checked puzzle ready to be written.
struct Prepared {
    input: PuzzleInput,
    grid: Grid,
}

/// Validates metadata and, for scheduled/published puzzles, the full grid.
/// Drafts only need a well-formed grid.
async fn prepare(db: &DbPool, mut input: PuzzleInput) -> Result<Prepared, serde_json::Value> {
    input.title = input.title.trim().to_string();
    input.author = input.author.trim().to_string();
    if input.title.is_empty() {
        return Err(json!({ "message": "title is required" }));
    }
    let category_exists: Option<(String,)> = sqlx::query_as("SELECT slug FROM categories WHERE slug = $1")
        .bind(&input.category)
        .fetch_optional(db)
        .await
        .map_err(|e| json!({ "message": e.to_string() }))?;
    if category_exists.is_none() {
        return Err(json!({ "message": format!("unknown category '{}'", input.category) }));
    }
    let grid = Grid::parse(&input.grid).map_err(|m| json!({ "message": m }))?;
    input.grid = grid.rows();
    if input.status == Status::Scheduled && input.publish_date.is_none() {
        return Err(json!({ "message": "scheduled puzzles need a publish date" }));
    }
    if input.status != Status::Draft {
        let report = validate(&input.grid, &input.clues);
        if !report.valid {
            return Err(json!({
                "message": format!("a {} puzzle must pass validation", input.status),
                "report": report,
            }));
        }
    }
    Ok(Prepared { input, grid })
}

async fn insert<'c, E>(db: E, id: &str, p: &Prepared, created_by: Option<&str>) -> AppResult<()>
where
    E: sqlx::Executor<'c, Database = Db>,
{
    let ts = now();
    sqlx::query(
        "INSERT INTO puzzles (id, title, author, category, difficulty, width, height, grid, clues, salt,
                              publish_date, status, created_by, created_at, updated_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15)",
    )
    .bind(id)
    .bind(&p.input.title)
    .bind(&p.input.author)
    .bind(&p.input.category)
    .bind(p.input.difficulty.as_str())
    .bind(p.grid.width as i64)
    .bind(p.grid.height as i64)
    .bind(serde_json::to_string(&p.input.grid)?)
    .bind(serde_json::to_string(&p.input.clues)?)
    .bind(new_salt())
    .bind(p.input.publish_date.map(|d| d.to_string()))
    .bind(p.input.status.as_str())
    .bind(created_by)
    .bind(&ts)
    .bind(&ts)
    .execute(db)
    .await?;
    Ok(())
}

/// Updates in place. The answer salt is rotated whenever the grid changes so
/// stale hashes cached by clients can't match the new answers.
async fn write_update<'c, E>(db: E, id: &str, p: &Prepared, grid_changed: bool) -> AppResult<bool>
where
    E: sqlx::Executor<'c, Database = Db>,
{
    let mut qb = QueryBuilder::<Db>::new("UPDATE puzzles SET title = ");
    qb.push_bind(p.input.title.clone())
        .push(", author = ")
        .push_bind(p.input.author.clone())
        .push(", category = ")
        .push_bind(p.input.category.clone())
        .push(", difficulty = ")
        .push_bind(p.input.difficulty.as_str())
        .push(", width = ")
        .push_bind(p.grid.width as i64)
        .push(", height = ")
        .push_bind(p.grid.height as i64)
        .push(", grid = ")
        .push_bind(serde_json::to_string(&p.input.grid)?)
        .push(", clues = ")
        .push_bind(serde_json::to_string(&p.input.clues)?)
        .push(", publish_date = ")
        .push_bind(p.input.publish_date.map(|d| d.to_string()))
        .push(", status = ")
        .push_bind(p.input.status.as_str())
        .push(", updated_at = ")
        .push_bind(now());
    if grid_changed {
        qb.push(", salt = ").push_bind(new_salt());
    }
    qb.push(" WHERE id = ").push_bind(id.to_string());
    let result = qb.build().execute(db).await?;
    Ok(result.rows_affected() > 0)
}

#[utoipa::path(post, path = "/v1/admin/puzzles", tag = "admin", security(("bearer" = [])), request_body = PuzzleInput,
    responses((status = 201, body = AdminPuzzle), (status = 422, description = "Validation failed")))]
pub async fn create(
    State(state): State<AppState>,
    AdminUser(admin): AdminUser,
    Json(input): Json<PuzzleInput>,
) -> AppResult<(StatusCode, Json<AdminPuzzle>)> {
    let prepared = prepare(&state.db, input).await.map_err(AppError::Validation)?;
    let id = Uuid::new_v4().to_string();
    insert(&state.db, &id, &prepared, Some(&admin.id)).await?;
    Ok((StatusCode::CREATED, Json(load_admin(&state.db, &id).await?)))
}

#[utoipa::path(put, path = "/v1/admin/puzzles/{id}", tag = "admin", security(("bearer" = [])),
    params(("id" = String, Path)), request_body = PuzzleInput,
    responses((status = 200, body = AdminPuzzle), (status = 422, description = "Validation failed")))]
pub async fn update(
    State(state): State<AppState>,
    _admin: AdminUser,
    Path(id): Path<String>,
    Json(input): Json<PuzzleInput>,
) -> AppResult<Json<AdminPuzzle>> {
    let existing = fetch_puzzle(&state.db, &id).await?;
    let prepared = prepare(&state.db, input).await.map_err(AppError::Validation)?;
    let grid_changed = existing.grid()? != prepared.grid;
    write_update(&state.db, &id, &prepared, grid_changed).await?;
    Ok(Json(load_admin(&state.db, &id).await?))
}

#[utoipa::path(delete, path = "/v1/admin/puzzles/{id}", tag = "admin", security(("bearer" = [])),
    params(("id" = String, Path)), responses((status = 204), (status = 404)))]
pub async fn delete(State(state): State<AppState>, _admin: AdminUser, Path(id): Path<String>) -> AppResult<StatusCode> {
    let result = sqlx::query("DELETE FROM puzzles WHERE id = $1").bind(&id).execute(&state.db).await?;
    if result.rows_affected() == 0 {
        return Err(AppError::NotFound("puzzle"));
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Copies a puzzle as an undated draft titled "… (copy)".
#[utoipa::path(post, path = "/v1/admin/puzzles/{id}/duplicate", tag = "admin", security(("bearer" = [])),
    params(("id" = String, Path)), responses((status = 201, body = AdminPuzzle)))]
pub async fn duplicate(
    State(state): State<AppState>,
    AdminUser(admin): AdminUser,
    Path(id): Path<String>,
) -> AppResult<(StatusCode, Json<AdminPuzzle>)> {
    let source = fetch_puzzle(&state.db, &id).await?;
    let grid = source.grid()?;
    let input = PuzzleInput {
        id: None,
        title: format!("{} (copy)", source.title),
        author: source.author.clone(),
        category: source.category.clone(),
        difficulty: source.difficulty.parse().unwrap_or(Difficulty::Easy),
        grid: grid.rows(),
        clues: source.clue_set()?,
        publish_date: None,
        status: Status::Draft,
    };
    let new_id = Uuid::new_v4().to_string();
    insert(&state.db, &new_id, &Prepared { input, grid }, Some(&admin.id)).await?;
    Ok((StatusCode::CREATED, Json(load_admin(&state.db, &new_id).await?)))
}

#[derive(Deserialize, ToSchema)]
#[serde(untagged)]
pub enum ImportBody {
    List(Vec<PuzzleInput>),
    Wrapped { puzzles: Vec<PuzzleInput> },
}

#[derive(Serialize, ToSchema)]
pub struct ImportResult {
    pub created: usize,
    pub updated: usize,
    pub ids: Vec<String>,
}

/// Bulk import. All puzzles are validated first; nothing is written unless
/// every one passes. Puzzles whose `id` already exists are updated.
#[utoipa::path(post, path = "/v1/admin/puzzles/import", tag = "admin", security(("bearer" = [])),
    request_body = ImportBody,
    responses((status = 200, body = ImportResult), (status = 422, description = "Per-puzzle errors in details")))]
pub async fn import(
    State(state): State<AppState>,
    AdminUser(admin): AdminUser,
    Json(body): Json<ImportBody>,
) -> AppResult<Json<ImportResult>> {
    let inputs = match body {
        ImportBody::List(l) | ImportBody::Wrapped { puzzles: l } => l,
    };
    if inputs.is_empty() {
        return Err(AppError::BadRequest("no puzzles to import".into()));
    }
    let mut prepared = Vec::new();
    let mut errors = Vec::new();
    let mut ids_seen = HashSet::new();
    for (index, input) in inputs.into_iter().enumerate() {
        let title = input.title.clone();
        if let Some(id) = &input.id {
            if !ids_seen.insert(id.clone()) {
                errors.push(json!({ "index": index, "title": title, "error": { "message": "duplicate id in file" } }));
                continue;
            }
        }
        match prepare(&state.db, input).await {
            Ok(p) => prepared.push(p),
            Err(e) => errors.push(json!({ "index": index, "title": title, "error": e })),
        }
    }
    if !errors.is_empty() {
        return Err(AppError::Validation(json!({ "errors": errors })));
    }

    let mut tx = state.db.begin().await?;
    let (mut created, mut updated, mut ids) = (0, 0, Vec::new());
    for p in &prepared {
        let existing = match &p.input.id {
            Some(id) => sqlx::query_as::<_, PuzzleRow>(&format!("SELECT {PUZZLE_COLUMNS} FROM puzzles WHERE id = $1"))
                .bind(id)
                .fetch_optional(&mut *tx)
                .await?,
            None => None,
        };
        match existing {
            Some(row) => {
                let grid_changed = row.grid()? != p.grid;
                write_update(&mut *tx, &row.id, p, grid_changed).await?;
                updated += 1;
                ids.push(row.id);
            }
            None => {
                let id = p.input.id.clone().unwrap_or_else(|| Uuid::new_v4().to_string());
                insert(&mut *tx, &id, p, Some(&admin.id)).await?;
                created += 1;
                ids.push(id);
            }
        }
    }
    tx.commit().await?;
    Ok(Json(ImportResult { created, updated, ids }))
}

#[derive(Deserialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct CrosswordLabsImport {
    /// Link to the puzzle, e.g. `https://crosswordlabs.com/view/the-planets`.
    pub url: String,
    #[serde(default = "default_category")]
    pub category: String,
    #[serde(default = "default_difficulty")]
    pub difficulty: Difficulty,
}

fn default_category() -> String {
    "daily".into()
}

fn default_difficulty() -> Difficulty {
    Difficulty::Easy
}

/// Fetches a public Crossword Labs puzzle and saves it as a new draft.
/// Only crosswordlabs.com links are accepted.
#[utoipa::path(post, path = "/v1/admin/puzzles/import/crosswordlabs", tag = "admin", security(("bearer" = [])),
    request_body = CrosswordLabsImport,
    responses((status = 201, body = AdminPuzzle), (status = 400, description = "Bad link or the page has no usable puzzle")))]
pub async fn import_crosswordlabs(
    State(state): State<AppState>,
    AdminUser(admin): AdminUser,
    Json(body): Json<CrosswordLabsImport>,
) -> AppResult<(StatusCode, Json<AdminPuzzle>)> {
    let url = crosswordlabs::page_url(&body.url).map_err(AppError::BadRequest)?;
    let html = fetch_page(&url).await?;
    let imported = crosswordlabs::parse(&html).map_err(AppError::BadRequest)?;
    let input = PuzzleInput {
        id: None,
        title: imported.title,
        author: String::new(),
        category: body.category,
        difficulty: body.difficulty,
        grid: imported.grid,
        clues: imported.clues,
        publish_date: None,
        status: Status::Draft,
    };
    let prepared = prepare(&state.db, input).await.map_err(AppError::Validation)?;
    let id = Uuid::new_v4().to_string();
    insert(&state.db, &id, &prepared, Some(&admin.id)).await?;
    Ok((StatusCode::CREATED, Json(load_admin(&state.db, &id).await?)))
}

async fn fetch_page(url: &str) -> AppResult<String> {
    const MAX_BYTES: usize = 4 * 1024 * 1024;
    let unreachable = |e: reqwest::Error| AppError::BadRequest(format!("could not load {url}: {e}"));
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(20))
        // Follow redirects only within crosswordlabs.com.
        .redirect(reqwest::redirect::Policy::custom(|attempt| {
            let same_site = matches!(attempt.url().host_str(), Some("crosswordlabs.com" | "www.crosswordlabs.com"));
            if same_site && attempt.previous().len() < 5 {
                attempt.follow()
            } else {
                attempt.stop()
            }
        }))
        .build()
        .map_err(|e| AppError::Internal(e.into()))?;
    let mut res = client.get(url).send().await.map_err(unreachable)?;
    if res.status() == reqwest::StatusCode::NOT_FOUND {
        return Err(AppError::BadRequest(format!("{url} was not found on Crossword Labs")));
    }
    if !res.status().is_success() {
        return Err(AppError::BadRequest(format!("Crossword Labs answered {} for {url}", res.status())));
    }
    let mut body = Vec::new();
    while let Some(chunk) = res.chunk().await.map_err(unreachable)? {
        body.extend_from_slice(&chunk);
        if body.len() > MAX_BYTES {
            return Err(AppError::BadRequest("the Crossword Labs page is too large".into()));
        }
    }
    Ok(String::from_utf8_lossy(&body).into_owned())
}

/// Exports puzzles in the import format (`schema/puzzle.schema.json`).
#[utoipa::path(get, path = "/v1/admin/puzzles/export", tag = "admin", security(("bearer" = [])), params(AdminListQuery),
    responses((status = 200, body = Vec<PuzzleInput>)))]
pub async fn export(
    State(state): State<AppState>,
    _admin: AdminUser,
    Query(q): Query<AdminListQuery>,
) -> AppResult<Json<Vec<PuzzleInput>>> {
    let rows = query_admin(&state.db, &q).await?;
    let out = rows
        .into_iter()
        .map(|r| {
            let row = r.row;
            Ok(PuzzleInput {
                id: Some(row.id.clone()),
                title: row.title.clone(),
                author: row.author.clone(),
                category: row.category.clone(),
                difficulty: row.difficulty.parse().unwrap_or(Difficulty::Easy),
                grid: serde_json::from_str(&row.grid)?,
                clues: row.clue_set()?,
                publish_date: row.publish_date.as_deref().and_then(|d| d.parse().ok()),
                status: row.status.parse().unwrap_or(Status::Draft),
            })
        })
        .collect::<anyhow::Result<_>>()?;
    Ok(Json(out))
}

#[derive(Deserialize, ToSchema)]
pub struct ValidateRequest {
    pub grid: Vec<String>,
    #[serde(default)]
    pub clues: ClueSet,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct ValidateResponse {
    #[serde(flatten)]
    pub report: ValidationReport,
    /// Completed entries that aren't in the word list (advisory).
    pub unknown_words: Vec<String>,
}

#[utoipa::path(post, path = "/v1/admin/puzzles/validate", tag = "admin", security(("bearer" = [])),
    request_body = ValidateRequest, responses((status = 200, body = ValidateResponse)))]
pub async fn validate_puzzle(
    State(state): State<AppState>,
    _admin: AdminUser,
    Json(req): Json<ValidateRequest>,
) -> AppResult<Json<ValidateResponse>> {
    let report = validate(&req.grid, &req.clues);
    let unknown_words = report
        .slots
        .iter()
        .filter(|s| !s.pattern.contains('.') && !state.words.contains(&s.pattern))
        .map(|s| s.pattern.clone())
        .collect();
    Ok(Json(ValidateResponse { report, unknown_words }))
}

#[derive(Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub struct WordsQuery {
    /// Letters with '.' or '?' wildcards, e.g. `C.T`.
    pub pattern: String,
    pub limit: Option<usize>,
}

#[derive(Serialize, ToSchema)]
pub struct WordsResponse {
    pub pattern: String,
    pub words: Vec<String>,
}

#[utoipa::path(get, path = "/v1/admin/words", tag = "admin", security(("bearer" = [])), params(WordsQuery),
    responses((status = 200, body = WordsResponse)))]
pub async fn words(State(state): State<AppState>, _admin: AdminUser, Query(q): Query<WordsQuery>) -> AppResult<Json<WordsResponse>> {
    let pattern = q.pattern.trim().to_uppercase();
    if pattern.is_empty() || pattern.len() > 25 {
        return Err(AppError::BadRequest("pattern must be 1-25 characters".into()));
    }
    let words = state.words.matches(&pattern, q.limit.unwrap_or(50).min(500));
    Ok(Json(WordsResponse { pattern, words }))
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct CountByKey {
    pub key: String,
    pub count: i64,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct Totals {
    pub puzzles: i64,
    pub draft: i64,
    pub scheduled: i64,
    pub published: i64,
    pub live: i64,
    pub users: i64,
    pub plays: i64,
    pub completions: i64,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct ScheduledPuzzle {
    #[serde(flatten)]
    pub puzzle: PuzzleSummary,
    pub status: Status,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct MostPlayed {
    #[serde(flatten)]
    pub puzzle: PuzzleSummary,
    pub plays: i64,
    pub completions: i64,
    pub average_time_seconds: Option<f64>,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct Analytics {
    pub today: String,
    pub timezone: String,
    pub totals: Totals,
    pub by_category: Vec<CountByKey>,
    pub by_difficulty: Vec<CountByKey>,
    /// Dated puzzles from today onward.
    pub upcoming: Vec<ScheduledPuzzle>,
    /// Days in the next two weeks with nothing scheduled.
    pub unscheduled_days: Vec<String>,
    pub most_played: Vec<MostPlayed>,
}

#[utoipa::path(get, path = "/v1/admin/analytics", tag = "admin", security(("bearer" = [])),
    responses((status = 200, body = Analytics)))]
pub async fn analytics(State(state): State<AppState>, _admin: AdminUser) -> AppResult<Json<Analytics>> {
    let db = &state.db;
    let today = state.config.today();
    let today_str = today.to_string();

    let count = |sql: &'static str| async move { sqlx::query_scalar::<_, i64>(sql).fetch_one(db).await };
    let mut live_q = QueryBuilder::<Db>::new("SELECT COUNT(*) FROM puzzles WHERE");
    push_live_filter(&mut live_q, today_str.clone());
    let totals = Totals {
        puzzles: count("SELECT COUNT(*) FROM puzzles").await?,
        draft: count("SELECT COUNT(*) FROM puzzles WHERE status = 'draft'").await?,
        scheduled: count("SELECT COUNT(*) FROM puzzles WHERE status = 'scheduled'").await?,
        published: count("SELECT COUNT(*) FROM puzzles WHERE status = 'published'").await?,
        live: live_q.build_query_scalar().fetch_one(db).await?,
        users: count("SELECT COUNT(*) FROM users").await?,
        plays: count("SELECT COUNT(*) FROM progress").await?,
        completions: count("SELECT COUNT(*) FROM progress WHERE completed").await?,
    };

    let group = |sql: &'static str| async move {
        sqlx::query_as::<_, (String, i64)>(sql)
            .fetch_all(db)
            .await
            .map(|rows| rows.into_iter().map(|(key, count)| CountByKey { key, count }).collect::<Vec<_>>())
    };
    let by_category = group("SELECT category, COUNT(*) FROM puzzles GROUP BY category ORDER BY COUNT(*) DESC").await?;
    let by_difficulty = group("SELECT difficulty, COUNT(*) FROM puzzles GROUP BY difficulty ORDER BY COUNT(*) DESC").await?;

    let upcoming_rows: Vec<PuzzleRow> = sqlx::query_as(&format!(
        "SELECT {PUZZLE_COLUMNS} FROM puzzles WHERE publish_date >= $1 AND status != 'draft'
         ORDER BY publish_date, created_at LIMIT 60"
    ))
    .bind(&today_str)
    .fetch_all(db)
    .await?;
    let scheduled_days: HashSet<String> = upcoming_rows.iter().filter_map(|r| r.publish_date.clone()).collect();
    let unscheduled_days = (0..14)
        .map(|d| (today + Duration::days(d)).to_string())
        .filter(|d| !scheduled_days.contains(d))
        .collect();
    let upcoming = upcoming_rows
        .iter()
        .map(|r| ScheduledPuzzle { puzzle: r.summary(), status: r.status.parse().unwrap_or(Status::Draft) })
        .collect();

    #[derive(sqlx::FromRow)]
    struct PlayRow {
        #[sqlx(flatten)]
        row: PuzzleRow,
        plays: i64,
        completions: i64,
        avg_time: Option<f64>,
    }
    let cols: String = PUZZLE_COLUMNS.split(", ").map(|c| format!("p.{}", c.trim())).collect::<Vec<_>>().join(", ");
    let played: Vec<PlayRow> = sqlx::query_as(&format!(
        "SELECT {cols}, COUNT(g.user_id) AS plays,
                COALESCE(SUM(CASE WHEN g.completed THEN 1 ELSE 0 END), 0) AS completions,
                AVG(CASE WHEN g.completed THEN g.time_seconds END) AS avg_time
         FROM puzzles p JOIN progress g ON g.puzzle_id = p.id
         GROUP BY p.id ORDER BY plays DESC, completions DESC LIMIT 10"
    ))
    .fetch_all(db)
    .await?;
    let most_played = played
        .into_iter()
        .map(|p| MostPlayed {
            puzzle: p.row.summary(),
            plays: p.plays,
            completions: p.completions,
            average_time_seconds: p.avg_time,
        })
        .collect();

    Ok(Json(Analytics {
        today: today_str,
        timezone: state.config.timezone.name().to_string(),
        totals,
        by_category,
        by_difficulty,
        upcoming,
        unscheduled_days,
        most_played,
    }))
}
