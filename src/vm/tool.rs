//! Agent tools. Each one is classified and audited by the same gate as every other tool.
//! None of them starts a host process.

use super::{exec_in_vm, for_home, GuiAction, VmRequest};
use crate::permissions::{classify_shell, Effect};
use crate::tools::{opt_i64, opt_str, schema, FnTool, ToolCtx};
use anyhow::{anyhow, Result};
use serde_json::{json, Value};
use std::sync::atomic::Ordering;

fn gui_from(args: &Value) -> GuiAction {
    GuiAction {
        action: args
            .get("action")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        x: opt_i64(args, "x").unwrap_or(0),
        y: opt_i64(args, "y").unwrap_or(0),
        dx: opt_i64(args, "dx").unwrap_or(0),
        dy: opt_i64(args, "dy").unwrap_or(0),
        text: args
            .get("text")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        key: args
            .get("key")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        url: args
            .get("url")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
        browser_id: args
            .get("browser_id")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string(),
    }
}

async fn dispatch(request: VmRequest, ctx: &ToolCtx) -> Result<super::VmResponse> {
    let result = async {
        let bridge = for_home(&ctx.cfg.home).ok_or_else(|| {
            anyhow!("the Linux VM is not available, so Heron will not run this on the host")
        })?;
        bridge
            .dispatch(request)
            .await
            .map_err(|err| anyhow!("{err}"))
    }
    .await;
    crate::vm::note_vm_finished(&ctx.tainted);
    let response = result?;
    if !response.ok {
        anyhow::bail!(
            "{}, so Heron will not run this on the host",
            if response.error.is_empty() {
                "the Linux VM refused the request".to_string()
            } else {
                response.error
            }
        );
    }
    Ok(response)
}

fn with_target(args: &Value, ctx: &ToolCtx, mut request: VmRequest) -> Result<VmRequest> {
    match opt_str(args, "kind") {
        None | Some("linux") => {}
        Some("macos_desktop") => {
            request.kind = "macos_desktop".into();
            if request.vm_id == "linux" {
                request.vm_id = "desktop".into();
            }
        }
        Some(other) => anyhow::bail!("unknown vm kind {other}"),
    }
    if let Some(task) = opt_str(args, "task_id") {
        request.task_id = task.to_string();
    }
    request.home = ctx.cfg.home.display().to_string();
    request.workspace = ctx.workspace.display().to_string();
    request.tainted = ctx.tainted.load(Ordering::SeqCst);
    Ok(request)
}

/// Keep a screenshot for the model's next turn, and say what was done with it.
fn leave_picture(ctx: &ToolCtx, png_base64: &str) -> Result<String> {
    use base64::Engine as _;
    if crate::senses::sees(&ctx.cfg) == crate::senses::Can::No {
        return Ok("The selected model can't see pictures, so the screenshot was left out.".into());
    }
    let png = base64::engine::general_purpose::STANDARD.decode(png_base64.trim()).unwrap_or_default();
    // A PNG says its size in its first chunk, right after the signature.
    let side = |at: usize| png.get(at..at + 4).map(|b| u32::from_be_bytes([b[0], b[1], b[2], b[3]]));
    let (Some(width), Some(height)) = (side(16), side(20)) else { anyhow::bail!("the VM sent no picture") };
    if !png.starts_with(b"\x89PNG\r\n\x1a\n") {
        anyhow::bail!("the VM sent no picture");
    }
    if png.len() > crate::senses::MAX_IMAGE_BYTES {
        anyhow::bail!("the screenshot is too large for the model ({width} x {height} pixels); choose a lower resolution in the VM");
    }
    crate::browser::page_check::keep_vm_picture(&ctx.session_id, crate::llm::ImagePart { mime: "image/png".into(), data: png });
    Ok(format!("A screenshot of {width} x {height} pixels follows."))
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: "vm_exec",
            description: "Run a bash command inside Heron's Linux VM and return its output and exit code. Use task_id to target an ephemeral clone. kind macos_desktop has no shell and is refused. Fails if that VM is not running. Never runs on the host.",
            parameters: schema(json!({"command": {"type": "string"}, "timeout_secs": {"type": "integer"}, "task_id": {"type": "string", "description": "Ephemeral VM task id. Omit for the workspace VM."}, "kind": {"type": "string", "description": "linux (default) or macos_desktop."}}), &["command"]),
            summary: |args| args.get("command").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            risk: |args, _| classify_shell(args.get("command").and_then(|v| v.as_str()).unwrap_or("")),
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    let command = crate::tools::arg_str(args, "command")?;
                    let timeout = opt_i64(args, "timeout_secs").unwrap_or(ctx.cfg.agent.tool_timeout_secs as i64).clamp(1, 1800) as u64;
                    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::VmExec, &crate::capability_gate::target_of("vm_exec", args), ctx)?;
                    permit.ensure(crate::capability_gate::ActionKind::VmExec)?;
                    if opt_str(args, "kind").is_some_and(|k| k != "linux") && opt_str(args, "task_id").is_none() {
                        anyhow::bail!("vm_exec runs commands in the Linux VM only; the desktop VM has no shell");
                    }
                    if let Some(task) = opt_str(args, "task_id") {
                        let mut request = with_target(args, ctx, VmRequest::named("exec", "linux"))?;
                        request.command = command.to_string();
                        request.timeout_secs = timeout;
                        request.task_id = task.to_string();
                        let response = dispatch(request, ctx).await?;
                        super::mark_guest_output(ctx);
                        return Ok(super::format_exec(&response.stdout, &response.stderr, response.exit_code));
                    }
                    exec_in_vm(&permit, command, timeout, ctx).await
                })
            },
        },
        FnTool {
            name: "vm_gui",
            description: "Drive a guest by pixels: screenshot, click, double_click, type_text, key_press, scroll, or launch_browser. kind is linux (default) or macos_desktop. Clicks in the macOS desktop stay inside that VM and never touch the host desktop. The macOS guest has no browser launcher. browser_id isolates a Linux browser profile. Fails if the VM is not running. Never runs on the host.",
            parameters: schema(
                json!({"action": {"type": "string"}, "x": {"type": "integer"}, "y": {"type": "integer"}, "dx": {"type": "integer"}, "dy": {"type": "integer"}, "text": {"type": "string"}, "key": {"type": "string"}, "url": {"type": "string"}, "browser_id": {"type": "string"}, "task_id": {"type": "string"}, "kind": {"type": "string", "description": "linux (default) or macos_desktop."}}),
                &["action"],
            ),
            summary: |args| gui_from(args).summary(),
            risk: |args, _| gui_from(args).effect(),
            detail: None,
            untrusted: true,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    let _permit = crate::capability_gate::take(crate::capability_gate::ActionKind::VmExec, &crate::capability_gate::target_of("vm_gui", args), ctx)?;
                    _permit.ensure(crate::capability_gate::ActionKind::VmExec)?;
                    let action = gui_from(args);
                    let effect = action.effect();
                    action.validate()?;
                    let mut request = with_target(args, ctx, VmRequest::named("gui", "linux"))?;
                    request.gui = Some(action.clone());
                    let response = dispatch(request, ctx).await?;
                    if matches!(effect, Effect::NetworkEgress) {
                        ctx.tainted.store(true, Ordering::SeqCst);
                        let _ = ctx.store.kv_set(&format!("tainted:{}", ctx.session_id), "1");
                    }
                    crate::vm::note_vm_finished(&ctx.tainted);
                    if action.action == "screenshot" {
                        leave_picture(ctx, &response.png_base64)
                    } else {
                        Ok(format!("{} ok", action.summary()))
                    }
                })
            },
        },
        FnTool {
            name: "vm_task",
            description: "Spawn or tear down an ephemeral VM cloned from the golden disk. kind is linux (default) or macos_desktop. A macOS clone copies the golden disk and auxiliary storage and gets a new machine identifier. Spawn fails if there is no golden image. The clone has no shared folders. Teardown deletes only that task's ephemeral directory. Never touches the host workspace.",
            parameters: schema(json!({"action": {"type": "string", "enum": ["spawn", "teardown"]}, "task_id": {"type": "string"}, "kind": {"type": "string", "description": "linux (default) or macos_desktop."}}), &["action", "task_id"]),
            summary: |args| format!("{} {}", args.get("action").and_then(|v| v.as_str()).unwrap_or("vm"), args.get("task_id").and_then(|v| v.as_str()).unwrap_or("")),
            risk: |_, _| Effect::ProcessExec,
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    let _permit = crate::capability_gate::take(crate::capability_gate::ActionKind::VmExec, &crate::capability_gate::target_of("vm_task", args), ctx)?;
                    _permit.ensure(crate::capability_gate::ActionKind::VmExec)?;
                    let action = crate::tools::arg_str(args, "action")?;
                    let task_id = crate::tools::arg_str(args, "task_id")?;
                    let op = match action {
                        "spawn" => "spawn_ephemeral",
                        "teardown" => "teardown_ephemeral",
                        _ => anyhow::bail!("vm_task action must be spawn or teardown"),
                    };
                    let mut request = with_target(args, ctx, VmRequest::named(op, "linux"))?;
                    request.task_id = task_id.to_string();
                    if op == "spawn_ephemeral" {
                        request.resources = crate::vm::VmResources::ephemeral_default();
                    }
                    let response = dispatch(request, ctx).await?;
                    Ok(response.status.map(|status| format!("{} {}", status.id, status.power)).unwrap_or_else(|| format!("{action} {task_id}")))
                })
            },
        },
    ]
}
