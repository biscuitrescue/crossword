pub mod admin;
pub mod auth;
pub mod progress;
pub mod puzzles;

use axum::{
    middleware,
    routing::{get, post, put},
    Router,
};

use crate::{ratelimit, AppState};

pub fn router(state: AppState) -> Router<AppState> {
    // Endpoints that check a password or send email, limited per client IP.
    let limited = Router::new()
        .route("/auth/register", post(auth::register))
        .route("/auth/login", post(auth::login))
        .route("/auth/refresh", post(auth::refresh))
        .route("/auth/me", axum::routing::delete(auth::delete_me))
        .route("/auth/password/change", post(auth::change_password))
        .route("/auth/password/forgot", post(auth::forgot_password))
        .route("/auth/password/reset", post(auth::reset_password_api))
        .route("/auth/email/verify", post(auth::verify_email_api))
        .route("/auth/email/resend", post(auth::resend_verification))
        .route_layer(middleware::from_fn_with_state(state, ratelimit::limit));
    Router::new()
        .route("/auth/logout", post(auth::logout))
        .route("/auth/me", get(auth::me))
        .route("/categories", get(puzzles::categories))
        .route("/puzzles", get(puzzles::list))
        .route("/puzzles/today", get(puzzles::today))
        .route("/puzzles/{id}", get(puzzles::get_one))
        .route("/puzzles/{id}/check", post(puzzles::check))
        .route("/puzzles/{id}/reveal", post(puzzles::reveal))
        .route("/progress", get(progress::list))
        .route("/progress/{puzzle_id}", put(progress::upsert).get(progress::get_one))
        .route("/stats", get(progress::stats))
        .nest("/admin", admin::router())
        .merge(limited)
}
