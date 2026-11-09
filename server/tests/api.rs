use axum::{
    body::Body,
    http::{header, Method, Request, StatusCode},
    Router,
};
use crossword_server::{app, puzzle::cell_hash, seed, AppState, Config};
use http_body_util::BodyExt;
use serde_json::{json, Value};
use tower::ServiceExt;

const SEED: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/seed/puzzles.json");
const TODAY_ID: &str = "6f1c2a8e-0006-4a51-9a0b-5d1f7c3e0006";
const TODAY_GRID: [&str; 5] = ["#FEED", "BLADE", "LOGIN", "ERECT", "WART#"];

struct TestApp {
    router: Router,
}

impl TestApp {
    async fn new() -> Self {
        let state = AppState::init(Config::for_tests()).await.unwrap();
        seed::run(&state, SEED).await.unwrap();
        TestApp { router: app(state) }
    }

    async fn call(&self, method: Method, uri: &str, token: Option<&str>, body: Option<Value>) -> (StatusCode, Value) {
        let mut req = Request::builder().method(method).uri(uri);
        if let Some(t) = token {
            req = req.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        let req = match body {
            Some(b) => req.header(header::CONTENT_TYPE, "application/json").body(Body::from(b.to_string())),
            None => req.body(Body::empty()),
        }
        .unwrap();
        let res = self.router.clone().oneshot(req).await.unwrap();
        let status = res.status();
        let bytes = res.into_body().collect().await.unwrap().to_bytes();
        let value = if bytes.is_empty() { Value::Null } else { serde_json::from_slice(&bytes).unwrap() };
        (status, value)
    }

    async fn register(&self, email: &str) -> Value {
        let (status, body) = self
            .call(Method::POST, "/v1/auth/register", None, Some(json!({ "email": email, "password": "password123" })))
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn admin_token(&self) -> String {
        let (status, body) = self
            .call(
                Method::POST,
                "/v1/auth/login",
                None,
                Some(json!({ "email": "admin@example.com", "password": "admin-password" })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["accessToken"].as_str().unwrap().to_string()
    }
}

fn letters(grid: &[&str]) -> Vec<String> {
    grid.iter()
        .flat_map(|row| row.chars())
        .map(|c| if c == '#' { String::new() } else { c.to_string() })
        .collect()
}

#[tokio::test]
async fn auth_register_login_refresh() {
    let app = TestApp::new().await;
    let reg = app.register("Solver@Example.com").await;
    assert_eq!(reg["user"]["email"], "solver@example.com");
    assert_eq!(reg["user"]["role"], "player");

    let (status, _) = app
        .call(Method::POST, "/v1/auth/register", None, Some(json!({ "email": "solver@example.com", "password": "password123" })))
        .await;
    assert_eq!(status, StatusCode::CONFLICT);

    let (status, _) = app
        .call(Method::POST, "/v1/auth/login", None, Some(json!({ "email": "solver@example.com", "password": "wrong-password" })))
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let refresh = reg["refreshToken"].as_str().unwrap();
    let (status, rotated) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": refresh })))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_ne!(rotated["refreshToken"], reg["refreshToken"]);

    // Refresh tokens are single use.
    let (status, _) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": refresh })))
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let (status, me) = app.call(Method::GET, "/v1/auth/me", rotated["accessToken"].as_str(), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(me["email"], "solver@example.com");
}

#[tokio::test]
async fn public_puzzles_hide_answers() {
    let app = TestApp::new().await;
    let (status, today) = app.call(Method::GET, "/v1/puzzles/today", None, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(today["id"], TODAY_ID);
    assert_eq!(today["layout"], json!(["#....", ".....", ".....", ".....", "....#"]));
    assert!(today.get("grid").is_none());
    let text = today.to_string();
    assert!(!text.contains("LOGIN"), "answers leaked: {text}");

    // Hashes match the documented scheme.
    let salt = today["salt"].as_str().unwrap();
    assert_eq!(today["cellHashes"][1].as_str().unwrap(), cell_hash(salt, 1, 'F'));
    assert!(today["cellHashes"][0].is_null());

    let across = &today["clues"]["across"];
    assert_eq!(across[0]["number"], 1);
    assert_eq!(across[0]["cells"], json!([1, 2, 3, 4]));
    assert_eq!(across[0]["text"], "Social media scroll");

    let (status, list) = app.call(Method::GET, "/v1/puzzles?category=science", None, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(list["total"], 2);

    let (status, list) = app.call(Method::GET, "/v1/puzzles?difficulty=easy", None, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(list["total"], 3);

    let (_, cats) = app.call(Method::GET, "/v1/categories", None, None).await;
    let mini = cats.as_array().unwrap().iter().find(|c| c["slug"] == "mini").unwrap();
    assert_eq!(mini["puzzleCount"], 2);
}

#[tokio::test]
async fn check_and_reveal() {
    let app = TestApp::new().await;
    let (status, body) = app
        .call(
            Method::POST,
            &format!("/v1/puzzles/{TODAY_ID}/check"),
            None,
            Some(json!({ "entries": [{ "index": 1, "letter": "f" }, { "index": 2, "letter": "X" }] })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["results"], json!([{ "index": 1, "correct": true }, { "index": 2, "correct": false }]));

    let (status, body) = app
        .call(Method::POST, &format!("/v1/puzzles/{TODAY_ID}/reveal"), None, Some(json!({ "cells": [10, 11] })))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body["cells"], json!([{ "index": 10, "letter": "L" }, { "index": 11, "letter": "O" }]));

    let (status, _) = app
        .call(Method::POST, &format!("/v1/puzzles/{TODAY_ID}/reveal"), None, Some(json!({ "cells": [0] })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn progress_completion_and_stats() {
    let app = TestApp::new().await;
    let reg = app.register("p@example.com").await;
    let token = reg["accessToken"].as_str();
    let uri = format!("/v1/progress/{TODAY_ID}");

    let mut wrong = letters(&TODAY_GRID);
    wrong[1] = "X".into();
    let (status, _) = app
        .call(
            Method::PUT,
            &uri,
            token,
            Some(json!({ "state": { "letters": wrong }, "timeSeconds": 30, "completed": true, "updatedAt": "2026-01-01T00:00:00Z" })),
        )
        .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);

    let (status, saved) = app
        .call(
            Method::PUT,
            &uri,
            token,
            Some(json!({ "state": { "letters": wrong }, "timeSeconds": 30, "updatedAt": "2026-01-01T00:00:00Z" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(saved["applied"], true);
    assert_eq!(saved["progress"]["completed"], false);

    // Older write is ignored.
    let (_, saved) = app
        .call(
            Method::PUT,
            &uri,
            token,
            Some(json!({ "state": { "letters": [] }, "timeSeconds": 5, "updatedAt": "2025-01-01T00:00:00Z" })),
        )
        .await;
    assert_eq!(saved["applied"], false);
    assert_eq!(saved["progress"]["timeSeconds"], 30);

    let (status, saved) = app
        .call(
            Method::PUT,
            &uri,
            token,
            Some(json!({ "state": { "letters": letters(&TODAY_GRID) }, "timeSeconds": 95, "hintsUsed": 2, "completed": true, "updatedAt": "2026-01-01T00:01:00Z" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{saved}");
    assert_eq!(saved["progress"]["completed"], true);
    assert_eq!(saved["streak"]["currentStreak"], 1);

    let (status, stats) = app.call(Method::GET, "/v1/stats", token, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(stats["puzzlesSolved"], 1);
    assert_eq!(stats["bestTimeSeconds"], 95);
    assert_eq!(stats["currentStreak"], 1);
    let easy = stats["byDifficulty"].as_array().unwrap().iter().find(|d| d["difficulty"] == "easy").unwrap();
    assert_eq!(easy["solved"], 1);
    assert_eq!(easy["available"], 3);

    let (_, list) = app.call(Method::GET, "/v1/progress", token, None).await;
    assert_eq!(list.as_array().unwrap().len(), 1);

    let (status, _) = app.call(Method::GET, "/v1/stats", None, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn admin_is_role_guarded() {
    let app = TestApp::new().await;
    let reg = app.register("player@example.com").await;
    let (status, _) = app.call(Method::GET, "/v1/admin/analytics", reg["accessToken"].as_str(), None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, _) = app.call(Method::GET, "/v1/admin/analytics", None, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let admin = app.admin_token().await;
    let (status, analytics) = app.call(Method::GET, "/v1/admin/analytics", Some(&admin), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(analytics["totals"]["puzzles"], 6);
    assert_eq!(analytics["totals"]["live"], 6);
}

#[tokio::test]
async fn admin_crud_validation_import_export() {
    let app = TestApp::new().await;
    let admin = app.admin_token().await;
    let token = Some(admin.as_str());

    // Incomplete drafts are fine…
    let draft = json!({
        "title": "Draft", "category": "mini", "difficulty": "easy",
        "grid": ["CAT", "A.E", "BEE"], "clues": { "across": [{ "number": 1, "clue": "Pet" }] }
    });
    let (status, created) = app.call(Method::POST, "/v1/admin/puzzles", token, Some(draft.clone())).await;
    assert_eq!(status, StatusCode::CREATED, "{created}");
    let id = created["id"].as_str().unwrap().to_string();
    assert_eq!(created["status"], "draft");

    // …but can't be scheduled until they validate.
    let mut scheduled = draft.clone();
    scheduled["status"] = json!("scheduled");
    scheduled["publishDate"] = json!("2030-01-01");
    let (status, err) = app.call(Method::PUT, &format!("/v1/admin/puzzles/{id}"), token, Some(scheduled)).await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    let codes: Vec<&str> = err["error"]["details"]["report"]["errors"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["code"].as_str().unwrap())
        .collect();
    assert!(codes.contains(&"unfilled_cells") && codes.contains(&"missing_clue"), "{codes:?}");

    // Future scheduled puzzles are hidden from players.
    let full = json!({
        "title": "Future", "category": "mini", "difficulty": "easy", "status": "scheduled", "publishDate": "2099-01-01",
        "grid": ["CAT", "ARE", "BEE"],
        "clues": {
            "across": [{ "number": 1, "clue": "Pet" }, { "number": 4, "clue": "Exist" }, { "number": 5, "clue": "Buzzer" }],
            "down": [{ "number": 1, "clue": "Taxi" }, { "number": 2, "clue": "Era" }, { "number": 3, "clue": "Tee" }]
        }
    });
    let (status, future) = app.call(Method::POST, "/v1/admin/puzzles", token, Some(full)).await;
    assert_eq!(status, StatusCode::CREATED, "{future}");
    let future_id = future["id"].as_str().unwrap();
    let (status, _) = app.call(Method::GET, &format!("/v1/puzzles/{future_id}"), None, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let (status, _) = app.call(Method::GET, &format!("/v1/puzzles/{future_id}"), token, None).await;
    assert_eq!(status, StatusCode::OK, "admins can preview");

    let (status, dup) = app.call(Method::POST, &format!("/v1/admin/puzzles/{future_id}/duplicate"), token, None).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(dup["title"], "Future (copy)");
    assert_eq!(dup["status"], "draft");

    let (status, exported) = app.call(Method::GET, "/v1/admin/puzzles/export?category=mini", token, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(exported.as_array().unwrap().len(), 5);

    // Re-importing the export updates in place.
    let (status, result) = app
        .call(Method::POST, "/v1/admin/puzzles/import", token, Some(json!({ "puzzles": exported })))
        .await;
    assert_eq!(status, StatusCode::OK, "{result}");
    assert_eq!(result["updated"], 5);
    assert_eq!(result["created"], 0);

    // One bad puzzle rejects the whole batch.
    let (status, err) = app
        .call(
            Method::POST,
            "/v1/admin/puzzles/import",
            token,
            Some(json!([draft, { "title": "Bad", "category": "nope", "difficulty": "easy", "grid": ["ABC", "DEF", "GHI"] }])),
        )
        .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(err["error"]["details"]["errors"][0]["index"], 1);

    let (status, _) = app.call(Method::DELETE, &format!("/v1/admin/puzzles/{id}"), token, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, _) = app.call(Method::DELETE, &format!("/v1/admin/puzzles/{id}"), token, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    let (status, words) = app.call(Method::GET, "/v1/admin/words?pattern=L.GIN", token, None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(words["words"].as_array().unwrap().contains(&json!("LOGIN")));

    let (status, report) = app
        .call(Method::POST, "/v1/admin/puzzles/validate", token, Some(json!({ "grid": ["CAT", "ARE", "BEQ"] })))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert!(report["unknownWords"].as_array().unwrap().contains(&json!("BEQ")));
}

#[tokio::test]
async fn openapi_is_served() {
    let app = TestApp::new().await;
    let (status, doc) = app.call(Method::GET, "/openapi.json", None, None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(doc["paths"]["/v1/puzzles/today"].is_object());
    assert!(doc["paths"]["/v1/admin/puzzles/import"].is_object());
}
