//! Sealed capability gate. A side-effecting tool runs only with an [`ApprovedToken`]
//! this module minted after policy, taint, and approval checks. The token is not
//! `Clone` or `Copy`, and [`ApprovedToken::issue`] spends it, so a second effect
//! needs a new approval. Other modules cannot construct the token: every field
//! sits behind a private seal.

use crate::egress::surface_of;
use crate::permissions::{own_state_write, Call, Effect, Narrowing, Policy, Verdict};
use crate::tools::ToolCtx;
use crate::util::now_ts;
use serde_json::Value;
use std::collections::HashMap;
use std::fmt;
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

/// How long a bound approval may still mint a token. Execution is immediate;
/// the bound stops a saved approval from being replayed later as a different call.
const APPROVAL_TTL_SECS: i64 = 900;

/// Computer-use tools that stay on this Mac even when their effect looks ordinary.
const DESKTOP_TOOLS: &[&str] = &["computer_act", "computer_open_app", "computer_start", "computer_stop"];

/// Private seal. Only this module can build one, so only this module can build a token.
struct Seal;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum ActionKind {
    Shell,
    FsWrite,
    FsDelete,
    WebFetch,
    Browser,
    /// Typing a saved login. Bound to the site and the login id, never to a page's say-so.
    Login,
    Mail,
    ComputerUse,
    McpTool,
    VmExec,
    SelfEvolution,
    /// Saving a skill, an automation, the persona, or Heron's own settings. These change how later turns behave.
    Config,
}

impl ActionKind {
    pub fn as_str(self) -> &'static str {
        match self {
            ActionKind::Shell => "shell",
            ActionKind::FsWrite => "fs-write",
            ActionKind::FsDelete => "fs-delete",
            ActionKind::WebFetch => "web",
            ActionKind::Browser => "browser",
            ActionKind::Login => "login",
            ActionKind::Mail => "mail",
            ActionKind::ComputerUse => "computer",
            ActionKind::McpTool => "mcp",
            ActionKind::VmExec => "vm",
            ActionKind::SelfEvolution => "evolution",
            ActionKind::Config => "config",
        }
    }

    /// The executor a tool must pass through, when it has a side effect this gate covers.
    pub fn for_tool(name: &str) -> Option<ActionKind> {
        match name {
            "shell" | crate::computers::TOOL => Some(ActionKind::Shell),
            "write_file" | "edit_file" | "create_document" | "create_slides" => Some(ActionKind::FsWrite),
            "web_fetch" | "web_search" => Some(ActionKind::WebFetch),
            "browser_open" | "browser_click" | "browser_type" | "browser_handoff" | "page_check" => Some(ActionKind::Browser),
            name if crate::login_broker::TOOLS.contains(&name) => Some(ActionKind::Login),
            "draft_email" => Some(ActionKind::Mail),
            "computer_start" | "computer_act" | "computer_open_app" | "computer_stop" => Some(ActionKind::ComputerUse),
            "vm_exec" | "vm_gui" | "vm_task" => Some(ActionKind::VmExec),
            "request_evolution" | crate::own_code::release::TOOL => Some(ActionKind::SelfEvolution),
            "save_skill" | "save_automation" | "update_persona" | "propose_team_bot" | crate::own_settings::TOOL => Some(ActionKind::Config),
            other if other.starts_with("mcp__") => Some(ActionKind::McpTool),
            _ => None,
        }
    }
}

/// What the token is allowed to do, once.
#[derive(Clone, Debug)]
struct Scope {
    kind: ActionKind,
    target: String,
    tainted: bool,
    surface: String,
}

/// Where an explicit approval came from. Only [`ApprovalOrigin::Desktop`] may satisfy
/// [`desktop_only`] gating; a Face ID signed phone approval is still remote.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ApprovalOrigin {
    Desktop,
    SignedPhone,
    Remote,
}

/// Proof that a person approved one exact action. Built only by [`CapabilityGate::bind`].
pub(crate) struct ApprovalProof {
    approval_id: String,
    action_hash: String,
    surface: String,
    nonce: String,
    expires_at: i64,
    tainted: bool,
    origin: ApprovalOrigin,
}

pub(crate) enum Grant<'a> {
    /// Policy already allowed the call. Refused for a tainted restricted effect.
    Auto,
    Approved(&'a ApprovalProof),
}

#[derive(Debug)]
pub enum GateError {
    Denied(String),
    NeedsApproval,
    TaintedAuto,
    DesktopOnly,
    Unbound,
    Expired,
    Replay,
    Mismatch,
    Spent,
    Missing,
    Kind,
    Target,
    Taint,
    Surface,
    Harness,
}

impl fmt::Display for GateError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            GateError::Denied(reason) => write!(f, "{reason}"),
            GateError::NeedsApproval => write!(f, "this action needs the user's approval"),
            GateError::TaintedAuto => write!(f, "a tainted session cannot approve this by itself"),
            GateError::DesktopOnly => write!(f, "this action is approved only at this computer"),
            GateError::Unbound => write!(f, "the approval is missing its id, action, surface, or nonce"),
            GateError::Expired => write!(f, "this approval has expired"),
            GateError::Replay => write!(f, "this approval was already used"),
            GateError::Mismatch => write!(f, "the approval does not match this action"),
            GateError::Spent => write!(f, "this approval was already used for an action"),
            GateError::Missing => write!(f, "this action has no approved capability, so it was not done"),
            GateError::Kind => write!(f, "this capability is for a different kind of action"),
            GateError::Target => write!(f, "this capability is for a different target"),
            GateError::Taint => write!(f, "taint changed since this action was approved"),
            GateError::Surface => write!(f, "this capability is for a different surface"),
            GateError::Harness => write!(f, "the test harness cannot mint a capability here"),
        }
    }
}

impl std::error::Error for GateError {}

/// Unforgeable, single-use permission to perform one scoped action.
///
/// Not `Clone` and not `Copy`. The only constructor is [`CapabilityGate::mint`]
/// (and the evolution acceptor, which re-checks the desktop evolution gate).
pub struct ApprovedToken {
    scope: Scope,
    /// The command may run without the sandbox: in unrestricted mode, or because the owner said yes
    /// to exactly that for this call.
    outside_sandbox: bool,
    spent: AtomicBool,
    _seal: Seal,
}

impl fmt::Debug for ApprovedToken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ApprovedToken").field("kind", &self.scope.kind).field("target", &self.scope.target).field("tainted", &self.scope.tainted).field("surface", &self.scope.surface).finish()
    }
}

/// Handed to an executor after the token is spent. The executor cannot build one.
pub(crate) struct Permit {
    kind: ActionKind,
    _seal: Seal,
}

impl Permit {
    pub(crate) fn ensure(&self, need: ActionKind) -> Result<(), GateError> {
        if kind_ok(self.kind, need) {
            Ok(())
        } else {
            Err(GateError::Kind)
        }
    }
}

fn kind_ok(have: ActionKind, need: ActionKind) -> bool {
    // A shell command the owner sent to the VM is still that shell approval.
    have == need || matches!((have, need), (ActionKind::Shell, ActionKind::VmExec))
}

tokio::task_local! {
    static ARMED: ApprovedToken;
}

/// Run `fut` with `token` armed for the executors it calls.
pub async fn scope<F: Future>(token: ApprovedToken, fut: F) -> F::Output {
    ARMED.scope(token, fut).await
}

/// Arm `token` when the caller has one. Tools that are not gated run as themselves.
pub async fn invoke<F: Future>(token: Option<ApprovedToken>, call: F) -> F::Output {
    match token {
        Some(token) => scope(token, call).await,
        None => call.await,
    }
}

/// Spend the armed token for `kind` and `target`, or refuse.
pub(crate) fn take(kind: ActionKind, target: &str, ctx: &ToolCtx) -> Result<Permit, GateError> {
    ARMED.try_with(|token| token.issue(kind, target, ctx)).unwrap_or(Err(GateError::Missing))
}

/// Whether the armed token lets its command run without the sandbox. It spends nothing: the shell
/// asks before it builds the sandbox, and spends the token when it starts the command.
pub(crate) fn outside_sandbox() -> bool {
    ARMED.try_with(|token| token.outside_sandbox).unwrap_or(false)
}

impl ApprovedToken {
    fn issue(&self, kind: ActionKind, target: &str, ctx: &ToolCtx) -> Result<Permit, GateError> {
        self.authorize(&Scope { kind, target: target.to_string(), tainted: ctx.tainted.load(Ordering::SeqCst), surface: session_surface(ctx) })?;
        Ok(Permit { kind: self.scope.kind, _seal: Seal })
    }

    fn authorize(&self, expected: &Scope) -> Result<(), GateError> {
        if !kind_ok(self.scope.kind, expected.kind) {
            return Err(GateError::Kind);
        }
        if self.scope.target != expected.target {
            return Err(GateError::Target);
        }
        // Taint is not cleared and not ignored. A clean approval cannot run after
        // outside content arrives, and a tainted approval cannot be laundered as clean.
        if self.scope.tainted != expected.tainted {
            return Err(GateError::Taint);
        }
        if self.scope.surface != expected.surface {
            return Err(GateError::Surface);
        }
        if self.spent.swap(true, Ordering::SeqCst) {
            return Err(GateError::Spent);
        }
        Ok(())
    }
}

/// The string the mint and the executor both hash. File tools share the path so a
/// write and an edit of that path are the same capability. Shell and `vm_exec`
/// share the command because the shell tool may run it in the VM.
pub fn target_of(name: &str, args: &Value) -> String {
    match name {
        "shell" | "vm_exec" => text(args, "command"),
        "write_file" | "edit_file" | "create_document" | "create_slides" => text(args, "path"),
        "web_fetch" | "browser_open" => text(args, "url"),
        "web_search" => text(args, "query"),
        "request_evolution" => text(args, "capability"),
        name if crate::login_broker::TOOLS.contains(&name) => crate::login_broker::login_target(args),
        "browser_click" => format!("{name}\n{}\n{}", crate::journal::args_hash(args), crate::browser::click_target(args)),
        _ => format!("{name}\n{}", crate::journal::args_hash(args)),
    }
}

fn text(args: &Value, key: &str) -> String {
    args.get(key).and_then(Value::as_str).unwrap_or("").to_string()
}

pub fn session_surface(ctx: &ToolCtx) -> String {
    let origin = ctx.store.session_origin(&ctx.session_id).unwrap_or_default();
    surface_of(&origin, &ctx.session_id)
}

/// A restricted effect is one a tainted session must not auto-approve.
pub fn restricted(tool: &str, effect: Effect) -> bool {
    if own_state_write(tool, effect) {
        return false;
    }
    effect.mutates() || effect.sends_out() || effect.high() || desktop_only_tool(tool)
}

pub fn desktop_only(tool: &str, effect: Effect) -> bool {
    effect.high() || desktop_only_tool(tool)
}

fn desktop_only_tool(tool: &str) -> bool {
    DESKTOP_TOOLS.contains(&tool) || requires_mac_desktop_approval(tool)
}

/// Calls that only a yes given at this Mac may allow. A Face ID signature from a paired phone
/// does not: adding a teammate, and a live order, transfer or withdrawal in a connected app.
/// Other desktop-only work keeps the paired phone's signed yes.
pub fn requires_mac_desktop_approval(tool: &str) -> bool {
    tool == "propose_team_bot" || crate::mcp::is_financial_order_tool(tool)
}

/// Heron's own notes and tasks: what another device may add or change with a yes of its own. A list,
/// so that a new tool waits at the Mac until someone decides otherwise. What runs later
/// ([`crate::agents::LATER_WORK`]) or takes such work away is the owner's to allow at the Mac: it
/// runs under the background mode, which no device's ceiling limits.
const REMOTE_NOTES: &[&str] = &["remember", "forget", "task_add", "task_update", "save_meeting_notes"];

/// What another device may allow once: a local note, or a file inside the working folder, from a run
/// that read no outside content. Everything else is approved at the Mac.
pub fn remote_may_approve(tool: &str, effect: Effect, tainted: bool, args: &Value) -> bool {
    let later_work = crate::agents::LATER_WORK.contains(&tool) || tool == "schedule_remove";
    if tainted || later_work || effect.high() || desktop_only_tool(tool) {
        return false;
    }
    match effect {
        Effect::LocalStateWrite => REMOTE_NOTES.contains(&tool),
        Effect::WorkspaceWrite => args.get("path").and_then(Value::as_str).is_none_or(|path| !path.split(['/', '\\']).any(|part| part == "..")),
        Effect::LocalRead | Effect::SensitiveRead | Effect::SensitiveWrite | Effect::ProcessExec | Effect::NetworkRead | Effect::NetworkEgress | Effect::ExternalWrite | Effect::Privileged | Effect::OutsideRead | Effect::Refused | Effect::Forbidden => false,
    }
}

fn nonces() -> std::sync::MutexGuard<'static, HashMap<String, i64>> {
    static USED: std::sync::OnceLock<Mutex<HashMap<String, i64>>> = std::sync::OnceLock::new();
    USED.get_or_init(|| Mutex::new(HashMap::new())).lock().unwrap_or_else(|e| e.into_inner())
}

/// The owner asked to undo a file Heron created. The delete executor still
/// requires a permit, and a refused path does not mint one.
pub(crate) fn admit_owner_undo(store: &crate::store::Store, session_id: &str, path: &str) -> anyhow::Result<Permit> {
    let ctx = ToolCtx {
        workspace: std::path::PathBuf::new(),
        memory: crate::memory::Memory::new(store.clone(), None),
        store: store.clone(),
        session_id: session_id.to_string(),
        cfg: std::sync::Arc::new(crate::config::Config::default()),
        tainted: std::sync::Arc::new(std::sync::atomic::AtomicBool::new(store.kv_get(&format!("tainted:{session_id}")).is_some())),
        seen_urls: Default::default(),
        from_phone: false,
        handed: None,
    };
    let args = serde_json::json!({ "path": path });
    let policy = Policy::new(crate::permissions::Mode::Yolo, &[], &[]);
    let summary = path.to_string();
    let call = Call { tool: "write_file", summary: &summary, effect: Effect::WorkspaceWrite, read_target: None };
    let surface = session_surface(&ctx);
    let tainted = ctx.tainted.load(Ordering::SeqCst);
    let hash = bound_hash(ActionKind::FsDelete, path, "write_file", &crate::journal::args_hash(&args), &surface, tainted);
    let origin = if surface == DESKTOP { ApprovalOrigin::Desktop } else { ApprovalOrigin::Remote };
    let proof = CapabilityGate::bind(&fresh_id(), &hash, &surface, &fresh_id(), now_ts() + APPROVAL_TTL_SECS, tainted, origin).map_err(|err| anyhow::anyhow!("{err}"))?;
    let token = CapabilityGate::mint(&policy, &call, &args, &ctx, ActionKind::FsDelete, path, Grant::Approved(&proof), None).map_err(|err| anyhow::anyhow!("{err}"))?;
    token.issue(ActionKind::FsDelete, path, &ctx).map_err(|err| anyhow::anyhow!("{err}"))
}

/// The owner asked to put a file back. The write still requires a permit.
pub(crate) fn admit_owner_restore(store: &crate::store::Store, session_id: &str, path: &str) -> anyhow::Result<Permit> {
    let ctx = ToolCtx {
        workspace: std::path::PathBuf::new(),
        memory: crate::memory::Memory::new(store.clone(), None),
        store: store.clone(),
        session_id: session_id.to_string(),
        cfg: std::sync::Arc::new(crate::config::Config::default()),
        tainted: std::sync::Arc::new(std::sync::atomic::AtomicBool::new(store.kv_get(&format!("tainted:{session_id}")).is_some())),
        seen_urls: Default::default(),
        from_phone: false,
        handed: None,
    };
    let args = serde_json::json!({ "path": path });
    let policy = Policy::new(crate::permissions::Mode::Yolo, &[], &[]);
    let summary = path.to_string();
    let call = Call { tool: "write_file", summary: &summary, effect: Effect::WorkspaceWrite, read_target: None };
    let surface = session_surface(&ctx);
    let tainted = ctx.tainted.load(Ordering::SeqCst);
    let hash = bound_hash(ActionKind::FsWrite, path, "write_file", &crate::journal::args_hash(&args), &surface, tainted);
    let origin = if surface == DESKTOP { ApprovalOrigin::Desktop } else { ApprovalOrigin::Remote };
    let proof = CapabilityGate::bind(&fresh_id(), &hash, &surface, &fresh_id(), now_ts() + APPROVAL_TTL_SECS, tainted, origin).map_err(|err| anyhow::anyhow!("{err}"))?;
    let token = CapabilityGate::mint(&policy, &call, &args, &ctx, ActionKind::FsWrite, path, Grant::Approved(&proof), None).map_err(|err| anyhow::anyhow!("{err}"))?;
    token.issue(ActionKind::FsWrite, path, &ctx).map_err(|err| anyhow::anyhow!("{err}"))
}

pub(crate) fn claim_evolution_nonce(nonce: &str, expires_at: i64, now: i64) -> bool {
    claim_nonce(nonce, expires_at, now)
}

fn claim_nonce(nonce: &str, expires_at: i64, now: i64) -> bool {
    let mut used = nonces();
    used.retain(|_, exp| *exp > now);
    if used.contains_key(nonce) {
        return false;
    }
    used.insert(nonce.to_string(), expires_at);
    true
}

pub struct CapabilityGate;

impl CapabilityGate {
    /// Record the binding on an approval that has already been given. Does not
    /// spend the nonce; [`CapabilityGate::mint`] does, so a proof mints once.
    pub(crate) fn bind(approval_id: &str, action_hash: &str, surface: &str, nonce: &str, expires_at: i64, tainted: bool, origin: ApprovalOrigin) -> Result<ApprovalProof, GateError> {
        if approval_id.is_empty() || action_hash.is_empty() || surface.is_empty() || nonce.is_empty() {
            return Err(GateError::Unbound);
        }
        if expires_at <= now_ts() {
            return Err(GateError::Expired);
        }
        Ok(ApprovalProof { approval_id: approval_id.to_string(), action_hash: action_hash.to_string(), surface: surface.to_string(), nonce: nonce.to_string(), expires_at, tainted, origin })
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn mint(policy: &Policy, call: &Call<'_>, args: &Value, ctx: &ToolCtx, kind: ActionKind, target: &str, grant: Grant<'_>, narrowing: Option<&Narrowing>) -> Result<ApprovedToken, GateError> {
        let tainted = ctx.tainted.load(Ordering::SeqCst);
        let surface = session_surface(ctx);
        let verdict = policy.decide_narrowed(call, ctx, narrowing);
        if let Verdict::Deny(reason) = verdict {
            return Err(GateError::Denied(reason));
        }
        let unbound = policy.unbound(ctx, narrowing);
        if tainted && !unbound && restricted(call.tool, call.effect) && matches!(grant, Grant::Auto) {
            return Err(GateError::TaintedAuto);
        }
        if requires_mac_desktop_approval(call.tool) {
            // Only a yes recorded at this Mac. A signed phone yes, any other remote yes, a missing
            // record, and policy alone outside a desktop session are refused.
            match grant {
                Grant::Auto if surface != "desktop" => return Err(GateError::DesktopOnly),
                Grant::Auto => {}
                Grant::Approved(proof) if proof.origin != ApprovalOrigin::Desktop => return Err(GateError::DesktopOnly),
                Grant::Approved(_) => {}
            }
        } else if desktop_only(call.tool, call.effect) {
            match grant {
                Grant::Auto if surface != "desktop" => return Err(GateError::DesktopOnly),
                Grant::Auto => {}
                // A yes at the Mac, or a paired phone's signed yes, may allow it. An unsigned remote
                // yes may not, unless the conversation itself is at this Mac.
                Grant::Approved(proof) if proof.origin == ApprovalOrigin::Remote && surface != "desktop" => return Err(GateError::DesktopOnly),
                // Computer control is approved at the Mac or with a paired phone's signature. A
                // conversation grant, or any other yes with no recorded approver, is neither.
                Grant::Approved(proof) if proof.origin == ApprovalOrigin::Remote && desktop_only_tool(call.tool) => return Err(GateError::DesktopOnly),
                Grant::Approved(_) => {}
            }
        }
        let outside_sandbox = call.tool == "shell" && (unbound || matches!(grant, Grant::Approved(_)) && crate::tools::shell::asks_outside(args, ctx));
        match grant {
            Grant::Auto => {
                if !matches!(verdict, Verdict::Allow) {
                    return Err(GateError::NeedsApproval);
                }
            }
            Grant::Approved(proof) => {
                let now = now_ts();
                if proof.expires_at <= now {
                    return Err(GateError::Expired);
                }
                if proof.action_hash.is_empty() || proof.approval_id.is_empty() || proof.nonce.is_empty() || proof.surface.is_empty() {
                    return Err(GateError::Unbound);
                }
                let hash = bound_hash(kind, target, call.tool, &crate::journal::args_hash(args), &surface, tainted);
                if proof.action_hash != hash || proof.surface != surface || proof.tainted != tainted {
                    return Err(GateError::Mismatch);
                }
                if !claim_nonce(&proof.nonce, proof.expires_at, now) {
                    return Err(GateError::Replay);
                }
            }
        }
        Ok(ApprovedToken { scope: Scope { kind, target: target.to_string(), tainted, surface }, outside_sandbox, spent: AtomicBool::new(false), _seal: Seal })
    }
}

/// Hash the approval was bound to. `args_hash` is the canonical argument hash,
/// not the whole approval hash, so a different target cannot reuse the proof.
pub(crate) fn bound_hash(kind: ActionKind, target: &str, tool: &str, args_hash: &str, surface: &str, tainted: bool) -> String {
    let mut material = String::new();
    material.push_str(kind.as_str());
    material.push('\0');
    material.push_str(target);
    material.push('\0');
    material.push_str(tool);
    material.push('\0');
    material.push_str(args_hash);
    material.push('\0');
    material.push_str(surface);
    material.push('\0');
    material.push_str(if tainted { "tainted" } else { "clean" });
    crate::util::sha256_hex(material.as_bytes())
}

/// Where a yes was given: at this computer.
pub(crate) const DESKTOP: &str = "desktop";
/// On another device, with nothing that proves its owner was there.
pub(crate) const PHONE: &str = "phone";
/// On a paired phone, signed after Face ID, for a call that was shown with or without outside content.
const SIGNED_CLEAN: &str = "phone, signed";
const SIGNED_TAINTED: &str = "phone, signed after outside content";

pub(crate) fn signed_on_phone(tainted: bool) -> &'static str {
    if tainted { SIGNED_TAINTED } else { SIGNED_CLEAN }
}

/// Whether a signed yes was just recorded for this conversation, and outside content came into it
/// since the owner was shown the call. Such a yes is for something else, so the call is asked again.
pub(crate) fn changed_since_signed(ctx: &ToolCtx) -> bool {
    let shown = match approval_surfaces().get(&ctx.session_id).map(String::as_str) {
        Some(SIGNED_CLEAN) => false,
        Some(SIGNED_TAINTED) => true,
        _ => return false,
    };
    shown != ctx.tainted.load(Ordering::SeqCst)
}

/// Record the surface that approved the call about to run. Missing means it was not the Mac.
pub(crate) fn note_approval_surface(session_id: &str, surface: &str) {
    approval_surfaces().insert(session_id.to_string(), surface.to_string());
}

fn take_approval_surface(session_id: &str) -> Option<String> {
    approval_surfaces().remove(session_id)
}

fn approval_surfaces() -> std::sync::MutexGuard<'static, HashMap<String, String>> {
    static SURFACES: std::sync::OnceLock<Mutex<HashMap<String, String>>> = std::sync::OnceLock::new();
    SURFACES.get_or_init(|| Mutex::new(HashMap::new())).lock().unwrap_or_else(|e| e.into_inner())
}

/// Mint the token for a call the agent has already decided to run.
/// `decision == "allowed"` is an auto grant. Any other executing decision is an approval.
///
/// An approval counts as desktop only when the approver recorded the Mac (`DESKTOP`).
/// Signed phone approvals are tracked as [`ApprovalOrigin::SignedPhone`]; they satisfy other
/// desktop-only gating but never [`requires_mac_desktop_approval`]. A missing record never counts
/// as the Mac.
pub fn token_for_execution(policy: &Policy, narrowing: Option<&Narrowing>, call: &Call<'_>, args: &Value, ctx: &ToolCtx, decision: &str, approval_id: Option<&str>) -> Result<Option<ApprovedToken>, GateError> {
    // Taken for every approved call, so it never stands in for a later one.
    let recorded = if decision == "allowed" { None } else { take_approval_surface(&ctx.session_id) };
    let Some(kind) = ActionKind::for_tool(call.tool) else {
        return Ok(None);
    };
    let target = target_of(call.tool, args);
    let surface = session_surface(ctx);
    let tainted = ctx.tainted.load(Ordering::SeqCst);
    if decision == "allowed" {
        return CapabilityGate::mint(policy, call, args, ctx, kind, &target, Grant::Auto, narrowing).map(Some);
    }
    let id = approval_id.filter(|id| !id.is_empty()).map(str::to_string).unwrap_or_else(fresh_id);
    let nonce = fresh_id();
    let hash = bound_hash(kind, &target, call.tool, &crate::journal::args_hash(args), &surface, tainted);
    let origin = match recorded.as_deref() {
        Some(DESKTOP) => ApprovalOrigin::Desktop,
        Some(SIGNED_CLEAN | SIGNED_TAINTED) => ApprovalOrigin::SignedPhone,
        Some(_) | None => ApprovalOrigin::Remote,
    };
    let proof = CapabilityGate::bind(&id, &hash, &surface, &nonce, now_ts() + APPROVAL_TTL_SECS, tainted, origin)?;
    CapabilityGate::mint(policy, call, args, ctx, kind, &target, Grant::Approved(&proof), narrowing).map(Some)
}

fn fresh_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

/// A token for a unit test that drives an executor directly. It still goes through
/// [`CapabilityGate::mint`]: a denied effect does not mint. Ask effects are bound
/// as an approval of this exact call, which is the test standing in for the owner.
/// A scoped token for a unit test of an executor's own checks. It does not ask
/// `Policy`, so a test can reach the executor's refusal. Production builds refuse it.
#[cfg(test)]
pub(crate) fn arm_for_test(ctx: &ToolCtx, tool: &str, args: &Value) -> Result<ApprovedToken, GateError> {
    let kind = ActionKind::for_tool(tool).ok_or(GateError::Harness)?;
    Ok(ApprovedToken {
        scope: Scope { kind, target: target_of(tool, args), tainted: ctx.tainted.load(Ordering::SeqCst), surface: session_surface(ctx) },
        outside_sandbox: false,
        spent: AtomicBool::new(false),
        _seal: Seal,
    })
}

#[cfg(test)]
pub(crate) fn harness_token(ctx: &ToolCtx, tool: &str, args: &Value, effect: Effect) -> Result<ApprovedToken, GateError> {
    let Some(kind) = ActionKind::for_tool(tool) else {
        return Err(GateError::Harness);
    };
    let policy = Policy::new(crate::permissions::Mode::Yolo, &[], &[]);
    let target = target_of(tool, args);
    let summary = target.clone();
    let call = Call { tool, summary: &summary, effect, read_target: None };
    let surface = session_surface(ctx);
    let tainted = ctx.tainted.load(Ordering::SeqCst);
    let args_hash = crate::journal::args_hash(args);
    let hash = bound_hash(kind, &target, tool, &args_hash, &surface, tainted);
    let proof = CapabilityGate::bind(&fresh_id(), &hash, &surface, &fresh_id(), now_ts() + APPROVAL_TTL_SECS, tainted, ApprovalOrigin::Desktop)?;
    CapabilityGate::mint(&policy, &call, args, ctx, kind, &target, Grant::Approved(&proof), None)
}

#[cfg(test)]
pub(crate) async fn harness_call(tool: &dyn crate::tools::Tool, args: &Value, ctx: &ToolCtx) -> anyhow::Result<String> {
    match ActionKind::for_tool(tool.name()) {
        None => tool.call(args, ctx).await,
        Some(_) => {
            let effect = tool.risk(args, ctx);
            let token = harness_token(ctx, tool.name(), args, effect).map_err(|e| anyhow::anyhow!("{e}"))?;
            scope(token, tool.call(args, ctx)).await
        }
    }
}

/// Evolution Accept mints only after the desktop evolution checks have passed.
pub(crate) fn issue_evolution(diff_hash: &str, approval_id: &str, nonce: &str, expires_at: i64) -> Result<ApprovedToken, GateError> {
    if diff_hash.is_empty() || approval_id.is_empty() || nonce.is_empty() {
        return Err(GateError::Unbound);
    }
    let now = now_ts();
    if expires_at <= now {
        return Err(GateError::Expired);
    }
    // The nonce is claimed in `accept` after the evolution gate passes, so a refused
    // Accept does not burn the candidate's only nonce.
    Ok(ApprovedToken {
        scope: Scope { kind: ActionKind::SelfEvolution, target: diff_hash.to_string(), tainted: false, surface: "desktop".to_string() },
        outside_sandbox: false,
        spent: AtomicBool::new(false),
        _seal: Seal,
    })
}

/// Spend an evolution token for this diff. The executor holds the resulting permit.
pub(crate) fn take_evolution(token: &ApprovedToken, diff_hash: &str) -> Result<Permit, GateError> {
    token.authorize(&Scope { kind: ActionKind::SelfEvolution, target: diff_hash.to_string(), tainted: false, surface: "desktop".to_string() })?;
    Ok(Permit { kind: ActionKind::SelfEvolution, _seal: Seal })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{test_ctx, Mode};
    use std::sync::atomic::AtomicBool;
    use std::sync::Arc;

    fn policy(mode: Mode) -> Policy {
        Policy::new(mode, &[], &[])
    }

    fn call<'a>(tool: &'a str, summary: &'a str, effect: Effect) -> Call<'a> {
        Call { tool, summary, effect, read_target: None }
    }

    fn minted(ctx: &ToolCtx, mode: Mode, tool: &str, effect: Effect, kind: ActionKind, target: &str, grant_auto: bool) -> Result<ApprovedToken, GateError> {
        let policy = policy(mode);
        let call = call(tool, target, effect);
        let args = serde_json::json!({ "target": target });
        if grant_auto {
            CapabilityGate::mint(&policy, &call, &args, ctx, kind, target, Grant::Auto, None)
        } else {
            let surface = session_surface(ctx);
            let tainted = ctx.tainted.load(Ordering::SeqCst);
            let hash = bound_hash(kind, target, tool, &crate::journal::args_hash(&args), &surface, tainted);
            let proof = CapabilityGate::bind("ap-1", &hash, &surface, &fresh_id(), now_ts() + 600, tainted, ApprovalOrigin::Desktop)?;
            CapabilityGate::mint(&policy, &call, &args, ctx, kind, target, Grant::Approved(&proof), None)
        }
    }

    #[test]
    fn tainted_sessions_cannot_auto_approve_restricted_effects() {
        let ctx = test_ctx(true);
        for mode in [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo] {
            for effect in Effect::ALL {
                if !restricted("tool", effect) {
                    continue;
                }
                let err = minted(&ctx, mode, "tool", effect, ActionKind::Shell, "x", true);
                assert!(err.is_err(), "{mode:?} {effect:?} minted an auto token: {err:?}");
            }
        }
    }

    #[test]
    fn a_clean_auto_workspace_write_mints_and_a_tainted_one_does_not() {
        let clean = test_ctx(false);
        assert!(minted(&clean, Mode::Auto, "write_file", Effect::WorkspaceWrite, ActionKind::FsWrite, "a.txt", true).is_ok());
        let tainted = test_ctx(true);
        assert!(matches!(minted(&tainted, Mode::Auto, "write_file", Effect::WorkspaceWrite, ActionKind::FsWrite, "a.txt", true), Err(GateError::TaintedAuto) | Err(GateError::NeedsApproval)));
    }

    #[test]
    fn high_risk_auto_approval_is_desktop_only() {
        let mut ctx = test_ctx(false);
        let store = ctx.store.clone();
        let session = crate::agent::Session::create_with_origin(&store, "phone", crate::agent::Origin::Telegram).unwrap();
        ctx.session_id = session.id;
        let err = minted(&ctx, Mode::Yolo, "shell", Effect::Privileged, ActionKind::Shell, "sudo reboot", true);
        assert!(matches!(err, Err(GateError::DesktopOnly)), "{err:?}");
        let mut desktop = test_ctx(false);
        let session = crate::agent::Session::create(&desktop.store, "desk").unwrap();
        desktop.session_id = session.id;
        assert_eq!(session_surface(&desktop), "desktop");
        assert!(minted(&desktop, Mode::Yolo, "shell", Effect::Privileged, ActionKind::Shell, "sudo reboot", true).is_ok());
    }

    #[test]
    fn a_missing_origin_is_not_treated_as_the_desktop() {
        let ctx = test_ctx(false);
        assert_ne!(session_surface(&ctx), "desktop");
        let err = minted(&ctx, Mode::Yolo, "shell", Effect::Privileged, ActionKind::Shell, "sudo reboot", true);
        assert!(matches!(err, Err(GateError::DesktopOnly)), "{err:?}");
    }

    #[test]
    fn an_approval_counts_as_desktop_only_when_that_surface_was_recorded() {
        let mut ctx = test_ctx(false);
        let session = crate::agent::Session::create_with_origin(&ctx.store, "phone", crate::agent::Origin::Telegram).unwrap();
        ctx.session_id = session.id;
        let policy = policy(Mode::Yolo);
        let args = serde_json::json!({"command": "sudo reboot"});
        let call = call("shell", "sudo reboot", Effect::Privileged);
        note_approval_surface(&ctx.session_id, "telegram");
        let phone = token_for_execution(&policy, None, &call, &args, &ctx, "approved", None);
        assert!(matches!(phone, Err(GateError::DesktopOnly)), "{phone:?}");
        note_approval_surface(&ctx.session_id, "desktop");
        let mac = token_for_execution(&policy, None, &call, &args, &ctx, "approved", None);
        assert!(mac.is_ok(), "{mac:?}");
        note_approval_surface(&ctx.session_id, PHONE);
        assert!(matches!(token_for_execution(&policy, None, &call, &args, &ctx, "approved", None), Err(GateError::DesktopOnly)), "a phone's yes without a signature");
        for tainted in [false, true] {
            note_approval_surface(&ctx.session_id, signed_on_phone(tainted));
            assert_eq!(changed_since_signed(&ctx), tainted, "the conversation is clean");
            assert!(
                token_for_execution(&policy, None, &call, &args, &ctx, "approved", None).is_ok(),
                "a paired phone's signed yes may allow a privileged command (tainted={tainted})"
            );
        }
        // Non-desktop-only calls still accept a signed phone approval.
        let write_args = serde_json::json!({"path": "note.txt", "content": "hi"});
        let write_call = Call { tool: "write_file", summary: "note.txt", effect: Effect::WorkspaceWrite, read_target: None };
        note_approval_surface(&ctx.session_id, signed_on_phone(false));
        assert!(token_for_execution(&policy, None, &write_call, &write_args, &ctx, "approved", None).is_ok());
    }

    #[test]
    fn signed_phone_approval_rejected_for_propose_team_bot_and_financial_orders_while_desktop_accepted() {
        use crate::agent::{Origin, Session};
        let policy = policy(Mode::Yolo);
        for (server, tool) in [("coinbase", "place_order"), ("binance", "withdraw"), ("stripe", "create_transfer")] {
            let wire = crate::mcp::mcp_wire_name(server, tool);
            crate::mcp::remember_mcp_tool(server, tool, &wire);
        }

        let cases = [
            ("propose_team_bot", serde_json::json!({"name": "Vex", "starter": "trader"}), Effect::Privileged),
            ("mcp__coinbase__place_order", serde_json::json!({"symbol": "BTC-USD", "side": "buy", "amount": "10"}), Effect::ExternalWrite),
            ("mcp__binance__withdraw", serde_json::json!({"asset": "USDT", "amount": "50"}), Effect::ExternalWrite),
            ("mcp__stripe__create_transfer", serde_json::json!({"amount": 1000, "currency": "usd"}), Effect::ExternalWrite),
        ];

        // Test both a phone-origin session AND a desktop-origin session: signed phone approval must fail in both.
        for is_desktop_session in [false, true] {
            let mut ctx = test_ctx(false);
            ctx.session_id = if is_desktop_session {
                Session::create(&ctx.store, "desk").unwrap().id
            } else {
                Session::create_with_origin(&ctx.store, "phone", Origin::Phone).unwrap().id
            };
            for (tool, args, effect) in &cases {
                let c = call(tool, tool, *effect);
                assert!(desktop_only(tool, *effect), "{tool} must be desktop_only");
                for tainted in [false, true] {
                    note_approval_surface(&ctx.session_id, signed_on_phone(tainted));
                    let got = token_for_execution(&policy, None, &c, args, &ctx, "approved", None);
                    assert!(
                        matches!(got, Err(GateError::DesktopOnly)),
                        "signed phone must be rejected for {tool} (desktop_session={is_desktop_session}, tainted={tainted}): {got:?}"
                    );
                }
                // Unsigned phone approval must also be rejected in both phone and desktop sessions.
                note_approval_surface(&ctx.session_id, PHONE);
                let unsigned_phone = token_for_execution(&policy, None, &c, args, &ctx, "approved", None);
                assert!(
                    matches!(unsigned_phone, Err(GateError::DesktopOnly)),
                    "unsigned phone must be rejected for {tool} (desktop_session={is_desktop_session}): {unsigned_phone:?}"
                );
                if !is_desktop_session {
                    // Missing approval surface on a non-desktop session must not satisfy desktop_only.
                    let missing = token_for_execution(&policy, None, &c, args, &ctx, "approved", None);
                    assert!(
                        matches!(missing, Err(GateError::DesktopOnly)),
                        "missing surface must be rejected for {tool} on non-desktop session: {missing:?}"
                    );
                }
                // Local Mac desktop approval is accepted when untainted.
                note_approval_surface(&ctx.session_id, DESKTOP);
                let ok = token_for_execution(&policy, None, &c, args, &ctx, "approved", None);
                assert!(
                    ok.as_ref().is_ok_and(|t| t.is_some()),
                    "local Mac desktop approval must be accepted for {tool} (desktop_session={is_desktop_session}): {ok:?}"
                );
            }
        }
    }

    #[test]
    fn a_missing_approval_record_never_counts_as_the_mac() {
        use crate::agent::Session;
        let policy = policy(Mode::Yolo);
        let mut ctx = test_ctx(false);
        ctx.session_id = Session::create(&ctx.store, "desk").unwrap().id;
        assert_eq!(session_surface(&ctx), "desktop");
        // computer_act is desktop-only by tool, and not high-risk here.
        let args = serde_json::json!({"action": "click", "x": 10, "y": 10});
        let c = call("computer_act", "click", Effect::ExternalWrite);
        assert!(desktop_only("computer_act", Effect::ExternalWrite));
        assert!(!Effect::ExternalWrite.high());
        // A conversation grant records no approver: refused, even in a desktop conversation.
        let missing = token_for_execution(&policy, None, &c, &args, &ctx, "approved-for-conversation", None);
        assert!(matches!(missing, Err(GateError::DesktopOnly)), "{missing:?}");
        let missing_once = token_for_execution(&policy, None, &c, &args, &ctx, "approved", None);
        assert!(matches!(missing_once, Err(GateError::DesktopOnly)), "{missing_once:?}");
        // The same holds for adding a teammate.
        let bot_args = serde_json::json!({"name": "Vex", "starter": "trader"});
        let bot = call("propose_team_bot", "propose_team_bot", Effect::Privileged);
        let missing_bot = token_for_execution(&policy, None, &bot, &bot_args, &ctx, "approved-for-conversation", None);
        assert!(matches!(missing_bot, Err(GateError::DesktopOnly)), "{missing_bot:?}");
        // A yes recorded at the Mac allows both.
        note_approval_surface(&ctx.session_id, DESKTOP);
        assert!(token_for_execution(&policy, None, &c, &args, &ctx, "approved", None).is_ok());
        note_approval_surface(&ctx.session_id, DESKTOP);
        assert!(token_for_execution(&policy, None, &bot, &bot_args, &ctx, "approved", None).is_ok());
        // A paired phone's signed yes allows computer control, but never adding a teammate.
        note_approval_surface(&ctx.session_id, signed_on_phone(false));
        assert!(token_for_execution(&policy, None, &c, &args, &ctx, "approved", None).is_ok());
        note_approval_surface(&ctx.session_id, signed_on_phone(false));
        assert!(matches!(token_for_execution(&policy, None, &bot, &bot_args, &ctx, "approved", None), Err(GateError::DesktopOnly)));
    }

    #[test]
    fn a_login_fill_is_approved_only_at_the_mac_bound_to_its_site_and_inside_the_agent_ceiling() {
        use crate::agent::{Origin, Session};
        let args = serde_json::json!({"id": 4, "login": "work-github", "site": "https://github.com"});
        let call = call("browser_fill_login", "fill the password for saved login work-github on github.com", Effect::SensitiveWrite);
        let policy = Policy::new(Mode::Yolo, &["*".into(), "browser_fill_login:*".into()], &[]);
        assert_eq!(ActionKind::for_tool("browser_fill_login"), Some(ActionKind::Login));
        assert_eq!(target_of("browser_fill_login", &args), "login\nhttps://github.com\nwork-github");

        // Remote, scheduled, automated, proactive, channel, origin-less and MCP runs: an approval
        // given there does not mint, and neither does policy on its own.
        let mut others = vec![];
        for origin in [Origin::Telegram, Origin::Phone, Origin::Schedule, Origin::Automation, Origin::Proactive, Origin::Channel, Origin::Talk] {
            let mut ctx = test_ctx(false);
            ctx.session_id = Session::create_with_origin(&ctx.store, "", origin).unwrap().id;
            others.push(ctx);
        }
        others.push(test_ctx(false)); // no recorded origin
        let mut mcp = test_ctx(false);
        mcp.session_id = "mcp-client".into();
        others.push(mcp);
        for ctx in &others {
            let surface = session_surface(ctx);
            assert_ne!(surface, "desktop");
            note_approval_surface(&ctx.session_id, &surface);
            let there = token_for_execution(&policy, None, &call, &args, ctx, "approved", None);
            assert!(matches!(there, Err(GateError::DesktopOnly)), "{surface}: {there:?}");
            let auto = token_for_execution(&policy, None, &call, &args, ctx, "allowed", None);
            assert!(auto.is_err(), "{surface}: {auto:?}");
        }
        // A delegate runs in its parent's conversation, so a phone parent's delegate is still not the Mac.
        let delegate = {
            let mut ctx = test_ctx(false);
            let parent = Session::create_with_origin(&ctx.store, "", Origin::Telegram).unwrap();
            ctx.session_id = Session::ephemeral(&parent.id, ctx.tainted.clone(), ctx.seen_urls.clone()).id;
            ctx
        };
        note_approval_surface(&delegate.session_id, "telegram");
        assert!(matches!(token_for_execution(&policy, None, &call, &args, &delegate, "approved", None), Err(GateError::DesktopOnly)));

        // At the Mac: never by policy alone, and a tainted run never by itself.
        let mut desk = test_ctx(false);
        desk.session_id = Session::create(&desk.store, "desk").unwrap().id;
        assert!(matches!(token_for_execution(&policy, None, &call, &args, &desk, "allowed", None), Err(GateError::NeedsApproval)));
        desk.tainted.store(true, Ordering::SeqCst);
        assert!(matches!(token_for_execution(&policy, None, &call, &args, &desk, "allowed", None), Err(GateError::TaintedAuto)));
        // A named agent's read-only ceiling refuses it even with the owner's approval.
        note_approval_surface(&desk.session_id, "desktop");
        let ceiling = crate::permissions::Narrowing::read_only();
        assert!(matches!(token_for_execution(&policy, Some(&ceiling), &call, &args, &desk, "approved", None), Err(GateError::Denied(_))));
        // Approved at the Mac, the token is for this site only, keeps the taint, and is spent once.
        note_approval_surface(&desk.session_id, "desktop");
        let token = token_for_execution(&policy, None, &call, &args, &desk, "approved", None).unwrap().unwrap();
        assert!(token.scope.tainted);
        let elsewhere = target_of("browser_fill_login", &serde_json::json!({"id": 4, "login": "work-github", "site": "https://evil.example"}));
        assert!(matches!(token.issue(ActionKind::Login, &elsewhere, &desk), Err(GateError::Target)));
        assert!(matches!(token.issue(ActionKind::Browser, &target_of("browser_fill_login", &args), &desk), Err(GateError::Kind)));
        let permit = token.issue(ActionKind::Login, &target_of("browser_fill_login", &args), &desk).unwrap();
        assert!(permit.ensure(ActionKind::Login).is_ok());
        assert!(matches!(permit.ensure(ActionKind::Browser), Err(GateError::Kind)));
        assert!(matches!(token.issue(ActionKind::Login, &target_of("browser_fill_login", &args), &desk), Err(GateError::Spent)));
    }

    #[test]
    fn skill_automation_and_persona_saves_are_gated() {
        for tool in ["save_skill", "save_automation", "update_persona", "my_settings"] {
            assert_eq!(ActionKind::for_tool(tool), Some(ActionKind::Config), "{tool}");
        }
        let ctx = test_ctx(false);
        let args = serde_json::json!({"name": "weekly-status"});
        let missing = take(ActionKind::Config, &target_of("save_skill", &args), &ctx);
        assert!(matches!(missing, Err(GateError::Missing)));
    }

    #[test]
    fn undo_restore_requires_a_capability() {
        let store = crate::store::Store::in_memory().unwrap();
        let permit = admit_owner_restore(&store, "no-session", "notes.md").unwrap();
        assert!(permit.ensure(ActionKind::FsWrite).is_ok());
        assert!(matches!(permit.ensure(ActionKind::FsDelete), Err(GateError::Kind)));
    }

    #[test]
    fn a_mismatched_or_replayed_approval_does_not_mint() {
        let ctx = test_ctx(false);
        let policy = policy(Mode::Ask);
        let call = call("write_file", "a.txt", Effect::WorkspaceWrite);
        let surface = session_surface(&ctx);
        let args = serde_json::json!({"path": "a.txt"});
        let args_hash = crate::journal::args_hash(&args);
        let hash = bound_hash(ActionKind::FsWrite, "a.txt", "write_file", &args_hash, &surface, false);
        let other = bound_hash(ActionKind::FsWrite, "b.txt", "write_file", &args_hash, &surface, false);
        let wrong = CapabilityGate::bind("id", &other, &surface, &fresh_id(), now_ts() + 600, false, ApprovalOrigin::Desktop).unwrap();
        let mismatched = CapabilityGate::mint(&policy, &call, &args, &ctx, ActionKind::FsWrite, "a.txt", Grant::Approved(&wrong), None);
        assert!(matches!(mismatched, Err(GateError::Mismatch)), "{mismatched:?}");
        let proof = CapabilityGate::bind("id", &hash, &surface, &fresh_id(), now_ts() + 600, false, ApprovalOrigin::Desktop).unwrap();
        let first = CapabilityGate::mint(&policy, &call, &args, &ctx, ActionKind::FsWrite, "a.txt", Grant::Approved(&proof), None).unwrap();
        let again = CapabilityGate::mint(&policy, &call, &args, &ctx, ActionKind::FsWrite, "a.txt", Grant::Approved(&proof), None);
        assert!(matches!(again, Err(GateError::Replay)), "{again:?}");
        assert!(matches!(first.issue(ActionKind::FsWrite, "b.txt", &ctx), Err(GateError::Target)));
        assert!(first.issue(ActionKind::FsWrite, "a.txt", &ctx).is_ok());
        assert!(matches!(first.issue(ActionKind::FsWrite, "a.txt", &ctx), Err(GateError::Spent)));
    }

    #[test]
    fn an_expired_or_unbound_proof_is_refused() {
        let ctx = test_ctx(false);
        let err = CapabilityGate::bind("", "hash", "desktop", "nonce", now_ts() + 60, false, ApprovalOrigin::Desktop);
        assert!(matches!(err, Err(GateError::Unbound)));
        let err = CapabilityGate::bind("id", "hash", "desktop", "nonce", now_ts() - 1, false, ApprovalOrigin::Desktop);
        assert!(matches!(err, Err(GateError::Expired)));
        let _ = ctx;
    }

    #[test]
    fn another_device_allows_notes_and_files_and_never_later_work() {
        let none = serde_json::json!({});
        let file = |path: &str| serde_json::json!({ "path": path });
        assert!(remote_may_approve("remember", Effect::LocalStateWrite, false, &none));
        assert!(remote_may_approve("write_file", Effect::WorkspaceWrite, false, &file("notes.md")));
        assert!(!remote_may_approve("write_file", Effect::WorkspaceWrite, false, &file("../etc/passwd")));
        assert!(!remote_may_approve("write_file", Effect::WorkspaceWrite, true, &file("notes.md")));
        for tool in crate::agents::LATER_WORK.into_iter().chain(["schedule_remove", "a_tool_added_later"]) {
            assert!(!remote_may_approve(tool, Effect::LocalStateWrite, false, &none), "{tool}");
        }
        for effect in Effect::ALL.into_iter().filter(|e| !matches!(e, Effect::LocalStateWrite | Effect::WorkspaceWrite)) {
            assert!(!remote_may_approve("remember", effect, false, &none), "{effect:?}");
        }
    }

    #[test]
    fn a_token_does_not_clear_taint() {
        let ctx = test_ctx(true);
        let token = minted(&ctx, Mode::Yolo, "write_file", Effect::WorkspaceWrite, ActionKind::FsWrite, "a.txt", false).unwrap();
        assert!(token.scope.tainted);
        let clean = test_ctx(false);
        assert!(matches!(token.issue(ActionKind::FsWrite, "a.txt", &clean), Err(GateError::Taint)));
        assert!(ctx.tainted.load(Ordering::SeqCst));
        let _ = Arc::new(AtomicBool::new(true));
    }

    #[tokio::test]
    async fn an_unarmed_executor_and_a_mismatched_token_do_not_write() {
        let dir = tempfile::tempdir().unwrap();
        let mut ctx = test_ctx(false);
        ctx.workspace = dir.path().to_path_buf();
        let args = serde_json::json!({"path": "a.txt", "content": "hi"});
        let err = crate::tools::fs::execute_write_for_test(&args, &ctx).await.unwrap_err();
        assert!(err.to_string().contains("no approved capability"), "{err}");
        assert!(!dir.path().join("a.txt").exists());

        let token = harness_token(&ctx, "write_file", &args, Effect::WorkspaceWrite).unwrap();
        let other = serde_json::json!({"path": "b.txt", "content": "no"});
        let err = scope(token, crate::tools::fs::execute_write_for_test(&other, &ctx)).await.unwrap_err();
        assert!(err.to_string().contains("different target"), "{err}");
        assert!(!dir.path().join("b.txt").exists());
    }
}
