//! Heron's virtual machines.
//!
//! The Mac app owns the hypervisor (`HeronVMBackend` in HeronCore). This module is the
//! daemon's side: the request contract, the path and GUI policy, and the bridge the app
//! fulfills. A Linux workspace VM and a macOS desktop VM are both runnable. When the VM
//! selected for shell commands is not running, the command is refused. It is never run
//! on the host instead. A tainted run cannot mount a host folder into either VM.

mod bridge;
mod frame;
mod gui;
mod network;
mod policy;
mod routes;
pub(crate) mod runtime;
mod tool;

pub use bridge::{attach, for_home};
pub use frame::{collect_exec, encode, parse_transcript, Frame, VSOCK_PORT};
pub use gui::GuiAction;
pub use network::{blocked_guest_destinations, default_guest_network, mark_guest_output, shell_output_is_untrusted, GuestNetwork};
pub use policy::{
    check_share, ephemeral_dir, validate_task_id, ShareContext, ShareGrant, VmResources,
};
pub use runtime::{MockRuntime, VmRequest, VmResponse, VmStatus};

use crate::tools::ToolCtx;
use anyhow::{anyhow, Result};
use std::sync::atomic::{AtomicBool, Ordering};

/// A VM result must not clear taint. A set flag stays set. A clean flag stays clean.
pub fn note_vm_finished(flag: &AtomicBool) {
    if flag.load(Ordering::SeqCst) {
        flag.store(true, Ordering::SeqCst);
    }
}

/// Run a command in the Linux VM. Refuses when the VM is down. Does not start a host process.
pub(crate) async fn exec_in_vm(permit: &crate::capability_gate::Permit, command: &str, timeout_secs: u64, ctx: &ToolCtx) -> Result<String> {
    permit.ensure(crate::capability_gate::ActionKind::VmExec)?;
    let result = async {
        let bridge = for_home(&ctx.cfg.home).ok_or_else(|| {
            anyhow!("the Linux VM is not available, so Heron will not run this on the host")
        })?;
        let mut request = VmRequest::named("exec", "linux");
        request.command = command.to_string();
        request.timeout_secs = timeout_secs;
        request.home = ctx.cfg.home.display().to_string();
        request.workspace = ctx.workspace.display().to_string();
        bridge
            .dispatch(request)
            .await
            .map_err(|err| anyhow!("{err}"))
    }
    .await;
    note_vm_finished(&ctx.tainted);
    let response = result?;
    if !response.ok {
        let message = if response.error.is_empty() {
            "the Linux VM refused the command".to_string()
        } else {
            response.error
        };
        anyhow::bail!("{message}, so Heron will not run this on the host");
    }
    Ok(finish_exec(ctx, response))
}

fn finish_exec(ctx: &ToolCtx, response: VmResponse) -> String {
    mark_guest_output(ctx);
    crate::tools::shell::note_exit(response.exit_code == 0);
    format_exec(&response.stdout, &response.stderr, response.exit_code)
}

pub(crate) fn format_exec(stdout: &str, stderr: &str, code: i32) -> String {
    let mut text = String::new();
    if !stdout.trim().is_empty() {
        text.push_str(stdout.trim_end());
    }
    if !stderr.trim().is_empty() {
        if !text.is_empty() {
            text.push('\n');
        }
        text.push_str("[stderr]\n");
        text.push_str(stderr.trim_end());
    }
    if code != 0 {
        if !text.is_empty() {
            text.push('\n');
        }
        text.push_str(&format!("[exit code {code}]"));
    } else if text.is_empty() {
        text.push_str("(no output, exit code 0)");
    }
    text
}

pub use routes::api;
pub use tool::tools;
