//! JSON Schema for the wire types `HeronMac` decodes in
//! `macos/HeronMac/Sources/HeronCore/Models.swift`.
//!
//! These structs are the contract, not the handlers. Handlers still build the
//! same JSON they always have. `schemars` turns the structs into JSON Schema,
//! and `tests/swift_dto_parity.rs` checks every exported field against the
//! Swift model so a rename on either side fails in CI.

use schemars::JsonSchema;
use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::BTreeMap;

#[derive(Serialize, JsonSchema)]
pub struct CoreEndpointWire {
    pub port: i64,
    pub token: String,
    pub background_owner: bool,
    pub version: String,
}

/// `axiom` in `GET /api/usage`.
#[derive(Serialize, JsonSchema)]
pub struct TokenSaverWire {
    pub enabled: bool,
    pub saved_today: i64,
    pub saved_month: i64,
}

#[derive(Serialize, JsonSchema)]
pub struct AgentVoiceWire {
    pub engine: String,
    pub voice_id: String,
}

#[derive(Serialize, JsonSchema)]
pub struct VoiceEngineStatusWire {
    pub id: String,
    pub available: bool,
    pub reason: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct VoiceChoiceWire {
    pub engine: String,
    pub id: String,
    pub name: String,
    /// False when its files are not on this Mac.
    pub installed: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct VoiceListingWire {
    pub engines: Vec<VoiceEngineStatusWire>,
    pub voices: Vec<VoiceChoiceWire>,
}

#[derive(Serialize, JsonSchema)]
pub struct SpeechUnavailableWire {
    pub reason: String,
}

/// What the agent's model takes: "yes", "no" or "maybe".
#[derive(Serialize, JsonSchema)]
pub struct AgentSensesWire {
    pub see: String,
    pub hear: String,
}

#[derive(Serialize, JsonSchema)]
pub struct AgentIdentityWire {
    pub title: String,
    pub personality: String,
    pub expertise: Vec<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct NamedAgentWire {
    pub id: String,
    pub name: String,
    pub call_names: Vec<String>,
    pub instructions: String,
    pub mode_ceiling: String,
    pub voice: AgentVoiceWire,
    pub model: Option<String>,
    pub account: Option<String>,
    pub identity: Option<AgentIdentityWire>,
    pub senses: Option<AgentSensesWire>,
    pub borrowed: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct UnrestrictedModeWire {
    pub active: bool,
    pub expires_at: Option<i64>,
    pub remaining_secs: i64,
    pub expired: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct CoreStateWire {
    pub name: String,
    pub version: String,
    pub model: String,
    pub model_label: Option<String>,
    pub mode: String,
    pub unrestricted: bool,
    pub unrestricted_mode: Option<UnrestrictedModeWire>,
    pub workspace: String,
    pub paused: bool,
    pub waiting: i64,
    pub unread: i64,
    pub memories: i64,
    pub onboarded: bool,
    pub risk_notice_accepted: bool,
    pub sandbox: String,
    pub has_key: bool,
    pub model_ready: Option<bool>,
}

#[derive(Serialize, JsonSchema)]
pub struct SessionSummaryWire {
    pub id: String,
    pub title: String,
    pub updated_at: i64,
    pub messages: i64,
    pub pinned: bool,
    pub archived: bool,
    pub origin: String,
}

#[derive(Serialize, JsonSchema)]
pub struct ScheduleRunWire {
    pub source: String,
    pub ts: i64,
    pub finished_at: Option<i64>,
    pub status: String,
    pub note: String,
    pub tokens: i64,
    pub session_id: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct SpokenUtteranceWire {
    pub text: String,
    pub source: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub heron_speaking: bool,
    pub last_playback_end_ms: Option<i64>,
    /// Heron's own voice was playing during the phrase itself.
    pub overlaps_playback: bool,
    /// Another app was playing sound, or could have been.
    pub others_playing: bool,
    /// Face and voice scores for the phrase (Agent Link U10): `faces_min`, `faces_max`, `face_span_ms`,
    /// `face_score`, `voice_score`, `face_samples`, `enrollment_version`. Numbers only, never a frame or audio.
    pub evidence: Option<serde_json::Value>,
    /// What was in the message box: `{name, data, text}` each.
    pub attachments: Vec<serde_json::Value>,
}

#[derive(Serialize, JsonSchema)]
pub struct SpokenVerdictWire {
    pub is_owner: bool,
    pub reason: String,
    pub session_id: String,
    pub agent_id: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct ApprovalRequestWire {
    pub id: String,
    pub tool: String,
    pub summary: String,
    pub risk: String,
    pub detail: String,
    pub always_rule: Option<String>,
    pub can_always: bool,
    pub always_text: Option<String>,
    pub always_serious: bool,
    pub always_site: Option<String>,
    pub always_site_text: Option<String>,
    pub can_session: bool,
    pub tainted: bool,
    pub session_id: Option<String>,
    pub asker: Option<String>,
    pub quiet: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct ParkedApprovalWire {
    pub id: i64,
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub summary: String,
    pub detail: String,
    pub risk: String,
    pub tainted: bool,
    pub origin: String,
    pub status: String,
    pub card: String,
    pub always_text: Option<String>,
    pub always_site: Option<String>,
    pub always_site_text: Option<String>,
    pub chat: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct DueTaskWire {
    pub id: i64,
    pub title: String,
    pub due: Option<String>,
    pub overdue: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct TodaySummaryWire {
    pub events: Vec<String>,
    pub calendar_changes: Vec<String>,
    pub mail_progress: Vec<String>,
    pub due_tasks: Vec<DueTaskWire>,
    pub open_tasks: i64,
    pub heron_tasks: i64,
    pub waiting: i64,
    pub unconfirmed: i64,
    pub new_mail: i64,
    pub unread: i64,
    pub paused: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct InboxItemWire {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub body: String,
    pub read: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct SuggestionWire {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub why: String,
    pub prompt: Option<String>,
    pub status: String,
    #[serde(rename = "class")]
    pub class_name: Option<String>,
    /// What a card was made from. An older suggestion has none.
    pub evidence: Option<Value>,
    /// The conversation the work was done in.
    pub session_id: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct MemoryWire {
    pub id: i64,
    pub kind: String,
    pub content: String,
    pub source: String,
    pub confirmed: bool,
    pub uses: i64,
    pub created_at: i64,
    pub outside: bool,
    /// What a waiting memory replaces once it is confirmed.
    pub corrects: Option<String>,
    pub valid_until: Option<i64>,
}

#[derive(Serialize, JsonSchema)]
pub struct RunChangeWire {
    pub tool: String,
    pub summary: String,
}

#[derive(Serialize, JsonSchema)]
pub struct RunFileDiffWire {
    pub path: String,
    pub status: String,
    pub lines: Vec<String>,
    pub added: i64,
    pub removed: i64,
    pub truncated: bool,
    pub note: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct RunSummaryWire {
    pub id: String,
    pub session_id: String,
    pub title: String,
    pub origin: String,
    pub status: String,
    pub started: i64,
    pub ended: Option<i64>,
    pub files: Vec<RunChangeWire>,
    pub memories: Vec<RunChangeWire>,
    pub schedules: Vec<RunChangeWire>,
    pub shell: Vec<RunChangeWire>,
}

#[derive(Serialize, JsonSchema)]
pub struct TaskItemWire {
    pub id: i64,
    pub slack_source: bool,
    pub title: String,
    pub notes: String,
    pub status: String,
    pub due: Option<String>,
    pub owner: String,
    /// When it was last finished. Kept when it is opened again.
    pub done_at: Option<i64>,
}

#[derive(Serialize, JsonSchema)]
pub struct ScheduleItemWire {
    pub id: i64,
    pub name: String,
    pub prompt: String,
    pub trigger: Option<String>,
    pub enabled: bool,
    pub next_run: Option<i64>,
    pub last_run: Option<i64>,
    pub last_result: Option<String>,
    pub last_tokens: i64,
    pub model_policy: Option<String>,
    /// The watched page and its state, for a page watch only (`App::page_summary`).
    pub page: Option<serde_json::Value>,
    /// The steps in words, for a saved automation.
    pub outline: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct ScheduleDryRunCheckWire {
    /// allowed, asks or refused.
    pub decision: String,
}

#[derive(Serialize, JsonSchema)]
pub struct ScheduleDryRunStepWire {
    pub id: String,
    pub depth: i64,
    pub what: String,
    pub input: Option<String>,
    pub check: Option<ScheduleDryRunCheckWire>,
    pub only_if: Option<String>,
    pub reached: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct ScheduleDryRunWire {
    pub steps: Vec<ScheduleDryRunStepWire>,
    pub ends_at: Option<String>,
    pub ends: Option<String>,
    pub would_ask: i64,
    pub would_refuse: i64,
    pub uses_model: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct AuditEntryWire {
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub args: String,
    pub decision: String,
    pub result: String,
    pub provider: String,
    pub cli_version: String,
    pub agent_id: String,
    pub agent_name: String,
    pub tainted: bool,
}

/// `GET /api/browser/waiting` `waiting`, and the `browser_waiting` event's `waiting`.
#[derive(Serialize, JsonSchema)]
pub struct BrowserWaitingWire {
    pub session_id: String,
    /// `captcha`, `two_factor`, `passkey` or `sign_in`.
    pub reason: String,
    pub site: String,
    pub since: i64,
}

#[derive(Serialize, JsonSchema)]
pub struct SavedLoginSiteWire {
    pub origin: String,
}

/// One entry of `GET /api/logins` `logins`. `vault` is `{kind: "keychain", service, account?}` or
/// `{kind: "1password", item, vault?}` or, for Heron's own vault, `{kind: "heron", named, username, opens}`. There is no
/// password on the wire.
#[derive(Serialize, JsonSchema)]
pub struct SavedLoginWire {
    pub id: String,
    pub label: String,
    pub site: SavedLoginSiteWire,
    pub vault: Value,
}

#[derive(Serialize, JsonSchema)]
pub struct AuditLogWire {
    pub entries: Vec<AuditEntryWire>,
    pub intact: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct EgressEntryWire {
    pub id: i64,
    pub ts: i64,
    pub host: String,
    pub surface: String,
    pub agent: String,
    pub session_id: String,
    pub bytes: i64,
    pub decision: String,
}

#[derive(Serialize, JsonSchema)]
pub struct PersonaWire {
    pub name: String,
    pub text: String,
    pub is_default: bool,
    #[serde(rename = "max")]
    pub max_characters: i64,
}

#[derive(Serialize, JsonSchema)]
pub struct RiskNoticeWire {
    pub version: i64,
    pub text: String,
    pub accepted_version: Option<i64>,
}

#[derive(Serialize, JsonSchema)]
pub struct InstallJobStatusWire {
    pub lines: Vec<String>,
    pub next: i64,
    pub dropped: bool,
    pub done: bool,
    pub exit_code: Option<i64>,
    pub error: Option<String>,
    pub installed: Option<bool>,
}

#[derive(Serialize, JsonSchema)]
pub struct ProviderInstallWire {
    pub kind: String,
    pub command: Option<String>,
    pub url: Option<String>,
    pub scripts: Option<bool>,
}

#[derive(Serialize, JsonSchema)]
pub struct ProviderStatusWire {
    pub id: String,
    pub display_name: String,
    pub installed: bool,
    pub version: Option<String>,
    pub supported: Option<String>,
    pub in_range: bool,
    pub logged_in: bool,
    pub experimental: bool,
    pub version_accepted: bool,
    pub install: Option<ProviderInstallWire>,
}

#[derive(Serialize, JsonSchema)]
pub struct GrantWire {
    pub kind: String,
    pub rule: String,
    pub text: String,
    pub given: Option<String>,
    pub last_used: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct NeverRuleWire {
    pub rule: String,
    pub tool: String,
    pub in_file: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct AskRuleWire {
    pub rule: String,
    pub tool: String,
    pub in_file: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct RuleNoticeWire {
    pub rule: String,
    pub notice: String,
}

#[derive(Serialize, JsonSchema)]
pub struct LocalCalendarEventWire {
    pub uid: String,
    pub title: String,
    pub start: i64,
    pub end: Option<i64>,
    pub all_day: bool,
    pub location: String,
    pub reply: String,
}

#[derive(Serialize, JsonSchema)]
pub struct LocalMailMessageWire {
    pub id: String,
    pub from: String,
    pub subject: String,
    pub date: i64,
    pub account: String,
    pub body: String,
}

#[derive(Serialize, JsonSchema)]
pub struct OAuthAccountWire {
    pub id: String,
    pub mail_progress: Option<String>,
    pub label: Option<String>,
    pub connected: bool,
    pub needs_sign_in: bool,
    pub sign_in_reason: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct OAuthProviderStatusWire {
    pub provider: String,
    pub client_configured: bool,
    pub read_only: bool,
    pub connected: bool,
    pub max_accounts: i64,
    pub upgrade_pending: bool,
    pub accounts: Vec<OAuthAccountWire>,
    /// The Swift model folds `client_ready` into `client_configured`, so only this field is listed.
    pub own_client_id: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct SignInStartWire {
    pub authorization_url: String,
    pub attempt: String,
}

#[derive(Serialize, JsonSchema)]
pub struct SignInStatusWire {
    pub status: String,
    pub provider: Option<String>,
    pub account_id: Option<String>,
    pub label: Option<String>,
    pub message: Option<String>,
    pub first_sync: Option<String>,
    pub first_sync_message: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub struct DisconnectResultWire {
    pub removed_items: i64,
    pub removed_memories: i64,
}

#[derive(Serialize, JsonSchema)]
pub struct CoreSettingsWire {
    pub workspace: String,
    pub mode: String,
    pub rule_notices: Vec<RuleNoticeWire>,
    pub allow_unattended_subscription: bool,
    pub cli_model: String,
    pub egress: String,
    pub egress_allow: Vec<String>,
    pub deny_local_ports: Vec<i64>,
    pub work_folders: Vec<String>,
    pub ask_outside_sandbox: bool,
    pub unrestricted: bool,
    pub unrestricted_mode: Option<UnrestrictedModeWire>,
    pub max_repeats: i64,
    pub voice_engine: String,
    pub voice_id: String,
    pub espeak_path: String,
    pub read_replies_aloud: bool,
    pub agent_link: bool,
    pub urgent_senders: Vec<String>,
    pub provider: String,
    pub base_url: String,
    pub model: String,
    pub key_source: String,
    pub conversations_expire_after_days: i64,
    pub keep_working: bool,
    pub model_context_limit: i64,
    pub handoff_threshold: f64,
    pub organism_max_iterations: i64,
    pub model_trouble: Option<String>,
    pub switch_accounts: bool,
    pub auto_memory: bool,
}

#[derive(Serialize, JsonSchema)]
pub struct ToolchainStatusWire {
    pub state: String,
    pub toolchains: Vec<String>,
    pub files: Vec<String>,
    pub since: Option<i64>,
    pub during: Option<String>,
}

/// Sorted JSON-schema property names for every exported wire struct.
/// The key is the Swift struct the Mac stores that JSON into.
pub fn wire_fields() -> BTreeMap<&'static str, BTreeMap<String, ()>> {
    let mut out = BTreeMap::new();
    macro_rules! add {
        ($swift:literal, $ty:ty) => {{
            let root = schemars::schema_for!($ty);
            let fields = root
                .schema
                .object
                .expect("wire struct schema")
                .properties
                .keys()
                .map(|name| (name.clone(), ()))
                .collect();
            out.insert($swift, fields);
        }};
    }
    add!("CoreEndpoint", CoreEndpointWire);
    add!("TokenSaver", TokenSaverWire);
    add!("AgentVoice", AgentVoiceWire);
    add!("AgentIdentity", AgentIdentityWire);
    add!("VoiceEngineStatus", VoiceEngineStatusWire);
    add!("VoiceChoice", VoiceChoiceWire);
    add!("VoiceListing", VoiceListingWire);
    add!("SpeechUnavailable", SpeechUnavailableWire);
    add!("AgentSenses", AgentSensesWire);
    add!("NamedAgent", NamedAgentWire);
    add!("UnrestrictedMode", UnrestrictedModeWire);
    add!("CoreState", CoreStateWire);
    add!("SessionSummary", SessionSummaryWire);
    add!("ScheduleRun", ScheduleRunWire);
    add!("SpokenUtterance", SpokenUtteranceWire);
    add!("SpokenVerdict", SpokenVerdictWire);
    add!("ApprovalRequest", ApprovalRequestWire);
    add!("ParkedApproval", ParkedApprovalWire);
    add!("DueTask", DueTaskWire);
    add!("TodaySummary", TodaySummaryWire);
    add!("InboxItem", InboxItemWire);
    add!("Suggestion", SuggestionWire);
    add!("Memory", MemoryWire);
    add!("RunChange", RunChangeWire);
    add!("RunFileDiff", RunFileDiffWire);
    add!("RunSummary", RunSummaryWire);
    add!("TaskItem", TaskItemWire);
    add!("ScheduleItem", ScheduleItemWire);
    add!("ScheduleDryRun", ScheduleDryRunWire);
    add!("ScheduleDryRunStep", ScheduleDryRunStepWire);
    add!("AuditEntry", AuditEntryWire);
    add!("BrowserWaiting", BrowserWaitingWire);
    add!("SavedLogin", SavedLoginWire);
    add!("AuditLog", AuditLogWire);
    add!("EgressEntry", EgressEntryWire);
    add!("Persona", PersonaWire);
    add!("RiskNotice", RiskNoticeWire);
    add!("InstallJobStatus", InstallJobStatusWire);
    add!("ProviderStatus", ProviderStatusWire);
    add!("Grant", GrantWire);
    add!("NeverRule", NeverRuleWire);
    add!("AskRule", AskRuleWire);
    add!("RuleNotice", RuleNoticeWire);
    add!("LocalCalendarEvent", LocalCalendarEventWire);
    add!("LocalMailMessage", LocalMailMessageWire);
    add!("OAuthAccount", OAuthAccountWire);
    add!("OAuthProviderStatus", OAuthProviderStatusWire);
    add!("SignInStart", SignInStartWire);
    add!("SignInStatus", SignInStatusWire);
    add!("DisconnectResult", DisconnectResultWire);
    add!("CoreSettings", CoreSettingsWire);
    add!("ToolchainStatus", ToolchainStatusWire);
    out
}

/// OpenAPI 3.0.3 document whose `components.schemas` are the exported wire structs.
/// Object keys are sorted, so two calls in one build return the same text.
pub fn openapi_json() -> String {
    let mut schemas = Map::new();
    macro_rules! put {
        ($name:literal, $ty:ty) => {
            schemas.insert($name.to_string(), serde_json::to_value(schemars::schema_for!($ty)).expect("schema"));
        };
    }
    put!("CoreEndpoint", CoreEndpointWire);
    put!("TokenSaver", TokenSaverWire);
    put!("AgentVoice", AgentVoiceWire);
    put!("AgentIdentity", AgentIdentityWire);
    put!("VoiceEngineStatus", VoiceEngineStatusWire);
    put!("VoiceChoice", VoiceChoiceWire);
    put!("VoiceListing", VoiceListingWire);
    put!("SpeechUnavailable", SpeechUnavailableWire);
    put!("AgentSenses", AgentSensesWire);
    put!("NamedAgent", NamedAgentWire);
    put!("UnrestrictedMode", UnrestrictedModeWire);
    put!("CoreState", CoreStateWire);
    put!("SessionSummary", SessionSummaryWire);
    put!("ScheduleRun", ScheduleRunWire);
    put!("SpokenUtterance", SpokenUtteranceWire);
    put!("SpokenVerdict", SpokenVerdictWire);
    put!("ApprovalRequest", ApprovalRequestWire);
    put!("ParkedApproval", ParkedApprovalWire);
    put!("DueTask", DueTaskWire);
    put!("TodaySummary", TodaySummaryWire);
    put!("InboxItem", InboxItemWire);
    put!("Suggestion", SuggestionWire);
    put!("Memory", MemoryWire);
    put!("RunChange", RunChangeWire);
    put!("RunFileDiff", RunFileDiffWire);
    put!("RunSummary", RunSummaryWire);
    put!("TaskItem", TaskItemWire);
    put!("ScheduleItem", ScheduleItemWire);
    put!("ScheduleDryRun", ScheduleDryRunWire);
    put!("ScheduleDryRunStep", ScheduleDryRunStepWire);
    put!("AuditEntry", AuditEntryWire);
    put!("BrowserWaiting", BrowserWaitingWire);
    put!("SavedLogin", SavedLoginWire);
    put!("AuditLog", AuditLogWire);
    put!("EgressEntry", EgressEntryWire);
    put!("Persona", PersonaWire);
    put!("RiskNotice", RiskNoticeWire);
    put!("InstallJobStatus", InstallJobStatusWire);
    put!("ProviderInstall", ProviderInstallWire);
    put!("ProviderStatus", ProviderStatusWire);
    put!("Grant", GrantWire);
    put!("NeverRule", NeverRuleWire);
    put!("AskRule", AskRuleWire);
    put!("RuleNotice", RuleNoticeWire);
    put!("LocalCalendarEvent", LocalCalendarEventWire);
    put!("LocalMailMessage", LocalMailMessageWire);
    put!("OAuthAccount", OAuthAccountWire);
    put!("OAuthProviderStatus", OAuthProviderStatusWire);
    put!("SignInStart", SignInStartWire);
    put!("SignInStatus", SignInStatusWire);
    put!("DisconnectResult", DisconnectResultWire);
    put!("CoreSettings", CoreSettingsWire);
    put!("ToolchainStatus", ToolchainStatusWire);
    let doc = serde_json::json!({
        "openapi": "3.0.3",
        "info": {"title": "Heron", "version": env!("CARGO_PKG_VERSION")},
        "components": {"schemas": schemas}
    });
    canonicalize(&doc)
}

fn canonicalize(value: &Value) -> String {
    fn sort(value: &Value) -> Value {
        match value {
            Value::Object(map) => {
                let mut ordered = BTreeMap::new();
                for (key, child) in map {
                    ordered.insert(key.clone(), sort(child));
                }
                Value::Object(ordered.into_iter().collect())
            }
            Value::Array(items) => Value::Array(items.iter().map(sort).collect()),
            other => other.clone(),
        }
    }
    serde_json::to_string_pretty(&sort(value)).expect("openapi json")
}
