//! "How well I know you": the score, the switch, the next few guesses, and forgetting them. Nothing here
//! answers a question for the owner.

use super::*;
use crate::stand_in::{self, questions, run, score, Settings};

/// Guesses with an answer that are listed, newest first.
const SHOWN: usize = 100;

fn failed(e: anyhow::Error) -> ApiError {
    if e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() {
        return ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into());
    }
    bad(&format!("{e:#}"))
}

fn overview(st: &ServerState, note: Option<String>) -> ApiResult {
    let store = &st.app.store;
    let settings = stand_in::settings(store);
    let asked = questions::all(store)?;
    let guesses: HashMap<String, stand_in::Guess> = stand_in::guesses(store)?.into_iter().map(|g| (g.id.clone(), g)).collect();
    let both: Vec<_> = asked.iter().filter_map(|q| guesses.get(&q.id).map(|g| (q, g))).collect();
    let known: Vec<_> = both.iter().filter_map(|(q, g)| q.yes.map(|yes| (*q, *g, yes))).collect();
    let pairs: Vec<(bool, bool)> = known.iter().map(|(_, g, yes)| (g.yes, *yes)).collect();
    let kinds: Vec<(&'static str, bool, bool)> = known.iter().map(|(q, g, yes)| (q.kind, g.yes, *yes)).collect();
    let rows: Vec<Value> = known
        .iter()
        .take(SHOWN)
        .map(|(q, g, yes)| json!({"id": q.id, "kind": q.kind, "title": q.title, "asked": q.asked, "outside": q.outside, "answer": yes, "guess": g.yes, "sure": g.sure, "why": g.why, "before": g.before}))
        .collect();
    let left = st.app.stand_in_left()?;
    Ok(Json(json!({
        "on": settings.on, "daily": settings.daily, "left_today": run::left_today(store, &settings),
        "answered": asked.iter().filter(|q| q.yes.is_some()).count(),
        "to_guess": left.questions, "calls": left.calls, "dollars": left.dollars,
        "has_guesses": !guesses.is_empty(),
        // Only how many: a guess the owner can see before they answer would steer them.
        "waiting": both.len() - known.len(),
        "before": known.iter().filter(|(_, g, _)| g.before).count(),
        "score": score::score(&pairs), "kinds": score::by_kind(&kinds), "guesses": rows, "note": note,
    })))
}

async fn show(State(st): S) -> ApiResult {
    overview(&st, None)
}

#[derive(Deserialize)]
struct Change {
    on: Option<bool>,
    daily: Option<u32>,
    /// Delete every guess. Only with the switch off.
    #[serde(default)]
    forget: bool,
}

async fn set(State(st): S, Json(b): Json<Change>) -> ApiResult {
    let store = &st.app.store;
    let was = stand_in::settings(store);
    let now = Settings { on: b.on.unwrap_or(was.on), daily: b.daily.unwrap_or(was.daily) };
    if b.forget && now.on {
        return Err(bad("Turn guessing off first."));
    }
    stand_in::save_settings(store, &now).map_err(failed)?;
    if now.on != was.on {
        store.audit("stand_in", "stand_in.guess", if now.on { "on" } else { "off" }, "user-local", "");
    }
    if b.forget {
        stand_in::forget(store)?;
        store.audit("stand_in", "stand_in.forget", "", "user-local", "");
    }
    overview(&st, None)
}

/// One model call's worth of guesses. The screen asks again until nothing is left or the owner stops it.
async fn guess(State(st): S) -> ApiResult {
    crate::risk_notice::check(&st.app.store).map_err(|e| failed(e.into()))?;
    let pass = st.app.guess_answers().await.map_err(failed)?;
    overview(&st, pass.note)
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/stand-in", get(show).post(set)).route("/stand-in/guess", post(guess))
}
