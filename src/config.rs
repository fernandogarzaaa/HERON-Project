//! Configuration: `~/.heron/config.toml` + environment overrides.

use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

// Serialize read-modify-write operations on the legacy secrets file.
static LEGACY_SECRETS_WRITE_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

// When set on a thread, a secret read on that thread panics. Startup tests use it to prove the
// Keychain is not touched yet. It is per thread so a test holding it cannot trip a test running beside it.
#[cfg(test)]
thread_local! {
    pub(crate) static FORBID_SECRET_READS: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Config {
    pub llm: LlmConfig,
    pub agent: AgentConfig,
    pub permissions: PermissionConfig,
    pub server: ServerConfig,
    pub mcp: McpConfig,
    pub sources: SourcesConfig,
    pub telegram: TelegramConfig,
    /// Computer use (heron-computer-use.md §8). Off by default; left out of `config.toml` while it is.
    #[serde(skip_serializing_if = "ComputerConfig::is_default")]
    pub computer: ComputerConfig,
    /// How long conversations are kept. Left out of `config.toml` while it is the default.
    #[serde(skip_serializing_if = "ConversationsConfig::is_default")]
    pub conversations: ConversationsConfig,
    /// Self-evolution. Left out of `config.toml` while it is the default (record only, no repo).
    #[serde(skip_serializing_if = "EvolutionConfig::is_default")]
    pub evolution: EvolutionConfig,
    /// Reading other AI tools' sessions. Off by default; left out of `config.toml` while it is.
    #[serde(skip_serializing_if = "InheritConfig::is_default")]
    pub inherit: InheritConfig,
    /// The built-in token saver. On by default; left out of `config.toml` while nothing was changed.
    #[serde(skip_serializing_if = "crate::axiom::AxiomConfig::is_default")]
    pub axiom: crate::axiom::AxiomConfig,
    /// OpenTelemetry export. Left out of `config.toml` while traces stay on this computer.
    #[serde(skip_serializing_if = "TraceConfig::is_default")]
    pub trace: TraceConfig,
    #[serde(skip)]
    pub home: PathBuf,
    /// The standing rules as [`Config::read_saved`] read them from `config.toml`; None when these
    /// settings were not read from the file (built in memory, or no file yet). A core starts from
    /// these as what it last read there, so a rule revoked while it starts is taken out at its first
    /// reload.
    #[serde(skip)]
    pub loaded_rules: Option<SavedRules>,
    /// Which settings `App` held when this copy was taken from it. A whole copy is saved only while
    /// that is still current (see `App::update_config`).
    #[serde(skip)]
    pub revision: u64,
}

/// `permissions.allow` and `permissions.deny` as they are in `config.toml`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct SavedRules {
    pub allow: Vec<String>,
    pub deny: Vec<String>,
}

/// Computer use: Heron operates Mac apps through the Mac app's driver, with a permit.
/// The tools are registered only on macOS and only when `enabled` is on.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ComputerConfig {
    pub enabled: bool,
    pub default_max_steps: u32,
    pub default_minutes: u32,
}

impl Default for ComputerConfig {
    fn default() -> Self {
        ComputerConfig { enabled: false, default_max_steps: crate::computer::bridge::DEFAULT_STEPS, default_minutes: crate::computer::bridge::DEFAULT_MINUTES }
    }
}

impl ComputerConfig {
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
}

/// Automatic deletion of old conversations.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ConversationsConfig {
    /// Delete conversations that have not changed for this many days. 0 = never. Pinned
    /// conversations, ones with a run in progress and ones waiting for an answer are always kept.
    pub expire_after_days: u32,
}

impl ConversationsConfig {
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
}

/// Trace export. Empty `otlp_endpoint` means traces stay on this computer.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct TraceConfig {
    /// OTLP/HTTP JSON collector. Empty (the default) makes no network call.
    pub otlp_endpoint: String,
}

impl TraceConfig {
    pub fn is_default(&self) -> bool {
        self.otlp_endpoint.trim().is_empty()
    }
}

/// How the organism may study a gap and, after the owner accepts on this Mac, rebuild itself.
///
/// The defaults record nothing into a checkout and do not run the compiler. Web research stays off
/// until the owner sets `research = "web"`, and that path is egress. `signing` is ad-hoc or a free
/// self-signed certificate. Notarization is not a value here.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct EvolutionConfig {
    /// Checkout the organism edits. Empty disables drafting a patch.
    pub repo_path: String,
    /// Bundle to swap. Empty uses `<home>/evolution/current/Heron.app` and never touches `/Applications`.
    pub bundle_path: String,
    /// `execute` runs the verification commands. Anything else only plans them, and what was not run can't be accepted.
    pub verify: String,
    /// `record` writes a stand-in, and never over the app at `bundle_path`. `macos` runs `packaging/macos/build-app.sh`.
    pub driver: String,
    /// `offline` writes a local gap note. `web` searches (the `request_evolution` tool then sends the query out).
    pub research: String,
    /// `unsigned` (ad-hoc) or `self-signed`. `sign` is refused.
    pub signing: String,
    /// How long an Accept nonce stays valid, in seconds.
    pub approval_ttl_secs: u64,
    /// When a checkout is configured, a clean capability gap writes a note about it into a copy of the
    /// checkout on its own. Off: a gap is remembered, and a real change is offered when the user asks.
    pub auto_draft: bool,
    /// When Heron finished a change to its own code and its checks passed, open the draft pull request
    /// without waiting for the owner to look first. Only the owner switches it, at the computer.
    pub open_pull_request: bool,
}

impl Default for EvolutionConfig {
    fn default() -> Self {
        EvolutionConfig {
            repo_path: String::new(),
            bundle_path: String::new(),
            verify: "record".into(),
            driver: "record".into(),
            research: "offline".into(),
            signing: "unsigned".into(),
            approval_ttl_secs: 1800,
            auto_draft: false,
            open_pull_request: false,
        }
    }
}

impl EvolutionConfig {
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
}

/// Session inheritance (docs/designs/session-inheritance.md): whether Heron may read the sessions
/// other AI tools keep on this computer, how far back, and whether work moves to another account by
/// itself. While `enabled` is off, nothing moves.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct InheritConfig {
    pub enabled: bool,
    pub days: u32,
    /// What Heron does when an account reaches its usage limit in the middle of work.
    pub on_limit: OnLimit,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum OnLimit {
    /// Go on with another model account at once, and tell the owner.
    #[default]
    Auto,
    /// Ask first.
    Ask,
}

impl Default for InheritConfig {
    fn default() -> Self {
        InheritConfig { enabled: false, days: 14, on_limit: OnLimit::Auto }
    }
}

impl InheritConfig {
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
}

/// Messaging gateway. The bot token itself is kept with the other secrets.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct TelegramConfig {
    pub api_base: String,
}

impl Default for TelegramConfig {
    fn default() -> Self {
        TelegramConfig { api_base: "https://api.telegram.org".into() }
    }
}

/// Where Heron may look to understand the user's world. All read-only.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct SourcesConfig {
    /// Folders of notes and documents to index for lookup.
    pub folders: Vec<String>,
    /// Private calendar feeds (ICS links).
    pub calendars: Vec<String>,
    pub email: Option<EmailConfig>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct EmailConfig {
    pub host: String,
    pub port: u16,
    pub username: String,
    /// Only ever false for a server on this computer (testing). Remote servers always use TLS.
    pub tls: bool,
    /// The authserv-id the owner's own receiving server writes in `Authentication-Results`, such as
    /// `mx.google.com`. Only that server's header is read for DMARC; empty means none is.
    pub authserv_id: String,
}

impl Default for EmailConfig {
    fn default() -> Self {
        EmailConfig { host: String::new(), port: 993, username: String::new(), tls: true, authserv_id: String::new() }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct LlmConfig {
    /// Any OpenAI-compatible endpoint: OpenRouter, OpenAI, Ollama, LM Studio, vLLM, ...
    pub base_url: String,
    /// Name of the env var holding the API key (the key itself is never written to disk).
    pub api_key_env: String,
    pub model: String,
    /// Tried in order when the primary model fails after retries.
    pub fallback_models: Vec<String>,
    /// When a model account can't answer (its key expired, its credit is used up, the provider is
    /// down), the owner's next account that works does, without a word. Off: the turn fails and says why.
    pub switch_accounts: bool,
    /// Cheap model for background work (memory extraction, compaction, titles). Empty = use `model`.
    pub fast_model: String,
    /// Stronger model for hard typed turns. Empty = no deep tier; those turns stay on `model`.
    pub deep_model: String,
    /// Remote embedding model. Empty = built-in offline embeddings.
    pub embedding_model: String,
    pub max_tokens: u32,
    pub request_timeout_secs: u64,
    pub max_retries: u32,
    /// The service the saved API key was entered for (scheme, host and port), written when a key is
    /// saved in the app. A key saved for this endpoint is used ahead of one from the environment, and a
    /// key saved for another endpoint is never sent here. Empty for a key saved before this was kept, until Heron is pointed at another endpoint.
    pub key_saved_for: String,
    /// Model provider: "http" (an OpenAI-compatible endpoint, the default),
    /// or one of the CLI providers from `heron providers` (e.g. "claude-cli",
    /// "codex-cli", "opencode-cli"). CLI providers run on the user's own
    /// subscription through the official CLI; Heron never reads its tokens.
    /// See docs/cli-providers.md for the full list and the safety rules.
    pub provider: String,
    /// Binary (or absolute path) for the CLI provider. Empty = resolve the
    /// provider's default binary on PATH and in the usual install dirs.
    pub cli_command: String,
    /// Model for the CLI provider. Empty = the CLI's subscription default
    /// (for Claude, "sonnet" unless set). For HTTP providers use `model`.
    pub cli_model: String,
    /// Config directory for the CLI (e.g. a second CLAUDE_CONFIG_DIR), so
    /// one account does not share state with another. Empty = the CLI default.
    pub cli_config_dir: String,
    /// Allow providers whose headless mode cannot disable their own tools
    /// (Cline, Goose) to run. Off by default; setting it is a deliberate
    /// choice, and the CLI still runs in a throwaway directory, never the
    /// workspace.
    pub cli_allow_agent_tools: bool,
    /// Which CLI providers may receive their API-key variables (`ANTHROPIC_API_KEY`,
    /// `OPENAI_API_KEY`, ...). `false` (the default) for none, a list of provider ids such as
    /// `["gemini-cli"]` for those, or `true` for every provider. A provider not allowed never sees
    /// them, so a stray key cannot flip a subscription turn into metered API billing.
    pub cli_allow_api_key: ApiKeyAllow,
    /// Let scheduled and other unattended work call a CLI provider that is a subscription login.
    /// Off by default: such work waits for the user instead.
    pub allow_unattended_subscription: bool,
    /// Native Anthropic thinking. `"adaptive"` (the default, also an empty value) sends
    /// `thinking: {type: "adaptive"}`. `"off"` disables it. OpenAI-compatible providers ignore this.
    pub thinking: String,
    /// Extra argv for "custom-cli", with {prompt} and {model} placeholders.
    /// If no arg contains {prompt}, the prompt is appended as the last arg.
    pub cli_args: Vec<String>,
    /// Where a key from the environment was in use: the server, and a fingerprint that tells a new key from this one.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub env_key_for: String,
    /// Per CLI provider: is it a subscription login? A provider that is missing counts as one. Set
    /// `false` for a CLI that routes to an API key or a local model. (Last, because it is a table.)
    pub cli_subscription: BTreeMap<String, bool>,
    /// The model account a turn runs on (`accounts.rs`). Set in memory only: the settings file never
    /// holds it. While set, only that account's own key is used, never a key from the environment.
    #[serde(skip)]
    pub account: String,
    /// CLI login folders that belong to Heron's other models. They stay refused to the tools of a
    /// turn that runs on an account. In memory only.
    #[serde(skip)]
    pub other_config_dirs: Vec<String>,
}

/// `[llm] cli_allow_api_key`: `true`, `false`, or a list of provider ids. Kept in the form it was
/// written, so old configs that say `true` or `false` load and save unchanged.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum ApiKeyAllow {
    Bool(bool),
    List(Vec<String>),
}

impl Default for ApiKeyAllow {
    fn default() -> Self {
        ApiKeyAllow::Bool(false)
    }
}

impl ApiKeyAllow {
    /// May this provider receive its API-key variables?
    pub fn allows(&self, id: &str) -> bool {
        match self {
            ApiKeyAllow::Bool(all) => *all,
            ApiKeyAllow::List(ids) => ids.iter().any(|i| i == id),
        }
    }
}

fn default_tool_output_offload_bytes() -> usize {
    crate::context_arch::DEFAULT_OFFLOAD_BYTES
}

fn default_tool_output_preview_lines() -> usize {
    crate::context_arch::DEFAULT_PREVIEW_LINES
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct AgentConfig {
    pub name: String,
    pub max_steps: usize,
    /// Approximate token budget for conversation history before compaction kicks in.
    pub context_tokens: usize,
    /// Learn durable facts about the user from conversations automatically.
    pub auto_memory: bool,
    pub max_delegate_depth: usize,
    pub tool_timeout_secs: u64,
    pub max_tool_output_chars: usize,
    /// Tool results larger than this many bytes are stored for the conversation and replaced with
    /// a preview. 0 keeps the result inline, still capped by `max_tool_output_chars`.
    #[serde(default = "default_tool_output_offload_bytes")]
    pub tool_output_offload_bytes: usize,
    /// How many lines of a stored result to show at the start of its preview.
    #[serde(default = "default_tool_output_preview_lines")]
    pub tool_output_preview_lines: usize,
    /// Shell command run with HERON_MESSAGE set when a scheduled job finishes (e.g. `notify-send Heron "$HERON_MESSAGE"`).
    pub notify_command: String,
    /// Shell used for commands: "powershell", "pwsh", "cmd", "bash", "zsh", ... Empty = the system default
    /// (PowerShell on Windows, bash elsewhere). The HERON_SHELL environment variable overrides it.
    pub shell: String,
    /// Where `shell` runs. `host` (the default) uses this computer. `vm` uses the Linux VM and
    /// refuses the command when that VM is not running, instead of running it here.
    pub shell_backend: String,
    /// Extra environment variables commands may see, by name. Commands get a short fixed list (PATH,
    /// HOME, language and time zone, temporary folders, toolchain locations) and nothing else, so
    /// tokens and cloud keys in your environment are not handed to whatever is run. Add a name here
    /// when a command genuinely needs one.
    pub shell_env: Vec<String>,
    /// "auto" (default): run commands inside the operating system's sandbox where one is available
    /// (bubblewrap on Linux, Seatbelt on macOS). "off": run them directly.
    pub sandbox: String,
    /// Browser Heron may drive to read pages and fill in forms. Empty = find Chrome, Edge, Chromium or
    /// Brave automatically; a path = use that program; "off" = no browser control. HERON_BROWSER overrides it.
    pub browser: String,
    /// Show the browser's window while Heron uses it (default: it works out of sight).
    pub browser_visible: bool,
    /// Where a conversation's own copy of a project is kept. Empty = `HeronCopies` in the home folder.
    pub copies_dir: String,
    /// When the window is not shown: keep a real window, minimized, instead of running headless, so
    /// handing the browser to the owner shows that same window with its session and half-finished
    /// sign-in, instead of starting a new browser.
    pub browser_minimized: bool,
    /// Default working folder for the desktop app / web UI. Empty = ~/Heron.
    pub workspace: String,
    /// Understand meaning, not just shared words, when searching memory: runs a small model locally.
    /// Needs a build with the `neural` feature; downloads the model (about 23 MB) once.
    pub neural_memory: bool,
    /// Observe the working folder in the background (file names and times only) so the agent is aware of what you are doing.
    pub ambient_context: bool,
    /// Periodically let the model reflect on what was observed to form lasting insights.
    /// Off by default because it sends file names to the model provider without you asking.
    pub reflect: bool,
    /// How proactive Heron is: off | suggest | prepare | takeover.
    ///  suggest  — proposes work it could do for you; never acts.
    ///  prepare  — also does the read-only groundwork in advance.
    ///  takeover — carries the work out itself, limited to `proactive_allow`; risky actions are always refused.
    pub proactive: String,
    /// Minimum minutes between proactive passes.
    pub proactive_interval_mins: u64,
    /// What Heron may do on its own initiative in takeover mode (permission rules).
    pub proactive_allow: Vec<String>,
    /// Do not come up with suggestions while the user is in the middle of something: wait until the
    /// folder has been quiet for this many seconds.
    pub proactive_quiet_secs: u64,
    /// What suggestion cards may be made from: `mail`, `calendar`, `tasks`, `code` and `sessions` (docs/designs/heron-proactive-onboarding.md).
    /// Empty (the default) makes no cards. Cards are only ever offered; none starts without a click.
    pub proactive_sources: Vec<String>,
    /// The most suggestion cards made in any 24 hours.
    pub proactive_daily_cap: u32,
    /// The most suggestion cards left unanswered at once.
    pub proactive_open_cap: u32,
    /// Daily token budget for work Heron starts on its own (suggestions, preparing, taking over,
    /// reflection). 0 = no limit. Reminders you scheduled yourself always run.
    pub background_tokens_per_day: u64,
    /// Your own cap on tokens per day across everything Heron does. 0 = no limit. As it runs down
    /// Heron economises (fewer steps, shorter answers, the cheaper model, nothing in the background).
    pub daily_token_limit: u64,
    /// The same, per calendar month. 0 = no limit.
    pub monthly_token_limit: u64,
    /// "auto": send short, simple requests to `fast_model` when one is set, and move to the main model
    /// if the request turns out to need real work. "off": always use the main model.
    pub routing: String,
    /// "off" (the default): every request goes out at the model's own thinking effort. "auto": a hard
    /// request the owner typed is sent at high effort ([`crate::llm::effort`]). Measured on Sonnet 5.6
    /// it cost more and showed no gain, so it is opt-in.
    pub thinking_effort: String,
    /// How many times in a row one block of 1 to 3 calls may repeat with the same results before the
    /// turn stops. 0 turns the stop off and keeps the nudge. 1 is refused.
    pub max_repeats: u32,
    /// "allowlist" (default): a sandboxed command reaches only the hosts in `egress_allow`. "open": no
    /// network rules beyond the socket rules.
    pub egress: String,
    /// Hosts a sandboxed command may reach under `egress = "allowlist"`. Each is an exact host name or
    /// `*.` followed by at least two labels. A list set here replaces the default.
    pub egress_allow: Vec<String>,
    /// Folders besides the working folder where Heron may read and change files as it may in the
    /// working folder, with its file tools and with commands. Read through [`Config::work_folders`].
    pub work_folders: Vec<String>,
    /// Let Heron ask to run one command outside the sandbox. It asks every time, in every mode.
    pub ask_outside_sandbox: bool,
    /// Local ports a sandboxed command may not connect to, on top of Heron's own API ports.
    pub deny_local_ports: Vec<u16>,
    /// Local morning brief, once a day at `morning_brief_at`. Off until the owner turns it on.
    /// It never calls a model.
    pub morning_brief: bool,
    /// Local time `HH:MM` for the morning brief. Default `08:00`. A damaged value is read as 08:00.
    pub morning_brief_at: String,
    /// A note before the next calendar event. Off until the owner turns it on. Never calls a model.
    pub watch_next_meeting: bool,
    /// A note when two calendar events overlap. Off until the owner turns it on.
    pub watch_calendar_conflicts: bool,
    /// A note when a mail subject says urgent. Off until the owner turns it on.
    pub watch_urgent_mail: bool,
    /// Heron calls in the morning, at `call_morning_at`, and says what the day holds. Off until the
    /// owner turns it on. It never calls a model by itself.
    pub call_morning: bool,
    /// Local time `HH:MM` for the morning call. Default `08:00`.
    pub call_morning_at: String,
    /// The morning call rings on Saturdays and Sundays too.
    pub call_weekends: bool,
    /// Heron calls when an action has waited 10 minutes for the owner's yes. Off until turned on.
    pub call_waiting: bool,
    /// Heron calls about an urgent mail from someone the owner has mail from. Off until turned on.
    pub call_mail: bool,
    /// Local quiet hours for the phone, `HH:MM-HH:MM`. Empty means the phone is not held.
    /// A high alert is still sent. The window may cross midnight (`22:00-07:00`).
    pub quiet_hours: String,
    /// Keep working while the owner is away: a team that a restart or sleep cut off goes on by itself. In the
    /// Mac app the same switch keeps the Mac awake. Off until the owner turns it on.
    pub keep_working: bool,
    /// A local reviewer that can turn an Allow into an Ask, and cannot do the reverse.
    /// Off until the owner turns it on. It does not call a model.
    pub local_reviewer: bool,
    /// Opt-in wake word. Off until the owner turns it on. It never approves an action.
    pub wake_word: bool,
    /// The phrase that opens listening. Compared on this computer. Default `heron`.
    pub wake_phrase: String,
    /// Take an APFS snapshot of this Mac at the start of a run. Off until the owner turns it on.
    /// It does nothing on a computer that is not a Mac.
    pub run_snapshots: bool,
    /// Write a small report on this computer when Heron crashes. Off until the owner turns it on. Nothing is sent.
    pub crash_reports: bool,
    /// Agent Link: the camera, microphone and speakers at the desk. Off until the owner turns it on.
    /// While off, hands-free desk turns are refused and Talk turns carry no evidence.
    pub agent_link: bool,
    /// "Trust my verified voice": a spoken turn that passes every identity check counts as the
    /// owner's. Off until the owner turns it on after seeing the measured rates.
    pub link_owner_verdict: bool,
    /// Heron's own voice engine: `kokoro`, `pocket` or `system`. The default is Kokoro where this
    /// build has it, the Mac's own voice where it does not.
    pub voice_engine: String,
    /// Heron's own voice id for that engine (`af_heart` for Kokoro).
    pub voice_id: String,
    /// The espeak-ng program the owner confirmed, as an absolute path. Empty = off: Kokoro then
    /// reads the letters it already knows. `PATH` is never searched.
    pub espeak_path: String,
    /// Speak typed conversations' replies aloud too. Off until the owner turns it on. Replies to
    /// spoken turns and speak-first alerts are spoken either way.
    pub read_replies_aloud: bool,
    /// Addresses smart triage treats as urgent, without asking the model, when their mail passed
    /// DMARC. Optional: triage works without them.
    pub urgent_senders: Vec<String>,
    /// Code mode: offer the model `run_program`, a small sandboxed script that calls several tools in
    /// a loop and returns only what it prints (docs/designs/code-mode.md). Every call inside it goes
    /// through the same permission gate as a direct call. On by default; `false` removes the tool.
    pub code_mode: bool,
    /// Model context window, in tokens, for session-handoff pressure. 0 uses `context_tokens`.
    #[serde(default)]
    pub model_context_limit: u64,
    /// Fraction of the context window that freezes the session and hands the run to a fresh one.
    #[serde(default = "default_handoff_threshold")]
    pub handoff_threshold: f64,
    /// How many feedback-loop iterations one persistent run may take before it stops.
    #[serde(default = "default_organism_iterations")]
    pub organism_max_iterations: u32,
}

fn default_handoff_threshold() -> f64 {
    0.82
}

fn default_organism_iterations() -> u32 {
    8
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct PermissionConfig {
    /// readonly | ask | auto | yolo
    pub mode: String,
    /// Mode used by unattended scheduled jobs. With "ask", anything that needs approval is not done
    /// but kept in a "waiting for you" list; with "readonly" it is simply refused.
    pub daemon_mode: String,
    /// Glob rules "tool:summary", e.g. "shell:git status*", "write_file:notes/**".
    pub allow: Vec<String>,
    pub deny: Vec<String>,
    /// Globs that ask every time, in every mode. Losing one would loosen Heron, the way a never rule does.
    pub ask: Vec<String>,
    /// Nothing asks and commands run without the sandbox, in conversations the owner types at this
    /// computer (see [`crate::permissions::Policy::unbound`]). Turned on only by the owner in Settings.
    pub unrestricted: bool,
    /// How long unrestricted mode stays on, in seconds. 0 uses [`DEFAULT_UNRESTRICTED_FOR_SECS`].
    pub unrestricted_for_secs: u64,
    /// Unix time when unrestricted mode ends. 0 when it is off and no expiry is waiting to be shown.
    pub unrestricted_until: i64,
}

/// Default lifetime of unrestricted mode: four hours.
pub const DEFAULT_UNRESTRICTED_FOR_SECS: u64 = 4 * 60 * 60;

impl PermissionConfig {
    /// The configured lifetime, or the default when the setting is 0.
    pub fn unrestricted_duration_secs(&self) -> u64 {
        if self.unrestricted_for_secs == 0 {
            DEFAULT_UNRESTRICTED_FOR_SECS
        } else {
            self.unrestricted_for_secs
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerConfig {
    pub bind: String,
    pub port: u16,
    /// How long a live approval waits for an answer before it is parked for later.
    pub approval_timeout_secs: u64,
    /// The owner's own certificate chain and private key (PEM), for HTTPS on a `bind` beyond this
    /// computer. Both or neither: without them Heron makes its own, in `<home>/tls/`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tls_cert: Option<PathBuf>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tls_key: Option<PathBuf>,
    /// Serve plain HTTP on a `bind` beyond this computer. Only for a network that encrypts by itself,
    /// such as a Tailscale address: the token and every reply cross it readable.
    pub allow_plain_http: bool,
    /// The name or address the owner's phone reaches this computer at over the internet, for a Heron on
    /// a server. The Mac finds its own addresses.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub phone_host: Option<String>,
    /// The relay that hands sealed notifications to Apple (`packaging/relay`). Heron's own when this is not set;
    /// an empty text sends none.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub push_relay: Option<String>,
    /// The relay the owner's phones come in through when they are away from home. It carries their
    /// HTTPS and can't read it. Heron's own when this is not set; with an empty text a phone needs the
    /// same network or Tailscale.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub phone_relay: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct McpConfig {
    pub servers: BTreeMap<String, McpServerConfig>,
    /// Names the owner has pinned as trusted. Empty unless they add one.
    /// `mcp-serve` pins programs that connect to `heron mcp-serve`. A server name
    /// pins that server. Anything not listed stays untrusted and taints the turn.
    pub trusted: Vec<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct McpServerConfig {
    pub command: String,
    pub args: Vec<String>,
    pub env: BTreeMap<String, String>,
    /// Trusted servers' tools run without asking (still subject to deny rules).
    pub trust: bool,
    /// Working directory. Empty means the agent's workspace.
    pub cwd: String,
    /// Extra folders this server may read. Heron's home, Refused paths and secrets stay closed.
    pub read: Vec<String>,
    /// Extra folders this server may change. The same paths stay closed.
    pub write: Vec<String>,
    /// `stdio` when empty. `http` speaks MCP Streamable HTTP and does not start a process.
    pub transport: String,
    /// Streamable HTTP endpoint. Empty for a stdio server.
    pub url: String,
    /// Public OAuth 2.1 client id for a remote server. Empty until the owner sets one.
    pub oauth_client_id: String,
    /// Scopes to request. Empty uses the scopes the server advertises.
    pub oauth_scopes: Vec<String>,
    /// How many times each of this server's tools may run. A number set here is a stop until
    /// Heron restarts. 0 uses the built-in cap (32) for a server elsewhere, which starts again every
    /// hour, and no cap for a server on this computer. The same goes for the three below.
    pub max_calls: u32,
    /// How many of those calls may happen inside one rate window. 0 uses the built-in cap.
    pub max_calls_per_window: u32,
    /// Rate window length, in seconds. 0 uses the built-in window.
    pub budget_window_secs: u64,
    /// Largest tool result, in bytes, that may be kept. 0 uses the built-in cap.
    /// A result over this cap is refused. A smaller result that is still over the conversation's
    /// offload threshold is stored through the tool-output seam.
    pub max_output_bytes: usize,
}

impl McpServerConfig {
    /// A remote server spoken over Streamable HTTP. A stdio server keeps its command and is not this.
    pub fn streamable_http(&self) -> bool {
        let transport = self.transport.trim();
        if transport.eq_ignore_ascii_case("http") || transport.eq_ignore_ascii_case("streamable-http") {
            return true;
        }
        transport.is_empty() && !self.url.trim().is_empty() && self.command.trim().is_empty()
    }
}

impl Default for Config {
    fn default() -> Self {
        Config {
            llm: LlmConfig::default(),
            agent: AgentConfig::default(),
            permissions: PermissionConfig::default(),
            server: ServerConfig::default(),
            mcp: McpConfig::default(),
            sources: SourcesConfig::default(),
            telegram: TelegramConfig::default(),
            computer: ComputerConfig::default(),
            conversations: ConversationsConfig::default(),
            evolution: EvolutionConfig::default(),
            inherit: InheritConfig::default(),
            axiom: crate::axiom::AxiomConfig::default(),
            trace: TraceConfig::default(),
            home: default_home(),
            loaded_rules: None,
            revision: 0,
        }
    }
}

/// Where the key for a model call comes from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyFrom {
    /// A model account's own key, kept for that account's address.
    Account,
    /// The key the owner entered in Settings or the first-run guide.
    Saved,
    /// A key Heron found in this environment variable; nobody entered it in the app.
    Environment(String),
}

/// Each known provider's host and the environment variable that conventionally holds its key.
const PROVIDER_KEY_VARS: [(&str, &str); 3] = [("openrouter.ai", "OPENROUTER_API_KEY"), ("api.openai.com", "OPENAI_API_KEY"), ("api.anthropic.com", "ANTHROPIC_API_KEY")];

impl LlmConfig {
    /// The provider to start with when there is no config file yet: the one whose key is set.
    fn found(is_set: impl Fn(&str) -> bool) -> LlmConfig {
        if is_set("OPENROUTER_API_KEY") || !is_set("OPENAI_API_KEY") {
            return LlmConfig::default();
        }
        LlmConfig { base_url: "https://api.openai.com/v1".into(), api_key_env: "OPENAI_API_KEY".into(), model: "gpt-5.5".into(), ..Default::default() }
    }

    /// Keep the key variable from belonging to a different host than the endpoint. An environment key
    /// wins over the saved one, so a known provider's variable left behind after the endpoint changed
    /// would send that provider's key to the new host: a 401 at another known provider, a leaked key at
    /// a custom one, and `HERON_API_KEY` left behind by a custom host would be used for a known provider.
    /// A known endpoint gets its own provider's variable; any other host gets the neutral `HERON_API_KEY`.
    /// Both directions apply only to the names Heron manages (the provider variables and `HERON_API_KEY`);
    /// a variable the user picked themselves is never touched.
    pub fn align_key_env(&mut self) {
        let Some(host) = url::Url::parse(&self.base_url).ok().and_then(|u| u.host_str().map(str::to_ascii_lowercase)) else { return };
        if self.api_key_env != "HERON_API_KEY" && !PROVIDER_KEY_VARS.iter().any(|(_, var)| *var == self.api_key_env) {
            return;
        }
        self.api_key_env = PROVIDER_KEY_VARS.iter().find(|(h, _)| *h == host).map_or("HERON_API_KEY", |(_, var)| var).to_string();
    }

    /// Point at another endpoint. The keys in use until now stay with the server they were for.
    pub fn move_to(&mut self, base_url: String) {
        let origin = crate::accounts::origin;
        if let Some(before) = origin(&self.base_url).filter(|b| origin(&base_url).as_ref() != Some(b)) {
            if self.key_saved_for.is_empty() {
                self.key_saved_for = before.clone();
            }
            if let Some((key, _)) = self.key_in_environment().filter(|(key, _)| !self.env_key_for.ends_with(&fingerprint(key))) {
                self.env_key_for = format!("{before} {}", fingerprint(&key));
            }
        }
        self.base_url = base_url;
        self.align_key_env();
    }

    /// The key found in the environment, and the variable that holds it.
    fn key_in_environment(&self) -> Option<(String, String)> {
        ["HERON_API_KEY", &self.api_key_env].iter().find_map(|name| Some((usable_key(std::env::var(name).ok()?)?, name.to_string())))
    }

    /// The key from the environment, unless it was in use at another server.
    fn environment_key(&self) -> Option<(String, String)> {
        let here = crate::accounts::origin(&self.base_url).unwrap_or_default();
        self.key_in_environment().filter(|(key, _)| match self.env_key_for.split_once(' ') {
            Some((server, print)) => print != fingerprint(key) || server == here,
            None => true,
        })
    }

    /// Whether the saved key may go to the endpoint.
    pub fn saved_key_fits(&self) -> bool {
        self.key_saved_for.is_empty() || crate::accounts::origin(&self.base_url).is_some_and(|here| here == self.key_saved_for)
    }

    /// Whether a key may be sent to the endpoint: not in the clear over the internet.
    pub fn endpoint_takes_a_key(&self) -> bool {
        url::Url::parse(&self.base_url).map_or(true, |url| url.scheme() != "http" || on_the_owners_network(&url))
    }
}

/// Tells one key from another without giving it away.
fn fingerprint(key: &str) -> String {
    crate::util::sha256_hex(format!("heron api key {key}").as_bytes())[..16].to_string()
}

/// An empty or blank value counts as unset, so it cannot hide the next source or be reported as a key
/// the HTTP client can send.
fn usable_key(key: String) -> Option<String> {
    let key = key.trim();
    (!key.is_empty()).then(|| key.to_string())
}

/// This computer, or one on the same private network.
fn on_the_owners_network(url: &url::Url) -> bool {
    match url.host() {
        Some(url::Host::Domain(name)) => {
            let name = name.trim_end_matches('.').to_ascii_lowercase();
            !name.contains('.') || [".local", ".lan", ".internal", ".home.arpa", ".localhost", ".ts.net"].iter().any(|end| name.ends_with(end))
        }
        // 100.64.0.0/10 is what Tailscale gives its computers.
        Some(url::Host::Ipv4(ip)) => ip.is_loopback() || ip.is_private() || ip.is_link_local() || (ip.octets()[0] == 100 && ip.octets()[1] & 0xc0 == 64),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback() || ip.segments()[0] & 0xfe00 == 0xfc00 || ip.segments()[0] & 0xffc0 == 0xfe80,
        None => false,
    }
}

impl Default for LlmConfig {
    fn default() -> Self {
        LlmConfig {
            base_url: "https://openrouter.ai/api/v1".into(),
            api_key_env: "OPENROUTER_API_KEY".into(),
            env_key_for: String::new(),
            model: "anthropic/claude-sonnet-5.5".into(),
            fallback_models: vec![],
            switch_accounts: true,
            fast_model: String::new(),
            deep_model: String::new(),
            embedding_model: String::new(),
            max_tokens: 8192,
            request_timeout_secs: 300,
            max_retries: 3,
            provider: "http".into(),
            cli_command: String::new(),
            cli_model: String::new(),
            cli_config_dir: String::new(),
            cli_allow_agent_tools: false,
            cli_allow_api_key: ApiKeyAllow::default(),
            cli_subscription: BTreeMap::new(),
            allow_unattended_subscription: false,
            cli_args: vec![],
            thinking: "adaptive".into(),
            account: String::new(),
            key_saved_for: String::new(),
            other_config_dirs: vec![],
        }
    }
}

impl Default for AgentConfig {
    fn default() -> Self {
        AgentConfig {
            name: "Heron".into(),
            max_steps: 40,
            context_tokens: 100_000,
            auto_memory: true,
            max_delegate_depth: 2,
            tool_timeout_secs: 120,
            max_tool_output_chars: 30_000,
            tool_output_offload_bytes: default_tool_output_offload_bytes(),
            tool_output_preview_lines: default_tool_output_preview_lines(),
            notify_command: String::new(),
            shell: String::new(),
            shell_backend: "host".into(),
            shell_env: vec![],
            sandbox: "auto".into(),
            browser: String::new(),
            browser_visible: false,
            copies_dir: String::new(),
            browser_minimized: false,
            workspace: String::new(),
            neural_memory: false,
            ambient_context: true,
            reflect: false,
            proactive: "off".into(),
            proactive_interval_mins: 30,
            proactive_allow: vec!["write_file:*".into(), "edit_file:*".into()],
            proactive_quiet_secs: 180,
            proactive_sources: vec![],
            proactive_daily_cap: 8,
            proactive_open_cap: 5,
            background_tokens_per_day: 150_000,
            daily_token_limit: 0,
            monthly_token_limit: 0,
            routing: "auto".into(),
            thinking_effort: "off".into(),
            max_repeats: 4,
            egress: "allowlist".into(),
            egress_allow: crate::egress::DEFAULT_ALLOW.iter().map(|h| h.to_string()).collect(),
            work_folders: vec![],
            ask_outside_sandbox: false,
            deny_local_ports: vec![],
            morning_brief: false,
            morning_brief_at: "08:00".into(),
            watch_next_meeting: false,
            watch_calendar_conflicts: false,
            watch_urgent_mail: false,
            call_morning: false,
            call_morning_at: "08:00".into(),
            call_weekends: false,
            call_waiting: false,
            call_mail: false,
            quiet_hours: String::new(),
            keep_working: false,
            local_reviewer: false,
            wake_word: false,
            wake_phrase: "heron".into(),
            run_snapshots: false,
            crash_reports: false,
            agent_link: false,
            link_owner_verdict: false,
            voice_engine: crate::voices::AgentVoice::default().engine,
            voice_id: crate::voices::AgentVoice::default().voice_id,
            espeak_path: String::new(),
            read_replies_aloud: false,
            urgent_senders: vec![],
            code_mode: true,
            model_context_limit: 0,
            handoff_threshold: default_handoff_threshold(),
            organism_max_iterations: default_organism_iterations(),
        }
    }
}

impl AgentConfig {
    /// The loop guard and sandbox-network settings, checked as a whole. The settings API reports the
    /// same messages.
    pub fn validate_safety(&self) -> Result<()> {
        if self.max_repeats == 1 {
            bail!("max_repeats must be 0 or at least 2.");
        }
        if !matches!(self.egress.as_str(), "allowlist" | "open") {
            bail!("egress must be \"allowlist\" or \"open\".");
        }
        for entry in &self.egress_allow {
            validate_egress_host(entry)?;
        }
        if self.deny_local_ports.contains(&0) {
            bail!("Port 0 can't be denied.");
        }
        for folder in &self.work_folders {
            validate_work_folder(folder)?;
        }
        if !matches!(self.shell_backend.as_str(), "" | "host" | "vm") {
            bail!("shell_backend must be \"host\" or \"vm\".");
        }
        if !self.handoff_threshold.is_finite() || self.handoff_threshold <= 0.0 || self.handoff_threshold > 1.0 {
            bail!("handoff_threshold must be greater than 0 and at most 1.");
        }
        if self.organism_max_iterations == 0 {
            bail!("organism_max_iterations must be at least 1.");
        }
        Ok(())
    }

    /// `host` or `vm`. An empty value, from a config written before this setting existed, is `host`.
    /// Anything else is `invalid`, and the shell then refuses to run rather than guessing.
    pub fn shell_target(&self) -> &'static str {
        match self.shell_backend.as_str() {
            "" | "host" => "host",
            "vm" => "vm",
            _ => "invalid",
        }
    }
}

/// A work folder is written as a full path (or from `~`), and is never the home folder, a disk or
/// anything above them. Whether it exists is not checked: a disk may be away for now.
pub fn validate_work_folder(raw: &str) -> Result<()> {
    let folder = crate::permissions::expand_tilde(raw.trim());
    if !folder.is_absolute() {
        bail!("A work folder needs its full path: {raw}.");
    }
    if crate::permissions::too_broad(&folder) {
        bail!("{raw} is too broad to be a work folder. Choose a folder inside it.");
    }
    Ok(())
}

/// An egress allowlist entry: an exact host name, or `*.` followed by at least two labels. An IP
/// address, a port, a URL or an empty entry is not a host name.
pub fn validate_egress_host(entry: &str) -> Result<()> {
    let refused = || anyhow::anyhow!("Not a host name: {entry}.");
    let (wildcard, name) = match entry.strip_prefix("*.") {
        Some(rest) => (true, rest),
        None => (false, entry),
    };
    if name.is_empty() || name.len() > 253 || name.parse::<std::net::IpAddr>().is_ok() {
        return Err(refused());
    }
    let labels: Vec<&str> = name.split('.').collect();
    let well_formed = |l: &&str| (1..=63).contains(&l.len()) && l.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') && !l.starts_with('-') && !l.ends_with('-');
    let numeric_tail = labels.last().is_some_and(|l| l.bytes().all(|b| b.is_ascii_digit()));
    if !labels.iter().all(well_formed) || numeric_tail || (wildcard && labels.len() < 2) {
        return Err(refused());
    }
    Ok(())
}

impl Default for PermissionConfig {
    fn default() -> Self {
        PermissionConfig { mode: "ask".into(), daemon_mode: "ask".into(), allow: vec![], deny: vec![], ask: vec![], unrestricted: false, unrestricted_for_secs: DEFAULT_UNRESTRICTED_FOR_SECS, unrestricted_until: 0 }
    }
}

impl Default for ServerConfig {
    fn default() -> Self {
        ServerConfig { bind: "127.0.0.1".into(), port: 7878, approval_timeout_secs: 900, tls_cert: None, tls_key: None, allow_plain_http: false, phone_host: None, push_relay: None, phone_relay: None }
    }
}

/// Set in `saved` every value that differs between `old` and `new`, leaving the rest of `saved` alone.
/// Tables are compared key by key. A list is written whole when `saved` still holds `old`; otherwise
/// only the items `new` adds to or removes from `old` are applied to `saved`. Any other value (a
/// string, a number) is changed as a whole.
fn apply_changes(saved: &mut toml::Value, old: &toml::Value, new: &toml::Value) {
    use toml::Value;
    if old == new {
        return;
    }
    if let (Value::Array(old_items), Value::Array(new_items), Value::Array(saved_items)) = (old, new, &mut *saved) {
        // Another Heron on this home may have changed the list since this one read it: apply only
        // what this one added and removed, so its stale copy of the rest is never written back.
        if old != &Value::Array(saved_items.clone()) {
            saved_items.retain(|v| !(old_items.contains(v) && !new_items.contains(v)));
            for v in new_items.iter().filter(|v| !old_items.contains(v)) {
                if !saved_items.contains(v) {
                    saved_items.push(v.clone());
                }
            }
            return;
        }
    }
    let (Value::Table(old), Value::Table(new)) = (old, new) else {
        *saved = new.clone();
        return;
    };
    if !saved.is_table() {
        *saved = Value::Table(Default::default());
    }
    let Value::Table(saved) = saved else { return };
    for key in old.keys().chain(new.keys().filter(|k| !old.contains_key(*k))) {
        match (old.get(key), new.get(key)) {
            (Some(o), Some(n)) => match saved.get_mut(key) {
                Some(s) => apply_changes(s, o, n),
                None if o != n => {
                    saved.insert(key.clone(), n.clone());
                }
                None => {}
            },
            (None, Some(n)) => {
                saved.insert(key.clone(), n.clone());
            }
            (Some(_), None) => {
                saved.remove(key);
            }
            (None, None) => {}
        }
    }
}

/// The value at a dotted path (`"permissions.mode"`) in a table of settings.
fn toml_get<'a>(value: &'a toml::Value, path: &str) -> Option<&'a toml::Value> {
    path.split('.').try_fold(value, |v, key| v.get(key))
}

/// Set the value at a dotted path, creating the tables on the way.
fn toml_set(value: &mut toml::Value, path: &str, new: toml::Value) {
    let mut keys: Vec<&str> = path.split('.').collect();
    let Some(last) = keys.pop() else { return };
    let mut at = value;
    for key in keys {
        let Some(table) = at.as_table_mut() else { return };
        at = table.entry(key).or_insert_with(|| toml::Value::Table(Default::default()));
    }
    if let Some(table) = at.as_table_mut() {
        table.insert(last.to_string(), new);
    }
}

/// How long anything waits for `config.lock` before it gives up.
pub const CONFIG_LOCK_WAIT: std::time::Duration = std::time::Duration::from_secs(5);

/// A held `config.lock`, released when this is dropped. A lock belongs to the open file, not to this
/// handle: a child process that another thread starts holds a copy of every open file between `fork`
/// and `exec`, and the lock stays held until that copy closes, even after this handle has been
/// dropped. So it is released explicitly, which frees it for every copy at once, and the next owner
/// can take it the moment this one is gone.
#[derive(Debug)]
pub(crate) struct ConfigLock(std::fs::File);

impl ConfigLock {
    /// `file`, `config.lock` opened by [`Config::open_lock_file`], which the caller has just locked.
    pub(crate) fn held(file: std::fs::File) -> Self {
        Self(file)
    }
}

impl Drop for ConfigLock {
    fn drop(&mut self) {
        let _ = self.0.unlock();
    }
}

/// Take the lock on `file` (`config.lock`), waiting at most `wait`. False when another program
/// still holds it after that.
pub(crate) fn lock_within(file: &std::fs::File, wait: std::time::Duration) -> std::io::Result<bool> {
    let deadline = std::time::Instant::now() + wait;
    loop {
        match file.try_lock() {
            Ok(()) => return Ok(true),
            Err(std::fs::TryLockError::WouldBlock) => {}
            Err(std::fs::TryLockError::Error(e)) => return Err(e),
        }
        let now = std::time::Instant::now();
        if now >= deadline {
            return Ok(false);
        }
        std::thread::sleep((deadline - now).min(std::time::Duration::from_millis(20)));
    }
}

/// The error for a change that gave up waiting for `config.lock`.
pub(crate) fn lock_timed_out(wait: std::time::Duration) -> anyhow::Error {
    anyhow::anyhow!("config.lock is still held by another program after {} s (perhaps a Heron that stopped in the middle of a save), so nothing was changed; try again, or close the other Heron", wait.as_secs())
}

pub fn default_home() -> PathBuf {
    if let Ok(h) = std::env::var("HERON_HOME") {
        return PathBuf::from(h);
    }
    dirs::home_dir().unwrap_or_else(|| PathBuf::from(".")).join(".heron")
}

/// Whether `workspace` lies in a copy of a project: in the folder for copies, or in a git worktree,
/// which a copy made before that folder was changed still is.
fn in_a_copy(workspace: &Path, cfg: &Config) -> bool {
    let real = dunce::canonicalize(workspace).unwrap_or_else(|_| workspace.to_path_buf());
    let copies = crate::project_copy::copies_dir(cfg).ok().map(|d| dunce::canonicalize(&d).unwrap_or(d));
    copies.is_some_and(|d| real.starts_with(d))
        || real.ancestors().map(|d| d.join(".git")).find(|g| g.exists()).is_some_and(|g| {
            g.is_file() && std::fs::read_to_string(&g).map_or(true, |t| t.replace('\\', "/").contains("/worktrees/"))
        })
}

impl Config {
    /// Whether it is quiet hours now, by this computer's clock.
    pub fn quiet_now(&self) -> bool {
        crate::alerts::parse_quiet(&self.agent.quiet_hours).is_some_and(|window| crate::alerts::in_quiet(crate::alerts::local_minutes(), window))
    }

    /// The folders besides `workspace` where Heron may work ([`AgentConfig::work_folders`]), as they
    /// really are now. Left out: one that is missing, too broad, or in a place Heron never opens, and
    /// one inside `workspace` or another of them, since what can change its parent could put a link
    /// to somewhere else in its place. A conversation in its own copy of a project has none, so that
    /// it can't change the project it was copied from.
    pub fn work_folders(&self, workspace: &Path) -> Vec<PathBuf> {
        if self.agent.work_folders.is_empty() || in_a_copy(workspace, self) {
            return vec![];
        }
        let named: Vec<PathBuf> = self.agent.work_folders.iter().filter(|f| validate_work_folder(f).is_ok()).map(|f| crate::permissions::expand_tilde(f.trim())).collect();
        let mut out: Vec<PathBuf> = vec![];
        for (i, folder) in named.iter().enumerate() {
            let nested = crate::permissions::is_inside(folder, workspace) || named.iter().enumerate().any(|(j, other)| i != j && folder != other && folder.starts_with(other));
            let Ok(real) = dunce::canonicalize(folder) else { continue };
            if nested || !real.is_dir() || crate::permissions::too_broad(&real) || crate::permissions::check_workspace(&real, self).is_err() || out.contains(&real) {
                continue;
            }
            out.push(real);
        }
        out
    }

    /// Load config from `$HERON_HOME/config.toml` (defaults if absent), then apply env overrides.
    pub fn load() -> Result<Config> {
        let mut cfg = Self::read_saved(&default_home())?;
        if let Ok(v) = std::env::var("HERON_MODEL") {
            cfg.llm.model = v;
        }
        if let Ok(v) = std::env::var("HERON_BASE_URL") {
            // An address from the environment goes with the key from there.
            cfg.llm.move_to(v);
            cfg.llm.env_key_for.clear();
        }
        if let Ok(v) = std::env::var("HERON_PROVIDER") {
            cfg.llm.provider = v;
        }
        if let Ok(v) = std::env::var("HERON_CLI_COMMAND") {
            cfg.llm.cli_command = v;
        }
        if let Ok(v) = std::env::var("HERON_CLI_MODEL") {
            cfg.llm.cli_model = v;
        }
        if let Ok(v) = std::env::var("HERON_MODE") {
            cfg.permissions.mode = v;
            cfg.permissions.unrestricted = false; // this run is held to the mode it was given
            cfg.permissions.unrestricted_until = 0;
        }
        if let Ok(v) = std::env::var("HERON_OTLP_ENDPOINT") {
            cfg.trace.otlp_endpoint = v;
        }
        cfg.llm.align_key_env();
        Ok(cfg)
    }

    /// The settings as saved in `<home>/config.toml` (defaults if absent), without the overrides from
    /// the environment or the command line.
    pub fn read_saved(home: &Path) -> Result<Config> {
        crate::test_isolation::refuse_real_data_dir(home);
        let home = home.to_path_buf();
        let path = home.join("config.toml");
        let mut cfg: Config = if path.exists() {
            let text = std::fs::read_to_string(&path).with_context(|| format!("reading {}", path.display()))?;
            let mut cfg: Config = toml::from_str(&text).with_context(|| {
                let previous = home.join("config.toml.previous");
                if previous.exists() {
                    format!("parsing {} (the settings from before the last save are in {}; copy that file over it to go back)", path.display(), previous.display())
                } else {
                    format!("parsing {}", path.display())
                }
            })?;
            cfg.agent.validate_safety().with_context(|| format!("checking {}", path.display()))?;
            cfg.loaded_rules = Some(SavedRules { allow: cfg.permissions.allow.clone(), deny: cfg.permissions.deny.clone() });
            cfg
        } else {
            Config { llm: LlmConfig::found(|name| std::env::var(name).is_ok()), ..Default::default() }
        };
        cfg.llm.align_key_env();
        cfg.home = home;
        Ok(cfg)
    }

    /// Apply `heron --mode` and `--model`. They hold for this run only: [`Config::save_changes`]
    /// never writes them.
    pub fn with_cli_overrides(mut self, mode: Option<&str>, model: Option<&str>) -> Result<Config> {
        if let Some(m) = mode {
            crate::permissions::Mode::parse(m)?;
            self.permissions.mode = m.to_string();
            self.permissions.unrestricted = false; // held to the mode it was given
            self.permissions.unrestricted_until = 0;
        }
        if let Some(m) = model {
            self.llm.model = m.to_string();
        }
        Ok(self)
    }

    /// Save the settings that differ between `before` and `self`, and only those: the file is read
    /// again and each changed field is set in it. A value that came from the command line or the
    /// environment (`--mode yolo`, `--model`, `HERON_MODEL`) is in both and is never written.
    ///
    /// `chosen` names fields the user set explicitly (`"permissions.mode"`): they are written as they
    /// are in `self` even when `before` already held the same value, as it does under an override.
    /// A list field is merged (see [`apply_changes`]), so this never writes back a whole list that
    /// another Heron on this home has changed since. The file is read and written under
    /// [`Config::lock_file`]. Returns the settings as written.
    pub fn save_changes(&self, before: &Config, chosen: &[&str]) -> Result<Config> {
        let _lock = self.lock_file()?;
        self.save_changes_held(before, chosen, &[])
    }

    /// [`Config::save_changes`], with [`Config::lock_file`] already held. Each of `members` is
    /// `(list, item, present)`: after the merge, `item` is put in the list at the dotted path `list`
    /// when `present` (at the end, if it is not there yet) and taken out of it otherwise, whatever
    /// `before` held. A choice the user just made is written this way even when this copy of the
    /// settings already matched it and another Heron has changed the file since.
    ///
    /// The "never" rules in `self` are not written for being in memory: `App` passes the ones saved
    /// in `heron.db` as `members`, so a copy that is out of date cannot put back a lifted one.
    pub(crate) fn save_changes_held(&self, before: &Config, chosen: &[&str], members: &[(&str, &str, bool)]) -> Result<Config> {
        let (old, new) = (toml::Value::try_from(before)?, toml::Value::try_from(self)?);
        let mut saved = toml::Value::try_from(Self::read_saved(&self.home)?)?;
        apply_changes(&mut saved, &old, &new);
        for path in chosen {
            if let Some(value) = toml_get(&new, path) {
                toml_set(&mut saved, path, value.clone());
            }
        }
        for (path, item, present) in members {
            let mut list = toml_get(&saved, path).and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let item = toml::Value::String(item.to_string());
            if *present {
                if !list.contains(&item) {
                    list.push(item);
                }
            } else {
                list.retain(|v| *v != item);
            }
            toml_set(&mut saved, path, toml::Value::Array(list));
        }
        let mut merged: Config = saved.try_into().context("the changed settings could not be combined with the saved ones; nothing was saved")?;
        merged.home = self.home.clone();
        merged.write_file()?;
        Ok(merged)
    }

    /// Hold the lock that every Heron on this home takes to read-and-write `config.toml`, until the
    /// returned guard is dropped (see [`ConfigLock`]). It is a file of its own: `config.toml` is
    /// replaced by a rename on each save, so a lock on it would not outlive the save. A second handle
    /// on it blocks even within one program, so whoever holds it calls [`Config::save_changes_held`],
    /// not `save_changes`.
    ///
    /// It is waited for at most [`CONFIG_LOCK_WAIT`]: a Heron stopped in the middle of a save must not
    /// stall every other one. Still held after that, it is an error, and nothing is saved.
    pub(crate) fn lock_file(&self) -> Result<ConfigLock> {
        self.lock_file_within(CONFIG_LOCK_WAIT)
    }

    /// [`Config::lock_file`], waiting at most `wait`.
    pub(crate) fn lock_file_within(&self, wait: std::time::Duration) -> Result<ConfigLock> {
        let file = self.open_lock_file()?;
        let path = self.home.join("config.lock");
        if !lock_within(&file, wait).with_context(|| format!("locking {}", path.display()))? {
            return Err(lock_timed_out(wait));
        }
        Ok(ConfigLock::held(file))
    }

    /// The file [`Config::lock_file`] locks, opened (and the home folder made) but not yet locked,
    /// for a caller that waits for it in its own way.
    pub(crate) fn open_lock_file(&self) -> Result<std::fs::File> {
        self.ensure_home()?;
        let path = self.home.join("config.lock");
        std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(&path).with_context(|| format!("opening {}", path.display()))
    }

    pub fn api_key(&self) -> Option<String> {
        self.api_key_from().map(|(key, _)| key)
    }

    /// The key the HTTP client would send, and where it comes from.
    ///
    /// A key the owner entered in the app for this endpoint comes first: it is what they chose. A key
    /// from the environment is one Heron found by itself, so it is used only when no such key is
    /// saved. A key that was saved for another endpoint is not used here at all.
    pub fn api_key_from(&self) -> Option<(String, KeyFrom)> {
        if !self.llm.account.is_empty() {
            return crate::accounts::key_for(self).map(|key| (key, KeyFrom::Account));
        }
        if !self.llm.endpoint_takes_a_key() {
            return None;
        }
        let saved = || self.llm.saved_key_fits().then(|| self.stored_api_key().and_then(usable_key)).flatten().map(|key| (key, KeyFrom::Saved));
        let found = || self.llm.environment_key().map(|(key, name)| (key, KeyFrom::Environment(name)));
        if self.llm.key_saved_for.is_empty() {
            // Saved before Heron kept what a key was entered for: the order it always had.
            return found().or_else(saved);
        }
        saved().or_else(found)
    }

    /// Why a key that is there is not used, for the messages that ask for one.
    pub fn unused_key_note(&self) -> Option<String> {
        let host = |origin: &str| origin.split("://").last().unwrap_or(origin).to_string();
        if !self.llm.endpoint_takes_a_key() {
            return Some("a key is never sent over plain http:// on the internet; use an https:// address".into());
        }
        if !self.llm.saved_key_fits() && self.stored_api_key().and_then(usable_key).is_some() {
            return Some(format!("the saved key is for {}; save one for this endpoint in Settings", host(&self.llm.key_saved_for)));
        }
        let (server, print) = self.llm.env_key_for.split_once(' ')?;
        self.llm.key_in_environment().filter(|(key, _)| fingerprint(key) == print && self.llm.environment_key().is_none())?;
        Some(format!("the key in the environment was used with {}; save one for this endpoint in Settings", host(server)))
    }

    fn secrets_path(&self) -> PathBuf {
        self.home.join("secrets.json")
    }

    /// Lock every cross-process read-modify-write of secrets.json. Keep this
    /// owner-only lock file in place: unlinking a locked inode can split the
    /// lock domain between processes sharing the same HERON_HOME.
    fn lock_legacy_secrets_file(&self) -> Result<std::fs::File> {
        self.ensure_home()?;
        let home = std::fs::canonicalize(&self.home)?;
        let path = home.join("secrets-json-write.lock");
        let mut options = std::fs::OpenOptions::new();
        options.read(true).write(true).create(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let file = options.open(&path)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
        }
        file.lock().with_context(|| format!("could not lock {}", path.display()))?;
        Ok(file)
    }

    /// The fallback secrets file. A file that is there but cannot be read or understood is an error,
    /// never "no secrets": treating it as empty would let the next save wipe every other key in it.
    fn read_file_secrets(&self) -> Result<serde_json::Map<String, serde_json::Value>> {
        crate::test_isolation::refuse_real_data_dir(&self.home);
        let path = self.secrets_path();
        match std::fs::read_to_string(&path) {
            Ok(t) if t.trim().is_empty() => Ok(Default::default()),
            Ok(t) => serde_json::from_str(&t).with_context(|| format!("{} is damaged; fix or remove it before saving a key", path.display())),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Default::default()),
            Err(e) => Err(e).with_context(|| format!("could not read {}", path.display())),
        }
    }

    fn file_secrets(&self) -> serde_json::Map<String, serde_json::Value> {
        self.read_file_secrets().unwrap_or_default()
    }

    /// Replace the file in one step (write a private temporary file, then rename it over the old one),
    /// so a crash or a second writer can never leave half a file behind.
    fn write_file_secrets(&self, all: &serde_json::Map<String, serde_json::Value>) -> Result<()> {
        crate::test_isolation::refuse_real_data_dir(&self.home);
        let path = self.secrets_path();
        if all.is_empty() {
            return match std::fs::remove_file(&path) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e).with_context(|| format!("could not remove {}", path.display())),
                _ => Ok(()),
            };
        }
        let tmp = self.home.join(format!("secrets.json.tmp-{}", std::process::id()));
        let written = (|| -> Result<()> {
            use std::io::Write;
            let mut opts = std::fs::OpenOptions::new();
            opts.write(true).create(true).truncate(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                opts.mode(0o600);
            }
            let mut f = opts.open(&tmp)?;
            f.write_all(serde_json::Value::Object(all.clone()).to_string().as_bytes())?;
            f.sync_all()?;
            drop(f);
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))?;
            }
            std::fs::rename(&tmp, &path)?;
            Ok(())
        })();
        if written.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        written.with_context(|| format!("could not save {}", path.display()))
    }

    /// The key for `heron.db`. On macOS and Windows it is kept in the credential store. Where that
    /// store cannot hold it, and for a home in the system's temporary folder, it is an owner-only
    /// `db.key` file in the Heron folder. Created once.
    pub fn database_key(home: &Path) -> Result<String> {
        crate::test_isolation::refuse_real_data_dir(home);
        // macOS reports the same folder as /var and /private/var. The key must not change
        // between the path SQLite records and the path the caller used.
        let canonical = dunce::canonicalize(home).unwrap_or_else(|_| home.to_path_buf());
        // A restore upgrades an older copy in a folder of its own, for the home around that folder.
        let home = match canonical.file_name().zip(canonical.parent()) {
            Some((name, around)) if name.to_string_lossy().starts_with(crate::app::RESTORING_PREFIX) => around,
            _ => canonical.as_path(),
        };
        // Held across the read so two first callers cannot each mint a key.
        let mut cache = DATABASE_KEYS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(cached) = cache.get(home) {
            return Ok(cached.clone());
        }
        // A sandboxed process can leave the Security framework waiting on a prompt nobody can
        // answer. Give the store a moment, then a fresh home keeps the key in a file.
        let read = vault_answer({
            let home = home.to_path_buf();
            move || vault::get_checked(&home, "heron_db_key")
        });
        let fresh = !home.join("heron.db").exists() && !home.join("db.key").is_file();
        match read {
            Some(Ok(Some(existing))) => {
                let existing = existing.trim().to_string();
                if database_key_ok(&existing) {
                    cache.insert(home.to_path_buf(), existing.clone());
                    return Ok(existing);
                }
                // Something is stored that may be the real key in a shape we do not read; minting over it would orphan the database.
                if !existing.is_empty() {
                    anyhow::bail!("the database key stored in {} is not a 64-digit hex key; refusing to replace it", vault::NAME);
                }
            }
            Some(Ok(None)) => {}
            // A key may already be stored; minting now would overwrite it and orphan the database.
            // A fresh home is the exception: nothing exists to orphan, and the read can fail because
            // this process is sandboxed away from the Keychain. The file key below is then the copy.
            Some(Err(e)) if vault_usable(home) => {
                let lower = e.to_ascii_lowercase();
                let blocked = ["operation not permitted", "not allowed", "notallowed", "sandbox", "osstatus", "interaction", "errsec", "did not answer"].iter().any(|m| lower.contains(m));
                if !(blocked && fresh) {
                    anyhow::bail!("could not read the database key from {}: {e}", vault::NAME);
                }
            }
            None if vault_usable(home) && !fresh => {
                anyhow::bail!("could not read the database key from {}: the credential store did not answer", vault::NAME);
            }
            Some(Err(_)) | None => {}
        }
        let file = home.join("db.key");
        match std::fs::read_to_string(&file) {
            Ok(raw) => {
                let text = raw.trim().to_string();
                if database_key_ok(&text) {
                    cache.insert(home.to_path_buf(), text.clone());
                    return Ok(text);
                }
                // A non-empty value that is not a key may be the real key in a shape we do not read.
                // Minting over it would orphan every row encrypted under it. An empty file is not a key.
                if !text.is_empty() {
                    anyhow::bail!("the database key stored in {} is not a 64-digit hex key; refusing to replace it", file.display());
                }
            }
            Err(e) if e.kind() != std::io::ErrorKind::NotFound && file.exists() => {
                anyhow::bail!("could not read the database key from {}: {e}", file.display());
            }
            Err(_) => {}
        }
        let key = new_database_key();
        // A temporary home keeps the key beside its database, so both go when the folder does. In the
        // credential store it would stay for good. (Unit tests run in temporary homes against a
        // stand-in store, and must see the path a real home takes.)
        let throwaway = cfg!(not(test)) && crate::test_isolation::is_temporary(home);
        let stored = !throwaway
            && vault_answer({
                let home = home.to_path_buf();
                let key = key.clone();
                move || vault::set(&home, "heron_db_key", &key)
            })
            .unwrap_or(false);
        if stored {
            let _ = std::fs::remove_file(&file);
            cache.insert(home.to_path_buf(), key.clone());
            return Ok(key);
        }
        std::fs::create_dir_all(home)?;
        let tmp = home.join(format!("db.key.tmp-{}", std::process::id()));
        std::fs::write(&tmp, &key)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))?;
        }
        std::fs::rename(&tmp, &file)?;
        cache.insert(home.to_path_buf(), key.clone());
        Ok(key)
    }

    /// A secret saved from the app. Kept in the operating system's credential store (macOS Keychain,
    /// Windows Credential Manager) where there is one; otherwise in an owner-only file in the Heron folder.
    pub fn secret(&self, name: &str) -> Option<String> {
        #[cfg(test)]
        if FORBID_SECRET_READS.get() {
            panic!("a secret was read while startup must not touch the keychain");
        }
        vault::get(&self.home, name).or_else(|| self.file_secrets().get(name).and_then(|k| k.as_str()).filter(|k| !k.is_empty()).map(|k| k.to_string()))
    }

    /// [`Config::secret`], except that a store that cannot be read right now (a locked Keychain, a
    /// damaged secrets file) is an error instead of "no secret". A Telegram token still saved under
    /// its pre-canonical alias key counts as saved.
    pub fn secret_checked(&self, name: &str) -> Result<Option<String>> {
        if self.vault_available() {
            let saved = vault::get_checked(&self.home, name)
                .map_err(|e| anyhow::anyhow!("could not read '{name}' from {}: {e}", vault::NAME))?;
            if saved.is_some() {
                return Ok(saved);
            }
        }
        Ok(self.read_file_secrets()?.get(name).and_then(|k| k.as_str()).filter(|k| !k.is_empty()).map(str::to_string))
    }

    /// Save (or with an empty value, remove) a secret.
    pub fn store_secret(&self, name: &str, value: &str) -> Result<()> {
        // Serialize both same-process and cross-process read-modify-write operations.
        let _one_at_a_time = LEGACY_SECRETS_WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let _file_lock = self.lock_legacy_secrets_file()?;
        self.ensure_home()?;
        let value = value.trim();
        let mut file = self.read_file_secrets()?;
        if value.is_empty() {
            vault::delete(&self.home, name).map_err(|e| anyhow::anyhow!("could not remove '{name}' from {}: {e}", vault::NAME))?;
            file.remove(name);
        } else if vault::set(&self.home, name, value) {
            file.remove(name); // never keep a second copy on disk
        } else {
            file.insert(name.to_string(), serde_json::Value::String(value.to_string()));
        }
        self.write_file_secrets(&file)
    }

    /// Remove only the legacy plaintext copy of a secret, without touching
    /// the native credential vault. Call this before deleting the vault item
    /// so a failed file cleanup cannot leave a stale plaintext credential.
    pub fn clear_legacy_secret(&self, name: &str) -> Result<()> {
        let _one_at_a_time = LEGACY_SECRETS_WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let _file_lock = self.lock_legacy_secrets_file()?;
        self.ensure_home()?;
        let mut file = self.read_file_secrets()?;
        if file.remove(name).is_some() {
            self.write_file_secrets(&file)?;
        }
        Ok(())
    }

    /// Where secrets are kept on this computer, for display.
    /// A key that the system's vault did not take is in Heron's own file, and this says so.
    pub fn secret_storage(&self) -> String {
        if cfg!(not(any(target_os = "macos", windows))) && crate::file_vault::key_file().is_some() {
            return "an encrypted vault in the Heron folder".to_string();
        }
        let in_file = cfg!(any(target_os = "macos", windows)) && self.read_file_secrets().is_ok_and(|kept| kept.values().any(|v| v.as_str().is_some_and(|v| !v.is_empty())));
        if in_file {
            format!("{}, or an owner-only file in the Heron folder where that refused it", vault::NAME)
        } else {
            vault::NAME.to_string()
        }
    }

    /// Store a connector credential only in a verified OS credential vault.
    ///
    /// Config::store_secret intentionally has a file fallback for legacy model
    /// keys. Connector/web-login credentials MUST NOT use that fallback:
    /// on Linux without the encrypted vault (`HERON_VAULT_KEY_FILE`, see
    /// `file_vault.rs`), storing a new connector API key is refused.
    pub fn store_vault_only_secret(&self, name: &str, value: &str) -> Result<()> {
        let _one_at_a_time = LEGACY_SECRETS_WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        if !self.vault_available() {
            anyhow::bail!("Secure connector vault is not available on this OS. An encrypted vault must be configured first (HERON_VAULT_KEY_FILE, see docs/features/cloud-bots.md).");
        }
        let _file_lock = self.lock_legacy_secrets_file()?;
        self.ensure_home()?;
        // Inspect the legacy store BEFORE writing to Keychain/Credential
        // Manager. A damaged file must never turn a failed API response into
        // a newly installed secret that the user believes was rejected.
        let mut file = self.read_file_secrets()?;
        let mut store = NativeCredential { home: &self.home, name };
        crate::credential_transaction::replace(&mut store, value, || {
            if file.remove(name).is_some() {
                self.write_file_secrets(&file)?;
            }
            Ok(())
        })
    }

    /// Revoke and verify absence without depending on the legacy plaintext file.
    pub fn delete_vault_only_secret(&self, name: &str) -> Result<()> {
        if self.vault_available() {
            let mut store = NativeCredential { home: &self.home, name };
            crate::credential_transaction::delete_verified(&mut store)
        } else {
            // No connector key can have been stored in this unsupported backend.
            vault::delete(&self.home, name).map_err(anyhow::Error::msg)
        }
    }

    /// Metadata-only status; never exposes the actual credential to an API.
    pub fn vault_only_secret_present(&self, name: &str) -> bool {
        vault::get(&self.home, name).is_some()
    }

    /// A vault-only entry, read so that a vault error is an error and never "absent". On a platform
    /// with no vault no such entry can exist, so the answer there is `None`. The error carries a fixed
    /// message: the OS's own text can name accounts, so it goes to the log only.
    pub fn vault_only_secret_checked(&self, name: &str) -> Result<Option<String>> {
        #[cfg(test)]
        if FORBID_SECRET_READS.get() {
            panic!("a secret was read while startup must not touch the keychain");
        }
        if !self.vault_available() {
            return Ok(None);
        }
        vault::get_checked(&self.home, name).map_err(|os| {
            eprintln!("HERON: could not read {name} from {}: {os}", vault::NAME);
            anyhow::Error::new(VaultReadError)
        })
    }

    /// A secret as the plaintext fallback file holds it, ignoring the vault. Older builds could write there.
    pub fn fallback_file_secret(&self, name: &str) -> Result<Option<String>> {
        Ok(self.read_file_secrets()?.get(name).and_then(|v| v.as_str()).filter(|v| !v.is_empty()).map(str::to_string))
    }

    /// Whether vault-only entries can be written here: an OS vault, or (tests only) the test vault.
    pub(crate) fn vault_available(&self) -> bool {
        (cfg!(any(target_os = "macos", windows)) && crate::test_isolation::may_write_vault()) || crate::file_vault::key_file().is_some() || self.test_vault_enrolled()
    }

    /// Whether this home uses the in-memory test vault. Always false outside tests.
    pub(crate) fn test_vault_enrolled(&self) -> bool {
        #[cfg(test)]
        {
            test_vault::enrolled(&self.home)
        }
        #[cfg(not(test))]
        {
            false
        }
    }

    /// Use the in-memory test vault for this home (and every clone of this config).
    #[cfg(test)]
    pub fn enroll_test_vault(&self) {
        test_vault::enroll(&self.home);
    }

    /// Fail the next vault operation of this kind on this home.
    #[cfg(test)]
    pub fn fail_next(&self, op: VaultOp) {
        test_vault::fail(&self.home, op, None);
    }

    /// Fail the next vault operation of this kind on this entry of this home.
    #[cfg(test)]
    pub fn fail_next_on(&self, op: VaultOp, name: &str) {
        test_vault::fail(&self.home, op, Some(name));
    }

    /// Make reads of a saved secret fail, as they do while the Keychain is locked, or work again.
    /// Where there is no OS vault the secrets file stands in: it is swapped for a damaged one.
    #[cfg(test)]
    pub(crate) fn fail_secret_reads_for_test(&self, name: &str, fail: bool) {
        // A home on the in-memory test vault keeps its secrets there, not in the stand-ins below.
        if self.test_vault_enrolled() {
            test_vault::set_unreadable(&self.home, name, fail);
            return;
        }
        #[cfg(any(target_os = "macos", windows))]
        {
            vault_backend::fail_reads(&vault_entry_key(&self.home, name), fail);
            if let Some(legacy) = legacy_vault_entry_key(&self.home, name) {
                vault_backend::fail_reads(&legacy, fail);
            }
        }
        #[cfg(not(any(target_os = "macos", windows)))]
        {
            // The file holds every secret, so all of them become unreadable, not only `name`.
            let _ = name;
            // Each swap is one rename, so a reader never finds the file missing in between.
            let (path, aside) = (self.secrets_path(), self.home.join("secrets.json.unreadable"));
            if fail {
                std::fs::copy(&path, &aside).unwrap();
                let damaged = self.home.join("secrets.json.damaged");
                std::fs::write(&damaged, "{damaged").unwrap();
                std::fs::rename(&damaged, &path).unwrap();
            } else {
                std::fs::rename(&aside, &path).unwrap();
            }
        }
    }

    /// Save a Telegram token the way builds before the canonical vault key did: under the key for
    /// this home's own spelling, which differs from the canonical key when the home is an alias.
    #[cfg(all(test, target_os = "macos"))]
    pub(crate) fn store_legacy_alias_secret_for_test(&self, name: &str, value: &str) {
        let legacy = legacy_vault_entry_key(&self.home, name).expect("the home is an alias");
        vault_backend::write(&legacy, value).unwrap();
    }

    pub fn stored_api_key(&self) -> Option<String> {
        self.secret("api_key")
    }

    pub fn store_api_key(&self, key: &str) -> Result<()> {
        self.store_secret("api_key", key)
    }

    /// Persist the current settings to config.toml.
    ///
    /// The new file is written beside the old one, flushed, and renamed over it, so stopping half-way
    /// (a crash, a full disk) cannot leave a cut-off settings file that Heron then refuses to start
    /// with. The settings that were there are kept as `config.toml.previous`, so one bad save can be
    /// taken back by hand. Nothing is written unless it reads back as valid settings.
    pub fn save(&self) -> Result<()> {
        let _lock = self.lock_file()?;
        self.write_file()
    }

    /// [`Config::save`], with the lock already held.
    fn write_file(&self) -> Result<()> {
        use std::io::Write;
        self.ensure_home()?;
        let path = self.home.join("config.toml");
        let text = toml::to_string_pretty(self)?;
        toml::from_str::<Config>(&text).context("these settings could not be written in a form Heron can read back; nothing was saved")?;
        let tmp = self.home.join(format!("config.toml.tmp-{}-{}", std::process::id(), uuid::Uuid::new_v4().simple()));
        let written = (|| -> Result<()> {
            let mut opts = std::fs::OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                opts.mode(0o600);
            }
            let mut f = opts.open(&tmp)?;
            f.write_all(text.as_bytes())?;
            f.sync_all()?;
            drop(f);
            if path.exists() {
                // Best effort: failing to keep the old copy is no reason to refuse the new settings.
                let _ = std::fs::copy(&path, self.home.join("config.toml.previous"));
            }
            std::fs::rename(&tmp, &path)?;
            #[cfg(unix)]
            if let Ok(dir) = std::fs::File::open(&self.home) {
                let _ = dir.sync_all();
            }
            Ok(())
        })();
        if written.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        written.with_context(|| format!("could not save {}", path.display()))
    }

    /// Folder the desktop app works in when no folder was chosen on the command line.
    pub fn app_workspace(&self) -> PathBuf {
        if !self.agent.workspace.is_empty() {
            return PathBuf::from(&self.agent.workspace);
        }
        dirs::home_dir().unwrap_or_else(|| PathBuf::from(".")).join("Heron")
    }

    pub fn fast_model(&self) -> &str {
        if self.llm.fast_model.is_empty() { &self.llm.model } else { &self.llm.fast_model }
    }

    pub fn db_path(&self) -> PathBuf {
        self.home.join("heron.db")
    }

    pub fn skills_dir(&self) -> PathBuf {
        self.home.join("skills")
    }

    pub fn ensure_home(&self) -> Result<()> {
        crate::test_isolation::refuse_real_data_dir(&self.home);
        std::fs::create_dir_all(&self.home)?;
        std::fs::create_dir_all(self.skills_dir())?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            // Keys, memories and conversations live here. If the folder cannot be made private
            // (and is not already), stop rather than keep them where other accounts can read them.
            let _ = std::fs::set_permissions(&self.home, std::fs::Permissions::from_mode(0o700));
            let mode = std::fs::metadata(&self.home)?.permissions().mode();
            if mode & 0o077 != 0 {
                anyhow::bail!("{} is readable by other accounts on this computer and could not be made private (mode {:o}). Move it to a disk that supports file permissions, or set HERON_HOME.", self.home.display(), mode & 0o777);
            }
        }
        Ok(())
    }

    /// Write a commented starter config if none exists. Returns the path.
    pub fn write_default(&self) -> Result<PathBuf> {
        self.ensure_home()?;
        let path = self.home.join("config.toml");
        if !path.exists() {
            std::fs::write(&path, starter_file(&LlmConfig::found(|name| std::env::var(name).is_ok())))?;
        }
        Ok(path)
    }
}

/// The commented defaults, with the provider that was found in place of the usual one.
fn starter_file(found: &LlmConfig) -> String {
    let usual = LlmConfig::default();
    let line = |key: &str, value: &str| format!("\n{key} = \"{value}\"");
    [("base_url", &usual.base_url, &found.base_url), ("api_key_env", &usual.api_key_env, &found.api_key_env), ("model", &usual.model, &found.model)]
        .into_iter()
        .fold(DEFAULT_CONFIG.to_string(), |text, (key, old, new)| text.replacen(&line(key, old), &line(key, new), 1))
}

struct NativeCredential<'a> {
    home: &'a std::path::Path,
    name: &'a str,
}

/// A vault read failed. Its text is fixed: the OS's own error text goes to the log only.
#[derive(Debug)]
pub struct VaultReadError;

impl std::fmt::Display for VaultReadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(if cfg!(windows) { "Heron couldn't read the Credential Manager. Try again." } else { "Heron couldn't read the Keychain. Try again." })
    }
}

impl std::error::Error for VaultReadError {}

/// Which vault operation the test vault's failure switch fails.
#[cfg(test)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultOp {
    Read,
    Write,
    Delete,
}

/// An in-memory vault for tests, per Heron home, with a switch that fails one operation. Only
/// enrolled homes use it. In a test build every other home uses `vault_backend`'s files where the
/// OS has a vault, and has no vault elsewhere; no unit test reaches the real credential store.
#[cfg(test)]
pub(crate) mod test_vault {
    use super::VaultOp;
    use std::collections::{HashMap, HashSet};
    use std::path::{Path, PathBuf};
    use std::sync::{LazyLock, Mutex};

    #[derive(Default)]
    struct State {
        entries: HashMap<(PathBuf, String), String>,
        enrolled: HashSet<PathBuf>,
        failures: Vec<(PathBuf, VaultOp, Option<String>)>,
        /// Entries whose every read fails until the test switches it back, as under a locked Keychain.
        unreadable: HashSet<(PathBuf, String)>,
        reads: HashMap<(PathBuf, String), usize>,
    }

    static STATE: LazyLock<Mutex<State>> = LazyLock::new(Default::default);

    fn state() -> std::sync::MutexGuard<'static, State> {
        STATE.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn enroll(home: &Path) {
        state().enrolled.insert(home.to_path_buf());
    }

    pub fn enrolled(home: &Path) -> bool {
        state().enrolled.contains(home)
    }

    /// Every entry this home holds, by name, sorted: what a test compares before and after.
    pub fn entries(home: &Path) -> Vec<(String, String)> {
        let mut v: Vec<(String, String)> = state().entries.iter().filter(|((h, _), _)| h == home).map(|((_, n), v)| (n.clone(), v.clone())).collect();
        v.sort();
        v
    }

    pub fn fail(home: &Path, op: VaultOp, name: Option<&str>) {
        state().failures.push((home.to_path_buf(), op, name.map(str::to_string)));
    }

    /// Make every read of this entry fail, or work again.
    pub fn set_unreadable(home: &Path, name: &str, fail: bool) {
        let key = (home.to_path_buf(), name.to_string());
        if fail {
            state().unreadable.insert(key);
        } else {
            state().unreadable.remove(&key);
        }
    }

    /// Whether this operation is the one a failure switch is waiting for (and if so, use it up).
    fn failing(st: &mut State, home: &Path, op: VaultOp, name: &str) -> bool {
        let at = st.failures.iter().position(|(h, o, n)| h == home && *o == op && n.as_deref().is_none_or(|n| n == name));
        at.map(|i| st.failures.remove(i)).is_some()
    }

    /// How many times this entry has been read, failed reads included.
    pub fn read_count(home: &Path, name: &str) -> usize {
        state().reads.get(&(home.to_path_buf(), name.to_string())).copied().unwrap_or(0)
    }

    pub fn read(home: &Path, name: &str) -> Result<Option<String>, String> {
        let mut st = state();
        *st.reads.entry((home.to_path_buf(), name.to_string())).or_default() += 1;
        if failing(&mut st, home, VaultOp::Read, name) || st.unreadable.contains(&(home.to_path_buf(), name.to_string())) {
            return Err(format!("test vault refused to read {name}"));
        }
        Ok(st.entries.get(&(home.to_path_buf(), name.to_string())).filter(|v| !v.is_empty()).cloned())
    }

    pub fn write(home: &Path, name: &str, value: &str) -> Result<(), String> {
        let mut st = state();
        if failing(&mut st, home, VaultOp::Write, name) {
            return Err(format!("test vault refused to write {name}"));
        }
        st.entries.insert((home.to_path_buf(), name.to_string()), value.to_string());
        Ok(())
    }

    pub fn delete(home: &Path, name: &str) -> Result<(), String> {
        let mut st = state();
        if failing(&mut st, home, VaultOp::Delete, name) {
            return Err(format!("test vault refused to delete {name}"));
        }
        st.entries.remove(&(home.to_path_buf(), name.to_string()));
        Ok(())
    }
}

impl crate::credential_transaction::CredentialStore for NativeCredential<'_> {
    fn read(&mut self) -> Result<Option<String>> {
        vault::get_checked(self.home, self.name).map_err(anyhow::Error::msg)
    }
    fn write(&mut self, value: &str) -> Result<()> {
        vault::set_verified(self.home, self.name, value).map_err(anyhow::Error::msg)
    }
    fn delete(&mut self) -> Result<()> {
        vault::delete(self.home, self.name).map_err(anyhow::Error::msg)
    }
}

// The operating system's credential store. Entries are namespaced by the Heron folder so that
// separate profiles (and tests) never see each other's secrets.
 // Telegram's transition lock and SQLite state are shared by processes that may
 // reach one HERON_HOME through different path spellings. Keep this namespace
 // stable for the Telegram credential only; OAuth and legacy model-key entries
 // retain their existing path-scoped names. Read/delete also recognize the old
 // raw-path key during explicit replacement/deletion. Ordinary reads use only
// the canonical key so two aliases cannot select divergent bot credentials.
 #[cfg(any(target_os = "macos", windows, test))]
 fn vault_entry_key_for_path(home: &std::path::Path, name: &str) -> String {
     let mut h: u64 = 0xcbf29ce484222325;
     for b in home.to_string_lossy().as_bytes() {
         h = (h ^ *b as u64).wrapping_mul(0x100000001b3);
     }
     format!("{name}@{h:x}")
 }

 #[cfg(any(target_os = "macos", windows, test))]
 fn vault_entry_key(home: &std::path::Path, name: &str) -> String {
     let identity = if name == "telegram_token" {
         std::fs::canonicalize(home).unwrap_or_else(|_| home.to_path_buf())
     } else {
         home.to_path_buf()
     };
     vault_entry_key_for_path(&identity, name)
 }

 #[cfg(any(target_os = "macos", windows, test))]
 fn legacy_vault_entry_key(home: &std::path::Path, name: &str) -> Option<String> {
     if name != "telegram_token" {
         return None;
     }
     let canonical = std::fs::canonicalize(home).ok()?;
     (canonical.as_path() != home).then(|| vault_entry_key_for_path(home, name))
 }

#[cfg(any(target_os = "macos", windows))]
mod vault {
    use super::vault_backend as backend;
    use std::path::Path;

    pub use backend::NAME;

    fn key(home: &Path, name: &str) -> String {
        super::vault_entry_key(home, name)
    }
    pub fn get(home: &Path, name: &str) -> Option<String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::read(home, name).ok().flatten();
        }
        // Never start a gateway from an alias-specific legacy token. It may
        // differ from another alias's old entry; explicit replacement can
        // migrate the current alias through get_checked below.
        backend::read(&key(home, name)).ok().flatten().filter(|v| !v.is_empty())
    }
    pub fn set(home: &Path, name: &str, value: &str) -> bool {
        // Legacy model keys may fall back to an owner-only file.
        set_verified(home, name, value).is_ok()
    }
    pub fn get_checked(home: &Path, name: &str) -> Result<Option<String>, String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::read(home, name);
        }
        match backend::read(&key(home, name))? {
            Some(value) => Ok(Some(value).filter(|v| !v.is_empty())),
            None => match super::legacy_vault_entry_key(home, name) {
                Some(legacy) => Ok(backend::read(&legacy)?.filter(|v| !v.is_empty())),
                None => Ok(None),
            },
        }
    }
    pub fn set_verified(home: &Path, name: &str, value: &str) -> Result<(), String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::write(home, name, value);
        }
        if !crate::test_isolation::may_write_vault() {
            return Err("a test run does not add to the OS credential store".into());
        }
        let key = key(home, name);
        backend::write(&key, value).map_err(|error| format!("OS credential write rejected: {error}"))?;
        let saved = backend::read(&key).map_err(|error| format!("OS credential read-back failed after write: {error}"))?;
        if saved.as_deref() != Some(value) {
            return Err("OS credential read-back did not match the attempted value.".into());
        }
        if let Some(legacy) = super::legacy_vault_entry_key(home, name) {
            backend::delete(&legacy).map_err(|error| format!("legacy OS credential cleanup rejected: {error}"))?;
        }
        Ok(())
    }
    pub fn delete(home: &Path, name: &str) -> Result<(), String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::delete(home, name);
        }
        backend::delete(&key(home, name))?;
        if let Some(legacy) = super::legacy_vault_entry_key(home, name) {
            backend::delete(&legacy)?;
        }
        Ok(())
    }
}

static DATABASE_KEYS: std::sync::LazyLock<std::sync::Mutex<std::collections::HashMap<PathBuf, String>>> =
    std::sync::LazyLock::new(Default::default);

/// Whether a failed vault read is a real error. Where the platform has no vault, a read always fails.
fn vault_usable(home: &Path) -> bool {
    #[cfg(test)]
    if test_vault::enrolled(home) {
        return true;
    }
    let _ = home;
    cfg!(any(target_os = "macos", windows)) || crate::file_vault::key_file().is_some()
}

/// Run one credential-store call and give up if it has not answered. The Security framework waits
/// when a sandboxed process is not allowed to show the Keychain prompt.
fn vault_answer<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::Builder::new().name("heron-vault".into()).spawn(move || {
        let _ = tx.send(work());
    }).ok()?;
    rx.recv_timeout(std::time::Duration::from_secs(2)).ok()
}

fn database_key_ok(text: &str) -> bool {
    text.len() == 64 && text.bytes().all(|b| b.is_ascii_hexdigit())
}

fn new_database_key() -> String {
    let mut bytes = [0u8; 32];
    bytes[..16].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
    bytes[16..].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The operating system's credential store, addressed by entry key. Missing is `Ok(None)`; any
/// other failure (a locked Keychain, say) is an error.
#[cfg(all(not(test), any(target_os = "macos", windows)))]
mod vault_backend {
    pub const NAME: &str = if cfg!(windows) { "Windows Credential Manager" } else { "macOS Keychain" };

    fn entry(key: &str) -> Result<keyring::Entry, String> {
        keyring::Entry::new("Heron", key).map_err(|_| "OS vault entry cannot be opened".to_string())
    }
    fn off_main<T: Send>(work: impl FnOnce() -> T + Send) -> T {
        // Security framework calls on the main thread log "should not be called on the main thread"
        // and a Keychain prompt there blocks the process. Run them on a worker thread.
        #[cfg(target_os = "macos")]
        if on_main_thread() {
            return std::thread::scope(|scope| scope.spawn(work).join().unwrap_or_else(|e| std::panic::resume_unwind(e)));
        }
        work()
    }
    pub fn read(key: &str) -> Result<Option<String>, String> {
        off_main(|| match entry(key)?.get_password() {
            Ok(value) => Ok(Some(value)),
            Err(keyring::Error::NoEntry) => Ok(None),
            Err(error) => Err(error.to_string()),
        })
    }
    pub fn write(key: &str, value: &str) -> Result<(), String> {
        let value = value.to_string();
        let key = key.to_string();
        off_main(move || entry(&key)?.set_password(&value).map_err(|error| error.to_string()))
    }
    pub fn delete(key: &str) -> Result<(), String> {
        let key = key.to_string();
        off_main(move || match entry(&key)?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(error) => Err(error.to_string()),
        })
    }

    #[cfg(target_os = "macos")]
    fn on_main_thread() -> bool {
        extern "C" {
            fn pthread_main_np() -> i32;
        }
        unsafe { pthread_main_np() != 0 }
    }
}

/// Unit tests never touch the real credential store. Entries are files in one folder under the
/// system temporary directory, so a child test process sees what its parent saved.
#[cfg(all(test, any(target_os = "macos", windows)))]
mod vault_backend {
    use std::path::PathBuf;

    pub const NAME: &str = if cfg!(windows) { "Windows Credential Manager" } else { "macOS Keychain" };

    fn path(key: &str) -> PathBuf {
        std::env::temp_dir().join("heron-test-vault").join(key)
    }
    fn reads_fail(key: &str) -> bool {
        path(key).with_extension("unreadable").exists()
    }
    pub fn read(key: &str) -> Result<Option<String>, String> {
        if reads_fail(key) {
            return Err("the test vault is locked".into());
        }
        match std::fs::read_to_string(path(key)) {
            Ok(value) => Ok(Some(value)),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e.to_string()),
        }
    }
    pub fn write(key: &str, value: &str) -> Result<(), String> {
        let path = path(key);
        std::fs::create_dir_all(path.parent().unwrap()).map_err(|e| e.to_string())?;
        let tmp = path.with_extension(format!("tmp-{}", uuid::Uuid::new_v4().simple()));
        std::fs::write(&tmp, value).and_then(|_| std::fs::rename(&tmp, &path)).map_err(|e| e.to_string())
    }
    pub fn delete(key: &str) -> Result<(), String> {
        match std::fs::remove_file(path(key)) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.to_string()),
            _ => Ok(()),
        }
    }
    /// Make every read of `key` fail, as a locked Keychain does, or work again.
    pub fn fail_reads(key: &str, fail: bool) {
        let marker = path(key).with_extension("unreadable");
        if fail {
            std::fs::create_dir_all(marker.parent().unwrap()).unwrap();
            std::fs::write(marker, b"").unwrap();
        } else {
            let _ = std::fs::remove_file(marker);
        }
    }
}

#[cfg(not(any(target_os = "macos", windows)))]
mod vault {
    use crate::file_vault::FileVault;
    use std::path::Path;

    pub const NAME: &str = "an owner-only file in the Heron folder";

    /// The encrypted vault, when the owner set one up (a Heron on a server).
    fn file_vault(home: &Path) -> Option<Result<FileVault, String>> {
        Some(FileVault::open(home, &crate::file_vault::key_file()?).map_err(|e| format!("{e:#}")))
    }

    pub fn get(home: &Path, name: &str) -> Option<String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::read(home, name).ok().flatten();
        }
        get_checked(home, name).ok().flatten()
    }
    pub fn set(home: &Path, name: &str, value: &str) -> bool {
        set_verified(home, name, value).is_ok()
    }
    pub fn get_checked(home: &Path, name: &str) -> Result<Option<String>, String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::read(home, name);
        }
        match file_vault(home) {
            Some(vault) => Ok(vault?.read(name).map_err(|e| format!("{e:#}"))?.filter(|v| !v.is_empty())),
            None => Err("Secure OS vault is not available on this platform.".into()),
        }
    }
    pub fn set_verified(home: &Path, name: &str, value: &str) -> Result<(), String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::write(home, name, value);
        }
        match file_vault(home) {
            Some(vault) => vault?.write(name, value).map_err(|e| format!("{e:#}")),
            None => Err("Secure OS vault is not available on this platform.".into()),
        }
    }
    pub fn delete(home: &Path, name: &str) -> Result<(), String> {
        crate::test_isolation::refuse_real_data_dir(home);
        #[cfg(test)]
        if super::test_vault::enrolled(home) {
            return super::test_vault::delete(home, name);
        }
        match file_vault(home) {
            Some(vault) => vault?.delete(name).map_err(|e| format!("{e:#}")),
            None => Ok(()),
        }
    }
}

pub const DEFAULT_CONFIG: &str = r#"# Heron configuration. Every value is optional; these are the defaults.

[llm]
# Any OpenAI-compatible endpoint works:
#   OpenRouter  https://openrouter.ai/api/v1      (OPENROUTER_API_KEY)
#   OpenAI      https://api.openai.com/v1         (OPENAI_API_KEY)
#   Ollama      http://localhost:11434/v1         (no key; fully offline)
#   demo        the word "demo" — built-in canned replies, no key or network
base_url = "https://openrouter.ai/api/v1"
api_key_env = "OPENROUTER_API_KEY"   # the key is read from this env var, never stored here
model = "anthropic/claude-sonnet-5.5"
fallback_models = []                 # tried in order if the primary fails
switch_accounts = true               # when an account can't answer, use the next connected one that works
fast_model = ""                      # cheap model for background work; empty = same as model
deep_model = ""                      # stronger model for hard typed turns; empty = no deep tier
embedding_model = ""                 # empty = built-in offline embeddings
max_tokens = 8192
# Use a subscription CLI instead of an API key: provider = "claude-cli",
# "codex-cli", "cursor-cli", "grok-cli", "opencode-cli", "antigravity-cli",
# "cline-cli", "copilot-cli", "qwen-cli", "gemini-cli", "pi-cli", "fx-cli",
# "kiro-cli", "muse-cli", "goose-cli", or "custom-cli". Run `heron providers`
# to see install status. Full list, login steps and safety rules are in
# docs/cli-providers.md. Login happens in the CLI itself, never in Heron.
provider = "http"                    # "http" = the endpoint above; "anthropic" = native Messages API
thinking = "adaptive"                # Anthropic only: "adaptive" or "off"
cli_command = ""                     # empty = resolve the provider's binary
cli_model = ""                       # empty = the CLI's subscription default
cli_config_dir = ""                  # e.g. a second CLAUDE_CONFIG_DIR
cli_allow_agent_tools = false        # only for Cline / Goose, which cannot disable their own tools
cli_args = []                        # extra argv for "custom-cli"; {prompt} and {model} placeholders

[agent]
name = "Heron"
max_steps = 40
context_tokens = 100000
tool_output_offload_bytes = 4096     # larger tool results are stored for this conversation; 0 keeps them inline
tool_output_preview_lines = 12       # opening lines kept in a stored result's preview
auto_memory = true
notify_command = ""                  # e.g. 'notify-send Heron "$HERON_MESSAGE"'; without it, only the Mac app shows banners
shell_env = []                       # extra variables commands may see, e.g. ["GITHUB_TOKEN"]; others are withheld
shell_backend = "host"               # "host" runs commands here; "vm" runs them in the Linux VM and refuses if it is down
daily_token_limit = 0                # your own cap per day; 0 = none. Heron economises as it runs down
monthly_token_limit = 0              # the same, per calendar month
routing = "auto"                     # send short, simple requests to fast_model when one is set; hard typed turns to deep_model; "off" = never
thinking_effort = "off"              # "auto": hard requests you typed go to Claude at high effort (costs more; no gain measured on Sonnet 5.6)
browser = ""                         # empty = find Chrome/Edge/Chromium/Brave; a path; or "off"
browser_visible = false              # true = show the browser window while Heron uses it
copies_dir = ""                      # where copies of a project are kept; empty = ~/HeronCopies
browser_minimized = false            # true = a minimized window instead of headless, so a handoff keeps the same browser
morning_brief = false                # local note at morning_brief_at; never calls a model
morning_brief_at = "08:00"
watch_next_meeting = false           # a note before the next event; calendar text stays data
watch_calendar_conflicts = false
watch_urgent_mail = false            # a note when the subject says urgent; the message is not opened
call_morning = false                 # Heron calls at call_morning_at and says what the day holds; never calls a model by itself
call_morning_at = "08:00"
call_weekends = false
call_waiting = false                 # Heron calls when an action has waited 10 minutes for your yes
call_mail = false                    # Heron calls about an urgent mail from someone you have mail from
quiet_hours = ""                     # phone hold, HH:MM-HH:MM, may cross midnight; empty = off. High alerts still send
keep_working = false                 # when true, a bot team that a restart or sleep cut off goes on by itself
local_reviewer = false               # when true, an allowed change or send becomes an ask. It cannot allow more
wake_phrase = "heron"                # with Agent Link on, every agent answers to it; it never approves
run_snapshots = false                # Mac only: an APFS snapshot at the start of a run. Off until turned on
crash_reports = false                # a small report on this computer when Heron crashes, for you to look at. Nothing is sent
agent_link = false                   # Mac only: camera, microphone and speakers at the desk. Nothing spoken approves anything
link_owner_verdict = false           # trust a verified voice; even then every spoken change or send asks at the desk
# voice_engine = "kokoro"            # Heron's own voice: kokoro | pocket | system. Unset = Kokoro where this build has it, else the Mac's voice
# voice_id = "af_heart"
espeak_path = ""                     # absolute path to espeak-ng for better Kokoro pronunciation, e.g. /opt/homebrew/bin/espeak-ng. Empty = off; PATH is never searched
read_replies_aloud = false           # also speak the replies of typed conversations
urgent_senders = []                  # Agent Link: senders whose mail, when it passed DMARC, is spoken as urgent
work_folders = []                    # other folders Heron may read and change like its working folder, e.g. ["~/Code"]
ask_outside_sandbox = false          # true lets Heron ask, every time, to run one command outside the sandbox
code_mode = true                     # offer run_program: one sandboxed script for bulk tool work; every call still asks as usual

[permissions]
mode = "ask"                         # readonly | ask | auto | yolo
daemon_mode = "ask"                  # unattended jobs: anything needing approval waits for you
allow = []                           # e.g. ["shell:git status*", "shell:cargo *"]
deny = []                            # e.g. ["shell:*sudo*"]
ask = []                             # e.g. ["shell:*git push*"]; asks every time, even in yolo
unrestricted = false                 # true: in conversations typed at this computer nothing asks and commands run without the sandbox. See docs/features/unrestricted.md
unrestricted_for_secs = 14400         # how long unrestricted mode stays on; it then returns to the mode underneath
# unrestricted_until = 0              # unix time when unrestricted mode ends; written when it is turned on

[server]
bind = "127.0.0.1"
port = 7878
# For your phone: bind to this Mac's address on your network. Heron then serves HTTPS and prints a
# certificate fingerprint to type into the phone with the address, port and token.
# allow_plain_http = false           # true only on a network that encrypts by itself, such as Tailscale
# phone_host = "heron.example.com"   # where your phone reaches a Heron on a server; your Mac needs none
# push_relay = "https://..."          # your own relay for notifications to your phone; "" sends none
# phone_relay = "https://..."         # your own relay for reaching this computer from anywhere; "" uses none

# AXIOM, the built-in token saver, for every model provider. On by default. See docs/axiom.md.
# [axiom]
# enabled = true                     # false = send requests as if AXIOM were not there
# tools = true                       # name rarely used tools instead of describing them on every call
# results = true                     # clean terminal output, send a repeated result once, outline stored results
# history = true                     # store long tool results of older requests

# Delete conversations that have not changed for this long. Pinned ones, ones with a run in progress
# and ones waiting for your answer are kept. 0 = never (the default); the app offers 7, 30 and 90.
# [conversations]
# expire_after_days = 0

# Connect any MCP server; its tools become available to the agent. The process runs inside the
# operating-system sandbox (Seatbelt on macOS, bubblewrap on Linux): it can read its own program,
# its working folder and the folders named below, and it cannot read Heron's data or key folders.
# [mcp.servers.filesystem]
# command = "npx"
# args = ["-y", "@modelcontextprotocol/server-filesystem", "/home/me/Documents"]
# cwd = ""                           # empty = the working folder
# read = ["/home/me/Documents"]      # extra folders the server may read
# write = ["/home/me/Documents"]     # extra folders the server may change
# trust = false
#
# Who may call Heron's own tools through `heron mcp-serve` without marking the turn as outside content.
# [mcp]
# trusted = []                       # e.g. ["mcp-serve"]. Empty marks every caller.
"#;

#[cfg(test)]
mod tests {
    use super::*;

    /// Run explicitly on an authorized interactive macOS/Windows desktop.
    /// A mock backend cannot establish the OS vault's availability or ACLs.
    #[test]
    #[cfg(any(target_os = "macos", windows))]
    #[ignore = "requires an authorized, unlocked native credential vault"]
    fn connector_vault_live_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("native-vault-qualification"), ..Default::default() };
        let name = format!("connector_{}_api_key", uuid::Uuid::new_v4().simple());
        cfg.store_vault_only_secret(&name, "disposable-first").unwrap();
        let first = vault::get_checked(&cfg.home, &name).unwrap();
        cfg.store_vault_only_secret(&name, "disposable-replacement").unwrap();
        let second = vault::get_checked(&cfg.home, &name).unwrap();
        // Unrelated legacy corruption must not prevent emergency revocation.
        std::fs::write(cfg.home.join("secrets.json"), b"{broken").unwrap();
        cfg.delete_vault_only_secret(&name).unwrap();
        let absent = vault::get_checked(&cfg.home, &name).unwrap().is_none();
        assert!(first.as_deref() == Some("disposable-first"));
        assert!(second.as_deref() == Some("disposable-replacement"));
        assert!(absent);
        assert_eq!(std::fs::read(cfg.home.join("secrets.json")).unwrap(), b"{broken");
    }

    #[cfg(unix)]
    #[test]
    fn telegram_vault_identity_is_shared_by_real_and_symlinked_home_paths() {
        use std::os::unix::fs::symlink;

        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let alias = dir.path().join("home-alias");
        std::fs::create_dir(&home).unwrap();
        // macOS temporary directories may be reached through /var -> /private/var.
        // Use the canonical real path so this tests the explicit symlink alias,
        // not an OS-level alias in the temporary-directory prefix.
        let home = std::fs::canonicalize(&home).unwrap();
        symlink(&home, &alias).unwrap();

        assert_eq!(
            vault_entry_key(&home, "telegram_token"),
            vault_entry_key(&alias, "telegram_token"),
            "Telegram credentials must share the same native-vault identity across home aliases"
        );
        let legacy_alias_key = legacy_vault_entry_key(&alias, "telegram_token").unwrap();
        assert_ne!(legacy_alias_key, vault_entry_key(&alias, "telegram_token"));
        assert!(legacy_vault_entry_key(&home, "telegram_token").is_none());
        assert_ne!(
            vault_entry_key(&home, "oauth_google_refresh_token"),
            vault_entry_key(&alias, "oauth_google_refresh_token"),
            "this Telegram-only fix must not rewrite OAuth vault namespaces"
        );
    }

    #[test]
    fn database_key_never_mints_a_key_when_the_vault_read_fails() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        std::fs::create_dir_all(&cfg.home).unwrap();
        cfg.enroll_test_vault();
        let canonical = dunce::canonicalize(&cfg.home).unwrap();
        test_vault::enroll(&canonical);
        let original = "ab".repeat(32);
        test_vault::write(&canonical, "heron_db_key", &original).unwrap();
        test_vault::set_unreadable(&canonical, "heron_db_key", true);
        assert!(Config::database_key(&cfg.home).is_err());
        assert!(!cfg.home.join("db.key").exists());
        test_vault::set_unreadable(&canonical, "heron_db_key", false);
        assert_eq!(Config::database_key(&cfg.home).unwrap(), original);
    }

    /// The file fallback matches the vault: a non-empty value that is not a 64-digit hex key is left
    /// where it is. Replacing it would orphan `heron.db`. An empty file is not a stored key.
    #[test]
    fn database_key_refuses_a_nonempty_invalid_file_and_mints_over_an_empty_one() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        std::fs::create_dir_all(&home).unwrap();
        let canonical = dunce::canonicalize(&home).unwrap();
        test_vault::enroll(&canonical);
        let file = canonical.join("db.key");
        std::fs::write(&file, "not-a-key\n").unwrap();
        let err = Config::database_key(&home).unwrap_err().to_string();
        assert!(err.contains("not a 64-digit hex key"), "{err}");
        assert!(err.contains("refusing to replace"), "{err}");
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "not-a-key\n");
        assert!(test_vault::entries(&canonical).is_empty(), "a bad file did not mint a vault key");

        let empty = tempfile::tempdir().unwrap();
        let empty_home = empty.path().join("home");
        std::fs::create_dir_all(&empty_home).unwrap();
        let empty_canonical = dunce::canonicalize(&empty_home).unwrap();
        test_vault::enroll(&empty_canonical);
        std::fs::write(empty_canonical.join("db.key"), "\n").unwrap();
        let key = Config::database_key(&empty_home).unwrap();
        assert!(database_key_ok(&key));
        assert_eq!(test_vault::entries(&empty_canonical), vec![("heron_db_key".to_string(), key)]);
        assert!(!empty_canonical.join("db.key").exists(), "an empty file is not kept beside the minted key");
    }

    #[test]
    fn database_key_reads_the_vault_once_per_home_and_mints_only_on_a_clean_miss() {
        let a = tempfile::tempdir().unwrap();
        let b = tempfile::tempdir().unwrap();
        let canon_a = dunce::canonicalize(a.path()).unwrap();
        let canon_b = dunce::canonicalize(b.path()).unwrap();
        test_vault::enroll(&canon_a);
        test_vault::enroll(&canon_b);
        let first = Config::database_key(a.path()).unwrap();
        assert!(database_key_ok(&first));
        let reads_after_mint = test_vault::read_count(&canon_a, "heron_db_key");
        for _ in 0..5 {
            assert_eq!(Config::database_key(a.path()).unwrap(), first);
        }
        assert_eq!(test_vault::read_count(&canon_a, "heron_db_key"), reads_after_mint);
        let other = Config::database_key(b.path()).unwrap();
        assert_ne!(other, first);
        assert_eq!(test_vault::read_count(&canon_a, "heron_db_key"), reads_after_mint);
    }

    #[test]
    fn a_checked_read_of_a_missing_entry_is_none() {
        // The same answer on every OS: a missing entry is None, never an error. Without the test vault
        // this reads the test build's stand-in for the Keychain or Credential Manager (an entry nothing
        // wrote), or, where there is no vault, nothing at all.
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let name = format!("oauth_google_{}", uuid::Uuid::new_v4().simple());
        assert_eq!(cfg.vault_only_secret_checked(&name).unwrap(), None);
        // Enrolled: missing is None, a stored entry is read back, and a failed read is an error with the
        // fixed message, never "absent".
        cfg.enroll_test_vault();
        assert_eq!(cfg.vault_only_secret_checked(&name).unwrap(), None);
        cfg.store_vault_only_secret(&name, "refresh-a").unwrap();
        assert_eq!(cfg.vault_only_secret_checked(&name).unwrap().as_deref(), Some("refresh-a"));
        cfg.fail_next(VaultOp::Read);
        let err = cfg.vault_only_secret_checked(&name).unwrap_err();
        assert!(format!("{err:#}").starts_with("Heron couldn't read the"), "{err:#}");
        assert!(!format!("{err:#}").contains("test vault"), "the OS text is never in the error: {err:#}");
        // The fallback file is read on its own.
        assert_eq!(cfg.fallback_file_secret("email_password").unwrap(), None);
        std::fs::write(cfg.home.join("secrets.json"), r#"{"email_password": "pw", "empty": ""}"#).unwrap();
        assert_eq!(cfg.fallback_file_secret("email_password").unwrap().as_deref(), Some("pw"));
        assert_eq!(cfg.fallback_file_secret("empty").unwrap(), None);
        assert_eq!(cfg.fallback_file_secret(&name).unwrap(), None, "a vault entry is not in the file");
        std::fs::write(cfg.home.join("secrets.json"), "{broken").unwrap();
        assert!(cfg.fallback_file_secret("email_password").is_err(), "a damaged file is an error, not absent");
        cfg.delete_vault_only_secret(&name).unwrap();
        assert_eq!(cfg.vault_only_secret_checked(&name).unwrap(), None);
    }

    #[test]
    fn the_first_file_keeps_the_provider_that_was_found() {
        for (set, url, var) in [
            (&["OPENAI_API_KEY"][..], "https://api.openai.com/v1", "OPENAI_API_KEY"),
            (&["OPENAI_API_KEY", "OPENROUTER_API_KEY"], "https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
            (&["OPENROUTER_API_KEY"], "https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
            (&[], "https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
        ] {
            let found = LlmConfig::found(|name| set.contains(&name));
            let written: Config = toml::from_str(&starter_file(&found)).unwrap();
            assert_eq!((written.llm.base_url.as_str(), written.llm.api_key_env.as_str()), (url, var), "{set:?}");
            assert_eq!(written.llm.model, found.model, "{set:?}");
        }
    }

    #[test]
    fn default_config_text_parses_to_defaults() {
        let parsed: Config = toml::from_str(DEFAULT_CONFIG).unwrap();
        let d = Config::default();
        assert_eq!(parsed.llm.model, d.llm.model);
        assert_eq!(parsed.permissions.mode, "ask");
        assert_eq!(parsed.server.port, 7878);
        assert_eq!(parsed.agent.tool_output_offload_bytes, d.agent.tool_output_offload_bytes);
        assert_eq!(parsed.agent.tool_output_preview_lines, d.agent.tool_output_preview_lines);
        assert_eq!(parsed.permissions.unrestricted_for_secs, DEFAULT_UNRESTRICTED_FOR_SECS);
        assert_eq!(d.permissions.unrestricted_duration_secs(), DEFAULT_UNRESTRICTED_FOR_SECS);
        let zero = PermissionConfig { unrestricted_for_secs: 0, ..Default::default() };
        assert_eq!(zero.unrestricted_duration_secs(), DEFAULT_UNRESTRICTED_FOR_SECS);
    }

    #[test]
    fn agent_safety_settings_are_validated() {
        let d = AgentConfig::default();
        assert_eq!((d.max_repeats, d.egress.as_str(), d.deny_local_ports.as_slice()), (4, "allowlist", [].as_slice()));
        assert_eq!(d.egress_allow, crate::egress::DEFAULT_ALLOW);
        d.validate_safety().unwrap();

        let with = |edit: fn(&mut AgentConfig)| {
            let mut a = AgentConfig::default();
            edit(&mut a);
            a.validate_safety().map_err(|e| e.to_string())
        };
        assert!(with(|a| a.max_repeats = 0).is_ok());
        assert!(with(|a| a.max_repeats = 2).is_ok());
        assert_eq!(with(|a| a.max_repeats = 1).unwrap_err(), "max_repeats must be 0 or at least 2.");
        assert!(with(|a| a.egress = "open".into()).is_ok());
        assert_eq!(with(|a| a.egress = "closed".into()).unwrap_err(), "egress must be \"allowlist\" or \"open\".");
        assert_eq!(with(|a| a.egress = String::new()).unwrap_err(), "egress must be \"allowlist\" or \"open\".");
        assert!(with(|a| a.deny_local_ports = vec![1, 8080, 65535]).is_ok());
        assert_eq!(with(|a| a.deny_local_ports = vec![8080, 0]).unwrap_err(), "Port 0 can't be denied.");
        assert!(with(|a| a.egress_allow = vec![]).is_ok());
        assert!(with(|a| a.shell_backend = "vm".into()).is_ok());
        assert!(with(|a| a.shell_backend = String::new()).is_ok());
        assert_eq!(with(|a| a.shell_backend = "docker".into()).unwrap_err(), "shell_backend must be \"host\" or \"vm\".");

        for good in ["example.com", "Index.Crates.io", "a-b.example.co.uk", "*.crates.io", "*.a.b", "localhost", "xn--bcher-kva.example"] {
            validate_egress_host(good).unwrap_or_else(|e| panic!("{good}: {e}"));
        }
        for bad in ["", " ", "*", "*.", "*.io", "*.*.io", "10.0.0.1", "::1", "[::1]", "1.2.3", "*.10.0.0.1", "example.com:443", "https://example.com", "example.com/path", "exa mple.com", "example.com.", ".example.com", "a..b", "-a.com", "a-.com", "a_b.com", "*example.com", "ex*.com"] {
            assert_eq!(validate_egress_host(bad).unwrap_err().to_string(), format!("Not a host name: {bad}."), "{bad:?}");
        }
        let long = format!("{}.com", "a".repeat(64));
        assert!(validate_egress_host(&long).is_err());
        assert!(with(|a| a.egress_allow = vec!["good.com".into(), "10.0.0.1".into()]).unwrap_err().contains("Not a host name: 10.0.0.1."));
        for host in crate::egress::DEFAULT_ALLOW {
            validate_egress_host(host).unwrap();
        }

        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("config.toml"), "[agent]\nmax_repeats = 1\n").unwrap();
        let err = format!("{:#}", Config::read_saved(dir.path()).unwrap_err());
        assert!(err.contains("max_repeats must be 0 or at least 2."), "{err}");
        std::fs::write(dir.path().join("config.toml"), "[agent]\nmax_repeats = 0\negress = \"open\"\negress_allow = [\"*.example.com\"]\ndeny_local_ports = [9000]\n").unwrap();
        let saved = Config::read_saved(dir.path()).unwrap().agent;
        assert_eq!((saved.max_repeats, saved.egress.as_str(), saved.egress_allow, saved.deny_local_ports), (0, "open", vec!["*.example.com".to_string()], vec![9000]));
        assert_eq!(saved.tool_output_offload_bytes, crate::context_arch::DEFAULT_OFFLOAD_BYTES);
        assert_eq!(saved.tool_output_preview_lines, crate::context_arch::DEFAULT_PREVIEW_LINES);
    }

    fn key_var_after_loading(toml: &str) -> String {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("config.toml"), toml).unwrap();
        Config::read_saved(dir.path()).unwrap().llm.api_key_env
    }

    #[test]
    fn loading_a_config_whose_endpoint_and_key_variable_disagree_repairs_it() {
        let anthropic = "[llm]\nbase_url = \"https://api.anthropic.com/v1\"\napi_key_env = \"OPENROUTER_API_KEY\"\n";
        assert_eq!(key_var_after_loading(anthropic), "ANTHROPIC_API_KEY");
        let openai = "[llm]\nbase_url = \"https://api.openai.com/v1\"\napi_key_env = \"ANTHROPIC_API_KEY\"\n";
        assert_eq!(key_var_after_loading(openai), "OPENAI_API_KEY");
        let agreeing = "[llm]\nbase_url = \"https://api.openai.com/v1\"\napi_key_env = \"OPENAI_API_KEY\"\n";
        assert_eq!(key_var_after_loading(agreeing), "OPENAI_API_KEY");
    }

    #[test]
    fn loading_never_sends_a_providers_key_variable_to_another_host() {
        for host in ["http://localhost:11434/v1", "https://llm.example.com/v1", "https://api.openai.com.evil.example/v1"] {
            for var in ["OPENROUTER_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY"] {
                let t = format!("[llm]\nbase_url = \"{host}\"\napi_key_env = \"{var}\"\n");
                assert_eq!(key_var_after_loading(&t), "HERON_API_KEY", "{var} at {host}");
            }
        }
        let own = "[llm]\nbase_url = \"http://localhost:11434/v1\"\napi_key_env = \"MY_OWN_KEY\"\n";
        assert_eq!(key_var_after_loading(own), "MY_OWN_KEY", "a variable the owner chose is kept");
    }

    #[test]
    fn key_variable_follows_the_endpoint_in_every_direction() {
        let endpoints = [
            ("https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
            ("https://api.anthropic.com/v1", "ANTHROPIC_API_KEY"),
            ("https://api.openai.com/v1", "OPENAI_API_KEY"),
            ("http://localhost:11434/v1", "HERON_API_KEY"),
            ("https://llm.example.com/v1", "HERON_API_KEY"),
        ];
        let managed = ["OPENROUTER_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "HERON_API_KEY"];
        for (url, expected) in endpoints {
            for start in managed {
                let mut llm = LlmConfig { base_url: url.into(), api_key_env: start.into(), ..Default::default() };
                llm.align_key_env();
                assert_eq!(llm.api_key_env, expected, "{start} at {url}");
            }
            let mut own = LlmConfig { base_url: url.into(), api_key_env: "MY_OWN_KEY".into(), ..Default::default() };
            own.align_key_env();
            assert_eq!(own.api_key_env, "MY_OWN_KEY", "an owner's variable at {url}");
        }
    }

    #[test]
    fn a_saved_list_takes_only_this_ones_changes() {
        let dir = tempfile::tempdir().unwrap();
        let mut first = Config { home: dir.path().join("home"), ..Default::default() };
        first.permissions.allow = vec!["shell:git *".into(), "shell:make *".into()];
        first.save().unwrap();
        let on_disk = || Config::read_saved(&first.home).unwrap();
        // Two Herons read the same settings. One removes a rule.
        let stale = first.clone();
        let mut a = first.clone();
        a.permissions.allow = vec!["shell:make *".into()];
        a.save_changes(&first, &[]).unwrap();
        // The other never read that change. It removes the second rule from its old copy: the first
        // stays removed, and only its own removal is applied.
        let mut b = stale.clone();
        b.permissions.allow = vec!["shell:git *".into()];
        let written = b.save_changes(&stale, &[]).unwrap();
        assert!(on_disk().permissions.allow.is_empty(), "{:?}", on_disk().permissions.allow);
        assert_eq!(written.permissions.allow, on_disk().permissions.allow);
        // What it adds from its old copy is added to what is there.
        let mut c = b.clone();
        c.permissions.allow.push("shell:ls *".into());
        c.save_changes(&b, &[]).unwrap();
        assert_eq!(on_disk().permissions.allow, vec!["shell:ls *".to_string()]);

        // When nobody else changed it, a list is written as given, order included.
        let before = on_disk();
        let mut d = before.clone();
        d.permissions.deny = vec!["write_file:*".into(), "shell:*".into()];
        d.save_changes(&before, &[]).unwrap();
        let mut e = d.clone();
        e.permissions.deny = vec!["shell:*".into(), "write_file:*".into()];
        e.save_changes(&d, &[]).unwrap();
        assert_eq!(on_disk().permissions.deny, vec!["shell:*".to_string(), "write_file:*".to_string()]);

        // A field named as chosen is written even when it is unchanged in memory.
        let held = on_disk().with_cli_overrides(Some("yolo"), None).unwrap();
        held.save_changes(&held, &[]).unwrap();
        assert_eq!(on_disk().permissions.mode, "ask", "an override is not written");
        held.save_changes(&held, &["permissions.mode"]).unwrap();
        assert_eq!(on_disk().permissions.mode, "yolo", "a choice is");
    }

    #[test]
    fn saving_settings_replaces_the_file_whole_and_keeps_the_previous_one() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.llm.model = "first-model".into();
        cfg.save().unwrap();
        let path = cfg.home.join("config.toml");
        assert!(!cfg.home.join("config.toml.previous").exists(), "nothing came before the first save");

        cfg.llm.model = "second-model".into();
        cfg.save().unwrap();
        let read = |p: &std::path::Path| toml::from_str::<Config>(&std::fs::read_to_string(p).unwrap()).unwrap().llm.model;
        assert_eq!(read(&path), "second-model");
        assert_eq!(read(&cfg.home.join("config.toml.previous")), "first-model", "the settings before the last save can be put back by hand");
        let stray: Vec<_> = std::fs::read_dir(&cfg.home).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().contains(".tmp-")).collect();
        assert!(stray.is_empty(), "no half-written file is left behind");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
        }

        // A save that cannot complete (the settings file's place is taken by a folder) changes nothing
        // and cleans up after itself.
        let blocked = dir.path().join("blocked");
        std::fs::create_dir_all(blocked.join("config.toml")).unwrap();
        let other = Config { home: blocked.clone(), ..Default::default() };
        assert!(other.save().is_err());
        assert!(blocked.join("config.toml").is_dir());
        let stray: Vec<_> = std::fs::read_dir(&blocked).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().contains(".tmp-")).collect();
        assert!(stray.is_empty());
    }

    #[test]
    fn a_held_config_lock_is_waited_for_a_bounded_time() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let held = cfg.lock_file().unwrap();
        // Still held after the wait (none at all here, so the test does not sleep): an error, not a hang.
        let said = format!("{:#}", cfg.lock_file_within(std::time::Duration::ZERO).expect_err("the lock is held"));
        assert!(said.contains("config.lock") && said.contains("nothing was changed"), "{said}");
        drop(held);
        cfg.lock_file_within(std::time::Duration::ZERO).unwrap();
    }

    /// A child process another thread starts holds a copy of config.lock between `fork` and `exec`
    /// (a duplicated handle here, which shares the lock the same way). Dropping the guard still frees
    /// the lock at once, so the next Heron or restore can take it.
    #[test]
    fn a_dropped_config_lock_is_free_while_a_copy_is_open() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let held = cfg.lock_file().unwrap();
        let childs_copy = held.0.try_clone().unwrap();
        drop(held);
        cfg.lock_file_within(std::time::Duration::ZERO).expect("free once the guard is dropped");
        drop(childs_copy);
    }

    #[test]
    fn secrets_round_trip_and_never_touch_the_config_file() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        assert_eq!(cfg.secret("api_key"), None);
        cfg.store_secret("api_key", "  sk-test-123  ").unwrap();
        cfg.store_secret("email_password", "app pass").unwrap();
        assert_eq!(cfg.secret("api_key").as_deref(), Some("sk-test-123"));
        assert_eq!(cfg.secret("email_password").as_deref(), Some("app pass"));
        cfg.save().unwrap();
        assert!(!std::fs::read_to_string(cfg.home.join("config.toml")).unwrap().contains("sk-test"));
        // a different profile cannot see them
        let other = Config { home: dir.path().join("other"), ..Default::default() };
        assert_eq!(other.secret("api_key"), None);
        // removing one leaves the other
        cfg.store_secret("api_key", "").unwrap();
        assert_eq!(cfg.secret("api_key"), None);
        assert_eq!(cfg.secret("email_password").as_deref(), Some("app pass"));
        cfg.store_secret("email_password", "").unwrap();
        assert!(!cfg.home.join("secrets.json").exists(), "no empty secrets file is left behind");
        // Where the OS credential store works, nothing is written to disk at all. (On a machine where it is
        // locked or unavailable, such as some build servers, the owner-only file is used instead.)
        cfg.store_secret("api_key", "sk-again").unwrap();
        assert_eq!(cfg.secret("api_key").as_deref(), Some("sk-again"));
        if cfg!(windows) {
            assert!(!cfg.home.join("secrets.json").exists());
        }
        cfg.store_secret("api_key", "").unwrap();
        assert_eq!(cfg.secret("api_key"), None);
    }

    #[test]
    fn mcp_servers_parse() {
        let c: Config = toml::from_str("[mcp.servers.fs]\ncommand='x'\nargs=['a']\ntrust=true\ncwd='/srv/ws'\nread=['/srv/docs']\nwrite=['/srv/docs']\n[mcp]\ntrusted=['mcp-serve']\n").unwrap();
        assert!(c.mcp.servers["fs"].trust);
        assert_eq!(c.mcp.servers["fs"].cwd, "/srv/ws");
        assert_eq!(c.mcp.servers["fs"].read, vec!["/srv/docs".to_string()]);
        assert_eq!(c.mcp.servers["fs"].write, vec!["/srv/docs".to_string()]);
        assert_eq!(c.mcp.trusted, vec!["mcp-serve".to_string()]);
        let bare: Config = toml::from_str("[mcp.servers.fs]\ncommand='x'\n").unwrap();
        assert!(bare.mcp.trusted.is_empty(), "the allowlist defaults to empty");
        assert!(bare.mcp.servers["fs"].cwd.is_empty() && bare.mcp.servers["fs"].read.is_empty() && bare.mcp.servers["fs"].write.is_empty());
    }

    #[test]
    #[cfg(not(any(target_os = "macos", windows)))]
    fn connector_vault_fails_closed_without_an_os_backend() {
        let tmp = tempfile::tempdir().unwrap();
        let cfg = Config { home: tmp.path().join("home"), ..Config::default() };
        assert!(cfg.store_vault_only_secret("connector_test_api_key", "never-write-me").is_err());
        assert!(!cfg.vault_only_secret_present("connector_test_api_key"));
        assert!(!cfg.home.join("secrets.json").exists());
    }

    #[test]
    fn a_damaged_secrets_file_is_never_overwritten() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let path = cfg.home.join("secrets.json");
        std::fs::write(&path, "{\"email_password\": \"keep me\", ").unwrap(); // cut off mid-write
        if cfg!(not(any(target_os = "macos", windows))) {
            let err = cfg.store_secret("api_key", "sk-new").unwrap_err();
            assert!(format!("{err:#}").contains("damaged"), "{err:#}");
        } else {
            let _ = cfg.store_secret("api_key", "sk-new");
        }
        assert!(std::fs::read_to_string(&path).unwrap().contains("keep me"), "the old contents are still there to recover");
        // nothing temporary is left lying around either
        let stray: Vec<_> = std::fs::read_dir(&cfg.home).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().contains(".tmp-")).collect();
        assert!(stray.is_empty());
    }

    #[test]
    fn a_key_stays_with_the_server_it_was_saved_for() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let (ours, other) = ("https://openrouter.ai/api/v1", "https://llm.example.com/v1");
        cfg.store_api_key("sk-ours").unwrap();
        assert_eq!(cfg.api_key_from(), Some(("sk-ours".into(), KeyFrom::Saved)));
        cfg.llm.move_to(other.into());
        assert_eq!(cfg.api_key(), None);
        assert!(cfg.unused_key_note().unwrap().contains("openrouter.ai"));
        assert!(crate::llm::model_credential(&cfg).line.contains("openrouter.ai"));
        // The rule is in the file, so a restart does not lose it.
        cfg.save().unwrap();
        assert_eq!(Config::read_saved(&cfg.home).unwrap().api_key(), None);
        cfg.llm.move_to("https://openrouter.ai/api/v2".into());
        assert_eq!(cfg.api_key().as_deref(), Some("sk-ours"), "the same server at another path");
        // From the environment it is the same, and a new value there is a new key.
        std::env::set_var("HERON_TEST_MOVING_KEY", "sk-first");
        cfg.llm.api_key_env = "HERON_TEST_MOVING_KEY".into();
        cfg.store_api_key("").unwrap();
        assert_eq!(cfg.api_key_from(), Some(("sk-first".into(), KeyFrom::Environment("HERON_TEST_MOVING_KEY".into()))));
        cfg.llm.move_to(other.into());
        assert_eq!(cfg.api_key(), None);
        assert!(cfg.unused_key_note().is_some());
        cfg.llm.move_to("https://third.example/v1".into());
        assert_eq!(cfg.api_key(), None);
        std::env::set_var("HERON_TEST_MOVING_KEY", "sk-second");
        assert_eq!(cfg.api_key().as_deref(), Some("sk-second"));
        std::env::set_var("HERON_TEST_MOVING_KEY", "sk-first");
        cfg.llm.move_to(ours.into());
        assert_eq!(cfg.api_key().as_deref(), Some("sk-first"));
    }

    #[test]
    fn a_key_never_crosses_the_internet_in_the_clear() {
        for (url, takes) in [
            ("https://llm.example.com/v1", true),
            ("http://llm.example.com/v1", false),
            ("http://8.8.8.8/v1", false),
            ("http://[2001:db8::1]/v1", false),
            ("http://localhost.example.com/v1", false),
            ("http://localhost:11434/v1", true),
            ("http://127.0.0.1:1/v1", true),
            ("http://[::1]:1/v1", true),
            ("http://192.168.1.5:11434/v1", true),
            ("http://100.100.1.2:11434/v1", true),
            ("http://100.128.1.2:11434/v1", false),
            ("http://studio.local:11434/v1", true),
            ("http://studio:11434/v1", true),
        ] {
            assert_eq!(LlmConfig { base_url: url.into(), ..Default::default() }.endpoint_takes_a_key(), takes, "{url}");
        }
    }

    #[test]
    fn a_key_entered_in_the_app_comes_before_one_found_in_the_environment() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        cfg.enroll_test_vault();
        cfg.llm.api_key_env = "HERON_TEST_FOUND_KEY".into();
        std::env::set_var("HERON_TEST_FOUND_KEY", "sk-found");
        cfg.llm.base_url = "https://api.anthropic.com/v1".into();
        cfg.store_api_key("sk-entered").unwrap();

        // Entered for this service: it is the one used, whatever the environment holds.
        cfg.llm.key_saved_for = "https://api.anthropic.com".into();
        assert_eq!(cfg.api_key_from(), Some(("sk-entered".to_string(), KeyFrom::Saved)));

        // Another service never receives it, by any spelling of the address.
        for other in ["https://openrouter.ai/api/v1", "http://api.anthropic.com/v1", "https://api.anthropic.com.example/v1", "https://api.anthropic.com:8443/v1"] {
            cfg.llm.base_url = other.into();
            let got = cfg.api_key_from();
            assert!(got.as_ref().is_none_or(|(key, from)| key != "sk-entered" && matches!(from, KeyFrom::Environment(_))), "{other}: {got:?}");
        }

        // A key saved before Heron kept its service keeps the order it had.
        cfg.llm.key_saved_for.clear();
        assert!(matches!(cfg.api_key_from(), Some((_, KeyFrom::Environment(_)))));
        std::env::remove_var("HERON_TEST_FOUND_KEY");
    }

    #[test]
    fn an_empty_key_variable_does_not_hide_the_configured_one() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.llm.api_key_env = "HERON_TEST_CONFIGURED_KEY".into();
        std::env::set_var("HERON_TEST_CONFIGURED_KEY", "sk-configured");
        let had = std::env::var("HERON_API_KEY").ok();
        std::env::set_var("HERON_API_KEY", "");
        let got = cfg.api_key();
        match had {
            Some(v) => std::env::set_var("HERON_API_KEY", v),
            None => std::env::remove_var("HERON_API_KEY"),
        }
        assert_eq!(got.as_deref(), Some("sk-configured"));
    }
}


#[cfg(test)]
mod legacy_secret_cleanup_tests {
    use super::*;

    #[test]
    fn clear_legacy_secret_removes_only_the_requested_file_entry() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().to_path_buf(), ..Default::default() };
        std::fs::create_dir_all(&cfg.home).unwrap();
        std::fs::write(
            cfg.secrets_path(),
            serde_json::json!({
                "telegram_token": "legacy-token",
                "other_secret": "keep-me"
            }).to_string(),
        ).unwrap();

        cfg.clear_legacy_secret("telegram_token").unwrap();

        let remaining = cfg.read_file_secrets().unwrap();
        assert!(!remaining.contains_key("telegram_token"));
        assert_eq!(remaining.get("other_secret").and_then(|v| v.as_str()), Some("keep-me"));
    }

    #[test]
    fn clear_legacy_secret_fails_closed_on_a_damaged_file() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().to_path_buf(), ..Default::default() };
        std::fs::create_dir_all(&cfg.home).unwrap();
        let path = cfg.secrets_path();
        std::fs::write(&path, "{damaged").unwrap();

        assert!(cfg.clear_legacy_secret("telegram_token").is_err());
        assert_eq!(std::fs::read_to_string(path).unwrap(), "{damaged");
    }

    #[test]
    fn legacy_secret_lock_child_process() {
        let (Ok(home), Ok(action)) = (
            std::env::var("HERON_LEGACY_SECRET_LOCK_TEST_HOME"),
            std::env::var("HERON_LEGACY_SECRET_LOCK_TEST_ACTION"),
        ) else {
            return;
        };
        let cfg = Config { home: PathBuf::from(home), ..Default::default() };
        std::fs::write(cfg.home.join(format!("{action}-started")), b"started").unwrap();
        match action.as_str() {
            "store" => cfg.store_secret("email_password", "replacement").unwrap(),
            "clear" => cfg.clear_legacy_secret("telegram_token").unwrap(),
            _ => panic!("unknown child action: {action}"),
        }
        std::fs::write(cfg.home.join(format!("{action}-complete")), b"done").unwrap();
    }

    fn assert_secret_writer_waits_for_process_lock(cfg: &Config, action: &str) {
        let lock = cfg.lock_legacy_secrets_file().unwrap();
        let started = cfg.home.join(format!("{action}-started"));
        let completed = cfg.home.join(format!("{action}-complete"));
        let executable = std::env::current_exe().unwrap();
        let mut child = std::process::Command::new(executable)
            .args([
                "--exact",
                "config::legacy_secret_cleanup_tests::legacy_secret_lock_child_process",
                "--nocapture",
            ])
            .env("HERON_LEGACY_SECRET_LOCK_TEST_HOME", &cfg.home)
            .env("HERON_LEGACY_SECRET_LOCK_TEST_ACTION", action)
            .spawn()
            .unwrap();

        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while !started.exists() {
            if let Some(status) = child.try_wait().unwrap() {
                panic!("secret writer child exited before attempting the lock: {status}");
            }
            assert!(std::time::Instant::now() < deadline, "secret writer child did not start");
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
        assert!(
            child.try_wait().unwrap().is_none(),
            "{action} must wait while another process owns the secrets-file lock"
        );

        drop(lock);
        let status = child.wait().unwrap();
        assert!(status.success(), "secret writer child failed: {status}");
        assert!(completed.exists(), "child did not complete {action}");
    }

    #[test]
    fn secrets_json_writers_are_serialized_across_processes() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().to_path_buf(), ..Default::default() };
        cfg.ensure_home().unwrap();
        std::fs::write(
            cfg.secrets_path(),
            serde_json::json!({
                "telegram_token": "legacy-token",
                "email_password": "old-password",
                "other_secret": "keep-me"
            }).to_string(),
        ).unwrap();

        // Exercise both kinds of writer while a different process owns the
        // lock. Without the OS lock these children would complete immediately.
        assert_secret_writer_waits_for_process_lock(&cfg, "store");
        assert_secret_writer_waits_for_process_lock(&cfg, "clear");

        let remaining = cfg.read_file_secrets().unwrap();
        assert!(!remaining.contains_key("telegram_token"));
        assert_eq!(cfg.secret("email_password").as_deref(), Some("replacement"));
        assert_eq!(remaining.get("other_secret").and_then(|v| v.as_str()), Some("keep-me"));
    }
}

#[cfg(test)]
#[path = "bug_props/config.rs"]
mod bug_properties;
