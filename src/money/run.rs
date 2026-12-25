//! The pass on `App`: find mail about money, ask the model, check what it says, and tell the owner what
//! is near. The checks live in [`super::read`].

use super::read::{self, Mail};
use super::{Bill, Event, Found, Happens};
use crate::app::App;
use crate::followups::run::{lines, mark, remember, MAILBOX};
use crate::llm::{ChatRequest, Llm, Message};
use crate::oauth::{AccountRef, Provider, ProviderHttp};
use crate::store::Store;
use crate::util::{now_ts, redact_secrets};
use anyhow::{bail, Context, Result};
use std::collections::HashSet;

/// Mail already looked through, one reference a line, the newest first.
const READ: &str = "money:read";
const KEEP_READ: usize = 3000;
const LAST: &str = "money:last";
const STATUS: &str = "money:status";
const FAILS: &str = "money:failures";
/// The mail whose text is being worked on. One still here at the next pass stopped Heron, or was cut off.
const READING: &str = "money:reading";
/// The one that was left behind the time before.
const LEFT: &str = "money:left";
const MAX_FAILS: u32 = 3;
const EVERY: i64 = 60 * 60;
/// Mails in one model call.
const BATCH: usize = 10;
/// Model calls in one pass. The first look back takes several passes.
const CALLS: usize = 3;
/// The Mac's Mail app, which shares its inbox.
const LOCAL: &str = "mail_local";

/// What the last pass came to, for the screen: fixed words, and never a mail's.
pub fn status(store: &Store) -> (i64, String) {
    let text = store.kv_get(STATUS).unwrap_or_default();
    text.split_once(' ').and_then(|(t, note)| Some((t.parse().ok()?, note.to_string()))).unwrap_or_default()
}

pub(super) fn start_over(store: &Store) -> Result<()> {
    store.kv_delete(READ)
}

/// Look again at the next tick, as after the switch is turned on.
pub fn look_soon(store: &Store) -> Result<()> {
    store.kv_delete(LAST)
}

pub fn happens(e: &Event) -> &'static str {
    match e.what {
        Happens::Renews => "renews",
        Happens::TrialEnds => "the free trial ends",
        Happens::Due => "due",
        Happens::Dearer => "costs more",
        Happens::ChargedAfterEnd => "charged after it was cancelled",
        Happens::SaysCancelled => "a mail that Heron could not check says it was cancelled",
    }
}

/// One line of a notice. The name was checked for links and numbers to call when the row was made.
fn told_line(b: &Bill, e: &Event) -> String {
    let price = e.amount.as_ref().map(|m| format!(", {}", m.text())).unwrap_or_default();
    let day = super::day_text(&e.day);
    let line = match (e.what, &e.before) {
        (Happens::Renews, _) => format!("{} renews {} {day}{price}", b.name, if e.guessed { "about" } else { "on" }),
        (Happens::TrialEnds, _) => format!("{}: the free trial ends on {day}{price}", b.name),
        (Happens::Due, _) => format!("{} is due on {day}{price}", b.name),
        (Happens::Dearer, Some(was)) => format!("{} goes from {} to {}", b.name, was.text(), e.amount.as_ref().map(|m| m.text()).unwrap_or_default()),
        (Happens::Dearer, None) => format!("{} costs more{price}", b.name),
        (Happens::SaysCancelled, _) => format!("{}: a mail says it is cancelled, but Heron could not check who sent it", b.name),
        (Happens::ChargedAfterEnd, _) => format!("{} charged you on {day}, after you cancelled{price}", b.name),
    };
    // The name is the mail's own word. Whose mail it is stands beside it until the owner has said.
    let from = if b.mine { String::new() } else { format!(" (mail from {})", read::sender_key(&b.address)) };
    if b.is_new() { format!("{line}{from}. Check that this one is yours") } else { format!("{line}{from}") }
}

fn mail(origin: &str, m: crate::mail::Email, server: &str) -> Mail {
    let checked = crate::mail::dmarc_pass(&m.auth_results, &[server], &m.sender) == Some(true);
    let sender = crate::util::preview(&crate::hidden_text::strip(&crate::mail::sender_display(&m.from)).0, 80);
    Mail { origin: origin.into(), reference: m.id, sender, address: m.sender, subject: redact_secrets(&m.subject), text: redact_secrets(&read::gist(&m.text)), at: m.ts, checked }
}

/// Mail of the Mac's Mail app that looks like a bill by its subject.
fn local_mail(store: &Store, k: &crate::store::KnowledgeItem) -> Option<Mail> {
    let subject = k.title.to_lowercase();
    if !subject.split(|c: char| !c.is_alphanumeric()).any(|w| read::SUBJECT_WORDS.contains(&w)) || store.mail_auth(k.id).1 == Some(false) {
        return None;
    }
    let from = crate::brief::mail_from(&k.body);
    let address = crate::mail::sender_address(from)?;
    let text = k.body.split_once("\n\n")?.1.to_string();
    Some(mail(LOCAL, crate::mail::Email { id: k.reference.clone(), from: from.into(), to: String::new(), subject: k.title.clone(), date: String::new(), ts: k.ts, text, sender: address, auth_results: vec![] }, ""))
}

impl App {
    /// One look at the bills: mail when it is on and due, then what is near.
    pub async fn money_tick(&self) -> Result<()> {
        self.money_tick_with(&ProviderHttp::Live).await
    }

    pub(crate) async fn money_tick_with(&self, http: &ProviderHttp) -> Result<()> {
        // Switched off, Heron neither reads nor reminds.
        if self.paused() || !super::settings(&self.store).on {
            return Ok(());
        }
        let now = now_ts();
        let last: i64 = self.store.kv_get(LAST).and_then(|v| v.parse().ok()).unwrap_or(0);
        if now - last >= EVERY {
            self.store.kv_set(LAST, &now.to_string())?;
            let note = match self.money_mail(http, now).await {
                Ok(note) => note,
                Err(e) => {
                    eprintln!("heron: mail could not be looked through for bills: {e:#}");
                    "The AI model did not answer. Heron tries again.".into()
                }
            };
            self.store.kv_set(STATUS, &format!("{now} {note}"))?;
        }
        self.tell_money(now)
    }

    async fn money_mail(&self, http: &ProviderHttp, now: i64) -> Result<String> {
        let store = &self.store;
        let cfg = self.cfg();
        self.give_up_on_a_mail_left_twice()?;
        let known: HashSet<String> = lines(store, READ).into_iter().collect();
        let reading = |origin: &str, id: &str| {
            let _ = store.kv_set(READING, &mark(origin, id));
        };
        let mut trouble = vec![];
        let mut accounts: Vec<AccountRef> = vec![];
        for provider in Provider::ALL {
            match crate::oauth::connected_accounts(&cfg, provider) {
                Ok(found) => accounts.extend(found),
                Err(_) => trouble.push(provider.name().to_string()),
            }
        }
        let local = store.kv_get(LOCAL).is_some();
        if accounts.is_empty() && cfg.sources.email.is_none() && !local {
            return Ok(if trouble.is_empty() { "Connect your mail first.".into() } else { "Your mail accounts could not be opened.".into() });
        }
        if let Some(why) = self.background_model_held() {
            return Ok(why.into());
        }
        // 1. Mail with a telling subject that was not read before, the newest of each account.
        let room = BATCH * CALLS;
        let (mut mails, mut more) = (vec![], false);
        for account in &accounts {
            let origin = account.mail_source();
            match crate::oauth::bills(self, http, account, room, |id| known.contains(&mark(&origin, id)), |id| reading(&origin, id)).await {
                Ok(found) => {
                    more |= found.more;
                    mails.extend(found.mails.into_iter().map(|m| mail(&origin, m, "mx.google.com")));
                }
                Err(_) => trouble.push(account.provider.name().to_string()),
            }
        }
        if let Some(email) = cfg.sources.email.clone() {
            let read = async {
                let password = cfg.secret("email_password").context("The saved email password is missing.")?;
                let since = now - read::LOOK_BACK_DAYS * super::DAY;
                crate::mail::fetch_about(&email.host, email.port, email.tls, &email.username, &password, &read::SUBJECT_WORDS, since, room, |id| known.contains(&mark(MAILBOX, id)), |id| reading(MAILBOX, id)).await
            };
            match read.await {
                Ok(found) => {
                    more |= found.more;
                    let fair = found.mails.into_iter().filter(|m| crate::mail::dmarc_pass(&m.auth_results, &[email.authserv_id.as_str()], &m.sender) != Some(false));
                    mails.extend(fair.map(|m| mail(MAILBOX, m, &email.authserv_id)));
                }
                Err(_) => trouble.push("your mailbox".into()),
            }
        }
        if local {
            let stored = crate::sources::mail_between(store, now - read::LOOK_BACK_DAYS * super::DAY, now, 1000);
            let fresh = stored.iter().filter(|k| k.source == LOCAL && !known.contains(&mark(LOCAL, &k.reference)));
            let own: Vec<(String, i64)> = mails.iter().map(|m| (m.address.clone(), m.at)).collect();
            // An account Heron reads itself has the same mail.
            mails.extend(fresh.filter_map(|k| local_mail(store, k)).filter(|m| !own.iter().any(|(a, at)| *a == m.address && (at - m.at).abs() < 120)));
        }
        store.kv_delete(READING)?;
        mails.sort_by_key(|m| std::cmp::Reverse(m.at));
        more |= mails.len() > room;
        mails.truncate(room);
        // 2. What cannot be a bill never reaches the model.
        let (asked, skipped): (Vec<Mail>, Vec<Mail>) = mails.into_iter().partition(|m| !m.address.is_empty() && read::about_money(m));
        remember(store, READ, skipped.iter().map(|m| mark(&m.origin, &m.reference)).collect(), KEEP_READ)?;
        for batch in asked.chunks(BATCH) {
            if let Some(why) = self.background_model_held() {
                return Ok(why.into());
            }
            let mut found = self.ask_about_money(batch, now).await?;
            // An account disconnected, or the switch turned off, meanwhile leaves nothing behind.
            let cfg = self.cfg();
            found.retain(|f| match crate::sources::account_of_source(&f.fact.origin) {
                Some(a) => crate::oauth::connected_accounts(&cfg, a.provider).is_ok_and(|all| all.contains(&a)),
                None if f.fact.origin == LOCAL => store.kv_get(LOCAL).is_some(),
                None => cfg.sources.email.is_some(),
            });
            if !super::settings(store).on {
                return Ok(String::new());
            }
            super::add(store, found)?;
            remember(store, READ, batch.iter().map(|m| mark(&m.origin, &m.reference)).collect(), KEEP_READ)?;
        }
        trouble.dedup();
        if more {
            look_again_in_a_moment(store, now)?;
        }
        Ok(match (trouble.is_empty(), more) {
            (false, _) => format!("Could not read mail from {}.", trouble.join(" and ")),
            (true, true) => "Heron is still going through older mail.".into(),
            (true, false) => String::new(),
        })
    }

    /// A mail that was being read when Heron stopped, twice in a row, is not read again.
    fn give_up_on_a_mail_left_twice(&self) -> Result<()> {
        let Some(left) = self.store.kv_get(READING) else { return self.store.kv_delete(LEFT) };
        if self.store.kv_get(LEFT).as_deref() == Some(&left) {
            remember(&self.store, READ, vec![left], KEEP_READ)?;
            self.store.kv_delete(LEFT)?;
        } else {
            self.store.kv_set(LEFT, &left)?;
        }
        self.store.kv_delete(READING)
    }

    /// One model call without tools. Mail that fails three times in a row is given up, so it is not paid for for ever.
    async fn ask_about_money(&self, mails: &[Mail], now: i64) -> Result<Vec<Found>> {
        let request = ChatRequest { messages: vec![Message::user(read::prompt(mails, now))], tools: vec![], model: Some(self.cfg().fast_model().to_string()), max_tokens: Some(2500) };
        let answer = match self.llm.chat(request, &|_| {}).await {
            Ok(reply) => {
                self.spend_background(&reply.usage);
                read::facts(reply.message.text(), mails)
            }
            Err(e) if crate::app::is_risk_notice_refusal(&e) => return Err(e),
            Err(_) => None,
        };
        let fails: u32 = self.store.kv_get(FAILS).and_then(|v| v.parse().ok()).unwrap_or(0);
        match answer {
            Some(found) => {
                self.store.kv_delete(FAILS)?;
                Ok(found)
            }
            None if fails + 1 >= MAX_FAILS => {
                self.store.kv_delete(FAILS)?;
                Ok(vec![])
            }
            None => {
                self.store.kv_set(FAILS, &(fails + 1).to_string())?;
                bail!("the model gave no list");
            }
        }
    }

    /// One notice for everything that has just come near.
    fn tell_money(&self, now: i64) -> Result<()> {
        let days = super::settings(&self.store).days;
        let mut near: Vec<(Bill, Event)> = vec![];
        for b in super::list(&self.store).into_iter().filter(Bill::counts) {
            let view = b.view(now);
            let due: Vec<Event> = view.events.iter().filter(|e| b.time_to_tell(e, &view, now, days)).cloned().collect();
            near.extend(due.into_iter().map(|e| (b.clone(), e)));
        }
        if near.is_empty() {
            return Ok(());
        }
        for (b, e) in &near {
            super::change(&self.store, &b.id, |row| {
                row.told.push(e.key());
                let extra = row.told.len().saturating_sub(40);
                row.told.drain(..extra);
            })?;
        }
        near.sort_by_key(|(_, e)| e.day.clone());
        let title = match near.as_slice() {
            [(_, e)] => match e.what {
                Happens::Renews => "A subscription renews soon".to_string(),
                Happens::TrialEnds => "A free trial ends soon".into(),
                Happens::Due => "A bill is due".into(),
                Happens::Dearer => "A subscription costs more".into(),
                Happens::ChargedAfterEnd => "You were charged after cancelling".into(),
                Happens::SaysCancelled => "Is this subscription cancelled?".into(),
            },
            all => format!("{} bills and subscriptions to look at", all.len()),
        };
        let mut body: Vec<String> = near.iter().take(6).map(|(b, e)| told_line(b, e)).collect();
        if near.len() > 6 {
            body.push(format!("and {} more", near.len() - 6));
        }
        let body = body.join("\n");
        self.store.add_inbox(&title, &body)?;
        self.notify(&self.cfg(), &title, &body, crate::brief::NoticeKind::Other, crate::alerts::Priority::Normal);
        Ok(())
    }

    /// Write a cancellation for the owner to check and send. It is kept with the row and goes nowhere.
    pub async fn draft_cancellation(&self, id: &str) -> Result<Bill> {
        let now = now_ts();
        let b = super::get(&self.store, id)?;
        if b.closed() || !b.view(now).subscription {
            bail!("There is no subscription to cancel here.");
        }
        if b.is_new() {
            bail!("Say first that this one is yours.");
        }
        crate::risk_notice::check(&self.store)?;
        let request = ChatRequest { messages: vec![Message::user(read::cancel_prompt(&b, now))], tools: vec![], model: None, max_tokens: Some(500) };
        // The owner pressed the button and waits.
        let rule = crate::llm::standby::Rule { attended: true, ..Default::default() };
        let reply = crate::llm::standby::run(rule, self.llm.chat(request, &|_| {})).await?;
        let draft = crate::followups::read::tidy_draft(reply.message.text()).context("The AI model wrote nothing. Try again.")?;
        // Words from a mail can reach the draft. A link or a number to call must not.
        if crate::proactive::parse::carries_target(&draft) {
            bail!("The draft had a link or a number in it, so Heron threw it away. Try again.");
        }
        super::change(&self.store, id, |b| b.draft = draft)
    }
}

/// More to read: the next pass is in about ten minutes rather than an hour.
fn look_again_in_a_moment(store: &Store, now: i64) -> Result<()> {
    store.kv_set(LAST, &(now - EVERY + 600).to_string())
}
