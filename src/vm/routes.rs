//! Owner routes for VM lifecycle. Another device cannot call them.
//! Exec and GUI for the agent go through the tool gate, then the same bridge.

use super::bridge::{self, VmBridge};
use super::policy::{ephemeral_dir, golden_disk, image_dir, machine_dir, VmResources};
use super::runtime::{VmFail, VmRequest, VmResponse, VmStatus};
use crate::server::{ApiError, ServerState};
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::sse::{Event as SseEvent, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{json, Value};
use std::convert::Infallible;
use std::sync::Arc;
use std::time::Duration;

type S = State<Arc<ServerState>>;
type R = std::result::Result<Json<Value>, ApiError>;

pub fn api() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/vm", get(list))
        .route("/vm/events", get(events))
        .route("/vm/host", post(host_hello))
        .route("/vm/pending", get(pending))
        // A screenshot comes with the result.
        .route("/vm/result", post(result).layer(axum::extract::DefaultBodyLimit::max(crate::senses::MAX_BODY_BYTES)))
        .route("/vm/chunk", post(chunk))
        .route("/vm/report", post(report))
        .route("/vm/create", post(create))
        .route("/vm/ephemeral", post(spawn_ephemeral))
        .route("/vm/ephemeral/{task_id}", delete(teardown_ephemeral))
        .route("/vm/{id}/boot", post(boot))
        .route("/vm/{id}/pause", post(pause))
        .route("/vm/{id}/resume", post(resume))
        .route("/vm/{id}/stop", post(stop))
        .route("/vm/{id}/reset", post(reset))
        .route("/vm/{id}/configure", post(configure))
        .route("/vm/{id}/shares", post(shares))
        .route("/vm/{id}/golden", post(save_golden))
}

fn bridge_of(st: &ServerState) -> Result<Arc<VmBridge>, ApiError> {
    bridge::for_home(&st.app.cfg().home).ok_or_else(|| {
        ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "the VM bridge is not attached".to_string(),
        )
    })
}

fn fail(err: VmFail) -> ApiError {
    let status = match &err {
        VmFail::Unavailable(_) => StatusCode::SERVICE_UNAVAILABLE,
        VmFail::Rejected(_) => StatusCode::BAD_REQUEST,
    };
    ApiError::new(status, err.to_string())
}

fn audit(st: &ServerState, op: &str, detail: &str, err: &VmFail) {
    let decision = match err {
        VmFail::Unavailable(_) => "unavailable",
        VmFail::Rejected(_) => "denied",
    };
    st.app.store.audit(
        "vm",
        &format!("vm_{op}"),
        detail,
        decision,
        &err.to_string(),
    );
}

async fn run(st: &ServerState, request: VmRequest) -> R {
    let bridge = bridge_of(st)?;
    let op = request.op.clone();
    let detail = if request.task_id.is_empty() {
        request.vm_id.clone()
    } else {
        request.task_id.clone()
    };
    match bridge.dispatch(request).await {
        Ok(response) if !response.ok => {
            let why = if response.error.is_empty() { "the Linux VM refused the request".to_string() } else { response.error };
            st.app.store.audit("vm", &format!("vm_{op}"), &detail, "failed", &why);
            Err(ApiError::new(StatusCode::BAD_GATEWAY, why))
        }
        Ok(response) => {
            st.app.store.audit(
                "vm",
                &format!("vm_{op}"),
                &detail,
                "owner",
                &response
                    .status
                    .as_ref()
                    .map(|status| status.power.clone())
                    .unwrap_or_else(|| "ok".into()),
            );
            Ok(Json(
                serde_json::to_value(response).unwrap_or_else(|_| json!({"ok": true})),
            ))
        }
        Err(err) => {
            audit(st, &op, &detail, &err);
            Err(fail(err))
        }
    }
}

async fn list(State(st): S) -> R {
    let bridge = bridge_of(&st)?;
    let machines = if bridge.host_live() {
        bridge
            .dispatch(VmRequest::named("list", "linux"))
            .await
            .ok()
            .filter(|response| response.ok)
            .map(|response| response.statuses)
            .unwrap_or_else(|| bridge.snapshot())
    } else {
        bridge.snapshot()
    };
    let home = st.app.cfg().home.clone();
    Ok(Json(json!({
        "home": home.display().to_string(),
        "workspace": st.app.workspace.display().to_string(),
        "directory": home.join("vms/linux").display().to_string(),
        "ephemeral": home.join("vms/ephemeral").display().to_string(),
        "golden": golden_disk(&home).display().to_string(),
        "images": image_dir(&home).display().to_string(),
        "host": bridge.host_live(),
        "machines": machines,
    })))
}

async fn events(State(st): S) -> Response {
    let Ok(bridge) = bridge_of(&st) else {
        return ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "the VM bridge is not attached".to_string(),
        )
        .into_response();
    };
    let rx = bridge.subscribe();
    let stream = futures_util::stream::unfold(rx, |mut rx| async move {
        loop {
            match rx.recv().await {
                Ok(data) => {
                    return Some((
                        Ok::<SseEvent, Infallible>(SseEvent::default().event("vm").data(data)),
                        rx,
                    ))
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => return None,
            }
        }
    });
    Sse::new(stream)
        .keep_alive(KeepAlive::new().interval(Duration::from_secs(15)))
        .into_response()
}

async fn host_hello(State(st): S) -> R {
    bridge_of(&st)?.hello();
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
struct PendingQuery {
    /// Seconds to wait for a request when there is none yet.
    #[serde(default)]
    wait: u64,
}

async fn pending(State(st): S, Query(q): Query<PendingQuery>) -> R {
    let bridge = bridge_of(&st)?;
    Ok(Json(json!({"pending": bridge.next_within(std::time::Duration::from_secs(q.wait.min(25))).await})))
}

async fn result(State(st): S, Json(response): Json<VmResponse>) -> R {
    bridge_of(&st)?.complete(response);
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
struct ChunkBody {
    id: String,
    stream: String,
    #[serde(default)]
    data: String,
}

async fn chunk(State(st): S, Json(body): Json<ChunkBody>) -> R {
    bridge_of(&st)?.note_chunk(&body.id, &body.stream, &body.data);
    Ok(Json(json!({"ok": true})))
}

async fn report(State(st): S, Json(status): Json<VmStatus>) -> R {
    let bridge = bridge_of(&st)?;
    match bridge.remember_report(status) {
        Ok(()) => {
            st.app.store.audit("vm", "vm_report", "", "owner", "status");
            Ok(Json(json!({"ok": true})))
        }
        Err(err) => {
            audit(&st, "report", "", &err);
            Err(fail(err))
        }
    }
}

#[derive(Deserialize)]
struct CreateBody {
    #[serde(default = "default_id")]
    vm_id: String,
    #[serde(default = "default_kind")]
    kind: String,
    #[serde(default)]
    resources: Option<VmResources>,
    #[serde(default)]
    image: String,
    #[serde(default)]
    shares: Vec<super::policy::ShareGrant>,
}

fn default_id() -> String {
    "linux".into()
}
fn default_kind() -> String {
    "linux".into()
}

async fn create(State(st): S, Json(body): Json<CreateBody>) -> R {
    let mut request = VmRequest::named("create", &body.vm_id);
    request.kind = body.kind;
    request.resources = body.resources.unwrap_or_default();
    request.image = body.image;
    request.shares = body.shares;
    request.home = st.app.cfg().home.display().to_string();
    request.workspace = st.app.workspace.display().to_string();
    run(&st, request).await
}

async fn power(st: Arc<ServerState>, id: String, op: &str) -> R {
    let mut request = VmRequest::named(op, &id);
    request.home = st.app.cfg().home.display().to_string();
    request.workspace = st.app.workspace.display().to_string();
    run(&st, request).await
}

async fn boot(State(st): S, Path(id): Path<String>) -> R {
    power(st, id, "boot").await
}
async fn pause(State(st): S, Path(id): Path<String>) -> R {
    power(st, id, "pause").await
}
async fn resume(State(st): S, Path(id): Path<String>) -> R {
    power(st, id, "resume").await
}
async fn stop(State(st): S, Path(id): Path<String>) -> R {
    power(st, id, "stop").await
}
async fn reset(State(st): S, Path(id): Path<String>) -> R {
    power(st, id, "reset").await
}

#[derive(Deserialize)]
struct ConfigureBody {
    resources: VmResources,
}

async fn configure(State(st): S, Path(id): Path<String>, Json(body): Json<ConfigureBody>) -> R {
    let mut request = VmRequest::named("configure", &id);
    request.resources = body.resources;
    request.workspace = st.app.workspace.display().to_string();
    run(&st, request).await
}

#[derive(Deserialize)]
struct SharesBody {
    shares: Vec<super::policy::ShareGrant>,
}

async fn shares(State(st): S, Path(id): Path<String>, Json(body): Json<SharesBody>) -> R {
    let mut request = VmRequest::named("shares", &id);
    request.shares = body.shares;
    request.workspace = st.app.workspace.display().to_string();
    run(&st, request).await
}

async fn save_golden(State(st): S, Path(id): Path<String>) -> R {
    let home = st.app.cfg().home.clone();
    let _ = machine_dir(&home, &id)
        .map_err(|err| ApiError::new(StatusCode::BAD_REQUEST, err.to_string()))?;
    power(st, id, "golden").await
}

#[derive(Deserialize)]
struct EphemeralBody {
    task_id: String,
    #[serde(default)]
    resources: Option<VmResources>,
}

async fn spawn_ephemeral(State(st): S, Json(body): Json<EphemeralBody>) -> R {
    let mut request = VmRequest::named("spawn_ephemeral", "linux");
    request.task_id = body.task_id;
    request.resources = body
        .resources
        .unwrap_or_else(VmResources::ephemeral_default);
    request.home = st.app.cfg().home.display().to_string();
    request.workspace = st.app.workspace.display().to_string();
    let _ = ephemeral_dir(&st.app.cfg().home, &request.task_id)
        .map_err(|err| ApiError::new(StatusCode::BAD_REQUEST, err.to_string()))?;
    run(&st, request).await
}

async fn teardown_ephemeral(State(st): S, Path(task_id): Path<String>) -> R {
    let _ = ephemeral_dir(&st.app.cfg().home, &task_id)
        .map_err(|err| ApiError::new(StatusCode::BAD_REQUEST, err.to_string()))?;
    let mut request = VmRequest::named("teardown_ephemeral", "linux");
    request.task_id = task_id;
    request.home = st.app.cfg().home.display().to_string();
    run(&st, request).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::App;
    use crate::config::Config;
    use crate::llm::ScriptedLlm;
    use crate::store::Store;
    use crate::vm::runtime::MockRuntime;

    #[tokio::test(flavor = "multi_thread")]
    async fn lifecycle_routes_fail_closed_and_refuse_secret_shares() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config {
            home: dir.path().join("home"),
            ..Config::default()
        };
        cfg.agent.auto_memory = false;
        cfg.ensure_home().unwrap();
        let workspace = dir.path().join("ws");
        std::fs::create_dir_all(&workspace).unwrap();
        let app = Arc::new(
            App::assemble(
                cfg,
                workspace.clone(),
                Store::in_memory().unwrap(),
                Arc::new(ScriptedLlm::new(vec![])),
            )
            .await
            .unwrap(),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let router = crate::server::router(app.clone(), "vm-token".into());
        tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        let client = reqwest::Client::new();
        let post = |path: String, body: Value| {
            let client = client.clone();
            async move {
                client
                    .post(format!("http://{addr}{path}"))
                    .header("x-heron-token", "vm-token")
                    .json(&body)
                    .send()
                    .await
                    .unwrap()
            }
        };
        let boot = post("/api/vm/linux/boot".into(), json!({})).await;
        assert_eq!(boot.status(), StatusCode::SERVICE_UNAVAILABLE);

        let bridge = bridge::for_home(&app.cfg().home).unwrap();
        let mock = Arc::new(MockRuntime::new(app.cfg().home.clone()));
        bridge.install_mock(mock.clone());
        let created = post(
            "/api/vm/create".into(),
            json!({"vm_id": "linux", "kind": "linux"}),
        )
        .await;
        assert_eq!(
            created.status(),
            StatusCode::OK,
            "{}",
            created.text().await.unwrap_or_default()
        );

        let workspace = app.workspace.clone();
        std::fs::create_dir_all(workspace.join(".ssh")).unwrap();
        let share = post("/api/vm/linux/shares".into(), json!({"shares": [{"host_path": workspace.join(".ssh").display().to_string(), "read_only": true}]})).await;
        assert_eq!(share.status(), StatusCode::BAD_REQUEST);
        assert!(app
            .store
            .audit_log(10)
            .unwrap()
            .iter()
            .any(|row| row.tool == "vm_shares" && row.decision == "denied"));

        let macos = post(
            "/api/vm/create".into(),
            json!({"vm_id": "desk", "kind": "macos_desktop"}),
        )
        .await;
        assert_eq!(
            macos.status(),
            StatusCode::OK,
            "{}",
            macos.text().await.unwrap_or_default()
        );

        let spawned = post("/api/vm/ephemeral".into(), json!({"task_id": "task1"})).await;
        assert_eq!(
            spawned.status(),
            StatusCode::BAD_REQUEST,
            "no golden image yet"
        );
        let golden = post("/api/vm/linux/golden".into(), json!({})).await;
        assert_eq!(
            golden.status(),
            StatusCode::OK,
            "{}",
            golden.text().await.unwrap_or_default()
        );
        let spawned = post("/api/vm/ephemeral".into(), json!({"task_id": "task1"})).await;
        assert_eq!(
            spawned.status(),
            StatusCode::OK,
            "{}",
            spawned.text().await.unwrap_or_default()
        );
        let teardown = || {
            client
                .delete(format!("http://{addr}/api/vm/ephemeral/task1"))
                .header("x-heron-token", "vm-token")
                .send()
        };
        let known = || bridge.snapshot().iter().any(|m| m.task_id == "task1");
        bridge.install_mock(Arc::new(NoDisk));
        for answer in [post("/api/vm/linux/boot".into(), json!({})).await, teardown().await.unwrap()] {
            assert_eq!(answer.status(), StatusCode::BAD_GATEWAY);
            assert!(answer.text().await.unwrap().contains("the disk is missing"));
        }
        let rows = app.store.audit_log(2).unwrap();
        assert!(rows.iter().all(|r| r.decision == "failed" && r.result == "the disk is missing"));
        assert!(["vm_boot", "vm_teardown_ephemeral"].iter().all(|op| rows.iter().any(|r| r.tool == *op)));
        assert!(known(), "a machine that is still there stays on the list");
        bridge.install_mock(mock);
        assert_eq!(teardown().await.unwrap().status(), StatusCode::OK);
        assert!(!known());
    }

    /// A host that answers, but could not do it.
    struct NoDisk;

    #[async_trait::async_trait]
    impl crate::vm::runtime::VmRuntime for NoDisk {
        async fn handle(&self, request: VmRequest) -> Result<VmResponse, VmFail> {
            Ok(VmResponse { id: request.id, error: "the disk is missing".into(), ..VmResponse::default() })
        }
    }
}
