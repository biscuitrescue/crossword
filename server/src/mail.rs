//! Outgoing email: SMTP when `SMTP_URL` is set, otherwise the log.

use std::sync::{Arc, Mutex};

use anyhow::Context;
use lettre::{
    message::{header::ContentType, Mailbox},
    AsyncSmtpTransport, AsyncTransport, Message, Tokio1Executor,
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Email {
    pub to: String,
    pub subject: String,
    pub body: String,
}

#[derive(Clone)]
pub enum Mailer {
    Smtp { transport: AsyncSmtpTransport<Tokio1Executor>, from: Mailbox },
    /// Development: writes each email, links included, to the log.
    Log,
    /// Tests: keeps sent emails in memory.
    Memory(Arc<Mutex<Vec<Email>>>),
}

impl Mailer {
    pub fn from_config(smtp_url: Option<&str>, from: &str) -> anyhow::Result<Self> {
        let Some(url) = smtp_url else { return Ok(Mailer::Log) };
        let transport = AsyncSmtpTransport::<Tokio1Executor>::from_url(url)
            .context("SMTP_URL is not a valid smtp:// or smtps:// URL")?
            .build();
        let from = from.parse().with_context(|| format!("MAIL_FROM '{from}' is not a valid address"))?;
        Ok(Mailer::Smtp { transport, from })
    }

    pub async fn send(&self, email: Email) -> anyhow::Result<()> {
        match self {
            Mailer::Smtp { transport, from } => {
                let message = Message::builder()
                    .from(from.clone())
                    .to(email.to.parse().context("recipient address")?)
                    .subject(email.subject)
                    .header(ContentType::TEXT_PLAIN)
                    .body(email.body)
                    .context("building email")?;
                transport.send(message).await.context("sending email")?;
            }
            Mailer::Log => {
                tracing::info!(to = %email.to, subject = %email.subject, "email (SMTP_URL not set):\n{}", email.body);
            }
            Mailer::Memory(sent) => sent.lock().unwrap().push(email),
        }
        Ok(())
    }

    /// Sends in the background, so response times don't depend on the mail
    /// server or reveal whether an account exists.
    pub fn send_later(&self, email: Email) {
        let mailer = self.clone();
        tokio::spawn(async move {
            let to = email.to.clone();
            if let Err(e) = mailer.send(email).await {
                tracing::error!(error = ?e, %to, "email not sent");
            }
        });
    }
}
