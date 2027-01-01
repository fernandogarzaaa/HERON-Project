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
    let new_id = if existing.confirmed {
        st.app.memory.save_replacing(content, &existing.kind, "", existing.importance, "user", Some(id)).await?.id()
    } else {
        st.app.memory.reword_waiting(&existing, content).await.map_err(|e| ApiError(StatusCode::CONFLICT, e.to_string()))?
    };
    super::memory::memory_changed(&st);
    let confirmed = st.app.store.get_memory(new_id)?.map(|m| m.confirmed).unwrap_or(existing.confirmed);
    Ok(Json(json!({"id": new_id, "confirmed": confirmed})))
}

#[cfg(test)]
mod tests {
    use super::revise_memory;
    use crate::app::App;
    use crate::config::Config;
    use crate::llm::ScriptedLlm;
    use crate::store::Store;
    use axum::extract::{Path, State};
    use axum::Json;
    use serde_json::json;
    use std::sync::Arc;

    /// An app on a temp home, and the server state the revise route reads.
    async fn state() -> (tempfile::TempDir, Arc<crate::server::ServerState>) {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        cfg.ensure_home().unwrap();
        cfg.enroll_test_vault();
        let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap());
        let st = crate::server::ServerState::new(app, "t".into(), true, crate::oauth::ProviderHttp::Live);
        (dir, st)
    }

    /// Reword a waiting memory saved from `source` through the route, and check it replaced the old
    /// row instead of sitting beside it.
    async fn reword_a_waiting_memory(source: &str) {
        let (_dir, st) = state().await;
        let old = st.app.memory.save("The user lives in Lisbon", "fact", "", 0.5, source).await.unwrap().id();
        assert!(!st.app.store.get_memory(old).unwrap().unwrap().confirmed, "{source}: starts waiting");

        let Json(out) = revise_memory(State(st.clone()), Path(old), Json(json!({"content": "The user lives in Porto and works from home"}))).await.ok().expect("the revise route answers");
        let new = out["id"].as_i64().unwrap();

        assert_ne!(new, old);
        assert_eq!(out["confirmed"], false, "{source}: a reworded waiting memory still waits");
        let rows = st.app.store.list_memories_filtered(None, None, None).unwrap();
        let texts: Vec<&str> = rows.iter().map(|m| m.content.as_str()).collect();
        assert_eq!(texts, vec!["The user lives in Porto and works from home"], "{source}: one current row, not a duplicate");
        assert_eq!(rows[0].source, source, "{source}: keeps where it came from");
        assert!(st.app.store.get_memory(old).unwrap().is_none(), "{source}: the old row is retired");
        assert_eq!(st.app.store.memory_history(new).unwrap(), vec!["The user lives in Lisbon".to_string()], "{source}: the old wording is kept as history");
    }

    #[tokio::test]
    async fn revising_a_waiting_auto_memory_replaces_it_and_keeps_history() {
        reword_a_waiting_memory("auto").await;
    }

    #[tokio::test]
    async fn revising_a_waiting_outside_memory_replaces_it_and_keeps_history() {
        reword_a_waiting_memory("email").await;
    }

    #[tokio::test]
    async fn revising_a_confirmed_memory_makes_the_new_wording_the_owners() {
        let (_dir, st) = state().await;
        let old = st.app.memory.save("The user lives in Lisbon", "fact", "", 0.5, "agent").await.unwrap().id();
        let Json(out) = revise_memory(State(st.clone()), Path(old), Json(json!({"content": "The user lives in Porto and works from home"}))).await.ok().expect("the revise route answers");
        let new = out["id"].as_i64().unwrap();
        assert_eq!(out["confirmed"], true);
        assert_eq!(st.app.store.get_memory(new).unwrap().unwrap().source, "user");
        assert_eq!(st.app.store.list_memories_filtered(None, None, None).unwrap().len(), 1);
        assert_eq!(st.app.store.memory_history(new).unwrap(), vec!["The user lives in Lisbon".to_string()]);
    }
}
