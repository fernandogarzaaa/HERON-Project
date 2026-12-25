//! The follow-up pass on `App`: read new mail, ask the model once, check what it says, look for answers,
//! and tell the owner what is due. The checks live in [`super::read`].

use super::read::{self, Mail};
use super::{FollowUp, Kind, Side, State};
use crate::app::App;
use crate::llm::{ChatRequest, Llm, Message};
use crate::oauth::{AccountRef, Provider, ProviderHttp};
use crate::store::Store;
use crate::util::{now_ts, redact_secrets};
use anyhow::{bail, Context, Result};
use std::collections::HashSet;

/// Mail already looked through, one reference a line, the newest first.
const READ: &str = "followups:read";
const KEEP_READ: usize = 3000;
/// Addresses the owner has written to, one a line. Only their mail is looked through.
const PEOPLE: &str = "followups:people";
const KEEP_PEOPLE: usize = 1000;
const LAST: &str = "followups:last";
const STATUS: &str = "followups:status";
const FAILS: &str = "followups:failures";
const MAX_FAILS: u32 = 3;
const EVERY: i64 = 30 * 60;
/// Older mail is history.
const LOOK_BACK: i64 = 14 * super::DAY;
/// How far back a sentence is looked for in other people's mail.
const COMPARE_BACK: i64 = 90 * super::DAY;
/// Mails in one model call. The rest wait for the next pass.
const MAX_MAILS: usize = 12;
/// A mail to more people than this asks nobody in particular.
const MAX_TO: usize = 8;
/// Threads looked at for an answer in one pass, for each account.
const MAX_CHECKS: usize = 40;
/// A promise older than this is not offered as a card.
const OFFER_FOR: i64 = 7 * super::DAY;
pub(crate) const MAILBOX: &str = "email";

pub(crate) fn lines(store: &Store, key: &str) -> Vec<String> {
    store.kv_get(key).unwrap_or_default().lines().filter(|l| !l.is_empty()).map(str::to_string).collect()
}

pub(crate) fn remember(store: &Store, key: &str, new: Vec<String>, keep: usize) -> Result<()> {
    if new.is_empty() {
        return Ok(());
    }
    store.kv_update(key, |old| {
        let mut all = new;
        all.extend(old.unwrap_or_default().lines().map(str::to_string));
        let mut seen = HashSet::new();
        all.retain(|l| !l.is_empty() && !l.contains('\n') && seen.insert(l.clone()));
        all.truncate(keep);
        all.join("\n")
    })?;
    Ok(())
}

pub(crate) fn mark(origin: &str, reference: &str) -> String {
    format!("{origin} {}", reference.replace(['\r', '\n'], " "))
}

/// What the last pass came to, for the screen: fixed words, and never a mail's.
pub fn status(store: &Store) -> (i64, String) {
    let text = store.kv_get(STATUS).unwrap_or_default();
    text.split_once(' ').and_then(|(t, note)| Some((t.parse().ok()?, note.to_string()))).unwrap_or_default()
}

/// Forget which mail was read and who the owner writes to, when a mail account is disconnected.
pub(super) fn start_over(store: &Store) -> Result<()> {
    store.kv_delete(READ)?;
    store.kv_delete(PEOPLE)
}

pub(super) fn knows_people(store: &Store) -> bool {
    store.kv_get(PEOPLE).is_some_and(|p| !p.is_empty())
}

/// Look again at the next tick, as after the switch is turned on.
pub fn look_soon(store: &Store) -> Result<()> {
    store.kv_delete(LAST)
}

fn sent_mail(origin: &str, m: crate::oauth::Sent, me: &[String]) -> Option<Mail> {
    let to: Vec<&(String, String)> = m.to.iter().filter(|(_, a)| !me.contains(a) && !read::unattended(a)).collect();
    let (name, address) = to.first()?;
    if to.len() > MAX_TO || m.text.trim().is_empty() {
        return None;
    }
    // People mail themselves and others passwords and codes. The model needs none of them.
    let (subject, text) = (redact_secrets(&m.subject), redact_secrets(&m.text));
    let who = match to.len() - 1 {
        0 => name.clone(),
        1 => format!("{name} and 1 other"),
        n => format!("{name} and {n} others"),
    };
    let who = crate::util::preview(&crate::hidden_text::strip(&who).0, 80);
    Some(Mail { sent: true, origin: origin.into(), reference: m.id, thread: m.thread, who, address: address.clone(), subject, text, at: m.at })
}

/// A stored inbox mail, when a person the owner writes to sent it.
fn received_mail(store: &Store, k: &crate::store::KnowledgeItem, people: &HashSet<String>) -> Option<Mail> {
    let from = crate::brief::mail_from(&k.body);
    let address = crate::mail::sender_address(from)?;
    // Someone else may be writing under that address.
    if !people.contains(&address) || read::unattended(&address) || store.mail_auth(k.id).1 == Some(false) {
        return None;
    }
    let text = match k.body.split_once("\nPreview: ") {
        Some((_, preview)) => preview,
        None => k.body.split_once("\n\n")?.1,
    };
    let text = redact_secrets(&read::own_words(text));
    let who = crate::util::preview(&crate::hidden_text::strip(&crate::mail::sender_display(from)).0, 80);
    (!text.is_empty()).then(|| Mail { sent: false, origin: k.source.clone(), reference: k.reference.clone(), thread: String::new(), who, address, subject: redact_secrets(&k.title), text, at: k.ts })
}

impl App {
    /// One look at the follow-ups: mail when it is on and due, then offers and reminders.
    pub async fn follow_up_tick(&self) -> Result<()> {
        self.follow_up_tick_with(&ProviderHttp::Live).await
    }

    pub(crate) async fn follow_up_tick_with(&self, http: &ProviderHttp) -> Result<()> {
        if self.paused() {
            return Ok(());
        }
        let now = now_ts();
        let last: i64 = self.store.kv_get(LAST).and_then(|v| v.parse().ok()).unwrap_or(0);
        if super::settings(&self.store).mail && now - last >= EVERY {
            self.store.kv_set(LAST, &now.to_string())?;
            let note = match self.follow_up_mail(http, now).await {
                Ok(note) => note,
                Err(e) => {
                    eprintln!("heron: mail could not be looked through for follow-ups: {e:#}");
                    "The AI model did not answer. Heron tries again.".into()
                }
            };
            self.store.kv_set(STATUS, &format!("{now} {note}"))?;
        }
        self.offer_promise(now)?;
        self.tell_follow_ups(now)
    }

    /// Whether the model may be called for work nobody is waiting for. Some(why) when not.
    pub(crate) fn background_model_held(&self) -> Option<&'static str> {
        if crate::llm::is_demo(&self.cfg()) || self.blocks_unattended_model(false) {
            Some("Heron has no AI model it may use by itself.")
        } else if crate::risk_notice::blocks(&self.store) {
            Some("Heron waits until you accept its notice.")
        } else if !self.background_budget_left() {
            Some("Today's allowance for background work is used up.")
        } else {
            None
        }
    }

    async fn follow_up_mail(&self, http: &ProviderHttp, now: i64) -> Result<String> {
        let store = &self.store;
        let cfg = self.cfg();
        let me = crate::sources::owner_emails(&cfg);
        let known: HashSet<String> = lines(store, READ).into_iter().collect();
        let mut trouble = vec![];
        let mut accounts: Vec<AccountRef> = vec![];
        for provider in Provider::ALL {
            match crate::oauth::connected_accounts(&cfg, provider) {
                Ok(found) => accounts.extend(found),
                Err(_) => trouble.push(provider.name().to_string()),
            }
        }
        if accounts.is_empty() && cfg.sources.email.is_none() {
            return Ok(if trouble.is_empty() { "Connect Google, Microsoft or a mailbox first.".into() } else { "Your mail accounts could not be opened.".into() });
        }
        // 1. What the owner sent.
        let (mut mails, mut skipped, mut people) = (vec![], vec![], vec![]);
        let mut take = |origin: &str, sent: Vec<crate::oauth::Sent>| {
            for m in sent {
                people.extend(m.to.iter().map(|(_, a)| a.clone()).filter(|a| !me.contains(a) && !read::unattended(a)));
                let read_before = mark(origin, &m.id);
                match (m.at >= now - LOOK_BACK).then(|| sent_mail(origin, m, &me)).flatten() {
                    Some(mail) => mails.push(mail),
                    None => skipped.push(read_before),
                }
            }
        };
        for account in &accounts {
            let origin = account.mail_source();
            match crate::oauth::sent(self, http, account, |id| known.contains(&mark(&origin, id))).await {
                Ok(sent) => take(&origin, sent),
                Err(_) => trouble.push(account.provider.name().to_string()),
            }
        }
        if cfg.sources.email.is_some() {
            match self.mailbox_sent(25, &[]).await {
                Ok(found) => {
                    let new = found.sent.into_iter().filter(|e| !known.contains(&mark(MAILBOX, &e.id)));
                    take(MAILBOX, new.map(|e| crate::oauth::Sent { thread: e.id.clone(), to: crate::mail::recipients(&e.to), subject: e.subject, text: read::own_words(&e.text), at: e.ts, id: e.id }).collect());
                }
                Err(_) => trouble.push("your mailbox".into()),
            }
        }
        remember(store, PEOPLE, people, KEEP_PEOPLE)?;
        // 2. What the people they write to sent them.
        let people: HashSet<String> = lines(store, PEOPLE).into_iter().collect();
        for k in crate::sources::mail_between(store, now - LOOK_BACK, now, 300) {
            // An account's own rows only: the Mail app's copies would double them.
            if (crate::sources::account_of_source(&k.source).is_some() || k.source == MAILBOX) && !known.contains(&mark(&k.source, &k.reference)) {
                mails.extend(received_mail(store, &k, &people));
            }
        }
        remember(store, READ, skipped, KEEP_READ)?;
        // 3. The oldest first, so a long list is worked through in order.
        mails.sort_by_key(|m| m.at);
        mails.truncate(MAX_MAILS);
        let mut held = None;
        let mut found = vec![];
        if !mails.is_empty() {
            held = self.background_model_held();
            if held.is_none() {
                found = self.ask_about_mail(&mails, now).await?;
            }
        }
        self.drop_others_words(&mut found, now);
        // 4. Who has answered, the rows just found included, so an answered mail never shows as waiting.
        for account in &accounts {
            let origin = account.mail_source();
            let waiting = self.waiting(&origin, &found);
            if waiting.is_empty() {
                continue;
            }
            match crate::oauth::answered(self, http, account, &waiting).await {
                Ok(threads) => self.close_answered(&origin, &threads, &mut found)?,
                Err(_) => trouble.push(account.provider.name().to_string()),
            }
        }
        let waiting = self.waiting(MAILBOX, &found);
        if cfg.sources.email.is_some() && !waiting.is_empty() {
            match self.mailbox_sent(0, &waiting.into_iter().map(|(id, _)| id).collect::<Vec<_>>()).await {
                Ok(seen) => self.close_answered(MAILBOX, &seen.answered, &mut found)?,
                Err(_) => trouble.push("your mailbox".into()),
            }
        }
        // 5. An account disconnected meanwhile leaves nothing behind.
        let cfg = self.cfg();
        found.retain(|f| match crate::sources::account_of_source(&f.origin) {
            Some(a) => crate::oauth::connected_accounts(&cfg, a.provider).is_ok_and(|all| all.contains(&a)),
            None => cfg.sources.email.is_some(),
        });
        // Switched off meanwhile: nothing of this pass is kept.
        if !super::settings(store).mail {
            return Ok(String::new());
        }
        super::add(store, found)?;
        if held.is_none() {
            remember(store, READ, mails.iter().map(|m| mark(&m.origin, &m.reference)).collect(), KEEP_READ)?;
        }
        trouble.dedup();
        Ok(match (trouble.is_empty(), held) {
            (false, _) => format!("Could not read sent mail from {}.", trouble.join(" and ")),
            (true, Some(why)) => why.into(),
            (true, None) => String::new(),
        })
    }

    /// Leave out what the owner seems to have written when the same words stand in a mail somebody else
    /// sent: they were quoted or passed on, in a way no mark gave away.
    fn drop_others_words(&self, found: &mut Vec<FollowUp>, now: i64) {
        let from_sent = |f: &FollowUp| f.side == Side::Mine || f.kind == Kind::Reply;
        if !found.iter().any(from_sent) {
            return;
        }
        let me = crate::sources::owner_emails(&self.cfg());
        let mut others = crate::sources::mail_between(&self.store, now - COMPARE_BACK, now, 2000);
        others.retain(|k| crate::mail::sender_address(crate::brief::mail_from(&k.body)).is_none_or(|a| !me.contains(&a)));
        found.retain(|f| !from_sent(f) || !others.iter().any(|k| read::holds(&redact_secrets(&k.body), &f.quote)));
    }

    async fn mailbox_sent(&self, limit: usize, waiting: &[String]) -> Result<crate::mail::SentMail> {
        let cfg = self.cfg();
        let email = cfg.sources.email.clone().context("No email account is connected.")?;
        let password = cfg.secret("email_password").context("The saved email password is missing.")?;
        crate::mail::fetch_sent(&email.host, email.port, email.tls, &email.username, &password, limit, waiting).await
    }

    /// One model call without tools. Mail that fails three times in a row is given up, so it is not paid for for ever.
    async fn ask_about_mail(&self, mails: &[Mail], now: i64) -> Result<Vec<FollowUp>> {
        let request = ChatRequest { messages: vec![Message::user(read::mail_prompt(mails, now))], tools: vec![], model: Some(self.cfg().fast_model().to_string()), max_tokens: Some(2000) };
        let answer = match self.llm.chat(request, &|_| {}).await {
            Ok(reply) => {
                self.spend_background(&reply.usage);
                read::from_mail(reply.message.text(), mails)
            }
            Err(e) if crate::app::is_risk_notice_refusal(&e) => return Err(e),
            Err(_) => None,
        };
        let fails: u32 = self.store.kv_get(FAILS).and_then(|v| v.parse().ok()).unwrap_or(0);
        match answer {
            Some(found) => {
                if fails > 0 {
                    self.store.kv_delete(FAILS)?;
                }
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

    /// Threads of one mail account that still wait for an answer.
    fn waiting(&self, origin: &str, found: &[FollowUp]) -> Vec<(String, i64)> {
        let stored = super::list(&self.store);
        let mut open: Vec<(String, i64)> = found.iter().chain(&stored).filter(|f| f.kind == Kind::Reply && f.state == State::Open && f.origin == origin && !f.thread.is_empty()).map(|f| (f.thread.clone(), f.at)).collect();
        // The newest mail in a thread is the one that waits: an answer to an earlier one does not count.
        open.sort_by_key(|(_, at)| std::cmp::Reverse(*at));
        let mut seen = HashSet::new();
        open.retain(|(thread, _)| seen.insert(thread.clone()));
        open.truncate(MAX_CHECKS);
        open
    }

    fn close_answered(&self, origin: &str, threads: &[String], found: &mut [FollowUp]) -> Result<()> {
        let hit = |f: &FollowUp| f.kind == Kind::Reply && f.state == State::Open && f.origin == origin && threads.contains(&f.thread);
        for f in found.iter_mut().filter(|f| hit(f)) {
            f.state = State::Answered;
        }
        for f in super::list(&self.store).into_iter().filter(|f| hit(f)) {
            super::close(&self.store, &f.id, State::Answered)?;
        }
        Ok(())
    }

    /// Offer to start on one of the owner's own promises, as a suggestion card. No model call.
    fn offer_promise(&self, now: i64) -> Result<()> {
        use crate::proactive::{offer, rules, Kind as Card};
        let cfg = self.cfg();
        if !self.cards_enabled() || crate::risk_notice::blocks(&self.store) || crate::llm::is_demo(&cfg) {
            return Ok(());
        }
        let fresh = |f: &FollowUp| f.side == Side::Mine && f.state == State::Open && !f.offered && f.session.is_empty() && f.at > now - OFFER_FOR && f.quiet_until.is_none_or(|t| t <= now);
        let Some(f) = super::list(&self.store).into_iter().rev().find(fresh) else { return Ok(()) };
        if offer::room(&self.store, &cfg, now)? == 0 {
            return Ok(());
        }
        let item = evidence(&f);
        if !rules::card_blocked(&self.store.suggestion_rules()?, Card::KeepPromise, &[&item]) {
            self.store.add_card(&crate::store::NewCard {
                kind: Card::KeepPromise.as_str().into(),
                class: Card::KeepPromise.class().into(),
                title: card_title(&f),
                why: format!("You said you would, on {}.", super::day_name(f.at)),
                prompt: Card::KeepPromise.run_prompt(&[&item]),
                evidence: serde_json::json!([item.stored()]),
                params: serde_json::json!({"follow_up": f.id}),
                expires_at: Some(Card::KeepPromise.expires_at(&[&item], now)),
            })?;
        }
        super::change(&self.store, &f.id, |f| f.offered = true)?;
        Ok(())
    }

    /// One notice for everything that has just become due.
    fn tell_follow_ups(&self, now: i64) -> Result<()> {
        let wait = super::settings(&self.store).wait_days;
        let due: Vec<FollowUp> = super::list(&self.store).into_iter().filter(|f| f.state == State::Open && !f.told && f.due_at(wait) <= now).collect();
        if due.is_empty() {
            return Ok(());
        }
        for f in &due {
            super::change(&self.store, &f.id, |f| f.told = true)?;
        }
        let theirs = due.iter().filter(|f| f.side == Side::Theirs).count();
        let title = match (theirs, due.len() - theirs) {
            (1, 0) => "Someone owes you an answer".to_string(),
            (n, 0) => format!("{n} people or promises to follow up"),
            (0, 1) => "You promised something for today".into(),
            (0, n) => format!("{n} of your promises are due"),
            (a, b) => format!("{} follow-ups are due", a + b),
        };
        let mut body: Vec<String> = due.iter().take(5).map(|f| if f.side == Side::Mine { format!("You: {}", f.what) } else { format!("{}: {}", f.who, f.what) }).collect();
        if due.len() > 5 {
            body.push(format!("and {} more", due.len() - 5));
        }
        let body = body.join("\n");
        self.store.add_inbox(&title, &body)?;
        self.notify(&self.cfg(), &title, &body, crate::brief::NoticeKind::Other, crate::alerts::Priority::Normal);
        Ok(())
    }

    /// Write a nudge for the owner to check and send. It is kept with the row and goes nowhere.
    pub async fn draft_nudge(&self, id: &str) -> Result<FollowUp> {
        let f = super::get(&self.store, id)?;
        if f.side != Side::Theirs || f.state != State::Open {
            bail!("There is nobody to nudge about this.");
        }
        crate::risk_notice::check(&self.store)?;
        let request = ChatRequest { messages: vec![Message::user(read::nudge_prompt(&f, now_ts()))], tools: vec![], model: None, max_tokens: Some(500) };
        // The owner pressed the button and waits.
        let rule = crate::llm::standby::Rule { attended: true, ..Default::default() };
        let reply = crate::llm::standby::run(rule, self.llm.chat(request, &|_| {})).await?;
        let draft = read::tidy_draft(reply.message.text()).context("The AI model wrote nothing. Try again.")?;
        // Its words come from somebody else's, so nothing to open, call or pay goes out under the owner's name.
        if crate::proactive::parse::carries_target(&draft) {
            bail!("The draft had a link, an address or a number in it, so Heron left it out. Try again, or write it yourself.");
        }
        super::change(&self.store, id, |f| f.draft = draft)
    }
}

/// The row as a card's evidence.
pub fn evidence(f: &FollowUp) -> crate::proactive::Evidence {
    let day = super::day_name(f.at);
    crate::proactive::Evidence {
        id: "E1".into(),
        source: crate::proactive::evidence::Source::Promise,
        origin: "follow_ups".into(),
        reference: format!("follow_up:{}", f.id),
        label: if f.from_call() { format!("You said it in a {}, {day}", f.place) } else { format!("From mail you sent, {day}") },
        // "Don't suggest this again" leaves out promises from calls, or those from one mail account.
        key: if f.from_call() { "call".into() } else { f.origin.clone() },
        title: f.what.clone(),
        excerpt: format!("{}To: {}\nThe owner's words: {}\nWhere: {}", f.due.as_deref().map(|d| format!("Due: {d}\n")).unwrap_or_default(), if f.from_call() { "the people in the call" } else { &f.who }, f.quote, f.place),
        ts: f.at,
    }
}

/// Short enough for a card. The words were checked for links and addresses when the row was made.
pub fn card_title(f: &FollowUp) -> String {
    format!("Start on: {}", crate::util::preview(&f.what, 60))
}
