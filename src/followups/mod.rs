//! Follow-ups: who owes the owner a reply, who promised what, and what the owner promised.
//!
//! They come from calls an agent joined ([`crate::calls`]) and, once the owner turns it on, from the
//! mail they sent and the mail of people they write to. See docs/designs/follow-ups.md.
//!
//! What a model reports is checked here before it counts: the words it quotes must stand in the text it
//! read, and who said them is taken from the text, never from the model. Nothing here sends anything, and
//! nothing starts without the owner.

pub mod read;
pub mod run;
pub mod tool;

use crate::store::Store;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};

const ITEMS: &str = "followups:items";
const SETTINGS: &str = "followups:settings";
const ME: &str = "followups:me";
/// Rows kept. Closed ones go first, the oldest first.
const KEEP: usize = 400;
const KEEP_NAMES: usize = 50;
const DAY: i64 = 86_400;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Side {
    /// Someone owes the owner something.
    Theirs,
    /// The owner said they would do it.
    Mine,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    /// An answer to mail the owner sent.
    Reply,
    /// Something someone said they would do.
    Promise,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    Open,
    /// The answer came.
    Answered,
    Done,
    /// The owner said it was not one.
    Dropped,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FollowUp {
    pub id: String,
    pub side: Side,
    /// In a call, the speaker has a name the owner goes by. Only the owner can say that it was them.
    #[serde(default)]
    pub maybe_me: bool,
    pub kind: Kind,
    /// Who owes it, or whom the owner promised it to when that is known.
    pub who: String,
    pub address: String,
    /// What is owed, in a model's words.
    pub what: String,
    /// The words it came from, exactly.
    pub quote: String,
    /// YYYY-MM-DD, when a day was named.
    pub due: Option<String>,
    /// `call:<id>`, or the mail source and message it came from.
    pub origin: String,
    pub reference: String,
    /// The mail's thread, as its service names it.
    pub thread: String,
    /// "Google Meet call", or the mail's subject.
    pub place: String,
    pub at: i64,
    pub state: State,
    /// Not to be brought up before this.
    pub quiet_until: Option<i64>,
    /// The owner was told that it is due.
    pub told: bool,
    /// It was offered as a suggestion card.
    pub offered: bool,
    pub draft: String,
    /// The conversation that started on it.
    pub session: String,
}

impl FollowUp {
    pub fn from_call(&self) -> bool {
        self.origin.starts_with("call:")
    }

    /// When it is time to do something about it.
    pub fn due_at(&self, wait_days: u8) -> i64 {
        let named = self.due.as_deref().and_then(day_start).map(|start| match self.side {
            // Theirs is late once the day is over. The owner's own comes up on the morning of the day.
            Side::Theirs => start + DAY,
            Side::Mine => start + 8 * 3600,
        });
        let at = named.unwrap_or(self.at + i64::from(wait_days) * DAY);
        at.max(self.quiet_until.unwrap_or(0))
    }
}

/// The start of a `YYYY-MM-DD` day here.
fn day_start(day: &str) -> Option<i64> {
    let day = chrono::NaiveDate::parse_from_str(day, "%Y-%m-%d").ok()?;
    day.and_hms_opt(0, 0, 0)?.and_local_timezone(chrono::Local).earliest().map(|t| t.timestamp())
}

/// "Thursday 24 December 2026", as a model needs it to work out "by Friday".
pub(crate) fn day_name(ts: i64) -> String {
    chrono::DateTime::from_timestamp(ts, 0).map(|d| d.with_timezone(&chrono::Local).format("%A %-d %B %Y").to_string()).unwrap_or_default()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Read sent mail, and mail from the people it went to.
    pub mail: bool,
    /// Days without an answer before it is brought up.
    pub wait_days: u8,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { mail: false, wait_days: 3 }
    }
}

pub fn settings(store: &Store) -> Settings {
    store.kv_get(SETTINGS).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

pub fn save_settings(store: &Store, s: &Settings) -> Result<()> {
    if !(1..=30).contains(&s.wait_days) {
        bail!("Choose between 1 and 30 days.");
    }
    store.kv_set(SETTINGS, &serde_json::to_string(s)?)
}

/// Every row, the newest first.
pub fn list(store: &Store) -> Vec<FollowUp> {
    store.kv_get(ITEMS).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

pub fn get(store: &Store, id: &str) -> Result<FollowUp> {
    list(store).into_iter().find(|f| f.id == id).context("unknown_follow_up")
}

/// Change the rows in one step, so a pass and the owner's click cannot undo each other.
fn edit<T>(store: &Store, how: impl FnOnce(&mut Vec<FollowUp>) -> T) -> Result<T> {
    let mut out = None;
    store.kv_update(ITEMS, |old| {
        let old = old.unwrap_or_default();
        let mut items: Vec<FollowUp> = match serde_json::from_str(&old) {
            Ok(items) => items,
            Err(_) if old.is_empty() => vec![],
            // Rows this version cannot read are left as they are.
            Err(_) => return old,
        };
        out = Some(how(&mut items));
        serde_json::to_string(&items).unwrap_or(old)
    })?;
    out.context("The follow-ups on this computer could not be read.")
}

/// Change the rows and put the note `how` gives in the inbox, both or neither. With no note, nothing changes.
fn edit_telling(store: &Store, how: impl FnOnce(&mut Vec<FollowUp>) -> Option<(String, String)>) -> Result<Option<(String, String)>> {
    store.kv_update_telling(ITEMS, |old| {
        // Rows this version cannot read are left as they are.
        let Some(mut items) = old.and_then(|t| serde_json::from_str::<Vec<FollowUp>>(&t).ok()) else { return Ok(None) };
        let Some((title, body)) = how(&mut items) else { return Ok(None) };
        Ok(Some((serde_json::to_string(&items)?, title, body)))
    })
}

pub fn change(store: &Store, id: &str, how: impl FnOnce(&mut FollowUp)) -> Result<FollowUp> {
    edit(store, |items| {
        items.iter_mut().find(|f| f.id == id).map(|f| {
            how(f);
            f.clone()
        })
    })?
    .context("unknown_follow_up")
}

/// Letters and digits only, lower case, so spacing and punctuation do not hide a match.
pub(crate) fn plain(text: &str) -> String {
    text.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(str::to_lowercase).collect::<Vec<_>>().join(" ")
}

/// Add what was found. One already here, closed ones included, is not added again. A newer mail in a
/// thread that still waits for its answer starts the wait again.
pub fn add(store: &Store, found: Vec<FollowUp>) -> Result<usize> {
    edit(store, |items| {
        let mut added = 0;
        for f in found {
            if items.iter().any(|x| x.origin == f.origin && x.reference == f.reference && x.kind == f.kind && plain(&x.quote) == plain(&f.quote)) {
                continue;
            }
            let waits = |x: &&mut FollowUp| f.kind == Kind::Reply && x.kind == Kind::Reply && x.state == State::Open && x.origin == f.origin && !f.thread.is_empty() && x.thread == f.thread;
            if let Some(old) = items.iter_mut().find(waits) {
                if f.at > old.at {
                    *old = FollowUp { id: old.id.clone(), ..f };
                }
                continue;
            }
            items.push(f);
            added += 1;
        }
        items.sort_by_key(|f| std::cmp::Reverse(f.at));
        while items.len() > KEEP {
            let last = items.iter().rposition(|f| f.state != State::Open).unwrap_or(items.len() - 1);
            items.remove(last);
        }
        added
    })
}

/// Close a row, and take down the card that offered it.
pub fn close(store: &Store, id: &str, state: State) -> Result<FollowUp> {
    let f = change(store, id, |f| f.state = state)?;
    retire_card(store, id)?;
    Ok(f)
}

/// Bring it up again after `days`. After a nudge the wait starts again in the same way.
pub fn later(store: &Store, id: &str, days: u8, now: i64) -> Result<FollowUp> {
    if !(1..=90).contains(&days) {
        bail!("Choose between 1 and 90 days.");
    }
    let f = change(store, id, |f| {
        f.quiet_until = Some(now + i64::from(days) * DAY);
        f.told = false;
    })?;
    retire_card(store, id)?;
    Ok(f)
}

/// The conversation that works on it, whichever button started it.
pub fn started(store: &Store, id: &str, session: &str) -> Result<()> {
    change(store, id, |f| f.session = session.into())?;
    Ok(())
}

fn retire_card(store: &Store, id: &str) -> Result<()> {
    for card in store.list_cards(true, 200)? {
        if card_for(&card) == Some(id) {
            store.answer_card(card.id, "expired", None, None)?;
        }
    }
    Ok(())
}

/// The follow-up a suggestion card would start on.
pub fn card_for(card: &crate::store::Card) -> Option<&str> {
    card.params["follow_up"].as_str().filter(|_| card.kind == crate::proactive::Kind::KeepPromise.as_str())
}

/// Forget what came from a mail account that was disconnected.
pub fn forget_origin(store: &Store, origin: &str) -> Result<()> {
    drop_from(store, origin)?;
    run::start_over(store)
}

/// Forget what was promised in a call the owner deleted.
pub fn forget_call(store: &Store, call: &str) -> Result<()> {
    drop_from(store, &format!("call:{call}"))
}

fn drop_from(store: &Store, origin: &str) -> Result<()> {
    let mut gone = vec![];
    edit(store, |items| {
        gone = items.iter().filter(|f| f.origin == origin).map(|f| f.id.clone()).collect();
        items.retain(|f| f.origin != origin);
    })?;
    for id in gone {
        retire_card(store, &id)?;
    }
    Ok(())
}

/// The names the owner goes by in calls.
pub fn my_names(store: &Store) -> Vec<String> {
    store.kv_get(ME).unwrap_or_default().lines().filter(|l| !l.is_empty()).map(str::to_string).collect()
}

pub fn is_me(names: &[String], speaker: &str) -> bool {
    names.iter().any(|n| plain(n) == plain(speaker) && !plain(n).is_empty())
}

/// The owner says that a speaker in one call was them, or was not. What that speaker promised there
/// changes side; other calls stay as they are, because anyone can take that name in them.
pub fn set_me(store: &Store, call: &str, speaker: &str, me: bool) -> Result<()> {
    let speaker = speaker.split_whitespace().collect::<Vec<_>>().join(" ");
    if plain(&speaker).is_empty() || speaker.chars().count() > 80 {
        bail!("That is not a name from a call.");
    }
    let (mut left, mut elsewhere, mut was_mine) = (vec![], false, false);
    edit(store, |items| {
        for f in items.iter_mut().filter(|f| f.from_call() && plain(&f.who) == plain(&speaker)) {
            if f.reference != call {
                elsewhere |= f.side == Side::Mine;
                continue;
            }
            was_mine |= f.side == Side::Mine;
            f.side = if me { Side::Mine } else { Side::Theirs };
            f.maybe_me = false;
            f.told = false;
            if !me {
                left.push(f.id.clone());
            }
        }
    })?;
    // Taken back in the only call it was said about, the name is forgotten. A "no" to a guess keeps it.
    if me || (was_mine && !elsewhere) {
        store.kv_update(ME, |old| {
            let mut names: Vec<String> = old.unwrap_or_default().lines().filter(|l| !l.is_empty() && plain(l) != plain(&speaker)).map(str::to_string).collect();
            if me {
                names.insert(0, speaker.clone());
            }
            names.truncate(KEEP_NAMES);
            names.join("\n")
        })?;
    }
    // A card offers work on the owner's own promises only.
    for id in left {
        retire_card(store, &id)?;
    }
    Ok(())
}

/// Whether anything that came from mail is kept.
pub fn has_mail(store: &Store) -> bool {
    list(store).iter().any(|f| !f.from_call()) || run::knows_people(store)
}

/// Remove everything that came from mail.
pub fn forget_mail(store: &Store) -> Result<()> {
    let mut origins: Vec<String> = list(store).into_iter().filter(|f| !f.from_call()).map(|f| f.origin).collect();
    origins.sort();
    origins.dedup();
    for origin in origins {
        forget_origin(store, &origin)?;
    }
    run::start_over(store)
}

/// Whether the background pass has anything to do.
pub fn active(store: &Store) -> bool {
    settings(store).mail || list(store).iter().any(|f| f.state == State::Open)
}

fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..12].to_string()
}

#[cfg(test)]
pub(crate) mod tests;
