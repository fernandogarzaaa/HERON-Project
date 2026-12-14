//! Memory review routes (Phase 2): what the Mac's review screen needs beyond the existing
//! `GET/POST/DELETE /api/memories` and `POST /api/memories/{id}/confirm`.
//!
//! * `GET /api/memories/{id}/history`: the earlier wordings of one memory, newest first.
//! * `POST /api/memories/{id}/revise {content}`: new wording that keeps the memory's standing. A
//!   memory still waiting for the owner stays waiting (with its source), so rewording an outside
//!   fact never confirms it; a confirmed one becomes the owner's words. The old wording is kept as
//!   history, as `POST /api/memories/{id}` does.
//!
//! A child of `server` so it shares the router's auth layer and error type without adding to
//! `server.rs` beyond two route lines.

use super::{bad, ApiError, ApiResult, S};
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::Json;
use serde_json::{json, Value};

fn gone() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, "That memory is no longer saved.".into())
}

/// The source a revision is saved with: the owner's for a confirmed memory, and the memory's own
/// for one still waiting, so the new wording waits too.
pub(super) fn revision_source(confirmed: bool, source: &str) -> &str {
    if confirmed {
        "user"
    } else if crate::memory::starts_confirmed(source) {
        "outside"
    } else {
        source
    }
}

pub(super) async fn memory_history(State(st): S, Path(id): Path<i64>) -> ApiResult {
    if st.app.store.get_memory(id)?.is_none() {
        return Err(gone());
    }
    Ok(Json(json!({"id": id, "history": st.app.store.memory_history(id)?})))
}

pub(super) async fn revise_memory(State(st): S, Path(id): Path<i64>, Json(b): Json<Value>) -> ApiResult {
    let content = b.get("content").and_then(|c| c.as_str()).map(str::trim).filter(|c| c.len() >= 3).ok_or_else(|| bad("Write what Heron should remember."))?;
    let existing = st.app.store.get_memory(id)?.ok_or_else(gone)?;
    if content == existing.content {
        return Ok(Json(json!({"id": id, "confirmed": existing.confirmed})));
    }
    let source = revision_source(existing.confirmed, &existing.source);
    let saved = st.app.memory.save_replacing(content, &existing.kind, "", existing.importance, source, Some(id)).await?;
    let confirmed = st.app.store.get_memory(saved.id())?.map(|m| m.confirmed).unwrap_or(existing.confirmed);
    Ok(Json(json!({"id": saved.id(), "confirmed": confirmed})))
}

#[cfg(test)]
mod tests {
    use super::revision_source;

    #[test]
    fn a_waiting_memory_keeps_waiting_when_reworded() {
        assert_eq!(revision_source(false, "email"), "email");
        assert_eq!(revision_source(false, "user"), "outside", "a waiting row never comes back confirmed");
        assert_eq!(revision_source(true, "email"), "user");
        assert!(!crate::memory::starts_confirmed(revision_source(false, "calendar")));
    }
}
