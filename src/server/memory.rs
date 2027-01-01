//! Memory list, add, confirm, edit, and delete.

use super::*;

// ---------- memory / tasks / schedules / inbox / audit ----------

#[derive(Deserialize)]
pub(super) struct SearchQuery {
    q: Option<String>,
}

pub(super) async fn list_memories(State(st): super::S, Query(q): Query<SearchQuery>) -> super::ApiResult {
    let items = match q.q.as_deref().map(str::trim).filter(|q| !q.is_empty()) {
        Some(query) => st.app.memory.search(query, 50).await?,
        None => st.app.store.list_memories_filtered(None, None, None)?,
    };
    let mut rows = Vec::with_capacity(items.len());
    // Heron's notes on its own errors have a page of their own.
    for item in items.into_iter().filter(|m| m.kind != "evolution_signal") {
        // The user sees what confirming a waiting memory would replace.
        let corrects = if item.confirmed { None } else { st.app.store.correction_of(item.id)? };
        let mut row = serde_json::to_value(&item).map_err(anyhow::Error::from)?;
        row["valid_until"] = json!(item.valid_until);
        if let Some(old) = corrects {
            row["corrects"] = json!(old.content);
        }
        rows.push(row);
    }
    Ok(Json(json!(rows)))
}

pub(super) fn memory_changed(st: &super::ServerState) {
    st.app.events.publish("", "", json!({"type":"memory_changed"}));
}

pub(super) async fn add_memory(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let content = b.get("content").and_then(|c| c.as_str()).map(str::trim).filter(|c| c.len() >= 3).ok_or_else(|| super::bad("Write what Heron should remember."))?;
    let kind = b.get("kind").and_then(|c| c.as_str()).unwrap_or("fact");
    // The app sends a forgotten or edited row back with its own source, so an outside fact keeps
    // its standing. Any source but `user` can only lower trust: `user` is what this route gives.
    let mut source = b.get("source").and_then(|s| s.as_str()).unwrap_or("user");
    if source.len() > 32 || !source.bytes().all(|c| c.is_ascii_lowercase() || c == b'_') {
        return Err(super::bad("Unknown memory source."));
    }
    // A row that was waiting for the owner's confirmation comes back waiting, whatever its source.
    if b.get("confirmed").and_then(|c| c.as_bool()) == Some(false) && crate::memory::starts_confirmed(source) {
        source = "outside";
    }
    let out = st.app.memory.save(content, kind, "", 0.7, source).await?;
    memory_changed(&st);
    Ok(Json(json!({"id": out.id()})))
}

pub(super) async fn confirm_memory(State(st): super::S, Path(id): Path<i64>, body: Option<Json<Value>>) -> super::ApiResult {
    let shown = match body.as_ref().and_then(|Json(b)| b.get("content")) {
        None => None,
        Some(Value::String(text)) => Some(text.as_str()),
        Some(_) => return Err(super::bad("Send the wording you confirmed.")),
    };
    let confirmed = st.app.store.confirm_shown_memory(id, shown)?;
    if confirmed {
        memory_changed(&st);
    }
    Ok(Json(json!({"confirmed": confirmed})))
}

/// Replace one memory's wording. The previous wording stays as history.
/// The person at the computer is the source, so the new wording is confirmed.
pub(super) async fn edit_memory(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Value>) -> super::ApiResult {
    let content = b
        .get("content")
        .and_then(|c| c.as_str())
        .map(str::trim)
        .filter(|c| c.len() >= 3)
        .ok_or_else(|| super::bad("Write what Heron should remember."))?;
    let existing = st.app.store.get_memory(id)?.ok_or_else(|| {
        super::ApiError(StatusCode::NOT_FOUND, "That memory is no longer saved.".into())
    })?;
    let saved = st
        .app
        .memory
        .save_replacing(content, &existing.kind, "", existing.importance, "user", Some(id))
        .await?;
    memory_changed(&st);
    Ok(Json(json!({"id": saved.id()})))
}

pub(super) async fn delete_memory(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let gone = st.app.store.forget_memory(id)?;
    offer_undo(st, id, gone)
}

fn offer_undo(st: Arc<super::ServerState>, id: i64, gone: Option<crate::store::ForgottenMemory>) -> super::ApiResult {
    let deleted = gone.is_some();
    if let Some(gone) = gone {
        let until = tokio::time::Instant::now() + UNDO_FOR;
        let mut kept = st.forgotten.lock().unwrap();
        // An id can be used again, so only its last memory is kept.
        kept.retain(|(old, ..)| *old != id);
        kept.push((id, gone, until));
        drop(kept);
        memory_changed(&st);
        tokio::spawn(async move {
            tokio::time::sleep_until(until).await;
            st.forgotten.lock().unwrap().retain(|(.., end)| *end > until);
        });
    }
    Ok(Json(json!({"deleted": deleted})))
}

/// How long a deleted memory can be put back. Only in the process, never on disk.
pub(super) const UNDO_FOR: std::time::Duration = std::time::Duration::from_secs(if cfg!(test) { 2 } else { 60 });

/// Undo a delete: the same memory comes back, with its dates, uses, standing and earlier wordings.
pub(super) async fn restore_memory(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let mut kept = st.forgotten.lock().unwrap();
    let gone = || super::ApiError(StatusCode::NOT_FOUND, "That memory can no longer be brought back.".into());
    let at = kept.iter().position(|(old, ..)| *old == id).ok_or_else(gone)?;
    if !st.app.store.restore_memory(&kept[at].1)? {
        return Err(gone());
    }
    kept.remove(at);
    drop(kept);
    memory_changed(&st);
    Ok(Json(json!({"id": id})))
}

type Peer = Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>;

async fn impact(State(st): super::S, peer: Peer, headers: HeaderMap, Path(id): Path<i64>) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let plan = st.app.store.memory_impact(id)?.ok_or_else(stale)?;
    Ok(Json(json!(plan)))
}

async fn expired(State(st): super::S, peer: Peer, headers: HeaderMap) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let mut rows = Vec::new();
    for item in st.app.store.expired_memories()? {
        let mut row = json!(item);
        row["valid_until"] = json!(item.valid_until);
        rows.push(row);
    }
    Ok(Json(json!(rows)))
}

fn stale() -> super::ApiError {
    super::ApiError(StatusCode::CONFLICT, "This memory changed. Reload its details before trying again.".into())
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Change {
    ValidThrough { revision: String, date: String },
    NoEndDate { revision: String },
    Forget { revision: String },
}

fn deadline(day: &str) -> Option<i64> {
    use chrono::{Local, NaiveDate, NaiveTime, TimeZone};
    let date = NaiveDate::parse_from_str(day, "%Y-%m-%d").ok()?;
    if date < Local::now().date_naive() || date.to_string() != day || day.len() != 10 {
        return None;
    }
    let next = date.succ_opt()?.and_time(NaiveTime::MIN);
    Local.from_local_datetime(&next).earliest().map(|at| at.timestamp())
}

async fn change(State(st): super::S, peer: Peer, headers: HeaderMap, Path(id): Path<i64>, Json(body): Json<Change>) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let (revision, until) = match body {
        Change::Forget { revision } => {
            let gone = st.app.store.forget_memory_checked(id, Some(&revision))?.ok_or_else(stale)?;
            return offer_undo(st, id, Some(gone));
        }
        Change::ValidThrough { revision, date } => {
            let at = deadline(&date).ok_or_else(|| super::bad("Choose today or a later date on this Mac."))?;
            (revision, Some(at))
        }
        Change::NoEndDate { revision } => (revision, None),
    };
    if !st.app.store.set_memory_deadline(id, &revision, until)? {
        return Err(stale());
    }
    memory_changed(&st);
    Ok(Json(json!({"id": id, "valid_until": until})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/sessions/{id}/answer-context", post(super::answer_context::handle))
        .route("/memories", get(list_memories).post(add_memory))
        .route("/memories/expired", get(expired))
        .route("/memories/{id}/impact", get(impact).post(change))
        .route("/memories/{id}", post(edit_memory).delete(delete_memory))
        .route("/memories/{id}/confirm", post(confirm_memory))
        .route("/memories/{id}/restore", post(restore_memory))
        .route("/memories/{id}/history", get(super::memory_review_api::memory_history))
        .route("/memories/{id}/revise", post(super::memory_review_api::revise_memory))
}

#[cfg(test)]
mod lifecycle_tests {
    use super::*;

    #[test]
    fn a_day_is_inclusive_and_cannot_be_set_remotely() {
        use chrono::{Local, TimeZone};
        let today = Local::now().date_naive();
        let end = deadline(&today.to_string()).unwrap();
        assert_eq!(Local.timestamp_opt(end - 1, 0).unwrap().date_naive(), today);
        assert_eq!(Local.timestamp_opt(end, 0).unwrap().date_naive(), today.succ_opt().unwrap());
        assert!(deadline(&today.pred_opt().unwrap().to_string()).is_none());
        assert!(deadline("2031-02-29").is_none());
        assert!(deadline("tomorrow").is_none());
        for route in ["/api/memories/expired", "/api/memories/2/impact"] {
            assert!(!super::super::auth::another_device_may_call(&axum::http::Method::POST, route));
            assert!(!super::super::auth::another_device_may_call(&axum::http::Method::GET, route));
        }
    }
}
