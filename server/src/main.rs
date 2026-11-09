use crossword_server::{app, seed, AppState, Config};
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    dotenvy::dotenv().ok();
    tracing_subscriber::fmt()
        .with_env_filter(EnvFilter::try_from_default_env().unwrap_or_else(|_| "info,tower_http=info,sqlx=warn".into()))
        .init();

    let config = Config::from_env()?;
    let state = AppState::init(config).await?;

    match std::env::args().nth(1).as_deref() {
        None | Some("serve") => {
            if std::env::var("SEED_ON_START").is_ok_and(|v| v == "1" || v.eq_ignore_ascii_case("true")) {
                let path = std::env::var("SEED_FILE").unwrap_or_else(|_| "seed/puzzles.json".into());
                if let Some(n) = seed::run_if_empty(&state, &path).await? {
                    tracing::info!("seeded {n} puzzles from {path}");
                }
            }
            let addr = state.config.bind_addr.clone();
            let listener = tokio::net::TcpListener::bind(&addr).await?;
            tracing::info!("listening on http://{addr} (docs at /docs)");
            axum::serve(listener, app(state)).with_graceful_shutdown(shutdown()).await?;
        }
        Some("seed") => {
            let path = std::env::args().nth(2).unwrap_or_else(|| "seed/puzzles.json".into());
            let n = seed::run(&state, &path).await?;
            tracing::info!("seeded {n} puzzles from {path}");
        }
        Some("migrate") => tracing::info!("migrations applied"),
        Some(other) => anyhow::bail!("unknown command '{other}' (expected serve, seed [file] or migrate)"),
    }
    Ok(())
}

async fn shutdown() {
    let _ = tokio::signal::ctrl_c().await;
}
