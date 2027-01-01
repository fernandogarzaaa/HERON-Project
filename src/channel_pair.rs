//! Owner pairing for Slack, Discord and Teams.
//!
//! A remote chat is ignored until it sends the code the owner just read on this Mac. That code
//! lasts five minutes, and too many wrong guesses lock pairing until the owner asks for a new one.

use crate::store::Store;
use crate::util::now_ts;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

const TTL_SECS: i64 = 5 * 60;
const MAX_WRONG: i64 = 5;
const MAX_ID: usize = 160;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Surface {
    Slack,
    Discord,
    Teams,
}

impl Surface {
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "slack" => Some(Self::Slack),
            "discord" => Some(Self::Discord),
            "teams" => Some(Self::Teams),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Slack => "slack",
            Self::Discord => "discord",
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

/// Forget the paired owner, so the next pairing code binds a new one. Done at the computer only.
pub fn unpair(store: &Store, surface: Surface) -> Result<()> {
    store.kv_delete(&pair_key(surface))
}

#[cfg(test)]
mod tests {
    use super::*;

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
        assert_eq!(paired(&s, Surface::Slack), Some(who("c1")));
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
}
