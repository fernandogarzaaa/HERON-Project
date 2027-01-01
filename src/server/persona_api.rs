//! Heron's self-model and persona history over the API (docs/designs/heron-animated-personas.md
//! §4 and §5). Every route is local-only, like the other settings routes: another device can
//! neither read the self-model nor change the character.
//!
//! * `GET /api/self?session=`: Heron's state as sourced lines, `{lines: [{topic, text, source}]}`.
//! * `GET /api/persona/versions?limit=`: `{versions, dials, current}`, newest first.
//! * `GET /api/persona/diff?from=&to=`: what changed between two versions.
//! * `POST /api/persona/tone {tone: {key: step}}`: set tone dials; a new version.
//! * `POST /api/persona/versions/{id}/restore`: back to that version, as a new version.

use super::{bad, ApiResult, S};
use crate::persona::{self, Requester};
use axum::extract::{Path, Query, State};
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
pub(super) struct SelfQuery {
    #[serde(default)]
    session: Option<String>,
}

pub(super) async fn get_self(State(st): S, Query(q): Query<SelfQuery>) -> ApiResult {
    let cfg = st.app.cfg();
    let mode = st.app.policy.mode().name();
    // The owner reads this at the Mac, so it is not redacted; the model's `describe_self` is.
    let lines = crate::self_model::describe(&cfg, &st.app.store, crate::self_model::Ask { mode: Some(mode), session: q.session.as_deref(), private: false, from_phone: false });
    Ok(Json(json!({"lines": lines})))
}

#[derive(Deserialize)]
pub(super) struct VersionsQuery {
    #[serde(default)]
    limit: Option<usize>,
}

pub(super) async fn list_versions(State(st): S, Query(q): Query<VersionsQuery>) -> ApiResult {
    let cfg = st.app.cfg();
    let current = persona::ensure_current(&cfg, &st.app.store)?;
    let versions: Vec<Value> = persona::history(&st.app.store, persona::DEFAULT_PERSONA_ID, q.limit.unwrap_or(100).clamp(1, 1000))?.iter().map(|v| v.to_json()).collect();
    Ok(Json(json!({"versions": versions, "dials": persona::dials_json(), "current": current.id})))
}

#[derive(Deserialize)]
pub(super) struct DiffQuery {
    from: i64,
    to: i64,
}

pub(super) async fn diff_versions(State(st): S, Query(q): Query<DiffQuery>) -> ApiResult {
    let (Some(a), Some(b)) = (persona::version(&st.app.store, q.from)?, persona::version(&st.app.store, q.to)?) else {
        return Err(bad("there is no such persona version"));
    };
    Ok(Json(persona::diff(&a, &b)))
}

pub(super) async fn set_tone(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let Some(tone) = b.get("tone").and_then(|t| t.as_object()) else {
        return Err(bad("send {\"tone\": {\"length\": \"short\"}}"));
    };
    let mut traits = vec![];
    for (k, v) in tone {
        let Some(v) = v.as_str() else { return Err(bad("each tone setting is one of its named steps")) };
        traits.push((k.clone(), v.to_string()));
    }
    let change = persona::Change { traits, note: "changed in Settings".into(), ..Default::default() };
    let v = persona::apply(&st.app.cfg(), &st.app.store, &change, persona::Cause::Edit, Requester::settings())?;
    Ok(Json(v.to_json()))
}

pub(super) async fn restore_version(State(st): S, Path(id): Path<i64>) -> ApiResult {
    let v = persona::restore(&st.app.cfg(), &st.app.store, id, Requester::settings())?;
    Ok(Json(v.to_json()))
}
