//! Shared harness for the HTTP integration tests.
#![allow(dead_code)]

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use axum::{
    body::Body,
    http::{header, HeaderMap, Method, Request, StatusCode},
    Router,
};
use crossword_server::{app, mail::Email, mail::Mailer, seed, AppState, Config};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use tower::ServiceExt;

pub const SEED: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/seed/puzzles.json");
pub const TODAY_ID: &str = "6f1c2a8e-0006-4a51-9a0b-5d1f7c3e0006";
pub const TODAY_GRID: [&str; 5] = ["#FEED", "BLADE", "LOGIN", "ERECT", "WART#"];

pub struct TestApp {
    pub router: Router,
    pub state: AppState,
    pub sent: Arc<Mutex<Vec<Email>>>,
}

pub struct RawResponse {
    pub status: StatusCode,
    pub headers: HeaderMap,
    pub body: String,
}

impl TestApp {
    pub async fn new() -> Self {
        Self::with_config(Config::for_tests()).await
    }

    pub async fn with_config(config: Config) -> Self {
        let sent = Arc::new(Mutex::new(Vec::new()));
        let state = AppState::init_with_mailer(config, Mailer::Memory(sent.clone())).await.unwrap();
        seed::run(&state, SEED).await.unwrap();
        TestApp { router: app(state.clone()), state, sent }
    }

    pub async fn request(&self, req: Request<Body>) -> RawResponse {
        let res = self.router.clone().oneshot(req).await.unwrap();
        let status = res.status();
        let headers = res.headers().clone();
        let bytes = res.into_body().collect().await.unwrap().to_bytes();
        RawResponse { status, headers, body: String::from_utf8_lossy(&bytes).into_owned() }
    }

    pub async fn call(&self, method: Method, uri: &str, token: Option<&str>, body: Option<Value>) -> (StatusCode, Value) {
        let mut req = Request::builder().method(method).uri(uri);
        if let Some(t) = token {
            req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        let req = match body {
            Some(b) => req.header(header::CONTENT_TYPE, "application/json").body(Body::from(b.to_string())),
            None => req.body(Body::empty()),
        }
        .unwrap();
        let res = self.request(req).await;
        let value = if res.body.is_empty() { Value::Null } else { serde_json::from_str(&res.body).unwrap() };
        (res.status, value)
    }

    pub async fn get_page(&self, uri: &str) -> RawResponse {
        self.request(Request::builder().uri(uri).body(Body::empty()).unwrap()).await
    }

    pub async fn post_form(&self, uri: &str, form: &[(&str, &str)]) -> RawResponse {
        let body: String = form
            .iter()
            .map(|(k, v)| format!("{}={}", urlencode(k), urlencode(v)))
            .collect::<Vec<_>>()
            .join("&");
        let req = Request::builder()
            .method(Method::POST)
            .uri(uri)
            .header(header::CONTENT_TYPE, "application/x-www-form-urlencoded")
            .body(Body::from(body))
            .unwrap();
        self.request(req).await
    }

    pub async fn register(&self, email: &str) -> Value {
        let (status, body) = self
            .call(Method::POST, "/v1/auth/register", None, Some(json!({ "email": email, "password": "password123" })))
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    pub async fn login(&self, email: &str, password: &str) -> (StatusCode, Value) {
        self.call(Method::POST, "/v1/auth/login", None, Some(json!({ "email": email, "password": password }))).await
    }

    pub async fn admin_token(&self) -> String {
        let (status, body) = self.login("admin@example.com", "admin-password").await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["accessToken"].as_str().unwrap().to_string()
    }

    /// Waits for the background mail task to deliver the `n`th email (1-based).
    pub async fn email(&self, n: usize) -> Email {
        for _ in 0..200 {
            if let Some(email) = self.sent.lock().unwrap().get(n - 1) {
                return email.clone();
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        panic!("email {n} was not sent; sent: {:?}", self.sent.lock().unwrap());
    }

    pub async fn email_count(&self) -> usize {
        // Let spawned mail tasks run first.
        tokio::time::sleep(Duration::from_millis(50)).await;
        self.sent.lock().unwrap().len()
    }
}

/// The `token` query value of the first link in an email.
pub fn token_in(email: &Email) -> String {
    let start = email.body.find("token=").expect("no token link in email") + "token=".len();
    email.body[start..].chars().take_while(|c| c.is_ascii_hexdigit()).collect()
}

fn urlencode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}
