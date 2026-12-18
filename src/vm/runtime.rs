//! The runtime the bridge calls. Production waits for the Mac app.
//! Tests install [`MockRuntime`], which never starts a host process or a hypervisor.

use super::gui::GuiAction;
use super::policy::{ephemeral_dir, ShareGrant, VmResources};
use anyhow::Result;
use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct VmStatus {
    pub id: String,
    pub kind: String,
    pub power: String,
    pub resources: VmResources,
    pub shares: Vec<ShareGrant>,
    #[serde(default)]
    pub image: String,
    #[serde(default)]
    pub message: String,
    #[serde(default)]
    pub ephemeral: bool,
    #[serde(default)]
    pub task_id: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct VmRequest {
    #[serde(default)]
    pub id: String,
    pub op: String,
    #[serde(default = "default_vm")]
    pub vm_id: String,
    #[serde(default = "default_kind")]
    pub kind: String,
    #[serde(default)]
    pub task_id: String,
    #[serde(default)]
    pub resources: VmResources,
    #[serde(default)]
    pub image: String,
    #[serde(default)]
    pub shares: Vec<ShareGrant>,
    #[serde(default)]
    pub command: String,
    #[serde(default = "default_timeout")]
    pub timeout_secs: u64,
    #[serde(default)]
    pub gui: Option<GuiAction>,
    #[serde(default)]
    pub home: String,
    #[serde(default)]
    pub workspace: String,
}

fn default_vm() -> String {
    "linux".into()
}
fn default_kind() -> String {
    "linux".into()
}
fn default_timeout() -> u64 {
    30
}

impl Default for VmRequest {
    fn default() -> Self {
        Self {
            id: String::new(),
            op: String::new(),
            vm_id: default_vm(),
            kind: default_kind(),
            task_id: String::new(),
            resources: VmResources::default(),
            image: String::new(),
            shares: Vec::new(),
            command: String::new(),
            timeout_secs: default_timeout(),
            gui: None,
            home: String::new(),
            workspace: String::new(),
        }
    }
}

impl VmRequest {
    pub fn named(op: &str, vm_id: &str) -> Self {
        Self {
            op: op.into(),
            vm_id: vm_id.into(),
            ..Self::default()
        }
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct VmResponse {
    pub id: String,
    pub ok: bool,
    #[serde(default)]
    pub error: String,
    #[serde(default)]
    pub status: Option<VmStatus>,
    #[serde(default)]
    pub statuses: Vec<VmStatus>,
    #[serde(default)]
    pub stdout: String,
    #[serde(default)]
    pub stderr: String,
    #[serde(default)]
    pub exit_code: i32,
    #[serde(default)]
    pub png_base64: String,
}

#[derive(Debug)]
pub enum VmFail {
    Unavailable(String),
    Rejected(String),
}

impl std::fmt::Display for VmFail {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Unavailable(message) | Self::Rejected(message) => f.write_str(message),
        }
    }
}

#[async_trait]
pub trait VmRuntime: Send + Sync {
    async fn handle(&self, request: VmRequest) -> Result<VmResponse, VmFail>;
}

struct Machine {
    status: VmStatus,
}

struct Inner {
    machines: HashMap<String, Machine>,
    ephemeral: HashMap<String, Machine>,
    golden: bool,
    pub commands: Vec<String>,
    pub guis: Vec<String>,
    home: PathBuf,
}

pub struct MockRuntime {
    inner: Mutex<Inner>,
}

impl MockRuntime {
    pub fn new(home: PathBuf) -> Self {
        Self {
            inner: Mutex::new(Inner {
                machines: HashMap::new(),
                ephemeral: HashMap::new(),
                golden: false,
                commands: Vec::new(),
                guis: Vec::new(),
                home,
            }),
        }
    }

    pub fn commands(&self) -> Vec<String> {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .commands
            .clone()
    }
}

#[async_trait]
impl VmRuntime for MockRuntime {
    async fn handle(&self, request: VmRequest) -> Result<VmResponse, VmFail> {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if request.kind == "macos_desktop" {
            return Err(VmFail::Rejected(
                "macOS desktop VMs (VZMacOSVirtualMachine) are Phase 2 and are not built".into(),
            ));
        }
        let id = request.id.clone();
        let response =
            |ok, status: Option<VmStatus>, statuses: Vec<VmStatus>, error: String| VmResponse {
                id: id.clone(),
                ok,
                error,
                status,
                statuses,
                exit_code: 0,
                ..VmResponse::default()
            };
        match request.op.as_str() {
            "list" => {
                let mut statuses: Vec<_> =
                    inner.machines.values().map(|m| m.status.clone()).collect();
                statuses.extend(inner.ephemeral.values().map(|m| m.status.clone()));
                Ok(response(true, None, statuses, String::new()))
            }
            "create" => {
                let status = VmStatus {
                    id: request.vm_id.clone(),
                    kind: "linux".into(),
                    power: "stopped".into(),
                    resources: request.resources.clone(),
                    shares: request.shares.clone(),
                    image: request.image.clone(),
                    message: "created".into(),
                    ephemeral: false,
                    task_id: String::new(),
                };
                inner.machines.insert(
                    request.vm_id.clone(),
                    Machine {
                        status: status.clone(),
                    },
                );
                Ok(response(true, Some(status), Vec::new(), String::new()))
            }
            "boot" | "pause" | "resume" | "stop" | "reset" => {
                let machine = inner.machines.get_mut(&request.vm_id).ok_or_else(|| {
                    VmFail::Unavailable("no such VM, so Heron will not run this on the host".into())
                })?;
                let next = match (request.op.as_str(), machine.status.power.as_str()) {
                    ("boot", "stopped") | ("resume", "paused") | ("boot", "running") => "running",
                    ("pause", "running") => "paused",
                    ("stop", _) | ("reset", _) => "stopped",
                    _ => {
                        return Err(VmFail::Rejected(format!(
                            "cannot {} while {}",
                            request.op, machine.status.power
                        )))
                    }
                };
                machine.status.power = next.into();
                machine.status.message = next.into();
                Ok(response(
                    true,
                    Some(machine.status.clone()),
                    Vec::new(),
                    String::new(),
                ))
            }
            "configure" => {
                let machine = inner
                    .machines
                    .get_mut(&request.vm_id)
                    .ok_or_else(|| VmFail::Rejected("no such VM".into()))?;
                if machine.status.power != "stopped" {
                    return Err(VmFail::Rejected(
                        "stop the VM before changing its size".into(),
                    ));
                }
                machine.status.resources = request.resources.clone();
                Ok(response(
                    true,
                    Some(machine.status.clone()),
                    Vec::new(),
                    String::new(),
                ))
            }
            "shares" => {
                let machine = inner
                    .machines
                    .get_mut(&request.vm_id)
                    .ok_or_else(|| VmFail::Rejected("no such VM".into()))?;
                if machine.status.power != "stopped" {
                    return Err(VmFail::Rejected(
                        "stop the VM before changing shared folders".into(),
                    ));
                }
                machine.status.shares = request.shares.clone();
                Ok(response(
                    true,
                    Some(machine.status.clone()),
                    Vec::new(),
                    String::new(),
                ))
            }
            "golden" => {
                let status = inner
                    .machines
                    .get(&request.vm_id)
                    .ok_or_else(|| VmFail::Rejected("no such VM".into()))?
                    .status
                    .clone();
                if status.power != "stopped" {
                    return Err(VmFail::Rejected(
                        "stop the VM before saving the golden image".into(),
                    ));
                }
                inner.golden = true;
                Ok(response(true, Some(status), Vec::new(), String::new()))
            }
            "spawn_ephemeral" => {
                if !inner.golden {
                    return Err(VmFail::Rejected("there is no golden Linux disk yet".into()));
                }
                if inner.ephemeral.contains_key(&request.task_id) {
                    return Err(VmFail::Rejected("that ephemeral VM already exists".into()));
                }
                let _ = ephemeral_dir(&inner.home, &request.task_id)
                    .map_err(|err| VmFail::Rejected(err.to_string()))?;
                let status = VmStatus {
                    id: format!("eph-{}", request.task_id),
                    kind: "linux".into(),
                    power: "running".into(),
                    resources: request.resources.clone(),
                    shares: Vec::new(),
                    image: "golden".into(),
                    message: "ephemeral clone".into(),
                    ephemeral: true,
                    task_id: request.task_id.clone(),
                };
                inner.ephemeral.insert(
                    request.task_id.clone(),
                    Machine {
                        status: status.clone(),
                    },
                );
                Ok(response(true, Some(status), Vec::new(), String::new()))
            }
            "teardown_ephemeral" => {
                let _ = ephemeral_dir(&inner.home, &request.task_id)
                    .map_err(|err| VmFail::Rejected(err.to_string()))?;
                inner.ephemeral.remove(&request.task_id);
                Ok(response(true, None, Vec::new(), String::new()))
            }
            "exec" => {
                let running = target_running(&inner, &request)?;
                if !running {
                    return Err(VmFail::Unavailable(
                        "the Linux VM is not running, so Heron will not run this on the host"
                            .into(),
                    ));
                }
                inner.commands.push(request.command.clone());
                Ok(VmResponse {
                    id,
                    ok: true,
                    stdout: "vm-ok\n".into(),
                    exit_code: 0,
                    ..VmResponse::default()
                })
            }
            "gui" => {
                let running = target_running(&inner, &request)?;
                if !running {
                    return Err(VmFail::Unavailable(
                        "the Linux VM is not running, so Heron will not run this on the host"
                            .into(),
                    ));
                }
                let action = request
                    .gui
                    .clone()
                    .ok_or_else(|| VmFail::Rejected("missing gui action".into()))?;
                inner.guis.push(action.action.clone());
                Ok(VmResponse {
                    id,
                    ok: true,
                    png_base64: String::new(),
                    ..VmResponse::default()
                })
            }
            other => Err(VmFail::Rejected(format!("unknown vm op {other}"))),
        }
    }
}

fn target_running(inner: &Inner, request: &VmRequest) -> Result<bool, VmFail> {
    if !request.task_id.is_empty() {
        return Ok(inner
            .ephemeral
            .get(&request.task_id)
            .is_some_and(|m| m.status.power == "running"));
    }
    Ok(inner
        .machines
        .get(&request.vm_id)
        .is_some_and(|m| m.status.power == "running"))
}
