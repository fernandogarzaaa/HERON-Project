//! Email: Heron's own mailbox (docs/designs/bot-everywhere.md, "Heron identity").
//!
//! A dedicated mailbox the owner made for Heron, signed in with an app password. Heron receives
//! with IMAP IDLE (RFC 2177), falling back to a poll every 60 seconds where the server has no IDLE,
//! and keeps `mail.rs`'s read-only habit: the inbox is opened with EXAMINE, messages are fetched
//! with `BODY.PEEK`, and Heron remembers the last UID it handled (with UIDVALIDITY) instead of
//! changing flags. Mail that was already there when Heron first connects is not answered.
//!
//! A `From:` header can be forged, so a sender counts only when it is allowed **and** the topmost
//! `Authentication-Results` header (the one the receiving provider adds) shows `dmarc=pass` for the
//! `From` domain, or an aligned `dkim=pass`. Mail where Heron is only in CC, auto-replies, bounces
//! and list mail are ignored. Replies go out over SMTP submission (465 implicit TLS, or 587 with
//! STARTTLS) to the sender only, threaded with `In-Reply-To` and `References`, and marked
//! `Auto-Submitted: auto-replied` so two bots cannot loop. The password is read from the vault and
//! never logged.

use crate::app::App;
use crate::bot_channel::{self, Delivery, Gateway, Heard, Surface, Transport};
use crate::mail::{header_value, quote, Conn};
use anyhow::{anyhow, bail, Context, Result};
use async_trait::async_trait;
use base64::Engine;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};

const BODY_BYTES: usize = 8000;
/// Set while the owner has been told that the sign-in for sending was refused.
const SIGN_IN_NOTED: &str = "bot:email:sign_in_refused_noted";
/// How many message numbers one fetch asks for.
const BATCH: u64 = 50;
/// After more than this many message numbers away, only the newest this many are read.
const BACKLOG: u64 = 300;
/// A reply body Heron will send.
const MAX_CHARS: usize = 20_000;
/// RFC 2177 asks for a new IDLE every 29 minutes at most; a half-open socket (sleep, a dropped
/// route) shows nothing until Heron sends DONE and waits, so a short round finds it within about
/// this plus `SERVER_WAIT`.
const IDLE_SECS: u64 = 5 * 60;
/// How long one mail server answer, or one connection, may take. A half-open connection (after
/// sleep, or a route that dropped) never errors by itself, so without these the bot waits forever.
const SERVER_WAIT: Duration = Duration::from_secs(60);
/// Reading new mail fetches up to a few messages in one go.
const FETCH_WAIT: Duration = Duration::from_secs(120);
/// Sending one reply: connection, TLS, sign-in and the message.
const SEND_WAIT: Duration = Duration::from_secs(120);

/// Give up on `work` when the mail server stops answering. The session ends with an error and the
/// supervisor connects again, since the state of a cut-off conversation is not known.
async fn within<T>(wait: Duration, work: impl std::future::Future<Output = Result<T>>) -> Result<T> {
    tokio::time::timeout(wait, work).await.map_err(|_| anyhow!("the mail server did not answer in time"))?
}

/// Start the email supervisor. It does nothing (and reads no secret) until the owner connects the
/// mailbox and turns email on.
pub fn spawn_if_configured(app: &Arc<App>) {
    bot_channel::supervise(app, Surface::Email, |app| Box::pin(connect(app)));
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Mailbox {
    address: String,
    imap_host: String,
    imap_port: u16,
    smtp_host: String,
    smtp_port: u16,
}

fn mailbox(app: &App) -> Result<Mailbox> {
    let store = &app.store;
    let get = |key: &str| bot_channel::setting(store, Surface::Email, key);
    let address = get("address").ok_or_else(|| anyhow!("set Heron's address: heron bot set email address heron@example.com"))?.to_ascii_lowercase();
    if !address.contains('@') {
        bail!("'{address}' is not an email address");
    }
    Ok(Mailbox {
        address,
        imap_host: get("imap_host").ok_or_else(|| anyhow!("set the IMAP host: heron bot set email imap_host imap.gmail.com"))?,
        imap_port: get("imap_port").and_then(|p| p.parse().ok()).unwrap_or(993),
        smtp_host: get("smtp_host").ok_or_else(|| anyhow!("set the SMTP host: heron bot set email smtp_host smtp.gmail.com"))?,
        smtp_port: get("smtp_port").and_then(|p| p.parse().ok()).unwrap_or(465),
    })
}

async fn connect(app: Arc<App>) -> Result<()> {
    let mailbox = match mailbox(&app) {
        Ok(found) => found,
        Err(err) => {
            eprintln!("HERON Email: {err}");
            tokio::time::sleep(Duration::from_secs(30)).await;
            return Ok(());
        }
    };
    let password = bot_channel::secret(&app.cfg(), "email_password")?;
    run(app, mailbox, password).await
}

/// TLS to a mail server, or plain TCP to this computer (tests only).
async fn mail_stream(host: &str, port: u16) -> Result<Box<dyn bot_channel::Io>> {
    within(SERVER_WAIT, async {
        if host == "127.0.0.1" {
            let tcp = tokio::net::TcpStream::connect((host, port)).await.with_context(|| format!("could not reach {host}:{port}"))?;
            return Ok(Box::new(tcp) as Box<dyn bot_channel::Io>);
        }
        bot_channel::tls_stream(host, port).await
    })
    .await
}

// ---------------- reading ----------------

/// The address inside a `From:`/`To:` value, lowercased.
fn addresses(value: &str) -> Vec<String> {
    value
        .split(',')
        .filter_map(|part| {
            let part = part.trim();
            let inner = match (part.rfind('<'), part.rfind('>')) {
                (Some(a), Some(b)) if a < b => &part[a + 1..b],
                _ => part,
            };
            let inner = inner.trim().trim_matches('"').to_ascii_lowercase();
            (inner.contains('@') && !inner.chars().any(|c| c.is_whitespace() || c.is_control())).then_some(inner)
        })
        .collect()
}

fn domain(address: &str) -> &str {
    address.rsplit_once('@').map(|(_, d)| d).unwrap_or("")
}

/// The topmost `Authentication-Results` (the receiving provider's) passes DMARC for the `From`
/// domain, or DKIM with a signing domain aligned with it.
fn authenticated(headers: &str, from: &str) -> bool {
    let results = header_value(headers, "Authentication-Results").to_ascii_lowercase();
    let from_domain = domain(from);
    if from_domain.is_empty() {
        return false;
    }
    let clauses: Vec<&str> = results.split(';').map(str::trim).collect();
    let field = |clause: &str, key: &str| clause.split_whitespace().find_map(|w| w.strip_prefix(key)).map(|v| v.trim_matches(['"', '(', ')']).to_string());
    let dmarc = clauses.iter().any(|c| c.starts_with("dmarc=pass") && field(c, "header.from=").is_some_and(|d| d == from_domain));
    let dkim = clauses.iter().any(|c| {
        c.starts_with("dkim=pass") && field(c, "header.d=").or_else(|| field(c, "header.i=").map(|i| domain(&i).to_string())).is_some_and(|d| d == from_domain || from_domain.ends_with(&format!(".{d}")))
    });
    dmarc || dkim
}

/// Auto-replies, bounces and list mail are never answered (RFC 3834).
fn automated(headers: &str, from: &str) -> bool {
    let auto = header_value(headers, "Auto-Submitted").to_ascii_lowercase();
    let precedence = header_value(headers, "Precedence").to_ascii_lowercase();
    let local = from.split('@').next().unwrap_or("");
    (!auto.is_empty() && auto != "no")
        || !header_value(headers, "List-Id").is_empty()
        || !header_value(headers, "List-Unsubscribe").is_empty()
        || matches!(precedence.as_str(), "bulk" | "list" | "junk" | "auto_reply")
        || matches!(local, "mailer-daemon" | "postmaster" | "noreply" | "no-reply" | "donotreply")
}

/// A short, stable id for a long Message-ID.
fn short(id: &str) -> String {
    let digest = Sha256::digest(id.as_bytes());
    digest.iter().take(10).map(|b| format!("{b:02x}")).collect()
}

/// What a reply needs, kept for each mail Heron may answer.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
struct ReplyTo {
    message_id: String,
    references: String,
    subject: String,
    /// When the mail was read. 0 in a record from before this was kept.
    #[serde(default)]
    at: i64,
}

/// How long what a reply needs is kept. A reply that waits for the network is given up after a day.
const KEEP_REPLY_SECS: i64 = 30 * 24 * 3600;

fn keep_reply(store: &crate::store::Store, mail: &str, mut reply: ReplyTo, now: i64) -> Result<()> {
    for (key, value) in store.kv_with_prefix("bot:email:reply:")? {
        let mut old: ReplyTo = serde_json::from_str(&value).unwrap_or_default();
        if old.at == 0 {
            old.at = now;
            store.kv_set(&key, &serde_json::to_string(&old)?)?;
        } else if old.at < now - KEEP_REPLY_SECS {
            store.kv_delete(&key)?;
        }
    }
    reply.at = now;
    store.kv_set(&reply_key(mail), &serde_json::to_string(&reply)?)
}

fn reply_key(mail: &str) -> String {
    format!("bot:email:reply:{mail}")
}

/// One fetched message as a heard message, plus what a reply to it needs. None for mail Heron
/// does not answer at all.
fn heard_from(headers: &str, body: &[u8], me: &str) -> Option<(Heard, ReplyTo)> {
    let from = addresses(&header_value(headers, "From")).into_iter().next()?;
    let to = addresses(&header_value(headers, "To"));
    let message_id = header_value(headers, "Message-ID");
    if message_id.is_empty() {
        return None;
    }
    let references = header_value(headers, "References");
    let in_reply_to = header_value(headers, "In-Reply-To");
    let root = references.split_whitespace().next().map(str::to_string).filter(|r| !r.is_empty()).or_else(|| (!in_reply_to.is_empty()).then(|| in_reply_to.clone())).unwrap_or_else(|| message_id.clone());
    let subject = crate::mail::decode_header(&header_value(headers, "Subject"));
    let text = crate::mail::body_text(&header_value(headers, "Content-Type"), &header_value(headers, "Content-Transfer-Encoding"), body);
    // Heron answers mail sent to it, not mail it is copied on.
    let addressed = to.iter().any(|a| a == me);
    let from_bot = from == me || automated(headers, &from) || !authenticated(headers, &from);
    let thread = short(&root);
    let heard = Heard {
        surface: Surface::Email,
        account_id: me.to_string(),
        chat_id: from.clone(),
        sender_id: from.clone(),
        sender_name: from.clone(),
        message_id: short(&message_id),
        thread_id: Some(thread),
        text: format!("Subject: {subject}\n\n{text}").trim().to_string(),
        direct: addressed,
        mentioned: addressed,
        from_bot,
    };
    let refs = if references.is_empty() { message_id.clone() } else { format!("{references} {message_id}") };
    Some((heard, ReplyTo { message_id, references: refs, subject, at: 0 }))
}

/// Where the reader left off in this mailbox: UIDVALIDITY and the last UID handled.
fn cursor(store: &crate::store::Store) -> Option<(u64, u64)> {
    let text = store.kv_get("bot:email:cursor")?;
    let (validity, uid) = text.split_once(':')?;
    Some((validity.parse().ok()?, uid.parse().ok()?))
}

/// The place kept is a number in one mailbox. When the address or the server changed since, forget it,
/// so reading starts from now: numbers of two mailboxes say nothing about each other.
fn at_mailbox(store: &crate::store::Store, mailbox: &Mailbox) -> Result<()> {
    let now = short(&format!("{} {}:{}", mailbox.address, mailbox.imap_host.to_ascii_lowercase(), mailbox.imap_port));
    let before = store.kv_get("bot:email:cursor_of");
    if before.as_ref() == Some(&now) {
        return Ok(());
    }
    if before.is_some() {
        store.kv_set("bot:email:cursor", "")?;
    }
    store.kv_set("bot:email:cursor_of", &now)?;
    Ok(())
}

fn bracket_number(items: &[crate::mail::Untagged], key: &str) -> Option<u64> {
    items.iter().find_map(|u| {
        let at = u.text.find(&format!("[{key} "))?;
        u.text[at + key.len() + 2..].split(']').next()?.trim().parse().ok()
    })
}

/// The UID in a FETCH response line.
fn fetched_uid(text: &str) -> Option<u64> {
    let upper = text.to_ascii_uppercase();
    let at = upper.find("UID ")?;
    upper[at + 4..].split(|c: char| !c.is_ascii_digit()).next()?.parse().ok()
}

enum Woke {
    NewMail,
    Timeout,
    Stop,
}

/// RFC 2177 IDLE: wait for `EXISTS`, a timeout, or the gateway to stop, then `DONE`.
async fn idle<S: AsyncRead + AsyncWrite + Unpin>(c: &mut Conn<S>, gateway: &Gateway) -> Result<Woke> {
    idle_for(c, gateway, Duration::from_secs(IDLE_SECS), SERVER_WAIT).await
}

async fn idle_for<S: AsyncRead + AsyncWrite + Unpin>(c: &mut Conn<S>, gateway: &Gateway, idle_wait: Duration, server_wait: Duration) -> Result<Woke> {
    c.tag += 1;
    let tag = format!("k{}", c.tag);
    c.stream.get_mut().write_all(format!("{tag} IDLE\r\n").as_bytes()).await?;
    c.stream.get_mut().flush().await?;
    let first = within(server_wait, c.line()).await?;
    if !first.starts_with('+') {
        bail!("the mail server would not IDLE");
    }
    let until = tokio::time::Instant::now() + idle_wait;
    let woke = loop {
        if gateway.superseded() {
            break Woke::Stop;
        }
        if tokio::time::Instant::now() >= until {
            break Woke::Timeout;
        }
        let mut buf = Vec::new();
        match tokio::time::timeout(Duration::from_secs(1), c.stream.read_until(b'\n', &mut buf)).await {
            Err(_) => continue,
            Ok(Ok(0)) | Ok(Err(_)) => bail!("the mail server closed the connection"),
            Ok(Ok(_)) => {
                gateway.touch();
                let line = String::from_utf8_lossy(&buf).to_ascii_uppercase();
                if line.contains(" EXISTS") {
                    break Woke::NewMail;
                }
            }
        }
    };
    c.stream.get_mut().write_all(b"DONE\r\n").await?;
    c.stream.get_mut().flush().await?;
    within(server_wait, async {
        loop {
            let line = c.line().await?;
            if line.starts_with(&format!("{tag} ")) {
                return Ok(());
            }
        }
    })
    .await?;
    Ok(woke)
}

/// Fetch everything after the cursor, hand each message to the gateway, and move the cursor.
async fn read_new<S: AsyncRead + AsyncWrite + Unpin>(c: &mut Conn<S>, gateway: &Arc<Gateway>, me: &str) -> Result<()> {
    let store = &gateway.app.store;
    let examined = c.command("EXAMINE INBOX").await.context("could not open the inbox")?;
    let validity = bracket_number(&examined, "UIDVALIDITY").unwrap_or(0);
    let next = bracket_number(&examined, "UIDNEXT").unwrap_or(1);
    let last = match cursor(store) {
        Some((v, uid)) if v == validity => uid,
        // First connection, or the mailbox was rebuilt: start from now, never answer old mail.
        _ => {
            let start = next.saturating_sub(1);
            store.kv_set("bot:email:cursor", &format!("{validity}:{start}"))?;
            start
        }
    };
    if next <= last + 1 {
        return Ok(());
    }
    // The highest number a message can have. After a long time away the mail in between is not
    // answered weeks late: the oldest part is passed over, and the owner is told.
    let end = next - 1;
    let mut last = last;
    if end - last > BACKLOG {
        let passed = end - last - BACKLOG;
        last = end - BACKLOG;
        store.kv_set("bot:email:cursor", &format!("{validity}:{last}"))?;
        let _ = store.add_inbox("Older mail was not answered", &format!("Heron was away from the mailbox for a while. It passed over about {passed} older messages and reads the newest {BACKLOG}. Nothing was deleted; the mail is still in your inbox."));
    }
    // In parts, with the place saved after each, so a slow or cut connection goes on where it
    // stopped and memory holds one part at a time.
    while last < end {
        let upto = (last + BATCH).min(end);
        let fetched = c.command(&format!("UID FETCH {}:{upto} (UID BODY.PEEK[HEADER] BODY.PEEK[TEXT]<0.{BODY_BYTES}>)", last + 1)).await.context("could not read new mail")?;
        for item in fetched {
            let Some(uid) = fetched_uid(&item.text) else { continue };
            if uid <= last || uid > upto {
                continue;
            }
            let headers = item.literals.iter().find(|(l, _)| l.to_ascii_uppercase().contains("BODY[HEADER]")).map(|(_, d)| String::from_utf8_lossy(d).to_string()).unwrap_or_default();
            let body = item.literals.iter().find(|(l, _)| l.to_ascii_uppercase().contains("BODY[TEXT]")).map(|(_, d)| d.clone()).unwrap_or_default();
            if let Some((heard, reply)) = heard_from(&headers, &body, me) {
                // What a reply needs is kept only for mail Heron may answer: a stranger's mail, or a
                // forged one from an allowed address, must not write to (or overwrite) the store.
                if bot_channel::is_answerable(store, &heard) {
                    let _ = keep_reply(store, &heard.message_id, reply, crate::util::now_ts());
                }
                gateway.hear(heard).await;
            }
        }
        last = upto;
        store.kv_set("bot:email:cursor", &format!("{validity}:{last}"))?;
    }
    Ok(())
}

async fn imap_session(gateway: &Arc<Gateway>, mailbox: &Mailbox, password: &str) -> Result<()> {
    let stream = mail_stream(&mailbox.imap_host, mailbox.imap_port).await?;
    let mut c = Conn::new(stream);
    let greeting = within(SERVER_WAIT, c.line()).await?;
    if !greeting.starts_with("* OK") {
        bail!("unexpected greeting from the mail server");
    }
    within(SERVER_WAIT, c.command(&format!("LOGIN {} {}", quote(&mailbox.address), quote(password)))).await.map_err(|_| anyhow!("the mail server refused Heron's sign-in or did not answer; check the address and the app password"))?;
    at_mailbox(&gateway.app.store, mailbox)?;
    let caps = within(SERVER_WAIT, c.command("CAPABILITY")).await?;
    let can_idle = caps.iter().any(|u| u.text.to_ascii_uppercase().split_whitespace().any(|w| w == "IDLE"));
    loop {
        within(FETCH_WAIT, read_new(&mut c, gateway, &mailbox.address)).await?;
        gateway.touch();
        if can_idle {
            match idle(&mut c, gateway).await? {
                Woke::Stop => break,
                Woke::NewMail | Woke::Timeout => continue,
            }
        } else {
            for _ in 0..60 {
                if gateway.superseded() {
                    let _ = within(SERVER_WAIT, c.command("LOGOUT")).await;
                    return Ok(());
                }
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        }
    }
    let _ = within(SERVER_WAIT, c.command("LOGOUT")).await;
    Ok(())
}

// ---------------- sending ----------------

struct Smtp {
    mailbox: Mailbox,
    password: String,
    store: crate::store::Store,
}

/// One SMTP reply: its code and whether it was the last line.
async fn smtp_reply<S: AsyncRead + Unpin>(reader: &mut BufReader<S>) -> Result<u16> {
    smtp_reply_within(reader, SERVER_WAIT).await
}

async fn smtp_reply_within<S: AsyncRead + Unpin>(reader: &mut BufReader<S>, wait: Duration) -> Result<u16> {
    within(wait, async {
        loop {
            let mut line = String::new();
            if reader.read_line(&mut line).await? == 0 {
                bail!("the mail server closed the connection");
            }
            let code = line.get(..3).and_then(|c| c.parse::<u16>().ok()).ok_or_else(|| anyhow!("the mail server sent an unreadable reply"))?;
            if line.as_bytes().get(3) != Some(&b'-') {
                return Ok(code);
            }
        }
    })
    .await
}

async fn smtp_step<S: AsyncRead + AsyncWrite + Unpin>(reader: &mut BufReader<S>, line: &str, want: u16) -> Result<u16> {
    reader.get_mut().write_all(line.as_bytes()).await?;
    reader.get_mut().flush().await?;
    let code = smtp_reply(reader).await?;
    if code / 100 != want / 100 {
        // The code alone: some servers echo the command, and AUTH carries the password.
        bail!(SmtpRefused(code));
    }
    Ok(code)
}

/// No connection to the mail server could be made, so nothing was sent.
#[derive(Debug)]
struct NotReached;

impl std::fmt::Display for NotReached {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "the mail server could not be reached")
    }
}

impl std::error::Error for NotReached {}

/// The mail server said no to the address and app password. Asking again cannot help, and many
/// refused sign-ins can lock a mailbox.
#[derive(Debug)]
struct SignInRefused;

impl std::fmt::Display for SignInRefused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "the mail server refused Heron's sign-in; check the app password")
    }
}

impl std::error::Error for SignInRefused {}

#[derive(Debug)]
struct SmtpRefused(u16);

impl std::fmt::Display for SmtpRefused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "the mail server refused the message (SMTP {})", self.0)
    }
}

impl std::error::Error for SmtpRefused {}

/// No CR or LF can reach a header from outside text.
fn header_safe(text: &str) -> String {
    text.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>().trim().to_string()
}

/// RFC 2047 for a subject that is not plain ASCII.
fn encode_subject(subject: &str) -> String {
    if subject.is_ascii() {
        subject.to_string()
    } else {
        format!("=?UTF-8?B?{}?=", base64::engine::general_purpose::STANDARD.encode(subject.as_bytes()))
    }
}

/// The whole reply message, dot-stuffed and ready for DATA.
fn compose(from: &str, to: &str, reply: &ReplyTo, text: &str) -> String {
    let subject = header_safe(&reply.subject);
    let subject = if subject.to_ascii_lowercase().starts_with("re:") { subject } else { format!("Re: {subject}") };
    // Fixed by what is sent: a retry after a timeout that followed DATA is the same mail to the
    // receiving server, which drops the copy, so the reply neither goes missing nor arrives twice.
    let digest = Sha256::digest(format!("{to}\n{}\n{text}", reply.message_id).as_bytes());
    let id = format!("<{}@{}>", digest.iter().take(16).map(|b| format!("{b:02x}")).collect::<String>(), domain(from));
    let body = base64::engine::general_purpose::STANDARD.encode(text.as_bytes());
    let wrapped: Vec<String> = body.as_bytes().chunks(76).map(|c| String::from_utf8_lossy(c).to_string()).collect();
    let mut message = String::new();
    message.push_str(&format!("From: Heron <{from}>\r\nTo: <{to}>\r\nSubject: {}\r\nDate: {}\r\nMessage-ID: {id}\r\n", encode_subject(&subject), chrono::Utc::now().to_rfc2822()));
    if !reply.message_id.is_empty() {
        message.push_str(&format!("In-Reply-To: {}\r\nReferences: {}\r\n", header_safe(&reply.message_id), header_safe(&reply.references)));
    }
    message.push_str("Auto-Submitted: auto-replied\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n");
    message.push_str(&wrapped.join("\r\n"));
    message.push_str("\r\n");
    message
}

impl Smtp {
    async fn send(&self, to: &str, message: &str) -> Result<()> {
        let mb = &self.mailbox;
        let auth = base64::engine::general_purpose::STANDARD.encode(format!("\0{}\0{}", mb.address, self.password));
        let local = mb.smtp_host == "127.0.0.1";
        let stream: Box<dyn bot_channel::Io> = if mb.smtp_port == 465 && !local {
            bot_channel::tls_stream(&mb.smtp_host, mb.smtp_port).await.map_err(|err| err.context(NotReached))?
        } else {
            let tcp = tokio::net::TcpStream::connect((mb.smtp_host.as_str(), mb.smtp_port)).await.map_err(|_| anyhow!(NotReached))?;
            if local {
                Box::new(tcp)
            } else {
                // 587: STARTTLS before anything that carries a password.
                let mut reader = BufReader::new(tcp);
                if smtp_reply(&mut reader).await? != 220 {
                    bail!("the mail server did not greet Heron");
                }
                smtp_step(&mut reader, "EHLO heron\r\n", 250).await?;
                smtp_step(&mut reader, "STARTTLS\r\n", 220).await?;
                let tcp = reader.into_inner();
                Box::new(starttls(&mb.smtp_host, tcp).await?)
            }
        };
        let mut reader = BufReader::new(stream);
        let upgraded = mb.smtp_port != 465 && !local;
        if !upgraded && smtp_reply(&mut reader).await? != 220 {
            bail!("the mail server did not greet Heron");
        }
        smtp_step(&mut reader, "EHLO heron\r\n", 250).await?;
        smtp_step(&mut reader, &format!("AUTH PLAIN {auth}\r\n"), 235).await.map_err(|err| match err.downcast_ref::<SmtpRefused>() {
            // 5xx is the server's no. Anything else (a lost answer, a busy server) may pass.
            Some(SmtpRefused(code)) if *code >= 500 => anyhow!(SignInRefused),
            _ => anyhow!("the mail server did not accept Heron's sign-in just now"),
        })?;
        smtp_step(&mut reader, &format!("MAIL FROM:<{}>\r\n", mb.address), 250).await?;
        smtp_step(&mut reader, &format!("RCPT TO:<{}>\r\n", header_safe(to)), 250).await?;
        smtp_step(&mut reader, "DATA\r\n", 354).await?;
        let stuffed: String = message.split("\r\n").map(|l| if l.starts_with('.') { format!(".{l}") } else { l.to_string() }).collect::<Vec<_>>().join("\r\n");
        smtp_step(&mut reader, &format!("{stuffed}\r\n.\r\n"), 250).await?;
        let _ = smtp_step(&mut reader, "QUIT\r\n", 221).await;
        Ok(())
    }
}

async fn starttls(host: &str, tcp: tokio::net::TcpStream) -> Result<tokio_rustls::client::TlsStream<tokio::net::TcpStream>> {
    use tokio_rustls::rustls;
    let mut roots = rustls::RootCertStore::empty();
    for cert in rustls_native_certs::load_native_certs().certs {
        let _ = roots.add(cert);
    }
    #[allow(deprecated)] // ring's provider is the one this process already uses
    let config = rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider())).with_safe_default_protocol_versions()?.with_root_certificates(roots).with_no_client_auth();
    let name = rustls::pki_types::ServerName::try_from(host.to_string()).map_err(|_| anyhow!("'{host}' is not a valid server name"))?;
    tokio_rustls::TlsConnector::from(Arc::new(config)).connect(name, tcp).await.with_context(|| format!("could not establish a secure connection to {host}"))
}

/// Whether this app password differs from the one seen last while Heron runs. Kept in memory only.
fn password_changed(password: &str) -> bool {
    static LAST: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);
    differs_from_last(&LAST, password)
}

fn differs_from_last(last: &std::sync::Mutex<Option<String>>, password: &str) -> bool {
    let now = Some(crate::util::sha256_hex(password.as_bytes()));
    let mut last = last.lock().unwrap_or_else(|e| e.into_inner());
    let changed = *last != now;
    *last = now;
    changed
}

#[async_trait]
impl Transport for Smtp {
    async fn post(&self, chat_id: &str, thread_id: Option<&str>, text: &str) -> Delivery {
        let reply: ReplyTo = thread_id.and_then(|t| self.store.kv_get(&reply_key(t))).and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default();
        let message = compose(&self.mailbox.address, chat_id, &reply, text);
        match within(SEND_WAIT, self.send(chat_id, &message)).await {
            Ok(()) => {
                let _ = self.store.kv_set(SIGN_IN_NOTED, "");
                Delivery::Sent(None)
            }
            // Nothing was sent, so this is kept for a day and not counted.
            Err(err) if err.downcast_ref::<NotReached>().is_some() => Delivery::Unreached,
            Err(err) if err.downcast_ref::<SignInRefused>().is_some() => {
                // Said once, until a mail goes out again.
                if self.store.kv_get(SIGN_IN_NOTED).as_deref() != Some("1") {
                    let _ = self.store.kv_set(SIGN_IN_NOTED, "1");
                    let _ = self.store.add_inbox("Heron could not sign in to send mail", "The mail server refused the address and app password, so a reply by email was not sent and Heron stopped trying. Set a new app password for the email bot; the conversation is in Heron on the Mac.");
                }
                Delivery::Refused
            }
            // Anything after the connection was made may have gone out already (the answer after
            // DATA can be lost), so it is tried a few times only.
            Err(err) => match err.downcast_ref::<SmtpRefused>() {
                Some(SmtpRefused(code)) if *code >= 500 => Delivery::Refused,
                _ => Delivery::Retry { after: Some(60) },
            },
        }
    }

    fn max_chars(&self) -> usize {
        MAX_CHARS
    }
}

async fn run(app: Arc<App>, mailbox: Mailbox, password: String) -> Result<()> {
    // A refusal is said again only for another app password than the one this process saw last,
    // not after every reconnect.
    if password_changed(&password) {
        let _ = app.store.kv_set(SIGN_IN_NOTED, "");
    }
    let smtp = Smtp { mailbox: mailbox.clone(), password: password.clone(), store: app.store.clone() };
    let gateway = Gateway::new(app, Surface::Email, &mailbox.address, Arc::new(smtp))?;
    let _outbox = gateway.start_outbox();
    loop {
        if gateway.superseded() {
            return Ok(());
        }
        imap_session(&gateway, &mailbox, &password).await?;
        // A session ends on stop or after the server's own limit (Gmail: about a day); go again.
        tokio::time::sleep(Duration::from_secs(1)).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bot_channel::tests::{app_with, until};
    use crate::bot_channel::{allow, turn_on, Who};
    use crate::llm::Message;
    use std::sync::Mutex;

    const _: () = assert!(IDLE_SECS <= 5 * 60, "a half-open socket is found within minutes, not half an hour");

    const ME: &str = "heron@example.com";

    fn headers(from: &str, to: &str, auth: &str, extra: &str) -> String {
        format!("Authentication-Results: mx.example.com; dkim=pass header.i=@example.org header.s=s1; spf=pass smtp.mailfrom={from}; {auth}\r\nAuthentication-Results: evil.example; dmarc=pass header.from=forged.example\r\nFrom: Sam <{from}>\r\nTo: {to}\r\nSubject: Release?\r\nMessage-ID: <m1@example.org>\r\nContent-Type: text/plain; charset=utf-8\r\n{extra}\r\n")
    }

    #[test]
    fn only_the_providers_dmarc_verdict_counts() {
        let good = headers("sam@example.org", ME, "dmarc=pass (p=REJECT) header.from=example.org", "");
        assert!(authenticated(&good, "sam@example.org"));
        let failed = headers("sam@example.org", ME, "dmarc=fail header.from=example.org", "");
        assert!(authenticated(&failed, "sam@example.org"), "an aligned dkim=pass still counts");
        let forged = "Authentication-Results: mx.example.com; dkim=none; spf=fail; dmarc=fail header.from=forged.example\r\nAuthentication-Results: attacker; dmarc=pass header.from=forged.example\r\nFrom: <boss@forged.example>\r\n";
        assert!(!authenticated(forged, "boss@forged.example"), "a header the sender added lower down does not count");
        assert!(!authenticated("From: <a@b.example>\r\n", "a@b.example"));
    }

    #[test]
    fn mail_becomes_heard_and_automated_or_cc_mail_is_not_answered() {
        let h = headers("Sam@Example.org", ME, "dmarc=pass header.from=example.org", "");
        let (heard, reply) = heard_from(&h, b"When is the release?\r\n> old quoted text\r\n", ME).unwrap();
        assert_eq!(heard.sender_id, "sam@example.org");
        assert!(heard.direct && heard.mentioned && !heard.from_bot);
        assert!(heard.text.contains("When is the release?") && !heard.text.contains("old quoted"));
        assert_eq!(reply.message_id, "<m1@example.org>");
        let cc = headers("sam@example.org", "someone@else.example", "dmarc=pass header.from=example.org", "Cc: heron@example.com\r\n");
        assert!(!heard_from(&cc, b"x", ME).unwrap().0.direct, "Heron only in CC is not answered");
        let auto = headers("sam@example.org", ME, "dmarc=pass header.from=example.org", "Auto-Submitted: auto-replied\r\n");
        assert!(heard_from(&auto, b"x", ME).unwrap().0.from_bot);
        let list = headers("sam@example.org", ME, "dmarc=pass header.from=example.org", "List-Id: <dev.example.org>\r\n");
        assert!(heard_from(&list, b"x", ME).unwrap().0.from_bot);
        let unsigned = headers("sam@other.example", ME, "dmarc=fail header.from=other.example", "");
        assert!(heard_from(&unsigned, b"x", ME).unwrap().0.from_bot, "unauthenticated mail is never answered");
    }

    #[test]
    fn what_a_reply_needs_is_not_kept_for_ever() {
        let store = crate::store::Store::in_memory().unwrap();
        store.kv_set(&reply_key("before"), r#"{"message_id":"<b@x>","references":"","subject":"Hi"}"#).unwrap();
        let keep = |mail: &str, now: i64| keep_reply(&store, mail, ReplyTo::default(), now).unwrap();
        keep("first", 1_000);
        keep("second", 1_000 + KEEP_REPLY_SECS);
        assert_eq!(store.kv_with_prefix("bot:email:reply:").unwrap().len(), 3);
        keep("third", 1_001 + KEEP_REPLY_SECS);
        let left: Vec<String> = store.kv_with_prefix("bot:email:reply:").unwrap().into_iter().map(|(k, _)| k).collect();
        assert_eq!(left, [reply_key("second"), reply_key("third")]);
    }

    #[test]
    fn a_reply_is_threaded_to_the_sender_only_and_cannot_be_header_injected() {
        let reply = ReplyTo { message_id: "<m1@example.org>".into(), references: "<m0@example.org> <m1@example.org>".into(), subject: "Release?\r\nBcc: victim@example.com".into(), ..Default::default() };
        let message = compose(ME, "sam@example.org", &reply, ".hidden line\nhello");
        assert!(message.contains("To: <sam@example.org>\r\n"));
        assert!(message.contains("In-Reply-To: <m1@example.org>\r\nReferences: <m0@example.org> <m1@example.org>\r\n"));
        assert!(message.contains("Auto-Submitted: auto-replied\r\n"));
        assert!(!message.contains("\r\nBcc:"), "{message}");
        assert!(message.contains("Subject: Re: Release?  Bcc: victim@example.com\r\n"));
        assert_eq!(encode_subject("Café"), "=?UTF-8?B?Q2Fmw6k=?=");
    }

    #[tokio::test]
    async fn a_long_backlog_is_read_in_parts_and_a_cut_connection_goes_on_where_it_stopped() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Email)).unwrap();
        app.store.kv_set("bot:email:cursor", "42:5").unwrap();
        // A mailbox with 1000 messages; the server answers `cut_after` fetches and then hangs up.
        let serve = |cut_after: usize| {
            let (client, server) = tokio::io::duplex(1 << 16);
            let asked = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
            let seen = asked.clone();
            tokio::spawn(async move {
                let mut s = BufReader::new(server);
                loop {
                    let mut line = String::new();
                    if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                        break;
                    }
                    let line = line.trim_end().to_string();
                    let (tag, cmd) = line.split_once(' ').unwrap();
                    let reply = if cmd.starts_with("EXAMINE") {
                        format!("* 1000 EXISTS\r\n* OK [UIDVALIDITY 42] ok\r\n* OK [UIDNEXT 1001] ok\r\n{tag} OK [READ-ONLY] done\r\n")
                    } else {
                        let mut seen = seen.lock().unwrap();
                        if seen.len() == cut_after {
                            break;
                        }
                        seen.push(cmd.split_whitespace().nth(2).unwrap_or_default().to_string());
                        format!("{tag} OK fetch done\r\n")
                    };
                    s.get_mut().write_all(reply.as_bytes()).await.unwrap();
                }
            });
            (client, asked)
        };
        let gateway = Gateway::new(app.clone(), Surface::Email, ME, Arc::new(crate::bot_channel::tests::Recorder::default())).unwrap();

        let (client, asked) = serve(2);
        assert!(read_new(&mut Conn::new(client), &gateway, ME).await.is_err(), "the connection was cut");
        assert_eq!(*asked.lock().unwrap(), ["701:750", "751:800"], "the newest 300, fifty at a time");
        assert_eq!(app.store.kv_get("bot:email:cursor").as_deref(), Some("42:800"), "the place is kept after each part");

        let (client, asked) = serve(usize::MAX);
        read_new(&mut Conn::new(client), &gateway, ME).await.unwrap();
        assert_eq!(*asked.lock().unwrap(), ["801:850", "851:900", "901:950", "951:1000"], "it goes on where it stopped");
        assert_eq!(app.store.kv_get("bot:email:cursor").as_deref(), Some("42:1000"));
        let notes: Vec<_> = app.store.inbox(false, 10).unwrap().into_iter().filter(|n| n.title == "Older mail was not answered").collect();
        assert_eq!(notes.len(), 1, "the owner is told once that older mail was passed over");
    }

    #[tokio::test]
    async fn a_waiting_reply_keeps_the_mail_it_answers_when_another_comes_in_the_thread() {
        let (_dir, app, _llm) = app_with(vec![Message::assistant("Friday."), Message::assistant("Monday.")]).await;
        turn_on(&app.store, Some(Surface::Email)).unwrap();
        allow(&app.store, Surface::Email, Who::Person, "sam@example.org").unwrap();
        app.store.kv_set("bot:email:cursor", "42:5").unwrap();
        let (client, server) = tokio::io::duplex(1 << 16);
        tokio::spawn(async move {
            let mut s = BufReader::new(server);
            let mut examined = 0;
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let line = line.trim_end().to_string();
                let (tag, cmd) = line.split_once(' ').unwrap();
                let reply = if cmd.starts_with("EXAMINE") {
                    examined += 1;
                    format!("* OK [UIDVALIDITY 42] ok\r\n* OK [UIDNEXT {}] ok\r\n{tag} OK [READ-ONLY] done\r\n", 6 + examined)
                } else {
                    let uid = 5 + examined;
                    let extra = if uid == 6 { "" } else { "References: <m6@example.org>\r\nIn-Reply-To: <m6@example.org>\r\n" };
                    let h = format!("Authentication-Results: mx.example.com; dmarc=pass header.from=example.org\r\nFrom: <sam@example.org>\r\nTo: {ME}\r\nSubject: Release {uid}\r\nMessage-ID: <m{uid}@example.org>\r\n{extra}Content-Type: text/plain\r\n\r\n");
                    format!("* {uid} FETCH (UID {uid} BODY[HEADER] {{{}}}\r\n{h} BODY[TEXT]<0> {{3}}\r\nhi\n)\r\n{tag} OK fetch done\r\n", h.len())
                };
                s.get_mut().write_all(reply.as_bytes()).await.unwrap();
            }
        });
        let messages = Arc::new(Mutex::new(vec![]));
        let mailbox = Mailbox { address: ME.into(), imap_host: "127.0.0.1".into(), imap_port: 1, smtp_host: "127.0.0.1".into(), smtp_port: fake_smtp(messages.clone()).await };
        let smtp = Smtp { mailbox, password: "P".into(), store: app.store.clone() };
        let gateway = Gateway::new(app.clone(), Surface::Email, ME, Arc::new(smtp)).unwrap();
        let mut conn = Conn::new(client);
        read_new(&mut conn, &gateway, ME).await.unwrap();
        read_new(&mut conn, &gateway, ME).await.unwrap();
        // Only now does anything go out.
        let _outbox = gateway.start_outbox();
        until("both are answered", || messages.lock().unwrap().len() == 2).await;
        let mut parents: Vec<(String, String)> = messages.lock().unwrap().iter().map(|m| (header_value(m, "In-Reply-To"), header_value(m, "Subject"))).collect();
        parents.sort();
        assert_eq!(parents, [("<m6@example.org>".to_string(), "Re: Release 6".to_string()), ("<m7@example.org>".into(), "Re: Release 7".into())]);
    }

    #[tokio::test]
    async fn another_mailbox_is_read_from_now_whatever_the_last_one_was_at() {
        for left_at in ["42:800", "42:2"] {
            let (_dir, app, _llm) = app_with(vec![Message::assistant("Friday.")]).await;
            turn_on(&app.store, Some(Surface::Email)).unwrap();
            allow(&app.store, Surface::Email, Who::Person, "sam@example.org").unwrap();
            allow(&app.store, Surface::Email, Who::Person, "old@example.org").unwrap();
            let messages = Arc::new(Mutex::new(vec![]));
            let smtp_port = fake_smtp(messages.clone()).await;
            let at = |address: &str, imap_port| Mailbox { address: address.into(), imap_host: "127.0.0.1".into(), imap_port, smtp_host: "127.0.0.1".into(), smtp_port };
            let first = tokio::spawn(run(app.clone(), at("before@example.com", fake_imap(Arc::default()).await), "P".into()));
            until("the first mailbox was read", || cursor(&app.store) == Some((42, 7))).await;
            first.abort();
            let _ = first.await;
            app.store.kv_set("bot:email:cursor", left_at).unwrap();
            let second = tokio::spawn(run(app.clone(), at(ME, fake_imap(Arc::default()).await), "P".into()));
            until("new mail in the second is answered", || !messages.lock().unwrap().is_empty()).await;
            tokio::time::sleep(Duration::from_millis(200)).await;
            let to: Vec<String> = messages.lock().unwrap().iter().map(|m| header_value(m, "To")).collect();
            assert_eq!(to, ["<sam@example.org>"], "{left_at}: only the mail that came since");
            second.abort();
        }
    }

    #[tokio::test]
    async fn only_mail_from_an_allowed_sender_leaves_a_reply_record_in_the_store() {
        let (_dir, app, _llm) = app_with(vec![Message::assistant("Friday.")]).await;
        turn_on(&app.store, Some(Surface::Email)).unwrap();
        allow(&app.store, Surface::Email, Who::Person, "sam@example.org").unwrap();
        app.store.kv_set("bot:email:cursor", "42:5").unwrap();
        let (client, server) = tokio::io::duplex(1 << 16);
        tokio::spawn(async move {
            let mut s = BufReader::new(server);
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let line = line.trim_end().to_string();
                let (tag, cmd) = line.split_once(' ').unwrap();
                let reply = if cmd.starts_with("EXAMINE") {
                    format!("* 8 EXISTS\r\n* OK [UIDVALIDITY 42] ok\r\n* OK [UIDNEXT 9] ok\r\n{tag} OK [READ-ONLY] done\r\n")
                } else if cmd.starts_with("UID FETCH") {
                    let mut out = String::new();
                    // A stranger, a forged mail from the allowed sender's address, and the allowed sender.
                    for (uid, from, id, auth) in [(6, "stranger@example.org", "<s@example.org>", "dmarc=pass header.from=example.org"), (7, "sam@example.org", "<forged@example.org>", "dmarc=fail header.from=example.org; dkim=none"), (8, "sam@example.org", "<m8@example.org>", "dmarc=pass header.from=example.org")] {
                        let h = format!("Authentication-Results: mx.example.com; {auth}\r\nFrom: <{from}>\r\nTo: {ME}\r\nSubject: Release?\r\nMessage-ID: {id}\r\nContent-Type: text/plain\r\n\r\n");
                        let b = "When is the release?\r\n";
                        out.push_str(&format!("* {uid} FETCH (UID {uid} BODY[HEADER] {{{}}}\r\n{h} BODY[TEXT]<0> {{{}}}\r\n{b})\r\n", h.len(), b.len()));
                    }
                    format!("{out}{tag} OK fetch done\r\n")
                } else {
                    format!("{tag} OK\r\n")
                };
                s.get_mut().write_all(reply.as_bytes()).await.unwrap();
            }
        });
        let gateway = Gateway::new(app.clone(), Surface::Email, ME, Arc::new(crate::bot_channel::tests::Recorder::default())).unwrap();
        read_new(&mut Conn::new(client), &gateway, ME).await.unwrap();
        assert!(app.store.kv_get(&reply_key(&short("<s@example.org>"))).is_none(), "a stranger's mail leaves nothing");
        assert!(app.store.kv_get(&reply_key(&short("<forged@example.org>"))).is_none(), "an unauthenticated mail cannot overwrite a thread's record");
        assert!(app.store.kv_get(&reply_key(&short("<m8@example.org>"))).is_some(), "the allowed sender's thread keeps what a reply needs");
    }

    /// A mail server that follows `script`: what it says to AUTH, and whether it answers after DATA.
    async fn scripted_smtp(auth: &'static str, answers_after_data: bool, sign_ins: Arc<Mutex<usize>>) -> u16 {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            loop {
                let (sock, _) = listener.accept().await.unwrap();
                let sign_ins = sign_ins.clone();
                tokio::spawn(async move {
                    let mut s = BufReader::new(sock);
                    s.get_mut().write_all(b"220 fake ESMTP\r\n").await.unwrap();
                    let mut data = false;
                    loop {
                        let mut line = String::new();
                        if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                            break;
                        }
                        if data {
                            if line == ".\r\n" {
                                if !answers_after_data {
                                    break;
                                }
                                data = false;
                                s.get_mut().write_all(b"250 queued\r\n").await.unwrap();
                            }
                            continue;
                        }
                        let reply = if line.starts_with("AUTH") {
                            *sign_ins.lock().unwrap() += 1;
                            auth
                        } else if line.starts_with("DATA") {
                            data = true;
                            "354 go\r\n"
                        } else {
                            "250 ok\r\n"
                        };
                        s.get_mut().write_all(reply.as_bytes()).await.unwrap();
                    }
                });
            }
        });
        port
    }

    fn smtp_at(port: u16) -> Smtp {
        let mailbox = Mailbox { address: ME.into(), imap_host: "127.0.0.1".into(), imap_port: 1, smtp_host: "127.0.0.1".into(), smtp_port: port };
        Smtp { mailbox, password: "P".into(), store: crate::store::Store::in_memory().unwrap() }
    }

    #[tokio::test]
    async fn a_refused_sign_in_is_final_and_the_owner_is_told_once() {
        let sign_ins = Arc::new(Mutex::new(0));
        let smtp = smtp_at(scripted_smtp("535 bad credentials\r\n", true, sign_ins.clone()).await);
        assert_eq!(smtp.post("sam@example.org", None, "Friday.").await, Delivery::Refused, "asking again cannot help");
        assert_eq!(smtp.post("sam@example.org", None, "Monday.").await, Delivery::Refused);
        assert_eq!(*sign_ins.lock().unwrap(), 2, "one sign-in per message, none repeated");
        let notes: Vec<_> = smtp.store.inbox(false, 10).unwrap().into_iter().map(|n| n.title).collect();
        assert_eq!(notes, ["Heron could not sign in to send mail"], "said once");

        // A server that is only busy at sign-in is not a refusal.
        let busy = smtp_at(scripted_smtp("454 try later\r\n", true, Arc::new(Mutex::new(0))).await);
        assert_eq!(busy.post("sam@example.org", None, "Friday.").await, Delivery::Retry { after: Some(60) });
    }

    #[test]
    fn a_reconnect_with_the_same_password_does_not_say_a_refusal_again() {
        let last = Mutex::new(None);
        assert!(differs_from_last(&last, "one"), "the first start");
        assert!(!differs_from_last(&last, "one"), "a reconnect");
        assert!(differs_from_last(&last, "two"), "a new app password");
        assert!(!differs_from_last(&last, "two"));
    }

    #[tokio::test]
    async fn a_lost_answer_after_the_mail_was_handed_over_is_a_counted_attempt() {
        // The mail may already be out, so it must not be sent again all day.
        let smtp = smtp_at(scripted_smtp("235 ok\r\n", false, Arc::new(Mutex::new(0))).await);
        assert_eq!(smtp.post("sam@example.org", None, "Friday.").await, Delivery::Retry { after: Some(60) });
    }

    #[tokio::test]
    async fn a_mail_server_that_cannot_be_reached_is_not_a_counted_attempt() {
        // A port nothing listens on: bound, read, and closed again.
        let port = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap().local_addr().unwrap().port();
        let smtp = smtp_at(port);
        assert_eq!(smtp.post("sam@example.org", None, "Friday.").await, Delivery::Unreached);
        assert!(smtp.store.inbox(false, 10).unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_reply_sent_again_after_a_lost_acknowledgement_carries_the_same_message_id() {
        let messages = Arc::new(Mutex::new(vec![]));
        let mailbox = Mailbox { address: ME.into(), imap_host: "127.0.0.1".into(), imap_port: 1, smtp_host: "127.0.0.1".into(), smtp_port: fake_smtp(messages.clone()).await };
        let smtp = Smtp { mailbox, password: "P".into(), store: crate::store::Store::in_memory().unwrap() };
        for text in ["Friday.", "Friday.", "Monday."] {
            assert!(matches!(smtp.post("sam@example.org", Some("t1"), text).await, Delivery::Sent(_)));
        }
        let ids: Vec<String> = messages.lock().unwrap().iter().map(|m| header_value(m, "Message-ID")).collect();
        assert_eq!(ids[0], ids[1], "the retry of one reply is the same mail to the receiving server, which drops the second");
        assert_ne!(ids[0], ids[2], "a different reply is a different mail");
    }

    #[tokio::test]
    async fn a_server_that_goes_silent_during_idle_ends_the_session_within_the_bound() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Email)).unwrap();
        let gateway = Gateway::new(app, Surface::Email, ME, Arc::new(crate::bot_channel::tests::Recorder::default())).unwrap();
        let (client, server) = tokio::io::duplex(4096);
        let quiet = tokio::spawn(async move {
            let mut s = BufReader::new(server);
            let mut line = String::new();
            s.read_line(&mut line).await.unwrap();
            s.get_mut().write_all(b"+ idling\r\n").await.unwrap();
            tokio::time::sleep(Duration::from_secs(30)).await;
        });
        let mut conn = Conn::new(client);
        let started = std::time::Instant::now();
        let outcome = idle_for(&mut conn, &gateway, Duration::from_millis(200), Duration::from_millis(200)).await;
        assert!(outcome.is_err(), "a dead socket is an error, so the supervisor reconnects");
        assert!(started.elapsed() < Duration::from_secs(2), "bounded by the idle wait plus one server wait");
        quiet.abort();
    }

    #[tokio::test]
    async fn a_mail_server_that_goes_quiet_ends_the_wait_instead_of_hanging() {
        // The peer is connected and never writes: a half-open connection after sleep or a dropped route.
        let (client, _quiet) = tokio::io::duplex(1024);
        let err = smtp_reply_within(&mut BufReader::new(client), Duration::from_millis(50)).await.unwrap_err();
        assert!(format!("{err:#}").contains("did not answer in time"), "{err:#}");
        let (client, _quiet) = tokio::io::duplex(1024);
        let mut imap = Conn::new(client);
        let err = within(Duration::from_millis(50), imap.line()).await.unwrap_err();
        assert!(format!("{err:#}").contains("did not answer in time"), "{err:#}");
        assert!(within(Duration::from_millis(50), async { Ok(7) }).await.is_ok_and(|n| n == 7));
    }

    /// A scripted IMAP server: one message already there, then one new message during IDLE.
    async fn fake_imap(seen: Arc<Mutex<Vec<String>>>) -> u16 {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            let mut s = BufReader::new(sock);
            s.get_mut().write_all(b"* OK IMAP4rev1 ready\r\n").await.unwrap();
            let mut examined = 0;
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let line = line.trim_end().to_string();
                if line == "DONE" {
                    continue;
                }
                let (tag, cmd) = line.split_once(' ').unwrap();
                seen.lock().unwrap().push(cmd.to_string());
                let reply = if cmd.starts_with("LOGIN") {
                    format!("{tag} OK logged in\r\n")
                } else if cmd.starts_with("CAPABILITY") {
                    format!("* CAPABILITY IMAP4rev1 IDLE\r\n{tag} OK\r\n")
                } else if cmd.starts_with("EXAMINE") {
                    examined += 1;
                    let next = if examined == 1 { 6 } else { 8 };
                    format!("* {} EXISTS\r\n* OK [UIDVALIDITY 42] ok\r\n* OK [UIDNEXT {next}] ok\r\n{tag} OK [READ-ONLY] done\r\n", next - 1)
                } else if cmd.starts_with("IDLE") {
                    s.get_mut().write_all(b"+ idling\r\n").await.unwrap();
                    if examined == 1 {
                        tokio::time::sleep(Duration::from_millis(100)).await;
                        s.get_mut().write_all(b"* 7 EXISTS\r\n").await.unwrap();
                    }
                    let mut done = String::new();
                    s.read_line(&mut done).await.unwrap();
                    format!("{tag} OK idle done\r\n")
                } else if cmd.starts_with("UID FETCH") {
                    let mut out = String::new();
                    for (uid, from, id) in [(5, "old@example.org", "<old@example.org>"), (6, "stranger@example.org", "<s@example.org>"), (7, "sam@example.org", "<m7@example.org>")] {
                        let h = format!("Authentication-Results: mx.example.com; dmarc=pass header.from=example.org\r\nFrom: <{from}>\r\nTo: {ME}\r\nSubject: Release?\r\nMessage-ID: {id}\r\nContent-Type: text/plain\r\n\r\n");
                        let b = "When is the release?\r\n";
                        out.push_str(&format!("* {uid} FETCH (UID {uid} BODY[HEADER] {{{}}}\r\n{h} BODY[TEXT]<0> {{{}}}\r\n{b})\r\n", h.len(), b.len()));
                    }
                    format!("{out}{tag} OK fetch done\r\n")
                } else {
                    format!("* BYE\r\n{tag} OK bye\r\n")
                };
                s.get_mut().write_all(reply.as_bytes()).await.unwrap();
                if cmd.starts_with("LOGOUT") {
                    break;
                }
            }
        });
        port
    }

    async fn fake_smtp(messages: Arc<Mutex<Vec<String>>>) -> u16 {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            loop {
                let (sock, _) = listener.accept().await.unwrap();
                let messages = messages.clone();
                tokio::spawn(async move {
                    let mut s = BufReader::new(sock);
                    s.get_mut().write_all(b"220 fake ESMTP\r\n").await.unwrap();
                    let mut data = false;
                    let mut body = String::new();
                    loop {
                        let mut line = String::new();
                        if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                            break;
                        }
                        if data {
                            if line == ".\r\n" {
                                data = false;
                                messages.lock().unwrap().push(std::mem::take(&mut body));
                                s.get_mut().write_all(b"250 queued\r\n").await.unwrap();
                            } else {
                                body.push_str(&line);
                            }
                            continue;
                        }
                        let reply: &[u8] = if line.starts_with("EHLO") {
                            b"250-fake\r\n250 AUTH PLAIN\r\n"
                        } else if line.starts_with("AUTH") {
                            b"235 ok\r\n"
                        } else if line.starts_with("DATA") {
                            data = true;
                            b"354 go\r\n"
                        } else if line.starts_with("QUIT") {
                            s.get_mut().write_all(b"221 bye\r\n").await.unwrap();
                            break;
                        } else {
                            b"250 ok\r\n"
                        };
                        s.get_mut().write_all(reply).await.unwrap();
                    }
                });
            }
        });
        port
    }

    #[tokio::test]
    async fn idle_wakes_on_new_mail_answers_allowed_senders_by_smtp_and_never_old_mail() {
        let (_dir, app, llm) = app_with(vec![Message::assistant("Friday.")]).await;
        turn_on(&app.store, Some(Surface::Email)).unwrap();
        allow(&app.store, Surface::Email, Who::Person, "sam@example.org").unwrap();
        allow(&app.store, Surface::Email, Who::Person, "old@example.org").unwrap();
        let seen = Arc::new(Mutex::new(vec![]));
        let messages = Arc::new(Mutex::new(vec![]));
        let mailbox = Mailbox { address: ME.into(), imap_host: "127.0.0.1".into(), imap_port: fake_imap(seen.clone()).await, smtp_host: "127.0.0.1".into(), smtp_port: fake_smtp(messages.clone()).await };
        let task = tokio::spawn(run(app.clone(), mailbox, "APP-PASSWORD".into()));
        until("the reply is sent", || !messages.lock().unwrap().is_empty()).await;
        let sent = messages.lock().unwrap()[0].clone();
        assert!(sent.contains("To: <sam@example.org>") && sent.contains("In-Reply-To: <m7@example.org>"), "{sent}");
        let body = sent.split("\r\n\r\n").nth(1).unwrap().replace("\r\n", "");
        assert_eq!(base64::engine::general_purpose::STANDARD.decode(body.trim()).unwrap(), b"Friday.");
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(messages.lock().unwrap().len(), 1, "the stranger and the mail from before Heron connected get nothing");
        assert_eq!(llm.requests.lock().unwrap().len(), 1);
        let commands = seen.lock().unwrap().clone();
        assert!(commands.iter().any(|c| c.starts_with("EXAMINE")) && !commands.iter().any(|c| c.starts_with("SELECT") || c.contains("STORE")), "read-only: {commands:?}");
        assert_eq!(cursor(&app.store), Some((42, 7)));
        assert!(app.store.kv_get(&reply_key(&short("<s@example.org>"))).is_none(), "mail from a stranger leaves nothing in the store");
        assert!(app.store.kv_get(&reply_key(&short("<m7@example.org>"))).is_some(), "the allowed sender's thread keeps what a reply needs");
        crate::bot_channel::turn_off(&app.store, Some(Surface::Email)).unwrap();
        tokio::time::timeout(Duration::from_secs(5), task).await.expect("the gateway stops once email is off").unwrap().unwrap();
    }
}

#[cfg(test)]
#[path = "bug_props/email_bot.rs"]
mod bug_properties;
