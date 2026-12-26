//! How a bot or one conversation works: who leads the work ([`crate::harness`]), and the check that
//! says when it is done ([`crate::done_check`]).

use super::*;
use crate::done_check::{self, Check};
use crate::harness::{self, Harness};
use crate::store::Store;

fn harnesses(provider: &str) -> Vec<Value> {
    Harness::ALL.iter().map(|h| json!({"id": h.id(), "name": h.name(), "blocked": h.unfit(provider)})).collect()
}

/// The provider an account id stands for. An account that is gone leads nothing but Heron's own agent.
fn provider(st: &ServerState, account: Option<&str>) -> String {
    match account.filter(|a| *a != crate::accounts::SETTINGS) {
        Some(id) => crate::accounts::get(&st.app.store, id).map(|a| a.provider).unwrap_or_default(),
        None => st.app.cfg().llm.provider.clone(),
    }
}

fn session_provider(st: &ServerState, id: &str) -> std::result::Result<String, ApiError> {
    let own = crate::accounts::session_account(&st.app.store, id)?;
    let bots = crate::agents::bound_agent(&st.app.store, id)?.and_then(|a| a.account);
    Ok(provider(st, own.or(bots).as_deref()))
}

/// The bot and its provider. None: the default agent.
fn agent(st: &ServerState, id: &str) -> std::result::Result<(Option<crate::agents::NamedAgent>, String), ApiError> {
    if id == "heron" {
        return Ok((None, provider(st, None)));
    }
    let bot = crate::agents::list(&st.app.store)?.into_iter().find(|a| a.id == id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into()))?;
    let provider = provider(st, bot.account.as_deref());
    Ok((Some(bot), provider))
}

/// The harness and the check a request sets: None leaves one as it is, `Some(None)` takes the choice back.
type Changed = (Option<Option<Harness>>, Option<Option<Check>>);

/// What a request sets. A field that is not there stays as it is; null takes the choice back.
#[derive(Deserialize)]
struct Change {
    #[serde(default, deserialize_with = "given")]
    harness: Option<Option<String>>,
    #[serde(default, deserialize_with = "given")]
    check: Option<Option<Draft>>,
    /// The bot that a conversation without messages is about to start with.
    agent: Option<String>,
}

#[derive(Deserialize)]
struct Draft {
    command: String,
    tries: Option<u32>,
}

fn given<'de, T: Deserialize<'de>, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Option<Option<T>>, D::Error> {
    Option::<T>::deserialize(d).map(Some)
}

impl Change {
    /// Everything is checked before anything is saved.
    fn read(self, provider: &str) -> std::result::Result<Changed, ApiError> {
        let harness = match self.harness {
            None => None,
            Some(None) => Some(None),
            Some(Some(id)) => {
                let h = Harness::parse(&id).ok_or_else(|| bad("Heron does not know that way of working."))?;
                if let Some(why) = h.unfit(provider) {
                    return Err(ApiError(StatusCode::CONFLICT, why));
                }
                Some(Some(h))
            }
        };
        let check = match self.check {
            None => None,
            Some(None) => Some(None),
            Some(Some(d)) => Some(Some(Check::new(&d.command, d.tries).map_err(|e| bad(&e.to_string()))?)),
        };
        Ok((harness, check))
    }

    fn clone_check(&self) -> std::result::Result<Option<Option<Check>>, ApiError> {
        match &self.check {
            None => Ok(None),
            Some(None) => Ok(Some(None)),
            Some(Some(d)) => Ok(Some(Some(Check::new(&d.command, d.tries).map_err(|e| bad(&e.to_string()))?))),
        }
    }
}

fn audit(store: &Store, whose: &str, harness: Option<Option<Harness>>, check: &Option<Option<Check>>) {
    if let Some(h) = harness {
        store.audit(whose, "work.harness", h.map_or("", Harness::id), "user-local", "");
    }
    if let Some(c) = check {
        store.audit(whose, "work.check", c.as_ref().map_or("", |c| &c.command), "user-local", "");
    }
}

async fn of_session(State(st): S, Path(id): Path<String>) -> ApiResult {
    let id = st.app.store.resolve_session(&id).map_err(|e| ApiError(StatusCode::NOT_FOUND, e.to_string()))?;
    let store = &st.app.store;
    let bot = crate::agents::bound_agent(store, &id)?;
    let provider = session_provider(&st, &id)?;
    let bots = bot.as_ref().map_or_else(|| harness::herons(store), |b| b.harness());
    Ok(Json(json!({
        "harness": if harness::session_auto(store, &id) { Some("auto") } else { harness::of_session(store, &id).map(Harness::id) }, "agent_harness": if bot.is_none() && harness::herons_auto(store) { "auto" } else { bots.id() }, "harnesses": harnesses(&provider),
        "check": done_check::of_session(store, &id), "agent_check": done_check::of_agent(store, &crate::agents::session_agent(store, &id)),
        "last_check": done_check::last(store, &id),
    })))
}

async fn set_session(State(st): S, Path(id): Path<String>, Json(change): Json<Change>) -> ApiResult {
    let id = st.app.store.resolve_session(&id).map_err(|e| ApiError(StatusCode::NOT_FOUND, e.to_string()))?;
    let provider = match &change.agent {
        Some(bot) if st.app.store.kv_read(&format!("session_agent:{id}"))?.is_none() => agent(&st, bot)?.1,
        _ => session_provider(&st, &id)?,
    };
    if matches!(&change.harness, Some(Some(hid)) if hid == "auto") {
        harness::set_session_auto(&st.app.store, &id)?;
        let check = change.clone_check()?;
        if let Some(c) = &check {
            done_check::set_session(&st.app.store, &id, c.as_ref())?;
        }
        audit(&st.app.store, &id, None, &check);
        return of_session(State(st), Path(id)).await;
    }
    let (harness, check) = change.read(&provider)?;
    if let Some(h) = harness {
        harness::set_session(&st.app.store, &id, h)?;
    }
    if let Some(c) = &check {
        done_check::set_session(&st.app.store, &id, c.as_ref())?;
    }
    audit(&st.app.store, &id, harness, &check);
    of_session(State(st), Path(id)).await
}

async fn of_agent(State(st): S, Path(id): Path<String>) -> ApiResult {
    let (bot, provider) = agent(&st, &id)?;
    let harness = bot.map_or_else(|| harness::herons(&st.app.store), |b| b.harness());
    let auto = if id == "heron" { harness::herons_auto(&st.app.store) } else { false };
    Ok(Json(json!({"harness": if auto { "auto" } else { harness.id() }, "harnesses": harnesses(&provider), "check": done_check::of_agent(&st.app.store, &id)})))
}

async fn set_agent(State(st): S, Path(id): Path<String>, Json(change): Json<Change>) -> ApiResult {
    let (bot, provider) = agent(&st, &id)?;
    if matches!(&change.harness, Some(Some(hid)) if hid == "auto") {
        if bot.is_some() {
            return Err(bad("Auto is for Heron itself, or for one conversation."));
        }
        harness::set_herons_auto(&st.app.store)?;
        let check = change.clone_check()?;
        if let Some(c) = &check {
            done_check::set_agent(&st.app.store, &id, c.as_ref())?;
        }
        audit(&st.app.store, "agents", None, &check);
        return of_agent(State(st), Path(id)).await;
    }
    let (harness, check) = change.read(&provider)?;
    if let Some(h) = harness {
        let h = h.unwrap_or(Harness::Heron);
        match bot {
            Some(_) => crate::agents::set_harness(&st.app.store, &id, h).map(|_| ())?,
            None => harness::set_herons(&st.app.store, h)?,
        }
    }
    if let Some(c) = &check {
        done_check::set_agent(&st.app.store, &id, c.as_ref())?;
    }
    audit(&st.app.store, "agents", harness, &check);
    of_agent(State(st), Path(id)).await
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/sessions/{id}/work", get(of_session).post(set_session)).route("/agents/{id}/work", get(of_agent).post(set_agent))
}
