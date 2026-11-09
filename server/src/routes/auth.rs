use axum::{extract::State, Json};
use chrono::{Duration, Utc};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    auth::{hash_password, hash_refresh_token, issue_access_token, new_refresh_token, verify_password, AuthUser},
    db::now,
    error::{AppError, AppResult},
    models::{UserOut, UserRow},
    AppState,
};

#[derive(Deserialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct RegisterRequest {
    pub email: String,
    pub password: String,
    #[serde(default)]
    pub display_name: Option<String>,
}

#[derive(Deserialize, ToSchema)]
pub struct LoginRequest {
    pub email: String,
    pub password: String,
}

#[derive(Deserialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct RefreshRequest {
    pub refresh_token: String,
}

#[derive(Serialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct TokenResponse {
    pub access_token: String,
    pub refresh_token: String,
    /// Access token lifetime in seconds.
    pub expires_in: i64,
    pub user: UserOut,
}

const USER_COLUMNS: &str = "id, email, display_name, password_hash, role, created_at";

async fn issue_tokens(state: &AppState, user: &UserRow) -> AppResult<TokenResponse> {
    let (access_token, expires_in) = issue_access_token(state, user)?;
    let (refresh_token, refresh_hash) = new_refresh_token();
    let expires_at = Utc::now() + Duration::days(state.config.refresh_token_ttl_days);
    sqlx::query("INSERT INTO refresh_tokens (token_hash, user_id, expires_at, created_at) VALUES ($1, $2, $3, $4)")
        .bind(&refresh_hash)
        .bind(&user.id)
        .bind(expires_at.to_rfc3339_opts(chrono::SecondsFormat::Millis, true))
        .bind(now())
        .execute(&state.db)
        .await?;
    Ok(TokenResponse { access_token, refresh_token, expires_in, user: user.into() })
}

#[utoipa::path(post, path = "/v1/auth/register", tag = "auth", request_body = RegisterRequest,
    responses((status = 200, body = TokenResponse), (status = 409, description = "Email taken")))]
pub async fn register(State(state): State<AppState>, Json(req): Json<RegisterRequest>) -> AppResult<Json<TokenResponse>> {
    let email = req.email.trim().to_lowercase();
    if !email.contains('@') || email.len() > 254 {
        return Err(AppError::BadRequest("a valid email is required".into()));
    }
    if req.password.chars().count() < 8 {
        return Err(AppError::BadRequest("password must be at least 8 characters".into()));
    }
    let display_name = req
        .display_name
        .map(|n| n.trim().to_string())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| email.split('@').next().unwrap_or("Solver").to_string());
    if display_name.chars().count() > 40 {
        return Err(AppError::BadRequest("display name must be at most 40 characters".into()));
    }
    let user = UserRow {
        id: Uuid::new_v4().to_string(),
        email,
        display_name,
        password_hash: hash_password(&req.password)?,
        role: "player".into(),
        created_at: now(),
    };
    let result = sqlx::query(
        "INSERT INTO users (id, email, display_name, password_hash, role, created_at) VALUES ($1, $2, $3, $4, $5, $6)",
    )
    .bind(&user.id)
    .bind(&user.email)
    .bind(&user.display_name)
    .bind(&user.password_hash)
    .bind(&user.role)
    .bind(&user.created_at)
    .execute(&state.db)
    .await;
    match result {
        Err(sqlx::Error::Database(e)) if e.is_unique_violation() => {
            return Err(AppError::Conflict("an account with this email already exists".into()))
        }
        other => {
            other?;
        }
    }
    Ok(Json(issue_tokens(&state, &user).await?))
}

#[utoipa::path(post, path = "/v1/auth/login", tag = "auth", request_body = LoginRequest,
    responses((status = 200, body = TokenResponse), (status = 401, description = "Invalid credentials")))]
pub async fn login(State(state): State<AppState>, Json(req): Json<LoginRequest>) -> AppResult<Json<TokenResponse>> {
    let email = req.email.trim().to_lowercase();
    let user: Option<UserRow> = sqlx::query_as(&format!("SELECT {USER_COLUMNS} FROM users WHERE email = $1"))
        .bind(&email)
        .fetch_optional(&state.db)
        .await?;
    let user = user
        .filter(|u| verify_password(&req.password, &u.password_hash))
        .ok_or_else(|| AppError::InvalidCredentials("email or password is incorrect".into()))?;
    Ok(Json(issue_tokens(&state, &user).await?))
}

/// Rotates the refresh token: the old one is consumed and a new pair issued.
#[utoipa::path(post, path = "/v1/auth/refresh", tag = "auth", request_body = RefreshRequest,
    responses((status = 200, body = TokenResponse), (status = 401, description = "Invalid or expired refresh token")))]
pub async fn refresh(State(state): State<AppState>, Json(req): Json<RefreshRequest>) -> AppResult<Json<TokenResponse>> {
    let hash = hash_refresh_token(&req.refresh_token);
    let row: Option<(String, String)> =
        sqlx::query_as("DELETE FROM refresh_tokens WHERE token_hash = $1 RETURNING user_id, expires_at")
            .bind(&hash)
            .fetch_optional(&state.db)
            .await?;
    let invalid = || AppError::InvalidCredentials("refresh token is invalid or expired".into());
    let (user_id, expires_at) = row.ok_or_else(invalid)?;
    let expired = chrono::DateTime::parse_from_rfc3339(&expires_at)
        .map(|t| t < Utc::now())
        .unwrap_or(true);
    if expired {
        return Err(invalid());
    }
    let user: UserRow = sqlx::query_as(&format!("SELECT {USER_COLUMNS} FROM users WHERE id = $1"))
        .bind(&user_id)
        .fetch_optional(&state.db)
        .await?
        .ok_or_else(invalid)?;
    Ok(Json(issue_tokens(&state, &user).await?))
}

#[utoipa::path(post, path = "/v1/auth/logout", tag = "auth", request_body = RefreshRequest,
    responses((status = 204, description = "Refresh token revoked")))]
pub async fn logout(State(state): State<AppState>, Json(req): Json<RefreshRequest>) -> AppResult<axum::http::StatusCode> {
    sqlx::query("DELETE FROM refresh_tokens WHERE token_hash = $1")
        .bind(hash_refresh_token(&req.refresh_token))
        .execute(&state.db)
        .await?;
    Ok(axum::http::StatusCode::NO_CONTENT)
}

#[utoipa::path(get, path = "/v1/auth/me", tag = "auth", security(("bearer" = [])),
    responses((status = 200, body = UserOut), (status = 401, description = "Not logged in")))]
pub async fn me(State(state): State<AppState>, user: AuthUser) -> AppResult<Json<UserOut>> {
    let row: UserRow = sqlx::query_as(&format!("SELECT {USER_COLUMNS} FROM users WHERE id = $1"))
        .bind(&user.id)
        .fetch_optional(&state.db)
        .await?
        .ok_or(AppError::Unauthorized)?;
    Ok(Json((&row).into()))
}
