use std::{net::SocketAddr, path::PathBuf, time::Duration};

use crossword_server::{app, maintenance, seed, AppState, Config};
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    dotenvy::dotenv().ok();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let command = args.first().map(String::as_str);

    // Runs inside the container's HEALTHCHECK, so it needs no database or secrets.
    if command == Some("healthcheck") {
        return healthcheck().await;
    }

    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| "info,tower_http=info,sqlx=warn".into());
    if std::env::var("LOG_FORMAT").is_ok_and(|v| v.eq_ignore_ascii_case("json")) {
        tracing_subscriber::fmt().json().with_env_filter(filter).init();
    } else {
        tracing_subscriber::fmt().with_env_filter(filter).init();
    }

    let config = Config::from_env()?;
    let state = AppState::init(config).await?;

    match command {
        None | Some("serve") => {
            if std::env::var("SEED_ON_START").is_ok_and(|v| v == "1" || v.eq_ignore_ascii_case("true")) {
                let path = std::env::var("SEED_FILE").unwrap_or_else(|_| "seed/puzzles.json".into());
                if let Some(n) = seed::run_if_empty(&state, &path).await? {
                    tracing::info!("seeded {n} puzzles from {path}");
                }
            }
            maintenance::spawn(state.clone());
            let addr = state.config.bind_addr.clone();
            let listener = tokio::net::TcpListener::bind(&addr).await?;
            tracing::info!("listening on http://{addr} (docs at /docs)");
            // Connection info gives the rate limiter the client's address.
            let service = app(state).into_make_service_with_connect_info::<SocketAddr>();
            axum::serve(listener, service).with_graceful_shutdown(shutdown()).await?;
            tracing::info!("stopped");
        }
        Some("seed") => {
            let path = args.get(1).cloned().unwrap_or_else(|| "seed/puzzles.json".into());
            let n = seed::run(&state, &path).await?;
            tracing::info!("seeded {n} puzzles from {path}");
        }
        Some("migrate") => tracing::info!("migrations applied"),
        Some("backup") => {
            // `backup` uses BACKUP_DIR; `backup DIR` writes a dated file there;
            // `backup FILE.db` writes exactly that file.
            let target = args.get(1).map(PathBuf::from).or_else(|| state.config.backup_dir.clone());
            let Some(target) = target else {
                anyhow::bail!("usage: crossword-server backup <dir or file.db> (or set BACKUP_DIR)");
            };
            let path = if target.extension().is_some_and(|e| e == "db") {
                maintenance::backup_to(&state, &target).await?;
                target
            } else {
                maintenance::backup(&state, &target, state.config.backup_keep).await?
            };
            tracing::info!(path = %path.display(), "database backup written");
        }
        Some(other) => {
            anyhow::bail!("unknown command '{other}' (expected serve, seed [file], migrate, backup [target] or healthcheck)")
        }
    }
    Ok(())
}

/// Waits for Ctrl+C or SIGTERM (what `docker stop` and most process managers send).
async fn shutdown() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        match tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()) {
            Ok(mut sig) => {
                sig.recv().await;
            }
            Err(_) => std::future::pending::<()>().await,
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();
    tokio::select! {
        () = ctrl_c => {}
        () = terminate => {}
    }
    tracing::info!("shutting down: finishing open requests");
}

/// Exits 0 when `GET /health` on this machine answers 200.
async fn healthcheck() -> anyhow::Result<()> {
    let bind = std::env::var("BIND_ADDR").unwrap_or_else(|_| "0.0.0.0:8080".into());
    let port = bind.rsplit(':').next().unwrap_or("8080");
    let url = format!("http://127.0.0.1:{port}/health");
    let res = reqwest::Client::builder().timeout(Duration::from_secs(3)).build()?.get(&url).send().await?;
    if !res.status().is_success() {
        anyhow::bail!("{url} answered {}", res.status());
    }
    Ok(())
}
