use axum::{extract::State, http::StatusCode, Json};
use chrono::{Duration, Utc};
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;
use uuid::Uuid;

use crate::{
    auth::{
        consume_user_token, hash_password_async, hash_refresh_token, issue_access_token, issue_user_token,
        is_expired, new_refresh_token, timestamp, verify_password_async, AuthUser, TokenPurpose,
    },
    db::now,
    error::{AppError, AppResult},
    mail::Email,
    models::{Role, UserOut, UserRow},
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

#[derive(Deserialize, ToSchema)]
pub struct PasswordRequest {
    pub password: String,
}

#[derive(Deserialize, ToSchema)]
#[serde(rename_all = "camelCase")]
pub struct ChangePasswordRequest {
    pub current_password: String,
    pub new_password: String,
}

#[derive(Deserialize, ToSchema)]
pub struct ForgotPasswordRequest {
    pub email: String,
}

#[derive(Deserialize, ToSchema)]
pub struct ResetPasswordRequest {
    /// The token from the emailed link.
    pub token: String,
    pub password: String,
}

#[derive(Deserialize, ToSchema)]
pub struct VerifyEmailRequest {
    /// The token from the emailed link.
    pub token: String,
}

const USER_COLUMNS: &str = "id, email, display_name, password_hash, role, created_at, email_verified_at";

pub fn check_new_password(password: &str) -> AppResult<()> {
    match password.chars().count() {
        0..8 => Err(AppError::BadRequest("password must be at least 8 characters".into())),
        129.. => Err(AppError::BadRequest("password must be at most 128 characters".into())),
        _ => Ok(()),
    }
}

async fn user_by_id(state: &AppState, id: &str) -> AppResult<Option<UserRow>> {
    Ok(sqlx::query_as(&format!("SELECT {USER_COLUMNS} FROM users WHERE id = $1"))
        .bind(id)
        .fetch_optional(&state.db)
        .await?)
}

async fn user_by_email(state: &AppState, email: &str) -> AppResult<Option<UserRow>> {
    Ok(sqlx::query_as(&format!("SELECT {USER_COLUMNS} FROM users WHERE email = $1"))
        .bind(email.trim().to_lowercase())
        .fetch_optional(&state.db)
        .await?)
}

/// The user with this email and password, or `InvalidCredentials`.
pub async fn authenticate(state: &AppState, email: &str, password: &str) -> AppResult<UserRow> {
    let user = user_by_email(state, email).await?;
    let ok = verify_password_async(password.to_string(), user.as_ref().map(|u| u.password_hash.clone())).await?;
    user.filter(|_| ok).ok_or_else(|| AppError::InvalidCredentials("email or password is incorrect".into()))
}

async fn set_password(state: &AppState, user_id: &str, password: &str) -> AppResult<()> {
    check_new_password(password)?;
    let hash = hash_password_async(password.to_string()).await?;
    let mut tx = state.db.begin().await?;
    sqlx::query("UPDATE users SET password_hash = $1 WHERE id = $2")
        .bind(&hash)
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    // Log out every device.
    sqlx::query("DELETE FROM refresh_tokens WHERE user_id = $1").bind(user_id).execute(&mut *tx).await?;
    sqlx::query("DELETE FROM user_tokens WHERE user_id = $1 AND purpose = $2")
        .bind(user_id)
        .bind(TokenPurpose::ResetPassword.as_str())
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

async fn send_verification(state: &AppState, user: &UserRow) -> AppResult<()> {
    let token = issue_user_token(&state.db, &user.id, TokenPurpose::VerifyEmail).await?;
    let link = format!("{}/account/verify-email?token={token}", state.config.public_url);
    state.mailer.send_later(Email {
        to: user.email.clone(),
        subject: "Confirm your Crossword Daily email".into(),
        body: format!(
            "Hi {},\n\nConfirm your email address for Crossword Daily by opening this link:\n\n{link}\n\n\
             The link works for 3 days. If you didn't create an account, you can ignore this email.\n",
            user.display_name
        ),
    });
    Ok(())
}

/// Sends a password-reset link if an account has this email. Says nothing
/// about whether one does.
pub async fn request_password_reset(state: &AppState, email: &str) -> AppResult<()> {
    let Some(user) = user_by_email(state, email).await? else { return Ok(()) };
    let token = issue_user_token(&state.db, &user.id, TokenPurpose::ResetPassword).await?;
    let link = format!("{}/account/reset-password?token={token}", state.config.public_url);
    state.mailer.send_later(Email {
        to: user.email.clone(),
        subject: "Reset your Crossword Daily password".into(),
        body: format!(
            "Hi {},\n\nSomeone asked to reset the password for this Crossword Daily account. \
             To choose a new password, open this link:\n\n{link}\n\n\
             The link works for 1 hour and only once. If you didn't ask for this, ignore this email: \
             your password stays the same.\n",
            user.display_name
        ),
    });
    Ok(())
}

/// Sets a new password from an emailed reset token. Opening the link also
/// proves the user reads that inbox, so the email counts as verified.
pub async fn reset_password(state: &AppState, token: &str, password: &str) -> AppResult<()> {
    check_new_password(password)?;
    let invalid = || AppError::BadRequest("this reset link is invalid or has expired; ask for a new one".into());
    let user_id = consume_user_token(&state.db, token, TokenPurpose::ResetPassword).await?.ok_or_else(invalid)?;
    set_password(state, &user_id, password).await?;
    mark_verified(state, &user_id).await
}

pub async fn verify_email(state: &AppState, token: &str) -> AppResult<()> {
    let user_id = consume_user_token(&state.db, token, TokenPurpose::VerifyEmail)
        .await?
        .ok_or_else(|| AppError::BadRequest("this confirmation link is invalid or has expired".into()))?;
    mark_verified(state, &user_id).await
}

async fn mark_verified(state: &AppState, user_id: &str) -> AppResult<()> {
    sqlx::query("UPDATE users SET email_verified_at = COALESCE(email_verified_at, $1) WHERE id = $2")
        .bind(now())
        .bind(user_id)
        .execute(&state.db)
        .await?;
    Ok(())
}

/// Deletes an account and everything stored for it: progress, streaks and
/// sessions. Puzzles an admin wrote stay, without the author link.
pub async fn delete_user(state: &AppState, user: &UserRow) -> AppResult<()> {
    if user.role == Role::Admin.as_str() {
        return Err(AppError::Conflict(
            "admin accounts can't be deleted here; remove ADMIN_EMAIL from the server configuration first".into(),
        ));
    }
    sqlx::query("DELETE FROM users WHERE id = $1").bind(&user.id).execute(&state.db).await?;
    tracing::info!(user_id = %user.id, "account deleted");
    Ok(())
}

async fn issue_tokens(state: &AppState, user: &UserRow) -> AppResult<TokenResponse> {
    let (access_token, expires_in) = issue_access_token(state, user)?;
    let (refresh_token, refresh_hash) = new_refresh_token();
    let expires_at = Utc::now() + Duration::days(state.config.refresh_token_ttl_days);
    // Each login adds a token; drop this user's expired ones as we go.
    sqlx::query("DELETE FROM refresh_tokens WHERE user_id = $1 AND expires_at < $2")
        .bind(&user.id)
        .bind(now())
        .execute(&state.db)
        .await?;
    sqlx::query("INSERT INTO refresh_tokens (token_hash, user_id, expires_at, created_at) VALUES ($1, $2, $3, $4)")
        .bind(&refresh_hash)
        .bind(&user.id)
        .bind(timestamp(expires_at))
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
    check_new_password(&req.password)?;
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
        password_hash: hash_password_async(req.password).await?,
        role: "player".into(),
        created_at: now(),
        email_verified_at: None,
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
    send_verification(&state, &user).await?;
    Ok(Json(issue_tokens(&state, &user).await?))
}

#[utoipa::path(post, path = "/v1/auth/login", tag = "auth", request_body = LoginRequest,
    responses((status = 200, body = TokenResponse), (status = 401, description = "Invalid credentials")))]
pub async fn login(State(state): State<AppState>, Json(req): Json<LoginRequest>) -> AppResult<Json<TokenResponse>> {
    let user = authenticate(&state, &req.email, &req.password).await?;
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
    if is_expired(&expires_at) {
        return Err(invalid());
    }
    let user = user_by_id(&state, &user_id).await?.ok_or_else(invalid)?;
    Ok(Json(issue_tokens(&state, &user).await?))
}

#[utoipa::path(post, path = "/v1/auth/logout", tag = "auth", request_body = RefreshRequest,
    responses((status = 204, description = "Refresh token revoked")))]
pub async fn logout(State(state): State<AppState>, Json(req): Json<RefreshRequest>) -> AppResult<StatusCode> {
    sqlx::query("DELETE FROM refresh_tokens WHERE token_hash = $1")
        .bind(hash_refresh_token(&req.refresh_token))
        .execute(&state.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(get, path = "/v1/auth/me", tag = "auth", security(("bearer" = [])),
    responses((status = 200, body = UserOut), (status = 401, description = "Not logged in")))]
pub async fn me(State(state): State<AppState>, user: AuthUser) -> AppResult<Json<UserOut>> {
    let row = user_by_id(&state, &user.id).await?.ok_or(AppError::Unauthorized)?;
    Ok(Json((&row).into()))
}

/// Deletes the caller's account and all of its data. Asks for the password
/// again. Admin accounts can't be deleted this way.
#[utoipa::path(delete, path = "/v1/auth/me", tag = "auth", security(("bearer" = [])), request_body = PasswordRequest,
    responses((status = 204, description = "Account deleted"), (status = 401, description = "Wrong password"),
        (status = 409, description = "Admin account")))]
pub async fn delete_me(
    State(state): State<AppState>,
    user: AuthUser,
    Json(req): Json<PasswordRequest>,
) -> AppResult<StatusCode> {
    let row = user_by_id(&state, &user.id).await?.ok_or(AppError::Unauthorized)?;
    if !verify_password_async(req.password, Some(row.password_hash.clone())).await? {
        return Err(AppError::InvalidCredentials("password is incorrect".into()));
    }
    delete_user(&state, &row).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Changes the password and logs out every other device. Returns a new
/// session for this one.
#[utoipa::path(post, path = "/v1/auth/password/change", tag = "auth", security(("bearer" = [])),
    request_body = ChangePasswordRequest,
    responses((status = 200, body = TokenResponse), (status = 401, description = "Wrong current password")))]
pub async fn change_password(
    State(state): State<AppState>,
    user: AuthUser,
    Json(req): Json<ChangePasswordRequest>,
) -> AppResult<Json<TokenResponse>> {
    let row = user_by_id(&state, &user.id).await?.ok_or(AppError::Unauthorized)?;
    if !verify_password_async(req.current_password, Some(row.password_hash.clone())).await? {
        return Err(AppError::InvalidCredentials("current password is incorrect".into()));
    }
    set_password(&state, &row.id, &req.new_password).await?;
    Ok(Json(issue_tokens(&state, &row).await?))
}

/// Emails a password-reset link. Always answers 202, whether or not the
/// email has an account.
#[utoipa::path(post, path = "/v1/auth/password/forgot", tag = "auth", request_body = ForgotPasswordRequest,
    responses((status = 202, description = "If the account exists, a link was sent")))]
pub async fn forgot_password(
    State(state): State<AppState>,
    Json(req): Json<ForgotPasswordRequest>,
) -> AppResult<StatusCode> {
    request_password_reset(&state, &req.email).await?;
    Ok(StatusCode::ACCEPTED)
}

/// Sets a new password with the token from the emailed link. Logs out every device.
#[utoipa::path(post, path = "/v1/auth/password/reset", tag = "auth", request_body = ResetPasswordRequest,
    responses((status = 204, description = "Password changed"), (status = 400, description = "Invalid or expired token")))]
pub async fn reset_password_api(
    State(state): State<AppState>,
    Json(req): Json<ResetPasswordRequest>,
) -> AppResult<StatusCode> {
    reset_password(&state, &req.token, &req.password).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(post, path = "/v1/auth/email/verify", tag = "auth", request_body = VerifyEmailRequest,
    responses((status = 204, description = "Email verified"), (status = 400, description = "Invalid or expired token")))]
pub async fn verify_email_api(
    State(state): State<AppState>,
    Json(req): Json<VerifyEmailRequest>,
) -> AppResult<StatusCode> {
    verify_email(&state, &req.token).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Sends the confirmation email again. Does nothing if the email is already verified.
#[utoipa::path(post, path = "/v1/auth/email/resend", tag = "auth", security(("bearer" = [])),
    responses((status = 202, description = "Sent, unless already verified")))]
pub async fn resend_verification(State(state): State<AppState>, user: AuthUser) -> AppResult<StatusCode> {
    let row = user_by_id(&state, &user.id).await?.ok_or(AppError::Unauthorized)?;
    if row.email_verified_at.is_none() {
        send_verification(&state, &row).await?;
    }
    Ok(StatusCode::ACCEPTED)
}
