use super::*;
use super::paid_text::{Hold, Quote};
use crate::llm::{resumption::{self, Request as Resumption}, ChatRequest, Message, Usage};
use crate::store::Store;
use crate::util::{now_ts, sha256_hex};
use anyhow::{anyhow, ensure};
use rusqlite::TransactionBehavior;

type Peer = Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>;
const PROVIDER: &str = "anthropic:api.anthropic.com";
const UNAVAILABLE: &str = "This answer is no longer available to continue. Check the conversation, account and model.";
const TEXT_ONLY: &str = "Use a personal, text-only Heron conversation with the selected Claude API account.";

pub(super) struct Offer {
    session: Option<String>,
    context: String,
    question: Option<String>,
    request: Box<Resumption>,
    quote: Quote,
}

/// The conversation as it may be sent now. One with an answer that rests on a fact that expired or
/// changed since is not continued here: the text would go out with what is withheld elsewhere.
fn history(store: &Store, id: Option<&str>) -> Result<Vec<Message>> {
    let messages = transcript(store, id)?;
    if let Some(id) = id {
        let mut shown = messages.clone();
        store.memory_mask(id)?.filter_history(&mut shown);
        ensure!(shown == messages, "{UNAVAILABLE}");
    }
    Ok(messages)
}

fn transcript(store: &Store, id: Option<&str>) -> Result<Vec<Message>> {
    let Some(id) = id else {
        ensure!(!crate::harness::herons_auto(store) && crate::harness::herons(store) == crate::harness::Harness::Heron, "{TEXT_ONLY}");
        return Ok(vec![]);
    };
    crate::model_policy::ModelPolicy::session(store, id).allows(PROVIDER)?;
    ensure!(store.session_origin(id).as_deref() == Some("user")
        && store.kv_read(&format!("tainted:{id}"))?.is_none()
        && store.kv_read(&format!("words_outside:{id}"))?.is_none()
        && store.kv_read(&format!("session_agent:{id}"))?.as_deref().is_none_or(|a| a == "heron" || a.is_empty())
        && crate::accounts::session_account(store, id)?.as_deref().is_none_or(|a| a == crate::accounts::SETTINGS)
        && store.waiting(id)?.is_empty() && store.session_project(id)?.is_none() && crate::project_copy::of(store, id)?.is_none()
        && store.session_summary(id).is_none() && !crate::show::borrowed(store, id)
        && !crate::agents::runs_borrowed(store, id)
        && !crate::team::is_member(store, id) && !crate::team::is_team(store, id)
        && !crate::harness::auto_for(store, id, None)
        && crate::harness::chosen(store, id, None) == crate::harness::Harness::Heron, "{TEXT_ONLY}");
    let messages = store.load_messages(id)?;
    ensure!(messages.iter().all(resumption::plain) && messages.last().is_none_or(|m| m.role == "assistant"), "{TEXT_ONLY}");
    Ok(messages)
}

fn context(store: &Store, cfg: &Config, id: Option<&str>, messages: &[Message]) -> Result<String> {
    let account = id.map(|sid| crate::accounts::session_account(store, sid)).transpose()?;
    Ok(sha256_hex(&serde_json::to_vec(&(id, account, &cfg.llm, &cfg.agent, messages))?))
}

impl Offer {
    fn new(store: &Store, cfg: &Config, session: Option<String>, messages: &[Message], question: Option<String>, request: Box<Resumption>) -> Result<Self> {
        let context = context(store, cfg, session.as_deref(), messages)?;
        ensure!(question.is_some() || messages.last().is_some_and(|m| m.role == "assistant" && m.text() == request.text), "{UNAVAILABLE}");
        let usage = Usage { prompt_tokens: request.next_input, completion_tokens: request.output_limit, ..Default::default() };
        let quote = Quote::new(store, cfg, PROVIDER, 100, usage)?;
        quote.check(store, cfg)?;
        Ok(Self { session, context, question, request, quote })
    }

    fn validate(&self, store: &Store, cfg: &Config, key: &str, now: i64) -> Result<Vec<Message>> {
        ensure!(resumption::eligible(cfg) && self.request.model == cfg.llm.model && self.request.valid_at(key, now), "{UNAVAILABLE}");
        let id = self.session.as_deref();
        let messages = history(store, id)?;
        ensure!(self.context == context(store, cfg, id, &messages)?, "{UNAVAILABLE}");
        self.quote.check(store, cfg)?;
        Ok(messages)
    }

    fn reserve(
        &self, store: &Store, cfg: &Config, key: &str, id: &str, client: &reqwest::Client,
    ) -> Result<(Vec<Message>, reqwest::Request, Hold)> {
        let request = self.request.prepare(client, key)?;
        let messages = self.validate(store, cfg, key, now_ts())?;
        ensure!(history(store, Some(id))? == messages, "{UNAVAILABLE}");
        let hold = store.with_conn(|db| {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let hold = self.quote.reserve(&tx, cfg)?;
            tx.commit()?;
            Ok(hold)
        })?;
        Ok((messages, request, hold))
    }

    fn public(&self, check: &str) -> Value {
        json!({"check":check, "model":self.request.model, "expires":self.request.expires,
            "reserved_usd":self.quote.hold_usd(), "output_limit":self.request.output_limit})
    }
}

pub(super) fn forget(st: &ServerState, id: &str) {
    st.continuations.lock().unwrap().retain(|_, offer| offer.session.as_deref() != Some(id));
}

fn keep(st: &ServerState, offer: Offer) -> Value {
    let mut offers = st.continuations.lock().unwrap();
    let check = new_token();
    let public = offer.public(&check);
    offers.retain(|_, old| old.request.expires > now_ts() && (old.session != offer.session || old.question.is_some() != offer.question.is_some()));
    if offers.len() >= 12 {
        if let Some(key) = offers.iter().min_by_key(|(_, v)| v.request.expires).map(|(k, _)| k.clone()) {
            offers.remove(&key);
        }
    }
    let expires = offer.request.expires;
    offers.insert(check.clone(), offer);
    let owner = Arc::downgrade(&st.continuations);
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(expires.saturating_sub(now_ts()).max(0) as u64)).await;
        if let Some(active) = owner.upgrade() {
            active.lock().unwrap().remove(&check);
        }
    });
    public
}

fn account(cfg: &Config) -> Result<String> {
    ensure!(resumption::eligible(cfg), "{TEXT_ONLY}");
    cfg.api_key().ok_or_else(|| anyhow!("Choose a direct Claude API account first."))
}

async fn status(State(st): S, peer: Peer, headers: HeaderMap, Query(q): Query<SessionQuery>) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let cfg = st.app.cfg();
    let model = (resumption::eligible(&cfg) && history(&st.app.store, q.session_id.as_deref()).is_ok()).then_some(&cfg.llm.model);
    let offer = q.session_id.as_deref().filter(|id| model.is_some() && !st.app.runs.contains(id)).and_then(|id| {
        let offers = st.continuations.lock().unwrap();
        let (check, offer) = offers.iter().find(|(_, o)| o.session.as_deref() == Some(id) && o.question.is_none())?;
        offer.validate(&st.app.store, &cfg, &account(&cfg).ok()?, now_ts()).ok()?;
        Some(offer.public(check))
    });
    Ok(Json(json!({"model":model,"offer":offer})))
}

#[derive(Deserialize)]
struct SessionQuery {
    session_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Question {
    session_id: Option<String>,
    message: String,
    model: String,
}

async fn quote(State(st): S, peer: Peer, headers: HeaderMap, Json(input): Json<Question>) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let cfg = st.app.cfg();
    let store = &st.app.store;
    crate::risk_notice::check(store)?;
    crate::permissions::check_workspace(&st.app.workspace, &cfg)?;
    let message = input.message.trim();
    if input.model != cfg.llm.model || message.is_empty() || message.len() > 128 * 1024 {
        return Err(bad("Check the selected model and use up to 128 KB of text."));
    }
    let key = account(&cfg)?;
    let previous = history(store, input.session_id.as_deref())?;
    let mut messages = previous.clone();
    messages.push(Message::user(message));
    let request = Resumption::new(&cfg, &ChatRequest { messages, ..Default::default() }, &key)?;
    if request.next_input > 160_000 {
        return Err(bad("This conversation is too long. Start a fresh text-only answer."));
    }
    let offer = Offer::new(store, &cfg, input.session_id, &previous, Some(message.into()), Box::new(request))?;
    Ok(Json(keep(&st, offer)))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Confirm {
    session_id: Option<String>,
    check: String,
    message: Option<String>,
}

async fn confirm(State(st): S, peer: Peer, headers: HeaderMap, Json(input): Json<Confirm>) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let offer = st.continuations.lock().unwrap().remove(&input.check).ok_or_else(|| bad(UNAVAILABLE))?;
    if offer.session != input.session_id || offer.question != input.message {
        return Err(bad(UNAVAILABLE));
    }
    let cfg = st.app.cfg();
    crate::permissions::check_workspace(&st.app.workspace, &cfg)?;
    let key = account(&cfg)?;
    let (id, fresh) = match offer.session.clone() {
        Some(id) => (id, false),
        None => (st.app.store.create_session("Text-only answer", "user")?, true),
    };
    let held = {
        let running = st.running.lock().unwrap();
        if running.contains_key(&id) || st.app.runs.contains(&id) || st.app.unattended.contains(&id) {
            return Err(bad("Wait for this conversation to finish."));
        }
        (st.app.runs.hold(&id), st.app.unattended.hold(&id))
    };
    let result = tokio::spawn(async move {
        let _held = held;
        let done = complete(&st, id.clone(), offer, key).await;
        if done.is_err() && fresh && st.app.store.load_messages(&id).is_ok_and(|m| m.is_empty()) {
            let _ = st.app.store.delete_session(&id);
        }
        done
    }).await.map_err(|_| bad("The request was interrupted. Check the answer and Usage. Heron will not retry."))??;
    Ok(Json(result))
}

async fn complete(st: &ServerState, id: String, offer: Offer, key: String) -> Result<Value> {
    let client = paid_text::client(610).await?;
    let cfg = st.app.cfg();
    let store = &st.app.store;
    crate::permissions::check_workspace(&st.app.workspace, &cfg)?;
    ensure!(account(&cfg)? == key, "{UNAVAILABLE}");
    let (messages, request, hold) = offer.reserve(store, &cfg, &key, &id, &client)?;
    forget(st, &id);
    paid_text::record(store, &request, &id);
    let response = match resumption::send(&client, request).await {
        Ok(response) => response,
        Err(e) => {
            if e.is::<resumption::NotCharged>() {
                store.with_conn(|db| {
                    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
                    hold.resolve(&tx, false)?;
                    Ok(tx.commit()?)
                })?;
                // An answer that stopped early can be continued once the cause is gone.
                if offer.question.is_none() {
                    keep(st, offer);
                }
            }
            return Err(e);
        }
    };
    paid_text::check_reply_model(store, PROVIDER, &offer.request.model, response["model"].as_str())?;
    let (messages, next) = record(store, &id, messages, offer, &hold, &response)?;
    let paused = response["stop_reason"] != "end_turn";
    let current = st.app.cfg();
    let as_asked = account(&current).is_ok_and(|now| now == key)
        && context(store, &current, Some(&id), &messages).is_ok_and(|now| context(store, &cfg, Some(&id), &messages).is_ok_and(|then| now == then))
        && history(store, Some(&id)).is_ok_and(|now| now == messages);
    let available = next.filter(|_| as_asked).and_then(|request| Offer::new(store, &current, Some(id.clone()), &messages, None, request).ok())
        .map(|offer| keep(st, offer)).is_some();
    Ok(json!({"session_id":id,"paused":paused,"available":available}))
}

/// Count what the answer cost and save it. It is paid for, so only a conversation that changed can refuse it.
fn record(
    store: &Store, id: &str, mut messages: Vec<Message>, offer: Offer, hold: &Hold, response: &Value,
) -> Result<(Vec<Message>, Option<Box<Resumption>>)> {
    let usage = resumption::usage(response)?;
    store.with_conn(|db| {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        hold.settle(&tx, &usage)?;
        Ok(tx.commit()?)
    })?;
    let (answer, next) = offer.request.finish(response)?;
    store.save_text_answer(id, &messages, offer.question.as_deref(), &answer.message)
        .map_err(|e| anyhow!("The answer was paid for but could not be added to this conversation. {e}"))?;
    if let Some(question) = offer.question {
        messages.push(Message::user(question));
    } else {
        messages.pop();
    }
    messages.push(answer.message);
    Ok((messages, next))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/chat/text", get(status).post(confirm))
        .route("/chat/text/quote", post(quote))
}

#[cfg(test)]
mod tests;
