pub mod auth;
pub mod config;
pub mod crosswordlabs;
pub mod db;
pub mod error;
pub mod models;
pub mod openapi;
pub mod puzzle;
pub mod routes;
pub mod seed;
pub mod words;

use std::{sync::Arc, time::Duration};

use axum::{
    http::{header, HeaderValue, Method},
    routing::get,
    Json, Router,
};
use tower_http::{
    cors::{AllowOrigin, Any, CorsLayer},
    services::ServeDir,
    set_header::SetResponseHeader,
    trace::TraceLayer,
};

pub use config::Config;
pub use db::DbPool;

#[derive(Clone)]
pub struct AppState {
    pub db: DbPool,
    pub config: Arc<Config>,
    pub words: Arc<words::WordList>,
}

impl AppState {
    /// Connects, runs migrations, ensures the configured admin exists and
    /// loads the fill word list.
    pub async fn init(config: Config) -> anyhow::Result<Self> {
        let db = db::connect(&config.database_url).await?;
        db::migrate(&db).await?;
        db::ensure_admin(&db, &config).await?;
        let words = words::WordList::load(config.wordlist_path.as_deref())?;
        Ok(AppState { db, config: Arc::new(config), words: Arc::new(words) })
    }
}

pub fn app(state: AppState) -> Router {
    let cors = cors_layer(&state.config.cors_origins);
    let mut router = Router::new()
        .nest("/v1", routes::router())
        .route("/health", get(|| async { Json(serde_json::json!({ "status": "ok" })) }))
        .merge(openapi::router());
    if let Some(dir) = &state.config.web_dir {
        // Anything that isn't an API route is a file of the web app. no-cache
        // makes browsers revalidate, so a new deploy is picked up right away.
        let files = SetResponseHeader::if_not_present(
            ServeDir::new(dir),
            header::CACHE_CONTROL,
            HeaderValue::from_static("no-cache"),
        );
        router = router.fallback_service(files);
    }
    router
        .layer(TraceLayer::new_for_http())
        .layer(cors)
        .with_state(state)
}

fn cors_layer(origins: &[String]) -> CorsLayer {
    let base = CorsLayer::new()
        .allow_methods([Method::GET, Method::POST, Method::PUT, Method::DELETE, Method::OPTIONS])
        .allow_headers([header::AUTHORIZATION, header::CONTENT_TYPE, header::ACCEPT])
        .max_age(Duration::from_secs(3600));
    if origins.iter().any(|o| o == "*") {
        base.allow_origin(Any)
    } else {
        let list: Vec<HeaderValue> = origins.iter().filter_map(|o| o.parse().ok()).collect();
        base.allow_origin(AllowOrigin::list(list))
    }
}
