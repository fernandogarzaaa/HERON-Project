//! Conversations that work in their own copy of a project: start one, see what each is doing and what
//! it changed, then save, bring in, publish or throw away. This computer only, like every route the
//! phone package is not given.

use super::*;
use crate::project_copy::{self as pc, ProjectCopy, Refused};

/// A refusal the client can act on keeps its own code next to the words.
fn refused(e: anyhow::Error) -> Response {
    let message = format!("{e:#}");
    let (status, code, files) = match e.downcast_ref::<Refused>() {
        Some(Refused::Changed) => (StatusCode::CONFLICT, "changed", vec![]),
        Some(Refused::Conflicts(files)) => (StatusCode::CONFLICT, "conflicts", files.clone()),
        Some(Refused::HasWork(_)) => (StatusCode::CONFLICT, "has_work", vec![]),
        _ => (StatusCode::BAD_REQUEST, "refused", vec![]),
    };
    (status, Json(json!({"error": code, "message": message, "files": files}))).into_response()
}

/// git can take seconds on a large project, so it never runs on the server's own threads.
pub(super) async fn git(st: Arc<ServerState>, work: impl FnOnce(&ServerState) -> Result<Value> + Send + 'static) -> Response {
    match tokio::task::spawn_blocking(move || work(&st)).await {
        Ok(Ok(done)) => Json(done).into_response(),
        Ok(Err(e)) => refused(e),
        Err(_) => refused(anyhow::anyhow!("Heron hit an internal error.")),
    }
}

/// Everyone working in this copy: its own conversation and those attached to it.
fn everyone(st: &ServerState, id: &str) -> Vec<String> {
    let mut all = pc::attached(&st.app.store, id).unwrap_or_default();
    all.push(id.to_string());
    all
}

/// Whether any of them is replying, however its run was started (a team starts its own).
pub(super) fn busy(st: &ServerState, id: &str) -> bool {
    let all = everyone(st, id);
    let running = st.running.lock().unwrap_or_else(|e| e.into_inner());
    all.iter().any(|s| running.contains_key(s) || st.app.runs.contains(s))
}

fn is_waiting(st: &ServerState, id: &str) -> bool {
    let all = everyone(st, id);
    st.approvals.lock().unwrap_or_else(|e| e.into_inner()).values().any(|p| all.contains(&p.session_id)) || st.app.store.pending_approvals().unwrap_or_default().iter().any(|p| all.contains(&p.session_id))
}

fn describe(st: &ServerState, c: &ProjectCopy) -> Value {
    // What needs the owner comes before what is merely going on.
    let doing = if is_waiting(st, &c.session_id) {
        "waiting"
    } else if busy(st, &c.session_id) {
        "working"
    } else {
        "idle"
    };
    let pull = crate::pull_request::of(&st.app.store, &c.session_id).ok().flatten();
    // The conversation that split this work off, if it is a piece of a larger job.
    let part_of = crate::pieces::of(&st.app.store, &c.session_id).ok().flatten().filter(|p| st.app.store.session_exists(&p.parent));
    json!({
        "part_of": part_of.map(|p| st.app.store.session_title(&p.parent)),
        "pull_request": pull.as_ref().map(super::look_after::describe),
        "session_id": c.session_id, "title": st.app.store.session_title(&c.session_id), "project": c.project, "path": c.path,
        "branch": c.branch, "from_branch": c.from_branch, "conflicts": c.conflicts, "created_at": c.created_at, "doing": doing,
    })
}

async fn list(State(st): super::S) -> super::ApiResult {
    let copies: Vec<Value> = pc::all(&st.app.store)?.iter().filter(|c| c.state == pc::State::Open).map(|c| describe(&st, c)).collect();
    Ok(Json(json!({"copies": copies})))
}

#[derive(Deserialize)]
struct Start {
    /// A folder in the git project. Heron's own working folder when left out.
    folder: Option<String>,
    #[serde(default)]
    name: String,
    /// The branch to start from. The project's last commit when left out.
    branch: Option<String>,
}

fn folder_or_ours(app: &crate::app::App, folder: Option<&str>) -> std::path::PathBuf {
    folder.map(str::trim).filter(|f| !f.is_empty()).map(crate::permissions::expand_tilde).unwrap_or_else(|| app.workspace.clone())
}

/// The branches of the project at `?folder=`, the one it is on first.
async fn branches(State(st): super::S, Query(q): Query<HashMap<String, String>>) -> Response {
    git(st, move |st| Ok(json!({"branches": pc::branches(&st.app.cfg(), &folder_or_ours(&st.app, q.get("folder").map(String::as_str)))?}))).await
}

/// A new conversation with its own copy.
async fn start(State(st): super::S, Json(b): Json<Start>) -> Response {
    git(st, move |st| {
        let app = &st.app;
        let folder = folder_or_ours(app, b.folder.as_deref());
        let branch = b.branch.as_deref().map(str::trim).filter(|b| !b.is_empty());
        let name = crate::util::preview(b.name.trim(), 60);
        let id = app.store.create_session(&name, "user")?;
        let (copy, uncommitted) = pc::create_from(&app.store, &app.cfg(), &id, &folder, &name, branch).inspect_err(|_| {
            let _ = app.store.delete_session(&id);
        })?;
        let mut v = describe(st, &copy);
        v["uncommitted"] = json!(uncommitted);
        Ok(v)
    })
    .await
}

async fn evidence(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Response {
    if let Err(error) = super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers) {
        return error.into_response();
    }
    git(st, move |st| crate::pull_request::evidence::for_session(&st.app.store, &id)).await
}

/// The changes, with each file's own lines of the patch.
async fn changes(State(st): super::S, Path(id): Path<String>) -> Response {
    git(st, move |st| {
        let seen = pc::changes(&st.app.store, &id)?;
        let files: Vec<Value> = seen
            .files
            .iter()
            .zip(seen.lines_by_file())
            .map(|(f, (lines, truncated))| json!({"path": f.path, "status": f.status, "added": f.added, "removed": f.removed, "lines": lines, "truncated": truncated}))
            .collect();
        Ok(json!({"tree": seen.tree, "files": files, "unsaved": seen.unsaved, "behind": seen.behind, "skipped": seen.skipped}))
    })
    .await
}

#[derive(Deserialize)]
struct Seen {
    /// `tree` from the changes the owner looked at.
    tree: String,
    #[serde(default)]
    message: String,
    #[serde(default)]
    body: String,
}

async fn save(State(st): super::S, Path(id): Path<String>, Json(b): Json<Seen>) -> Response {
    git(st, move |st| Ok(json!({"commit": pc::commit(&st.app.store, &id, &b.tree, &b.message)?}))).await
}

async fn bring_in(State(st): super::S, Path(id): Path<String>, Json(b): Json<Seen>) -> Response {
    git(st, move |st| Ok(json!({"branch": pc::merge(&st.app.store, &id, &b.tree, &b.message)?}))).await
}

async fn publish(State(st): super::S, Path(id): Path<String>, Json(b): Json<Seen>) -> Response {
    git(st, move |st| Ok(json!(pc::publish(&st.app.store, &id, &b.tree, &b.message, &b.body)?))).await
}

/// Files must not change under a reply that is still working in them.
fn still_replying(st: &ServerState, id: &str) -> Option<Response> {
    busy(st, id).then(super::chat::session_busy)
}

async fn update(State(st): super::S, Path(id): Path<String>) -> Response {
    if let Some(r) = still_replying(&st, &id) {
        return r;
    }
    git(st, move |st| Ok(json!({"conflicts": pc::update(&st.app.store, &id)?}))).await
}

#[derive(Deserialize)]
struct Discard {
    #[serde(default)]
    sure: bool,
}

async fn discard(State(st): super::S, Path(id): Path<String>, Query(q): Query<Discard>) -> Response {
    if let Some(r) = still_replying(&st, &id) {
        return r;
    }
    crate::tools::dev_server::stop_session(&id).await; // its files are about to go
    git(st, move |st| Ok(json!({"kept": pc::discard(&st.app.store, &id, q.sure)?}))).await
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/copies", get(list).post(start))
        .route("/copies/branches", get(branches))
        .route("/copies/{id}", get(changes).delete(discard))
        .route("/copies/{id}/evidence", get(evidence))
        .route("/copies/{id}/save", post(save))
        .route("/copies/{id}/update", post(update))
        .route("/copies/{id}/bring-in", post(bring_in))
        .route("/copies/{id}/publish", post(publish))
        .route("/copies/{id}/look-after", post(super::look_after::set))
        .route("/copies/{id}/look-now", post(super::look_after::look_now))
}

#[cfg(test)]
mod evidence_tests {
    use super::*;

    #[tokio::test]
    async fn pull_evidence_requires_the_native_local_owner() {
        use crate::llm::ScriptedLlm;
        use crate::store::Store;
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        cfg.ensure_home().unwrap();
        cfg.enroll_test_vault();
        let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap();
        let st = ServerState::new(Arc::new(app), "test".into(), false, crate::oauth::ProviderHttp::Live);
        let peer = |ip: [u8; 4]| Some(axum::Extension(ConnectInfo(std::net::SocketAddr::from((ip, 1234)))));
        let mut browser = HeaderMap::new();
        browser.insert(header::ORIGIN, "http://localhost".parse().unwrap());
        let request = |peer, headers| evidence(State(st.clone()), peer, headers, Path("missing".into()));
        assert_eq!(request(peer([192, 0, 2, 10]), HeaderMap::new()).await.status(), StatusCode::FORBIDDEN);
        assert_eq!(request(peer([127, 0, 0, 1]), browser).await.status(), StatusCode::FORBIDDEN);
        assert_eq!(request(peer([127, 0, 0, 1]), HeaderMap::new()).await.status(), StatusCode::BAD_REQUEST);
    }
}
