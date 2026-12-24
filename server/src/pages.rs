//! Small server-rendered pages that work without the app: the privacy
//! policy and the pages that emailed links open (confirm email, reset
//! password), plus a web form to delete an account, which app stores ask for.

use axum::{
    extract::{Query, State},
    middleware,
    response::Html,
    routing::get,
    Form, Router,
};
use serde::Deserialize;

use crate::{
    error::AppError,
    ratelimit,
    routes::auth::{authenticate, delete_user, request_password_reset, reset_password, verify_email},
    AppState,
};

/// Date the privacy policy text last changed.
const POLICY_UPDATED: &str = "24 December 2026";

pub fn router(state: AppState) -> Router<AppState> {
    let limited = Router::new()
        .route("/account/reset-password", axum::routing::post(reset_password_submit))
        .route("/account/forgot-password", axum::routing::post(forgot_password_submit))
        .route("/account/delete", axum::routing::post(delete_submit))
        .route_layer(middleware::from_fn_with_state(state, ratelimit::limit));
    Router::new()
        .route("/privacy", get(privacy))
        .route("/account/verify-email", get(verify_email_page))
        .route("/account/reset-password", get(reset_password_form))
        .route("/account/forgot-password", get(forgot_password_form))
        .route("/account/delete", get(delete_form))
        .merge(limited)
}

pub fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

fn page(title: &str, body: &str) -> Html<String> {
    Html(format!(
        r#"<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>{title} · Crossword Daily</title>
<style>
body {{ font: 16px/1.55 system-ui, -apple-system, "Segoe UI", sans-serif; color: #121212; margin: 0; background: #fff; }}
main {{ max-width: 40rem; margin: 0 auto; padding: 2.5rem 1.25rem 4rem; }}
h1 {{ font: 700 2rem/1.2 Georgia, "Times New Roman", serif; margin: 0 0 1rem; }}
h2 {{ font-size: 1.1rem; margin: 2rem 0 .5rem; }}
label {{ display: block; margin: 1rem 0 .25rem; font-weight: 600; }}
input[type=email], input[type=password] {{ width: 100%; box-sizing: border-box; padding: .6rem .7rem; font: inherit; border: 1px solid #959595; border-radius: 4px; }}
button {{ margin-top: 1.25rem; padding: .65rem 1.4rem; font: inherit; font-weight: 600; color: #fff; background: #121212; border: 0; border-radius: 999px; cursor: pointer; }}
button.danger {{ background: #b3261e; }}
.note {{ color: #555; font-size: .92rem; }}
.error {{ color: #b3261e; }}
.check {{ display: flex; gap: .5rem; align-items: flex-start; font-weight: 400; }}
</style></head>
<body><main><h1>{title}</h1>
{body}
</main></body></html>"#,
        title = escape(title),
    ))
}

fn message(title: &str, text: &str) -> Html<String> {
    page(title, &format!("<p>{}</p>", escape(text)))
}

fn error_text(err: &AppError) -> String {
    match err {
        AppError::Internal(_) => "Something went wrong on the server. Please try again later.".into(),
        other => {
            let text = other.to_string();
            let mut chars = text.chars();
            chars.next().map(|c| c.to_uppercase().chain(chars).collect()).unwrap_or_default()
        }
    }
}

// ---------- privacy policy ----------

async fn privacy(State(state): State<AppState>) -> Html<String> {
    let c = &state.config;
    let operator = escape(&c.operator_name);
    let contact = match &c.contact_email {
        Some(email) => format!(r#"<a href="mailto:{0}">{0}</a>"#, escape(email)),
        None => "the contact address published by the operator".into(),
    };
    let backups = match &c.backup_dir {
        Some(_) => {
            let days = (c.backup_interval_hours * c.backup_keep as u64).div_ceil(24);
            format!(
                "Backups of the database are kept for up to {days} day{s}. Deleted data disappears from \
                 backups when the oldest backup that holds it is replaced.",
                s = if days == 1 { "" } else { "s" }
            )
        }
        None => "No database backups other than those described by the operator are kept.".into(),
    };
    let body = format!(
        r#"<p class="note">Last updated {POLICY_UPDATED}</p>
<p>This policy explains what Crossword Daily stores about you and why. The service is run by {operator}
(“we”). Questions and requests: {contact}.</p>

<h2>Playing as a guest</h2>
<p>Without an account, your progress, streak and the puzzles you open are stored only on your device.
We don't receive them.</p>

<h2>What we store when you create an account</h2>
<ul>
<li><strong>Account details:</strong> your email address, display name, a one-way hash of your password
(we never store the password itself), and when you signed up and confirmed your email.</li>
<li><strong>Puzzle progress:</strong> for each puzzle you play, the letters you entered, your time, how many
hints you used, whether you solved it and when. We also store your streak.</li>
<li><strong>Sign-in sessions:</strong> hashed tokens that keep you logged in on each device.</li>
<li><strong>Email links:</strong> hashed one-time tokens for confirming your email and resetting your
password. They expire after 3 days and 1 hour respectively.</li>
</ul>
<p>We use this data only to run the service: to sign you in, sync your progress between devices, count
streaks and show your statistics. The admin panel shows only totals, such as the number of players,
plays and solves, not individual players' progress.</p>

<h2>What we don't do</h2>
<p>There are no ads, no analytics or tracking tools, and we don't sell or share your data for
marketing.</p>

<h2>Technical data</h2>
<ul>
<li>The server logs each request's method, path, status and duration to keep the service running.
These logs don't contain your password or puzzle answers.</li>
<li>To slow down password guessing, the server keeps your IP address in memory for a few minutes after
you log in, register, reset a password or delete an account. It isn't written to the database.</li>
<li>The app downloads its fonts from Google Fonts, so Google receives your IP address when the
fonts are first loaded. See <a href="https://policies.google.com/privacy">Google's privacy policy</a>.</li>
</ul>

<h2>Service providers</h2>
<p>Our hosting provider stores the server and its database. Our email provider receives your email
address and the text of the emails we send you (confirmation and password reset only).</p>

<h2>On your device</h2>
<p>The app stores your sign-in tokens in your device's secure storage, and keeps your progress and the
puzzles you've opened so you can play offline.</p>

<h2>How long we keep it</h2>
<p>We keep your account and progress until you delete your account. Expired sign-in sessions and email
links are removed automatically. {backups}</p>

<h2>Deleting your account</h2>
<p>You can delete your account at any time in the app (<em>Account → Delete account</em>) or on the
<a href="/account/delete">account deletion page</a>. This removes your account, progress, streak and
sessions immediately. You can also email {contact} to ask for a copy of your data or for its
deletion.</p>

<h2>Changes</h2>
<p>If this policy changes, we'll update the date at the top of this page.</p>"#
    );
    page("Privacy policy", &body)
}

// ---------- email confirmation ----------

#[derive(Deserialize)]
struct TokenQuery {
    #[serde(default)]
    token: String,
}

async fn verify_email_page(State(state): State<AppState>, Query(q): Query<TokenQuery>) -> Html<String> {
    match verify_email(&state, &q.token).await {
        Ok(()) => message("Email confirmed", "Thanks! Your email address is confirmed. You can close this page."),
        Err(e) => message("Link not valid", &error_text(&e)),
    }
}

// ---------- password reset ----------

fn reset_form(token: &str, error: Option<&str>) -> Html<String> {
    let error = error.map(|e| format!(r#"<p class="error">{}</p>"#, escape(e))).unwrap_or_default();
    page(
        "Choose a new password",
        &format!(
            r#"{error}<form method="post" action="/account/reset-password">
<input type="hidden" name="token" value="{token}">
<label for="password">New password</label>
<input id="password" name="password" type="password" minlength="8" maxlength="128" autocomplete="new-password" required>
<label for="confirm">Repeat the new password</label>
<input id="confirm" name="confirm" type="password" minlength="8" maxlength="128" autocomplete="new-password" required>
<button type="submit">Save password</button>
<p class="note">You'll be logged out on every device. Log in again with the new password.</p>
</form>"#,
            token = escape(token),
        ),
    )
}

async fn reset_password_form(Query(q): Query<TokenQuery>) -> Html<String> {
    if q.token.is_empty() {
        return message("Link not valid", "This reset link is incomplete. Open the link from the email again.");
    }
    reset_form(&q.token, None)
}

#[derive(Deserialize)]
struct ResetForm {
    token: String,
    password: String,
    confirm: String,
}

async fn reset_password_submit(State(state): State<AppState>, Form(f): Form<ResetForm>) -> Html<String> {
    if f.password != f.confirm {
        return reset_form(&f.token, Some("The two passwords don't match."));
    }
    match reset_password(&state, &f.token, &f.password).await {
        Ok(()) => message("Password changed", "Your new password is saved. Log in with it in the app."),
        Err(e @ AppError::BadRequest(_)) if e.to_string().starts_with("password") => {
            reset_form(&f.token, Some(&error_text(&e)))
        }
        Err(e) => message("Password not changed", &error_text(&e)),
    }
}

fn forgot_form() -> Html<String> {
    page(
        "Reset your password",
        r#"<form method="post" action="/account/forgot-password">
<label for="email">Email</label>
<input id="email" name="email" type="email" autocomplete="email" required>
<button type="submit">Send reset link</button>
</form>"#,
    )
}

async fn forgot_password_form() -> Html<String> {
    forgot_form()
}

#[derive(Deserialize)]
struct ForgotForm {
    email: String,
}

async fn forgot_password_submit(State(state): State<AppState>, Form(f): Form<ForgotForm>) -> Html<String> {
    match request_password_reset(&state, &f.email).await {
        Ok(()) => message(
            "Check your email",
            "If an account uses that address, we've sent it a link to reset the password. The link works for 1 hour.",
        ),
        Err(e) => message("Something went wrong", &error_text(&e)),
    }
}

// ---------- account deletion ----------

fn delete_page(error: Option<&str>) -> Html<String> {
    let error = error.map(|e| format!(r#"<p class="error">{}</p>"#, escape(e))).unwrap_or_default();
    page(
        "Delete your account",
        &format!(
            r#"<p>This permanently deletes your Crossword Daily account, your progress, streak and statistics,
and logs you out everywhere. It can't be undone. Progress saved on your devices as a guest stays there.</p>
{error}<form method="post" action="/account/delete">
<label for="email">Email</label>
<input id="email" name="email" type="email" autocomplete="email" required>
<label for="password">Password</label>
<input id="password" name="password" type="password" autocomplete="current-password" required>
<label class="check"><input type="checkbox" name="confirm" value="yes" required>
I understand that my account and its data will be deleted permanently.</label>
<button class="danger" type="submit">Delete my account</button>
</form>
<p class="note">Forgot your password? <a href="/account/forgot-password">Reset it</a> first.</p>"#
        ),
    )
}

async fn delete_form() -> Html<String> {
    delete_page(None)
}

#[derive(Deserialize)]
struct DeleteForm {
    email: String,
    password: String,
    #[serde(default)]
    confirm: String,
}

async fn delete_submit(State(state): State<AppState>, Form(f): Form<DeleteForm>) -> Html<String> {
    if f.confirm != "yes" {
        return delete_page(Some("Tick the box to confirm."));
    }
    let result = async {
        let user = authenticate(&state, &f.email, &f.password).await?;
        delete_user(&state, &user).await
    }
    .await;
    match result {
        Ok(()) => message("Account deleted", "Your account and its data have been deleted."),
        Err(e @ (AppError::InvalidCredentials(_) | AppError::Conflict(_))) => delete_page(Some(&error_text(&e))),
        Err(e) => message("Account not deleted", &error_text(&e)),
    }
}
