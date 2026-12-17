//! Owner pairing for Slack, Discord, iMessage and WhatsApp.
//!
//! A remote chat is ignored until it sends the code the owner just read on this Mac. That code
//! lasts five minutes, and too many wrong guesses lock pairing until the owner asks for a new one.
//! iMessage has no remote code: the owner names the handle at the computer, and Heron reads and
//! sends only for that handle. Slack, Discord and WhatsApp also refuse a body whose platform
//! signature does not check.

use crate::store::Store;
use crate::util::now_ts;
use anyhow::{bail, Context, Result};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use std::path::Path;
use std::time::Duration;

type HmacSha256 = Hmac<Sha256>;

const TTL_SECS: i64 = 5 * 60;
const MAX_WRONG: i64 = 5;
const MAX_ID: usize = 160;
const SKEW: Duration = Duration::from_secs(5 * 60);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Surface {
    Slack,
    Discord,
    Imessage,
    Whatsapp,
    Teams,
}

impl Surface {
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "slack" => Some(Self::Slack),
            "discord" => Some(Self::Discord),
            "imessage" => Some(Self::Imessage),
            "whatsapp" => Some(Self::Whatsapp),
            "teams" => Some(Self::Teams),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Slack => "slack",
            Self::Discord => "discord",
            Self::Imessage => "imessage",
            Self::Whatsapp => "whatsapp",
            Self::Teams => "teams",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Paired {
    pub account_id: String,
    pub chat_id: String,
    pub sender_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PairAttempt {
    Paired,
    Wrong,
    Locked,
    Expired,
}

fn code_key(surface: Surface) -> String {
    format!("channel_code:{}", surface.name())
}
fn exp_key(surface: Surface) -> String {
    format!("channel_code_exp:{}", surface.name())
}
fn wrong_key(surface: Surface) -> String {
    format!("channel_wrong:{}", surface.name())
}
fn lock_key(surface: Surface) -> String {
    format!("channel_locked:{}", surface.name())
}
fn pair_key(surface: Surface) -> String {
    format!("channel_pair:{}", surface.name())
}

fn id_ok(value: &str) -> bool {
    !value.is_empty() && value.len() <= MAX_ID && !value.chars().any(|c| c.is_control())
}

fn new_code() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..8].to_ascii_uppercase()
}

/// A code the owner can read. Asking again clears a lock, because only this computer can ask.
pub fn issue_code(store: &Store, surface: Surface) -> Result<String> {
    let code = new_code();
    store.kv_set(&code_key(surface), &code)?;
    store.kv_set(&exp_key(surface), &(now_ts() + TTL_SECS).to_string())?;
    store.kv_set(&wrong_key(surface), "0")?;
    store.kv_set(&lock_key(surface), "")?;
    Ok(code)
}

pub fn paired(store: &Store, surface: Surface) -> Option<Paired> {
    let text = store.kv_get(&pair_key(surface))?;
    serde_json::from_str(&text).ok()
}

/// Bind `who` when `code` is the one the owner was just shown. A wrong or late code binds nothing.
pub fn try_pair(store: &Store, surface: Surface, code: &str, who: &Paired) -> Result<PairAttempt> {
    if !id_ok(&who.account_id) || !id_ok(&who.chat_id) || !id_ok(&who.sender_id) {
        bail!("that sender is not a valid account, chat and person");
    }
    if store.kv_get(&lock_key(surface)).as_deref() == Some("1") {
        return Ok(PairAttempt::Locked);
    }
    let saved = store.kv_get(&code_key(surface)).unwrap_or_default();
    let exp = store
        .kv_get(&exp_key(surface))
        .and_then(|v| v.parse::<i64>().ok())
        .unwrap_or(0);
    if saved.is_empty() || now_ts() > exp {
        return Ok(PairAttempt::Expired);
    }
    if !same_code(&saved, code) {
        let wrong = store
            .kv_get(&wrong_key(surface))
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(0)
            + 1;
        store.kv_set(&wrong_key(surface), &wrong.to_string())?;
        if wrong >= MAX_WRONG {
            store.kv_set(&code_key(surface), &new_code())?;
            store.kv_set(&lock_key(surface), "1")?;
        }
        return Ok(PairAttempt::Wrong);
    }
    store.kv_set(&pair_key(surface), &serde_json::to_string(who)?)?;
    store.kv_set(&code_key(surface), "")?;
    store.kv_set(&wrong_key(surface), "0")?;
    Ok(PairAttempt::Paired)
}

fn same_code(saved: &str, sent: &str) -> bool {
    let tidy = |s: &str| {
        s.chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .map(|c| c.to_ascii_uppercase())
            .collect::<String>()
    };
    !saved.is_empty() && tidy(saved) == tidy(sent)
}

/// The owner at this Mac names the only iMessage handle Heron may read or text.
pub fn pair_imessage(store: &Store, handle: &str) -> Result<()> {
    let handle = handle.trim();
    if !id_ok(handle) || handle.contains('"') {
        bail!("that is not an iMessage handle");
    }
    let who = Paired {
        account_id: "local".into(),
        chat_id: handle.into(),
        sender_id: handle.into(),
    };
    store.kv_set(&pair_key(Surface::Imessage), &serde_json::to_string(&who)?)?;
    Ok(())
}

/// Forget the paired owner, so the next pairing code binds a new one. Done at the computer only.
pub fn unpair(store: &Store, surface: Surface) -> Result<()> {
    store.kv_delete(&pair_key(surface))
}

/// True only when this exact account, chat and sender is the paired owner.
pub fn is_owner(store: &Store, surface: Surface, who: &Paired) -> bool {
    paired(store, surface).as_ref() == Some(who)
}

fn hex_decode(text: &str) -> Option<Vec<u8>> {
    if !text.len().is_multiple_of(2) {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).ok())
        .collect()
}

fn hmac_hex(secret: &[u8], message: &[u8]) -> Option<String> {
    let mut mac = HmacSha256::new_from_slice(secret).ok()?;
    mac.update(message);
    Some(
        mac.finalize()
            .into_bytes()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect(),
    )
}

fn fresh(timestamp: &str, now: i64) -> bool {
    let ts = timestamp.parse::<i64>().unwrap_or(i64::MIN);
    (now - ts).unsigned_abs() <= SKEW.as_secs()
}

/// Slack signs `v0:{timestamp}:{body}` and sends `v0={hex}`. A stale timestamp is rejected.
pub fn slack_signature_ok(
    secret: &str,
    timestamp: &str,
    body: &[u8],
    header: &str,
    now: i64,
) -> bool {
    if !fresh(timestamp, now) {
        return false;
    }
    let Some(got) = header.strip_prefix("v0=") else {
        return false;
    };
    let mut message = format!("v0:{timestamp}:").into_bytes();
    message.extend_from_slice(body);
    let Some(expect) = hmac_hex(secret.as_bytes(), &message) else {
        return false;
    };
    // Compare the hex the platform sent with the hex we computed, same length only.
    got.len() == expect.len()
        && got
            .bytes()
            .zip(expect.bytes())
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0
}

/// WhatsApp signs the raw body and sends `sha256={hex}`.
pub fn whatsapp_signature_ok(secret: &str, body: &[u8], header: &str) -> bool {
    let Some(got) = header.strip_prefix("sha256=") else {
        return false;
    };
    let Some(expect) = hmac_hex(secret.as_bytes(), body) else {
        return false;
    };
    got.len() == expect.len()
        && got
            .bytes()
            .zip(expect.bytes())
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0
}

/// Discord signs `timestamp || body` with Ed25519. The public key and signature are hex.
pub fn discord_signature_ok(
    public_key_hex: &str,
    timestamp: &str,
    body: &[u8],
    signature_hex: &str,
    now: i64,
) -> bool {
    if !fresh(timestamp, now) {
        return false;
    }
    let Some(key_bytes) = hex_decode(public_key_hex) else {
        return false;
    };
    let Some(sig_bytes) = hex_decode(signature_hex) else {
        return false;
    };
    let Ok(key_bytes) = <[u8; 32]>::try_from(key_bytes) else {
        return false;
    };
    let Ok(key) = VerifyingKey::from_bytes(&key_bytes) else {
        return false;
    };
    let Ok(sig) = Signature::from_slice(&sig_bytes) else {
        return false;
    };
    let mut message = timestamp.as_bytes().to_vec();
    message.extend_from_slice(body);
    key.verify(&message, &sig).is_ok()
}

/// Accept a signed Slack or WhatsApp or Discord event only from the paired owner.
/// A body that is exactly the pairing code binds that sender and is not treated as a request.
pub fn accept_signed(
    store: &Store,
    surface: Surface,
    who: &Paired,
    body_text: &str,
    signature_ok: bool,
) -> Result<PairAttempt> {
    if !signature_ok {
        bail!("the platform signature did not check");
    }
    if paired(store, surface).is_none() {
        return try_pair(store, surface, body_text.trim(), who);
    }
    if is_owner(store, surface, who) {
        return Ok(PairAttempt::Paired);
    }
    bail!("that chat is not the paired owner");
}

/// Messages from one handle in a Messages database. The database is the caller's path.
/// A test build refuses any path outside the temporary directory.
pub fn read_imessage(db: &Path, handle: &str) -> Result<Vec<(String, bool)>> {
    #[cfg(test)]
    {
        let temp =
            dunce::canonicalize(std::env::temp_dir()).unwrap_or_else(|_| std::env::temp_dir());
        let canon = dunce::canonicalize(db).unwrap_or_else(|_| db.to_path_buf());
        if !canon.starts_with(&temp) {
            bail!("a test must not read the real Messages database");
        }
    }
    if !id_ok(handle) {
        bail!("that is not an iMessage handle");
    }
    let conn =
        rusqlite::Connection::open(db).with_context(|| format!("cannot open {}", db.display()))?;
    let mut st = conn.prepare(
        "SELECT message.text, message.is_from_me FROM message JOIN handle ON handle.ROWID = message.handle_id WHERE handle.id = ?1 ORDER BY message.ROWID",
    )?;
    let rows = st
        .query_map([handle], |r| {
            Ok((
                r.get::<_, Option<String>>(0)?.unwrap_or_default(),
                r.get::<_, i64>(1)? != 0,
            ))
        })?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

/// AppleScript that sends `text` to `handle`. The handle and text are arguments, not part of the script.
pub fn imessage_script() -> &'static str {
    r#"on run argv
  tell application "Messages"
    set targetService to 1st service whose service type = iMessage
    set targetBuddy to buddy (item 1 of argv) of targetService
    send (item 2 of argv) to targetBuddy
  end tell
end run
"#
}

/// Send only to the paired handle. On macOS this runs AppleScript. Elsewhere it refuses.
pub fn send_imessage(store: &Store, text: &str) -> Result<()> {
    let Some(who) = paired(store, Surface::Imessage) else {
        bail!("iMessage is not paired")
    };
    if text.is_empty() || text.len() > 4000 {
        bail!("that message is empty or too long");
    }
    #[cfg(target_os = "macos")]
    {
        let path = std::env::temp_dir().join(format!("heron-imessage-{}.scpt", std::process::id()));
        std::fs::write(&path, imessage_script())?;
        let status = std::process::Command::new("/usr/bin/osascript")
            .arg(&path)
            .arg(&who.chat_id)
            .arg(text)
            .status()
            .context("could not run AppleScript")?;
        let _ = std::fs::remove_file(&path);
        if !status.success() {
            bail!("Messages did not send to {}", who.chat_id);
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (who, text);
        bail!("iMessage sending uses AppleScript, which is only on macOS");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    fn who(chat: &str) -> Paired {
        Paired {
            account_id: "acct".into(),
            chat_id: chat.into(),
            sender_id: "owner".into(),
        }
    }

    #[test]
    fn a_code_pairs_one_chat_and_a_stranger_stays_out() {
        let s = store();
        let code = issue_code(&s, Surface::Slack).unwrap();
        assert_eq!(
            try_pair(&s, Surface::Slack, "nope", &who("c1")).unwrap(),
            PairAttempt::Wrong
        );
        assert!(paired(&s, Surface::Slack).is_none());
        assert_eq!(
            try_pair(&s, Surface::Slack, &code, &who("c1")).unwrap(),
            PairAttempt::Paired
        );
        assert!(is_owner(&s, Surface::Slack, &who("c1")));
        assert!(!is_owner(&s, Surface::Slack, &who("c2")));
        assert!(accept_signed(&s, Surface::Slack, &who("c2"), "hello", true).is_err());
        assert_eq!(
            accept_signed(&s, Surface::Slack, &who("c1"), "hello", true).unwrap(),
            PairAttempt::Paired
        );
        assert!(accept_signed(&s, Surface::Slack, &who("c1"), "hello", false).is_err());
    }

    #[test]
    fn five_wrong_codes_lock_pairing_until_the_owner_asks_again() {
        let s = store();
        let _ = issue_code(&s, Surface::Discord).unwrap();
        for _ in 0..5 {
            assert_eq!(
                try_pair(&s, Surface::Discord, "nope", &who("c")).unwrap(),
                PairAttempt::Wrong
            );
        }
        assert_eq!(
            try_pair(&s, Surface::Discord, "nope", &who("c")).unwrap(),
            PairAttempt::Locked
        );
        let code = issue_code(&s, Surface::Discord).unwrap();
        assert_eq!(
            try_pair(&s, Surface::Discord, &code, &who("c")).unwrap(),
            PairAttempt::Paired
        );
    }

    #[test]
    fn slack_and_whatsapp_signatures_cover_the_body() {
        let secret = "shhh";
        let body = b"hello";
        let now = 1_700_000_000;
        let mut message = b"v0:1700000000:".to_vec();
        message.extend_from_slice(body);
        let good = hmac_hex(secret.as_bytes(), &message).unwrap();
        assert!(slack_signature_ok(
            secret,
            "1700000000",
            body,
            &format!("v0={good}"),
            now
        ));
        assert!(!slack_signature_ok(
            secret,
            "1700000000",
            b"hello!",
            &format!("v0={good}"),
            now
        ));
        assert!(!slack_signature_ok(
            secret,
            "1",
            body,
            &format!("v0={good}"),
            now
        ));
        let wa = hmac_hex(secret.as_bytes(), body).unwrap();
        assert!(whatsapp_signature_ok(secret, body, &format!("sha256={wa}")));
        assert!(!whatsapp_signature_ok(
            secret,
            b"nope",
            &format!("sha256={wa}")
        ));
    }

    #[test]
    fn a_discord_signature_must_match_the_public_key() {
        let key = SigningKey::from_bytes(&[7u8; 32]);
        let body = b"ping";
        let mut message = b"1700000000".to_vec();
        message.extend_from_slice(body);
        let sig = key.sign(&message);
        let pub_hex: String = key
            .verifying_key()
            .as_bytes()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        let sig_hex: String = sig.to_bytes().iter().map(|b| format!("{b:02x}")).collect();
        assert!(discord_signature_ok(
            &pub_hex,
            "1700000000",
            body,
            &sig_hex,
            1_700_000_000
        ));
        assert!(!discord_signature_ok(
            &pub_hex,
            "1700000000",
            b"pong",
            &sig_hex,
            1_700_000_000
        ));
    }

    #[test]
    fn imessage_reads_only_the_paired_handle_from_a_temporary_database() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("chat.db");
        let conn = rusqlite::Connection::open(&db).unwrap();
        conn.execute_batch(
            "CREATE TABLE handle(ROWID INTEGER PRIMARY KEY, id TEXT);
             CREATE TABLE message(ROWID INTEGER PRIMARY KEY, handle_id INTEGER, text TEXT, is_from_me INTEGER);
             INSERT INTO handle(id) VALUES ('owner@icloud.com'), ('other@icloud.com');
             INSERT INTO message(handle_id, text, is_from_me) VALUES (1, 'hello', 0), (2, 'secret', 0);",
        ).unwrap();
        let rows = read_imessage(&db, "owner@icloud.com").unwrap();
        assert_eq!(rows, vec![("hello".into(), false)]);
        assert!(read_imessage(
            Path::new("/Users/someone/Library/Messages/chat.db"),
            "owner@icloud.com"
        )
        .is_err());
    }

    #[test]
    fn sending_without_a_paired_handle_is_refused() {
        let s = store();
        assert!(send_imessage(&s, "hi").is_err());
        pair_imessage(&s, "owner@icloud.com").unwrap();
        assert_eq!(
            paired(&s, Surface::Imessage).unwrap().chat_id,
            "owner@icloud.com"
        );
        #[cfg(not(target_os = "macos"))]
        assert!(send_imessage(&s, "hi")
            .unwrap_err()
            .to_string()
            .contains("AppleScript"));
    }
}
