mod common;

use axum::http::{header, Method, StatusCode};
use common::{token_in, TestApp, TODAY_ID};
use crossword_server::{db, maintenance, Config};
use serde_json::json;

#[tokio::test]
async fn register_sends_verification_and_link_confirms_email() {
    let app = TestApp::new().await;
    let reg = app.register("new@example.com").await;
    assert_eq!(reg["user"]["emailVerified"], false);

    let email = app.email(1).await;
    assert_eq!(email.to, "new@example.com");
    assert!(email.body.contains("https://crossword.test/account/verify-email?token="), "{}", email.body);

    // The emailed link opens a server page.
    let page = app.get_page(&format!("/account/verify-email?token={}", token_in(&email))).await;
    assert_eq!(page.status, StatusCode::OK);
    assert!(page.body.contains("Email confirmed"), "{}", page.body);

    let (_, me) = app.call(Method::GET, "/v1/auth/me", reg["accessToken"].as_str(), None).await;
    assert_eq!(me["emailVerified"], true);

    // Tokens are single use.
    let (status, _) = app
        .call(Method::POST, "/v1/auth/email/verify", None, Some(json!({ "token": token_in(&email) })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    // Already verified: resend sends nothing.
    let (status, _) = app.call(Method::POST, "/v1/auth/email/resend", reg["accessToken"].as_str(), None).await;
    assert_eq!(status, StatusCode::ACCEPTED);
    assert_eq!(app.email_count().await, 1);
}

#[tokio::test]
async fn password_reset_flow() {
    let app = TestApp::new().await;
    let reg = app.register("forgetful@example.com").await;
    app.email(1).await; // verification

    // Unknown emails get the same answer and no email.
    let (status, _) = app
        .call(Method::POST, "/v1/auth/password/forgot", None, Some(json!({ "email": "nobody@example.com" })))
        .await;
    assert_eq!(status, StatusCode::ACCEPTED);
    assert_eq!(app.email_count().await, 1);

    let (status, _) = app
        .call(Method::POST, "/v1/auth/password/forgot", None, Some(json!({ "email": "Forgetful@Example.com" })))
        .await;
    assert_eq!(status, StatusCode::ACCEPTED);
    let email = app.email(2).await;
    assert!(email.body.contains("/account/reset-password?token="));
    let token = token_in(&email);

    let (status, _) = app
        .call(Method::POST, "/v1/auth/password/reset", None, Some(json!({ "token": token, "password": "short" })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    // The web form shows the reset form and rejects mismatched passwords.
    let form = app.get_page(&format!("/account/reset-password?token={token}")).await;
    assert!(form.body.contains(r#"name="token""#));
    let mismatch = app
        .post_form("/account/reset-password", &[("token", &token), ("password", "new-password-1"), ("confirm", "x")])
        .await;
    assert!(mismatch.body.contains("don&#39;t match"), "{}", mismatch.body);

    let done = app
        .post_form(
            "/account/reset-password",
            &[("token", &token), ("password", "new-password-1"), ("confirm", "new-password-1")],
        )
        .await;
    assert!(done.body.contains("Password changed"), "{}", done.body);

    // Every session was revoked, the old password is gone, the email counts as verified.
    let (status, _) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": reg["refreshToken"] })))
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(app.login("forgetful@example.com", "password123").await.0, StatusCode::UNAUTHORIZED);
    let (status, session) = app.login("forgetful@example.com", "new-password-1").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(session["user"]["emailVerified"], true);

    // The link works once.
    let (status, _) = app
        .call(Method::POST, "/v1/auth/password/reset", None, Some(json!({ "token": token, "password": "another-pass" })))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn change_password_logs_out_other_devices() {
    let app = TestApp::new().await;
    let reg = app.register("changer@example.com").await;
    let token = reg["accessToken"].as_str();

    let (status, _) = app
        .call(
            Method::POST,
            "/v1/auth/password/change",
            token,
            Some(json!({ "currentPassword": "wrong-password", "newPassword": "new-password-1" })),
        )
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let (status, session) = app
        .call(
            Method::POST,
            "/v1/auth/password/change",
            token,
            Some(json!({ "currentPassword": "password123", "newPassword": "new-password-1" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{session}");
    let (status, _) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": reg["refreshToken"] })))
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let (status, _) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": session["refreshToken"] })))
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn delete_account_removes_user_and_data() {
    let app = TestApp::new().await;
    let reg = app.register("leaver@example.com").await;
    let token = reg["accessToken"].as_str();
    let (status, _) = app
        .call(
            Method::PUT,
            &format!("/v1/progress/{TODAY_ID}"),
            token,
            Some(json!({ "state": { "letters": [] }, "timeSeconds": 5, "hintsUsed": 0, "completed": false,
                         "updatedAt": "2026-01-01T00:00:00.000Z" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);

    let (status, _) = app.call(Method::DELETE, "/v1/auth/me", token, Some(json!({ "password": "nope-nope" }))).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let (status, _) = app.call(Method::DELETE, "/v1/auth/me", token, Some(json!({ "password": "password123" }))).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    // The access token stops working at once, and nothing is left.
    let (status, _) = app.call(Method::GET, "/v1/auth/me", token, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(app.login("leaver@example.com", "password123").await.0, StatusCode::UNAUTHORIZED);
    for table in ["progress", "refresh_tokens", "user_tokens", "streaks"] {
        let n: i64 = sqlx::query_scalar(&format!("SELECT COUNT(*) FROM {table} WHERE user_id = $1"))
            .bind(reg["user"]["id"].as_str().unwrap())
            .fetch_one(&app.state.db)
            .await
            .unwrap();
        assert_eq!(n, 0, "{table}");
    }

    // The email is free again.
    app.register("leaver@example.com").await;
}

#[tokio::test]
async fn delete_account_web_page() {
    let app = TestApp::new().await;
    app.register("web@example.com").await;
    let form = app.get_page("/account/delete").await;
    assert!(form.body.contains("Delete your account"));

    let unconfirmed =
        app.post_form("/account/delete", &[("email", "web@example.com"), ("password", "password123")]).await;
    assert!(unconfirmed.body.contains("Tick the box"));
    let wrong = app
        .post_form("/account/delete", &[("email", "web@example.com"), ("password", "bad-password"), ("confirm", "yes")])
        .await;
    assert!(wrong.body.contains("incorrect"), "{}", wrong.body);
    let admin = app
        .post_form("/account/delete", &[("email", "admin@example.com"), ("password", "admin-password"), ("confirm", "yes")])
        .await;
    assert!(admin.body.contains("Admin accounts"), "{}", admin.body);

    let done = app
        .post_form("/account/delete", &[("email", "web@example.com"), ("password", "password123"), ("confirm", "yes")])
        .await;
    assert!(done.body.contains("Account deleted"), "{}", done.body);
    assert_eq!(app.login("web@example.com", "password123").await.0, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn admin_cannot_delete_itself_and_demotion_applies_at_once() {
    let app = TestApp::new().await;
    let admin = app.admin_token().await;
    let (status, _) =
        app.call(Method::DELETE, "/v1/auth/me", Some(&admin), Some(json!({ "password": "admin-password" }))).await;
    assert_eq!(status, StatusCode::CONFLICT);

    sqlx::query("UPDATE users SET role = 'player' WHERE email = 'admin@example.com'")
        .execute(&app.state.db)
        .await
        .unwrap();
    let (status, _) = app.call(Method::GET, "/v1/admin/analytics", Some(&admin), None).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn ensure_admin_keeps_changed_password_and_blocks_preregistration() {
    let app = TestApp::new().await;
    let mut config = Config::for_tests();

    // Someone registered the future admin address first: promotion replaces their password.
    let squatter = app.register("boss@example.com").await;
    config.admin_email = Some("boss@example.com".into());
    config.admin_password = Some("boss-password-1".into());
    db::ensure_admin(&app.state.db, &config).await.unwrap();
    assert_eq!(app.login("boss@example.com", "password123").await.0, StatusCode::UNAUTHORIZED);
    let (status, _) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": squatter["refreshToken"] })))
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let (status, session) = app.login("boss@example.com", "boss-password-1").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(session["user"]["role"], "admin");

    // The admin changes the password; a restart keeps it.
    let (status, _) = app
        .call(
            Method::POST,
            "/v1/auth/password/change",
            session["accessToken"].as_str(),
            Some(json!({ "currentPassword": "boss-password-1", "newPassword": "changed-in-app" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    db::ensure_admin(&app.state.db, &config).await.unwrap();
    assert_eq!(app.login("boss@example.com", "changed-in-app").await.0, StatusCode::OK);

    // ADMIN_RESET_PASSWORD re-applies the configured one.
    config.admin_reset_password = true;
    db::ensure_admin(&app.state.db, &config).await.unwrap();
    assert_eq!(app.login("boss@example.com", "boss-password-1").await.0, StatusCode::OK);
}

#[tokio::test]
async fn auth_endpoints_are_rate_limited() {
    let mut config = Config::for_tests();
    config.auth_rate_limit_per_minute = 3;
    let app = TestApp::with_config(config).await;
    for _ in 0..3 {
        assert_eq!(app.login("x@example.com", "whatever-pass").await.0, StatusCode::UNAUTHORIZED);
    }
    let req = axum::http::Request::builder()
        .method(Method::POST)
        .uri("/v1/auth/login")
        .header(header::CONTENT_TYPE, "application/json")
        .body(axum::body::Body::from(json!({ "email": "x@example.com", "password": "whatever-pass" }).to_string()))
        .unwrap();
    let res = app.request(req).await;
    assert_eq!(res.status, StatusCode::TOO_MANY_REQUESTS);
    let wait: u64 = res.headers[header::RETRY_AFTER].to_str().unwrap().parse().unwrap();
    assert!((1..=20).contains(&wait), "{wait}");

    // Other endpoints aren't limited.
    let (status, _) = app.call(Method::GET, "/v1/puzzles/today", None, None).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn privacy_page_health_and_security_headers() {
    let app = TestApp::new().await;
    let page = app.get_page("/privacy").await;
    assert_eq!(page.status, StatusCode::OK);
    assert!(page.body.contains("privacy@crossword.test"));
    assert!(page.body.contains("Test Operator"));
    assert!(page.body.contains("/account/delete"));
    assert_eq!(page.headers["x-content-type-options"], "nosniff");
    assert_eq!(page.headers["x-frame-options"], "DENY");
    assert!(page.headers.contains_key("x-request-id"));
    // PUBLIC_URL is https in the test config.
    assert!(page.headers.contains_key(header::STRICT_TRANSPORT_SECURITY));

    let health = app.get_page("/health").await;
    assert_eq!(health.status, StatusCode::OK);
}

#[tokio::test]
async fn cleanup_removes_expired_tokens() {
    let app = TestApp::new().await;
    let reg = app.register("old@example.com").await;
    app.email(1).await;
    let user_id = reg["user"]["id"].as_str().unwrap();
    sqlx::query("UPDATE refresh_tokens SET expires_at = '2000-01-01T00:00:00.000Z' WHERE user_id = $1")
        .bind(user_id)
        .execute(&app.state.db)
        .await
        .unwrap();
    sqlx::query("UPDATE user_tokens SET expires_at = '2000-01-01T00:00:00.000Z' WHERE user_id = $1")
        .bind(user_id)
        .execute(&app.state.db)
        .await
        .unwrap();
    assert_eq!(maintenance::cleanup(&app.state).await.unwrap(), 2);
    let (status, _) = app
        .call(Method::POST, "/v1/auth/refresh", None, Some(json!({ "refreshToken": reg["refreshToken"] })))
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn backups_are_written_and_pruned() {
    let dir = std::env::temp_dir().join(format!("crossword-backup-test-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut config = Config::for_tests();
    config.database_url = format!("sqlite://{}?mode=rwc", dir.join("live.db").display());
    let app = TestApp::with_config(config).await;

    let backups = dir.join("backups");
    let mut written = Vec::new();
    for _ in 0..3 {
        written.push(maintenance::backup(&app.state, &backups, 2).await.unwrap());
        // Names have one-second resolution.
        tokio::time::sleep(std::time::Duration::from_millis(1100)).await;
    }
    let mut left: Vec<_> = std::fs::read_dir(&backups).unwrap().map(|e| e.unwrap().path()).collect();
    left.sort();
    assert_eq!(left, written[1..]);

    // A backup is a working database with the same puzzles.
    let copy = db::connect(&format!("sqlite://{}", written[2].display())).await.unwrap();
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM puzzles").fetch_one(&copy).await.unwrap();
    assert_eq!(n, 6);
    std::fs::remove_dir_all(&dir).ok();
}
