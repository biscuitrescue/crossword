pub mod admin;
pub mod auth;
pub mod progress;
pub mod puzzles;

use axum::{
    routing::{get, post, put},
    Router,
};

use crate::AppState;

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/auth/register", post(auth::register))
        .route("/auth/login", post(auth::login))
        .route("/auth/refresh", post(auth::refresh))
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
}
