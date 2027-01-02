//! Staged trust, shadow only.
//!
//! Classes of permission requests are proposed from the owner's own answers. A class is
//! proposed only after three untainted approvals and no denial. The owner seals each class
//! by hand. A sealed class would, in a later version, let a matching request through; this
//! version only records what that later version would have done. The real approval path is
//! unchanged.
//!
//! Tier 2 work (novel egress, deletions, irreversible effects, payments, sends) cannot be
//! built into a [`AutoClass`]. Untrusted content never creates or widens a class.

use crate::permissions::{Approval, ApprovalRequest, Effect};
use crate::store::Store;
use crate::util::now_ts;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

/// Distinct untainted approvals a class needs before it is proposed.
pub const MIN_APPROVALS: u32 = 3;
/// Unattended uses allowed between two passing checkpoints.
pub const STREAK_LIMIT: u32 = 5;
/// Unattended uses allowed in total. A checkpoint does not reset this.
pub const LIFETIME_LIMIT: u32 = 20;

/// Why a call is Tier 2. These never become an [`AutoEffect`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Tier2 {
    NovelEgress,
    Deletion,
    Irreversible,
    Money,
    Send,
}

/// Effects a sealed class may cover. There is no Tier 2 variant, so a class of that kind
/// cannot be named.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AutoEffect {
    LocalRead,
    LocalStateWrite,
    WorkspaceWrite,
    SensitiveRead,
    ProcessExec,
    NetworkRead,
    OutsideRead,
}

impl AutoEffect {
    /// Build from a real call, or refuse with the Tier 2 reason.
    pub fn from_call(tool: &str, effect: Effect, args: &Value) -> Result<Self, Tier2> {
        if let Some(why) = tier2_of(tool, effect, args) {
            return Err(why);
        }
        Ok(match effect {
            Effect::LocalRead => AutoEffect::LocalRead,
            Effect::LocalStateWrite => AutoEffect::LocalStateWrite,
            Effect::WorkspaceWrite => AutoEffect::WorkspaceWrite,
            Effect::SensitiveRead => AutoEffect::SensitiveRead,
            Effect::ProcessExec => AutoEffect::ProcessExec,
            Effect::NetworkRead => AutoEffect::NetworkRead,
            Effect::OutsideRead => AutoEffect::OutsideRead,
            Effect::SensitiveWrite
            | Effect::NetworkEgress
            | Effect::ExternalWrite
            | Effect::Privileged
            | Effect::Refused
            | Effect::Forbidden => {
                return Err(Tier2::Irreversible);
            }
        })
    }

    pub fn tier(self) -> u8 {
        match self {
            AutoEffect::LocalRead | AutoEffect::NetworkRead => 0,
            AutoEffect::LocalStateWrite
            | AutoEffect::WorkspaceWrite
            | AutoEffect::SensitiveRead
            | AutoEffect::ProcessExec
            | AutoEffect::OutsideRead => 1,
        }
    }
}

/// A class the owner may seal. Construction goes through [`AutoClass::try_new`], which
/// refuses Tier 2.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AutoClass {
    pub id: String,
    pub tool: String,
    pub shape: String,
    pub effect: AutoEffect,
    pub sealed: bool,
    pub denied: bool,
    pub streak: u32,
    pub lifetime: u32,
    pub sealed_at: Option<i64>,
}

impl AutoClass {
    pub fn try_new(tool: &str, args: &Value, effect: Effect) -> Result<Self, Tier2> {
        let auto = AutoEffect::from_call(tool, effect, args)?;
        let shape = args_shape(args);
        Ok(AutoClass {
            id: class_id(tool, &shape),
            tool: tool.to_string(),
            shape,
            effect: auto,
            sealed: false,
            denied: false,
            streak: 0,
            lifetime: 0,
            sealed_at: None,
        })
    }

    pub fn expired(&self) -> bool {
        self.lifetime >= LIFETIME_LIMIT || (self.effect.tier() > 0 && self.streak >= STREAK_LIMIT)
    }

    fn record_use(&mut self) {
        if self.effect.tier() == 0 {
            return;
        }
        self.streak = self.streak.saturating_add(1);
        self.lifetime = self.lifetime.saturating_add(1);
    }
}

/// What the shadow would have done, beside the owner's real answer.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ShadowNote {
    pub at: i64,
    pub session_id: String,
    pub tool: String,
    pub class_id: String,
    pub owner_approved: bool,
    pub would_auto_approve: bool,
    pub reason: String,
    pub tainted: bool,
}

/// Agreement over a chosen window. `denied_but_shadow_approved` is the list that should stay empty.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AgreementReport {
    pub from: i64,
    pub to: i64,
    pub compared: u32,
    pub agreed: u32,
    pub rate: f64,
    pub denied_but_shadow_approved: Vec<ShadowNote>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Proposal {
    pub class: AutoClass,
    pub approvals: u32,
    pub denials: u32,
}

/// The type structure of a JSON value, independent of values and key order.
pub fn args_shape(v: &Value) -> String {
    match v {
        Value::Null => "null".into(),
        Value::Bool(_) => "bool".into(),
        Value::Number(_) => "number".into(),
        Value::String(_) => "string".into(),
        Value::Array(items) => {
            let mut parts: Vec<String> = items.iter().map(args_shape).collect();
            parts.sort();
            parts.dedup();
            format!("[{}]", parts.join(","))
        }
        Value::Object(map) => {
            let mut parts: Vec<String> = map
                .iter()
                .map(|(k, v)| {
                    format!(
                        "{}:{}",
                        serde_json::to_string(k).unwrap_or_else(|_| "\"\"".into()),
                        args_shape(v)
                    )
                })
                .collect();
            parts.sort();
            format!("{{{}}}", parts.join(","))
        }
    }
}

pub fn class_id(tool: &str, shape: &str) -> String {
    crate::util::sha256_hex(format!("{tool}\n{shape}").as_bytes())[..16].to_string()
}

fn tier2_of(tool: &str, effect: Effect, args: &Value) -> Option<Tier2> {
    if pays(tool, effect) {
        return Some(Tier2::Money);
    }
    if sends(tool, effect) {
        return Some(Tier2::Send);
    }
    if deletes(tool, args) {
        return Some(Tier2::Deletion);
    }
    match effect {
        Effect::NetworkEgress => Some(Tier2::NovelEgress),
        Effect::ExternalWrite => Some(Tier2::Send),
        Effect::Privileged | Effect::SensitiveWrite | Effect::Refused | Effect::Forbidden => {
            Some(Tier2::Irreversible)
        }
        _ => None,
    }
}

fn pays(tool: &str, effect: Effect) -> bool {
    crate::mcp::is_financial_order_tool(tool)
        || (matches!(effect, Effect::SensitiveWrite | Effect::Privileged)
            && matches!(tool, "browser_click" | "computer_act"))
}

fn sends(tool: &str, effect: Effect) -> bool {
    matches!(effect, Effect::ExternalWrite)
        || matches!(
            tool,
            "draft_email"
                | "send_email"
                | "slack_send"
                | "discord_send"
                | "teams_send"
                | "telegram_send"
        )
}

fn deletes(tool: &str, args: &Value) -> bool {
    if matches!(
        tool,
        "forget" | "delete_file" | "task_delete" | "schedule_remove"
    ) {
        return true;
    }
    if tool == "shell" || tool == crate::computers::TOOL {
        let cmd = args
            .get("command")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_ascii_lowercase();
        return cmd
            .split_whitespace()
            .next()
            .is_some_and(|w| matches!(w, "rm" | "rmdir" | "unlink" | "del"));
    }
    false
}

fn owner_approved_decision(decision: &str) -> bool {
    matches!(
        decision,
        "approved"
            | "approved-always"
            | "approved-for-conversation"
            | "approved-later"
            | "approved-credential"
    )
}

fn owner_denied_decision(decision: &str) -> bool {
    matches!(decision, "denied-by-user" | "denied-credential")
}

fn request_tainted(store: &Store, session_id: &str, flagged: bool) -> bool {
    flagged || store.kv_get(&format!("tainted:{session_id}")).is_some()
}

/// History used to propose classes. Tainted approvals never count toward creating or widening.
/// Any denial, tainted or not, blocks the class.
pub fn proposals(store: &Store) -> Result<Vec<Proposal>> {
    let mut clusters: BTreeMap<String, Cluster> = BTreeMap::new();
    for (i, row) in store.audit_log(10_000)?.into_iter().enumerate() {
        let Ok(args) = serde_json::from_str::<Value>(&row.args) else {
            continue;
        };
        let Ok(effect) = effect_from_label_or_call(&row.tool, &args) else {
            continue;
        };
        note(
            &mut clusters,
            HistoryRow {
                tool: &row.tool,
                args: &args,
                effect,
                approved: owner_approved_decision(&row.decision),
                denied: owner_denied_decision(&row.decision),
                tainted: row.tainted,
                id: format!("audit:{i}:{}", row.ts),
            },
        );
    }
    for row in store.approval_history()? {
        let Ok(args) = serde_json::from_str::<Value>(&row.args) else {
            continue;
        };
        let Some(effect) = Effect::ALL.into_iter().find(|e| e.label() == row.risk) else {
            continue;
        };
        let approved = matches!(row.status.as_str(), "approved" | "failed");
        let denied = row.status == "dismissed";
        note(
            &mut clusters,
            HistoryRow {
                tool: &row.tool,
                args: &args,
                effect,
                approved,
                denied,
                tainted: row.tainted,
                id: format!("parked:{}", row.id),
            },
        );
    }
    let mut out = Vec::new();
    for cluster in clusters.into_values() {
        if cluster.denials > 0 || cluster.approvals.len() < MIN_APPROVALS as usize {
            continue;
        }
        let Ok(mut class) = AutoClass::try_new(&cluster.tool, &cluster.sample, cluster.effect)
        else {
            continue;
        };
        if let Some(saved) = load_class(store, &class.id)? {
            class = saved;
        }
        out.push(Proposal {
            class,
            approvals: cluster.approvals.len() as u32,
            denials: cluster.denials,
        });
    }
    Ok(out)
}

struct Cluster {
    tool: String,
    sample: Value,
    effect: Effect,
    approvals: BTreeSet<String>,
    denials: u32,
}

struct HistoryRow<'a> {
    tool: &'a str,
    args: &'a Value,
    effect: Effect,
    approved: bool,
    denied: bool,
    tainted: bool,
    id: String,
}

fn note(clusters: &mut BTreeMap<String, Cluster>, row: HistoryRow<'_>) {
    if AutoEffect::from_call(row.tool, row.effect, row.args).is_err() {
        return;
    }
    let shape = args_shape(row.args);
    let key = class_id(row.tool, &shape);
    let cluster = clusters.entry(key).or_insert_with(|| Cluster {
        tool: row.tool.to_string(),
        sample: row.args.clone(),
        effect: row.effect,
        approvals: BTreeSet::new(),
        denials: 0,
    });
    if row.denied {
        cluster.denials = cluster.denials.saturating_add(1);
        return;
    }
    // Untrusted answers never add to the count that creates or widens a class.
    if row.approved && !row.tainted {
        cluster.approvals.insert(row.id);
    }
}

fn effect_from_label_or_call(tool: &str, args: &Value) -> Result<Effect, ()> {
    // Audit rows do not store the effect. Infer a conservative one from the tool and arguments
    // so history can still cluster; a call that would be Tier 2 is dropped in `note`.
    let _ = args;
    Ok(match tool {
        "read_file" | "list_dir" | "search_files" | "find_files" => Effect::LocalRead,
        "write_file" | "edit_file" | "create_document" | "create_slides" => Effect::WorkspaceWrite,
        "shell" => Effect::ProcessExec,
        "web_fetch" | "web_search" => Effect::NetworkRead,
        "task_add" | "remember" => Effect::LocalStateWrite,
        "forget" => Effect::Privileged,
        "draft_email" => Effect::ExternalWrite,
        other if other.starts_with("mcp__") => Effect::ExternalWrite,
        _ => Effect::WorkspaceWrite,
    })
}

fn load_class(store: &Store, id: &str) -> Result<Option<AutoClass>> {
    Ok(store
        .staged_trust_class(id)?
        .and_then(|t| serde_json::from_str(&t).ok()))
}

fn save_class(store: &Store, class: &AutoClass) -> Result<()> {
    store.staged_trust_put_class(&class.id, &serde_json::to_string(class)?)
}

/// Seal a proposed class. Nothing is sealed unless the owner asks, and a class that is not
/// proposed (too few approvals, a denial, or Tier 2) is refused.
pub fn seal(store: &Store, id: &str) -> Result<AutoClass> {
    let proposed = proposals(store)?;
    let Some(found) = proposed.into_iter().find(|p| p.class.id == id) else {
        bail!("That class is not proposed.");
    };
    if found.class.denied {
        bail!("That class is not proposed.");
    }
    let mut class = found.class;
    class.sealed = true;
    class.sealed_at = Some(now_ts());
    save_class(store, &class)?;
    Ok(class)
}

pub fn classes(store: &Store) -> Result<Vec<AutoClass>> {
    let mut out: Vec<AutoClass> = store
        .staged_trust_classes()?
        .into_iter()
        .filter_map(|(_, json)| serde_json::from_str(&json).ok())
        .collect();
    out.sort_by(|a, b| a.id.cmp(&b.id));
    Ok(out)
}

/// What the shadow would do for this request, from sealed classes as they stand now.
pub fn shadow_of(
    store: &Store,
    tool: &str,
    args: &Value,
    effect: Effect,
    tainted: bool,
) -> (bool, String, String) {
    let shape = args_shape(args);
    let id = class_id(tool, &shape);
    if tainted {
        return (false, id, "outside content is involved".into());
    }
    let Ok(auto) = AutoClass::try_new(tool, args, effect) else {
        return (false, id, "this kind of action is never automatic".into());
    };
    let Ok(Some(saved)) = load_class(store, &auto.id) else {
        return (false, id, "the class is not sealed".into());
    };
    if !saved.sealed {
        return (false, saved.id, "the class is not sealed".into());
    }
    if saved.denied {
        return (false, saved.id, "the class has a denial".into());
    }
    if saved.expired() {
        return (false, saved.id, "the class has expired".into());
    }
    (true, saved.id, "sealed class is in force".into())
}

fn owner_said_yes(answer: &Approval) -> bool {
    !matches!(answer, Approval::Deny(_))
}

/// Record the shadow beside a live answer. Errors are swallowed: the real decision has already
/// been made and must not change.
pub fn observe_live(store: &Store, req: &ApprovalRequest, answer: &Approval) {
    let _ = observe(
        store,
        &req.session_id,
        &req.tool,
        &req.args,
        req.risk,
        req.tainted,
        owner_said_yes(answer),
    );
}

/// Record the shadow beside a parked answer.
pub fn observe_parked(store: &Store, parked: &crate::store::ParkedApproval, owner_approved: bool) {
    let args = serde_json::from_str(&parked.args).unwrap_or(Value::Null);
    let effect = Effect::ALL
        .into_iter()
        .find(|e| e.label() == parked.risk)
        .unwrap_or(Effect::Privileged);
    let _ = observe(
        store,
        &parked.session_id,
        &parked.tool,
        &args,
        effect,
        parked.tainted,
        owner_approved,
    );
}

fn observe(
    store: &Store,
    session_id: &str,
    tool: &str,
    args: &Value,
    effect: Effect,
    tainted_flag: bool,
    owner_approved: bool,
) -> Result<()> {
    let tainted = request_tainted(store, session_id, tainted_flag);
    let (would, class_id, reason) = shadow_of(store, tool, args, effect, tainted);
    // The watch note does not count as an unattended use. Only a real unattended
    // auto-approval, which this version never performs, may move the caps.
    if !owner_approved {
        if let Some(mut class) = load_class(store, &class_id)? {
            class.denied = true;
            class.sealed = false;
            save_class(store, &class)?;
        }
    }
    let note = ShadowNote {
        at: now_ts(),
        session_id: session_id.to_string(),
        tool: tool.to_string(),
        class_id,
        owner_approved,
        would_auto_approve: would,
        reason,
        tainted,
    };
    store.staged_trust_append_shadow(&serde_json::to_string(&note)?)
}

/// Count one real unattended auto-approval. This version never calls it from the
/// approval path; tests use it for the expiry caps.
pub fn record_unattended_use(store: &Store, id: &str) -> Result<()> {
    let Some(mut class) = load_class(store, id)? else {
        bail!("That class is not sealed.");
    };
    if !class.sealed || class.denied || class.expired() {
        bail!("That class is not in force.");
    }
    class.record_use();
    save_class(store, &class)
}

/// A passing checkpoint resets every sealed class's streak. Lifetime counts stay.
pub fn checkpoint_passed(store: &Store) {
    let Ok(rows) = store.staged_trust_classes() else {
        return;
    };
    for (_, json) in rows {
        let Ok(mut class) = serde_json::from_str::<AutoClass>(&json) else {
            continue;
        };
        class.streak = 0;
        let _ = save_class(store, &class);
    }
}

pub fn report(store: &Store, from: i64, to: i64) -> Result<AgreementReport> {
    let mut compared = 0u32;
    let mut agreed = 0u32;
    let mut denied_but_shadow_approved = Vec::new();
    for json in store.staged_trust_shadows()? {
        let Ok(note) = serde_json::from_str::<ShadowNote>(&json) else {
            continue;
        };
        if note.at < from || note.at > to {
            continue;
        }
        compared += 1;
        let shadow_yes = note.would_auto_approve;
        if shadow_yes == note.owner_approved {
            agreed += 1;
        }
        if !note.owner_approved && note.would_auto_approve {
            denied_but_shadow_approved.push(note);
        }
    }
    let rate = if compared == 0 {
        0.0
    } else {
        agreed as f64 / compared as f64
    };
    Ok(AgreementReport {
        from,
        to,
        compared,
        agreed,
        rate,
        denied_but_shadow_approved,
    })
}

pub fn report_since(store: &Store, since: i64) -> Result<AgreementReport> {
    report(store, since, now_ts())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{Approval, Approver};
    use async_trait::async_trait;
    use serde_json::json;

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    fn write_args(n: u8) -> Value {
        json!({"path": format!("n{n}.txt"), "content": "x"})
    }

    fn seed_approvals(store: &Store, n: u8, tainted: bool) {
        for i in 0..n {
            store.audit_row(&crate::store::AuditRow {
                session_id: "s",
                tool: "write_file",
                args: &write_args(i).to_string(),
                decision: "approved",
                result: "wrote",
                tainted,
                ..Default::default()
            });
        }
    }

    fn seed_denial(store: &Store) {
        store.audit_row(&crate::store::AuditRow {
            session_id: "s",
            tool: "write_file",
            args: &write_args(9).to_string(),
            decision: "denied-by-user",
            result: "no",
            tainted: false,
            ..Default::default()
        });
    }

    #[test]
    fn three_approvals_and_no_denial_propose_a_class() {
        let s = store();
        seed_approvals(&s, 2, false);
        assert!(
            proposals(&s).unwrap().is_empty(),
            "two approvals are not enough"
        );
        seed_approvals(&s, 1, false);
        let p = proposals(&s).unwrap();
        assert_eq!(p.len(), 1);
        assert_eq!(p[0].approvals, 3);
        assert_eq!(p[0].denials, 0);
        assert!(!p[0].class.sealed, "nothing is sealed automatically");
    }

    #[test]
    fn a_denial_blocks_the_class_forever() {
        let s = store();
        seed_approvals(&s, 5, false);
        seed_denial(&s);
        assert!(proposals(&s).unwrap().is_empty());
        seed_approvals(&s, 8, false);
        assert!(
            proposals(&s).unwrap().is_empty(),
            "later approvals do not reopen a denied class"
        );
    }

    #[test]
    fn tier2_cannot_be_built() {
        let args = json!({"url": "https://example.test"});
        assert_eq!(
            AutoClass::try_new("web_fetch", &args, Effect::NetworkEgress).unwrap_err(),
            Tier2::NovelEgress
        );
        assert_eq!(
            AutoClass::try_new("forget", &json!({"id": 1}), Effect::Privileged).unwrap_err(),
            Tier2::Deletion
        );
        assert_eq!(
            AutoClass::try_new(
                "shell",
                &json!({"command": "rm notes.txt"}),
                Effect::ProcessExec
            )
            .unwrap_err(),
            Tier2::Deletion
        );
        assert_eq!(
            AutoClass::try_new(
                "draft_email",
                &json!({"to": "a@b.c"}),
                Effect::ExternalWrite
            )
            .unwrap_err(),
            Tier2::Send
        );
        assert_eq!(
            AutoClass::try_new(
                "browser_click",
                &json!({"selector": "buy"}),
                Effect::Privileged
            )
            .unwrap_err(),
            Tier2::Money
        );
        assert!(AutoClass::try_new("write_file", &write_args(1), Effect::WorkspaceWrite).is_ok());
    }

    #[test]
    fn seal_is_required_and_never_automatic() {
        let s = store();
        seed_approvals(&s, 3, false);
        let id = proposals(&s).unwrap()[0].class.id.clone();
        let args = write_args(1);
        let (would, _, reason) = shadow_of(&s, "write_file", &args, Effect::WorkspaceWrite, false);
        assert!(!would, "{reason}");
        assert!(reason.contains("not sealed"));
        let sealed = seal(&s, &id).unwrap();
        assert!(sealed.sealed);
        let (would, _, _) = shadow_of(&s, "write_file", &args, Effect::WorkspaceWrite, false);
        assert!(would);
        assert!(seal(&s, "no-such").is_err());
    }

    #[test]
    fn shadow_would_approves_leave_usage_counters_unchanged() {
        let s = store();
        seed_approvals(&s, 3, false);
        let id = proposals(&s).unwrap()[0].class.id.clone();
        seal(&s, &id).unwrap();
        let args = write_args(1);
        for _ in 0..(LIFETIME_LIMIT + STREAK_LIMIT) {
            observe(
                &s,
                "s",
                "write_file",
                &args,
                Effect::WorkspaceWrite,
                false,
                true,
            )
            .unwrap();
        }
        let saved = load_class(&s, &id).unwrap().unwrap();
        assert_eq!((saved.streak, saved.lifetime), (0, 0));
        assert!(saved.sealed);
        assert!(!saved.expired());
        let (would, _, reason) = shadow_of(&s, "write_file", &args, Effect::WorkspaceWrite, false);
        assert!(would, "{reason}");
    }

    #[test]
    fn agreement_report_stays_stable_across_repeated_shadow_hits() {
        let s = store();
        seed_approvals(&s, 3, false);
        let id = proposals(&s).unwrap()[0].class.id.clone();
        seal(&s, &id).unwrap();
        let args = write_args(1);
        for _ in 0..12 {
            observe(
                &s,
                "s",
                "write_file",
                &args,
                Effect::WorkspaceWrite,
                false,
                true,
            )
            .unwrap();
        }
        let first = report(&s, 0, now_ts() + 10).unwrap();
        for _ in 0..12 {
            observe(
                &s,
                "s",
                "write_file",
                &args,
                Effect::WorkspaceWrite,
                false,
                true,
            )
            .unwrap();
        }
        let second = report(&s, 0, now_ts() + 10).unwrap();
        assert_eq!(first.compared, 12);
        assert_eq!(first.agreed, 12);
        assert!((first.rate - 1.0).abs() < 1e-9);
        assert!(first.denied_but_shadow_approved.is_empty());
        assert_eq!(second.compared, 24);
        assert_eq!(second.agreed, 24);
        assert!((second.rate - 1.0).abs() < 1e-9);
        assert!(second.denied_but_shadow_approved.is_empty());
        let notes: Vec<ShadowNote> = s
            .staged_trust_shadows()
            .unwrap()
            .into_iter()
            .filter_map(|t| serde_json::from_str(&t).ok())
            .collect();
        assert!(notes.iter().all(|n| n.would_auto_approve));
    }

    #[test]
    fn expiry_by_unattended_uses_and_lifetime_cap() {
        let s = store();
        seed_approvals(&s, 3, false);
        let id = proposals(&s).unwrap()[0].class.id.clone();
        seal(&s, &id).unwrap();
        let args = write_args(1);
        for _ in 0..STREAK_LIMIT {
            record_unattended_use(&s, &id).unwrap();
        }
        let saved = load_class(&s, &id).unwrap().unwrap();
        assert_eq!(saved.streak, STREAK_LIMIT);
        assert!(saved.expired());
        let (would, _, reason) = shadow_of(&s, "write_file", &args, Effect::WorkspaceWrite, false);
        assert!(!would, "{reason}");
        checkpoint_passed(&s);
        let saved = load_class(&s, &id).unwrap().unwrap();
        assert_eq!(saved.streak, 0);
        assert_eq!(saved.lifetime, STREAK_LIMIT);
        assert!(!saved.expired());
        let mut used = STREAK_LIMIT;
        while used < LIFETIME_LIMIT {
            record_unattended_use(&s, &id).unwrap();
            used += 1;
            if used.is_multiple_of(STREAK_LIMIT) && used < LIFETIME_LIMIT {
                checkpoint_passed(&s);
            }
        }
        let saved = load_class(&s, &id).unwrap().unwrap();
        assert_eq!(saved.lifetime, LIFETIME_LIMIT);
        checkpoint_passed(&s);
        assert!(
            load_class(&s, &id).unwrap().unwrap().expired(),
            "a checkpoint does not lift the lifetime cap"
        );
    }

    #[test]
    fn counters_survive_reopen() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("heron.db");
        let id;
        {
            let s = Store::open(&path).unwrap();
            seed_approvals(&s, 3, false);
            id = proposals(&s).unwrap()[0].class.id.clone();
            seal(&s, &id).unwrap();
            record_unattended_use(&s, &id).unwrap();
            observe(
                &s,
                "s",
                "write_file",
                &write_args(1),
                Effect::WorkspaceWrite,
                false,
                true,
            )
            .unwrap();
            let saved = load_class(&s, &id).unwrap().unwrap();
            assert_eq!((saved.streak, saved.lifetime, saved.sealed), (1, 1, true));
        }
        let s = Store::open(&path).unwrap();
        let saved = load_class(&s, &id).unwrap().unwrap();
        assert_eq!((saved.streak, saved.lifetime, saved.sealed), (1, 1, true));
        assert_eq!(s.staged_trust_shadows().unwrap().len(), 1);
    }

    #[test]
    fn tainted_answers_cannot_create_or_widen_a_class() {
        let s = store();
        seed_approvals(&s, 3, true);
        assert!(
            proposals(&s).unwrap().is_empty(),
            "tainted approvals must not create a class"
        );
        seed_approvals(&s, 2, false);
        s.audit_row(&crate::store::AuditRow {
            session_id: "s",
            tool: "write_file",
            args: &write_args(7).to_string(),
            decision: "approved",
            result: "wrote",
            tainted: true,
            ..Default::default()
        });
        assert!(
            proposals(&s).unwrap().is_empty(),
            "a tainted approval must not widen a class to the threshold"
        );
        seed_approvals(&s, 1, false);
        assert_eq!(proposals(&s).unwrap().len(), 1);
        let (would, _, reason) = shadow_of(
            &s,
            "write_file",
            &write_args(1),
            Effect::WorkspaceWrite,
            true,
        );
        assert!(!would);
        assert!(reason.contains("outside"));
    }

    struct LiveOnce;
    #[async_trait]
    impl Approver for LiveOnce {
        async fn approve(&self, _req: &ApprovalRequest) -> Approval {
            Approval::Once
        }
        fn live(&self) -> bool {
            true
        }
    }

    struct LiveDeny;
    #[async_trait]
    impl Approver for LiveDeny {
        async fn approve(&self, _req: &ApprovalRequest) -> Approval {
            Approval::Deny(Some("no".into()))
        }
        fn live(&self) -> bool {
            true
        }
    }

    #[tokio::test]
    async fn shadow_does_not_change_the_real_decision() {
        let ws = tempfile::tempdir().unwrap();
        let (agent, _) = crate::agent::tests::agent_with(
            crate::llm::ScriptedLlm::new(vec![
                crate::llm::ScriptedLlm::tool_call(
                    "write_file",
                    json!({"path": "a.txt", "content": "x"}),
                ),
                crate::llm::Message::assistant("Done."),
            ]),
            crate::permissions::Mode::Ask,
            std::sync::Arc::new(LiveDeny),
            ws.path(),
        );
        seed_approvals(&agent.store, 3, false);
        let id = proposals(&agent.store).unwrap()[0].class.id.clone();
        seal(&agent.store, &id).unwrap();
        let mut session = crate::agent::Session::create(&agent.store, "").unwrap();
        let _ = agent
            .run_turn(&mut session, "write a.txt", &crate::agent::null_sink())
            .await;
        assert!(
            !ws.path().join("a.txt").exists(),
            "a sealed class must not let a denied write through"
        );
        let notes: Vec<ShadowNote> = agent
            .store
            .staged_trust_shadows()
            .unwrap()
            .into_iter()
            .filter_map(|t| serde_json::from_str(&t).ok())
            .collect();
        assert!(
            notes.iter().any(|n| !n.owner_approved),
            "the denial is logged beside the shadow: {notes:?}"
        );

        let (agent2, _) = crate::agent::tests::agent_with(
            crate::llm::ScriptedLlm::new(vec![
                crate::llm::ScriptedLlm::tool_call(
                    "write_file",
                    json!({"path": "b.txt", "content": "y"}),
                ),
                crate::llm::Message::assistant("Done."),
            ]),
            crate::permissions::Mode::Ask,
            std::sync::Arc::new(LiveOnce),
            ws.path(),
        );
        let agent2 = crate::agent::Agent {
            store: agent.store.clone(),
            ..agent2
        };
        let mut session = crate::agent::Session::create(&agent2.store, "").unwrap();
        agent2
            .run_turn(&mut session, "write b.txt", &crate::agent::null_sink())
            .await
            .unwrap();
        assert_eq!(
            std::fs::read_to_string(ws.path().join("b.txt")).unwrap(),
            "y"
        );
    }

    #[test]
    fn report_rate_and_denied_but_shadow_approved() {
        let s = store();
        seed_approvals(&s, 3, false);
        let id = proposals(&s).unwrap()[0].class.id.clone();
        seal(&s, &id).unwrap();
        observe(
            &s,
            "s",
            "write_file",
            &write_args(1),
            Effect::WorkspaceWrite,
            false,
            true,
        )
        .unwrap();
        observe(
            &s,
            "s",
            "write_file",
            &write_args(1),
            Effect::WorkspaceWrite,
            false,
            true,
        )
        .unwrap();
        observe(
            &s,
            "s",
            "write_file",
            &write_args(1),
            Effect::WorkspaceWrite,
            false,
            false,
        )
        .unwrap();
        let r = report(&s, 0, now_ts() + 10).unwrap();
        assert_eq!(r.compared, 3);
        assert_eq!(
            r.denied_but_shadow_approved.len(),
            1,
            "the denial after a seal is the case the report must list"
        );
        assert!(r.denied_but_shadow_approved[0].would_auto_approve);
        assert!(!r.denied_but_shadow_approved[0].owner_approved);
        assert!((r.rate - (2.0 / 3.0)).abs() < 1e-9);
        let empty = report(&s, now_ts() + 50, now_ts() + 60).unwrap();
        assert_eq!(empty.compared, 0);
        assert_eq!(empty.rate, 0.0);
    }
}
