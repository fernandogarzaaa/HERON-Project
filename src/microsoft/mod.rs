//! Microsoft Teams and the other Microsoft 365 apps: OneDrive, SharePoint, the calendar, To Do and
//! OneNote, through Microsoft Graph with the owner's own sign-in.
//!
//! This sign-in is separate from the one for Outlook mail (`crate::oauth`). The owner picks the parts they
//! want, and only those permissions are asked for, so an administrator who refuses Teams blocks neither
//! mail nor OneDrive. Microsoft offers Teams to work and school accounts only.
//!
//! What is kept: each account's name, its parts and its switches in the database, its tokens in the
//! vault, and the names of chats, channels and tasks and the first words of channel posts Heron was shown,
//! which the approval cards need. Messages and files are read when they are asked for and are not kept. See docs/features/microsoft.md.

pub mod change;
mod graph;
pub mod look;
pub mod sign_in;
pub mod tool;
pub mod watch;
#[cfg(test)]
pub(crate) mod tests;

use crate::config::Config;
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::{Mutex, MutexGuard};

const ACCOUNTS: &str = "microsoft:accounts";
pub const MAX_ACCOUNTS: usize = 5;
/// Names kept for one account. Looking again brings back one that was dropped.
const MAX_NAMES: usize = 500;

/// Serializes every change of the accounts and their tokens. Not re-entrant.
static WRITES: Mutex<()> = Mutex::new(());

fn writes() -> MutexGuard<'static, ()> {
    WRITES.lock().unwrap_or_else(|e| e.into_inner())
}

/// What the owner can connect, each with its own permissions.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Part {
    Chats,
    Channels,
    Files,
    SharedFiles,
    Calendar,
    Tasks,
    Notes,
}

impl Part {
    pub const ALL: [Part; 7] = [Part::Chats, Part::Channels, Part::Files, Part::SharedFiles, Part::Calendar, Part::Tasks, Part::Notes];

    pub fn title(self) -> &'static str {
        match self {
            Part::Chats => "Teams chats",
            Part::Channels => "Teams channels",
            Part::Files => "OneDrive",
            Part::SharedFiles => "SharePoint and shared files",
            Part::Calendar => "Outlook calendar",
            Part::Tasks => "To Do",
            Part::Notes => "OneNote",
        }
    }

    pub fn about(self) -> &'static str {
        match self {
            Part::Chats => "Read and search your chats, and send a message after your yes.",
            Part::Channels => "Read and search the channels of your teams, and post after your yes.",
            Part::Files => "Find and read your own files.",
            Part::SharedFiles => "Find and read files on your team sites and files others shared with you.",
            Part::Calendar => "Read your calendar, and add an event after your yes.",
            Part::Tasks => "Read your lists, and add or tick off a task after your yes.",
            Part::Notes => "Find and read your notes, and add a page after your yes.",
        }
    }

    /// The smallest Microsoft Graph permissions that do what [`Part::about`] says.
    pub fn scopes(self) -> &'static [&'static str] {
        match self {
            Part::Chats => &["Chat.Read", "ChatMessage.Send"],
            Part::Channels => &["Team.ReadBasic.All", "Channel.ReadBasic.All", "ChannelMessage.Read.All", "ChannelMessage.Send"],
            Part::Files => &["Files.Read"],
            Part::SharedFiles => &["Files.Read.All", "Sites.Read.All"],
            Part::Calendar => &["Calendars.ReadWrite"],
            Part::Tasks => &["Tasks.ReadWrite"],
            Part::Notes => &["Notes.Read", "Notes.Create"],
        }
    }

    /// Microsoft has no such access for a personal account.
    pub fn work_only(self) -> bool {
        matches!(self, Part::Chats | Part::Channels | Part::SharedFiles)
    }

    /// Who has to say yes in an organization, checked in Microsoft's pages on 2027-01-02. An
    /// administrator can have set other rules.
    pub fn approval(self) -> Approval {
        match self {
            Part::Channels => Approval::Always,
            Part::Chats | Part::SharedFiles | Part::Calendar | Part::Tasks => Approval::Usually,
            Part::Files | Part::Notes => Approval::Rarely,
        }
    }
}

/// Whether an administrator has to approve this for a work or school account.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Approval {
    /// Microsoft asks for an administrator in every organization.
    Always,
    /// Microsoft's own default rules leave it to an administrator.
    Usually,
    /// People may normally allow it themselves.
    Rarely,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Account {
    /// 32 hex characters that say nothing about the person.
    pub id: String,
    /// The address it signed in with.
    pub label: String,
    pub personal: bool,
    /// The owner's own id in Teams, which tells their messages from others'.
    pub me: String,
    pub parts: Vec<Part>,
    /// Heron may use it in conversations. Off until the owner switches it on.
    #[serde(default)]
    pub look: bool,
    /// Heron says once a day which Teams chats wait unread.
    #[serde(default)]
    pub notice: bool,
    #[serde(default)]
    pub signed_out: bool,
}

impl Account {
    /// The address, and which kind of account it is: a person can have both under one address.
    pub fn name(&self) -> String {
        format!("{} ({})", self.label, if self.personal { "personal" } else { "work or school" })
    }
}

/// What the vault holds for an account.
#[derive(Clone, Serialize, Deserialize, PartialEq)]
struct Held {
    refresh_token: String,
    /// The app it signed in with. The owner may set up another one later, and this token stays with its own.
    client_id: String,
    /// `common` or `organizations`, as at the sign-in.
    authority: String,
}

fn vault_key(id: &str) -> String {
    format!("microsoft_apps_{id}")
}

fn names_key(id: &str) -> String {
    format!("microsoft:names:{id}")
}

fn held(cfg: &Config, id: &str) -> Result<Option<Held>> {
    Ok(cfg.vault_only_secret_checked(&vault_key(id))?.and_then(|text| serde_json::from_str(&text).ok()))
}

pub fn accounts(store: &Store) -> Vec<Account> {
    store.kv_get(ACCOUNTS).and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

fn save_accounts(store: &Store, all: &[Account]) -> Result<()> {
    store.kv_set(ACCOUNTS, &serde_json::to_string(all)?)
}

fn edit(store: &Store, id: &str, change: impl FnOnce(&mut Account)) -> Result<Account> {
    let _guard = writes();
    edit_held(store, id, change)
}

/// [`edit`] for a caller that holds [`WRITES`].
fn edit_held(store: &Store, id: &str, change: impl FnOnce(&mut Account)) -> Result<Account> {
    let mut all = accounts(store);
    let Some(account) = all.iter_mut().find(|a| a.id == id) else { bail!("That account isn't in Heron.") };
    change(account);
    let out = account.clone();
    save_accounts(store, &all)?;
    Ok(out)
}

pub fn set_switches(store: &Store, id: &str, look: Option<bool>, notice: Option<bool>) -> Result<Account> {
    edit(store, id, |a| {
        a.look = look.unwrap_or(a.look);
        a.notice = notice.unwrap_or(a.notice);
    })
}

/// Forget an account here: its tokens, its names and its switches. The approval at Microsoft stays until
/// the owner removes it there.
pub fn disconnect(cfg: &Config, store: &Store, id: &str) -> Result<()> {
    let _guard = writes();
    let mut all = accounts(store);
    if !all.iter().any(|a| a.id == id) {
        bail!("That account isn't in Heron.");
    }
    // The token first: when that fails, the account stays listed and can be disconnected again.
    cfg.delete_vault_only_secret(&vault_key(id))?;
    graph::forget_access(cfg, id);
    store.kv_delete(&names_key(id))?;
    store.kv_delete(&watch::key(id))?;
    all.retain(|a| a.id != id);
    save_accounts(store, &all)
}

/// The chats and channels Heron was shown, by id: what an approval card calls them.
fn names(store: &Store, id: &str) -> BTreeMap<String, String> {
    store.kv_get(&names_key(id)).and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

fn remember_names(store: &Store, id: &str, new: Vec<(String, String)>) -> Result<()> {
    let _guard = writes();
    // Disconnected while it was being read: nothing of it is kept.
    if !accounts(store).iter().any(|a| a.id == id) {
        return Ok(());
    }
    let mut all = names(store, id);
    if all.len() + new.len() > MAX_NAMES {
        all.clear();
    }
    all.extend(new);
    store.kv_set(&names_key(id), &serde_json::to_string(&all)?)
}

/// How a channel is named in [`names`].
fn channel_key(team: &str, channel: &str) -> String {
    format!("{team}/{channel}")
}

/// A name somebody else chose, on one line, without characters nobody can see.
fn clean(text: &str, most: usize) -> String {
    crate::util::preview(&crate::hidden_text::strip(text).0.split_whitespace().collect::<Vec<_>>().join(" "), most)
}
