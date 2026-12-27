use argon2::{
    password_hash::{rand_core::OsRng, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use axum::{extract::FromRequestParts, http::request::Parts};
use chrono::{Duration, Utc};
use jsonwebtoken::{decode, encode, DecodingKey, EncodingKey, Header, Validation};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{
    db::{now, DbPool},
    error::{AppError, AppResult},
    models::{Role, UserRow},
    AppState,
};

#[derive(Debug, Serialize, Deserialize)]
pub struct Claims {
    pub sub: String,
    pub role: Role,
    pub iat: i64,
    pub exp: i64,
}

pub fn hash_password(password: &str) -> anyhow::Result<String> {
    let salt = SaltString::generate(&mut OsRng);
    Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .map(|h| h.to_string())
        .map_err(|e| anyhow::anyhow!("hashing password: {e}"))
}

pub fn verify_password(password: &str, hash: &str) -> bool {
    PasswordHash::new(hash)
        .map(|parsed| Argon2::default().verify_password(password.as_bytes(), &parsed).is_ok())
        .unwrap_or(false)
}

/// [`hash_password`] on the blocking pool: Argon2 takes tens of milliseconds
/// of CPU, which would otherwise stall the async workers.
pub async fn hash_password_async(password: String) -> AppResult<String> {
    tokio::task::spawn_blocking(move || hash_password(&password))
        .await
        .map_err(|e| AppError::Internal(e.into()))?
        .map_err(AppError::Internal)
}

/// [`verify_password`] on the blocking pool. A missing hash still costs one
/// verification, so response times don't reveal whether an account exists.
pub async fn verify_password_async(password: String, hash: Option<String>) -> AppResult<bool> {
    tokio::task::spawn_blocking(move || match hash {
        Some(hash) => verify_password(&password, &hash),
        None => {
            verify_password(&password, dummy_hash());
            false
        }
    })
    .await
    .map_err(|e| AppError::Internal(e.into()))
}

fn dummy_hash() -> &'static str {
    static HASH: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    HASH.get_or_init(|| hash_password("not-a-real-password").expect("hashing a constant"))
}

pub fn issue_access_token(state: &AppState, user: &UserRow) -> anyhow::Result<(String, i64)> {
    let now = Utc::now();
    let ttl = Duration::minutes(state.config.access_token_ttl_minutes);
    let claims = Claims {
        sub: user.id.clone(),
        role: user.role.parse().unwrap_or(Role::Player),
        iat: now.timestamp(),
        exp: (now + ttl).timestamp(),
    };
    let token = encode(
        &Header::default(),
        &claims,
        &EncodingKey::from_secret(state.config.jwt_secret.as_bytes()),
    )?;
    Ok((token, ttl.num_seconds()))
}

fn decode_access_token(state: &AppState, token: &str) -> Option<Claims> {
    decode::<Claims>(
        token,
        &DecodingKey::from_secret(state.config.jwt_secret.as_bytes()),
        &Validation::default(),
    )
    .ok()
    .map(|data| data.claims)
}

/// Opaque refresh token; only its SHA-256 is stored.
pub fn new_refresh_token() -> (String, String) {
    let mut bytes = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut bytes);
    let token = hex::encode(bytes);
    let hash = hash_refresh_token(&token);
    (token, hash)
}

pub fn hash_refresh_token(token: &str) -> String {
    hex::encode(Sha256::digest(token.as_bytes()))
}

/// One-time tokens sent by email (`user_tokens.purpose`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TokenPurpose {
    VerifyEmail,
    ResetPassword,
}

impl TokenPurpose {
    pub fn as_str(self) -> &'static str {
        match self {
            TokenPurpose::VerifyEmail => "verify_email",
            TokenPurpose::ResetPassword => "reset_password",
        }
    }

    fn ttl(self) -> Duration {
        match self {
            TokenPurpose::VerifyEmail => Duration::days(3),
            TokenPurpose::ResetPassword => Duration::hours(1),
        }
    }
}

/// Creates a one-time token for `user_id`, replacing any earlier token with
/// the same purpose, and returns it. Only its hash is stored.
pub async fn issue_user_token(db: &DbPool, user_id: &str, purpose: TokenPurpose) -> AppResult<String> {
    let (token, hash) = new_refresh_token();
    let mut tx = db.begin().await?;
    sqlx::query("DELETE FROM user_tokens WHERE user_id = $1 AND purpose = $2")
        .bind(user_id)
        .bind(purpose.as_str())
        .execute(&mut *tx)
        .await?;
    sqlx::query("INSERT INTO user_tokens (token_hash, user_id, purpose, expires_at, created_at) VALUES ($1, $2, $3, $4, $5)")
        .bind(&hash)
        .bind(user_id)
        .bind(purpose.as_str())
        .bind(timestamp(Utc::now() + purpose.ttl()))
        .bind(now())
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(token)
}

/// Consumes a one-time token and returns its user, or `None` when the token
/// is unknown, used, expired or for another purpose.
pub async fn consume_user_token(db: &DbPool, token: &str, purpose: TokenPurpose) -> AppResult<Option<String>> {
    let row: Option<(String, String)> = sqlx::query_as(
        "DELETE FROM user_tokens WHERE token_hash = $1 AND purpose = $2 RETURNING user_id, expires_at",
    )
    .bind(hash_refresh_token(token.trim()))
    .bind(purpose.as_str())
    .fetch_optional(db)
    .await?;
    Ok(row.filter(|(_, expires_at)| !is_expired(expires_at)).map(|(user_id, _)| user_id))
}

pub fn timestamp(t: chrono::DateTime<Utc>) -> String {
    t.to_rfc3339_opts(chrono::SecondsFormat::Millis, true)
}

pub fn is_expired(expires_at: &str) -> bool {
    chrono::DateTime::parse_from_rfc3339(expires_at).map(|t| t < Utc::now()).unwrap_or(true)
}

/// An authenticated caller (valid bearer access token).
#[derive(Clone, Debug)]
pub struct AuthUser {
    pub id: String,
    pub role: Role,
}

impl AuthUser {
    pub fn is_admin(&self) -> bool {
        self.role == Role::Admin
    }
}

/// Caller who may or may not be logged in (guest mode).
pub struct MaybeUser(pub Option<AuthUser>);

/// A caller with the admin role.
pub struct AdminUser(pub AuthUser);

fn bearer(parts: &Parts) -> Option<&str> {
    parts
        .headers
        .get(axum::http::header::AUTHORIZATION)?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")
}

impl FromRequestParts<AppState> for AuthUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> AppResult<Self> {
        let token = bearer(parts).ok_or(AppError::Unauthorized)?;
        let claims = decode_access_token(state, token).ok_or(AppError::Unauthorized)?;
        // The role comes from the database, not the token, so a demoted admin
        // loses access at once and a deleted account's tokens stop working.
        let role: Option<(String,)> = sqlx::query_as("SELECT role FROM users WHERE id = $1")
            .bind(&claims.sub)
            .fetch_optional(&state.db)
            .await?;
        let (role,) = role.ok_or(AppError::Unauthorized)?;
        Ok(AuthUser { id: claims.sub, role: role.parse().unwrap_or(Role::Player) })
    }
}

impl FromRequestParts<AppState> for MaybeUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> AppResult<Self> {
        match bearer(parts) {
            None => Ok(MaybeUser(None)),
            // A present-but-bad token is an error so clients know to refresh.
            Some(_) => AuthUser::from_request_parts(parts, state).await.map(|u| MaybeUser(Some(u))),
        }
    }
}

impl FromRequestParts<AppState> for AdminUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> AppResult<Self> {
        let user = AuthUser::from_request_parts(parts, state).await?;
        if !user.is_admin() {
            return Err(AppError::Forbidden);
        }
        Ok(AdminUser(user))
    }
}
