//! One pass on `App`: pick questions Heron has not guessed yet, ask the model once, and keep what it
//! says. Open questions go first, so that most guesses are made before the owner answers.

use super::guess::{self, Said};
use super::questions::{self, Question};
use super::{Guess, Settings};
use crate::app::App;
use crate::followups::run::{NoList, SetAside};
use crate::llm::{ChatRequest, Llm, Message, Usage};
use crate::model_policy::ModelPolicy;
use crate::spending::Cost;
use crate::store::Store;
use crate::util::now_ts;
use anyhow::Result;
use std::collections::HashSet;

const LAST: &str = "stand_in:last";
/// The day, and how many questions were sent to the model on it.
const DAY: &str = "stand_in:day";
/// Questions the model gave no guess for: see [`SetAside`].
const FAILS: &str = "stand_in:failures";
const EVERY: i64 = 30 * 60;
/// Questions in one model call.
const BATCH: usize = 10;
const MAX_REPLY: u32 = 1500;
pub(crate) const NO_ANSWER: &str = "The AI model did not answer. Heron tries again later.";
pub(crate) const PAUSED: &str = "Heron is paused. Turn it back on to go on guessing.";

/// One pass at a time, so that the button and the background never send the same questions.
static ONE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

pub(super) fn start_over(store: &Store) -> Result<()> {
    store.kv_delete(FAILS)?;
    store.kv_delete(LAST)
}

fn today() -> String {
    crate::usage::day_key(chrono::Local::now().date_naive())
}

fn used_on(stored: Option<&str>, day: &str) -> u32 {
    stored.and_then(|t| t.split_once(' ')).filter(|(d, _)| *d == day).and_then(|(_, n)| n.parse().ok()).unwrap_or(0)
}

/// Questions that may still be sent today.
pub fn left_today(store: &Store, s: &Settings) -> u32 {
    s.daily.saturating_sub(used_on(store.kv_get(DAY).as_deref(), &today()))
}

/// What a pass came to.
#[derive(Debug, Clone, PartialEq)]
pub struct Pass {
    pub guessed: usize,
    /// Why Heron stopped, when it did, in words for the screen.
    pub note: Option<String>,
}

impl Pass {
    fn held(why: impl Into<String>) -> Pass {
        Pass { guessed: 0, note: Some(why.into()) }
    }
}

/// What is still to be guessed, and what that takes.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Left {
    pub questions: usize,
    pub calls: usize,
    /// In US dollars. None when the model's price is not known, and for a subscription or a local model.
    pub dollars: Option<f64>,
}

fn facts(store: &Store, before: i64) -> Result<Vec<String>> {
    // A fact saved or changed later could hold the answer: a "no" to a suggestion is remembered as one.
    Ok(store.list_confirmed_memories(&["profile", "preference", "workflow"], 200)?.into_iter().filter(|m| !m.outside && m.created_at < before && m.updated_at < before).map(|m| m.content).collect())
}

fn request(store: &Store, model: &str, batch: &[&Question], readable: &[Question]) -> Result<ChatRequest> {
    let first = batch.iter().map(|q| q.asked).min().unwrap_or(0);
    let text = guess::prompt(batch, &guess::examples(batch, readable), &facts(store, first)?);
    Ok(ChatRequest { messages: vec![Message::user(text)], tools: vec![], model: Some(model.to_string()), max_tokens: Some(MAX_REPLY) })
}

impl App {
    /// The questions the model in use may read, and the ids already guessed.
    fn readable_questions(&self) -> Result<(Vec<Question>, HashSet<String>)> {
        let provider = self.llm.requested_provider();
        let mut all = questions::all(&self.store)?;
        all.retain(|q| q.policy(&self.store).allows(&provider).is_ok());
        Ok((all, super::guesses(&self.store)?.into_iter().map(|g| g.id).collect()))
    }

    pub async fn stand_in_tick(&self) -> Result<()> {
        let now = now_ts();
        let last: i64 = self.store.kv_get(LAST).and_then(|v| v.parse().ok()).unwrap_or(0);
        if self.paused() || !super::settings(&self.store).on || now - last < EVERY {
            return Ok(());
        }
        self.store.kv_set(LAST, &now.to_string())?;
        self.guess_answers().await.map(|_| ())
    }

    /// Guess the next few answers.
    pub async fn guess_answers(&self) -> Result<Pass> {
        let _one = ONE.lock().await;
        let settings = super::settings(&self.store);
        if !settings.on {
            return Ok(Pass::held("Turn this on first."));
        }
        if self.paused() {
            return Ok(Pass::held(PAUSED));
        }
        let now = now_ts();
        let every: HashSet<String> = questions::all(&self.store)?.into_iter().map(|q| q.id).collect();
        self.store.keep_guesses(&every)?;
        let (readable, guessed) = self.readable_questions()?;
        let mut aside = SetAside::load(&self.store, FAILS);
        let mut open: Vec<&Question> = readable.iter().filter(|q| !guessed.contains(&q.id) && !aside.waits(&q.id, now)).collect();
        open.sort_by_key(|q| q.yes.is_some());
        if open.is_empty() {
            return Ok(Pass { guessed: 0, note: None });
        }
        if let Some(why) = self.background_model_held() {
            return Ok(Pass::held(why));
        }
        let mut batch = aside.groups(open, BATCH, |q| q.id.clone()).swap_remove(0);
        // Taken before the call, so that a call that fails counts as well.
        let mut take = 0;
        let day = today();
        self.store.kv_update(DAY, |old| {
            let used = used_on(old.as_deref(), &day);
            take = (settings.daily.saturating_sub(used) as usize).min(batch.len());
            format!("{day} {}", used + take as u32)
        })?;
        if take == 0 {
            return Ok(Pass::held(format!("Today's limit of {} guesses is used up. Heron goes on tomorrow, or raise the limit.", settings.daily)));
        }
        batch.truncate(take);
        let ids: Vec<String> = batch.iter().map(|q| q.id.clone()).collect();
        let request = request(&self.store, self.cfg().fast_model(), &batch, &readable)?;
        // A question that may only be read on this computer also keeps a stand-in account from reading it.
        let policy = readable.iter().map(|q| q.policy(&self.store)).max().unwrap_or(ModelPolicy::Configured);
        let said = match policy.scope(self.llm.chat(request, &|_| {})).await {
            Ok(reply) => {
                self.spend_background(&reply.usage);
                guess::read(reply.message.text(), batch.len())
            }
            Err(e) if crate::app::is_risk_notice_refusal(&e) => return Err(e),
            Err(e) => {
                eprintln!("heron: the model gave no guesses: {e:#}");
                aside.failed(&ids, NoList::Outage, now)?;
                return Ok(Pass::held(if crate::spending::is_stop(&e) { e.to_string() } else { NO_ANSWER.into() }));
            }
        };
        // Turned off meanwhile: what the owner may have just removed does not come back.
        if !super::settings(&self.store).on {
            return Ok(Pass { guessed: 0, note: None });
        }
        let said = said.unwrap_or_else(|| vec![None; batch.len()]);
        self.keep(&batch, said, &mut aside, now)
    }

    fn keep(&self, batch: &[&Question], said: Vec<Option<Said>>, aside: &mut SetAside, now: i64) -> Result<Pass> {
        // The owner may have answered while the model was thinking.
        let still_open: HashSet<String> = questions::all(&self.store)?.into_iter().filter(|q| q.yes.is_none()).map(|q| q.id).collect();
        let (mut done, mut failed) = (vec![], vec![]);
        for (q, said) in batch.iter().zip(said) {
            let Some(Said { yes, sure, why }) = said else {
                failed.push(q.id.clone());
                continue;
            };
            let guess = Guess { id: q.id.clone(), yes, sure, why, at: now_ts(), before: still_open.contains(&q.id) };
            self.store.put_guess(q.session.as_deref(), &q.id, &serde_json::to_string(&guess)?)?;
            done.push(q.id.clone());
        }
        aside.done(&done, now)?;
        if !failed.is_empty() {
            aside.failed(&failed, NoList::Unreadable, now)?;
        }
        Ok(Pass { guessed: done.len(), note: done.is_empty().then(|| NO_ANSWER.into()) })
    }

    /// What is left to guess, with what it may cost.
    pub fn stand_in_left(&self) -> Result<Left> {
        let (readable, guessed) = self.readable_questions()?;
        let (aside, now) = (SetAside::load(&self.store, FAILS), now_ts());
        let open: Vec<&Question> = readable.iter().filter(|q| !guessed.contains(&q.id) && !aside.waits(&q.id, now)).collect();
        if open.is_empty() {
            return Ok(Left::default());
        }
        let calls = open.len().div_ceil(BATCH);
        let mut cfg = (*self.cfg()).clone();
        cfg.llm.model = cfg.fast_model().to_string();
        let next = request(&self.store, &cfg.llm.model, &open[..open.len().min(BATCH)], &readable)?;
        let usage = Usage { prompt_tokens: next.estimated_prompt_tokens() as u64, completion_tokens: 600, ..Default::default() };
        let dollars = match crate::spending::cost(&self.store, &cfg, &usage)? {
            Cost::Dollars(one) => Some(one * calls as f64),
            Cost::Nothing | Cost::Unknown(_) => None,
        };
        Ok(Left { questions: open.len(), calls, dollars })
    }
}
