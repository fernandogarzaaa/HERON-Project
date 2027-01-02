//! Suggestion-card routes (docs/designs/heron-proactive-onboarding.md §6, §7, §11).
//!
//! `approve` is the only action that starts work. It starts the card's fixed brief in a new
//! conversation of origin `proactive`, tainted before its first turn, under the normal approval
//! sheet: any write or send inside it asks first. No card does anything else on approval.

use super::{bad, ApiError, ApiResult, ServerState, S};
use super::chat::Turn;
use crate::agent::{Origin, Session};
use crate::proactive::{evidence::Source, rules, Kind};
use crate::store::{Card, Store};
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::Json;
use serde_json::{json, Value};
use std::sync::Arc;

/// The most a "tell Heron why" note keeps.
const MAX_NOTE_CHARS: usize = 200;
/// The most text an edited brief may carry.
const MAX_EDIT_CHARS: usize = 4_000;

pub(super) fn list_cards(st: &ServerState) -> ApiResult {
    st.app.store.expire_cards(crate::util::now_ts())?;
    Ok(Json(json!(st.app.store.list_cards(true, 20)?)))
}

/// Start a conversation's run in the background, as `/chat` does, without streaming it here: the
/// app follows it on `/api/events`. None when the conversation is already busy.
pub(super) fn start_run(st: &Arc<ServerState>, session: Session, message: String) -> Option<String> {
    start_run_as(st, session, message, Turn::Typed)
}

pub(super) fn start_run_as(st: &Arc<ServerState>, session: Session, message: String, turn: Turn) -> Option<String> {
    let mut running = st.running.lock().unwrap();
    if running.contains_key(&session.id) {
        return None;
    }
    Some(super::chat::begin(st, &mut running, session, message, turn, None))
}

/// A new conversation for work the owner approved from outside content: tainted before its first turn.
pub(super) fn outside_session(store: &crate::store::Store, title: &str) -> anyhow::Result<Session> {
    let session = Session::create_with_origin(store, &format!("✦ {title}"), Origin::Proactive)?;
    store.kv_set(&format!("tainted:{}", session.id), "1")?;
    session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    Ok(session)
}

fn prior_answer(store: &Store, id: i64, action: &str) -> ApiResult {
    let current = || store.get_card(id).ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "That suggestion no longer exists."));
    let mut card = current()?;
    if card.status == "new" && card.expires_at.is_some_and(|t| t <= crate::util::now_ts()) {
        store.answer_card(id, "expired", None, None)?;
        card = current()?;
    }
    match card.status.as_str() {
        "approved" if action == "approve" => Ok(Json(json!({"status": "approved", "session_id": card.session_id, "run_id": Value::Null}))),
        "expired" => Err(ApiError::new(StatusCode::GONE, "That suggestion has expired.")),
        _ => Err(ApiError::new(StatusCode::CONFLICT, "That suggestion was already answered.")),
    }
}

/// One card answered. Bodies are §11's: approve, accept, snooze, dismiss and never.
pub(super) async fn answer(st: &Arc<ServerState>, card: Card, b: Value) -> ApiResult {
    let store = &st.app.store;
    let action = b.get("action").and_then(|a| a.as_str()).unwrap_or("");
    let stale = || prior_answer(store, card.id, action);
    if card.status != "new" || card.expires_at.is_some_and(|t| t <= crate::util::now_ts()) {
        return stale();
    }
    match action {
        "approve" => {
            if Kind::parse(&card.kind).is_none() || card.class != "run" {
                return Err(bad("This kind of suggestion can't be approved here."));
            }
            if crate::risk_notice::blocks(store) {
                return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
            }
            // The session's own route writes the brief and picks the account. It returns the same
            // conversation when the session is already being continued.
            if card.kind == Kind::ContinueSession.as_str() {
                let key = crate::proactive::session::key_of(&card).ok_or_else(|| bad("This suggestion names no session."))?;
                let super::inherit::Continuation::Ready(c) = super::inherit::continue_unfinished(st, key, card.id).await? else {
                    return stale();
                };
                return Ok(Json(json!({"status": "approved", "session_id": c.session_id, "run_id": c.run_id})));
            }
            // The owner may edit the brief. Their typing does not launder the evidence it points at,
            // so the conversation is tainted either way.
            let brief = match b.get("edit").and_then(|e| e.get("text")).and_then(|t| t.as_str()).map(str::trim) {
                Some(t) if !t.is_empty() => {
                    if t.chars().count() > MAX_EDIT_CHARS {
                        return Err(bad("That brief is too long."));
                    }
                    format!("{t}\n\n{}", card.prompt)
                }
                _ => card.prompt.clone(),
            };
            // A bot's offer is done by that bot, under its own instructions and limits. Without the bot
            // nobody has those, so nothing starts. Its open offers go when it is removed; this is for one
            // that was made or kept since.
            let by = (card.kind == Kind::BotOffer.as_str()).then(|| card.evidence[0]["key"].as_str().unwrap_or("")).filter(|id| !id.is_empty() && *id != "heron");
            if let Some(id) = by {
                if !crate::agents::list(store)?.iter().any(|a| a.id == id) {
                    store.answer_card(card.id, "dismissed", Some("ruled_out"), None)?;
                    return Err(ApiError::new(StatusCode::CONFLICT, "The agent that offered this was removed, so nothing was started. If you still want it done, ask for it in a chat."));
                }
            }
            let session = outside_session(store, &card.title)?;
            if crate::proactive::offer::is_own_code(&card) {
                let cfg = st.app.cfg();
                let (db, sid, title) = (store.clone(), session.id.clone(), card.title.clone());
                // It asks the remote for the newest code first, which can take a while.
                let made = tokio::task::spawn_blocking(move || crate::evolution::own_change::start(&db, &cfg, &sid, &title)).await.unwrap_or_else(|e| Err(anyhow::anyhow!("{e}")));
                if let Err(e) = made {
                    store.delete_session(&session.id)?;
                    return Err(bad(&format!("Heron could not make a copy of its code: {e:#}")));
                }
            }
            let sid = session.id.clone();
            if let Some(id) = by {
                store.kv_set(&format!("session_agent:{sid}"), id)?;
            }
            // Two requests can both have read the card as open. The one that marks it starts the work.
            if !store.claim_card(card.id, &sid)? {
                if crate::proactive::offer::is_own_code(&card) {
                    let (db, id) = (store.clone(), sid.clone());
                    let _ = tokio::task::spawn_blocking(move || crate::project_copy::discard(&db, &id, true)).await;
                }
                store.delete_session(&sid)?;
                return stale();
            }
            if let Some(id) = crate::followups::card_for(&card) {
                // Removed meanwhile: the owner's yes still counts for the card they read.
                let _ = crate::followups::started(store, id, &sid);
            }
            let run_id = start_run(st, session, brief);
            Ok(Json(json!({"status": "approved", "session_id": sid, "run_id": run_id})))
        }
        // Status only: never a prompt, and nothing starts.
        "accept" => {
            if !store.answer_card(card.id, "accepted", None, None)? {
                return stale();
            }
            Ok(Json(json!({"status": "accepted", "session_id": card.session_id})))
        }
        "snooze" => {
            if !store.answer_card(card.id, "snoozed", None, None)? {
                return stale();
            }
            Ok(Json(json!({"status": "snoozed"})))
        }
        "dismiss" => {
            // A plain dismiss, from older clients, means "not useful".
            let reason = match b.get("reason").and_then(|r| r.as_str()) {
                None | Some("not_useful") => "not_useful",
                Some("done") => "done",
                Some(_) => return Err(bad("Unknown reason.")),
            };
            if !store.answer_card(card.id, "dismissed", Some(reason), None)? {
                return stale();
            }
            // "Tell Heron why": the owner's own words, typed in the app.
            if let Some(note) = b.get("note").and_then(|n| n.as_str()).map(str::trim).filter(|n| !n.is_empty()) {
                let note: String = note.chars().filter(|c| !c.is_control()).take(MAX_NOTE_CHARS).collect();
                st.app.memory.save(&format!("About suggestions: {note}"), "preference", "", 0.6, "user").await.map_err(|_| {
                    ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "The suggestion was dismissed, but saving your preference failed. Check Memory before saving it separately.")
                })?;
            }
            Ok(Json(json!({"status": "dismissed"})))
        }
        "never" => {
            let kind = card.kind.as_str();
            let lead = card.evidence.as_array().and_then(|a| a.first()).cloned().unwrap_or(Value::Null);
            let (rule_kind, source, key, label) = match b.get("scope").and_then(|s| s.as_str()) {
                Some("kind") => (kind.to_string(), "*".to_string(), "*".to_string(), format!("No {} cards", kind.replace('_', " "))),
                Some("source") => {
                    let (Some(source), Some(key)) = (lead["source"].as_str(), lead["key"].as_str()) else { return Err(bad("This suggestion has nothing to rule out.")) };
                    if Source::parse(source).is_none() {
                        return Err(bad("This suggestion has nothing to rule out."));
                    }
                    (kind.to_string(), source.to_string(), key.to_lowercase(), lead["label"].as_str().unwrap_or(key).to_string())
                }
                Some("topic") => {
                    let topic = b.get("topic").and_then(|t| t.as_str()).and_then(rules::topic).ok_or_else(|| bad("Type a topic first."))?;
                    ("*".to_string(), "*".to_string(), topic.clone(), format!("Anything about {topic}"))
                }
                _ => return Err(bad("Unknown scope.")),
            };
            let Some(rule_id) = store.dismiss_card_with_rule(card.id, &rule_kind, &source, &key, &label).map_err(|_| {
                ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "The rule could not be saved. Refresh your suggestions and try again.")
            })? else {
                return stale();
            };
            rule_out_open_cards(st)?;
            Ok(Json(json!({"status": "dismissed", "rule_id": rule_id})))
        }
        _ => Err(bad("Unknown action.")),
    }
}

/// Open cards a rule now stops are taken down. They do not count against the bar.
fn rule_out_open_cards(st: &ServerState) -> anyhow::Result<()> {
    let ruleset = st.app.store.suggestion_rules()?;
    for card in st.app.store.list_cards(true, 200)? {
        let Some(kind) = Kind::parse(&card.kind) else { continue };
        let hit = card.evidence.as_array().into_iter().flatten().any(|e| {
            let Some(source) = e["source"].as_str().and_then(Source::parse) else { return false };
            let item = crate::proactive::Evidence { id: String::new(), source, origin: String::new(), reference: String::new(), label: String::new(), key: e["key"].as_str().unwrap_or("").to_string(), title: card.title.clone(), excerpt: String::new(), ts: 0 };
            ruleset.iter().any(|r| rules::blocks(r, kind, &item))
        });
        if hit {
            st.app.store.answer_card(card.id, "dismissed", Some("ruled_out"), None)?;
        }
    }
    Ok(())
}

pub(super) async fn list_rules(State(st): S) -> ApiResult {
    Ok(Json(json!(st.app.store.suggestion_rules()?)))
}

/// A topic rule from onboarding or Settings.
pub(super) async fn add_rule(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let origin = match b.get("origin").and_then(|o| o.as_str()) {
        Some(o @ ("onboarding" | "settings")) => o,
        _ => return Err(bad("Unknown origin.")),
    };
    let topic = b.get("topic").and_then(|t| t.as_str()).and_then(rules::topic).ok_or_else(|| bad("Type a topic first."))?;
    let id = st.app.store.add_suggestion_rule("*", "*", &topic, &format!("Anything about {topic}"), origin)?;
    rule_out_open_cards(&st)?;
    Ok(Json(json!({"id": id})))
}

pub(super) async fn delete_rule(State(st): S, Path(id): Path<i64>) -> ApiResult {
    if !st.app.store.delete_suggestion_rule(id)? {
        return Err(ApiError(StatusCode::NOT_FOUND, "That rule no longer exists.".into()));
    }
    Ok(Json(json!({"ok": true})))
}

/// The sources cards may be made from, as `POST /api/awareness` takes them.
pub(super) fn parse_sources(v: &Value) -> std::result::Result<Vec<String>, ApiError> {
    let list = v.as_array().ok_or_else(|| bad("sources must be a list."))?;
    let mut out: Vec<String> = vec![];
    for s in list {
        match s.as_str() {
            Some(s) if Source::SETTINGS.contains(&s) => {
                if !out.iter().any(|o| o == s) {
                    out.push(s.to_string());
                }
            }
            _ => return Err(bad("Unknown suggestion source.")),
        }
    }
    Ok(out)
}
