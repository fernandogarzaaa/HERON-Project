//! Once a day, for an account the owner switched this on for: how many Teams chats wait unread, and whose.
//!
//! Not more often: Microsoft's rules let an app ask Teams for changes once a day. Being told at once needs
//! a public web address that Microsoft can call, which a Heron at home has not got.

use super::graph::Graph;
use super::{accounts, look, Account, Part};
use crate::app::App;
use crate::store::Store;
use anyhow::Result;
use chrono::{DateTime, Local, TimeZone, Timelike, Utc};

const DAY: i64 = 24 * 60 * 60;
/// Nobody wants to hear of it earlier.
const FROM_HOUR: u32 = 9;
const NAMED: usize = 3;

/// When an account was last asked about, or when the notice was first switched on.
pub(super) fn key(id: &str) -> String {
    format!("microsoft:watch:{id}")
}

/// The notice's words, or none when nothing new waits. No message text, only who it is from.
fn words(chats: &[serde_json::Value], account: &Account, since: i64) -> Option<String> {
    let names: Vec<String> = chats.iter().filter(|c| look::unread_since(c, &account.me).is_some_and(|at| at.timestamp() > since)).map(|c| look::chat_name(c, &account.me)).collect();
    let n = names.len();
    let list = names.iter().take(NAMED).cloned().collect::<Vec<_>>().join("; ");
    match n {
        0 => None,
        1 => Some(format!("One Teams chat has something you haven't read: {list}.")),
        _ if n > NAMED => Some(format!("{n} Teams chats have something you haven't read: {list}, and {} more.", n - NAMED)),
        _ => Some(format!("{n} Teams chats have something you haven't read: {list}.")),
    }
}

/// Whether `account` is to be asked about now, and since when. It is written down before the request, so a
/// failed one is not repeated until the next day.
fn due(store: &Store, account: &Account, now: i64, hour: u32) -> Result<Option<i64>> {
    if !account.notice || account.signed_out || !account.parts.contains(&Part::Chats) {
        return Ok(None);
    }
    let Some(last) = store.kv_get(&key(&account.id)).and_then(|v| v.parse::<i64>().ok()) else {
        // What was there before the switch is not news.
        store.kv_set(&key(&account.id), &now.to_string())?;
        return Ok(None);
    };
    if now - last < DAY || hour < FROM_HOUR {
        return Ok(None);
    }
    store.kv_set(&key(&account.id), &now.to_string())?;
    Ok(Some(last))
}

impl App {
    pub async fn microsoft_tick(&self) -> Result<()> {
        self.microsoft_tick_at(Utc::now()).await
    }

    pub(crate) async fn microsoft_tick_at(&self, now: DateTime<Utc>) -> Result<()> {
        if self.paused() {
            return Ok(());
        }
        let hour = Local.from_utc_datetime(&now.naive_utc()).hour();
        let mut failed = None;
        for account in accounts(&self.store) {
            let Some(since) = due(&self.store, &account, now.timestamp(), hour)? else { continue };
            let cfg = self.cfg();
            let g = Graph { cfg: &cfg, store: &self.store, account: &account, part: Part::Chats };
            match look::chat_list(&g).await {
                Ok(chats) => {
                    // Switched off or disconnected in the meantime: nothing is said.
                    let still = accounts(&self.store).iter().any(|a| a.id == account.id && a.notice);
                    if let Some(text) = words(&chats, &account, since).filter(|_| still) {
                        self.notify(&cfg, &format!("Microsoft Teams, {}", account.label), &text, crate::brief::NoticeKind::Other, crate::alerts::Priority::Normal);
                    }
                }
                Err(e) => failed = Some(e),
            }
        }
        failed.map_or(Ok(()), Err)
    }
}
