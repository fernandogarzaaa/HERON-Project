//! Statements that banks and wallets sent to the owner's mail. Heron opens only files attached to mail whose
//! sender the owner's mail server confirmed, and asks for the password of a locked one. It keeps what is
//! waiting, and neither a file nor a password. No AI model takes part.

use super::{File, LOCKED, MAX_FILE, WRONG_PASSWORD};
use crate::app::App;
use crate::followups::run::{lines, mark, remember, MAILBOX};
use crate::mail::WithFiles;
use crate::money::read::LOOK_BACK_DAYS;
use crate::money::{settings, DAY};
use crate::oauth::{connected_accounts, AccountRef, Provider, ProviderHttp};
use crate::store::Store;
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::sync::Mutex;

/// Mail already looked at, one reference a line.
const READ: &str = "money:found_read";
const KEEP_READ: usize = 3000;
/// Files that wait for the owner, or that Heron left, as JSON.
const FOUND: &str = "money:found";
const KEEP_FOUND: usize = 200;
const LAST: &str = "money:found_last";
const STATUS: &str = "money:found_status";
const EVERY: i64 = 60 * 60;
/// Mails in one pass, and files in one press of the button.
const ROOM: usize = 12;
const TOO_LARGE: &str = "This file is too large to fetch. Add it on the Bills page yourself.";
const UNCHECKED: &str = "Heron could not check who sent this mail, so it opened nothing. If it is from your bank, add the file on the Bills page yourself.";
static ONE: Mutex<()> = Mutex::new(());

/// Where each one's mail comes from. An address below one of these counts as well.
pub const SENDERS: &[(&str, &[&str])] = &[
    ("GCash", &["gcash.com"]),
    ("Maya", &["maya.ph", "mayabank.ph", "paymaya.com"]),
    ("GrabPay", &["grab.com"]),
    ("BDO", &["bdo.com.ph"]),
    ("BPI", &["bpi.com.ph"]),
    ("Metrobank", &["metrobank.com.ph"]),
    ("UnionBank", &["unionbankph.com"]),
    ("Landbank", &["landbank.com"]),
    ("GoTyme", &["gotyme.com.ph"]),
    ("MariBank", &["maribank.ph", "seabank.ph"]),
    ("Security Bank", &["securitybank.com", "securitybank.com.ph"]),
    ("RCBC", &["rcbc.com"]),
    ("PNB", &["pnb.com.ph"]),
    ("China Bank", &["chinabank.ph"]),
    ("EastWest", &["eastwestbanker.com"]),
    ("PSBank", &["psbank.com.ph"]),
    ("DBP", &["dbp.ph"]),
    ("CIMB", &["cimbbank.com.ph", "cimb.com"]),
    ("Tonik", &["tonikbank.com"]),
];

/// The bank or wallet an address belongs to.
fn bank_of(address: &str) -> Option<&'static str> {
    let (_, host) = address.rsplit_once('@')?;
    let host = host.to_ascii_lowercase();
    let own = |d: &str| host.strip_suffix(d).is_some_and(|rest| rest.is_empty() || rest.ends_with('.'));
    SENDERS.iter().find(|(_, all)| all.iter().any(|d| own(d))).map(|(name, _)| *name)
}

/// A file Heron found and did not add.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Found {
    id: String,
    /// Which mail account.
    origin: String,
    reference: String,
    /// Which of the mail's files.
    file: usize,
    bank: String,
    at: i64,
    /// Why it was left. Empty when it only waits for its password.
    #[serde(default)]
    why: String,
}

fn found(store: &Store) -> Vec<Found> {
    store.kv_get(FOUND).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

fn edit(store: &Store, how: impl FnOnce(&mut Vec<Found>)) -> Result<()> {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let mut all = found(store);
    how(&mut all);
    all.sort_by_key(|f| std::cmp::Reverse(f.at));
    all.truncate(KEEP_FOUND);
    store.kv_set(FOUND, &serde_json::to_string(&all)?)
}

/// Files of one bank that wait for their password.
#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Waiting {
    pub bank: String,
    pub files: usize,
    /// When the newest was sent.
    pub at: i64,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Left {
    pub id: String,
    pub bank: String,
    pub at: i64,
    pub why: String,
}

/// For the screen.
#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Shown {
    pub on: bool,
    /// An account whose attached files Heron can read is connected.
    pub ready: bool,
    pub looked_at: i64,
    pub note: String,
    pub waiting: Vec<Waiting>,
    pub left: Vec<Left>,
}

/// What a press of the button came to.
#[derive(Debug, Default, PartialEq, Eq, Serialize)]
pub struct Opened {
    pub files: usize,
    pub payments: usize,
    /// Opened, but no statement that Heron can read.
    pub left: usize,
    /// Another password is needed.
    pub wrong: usize,
    /// More wait for another press.
    pub more: usize,
}

/// A mail account with files.
enum Inbox {
    Account(AccountRef),
    Imap(crate::config::EmailConfig),
}

impl Inbox {
    fn origin(&self) -> String {
        match self {
            Inbox::Account(a) => a.mail_source(),
            Inbox::Imap(_) => MAILBOX.into(),
        }
    }

    fn name(&self) -> &str {
        match self {
            Inbox::Account(a) => a.provider.name(),
            Inbox::Imap(_) => "your mailbox",
        }
    }
}

fn inboxes(app: &App) -> Vec<Inbox> {
    let cfg = app.cfg();
    let mut all: Vec<Inbox> = Provider::ALL.into_iter().flat_map(|p| connected_accounts(&cfg, p).unwrap_or_default()).map(Inbox::Account).collect();
    all.extend(cfg.sources.email.clone().map(Inbox::Imap));
    all
}

pub fn shown(app: &App) -> Shown {
    let store = &app.store;
    let text = store.kv_get(STATUS).unwrap_or_default();
    let (looked_at, note) = text.split_once(' ').and_then(|(t, note)| Some((t.parse().ok()?, note.to_string()))).unwrap_or_default();
    let mut waiting: Vec<Waiting> = vec![];
    let mut left = vec![];
    for f in found(store) {
        match waiting.iter_mut().find(|w| w.bank == f.bank) {
            _ if !f.why.is_empty() => left.push(Left { id: f.id, bank: f.bank, at: f.at, why: f.why }),
            Some(w) => w.files += 1,
            None => waiting.push(Waiting { bank: f.bank, files: 1, at: f.at }),
        }
    }
    Shown { on: settings(store).statements_mail, ready: !inboxes(app).is_empty(), looked_at, note, waiting, left }
}

/// As the switch is turned on, everything is looked at again: payments that are there already count once.
/// Turned off, what was waiting goes.
pub fn switched(store: &Store) -> Result<()> {
    for key in [READ, LAST, STATUS] {
        store.kv_delete(key)?;
    }
    edit(store, |all| all.clear())
}

/// Look again at the next tick.
#[cfg(test)]
pub(crate) fn look_soon(store: &Store) -> Result<()> {
    store.kv_delete(LAST)
}

/// The owner doesn't want to hear of this file again.
pub fn dismiss(store: &Store, id: &str) -> Result<()> {
    edit(store, |all| all.retain(|f| f.id != id))
}

/// What one pass came to, for the owner's notice.
#[derive(Default)]
struct Pass {
    added: usize,
    locked: usize,
}

impl App {
    pub(crate) async fn statement_mail_tick(&self, http: &ProviderHttp, now: i64) -> Result<()> {
        let store = &self.store;
        let last: i64 = store.kv_get(LAST).and_then(|v| v.parse().ok()).unwrap_or(0);
        if !settings(store).statements_mail || now - last < EVERY {
            return Ok(());
        }
        store.kv_set(LAST, &now.to_string())?;
        let mut pass = Pass::default();
        let (mut trouble, mut more) = (vec![], false);
        for inbox in inboxes(self) {
            match self.statements_of(http, &inbox, now, &mut pass).await {
                Ok(rest) => more |= rest,
                Err(e) => {
                    eprintln!("heron: {} could not be looked through for statements: {e:#}", inbox.name());
                    trouble.push(inbox.name().to_string());
                }
            }
        }
        if more {
            store.kv_set(LAST, &(now - EVERY + 600).to_string())?;
        }
        trouble.dedup();
        let note = match (trouble.is_empty(), more) {
            (false, _) => format!("Could not read mail from {}.", trouble.join(" and ")),
            (true, true) => "Heron is still going through older mail.".into(),
            (true, false) => String::new(),
        };
        store.kv_set(STATUS, &format!("{now} {note}"))?;
        self.tell_statements(&pass);
        Ok(())
    }

    /// One notice for a pass. It may show on a locked screen, so it names no bank and no sum.
    fn tell_statements(&self, pass: &Pass) {
        let files = |n: usize| if n == 1 { "1 statement".to_string() } else { format!("{n} statements") };
        let (title, body) = match (pass.added, pass.locked) {
            (0, 0) => return,
            (added, 0) => ("Statements added", format!("Heron added {} from your mail.", files(added))),
            (0, locked) => ("A statement needs its password", format!("Heron found {} in your mail. Open “Philippine banks and e-wallets” to type the password.", files(locked))),
            (added, locked) => ("A statement needs its password", format!("Heron added {} from your mail. {} more: open “Philippine banks and e-wallets” to type the password.", files(added), files(locked))),
        };
        self.notify(&self.cfg(), title, &body, crate::brief::NoticeKind::Other, crate::alerts::Priority::Normal);
    }

    /// New mail of one account. Says whether there is more than one pass takes.
    async fn statements_of(&self, http: &ProviderHttp, inbox: &Inbox, now: i64, pass: &mut Pass) -> Result<bool> {
        let (store, origin) = (&self.store, inbox.origin());
        let domains: Vec<&str> = SENDERS.iter().flat_map(|(_, all)| all.iter().copied()).collect();
        let known: HashSet<String> = lines(store, READ).into_iter().collect();
        let known = |id: &str| known.contains(&mark(&origin, id));
        let new = match inbox {
            Inbox::Account(a) => crate::oauth::mail_with_files(self, http, a, &domains, ROOM, known).await?,
            Inbox::Imap(e) => {
                let password = self.cfg().secret("email_password").context("The saved email password is missing.")?;
                crate::mail::mail_from(&e.host, e.port, e.tls, &e.username, &password, &domains, now - LOOK_BACK_DAYS * DAY, ROOM, known).await?
            }
        };
        let more = new.len() > ROOM;
        let mut failed = vec![];
        for id in new.into_iter().take(ROOM) {
            // Marked first: a file that stops Heron must not do so at every start.
            remember(store, READ, vec![mark(&origin, &id)], KEEP_READ)?;
            let mail = match self.fetch(http, inbox, &id).await {
                Ok(mail) => mail,
                Err(e) => {
                    store.kv_update(READ, |all| {
                        let gone = mark(&origin, &id);
                        all.unwrap_or_default().lines().filter(|l| *l != gone).collect::<Vec<_>>().join("\n")
                    })?;
                    // One odd mail doesn't hold up the others. Two say that the mail server is the trouble.
                    failed.push(e);
                    if failed.len() > 1 {
                        break;
                    }
                    continue;
                }
            };
            // A search for a domain also finds it in a name, and a forged mail is not worth a word.
            let Some(bank) = bank_of(&mail.sender).filter(|_| mail.checked != Some(false)) else { continue };
            let one = |file: usize, why: &str| Found { id: crate::util::sha256_hex(format!("{origin} {id} {file}").as_bytes())[..16].to_string(), origin: origin.clone(), reference: id.clone(), file, bank: bank.into(), at: mail.at, why: why.into() };
            let mut keep = vec![];
            if mail.checked.is_none() {
                keep.push(one(0, UNCHECKED));
            }
            for (n, file) in mail.files.into_iter().enumerate() {
                if file.bytes.is_empty() {
                    keep.push(one(n, TOO_LARGE));
                    continue;
                }
                match self.take_in(file, "", bank).await {
                    Ok(_) => pass.added += 1,
                    Err(e) if e.to_string() == LOCKED => {
                        pass.locked += 1;
                        keep.push(one(n, ""));
                    }
                    Err(e) => keep.push(one(n, &e.to_string())),
                }
            }
            // Switched off meanwhile, nothing is left waiting.
            if !settings(store).statements_mail {
                return Ok(false);
            }
            edit(store, |all| {
                all.retain(|f| !keep.iter().any(|k| k.id == f.id));
                all.extend(keep);
            })?;
        }
        failed.pop().map_or(Ok(more), Err)
    }

    /// One mail, with its files when its sender is a bank that was confirmed.
    async fn fetch(&self, http: &ProviderHttp, inbox: &Inbox, id: &str) -> Result<WithFiles> {
        let wanted = |sender: &str, checked: Option<bool>| checked == Some(true) && bank_of(sender).is_some();
        match inbox {
            Inbox::Account(a) => crate::oauth::files(self, http, a, id, MAX_FILE, wanted).await,
            Inbox::Imap(e) => {
                let password = self.cfg().secret("email_password").context("The saved email password is missing.")?;
                crate::mail::files_of(&e.host, e.port, e.tls, &e.username, &password, &e.authserv_id, id, wanted).await
            }
        }
    }

    /// Read a file and keep its payments.
    async fn take_in(&self, file: crate::mail::Attached, password: &str, bank: &str) -> Result<super::Added> {
        let (store, home) = (self.store.clone(), self.cfg().home.clone());
        let (password, bank) = (crate::login_import::Hidden(password.to_string().into()), bank.to_string());
        tokio::task::spawn_blocking(move || super::add(&store, &home, &File { bytes: file.bytes, name: &file.name, password: &password.0, account: &bank })).await.map_err(|_| anyhow!("Heron couldn't read this file."))?
    }

    /// Open what waits of this bank with the password the owner typed. It is used once, and not kept.
    pub async fn open_statements(&self, bank: &str, password: &str) -> Result<Opened> {
        self.open_statements_with(&ProviderHttp::Live, bank, password).await
    }

    pub(crate) async fn open_statements_with(&self, http: &ProviderHttp, bank: &str, password: &str) -> Result<Opened> {
        if password.is_empty() {
            bail!("Type the password first.");
        }
        let waiting: Vec<Found> = found(&self.store).into_iter().filter(|f| f.bank == bank && f.why.is_empty()).collect();
        if waiting.is_empty() {
            bail!("Nothing is waiting for this password.");
        }
        let all = inboxes(self);
        let mut out = Opened { more: waiting.len().saturating_sub(ROOM), ..Opened::default() };
        for f in waiting.into_iter().take(ROOM) {
            let inbox = all.iter().find(|i| i.origin() == f.origin).ok_or_else(|| anyhow!("The mail account with these statements is no longer connected."))?;
            let mail = self.fetch(http, inbox, &f.reference).await.map_err(|e| {
                eprintln!("heron: a mail with a statement could not be read: {e:#}");
                anyhow!("Heron could not get the file from your mail. Try again later.")
            })?;
            let Some(file) = mail.files.into_iter().nth(f.file) else {
                dismiss(&self.store, &f.id)?;
                continue;
            };
            match self.take_in(file, password, bank).await {
                Ok(added) => {
                    out.files += 1;
                    out.payments += added.added;
                    dismiss(&self.store, &f.id)?;
                }
                Err(e) if e.to_string() == WRONG_PASSWORD => out.wrong += 1,
                Err(e) => {
                    out.left += 1;
                    edit(&self.store, |all| all.iter_mut().filter(|a| a.id == f.id).for_each(|a| a.why = e.to_string()))?;
                }
            }
        }
        if out.files + out.left == 0 && out.wrong > 0 {
            bail!("That password opens none of these files.");
        }
        Ok(out)
    }
}
