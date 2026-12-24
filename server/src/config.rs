use std::env;

use anyhow::{bail, Context};
use chrono::NaiveDate;
use chrono_tz::Tz;

#[derive(Clone, Debug)]
pub struct Config {
    pub database_url: String,
    pub jwt_secret: String,
    pub admin_email: Option<String>,
    pub admin_password: Option<String>,
    pub bind_addr: String,
    /// Timezone used to decide which puzzle is "today" and to count streak days.
    pub timezone: Tz,
    pub cors_origins: Vec<String>,
    pub access_token_ttl_minutes: i64,
    pub refresh_token_ttl_days: i64,
    pub wordlist_path: Option<String>,
    /// Folder with the built web app (`flutter build web`), served at `/`.
    pub web_dir: Option<String>,
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let jwt_secret = env::var("JWT_SECRET").context("JWT_SECRET must be set")?;
        if jwt_secret.len() < 16 {
            bail!("JWT_SECRET must be at least 16 characters");
        }
        let tz_name = env::var("PUZZLE_TIMEZONE").unwrap_or_else(|_| "UTC".into());
        let timezone: Tz = tz_name
            .parse()
            .map_err(|_| anyhow::anyhow!("PUZZLE_TIMEZONE '{tz_name}' is not a valid IANA timezone"))?;
        Ok(Self {
            database_url: env::var("DATABASE_URL")
                .unwrap_or_else(|_| "sqlite://crossword.db?mode=rwc".into()),
            jwt_secret,
            admin_email: non_empty("ADMIN_EMAIL"),
            admin_password: non_empty("ADMIN_PASSWORD"),
            bind_addr: env::var("BIND_ADDR").unwrap_or_else(|_| "0.0.0.0:8080".into()),
            timezone,
            cors_origins: env::var("CORS_ORIGINS")
                .unwrap_or_else(|_| "*".into())
                .split(',')
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect(),
            access_token_ttl_minutes: parse_or("ACCESS_TOKEN_TTL_MINUTES", 15)?,
            refresh_token_ttl_days: parse_or("REFRESH_TOKEN_TTL_DAYS", 30)?,
            wordlist_path: non_empty("WORDLIST_PATH"),
            web_dir: non_empty("WEB_DIR"),
        })
    }

    /// Configuration for tests: in-memory database, fixed secret.
    pub fn for_tests() -> Self {
        Self {
            database_url: "sqlite::memory:".into(),
            jwt_secret: "test-secret-test-secret".into(),
            admin_email: Some("admin@example.com".into()),
            admin_password: Some("admin-password".into()),
            bind_addr: "127.0.0.1:0".into(),
            timezone: chrono_tz::UTC,
            cors_origins: vec!["*".into()],
            access_token_ttl_minutes: 15,
            refresh_token_ttl_days: 30,
            wordlist_path: None,
            web_dir: None,
        }
    }

    /// Today's date in the configured puzzle timezone.
    pub fn today(&self) -> NaiveDate {
        chrono::Utc::now().with_timezone(&self.timezone).date_naive()
    }
}

fn non_empty(key: &str) -> Option<String> {
    env::var(key).ok().filter(|v| !v.trim().is_empty())
}

fn parse_or(key: &str, default: i64) -> anyhow::Result<i64> {
    match env::var(key) {
        Ok(v) => v.parse().with_context(|| format!("{key} must be an integer")),
        Err(_) => Ok(default),
    }
}
