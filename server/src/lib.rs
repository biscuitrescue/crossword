pub mod auth;
pub mod config;
pub mod crosswordlabs;
pub mod db;
pub mod error;
pub mod mail;
pub mod maintenance;
pub mod models;
pub mod openapi;
pub mod pages;
pub mod puzzle;
pub mod ratelimit;
pub mod routes;
pub mod seed;
pub mod words;

use std::{sync::Arc, time::Duration};

use axum::{
    extract::State,
    http::{header, HeaderName, HeaderValue, Method, Request, StatusCode},
    routing::get,
    Json, Router,
};
use tower_http::{
    cors::{AllowOrigin, Any, CorsLayer},
    request_id::{MakeRequestUuid, PropagateRequestIdLayer, RequestId, SetRequestIdLayer},
    services::ServeDir,
    set_header::{SetResponseHeader, SetResponseHeaderLayer},
    trace::{DefaultOnResponse, TraceLayer},
};
use tracing::Level;

pub use config::Config;
pub use db::DbPool;

#[derive(Clone)]
pub struct AppState {
    pub db: DbPool,
    pub config: Arc<Config>,
    pub words: Arc<words::WordList>,
    pub mailer: mail::Mailer,
    pub rate_limiter: Arc<ratelimit::RateLimiter>,
}

impl AppState {
    /// Connects, runs migrations, ensures the configured admin exists and
    /// loads the fill word list. Emails go through SMTP when configured.
    pub async fn init(config: Config) -> anyhow::Result<Self> {
        let mailer = mail::Mailer::from_config(config.smtp_url.as_deref(), &config.mail_from)?;
        Self::init_with_mailer(config, mailer).await
    }

    pub async fn init_with_mailer(config: Config, mailer: mail::Mailer) -> anyhow::Result<Self> {
        let db = db::connect(&config.database_url).await?;
        db::migrate(&db).await?;
        db::ensure_admin(&db, &config).await?;
        let words = words::WordList::load(config.wordlist_path.as_deref())?;
        let rate_limiter = Arc::new(ratelimit::RateLimiter::new(config.auth_rate_limit_per_minute));
        Ok(AppState { db, config: Arc::new(config), words: Arc::new(words), mailer, rate_limiter })
    }
}

const REQUEST_ID: HeaderName = HeaderName::from_static("x-request-id");

pub fn app(state: AppState) -> Router {
    let cors = cors_layer(&state.config.cors_origins);
    let mut router = Router::new()
        .nest("/v1", routes::router(state.clone()))
        .route("/health", get(health))
        .merge(pages::router(state.clone()))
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
    let trace = TraceLayer::new_for_http()
        // The path only: query strings can hold one-time tokens from emailed links.
        .make_span_with(|req: &Request<_>| {
            let id = req.extensions().get::<RequestId>().and_then(|id| id.header_value().to_str().ok());
            tracing::info_span!("request", method = %req.method(), path = %req.uri().path(), id = id.unwrap_or(""))
        })
        .on_response(DefaultOnResponse::new().level(Level::INFO));
    let router = security_headers(router, state.config.is_https())
        .layer(cors)
        .layer(PropagateRequestIdLayer::new(REQUEST_ID))
        .layer(trace)
        .layer(SetRequestIdLayer::new(REQUEST_ID, MakeRequestUuid));
    router.with_state(state)
}

/// Readiness: 200 when the database answers, 503 otherwise.
async fn health(State(state): State<AppState>) -> (StatusCode, Json<serde_json::Value>) {
    if db::ping(&state.db).await {
        (StatusCode::OK, Json(serde_json::json!({ "status": "ok" })))
    } else {
        (StatusCode::SERVICE_UNAVAILABLE, Json(serde_json::json!({ "status": "database unavailable" })))
    }
}

/// Headers that are safe for the API, the server-rendered pages and the
/// Flutter web app alike. The CSP only limits framing, plugins and `<base>`,
/// because CanvasKit needs WebAssembly and inline bootstrap code.
fn security_headers(router: Router<AppState>, https: bool) -> Router<AppState> {
    let headers: &[(&str, &str)] = &[
        ("x-content-type-options", "nosniff"),
        ("x-frame-options", "DENY"),
        ("referrer-policy", "strict-origin-when-cross-origin"),
        ("content-security-policy", "frame-ancestors 'none'; object-src 'none'; base-uri 'self'"),
        ("permissions-policy", "camera=(), microphone=(), geolocation=(), payment=()"),
        ("cross-origin-opener-policy", "same-origin"),
    ];
    let mut router = router;
    for (name, value) in headers {
        router = router.layer(SetResponseHeaderLayer::if_not_present(
            HeaderName::from_static(name),
            HeaderValue::from_static(value),
        ));
    }
    if https {
        router = router.layer(SetResponseHeaderLayer::if_not_present(
            header::STRICT_TRANSPORT_SECURITY,
            HeaderValue::from_static("max-age=31536000"),
        ));
    }
    router
}

fn cors_layer(origins: &[String]) -> CorsLayer {
    let base = CorsLayer::new()
        .allow_methods([Method::GET, Method::POST, Method::PUT, Method::DELETE, Method::OPTIONS])
        .allow_headers([header::AUTHORIZATION, header::CONTENT_TYPE, header::ACCEPT])
        .expose_headers([header::RETRY_AFTER, REQUEST_ID])
        .max_age(Duration::from_secs(3600));
    if origins.iter().any(|o| o == "*") {
        base.allow_origin(Any)
    } else {
        let list: Vec<HeaderValue> = origins.iter().filter_map(|o| o.parse().ok()).collect();
        base.allow_origin(AllowOrigin::list(list))
    }
}
