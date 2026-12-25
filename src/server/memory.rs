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
        None => st.app.store.list_memories(None, 500)?,
    };
    let mut rows = Vec::with_capacity(items.len());
    for item in items {
        // The user sees what confirming a waiting memory would replace.
        let corrects = if item.confirmed { None } else { st.app.store.correction_of(item.id)? };
        let mut row = serde_json::to_value(&item).map_err(anyhow::Error::from)?;
        if let Some(old) = corrects {
            row["corrects"] = json!(old.content);
        }
        rows.push(row);
    }
    Ok(Json(json!(rows)))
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
    Ok(Json(json!({"id": out.id()})))
}

pub(super) async fn confirm_memory(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    Ok(Json(json!({"confirmed": st.app.store.confirm_memory(id)?})))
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
    Ok(Json(json!({"id": saved.id()})))
}

pub(super) async fn delete_memory(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let gone = st.app.store.forget_memory(id)?;
    let deleted = gone.is_some();
    if let Some(gone) = gone {
        *st.forgotten.lock().unwrap() = Some((id, gone));
        tokio::spawn(async move {
            tokio::time::sleep(UNDO_FOR).await;
            st.forgotten.lock().unwrap().take_if(|(kept, _)| *kept == id);
        });
    }
    Ok(Json(json!({"deleted": deleted})))
}

/// How long the last deleted memory can be put back. Only in the process, never on disk.
const UNDO_FOR: std::time::Duration = std::time::Duration::from_secs(60);

/// Undo the last delete: the same memory comes back, with its dates, uses, standing and earlier wordings.
pub(super) async fn restore_memory(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let mut kept = st.forgotten.lock().unwrap();
    let gone = || super::ApiError(StatusCode::NOT_FOUND, "That memory can no longer be brought back.".into());
    let (_, memory) = kept.as_ref().filter(|(last, _)| *last == id).ok_or_else(gone)?;
    if !st.app.store.restore_memory(memory)? {
        return Err(gone());
    }
    *kept = None;
    Ok(Json(json!({"id": id})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/memories", get(list_memories).post(add_memory))
        .route("/memories/{id}", post(edit_memory).delete(delete_memory))
        .route("/memories/{id}/confirm", post(confirm_memory))
        .route("/memories/{id}/restore", post(restore_memory))
        .route("/memories/{id}/history", get(super::memory_review_api::memory_history))
        .route("/memories/{id}/revise", post(super::memory_review_api::revise_memory))
}
