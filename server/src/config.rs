use std::{env, path::PathBuf};

use anyhow::{bail, Context};
use chrono::NaiveDate;
use chrono_tz::Tz;

/// Placeholder values from `.env.example`. Starting with one of them is
/// allowed, but logged as a warning.
const EXAMPLE_SECRETS: &[&str] = &["change-me-to-a-long-random-string", "change-me-admin", "change-me"];

#[derive(Clone, Debug)]
pub struct Config {
    pub database_url: String,
    pub jwt_secret: String,
    pub admin_email: Option<String>,
    pub admin_password: Option<String>,
    /// Re-apply `ADMIN_PASSWORD` to an existing admin account on start.
    pub admin_reset_password: bool,
    pub bind_addr: String,
    /// Timezone used to decide which puzzle is "today" and to count streak days.
    pub timezone: Tz,
    pub cors_origins: Vec<String>,
    pub access_token_ttl_minutes: i64,
    pub refresh_token_ttl_days: i64,
    pub wordlist_path: Option<String>,
    /// Folder with the built web app (`flutter build web`), served at `/`.
    pub web_dir: Option<String>,
    /// Public base URL of this server, without a trailing slash. Used in
    /// links sent by email and to decide whether to send HSTS.
    pub public_url: String,
    /// `smtp://` or `smtps://` URL. Without it, emails are written to the log.
    pub smtp_url: Option<String>,
    pub mail_from: String,
    /// Shown on the privacy policy page.
    pub operator_name: String,
    pub contact_email: Option<String>,
    /// Requests per minute per client IP on the login, register, password
    /// and account-deletion endpoints.
    pub auth_rate_limit_per_minute: u32,
    /// Take the client IP from `X-Forwarded-For` (set by a reverse proxy).
    pub trust_proxy_headers: bool,
    /// Folder for periodic SQLite snapshots. Unset disables them.
    pub backup_dir: Option<PathBuf>,
    pub backup_interval_hours: u64,
    pub backup_keep: usize,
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
        let bind_addr = env::var("BIND_ADDR").unwrap_or_else(|_| "0.0.0.0:8080".into());
        let public_url = non_empty("PUBLIC_URL")
            .map(|u| u.trim_end_matches('/').to_string())
            .unwrap_or_else(|| format!("http://localhost:{}", bind_addr.rsplit(':').next().unwrap_or("8080")));
        let smtp_url = non_empty("SMTP_URL");
        let mail_from = non_empty("MAIL_FROM").unwrap_or_else(|| "Crossword Daily <no-reply@localhost>".into());
        if smtp_url.is_some() && non_empty("PUBLIC_URL").is_none() {
            bail!("PUBLIC_URL must be set when SMTP_URL is set, so emailed links point at this server");
        }
        let config = Self {
            database_url: env::var("DATABASE_URL").unwrap_or_else(|_| "sqlite://crossword.db?mode=rwc".into()),
            jwt_secret,
            admin_email: non_empty("ADMIN_EMAIL"),
            admin_password: non_empty("ADMIN_PASSWORD"),
            admin_reset_password: flag("ADMIN_RESET_PASSWORD"),
            bind_addr,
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
            public_url,
            smtp_url,
            mail_from,
            operator_name: non_empty("OPERATOR_NAME").unwrap_or_else(|| "the operator of this Crossword Daily server".into()),
            contact_email: non_empty("CONTACT_EMAIL"),
            auth_rate_limit_per_minute: parse_or("AUTH_RATE_LIMIT_PER_MINUTE", 20)?,
            trust_proxy_headers: flag("TRUST_PROXY_HEADERS"),
            backup_dir: non_empty("BACKUP_DIR").map(PathBuf::from),
            backup_interval_hours: parse_or("BACKUP_INTERVAL_HOURS", 24)?,
            backup_keep: parse_or("BACKUP_KEEP", 14)?,
        };
        if config.auth_rate_limit_per_minute == 0 {
            bail!("AUTH_RATE_LIMIT_PER_MINUTE must be at least 1");
        }
        if config.backup_interval_hours == 0 || config.backup_keep == 0 {
            bail!("BACKUP_INTERVAL_HOURS and BACKUP_KEEP must be at least 1");
        }
        config.warn_about_weak_settings();
        Ok(config)
    }

    fn warn_about_weak_settings(&self) {
        if EXAMPLE_SECRETS.contains(&self.jwt_secret.as_str()) {
            tracing::warn!("JWT_SECRET is the example value; generate one with `openssl rand -hex 32`");
        }
        if let Some(pw) = &self.admin_password {
            if EXAMPLE_SECRETS.contains(&pw.as_str()) || pw.chars().count() < 12 {
                tracing::warn!("ADMIN_PASSWORD is the example value or shorter than 12 characters");
            }
        }
        if self.cors_origins.iter().any(|o| o == "*") {
            tracing::warn!("CORS_ORIGINS allows every origin; set it to your site's origin in production");
        }
        if self.smtp_url.is_none() {
            tracing::warn!("SMTP_URL is not set: verification and password-reset emails are only written to the log");
        }
        if self.contact_email.is_none() {
            tracing::warn!("CONTACT_EMAIL is not set: the privacy policy has no contact address");
        }
    }

    /// Configuration for tests: in-memory database, fixed secret.
    pub fn for_tests() -> Self {
        Self {
            database_url: "sqlite::memory:".into(),
            jwt_secret: "test-secret-test-secret".into(),
            admin_email: Some("admin@example.com".into()),
            admin_password: Some("admin-password".into()),
            admin_reset_password: false,
            bind_addr: "127.0.0.1:0".into(),
            timezone: chrono_tz::UTC,
            cors_origins: vec!["*".into()],
            access_token_ttl_minutes: 15,
            refresh_token_ttl_days: 30,
            wordlist_path: None,
            web_dir: None,
            public_url: "https://crossword.test".into(),
            smtp_url: None,
            mail_from: "Crossword Daily <no-reply@crossword.test>".into(),
            operator_name: "Test Operator".into(),
            contact_email: Some("privacy@crossword.test".into()),
            auth_rate_limit_per_minute: 1000,
            trust_proxy_headers: false,
            backup_dir: None,
            backup_interval_hours: 24,
            backup_keep: 14,
        }
    }

    /// Today's date in the configured puzzle timezone.
    pub fn today(&self) -> NaiveDate {
        chrono::Utc::now().with_timezone(&self.timezone).date_naive()
    }

    pub fn is_https(&self) -> bool {
        self.public_url.starts_with("https://")
    }
}

fn non_empty(key: &str) -> Option<String> {
    env::var(key).ok().filter(|v| !v.trim().is_empty())
}

fn flag(key: &str) -> bool {
    env::var(key).is_ok_and(|v| v == "1" || v.eq_ignore_ascii_case("true"))
}

fn parse_or<T: std::str::FromStr>(key: &str, default: T) -> anyhow::Result<T> {
    match env::var(key) {
        Ok(v) if !v.trim().is_empty() => v.trim().parse().ok().with_context(|| format!("{key} must be a whole number")),
        _ => Ok(default),
    }
}
