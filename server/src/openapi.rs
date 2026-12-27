use axum::{response::Html, routing::get, Json, Router};
use utoipa::{
    openapi::security::{HttpAuthScheme, HttpBuilder, SecurityScheme},
    Modify, OpenApi,
};

use crate::{error, models, puzzle, routes, AppState};

#[derive(OpenApi)]
#[openapi(
    info(title = "Crossword Daily API", version = "1.0.0"),
    paths(
        routes::auth::register, routes::auth::login, routes::auth::refresh, routes::auth::logout, routes::auth::me,
        routes::auth::delete_me, routes::auth::change_password, routes::auth::forgot_password,
        routes::auth::reset_password_api, routes::auth::verify_email_api, routes::auth::resend_verification,
        routes::puzzles::categories, routes::puzzles::list, routes::puzzles::today, routes::puzzles::get_one,
        routes::puzzles::check, routes::puzzles::reveal,
        routes::progress::list, routes::progress::get_one, routes::progress::upsert, routes::progress::stats,
        routes::admin::list, routes::admin::get_one, routes::admin::create, routes::admin::update,
        routes::admin::delete, routes::admin::duplicate, routes::admin::import, routes::admin::import_crosswordlabs, routes::admin::export,
        routes::admin::validate_puzzle, routes::admin::words, routes::admin::analytics,
    ),
    components(schemas(
        error::ErrorBody, models::Difficulty, models::Status, models::Role, puzzle::Direction,
        puzzle::ClueSet, puzzle::ClueText, puzzle::Issue, puzzle::SlotInfo, puzzle::ValidationReport,
    )),
    modifiers(&BearerAuth),
    tags(
        (name = "auth", description = "Registration, login, token refresh, passwords and account deletion"),
        (name = "puzzles", description = "Player-facing puzzles (answers are hashed)"),
        (name = "progress", description = "Saved progress, streaks and stats"),
        (name = "admin", description = "Admin-only puzzle management"),
    )
)]
pub struct ApiDoc;

struct BearerAuth;

impl Modify for BearerAuth {
    fn modify(&self, openapi: &mut utoipa::openapi::OpenApi) {
        let components = openapi.components.get_or_insert_with(Default::default);
        components.add_security_scheme(
            "bearer",
            SecurityScheme::Http(HttpBuilder::new().scheme(HttpAuthScheme::Bearer).bearer_format("JWT").build()),
        );
    }
}

const DOCS_HTML: &str = r#"<!doctype html>
<html><head><meta charset="utf-8"><title>Crossword Daily API</title>
<link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.17.14/swagger-ui.css"></head>
<body><div id="ui"></div>
<script src="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.17.14/swagger-ui-bundle.js"></script>
<script>SwaggerUIBundle({ url: '/openapi.json', dom_id: '#ui' });</script>
</body></html>"#;

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/openapi.json", get(|| async { Json(ApiDoc::openapi()) }))
        .route("/docs", get(|| async { Html(DOCS_HTML) }))
}
