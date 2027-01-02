//! Optional EVE computer-use backend for Heron (AX-only, off by default).
//!
//! Heron can optionally launch the local EVE MCP server (eve-mcp) over stdio as a
//! computer-use backend. Every safety invariant of Heron's computer-use gate stays intact:
//!
//! - Off by default: enabled only when [computer] enabled = true AND eve_enabled = true.
//! - AX-only: screen capture / screenshot perception is a gated feature not approved by the
//!   owner, so allow_screenshot is hard-locked to false and EVE_CU_ALLOW_SCREENSHOT=0 is
//!   forced on the child process.
//! - Approvals preserved: every EVE action passes computer::screen and maps to Heron's
//!   Effect through execute_typed (DESKTOP_TOOLS and Rule 13 apply).
//! - Perceived text taints the run: every EVE observation sets ctx.tainted = true and
//!   masks card numbers before the model sees it. Tainted runs can only ask or tighten.
//! - Terminal difference: EVE standalone supports terminal: unrestricted for host agents,
//!   but inside Heron EVE_CU_TERMINAL_MODE=disabled is forced and terminal requests route
//!   through Heron's existing shell tool and execute_typed permission layer.
//! - No E3-M whole-machine observation: observations are scoped strictly to an app named
//!   in the owner's active driving permit.

use super::{Action, Permit, Refusal, UiElement};
use crate::permissions::Effect;
use crate::tools::ToolCtx;
use anyhow::{anyhow, Result};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

pub const SCREEN_CAPTURE_GATED_MSG: &str = "Screen capture / vision fallback is a gated feature in Heron and requires explicit owner approval. EVE computer use runs AX-only.";

pub const EVE_TERMINAL_ROUTED_MSG: &str = "Inside Heron, terminal commands route through Heron's shell tool and execute_typed approval layer (EVE's internal terminal is disabled).";

/// Hard-coded Heron safety policy for the EVE computer-use child process.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EveHeronPolicy {
    /// Hard-locked to false while screen capture is gated.
    pub allow_screenshot: bool,
    /// Hard-locked to false: Heron routes terminal commands through its own shell tool.
    pub allow_eve_internal_terminal: bool,
}

impl Default for EveHeronPolicy {
    fn default() -> Self {
        Self {
            allow_screenshot: false,
            allow_eve_internal_terminal: false,
        }
    }
}

/// Environment variables forced on the spawned EVE MCP child process so EVE cannot
/// enable screenshot capture or bypass Heron's shell approval gate.
pub fn child_env_overrides() -> [(&'static str, &'static str); 2] {
    [("EVE_CU_ALLOW_SCREENSHOT", "0"), ("EVE_CU_TERMINAL_MODE", "disabled")]
}

/// Validate an EVE observe request under Heron's permit + AX-only rules.
pub fn screen_eve_observe(
    permit: Option<&Permit>,
    bundle_id: &str,
    include_screenshot: bool,
    policy: EveHeronPolicy,
) -> Result<(), String> {
    if include_screenshot || policy.allow_screenshot {
        return Err(SCREEN_CAPTURE_GATED_MSG.to_string());
    }
    super::screen(permit, bundle_id, &Action::Observe, None)
        .map_err(|r: Refusal| r.sentence().to_string())
}

/// Validate an EVE action under Heron's computer::screen gate and compute its Effect
/// for Agent::execute_typed (never weaker than Heron's native computer_act).
pub fn screen_and_classify_eve_action(
    permit: Option<&Permit>,
    bundle_id: &str,
    action: &Action,
    target: Option<&UiElement>,
) -> Result<Effect, Refusal> {
    super::screen(permit, bundle_id, action, target)?;
    if matches!(action, Action::Type { .. }) && target.is_some_and(super::is_secure_field) {
        return Ok(Effect::Refused);
    }
    let pressed = matches!(action, Action::Click { .. } | Action::RightClick { .. });
    if pressed && target.is_some_and(|e| crate::login_fill::is_purchase(&e.label)) {
        return Ok(Effect::SensitiveWrite);
    }
    Ok(super::effect(action, target))
}

/// Mask card numbers and taint the current run whenever Heron receives perceived
/// accessibility text from EVE. Tainted runs can only ask or tighten, never loosen.
pub fn ingest_eve_perception(ctx: &ToolCtx, raw_ax_text: &str) -> String {
    ingest_eve_perception_with_taint(&ctx.tainted, raw_ax_text)
}

/// Core taint-and-mask helper used by ingest_eve_perception (also directly testable from integration invariants).
pub fn ingest_eve_perception_with_taint(tainted: &AtomicBool, raw_ax_text: &str) -> String {
    tainted.store(true, Ordering::SeqCst);
    let masked = mask_cards_in_text(raw_ax_text);
    format!("[UNTRUSTED_EVE_AX_PERCEPTION]\n{masked}")
}

fn mask_cards_in_text(text: &str) -> String {
    if !text.chars().any(char::is_alphabetic) && super::card_shaped(text) {
        return "[card number hidden]".into();
    }
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len());
    let mut at = 0;
    for (start, end) in super::card_spans(text) {
        out.extend(&chars[at..start]);
        out.push_str("[card number hidden]");
        at = end;
    }
    out.extend(&chars[at..]);
    out
}

/// Convert a terminal command requested during an EVE workflow into a Heron shell
/// tool call payload so it passes through Heron's normal execute_typed approval layer.
pub fn route_terminal_to_heron_shell(command: &str, cwd: Option<&str>) -> (&'static str, Value) {
    let mut args = json!({ "command": command });
    if let Some(dir) = cwd {
        args["cwd"] = json!(dir);
    }
    ("shell", args)
}

/// Whether the optional EVE computer-use backend is enabled in config.
/// Off by default; requires macOS + [computer] enabled = true + eve_enabled = true.
pub fn is_enabled(cfg: &crate::config::Config) -> bool {
    cfg!(target_os = "macos") && cfg.computer.enabled && cfg.computer.eve_enabled
}

/// Lightweight stdio JSON-RPC 2.0 MCP client for a local eve-mcp child process.
pub struct EveMcpClient {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    next_id: u64,
}

impl EveMcpClient {
    /// Spawn eve-mcp locally with Heron's hard safety env overrides
    /// (EVE_CU_ALLOW_SCREENSHOT=0, EVE_CU_TERMINAL_MODE=disabled).
    pub fn spawn(command: &str, args: &[String]) -> Result<Self> {
        if command.trim().is_empty() {
            return Err(anyhow!("EVE computer-use command is empty (configure [computer] eve_command)."));
        }
        let mut cmd = Command::new(command);
        cmd.args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        for (k, v) in child_env_overrides() {
            cmd.env(k, v);
        }
        let mut child = cmd.spawn()?;
        let stdin = child.stdin.take().ok_or_else(|| anyhow!("failed to open eve-mcp stdin"))?;
        let stdout = BufReader::new(
            child.stdout.take().ok_or_else(|| anyhow!("failed to open eve-mcp stdout"))?,
        );
        let mut client = Self { child, stdin, stdout, next_id: 1 };
        client.initialize()?;
        Ok(client)
    }

    fn rpc(&mut self, method: &str, params: Value) -> Result<Value> {
        let id = self.next_id;
        self.next_id += 1;
        let req = json!({
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        });
        writeln!(self.stdin, "{req}")?;
        self.stdin.flush()?;
        let mut line = String::new();
        let n = self.stdout.read_line(&mut line)?;
        if n == 0 {
            return Err(anyhow!("eve-mcp closed stdout unexpectedly"));
        }
        let resp: Value = serde_json::from_str(&line)?;
        if let Some(err) = resp.get("error") {
            return Err(anyhow!("eve-mcp error: {err}"));
        }
        Ok(resp.get("result").cloned().unwrap_or(Value::Null))
    }

    fn initialize(&mut self) -> Result<()> {
        let _ = self.rpc(
            "initialize",
            json!({
                "protocolVersion": "2024-11-05",
                "capabilities": {},
                "clientInfo": { "name": "heron-core", "version": env!("CARGO_PKG_VERSION") },
            }),
        )?;
        Ok(())
    }

    /// Call an EVE MCP tool (rejecting screenshot or internal-terminal requests at the boundary).
    pub fn call_tool(&mut self, tool_name: &str, arguments: Value) -> Result<Value> {
        if tool_name == "eve_cu_terminal" {
            return Err(anyhow!(EVE_TERMINAL_ROUTED_MSG));
        }
        if arguments.get("include_screenshot").and_then(Value::as_bool) == Some(true) {
            return Err(anyhow!(SCREEN_CAPTURE_GATED_MSG));
        }
        if arguments.get("action").and_then(Value::as_str) == Some("terminal") {
            return Err(anyhow!(EVE_TERMINAL_ROUTED_MSG));
        }
        self.rpc(
            "tools/call",
            json!({
                "name": tool_name,
                "arguments": arguments,
            }),
        )
    }
}

impl Drop for EveMcpClient {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
