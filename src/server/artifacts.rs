//! Artifacts for the app: the list with its previews, one with its versions, the owner's changes, pin,
//! restore, delete and export. A paired phone gets only the list, one of them, its ticks and
//! words, and the pin (`phone_routes`).

use super::*;
use crate::artifacts::{self as arts, Kind};
use crate::store::artifacts::{Artifact, ArtifactChanged};
use base64::Engine;

fn missing() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "That artifact no longer exists.")
}

/// A change over a version that is no longer the current one is a conflict, so the app can reload.
fn refused(e: anyhow::Error) -> ApiError {
    match e.downcast_ref::<ArtifactChanged>() {
        Some(_) => ApiError::new(StatusCode::CONFLICT, "This was changed since you opened it."),
        None => e.into(),
    }
}

fn describe(st: &ServerState, a: &Artifact) -> Value {
    let mut v = json!(a);
    v["session_title"] = json!(st.app.store.session_title(&a.session_id));
    v["agent"] = json!(crate::agents::agent_label(&st.app.store, &crate::agents::session_agent(&st.app.store, &a.session_id)));
    v
}

async fn list(State(st): super::S) -> super::ApiResult {
    let all: Vec<Value> = st.app.store.artifacts()?.iter().map(|a| describe(&st, a)).collect();
    Ok(Json(json!({"artifacts": all})))
}

#[derive(Deserialize)]
struct Which {
    version: Option<i64>,
}

/// One artifact and the content of the version asked for. A page's content is the whole safe document.
async fn show(State(st): super::S, Path(id): Path<i64>, Query(q): Query<Which>) -> super::ApiResult {
    let a = st.app.store.artifact(id)?.ok_or_else(missing)?;
    let (title, content) = st.app.store.artifact_content(id, q.version)?.ok_or_else(missing)?;
    let (content, links) = if a.kind == Kind::Page.as_str() {
        let page = arts::page_document(&content)?;
        (page.html, page.links)
    } else {
        (content, vec![])
    };
    Ok(Json(json!({"artifact": describe(&st, &a), "shown_version": q.version.unwrap_or(a.version), "shown_title": title, "content": content, "links": links, "versions": st.app.store.artifact_versions(id)?})))
}

#[derive(Deserialize)]
struct Change {
    /// The version the owner was looking at.
    base: i64,
    title: Option<String>,
    content: Option<String>,
}

/// The owner changed something on one device. The others load it again.
fn tell(st: &ServerState, id: i64) {
    st.app.events.publish("", "", json!({"type": "artifact_changed", "id": id}));
}

async fn change(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Change>) -> super::ApiResult {
    let version = arts::owner_edit(&st.app.store, id, b.base, b.title.as_deref(), b.content.as_deref()).map_err(refused)?.ok_or_else(missing)?;
    tell(&st, id);
    Ok(Json(json!({"version": version})))
}

#[derive(Deserialize)]
struct Restore {
    base: i64,
    version: i64,
}

async fn restore(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Restore>) -> super::ApiResult {
    let version = arts::restore(&st.app.store, id, b.base, b.version).map_err(refused)?.ok_or_else(missing)?;
    tell(&st, id);
    Ok(Json(json!({"version": version})))
}

#[derive(Deserialize)]
struct Pin {
    pinned: bool,
}

async fn pin(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Pin>) -> super::ApiResult {
    if !st.app.store.pin_artifact(id, b.pinned)? {
        return Err(missing());
    }
    tell(&st, id);
    Ok(Json(json!({"pinned": b.pinned})))
}

async fn delete(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    if !st.app.store.delete_artifact(id)? {
        return Err(missing());
    }
    tell(&st, id);
    Ok(Json(json!({"deleted": true})))
}

#[derive(Deserialize)]
struct Export {
    format: String,
    version: Option<i64>,
}

async fn export(State(st): super::S, Path(id): Path<i64>, Query(q): Query<Export>) -> super::ApiResult {
    let a = st.app.store.artifact(id)?.ok_or_else(missing)?;
    let (title, content) = st.app.store.artifact_content(id, q.version)?.ok_or_else(missing)?;
    let bytes = arts::export(Kind::parse(&a.kind)?, &title, &content, &q.format)?;
    Ok(Json(json!({"data": base64::engine::general_purpose::STANDARD.encode(bytes)})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/artifacts", get(list))
        .route("/artifacts/{id}", get(show).post(change).delete(delete))
        .route("/artifacts/{id}/restore", post(restore))
        .route("/artifacts/{id}/pin", post(pin))
        .route("/artifacts/{id}/export", get(export))
}

// ---------- a paired phone ----------

/// The phone is told how far each of the latest ones is ticked off. Counting reads the content.
const COUNTED: usize = 60;

async fn list_for_phone(State(st): super::S) -> super::ApiResult {
    let mut all = vec![];
    for (i, a) in st.app.store.artifacts()?.iter().enumerate() {
        let mut v = describe(&st, a);
        if i < COUNTED || a.pinned {
            let content = st.app.store.artifact_content(a.id, None)?.map(|(_, content)| content).unwrap_or_default();
            v["ticks"] = json!(arts::ticks(&a.kind, &content).map(|(done, of)| json!({"done": done, "of": of})));
        }
        all.push(v);
    }
    Ok(Json(json!({"artifacts": all})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PhoneChange {
    base: i64,
    content: String,
}

async fn change_from_phone(State(st): super::S, Path(id): Path<i64>, Json(b): Json<PhoneChange>) -> super::ApiResult {
    let version = arts::phone_edit(&st.app.store, id, b.base, &b.content).map_err(refused)?.ok_or_else(missing)?;
    tell(&st, id);
    Ok(Json(json!({"version": version})))
}

/// What a paired phone may do with artifacts. Delete, restore and export stay at the Mac.
pub(super) fn phone_routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/artifacts", get(list_for_phone))
        .route("/artifacts/{id}", get(show).post(change_from_phone).layer(axum::extract::DefaultBodyLimit::max(2 * arts::MAX_CONTENT_BYTES)))
        .route("/artifacts/{id}/pin", post(pin))
}
