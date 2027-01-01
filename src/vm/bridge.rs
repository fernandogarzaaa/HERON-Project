//! One bridge per Heron home. The Mac app connects as the host and performs the
//! ops. Until it does, every op fails closed. Tests can install a mock runtime.

use super::gui::GuiAction;
use super::policy::{check_share, validate_task_id, validate_vm_id, ShareContext};
use super::runtime::{VmFail, VmRequest, VmResponse, VmRuntime, VmStatus};
use crate::events::EventBus;
use serde_json::json;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use tokio::sync::{broadcast, oneshot, Notify};

struct Waiter {
    request: VmRequest,
    tx: oneshot::Sender<VmResponse>,
    /// Set when the host has taken the request: when its time is up.
    until: Option<Instant>,
}

struct Inner {
    pending: Vec<Waiter>,
    statuses: Vec<VmStatus>,
    last_hello: Option<Instant>,
    /// Hosts that wait for a request right now.
    waiting: usize,
    mock: Option<Arc<dyn VmRuntime>>,
}

pub struct VmBridge {
    home: PathBuf,
    workspace: PathBuf,
    user_home: Option<PathBuf>,
    events: EventBus,
    live: broadcast::Sender<String>,
    /// Wakes a waiting host when a request comes in.
    asked: Notify,
    inner: Mutex<Inner>,
}

fn bridges() -> &'static Mutex<HashMap<PathBuf, Arc<VmBridge>>> {
    static BRIDGES: OnceLock<Mutex<HashMap<PathBuf, Arc<VmBridge>>>> = OnceLock::new();
    BRIDGES.get_or_init(|| Mutex::new(HashMap::new()))
}

fn key_of(home: &Path) -> PathBuf {
    dunce::canonicalize(home).unwrap_or_else(|_| home.to_path_buf())
}

pub fn attach(home: &Path, workspace: &Path, events: EventBus) -> Arc<VmBridge> {
    let key = key_of(home);
    let mut map = bridges().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(existing) = map.get(&key) {
        return existing.clone();
    }
    let bridge = Arc::new(VmBridge::new(
        key.clone(),
        workspace.to_path_buf(),
        dirs::home_dir(),
        events,
    ));
    map.insert(key, bridge.clone());
    bridge
}

pub fn for_home(home: &Path) -> Option<Arc<VmBridge>> {
    bridges()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(&key_of(home))
        .cloned()
}

/// Counts a host as there while it waits, also when its connection breaks off, and for a moment after.
struct WaitingHost<'a>(&'a VmBridge);

impl<'a> WaitingHost<'a> {
    fn new(bridge: &'a VmBridge) -> Self {
        bridge.inner.lock().unwrap_or_else(|e| e.into_inner()).waiting += 1;
        Self(bridge)
    }
}

impl Drop for WaitingHost<'_> {
    fn drop(&mut self) {
        let mut inner = self.0.inner.lock().unwrap_or_else(|e| e.into_inner());
        inner.waiting -= 1;
        inner.last_hello = Some(Instant::now());
    }
}

/// The app adds a few seconds of its own to a command's time, and its answer has to arrive.
const GRACE_SECS: u64 = if cfg!(test) { 1 } else { 10 };

/// How long the host may take over a request.
fn allowed(request: &VmRequest) -> Duration {
    Duration::from_secs(request.timeout_secs.clamp(1, 1800) + GRACE_SECS)
}

impl VmBridge {
    fn new(
        home: PathBuf,
        workspace: PathBuf,
        user_home: Option<PathBuf>,
        events: EventBus,
    ) -> Self {
        let (live, _) = broadcast::channel(32);
        Self {
            home,
            workspace,
            user_home,
            events,
            live,
            asked: Notify::new(),
            inner: Mutex::new(Inner {
                pending: Vec::new(),
                statuses: Vec::new(),
                last_hello: None,
                waiting: 0,
                mock: None,
            }),
        }
    }

    pub fn install_mock(&self, runtime: Arc<dyn VmRuntime>) {
        self.inner.lock().unwrap_or_else(|e| e.into_inner()).mock = Some(runtime);
    }

    pub fn hello(&self) {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .last_hello = Some(Instant::now());
    }

    pub fn host_live(&self) -> bool {
        let inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let near = inner.waiting > 0 || inner.last_hello.is_some_and(|at| at.elapsed() < Duration::from_secs(3));
        drop(inner);
        near || self.busy()
    }

    /// The next request for the host, waiting up to `wait` for one to come in.
    pub async fn next_within(&self, wait: Duration) -> Vec<VmRequest> {
        let _host = WaitingHost::new(self);
        let until = tokio::time::Instant::now() + wait;
        loop {
            let asked = self.asked.notified();
            let next = self.pending();
            if !next.is_empty() || tokio::time::timeout_at(until, asked).await.is_err() {
                return next;
            }
        }
    }

    /// Whether the host is at work on a request. It does one at a time and asks for the next when that is done.
    fn busy(&self) -> bool {
        let now = Instant::now();
        self.inner.lock().unwrap_or_else(|e| e.into_inner()).pending.iter().any(|w| w.until.is_some_and(|until| now < until))
    }

    pub fn subscribe(&self) -> broadcast::Receiver<String> {
        self.live.subscribe()
    }

    pub fn snapshot(&self) -> Vec<VmStatus> {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .statuses
            .clone()
    }

    pub fn home(&self) -> &Path {
        &self.home
    }

    pub fn workspace(&self) -> &Path {
        &self.workspace
    }

    fn share_context(&self) -> ShareContext<'_> {
        ShareContext {
            workspace: &self.workspace,
            heron_home: &self.home,
            user_home: self.user_home.as_deref(),
        }
    }

    pub fn publish(&self, data: &str) {
        let _ = self.live.send(data.to_string());
        let _ = serde_json::from_str::<serde_json::Value>(data)
            .map(|value| self.events.publish("vm", "", value));
    }

    pub async fn dispatch(&self, mut request: VmRequest) -> Result<VmResponse, VmFail> {
        if request.id.is_empty() {
            request.id = uuid::Uuid::new_v4().simple().to_string();
        }
        if request.home.is_empty() {
            request.home = self.home.display().to_string();
        }
        if request.workspace.is_empty() {
            request.workspace = self.workspace.display().to_string();
        }
        vet(&request, &self.share_context())?;
        let mock = self
            .inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .mock
            .clone();
        if let Some(mock) = mock {
            let response = mock.handle(request.clone()).await?;
            self.remember_response(&request, &response);
            return Ok(response);
        }
        if !self.host_live() {
            return Err(VmFail::Unavailable(
                "the VM host is not connected, so Heron will not run this on the host".into(),
            ));
        }
        let (tx, mut rx) = oneshot::channel();
        let id = request.id.clone();
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .pending
            .push(Waiter {
                request: request.clone(),
                tx,
                until: None,
            });
        self.asked.notify_one();
        self.publish(&json!({"type": "vm_request", "id": id, "op": request.op}).to_string());
        // The time counts from when the host takes the request, not while it is at another one.
        let mut taken_by = Instant::now() + allowed(&request);
        let response = loop {
            match tokio::time::timeout(Duration::from_millis(200), &mut rx).await {
                Ok(Ok(response)) => break Some(response),
                Ok(Err(_)) => break None,
                Err(_) => {}
            }
            let until = self.inner.lock().unwrap_or_else(|e| e.into_inner()).pending.iter().find(|w| w.request.id == id).and_then(|w| w.until);
            let now = Instant::now();
            if until.is_none() && self.busy() {
                taken_by = now + allowed(&request);
            }
            if now >= until.unwrap_or(taken_by) {
                break None;
            }
        };
        let Some(response) = response else {
            return Err(VmFail::Unavailable(
                "the VM host did not answer, so Heron will not run this on the host".into(),
            ));
        };
        self.remember_response(&request, &response);
        Ok(response)
    }

    /// The next request for the host. Only one, because it does them one after the other, and the ones
    /// behind it may be called off in the meantime. A request that nobody waits for any more is dropped,
    /// and one that a host has taken is not given out again: it may have been done.
    pub fn pending(&self) -> Vec<VmRequest> {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        inner.pending.retain(|waiter| !waiter.tx.is_closed());
        let next = inner.pending.iter_mut().find(|waiter| waiter.until.is_none());
        next.map(|waiter| {
            waiter.until = Some(Instant::now() + allowed(&waiter.request));
            waiter.request.clone()
        })
        .into_iter()
        .collect()
    }

    pub fn complete(&self, response: VmResponse) {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(index) = inner
            .pending
            .iter()
            .position(|waiter| waiter.request.id == response.id)
        {
            let waiter = inner.pending.remove(index);
            let _ = waiter.tx.send(response);
        }
    }

    pub fn note_chunk(&self, id: &str, stream: &str, data: &str) {
        let data: String = data.chars().take(4096).collect();
        self.publish(
            &json!({"type": "vm_exec_chunk", "id": id, "stream": stream, "data": data}).to_string(),
        );
    }

    pub fn remember_report(&self, status: VmStatus) -> Result<(), VmFail> {
        let ctx = self.share_context();
        for share in &status.shares {
            check_share(std::path::Path::new(&share.host_path), &ctx)
                .map_err(|err| VmFail::Rejected(err.to_string()))?;
        }
        self.hello();
        self.remember(status.clone());
        self.publish(&json!({"type": "vm_status", "status": status}).to_string());
        Ok(())
    }

    fn remember_response(&self, request: &VmRequest, response: &VmResponse) {
        if response.ok && request.op == "teardown_ephemeral" {
            self.inner
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .statuses
                .retain(|status| status.task_id != request.task_id);
        }
        if let Some(status) = &response.status {
            self.remember(status.clone());
        }
        for status in &response.statuses {
            self.remember(status.clone());
        }
        if response.ok {
            self.publish(
                &json!({"type": "vm_status", "op": request.op, "id": request.id}).to_string(),
            );
        }
    }

    fn remember(&self, status: VmStatus) {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(found) = inner.statuses.iter_mut().find(|item| item.id == status.id) {
            *found = status;
        } else {
            inner.statuses.push(status);
        }
    }
}

pub fn vet(request: &VmRequest, ctx: &ShareContext<'_>) -> Result<(), VmFail> {
    if request.kind != "linux" && request.kind != "macos_desktop" {
        return Err(VmFail::Rejected("unknown vm kind".into()));
    }
    super::policy::guard_vm_isolation(
        &request.kind,
        &request.op,
        request.tainted,
        request.shares.len(),
        request.gui.as_ref().map(|action| action.action.as_str()),
    )
    .map_err(|err| VmFail::Rejected(err.to_string()))?;
    if matches!(
        request.op.as_str(),
        "spawn_ephemeral" | "teardown_ephemeral"
    ) || !request.task_id.is_empty()
    {
        validate_task_id(&request.task_id).map_err(|err| VmFail::Rejected(err.to_string()))?;
    }
    if request.task_id.is_empty()
        && matches!(
            request.op.as_str(),
            "create"
                | "boot"
                | "pause"
                | "resume"
                | "stop"
                | "reset"
                | "configure"
                | "shares"
                | "golden"
                | "exec"
                | "gui"
        )
    {
        validate_vm_id(&request.vm_id).map_err(|err| VmFail::Rejected(err.to_string()))?;
    }
    if matches!(
        request.op.as_str(),
        "create" | "configure" | "spawn_ephemeral"
    ) {
        request
            .resources
            .validate()
            .map_err(|err| VmFail::Rejected(err.to_string()))?;
    }
    if request.shares.len() > 8 {
        return Err(VmFail::Rejected("at most 8 shared folders".into()));
    }
    if matches!(request.op.as_str(), "create" | "shares") {
        for share in &request.shares {
            check_share(std::path::Path::new(&share.host_path), ctx)
                .map_err(|err| VmFail::Rejected(err.to_string()))?;
        }
    }
    if request.op == "gui" {
        let action: &GuiAction = request
            .gui
            .as_ref()
            .ok_or_else(|| VmFail::Rejected("missing gui action".into()))?;
        action
            .validate()
            .map_err(|err| VmFail::Rejected(err.to_string()))?;
    }
    if request.op == "exec" && request.command.trim().is_empty() {
        return Err(VmFail::Rejected("missing command".into()));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vm::runtime::MockRuntime;
    use std::sync::Arc;

    #[tokio::test]
    async fn a_request_waits_while_the_host_is_at_another_one() {
        let dir = tempfile::tempdir().unwrap();
        let (home, workspace) = (dir.path().join("home"), dir.path().join("ws"));
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let bridge = attach(&home, &workspace, EventBus::new());
        let ask = |command: &str| {
            let (bridge, command) = (bridge.clone(), command.to_string());
            tokio::spawn(async move {
                let mut request = VmRequest::named("exec", "linux");
                (request.command, request.timeout_secs) = (command, 1);
                bridge.dispatch(request).await
            })
        };
        let answer = |request: &VmRequest| bridge.complete(serde_json::from_value(json!({"id": request.id, "ok": true, "stdout": request.command})).unwrap());
        let next = || async {
            for _ in 0..100 {
                if let Some(request) = bridge.pending().pop() {
                    return request;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
            panic!("nothing to do")
        };
        bridge.hello();
        let first = ask("build");
        let taken = next().await;
        // The host has been at it for so long that it has not been heard from.
        bridge.inner.lock().unwrap().last_hello = None;
        bridge.inner.lock().unwrap().pending[0].until = Some(Instant::now() + Duration::from_secs(60));
        assert!(bridge.host_live());
        let (second, called_off) = (ask("ls"), ask("rm notes"));
        tokio::time::sleep(Duration::from_millis(3_500)).await;
        assert!(!second.is_finished(), "it has not used up its own time");
        called_off.abort();
        let _ = called_off.await;
        answer(&taken);
        assert_eq!(first.await.unwrap().unwrap().stdout, "build");
        let taken = next().await;
        assert_eq!(taken.command, "ls");
        answer(&taken);
        assert_eq!(second.await.unwrap().unwrap().stdout, "ls");
        assert!(bridge.pending().is_empty(), "what was called off is not run");
        bridge.inner.lock().unwrap().last_hello = None;
        assert!(!bridge.host_live());
    }

    #[tokio::test]
    async fn a_request_the_host_took_is_not_given_out_again() {
        let dir = tempfile::tempdir().unwrap();
        let (home, workspace) = (dir.path().join("home"), dir.path().join("ws"));
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let bridge = attach(&home, &workspace, EventBus::new());
        bridge.hello();
        let ask = |command: &str| {
            let (bridge, command) = (bridge.clone(), command.to_string());
            tokio::spawn(async move {
                let mut request = VmRequest::named("exec", "linux");
                (request.command, request.timeout_secs) = (command, 1);
                bridge.dispatch(request).await
            })
        };
        let first = ask("make release");
        assert_eq!(bridge.next_within(Duration::from_secs(5)).await[0].command, "make release");
        // Its result got lost, and the host asks for more.
        assert!(bridge.pending().is_empty());
        let second = ask("ls");
        let next = bridge.next_within(Duration::from_secs(5)).await.pop().unwrap();
        assert_eq!(next.command, "ls");
        bridge.complete(serde_json::from_value(json!({"id": next.id, "ok": true})).unwrap());
        assert!(second.await.unwrap().is_ok());
        let gone = tokio::time::timeout(Duration::from_secs(10), first).await.expect("asking again gives it no more time");
        assert!(gone.unwrap().unwrap_err().to_string().contains("did not answer"));
    }

    #[tokio::test]
    async fn a_waiting_host_is_there_and_gets_a_request_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let (home, workspace) = (dir.path().join("home"), dir.path().join("ws"));
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let bridge = attach(&home, &workspace, EventBus::new());
        assert!(bridge.next_within(Duration::ZERO).await.is_empty(), "without a wait the answer is what there is");
        let host = tokio::spawn({
            let bridge = bridge.clone();
            async move { bridge.next_within(Duration::from_secs(20)).await }
        });
        tokio::time::sleep(Duration::from_millis(50)).await;
        bridge.inner.lock().unwrap().last_hello = None;
        assert!(bridge.host_live());
        let asked = Instant::now();
        let answer = tokio::spawn({
            let bridge = bridge.clone();
            async move {
                let mut request = VmRequest::named("exec", "linux");
                request.command = "ls".into();
                bridge.dispatch(request).await
            }
        });
        let taken = host.await.unwrap().pop().unwrap();
        assert!(asked.elapsed() < Duration::from_secs(5), "it does not wait to the end");
        bridge.complete(serde_json::from_value(json!({"id": taken.id, "ok": true})).unwrap());
        assert!(answer.await.unwrap().is_ok());
        // A host whose connection broke off no longer counts.
        let host = tokio::spawn({
            let bridge = bridge.clone();
            async move { bridge.next_within(Duration::from_secs(20)).await }
        });
        tokio::time::sleep(Duration::from_millis(50)).await;
        host.abort();
        let _ = host.await;
        bridge.inner.lock().unwrap().last_hello = None;
        assert!(!bridge.host_live());
    }

    #[tokio::test]
    async fn a_missing_host_fails_closed_and_a_secret_share_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let workspace = dir.path().join("ws");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let bridge = attach(&home, &workspace, EventBus::new());
        let err = bridge
            .dispatch(VmRequest::named("boot", "linux"))
            .await
            .unwrap_err();
        assert!(
            err.to_string().contains("will not run this on the host"),
            "{err}"
        );

        let mock = Arc::new(MockRuntime::new(home.clone()));
        bridge.install_mock(mock);
        let mut create = VmRequest::named("create", "linux");
        create.workspace = workspace.display().to_string();
        assert!(bridge.dispatch(create).await.unwrap().ok);
        std::fs::create_dir_all(workspace.join(".ssh")).unwrap();
        let mut shares = VmRequest::named("shares", "linux");
        shares.shares.push(crate::vm::ShareGrant {
            host_path: workspace.join(".ssh").display().to_string(),
            read_only: true,
        });
        let refused = bridge.dispatch(shares).await.unwrap_err();
        assert!(
            refused.to_string().contains("secret")
                || refused.to_string().contains("cannot be shared")
                || refused.to_string().contains(".ssh"),
            "{refused}"
        );

        let mut macos = VmRequest::named("create", "desk");
        macos.kind = "macos_desktop".into();
        assert!(bridge.dispatch(macos).await.unwrap().ok);
        let mut boot = VmRequest::named("boot", "desk");
        boot.kind = "macos_desktop".into();
        assert_eq!(
            bridge.dispatch(boot).await.unwrap().status.unwrap().power,
            "running"
        );
        let mut click = VmRequest::named("gui", "desk");
        click.kind = "macos_desktop".into();
        click.gui = Some(GuiAction {
            action: "click".into(),
            x: 3,
            y: 4,
            ..GuiAction::default()
        });
        assert!(bridge.dispatch(click).await.unwrap().ok);
        let mut shell = VmRequest::named("exec", "desk");
        shell.kind = "macos_desktop".into();
        shell.command = "true".into();
        assert!(bridge
            .dispatch(shell)
            .await
            .unwrap_err()
            .to_string()
            .contains("no shell"));
        let mut tainted = VmRequest::named("shares", "desk");
        tainted.kind = "macos_desktop".into();
        tainted.tainted = true;
        tainted.shares.push(crate::vm::ShareGrant {
            host_path: workspace.display().to_string(),
            read_only: true,
        });
        assert!(bridge
            .dispatch(tainted)
            .await
            .unwrap_err()
            .to_string()
            .contains("tainted"));

        let mut spawn = VmRequest::named("spawn_ephemeral", "linux");
        spawn.task_id = "../x".into();
        assert!(bridge.dispatch(spawn).await.is_err());

        let mut gui = VmRequest::named("gui", "linux");
        gui.gui = Some(GuiAction {
            action: "launch_browser".into(),
            url: "javascript:alert(1)".into(),
            ..GuiAction::default()
        });
        assert!(bridge.dispatch(gui).await.is_err());
    }
}
