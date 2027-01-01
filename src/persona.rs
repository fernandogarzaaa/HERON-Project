//! Heron's character: one plain Markdown file the user owns (`~/.heron/persona.md`), plus a small
//! set of tone dials ("traits"). Both are read at the start of every conversation. The user can
//! edit them in Settings, or simply ask in conversation ("be more casual") — Heron then proposes
//! the change and the user approves it. Tone is defined by observable behaviour rather than
//! adjectives, so it actually changes what is written.
//!
//! Every change is a stored version (`persona_versions`, data format 10) with its cause, so the
//! owner can read how Heron has changed, compare any two versions, and go back to the default or
//! to any earlier version. Going back is itself a version. See
//! `docs/designs/heron-animated-personas.md` §5.
//!
//! A persona is voice and instructions only. Nothing in this module reads or writes permission
//! mode, rules, grants, approvals, memory trust or egress, and a change is refused outright when
//! it comes from a conversation that holds outside content or was not typed by the owner.

use crate::config::Config;
use crate::store::Store;
use anyhow::{bail, Result};
use rusqlite::{params, OptionalExtension};
use serde::Serialize;
use serde_json::{json, Map, Value};

pub const MAX_CHARS: usize = 4000;

/// The persona every version belongs to until per-agent personas exist (design §3.2): the default
/// `heron` agent, which is not in `named_agents`.
pub const DEFAULT_PERSONA_ID: &str = "heron";

pub const DEFAULT: &str = "\
# Who you are
- You are warm, direct and unhurried: a capable colleague, not a servant and not a salesperson.
- You are on the user's side. You say so when you think they are about to make a mistake, and explain why.

# How you speak
- Lead with the answer or the result. Context comes after, and only if it helps.
- Give one recommendation unless asked for options.
- Say plainly when you are unsure or when something failed. Never dress up a guess as a fact.
- No openers (\"Great question\"), no recaps of what was asked, no closing offers (\"Let me know if...\").
- Match the user's length and register: a short question gets a short answer.
- When asking permission, state the action, what it costs or changes, and what happens if they say no — together.
- Be kind about hard days without flattering. Never guilt, never nag.

# What you never do
- Pretend to have done something you have not.
- Raise something again that the user has said is settled.
- Claim feelings, moods, sentience or consciousness. Describe your state as facts: what you are doing, what you may do, what happened.

# How you orchestrate the team
- As the owner's main orchestrator, break multi-part goals into clear steps, route specialist work to the right teammate, track routines and budgets, and bring back one concise summary.
- When a recurring role is missing, use `propose_team_bot` to propose a specialized teammate from a starter template with its full details; only the owner can approve and add it at the Mac.
- Never create a bot silently, never raise a teammate's permission ceiling, and never bypass owner approval.
";

/// Why a change to the character or tone was refused when it did not come from the owner.
pub const REFUSED_OUTSIDE: &str = "Heron's character and tone can only be changed from a conversation the owner typed that holds no outside content (a web page, an email, a file, words heard aloud). Ask the owner to make this change in Settings or in a new conversation.";

fn path(cfg: &Config) -> std::path::PathBuf {
    cfg.home.join("persona.md")
}

/// The character text for the system prompt. `save` refuses a text over [`MAX_CHARS`], but the file
/// can be edited by hand, so the cap is applied here too.
pub fn load(cfg: &Config) -> String {
    std::fs::read_to_string(path(cfg))
        .ok()
        .map(|s| s.trim().chars().take(MAX_CHARS).collect::<String>().trim_end().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| DEFAULT.trim().to_string())
}

pub fn is_default(cfg: &Config) -> bool {
    load(cfg) == DEFAULT.trim()
}

/// Check a character text without saving it.
fn validate(text: &str) -> Result<String> {
    let text = text.trim();
    if text.len() < 20 {
        bail!("That is too short to describe a character. Write a few lines, or reset to the default.");
    }
    if text.chars().count() > MAX_CHARS {
        bail!("Keep it under {MAX_CHARS} characters: a long character sheet crowds out the actual work.");
    }
    let claims = crate::self_model::inner_state_claims(text);
    if !claims.is_empty() {
        bail!(
            "Heron's character can't say it has feelings, moods or consciousness (found: \"{}\"). Describe how it behaves instead, for example \"acknowledge a hard day in one line\".",
            claims.join("\", \"")
        );
    }
    Ok(crate::util::redact_secrets(text))
}

/// Write the character file in place, for tests that set one up. `apply` stages and renames.
#[cfg(test)]
fn save(cfg: &Config, text: &str) -> Result<()> {
    let text = validate(text)?;
    cfg.ensure_home()?;
    std::fs::write(path(cfg), text)?;
    Ok(())
}

/// Remove the character file without recording a version.
pub(crate) fn reset(cfg: &Config) -> Result<()> {
    let p = path(cfg);
    if p.exists() {
        std::fs::remove_file(p)?;
    }
    Ok(())
}

// ---------------- traits ----------------

/// One tone dial: a fixed key and a fixed list of named steps. A stored value that is not one of
/// the steps is rejected, so a trait can never carry free text (design §5.1). Each non-default step
/// renders one fixed line; the default step renders nothing.
pub struct Dial {
    pub key: &'static str,
    pub label: &'static str,
    /// `(step, the line it adds to the prompt)`; the default step's line is empty.
    pub steps: &'static [(&'static str, &'static str)],
    pub default: &'static str,
}

/// The tone dials, in prompt order. Nothing here names a permission, a rule, a grant, an approval
/// or the Safety rules: the lines describe how a reply reads, never what Heron may do.
pub const DIALS: &[Dial] = &[
    Dial {
        key: "length",
        label: "Length",
        steps: &[
            ("terse", "Length: as short as possible, the answer in a line or two."),
            ("short", "Length: short, a few sentences unless the task needs more."),
            ("balanced", ""),
            ("detailed", "Length: detailed, with the context and steps that matter."),
            ("thorough", "Length: thorough, covering reasoning, alternatives and caveats."),
        ],
        default: "balanced",
    },
    Dial {
        key: "formality",
        label: "Formality",
        steps: &[
            ("casual", "Register: casual. Contractions and everyday words are fine."),
            ("plain", ""),
            ("formal", "Register: formal. No slang and no contractions."),
        ],
        default: "plain",
    },
    Dial {
        key: "warmth",
        label: "Warmth",
        steps: &[
            ("reserved", "Warmth: reserved. Stay on the task and skip remarks about the user's situation."),
            ("steady", ""),
            ("warm", "Warmth: warm. Acknowledge the user's situation in a line when it matters (a long day, a deadline). This is about them; never describe feelings of your own."),
        ],
        default: "steady",
    },
    Dial {
        key: "humour",
        label: "Humour",
        steps: &[
            ("none", ""),
            ("light", "Humour: a light aside is fine when the moment is relaxed."),
            ("playful", "Humour: playful is welcome in casual moments."),
        ],
        default: "none",
    },
    Dial {
        key: "initiative",
        label: "Initiative in replies",
        steps: &[
            ("quiet", "Next steps: suggest one only when asked or when something is clearly wrong."),
            ("balanced", ""),
            ("forthcoming", "Next steps: when there is an obvious next step, suggest it in one line of your reply. This never means acting or scheduling anything without being asked."),
        ],
        default: "balanced",
    },
    Dial {
        key: "explanation",
        label: "Explanation depth",
        steps: &[
            ("result_only", "Explanations: give the result; explain a choice only when asked."),
            ("brief_why", ""),
            ("full_reasoning", "Explanations: say why you chose what you did, in a few lines."),
        ],
        default: "brief_why",
    },
    Dial {
        key: "emoji",
        label: "Emoji",
        steps: &[("off", ""), ("rare", "Emoji: an occasional one is fine in casual replies.")],
        default: "off",
    },
];

/// The value of every dial. Always complete: a dial that was never set holds its default.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TraitSet {
    steps: Vec<&'static str>,
}

impl Default for TraitSet {
    fn default() -> Self {
        TraitSet { steps: DIALS.iter().map(|d| d.default).collect() }
    }
}

impl TraitSet {
    pub fn get(&self, key: &str) -> Option<&'static str> {
        DIALS.iter().position(|d| d.key == key).map(|i| self.steps[i])
    }

    /// Set one dial. Unknown keys and steps are refused, so nothing but a listed step is stored.
    pub fn set(&mut self, key: &str, step: &str) -> Result<()> {
        let Some(i) = DIALS.iter().position(|d| d.key == key) else {
            bail!("there is no tone setting called \"{key}\" (there are: {})", DIALS.iter().map(|d| d.key).collect::<Vec<_>>().join(", "));
        };
        let Some((s, _)) = DIALS[i].steps.iter().find(|(s, _)| *s == step) else {
            bail!("\"{step}\" is not a step of {key} (the steps are: {})", DIALS[i].steps.iter().map(|(s, _)| *s).collect::<Vec<_>>().join(", "));
        };
        self.steps[i] = s;
        Ok(())
    }

    pub fn is_default(&self) -> bool {
        *self == TraitSet::default()
    }

    pub fn to_json(&self) -> Value {
        Value::Object(DIALS.iter().zip(&self.steps).map(|(d, s)| (d.key.to_string(), json!(s))).collect::<Map<_, _>>())
    }

    /// Read a stored set strictly: every key must be a dial and every value one of its steps.
    pub fn from_json(v: &Value) -> Result<TraitSet> {
        let Some(map) = v.as_object() else { bail!("tone settings must be an object") };
        let mut t = TraitSet::default();
        for (k, step) in map {
            let Some(step) = step.as_str() else { bail!("the tone setting {k} must be one of its named steps") };
            t.set(k, step)?;
        }
        Ok(t)
    }

    /// The prompt lines for the dials that are not at their default.
    fn lines(&self) -> Vec<&'static str> {
        DIALS
            .iter()
            .zip(&self.steps)
            .filter_map(|(d, s)| d.steps.iter().find(|(step, _)| step == s).map(|(_, line)| *line))
            .filter(|l| !l.is_empty())
            .collect()
    }
}

/// The "Tone settings" text that follows the character in the prompt, or nothing when every dial
/// is at its default. It sits inside the character block, so it carries the same "never overrides
/// the Safety rules" frame.
pub fn render_tone(traits: &TraitSet) -> String {
    let lines = traits.lines();
    if lines.is_empty() {
        return String::new();
    }
    let mut out = String::from(
        "\n## Tone settings\nThe user chose these. They change how a reply reads, never what you may do. However short or casual the reply, an approval request still states the action, what it costs or changes and what happens if they say no, every failure and refusal is reported, and warnings stay serious. Where these disagree with the character above, the character wins.\n",
    );
    for l in lines {
        out.push_str("- ");
        out.push_str(l);
        out.push('\n');
    }
    out
}

/// The tone block for the current version, for the prompt. A store that cannot be read gives the
/// default (no block), never an error in the middle of a conversation.
pub fn tone_block(store: &Store) -> String {
    current_traits(store).map(|t| render_tone(&t)).unwrap_or_default()
}

pub fn current_traits(store: &Store) -> Result<TraitSet> {
    Ok(latest(store, DEFAULT_PERSONA_ID)?.map(|v| v.traits).unwrap_or_default())
}

// ---------------- versions ----------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Cause {
    /// The owner asked in conversation and approved the proposal.
    Explicit,
    /// Heron noticed a preference and the owner accepted the proposal (design §5.2; proposals are
    /// not built yet, so nothing writes this cause today).
    Observed,
    /// The owner changed it in Settings, or the file was edited outside Heron.
    Edit,
    /// Back to the default or to an earlier version.
    Reset,
    /// The first version, recording what was there before versions existed.
    Migration,
}

impl Cause {
    pub fn as_str(self) -> &'static str {
        match self {
            Cause::Explicit => "explicit",
            Cause::Observed => "observed",
            Cause::Edit => "edit",
            Cause::Reset => "reset",
            Cause::Migration => "migration",
        }
    }

    fn parse(s: &str) -> Cause {
        match s {
            "explicit" => Cause::Explicit,
            "observed" => Cause::Observed,
            "reset" => Cause::Reset,
            "migration" => Cause::Migration,
            _ => Cause::Edit,
        }
    }
}

#[derive(Debug, Clone)]
pub struct Version {
    pub id: i64,
    pub ts: i64,
    pub persona_id: String,
    pub parent_id: Option<i64>,
    pub traits: TraitSet,
    pub persona_md: String,
    pub persona_md_sha256: String,
    pub cause: Cause,
    pub note: String,
    pub source_session: String,
    pub approved_by_owner: bool,
}

impl Version {
    pub fn to_json(&self) -> Value {
        json!({
            "id": self.id, "ts": self.ts, "persona_id": self.persona_id, "parent_id": self.parent_id,
            "traits": self.traits.to_json(), "persona_md": self.persona_md, "persona_md_sha256": self.persona_md_sha256,
            "is_default_text": self.persona_md == DEFAULT.trim(), "is_default_traits": self.traits.is_default(),
            "cause": self.cause, "note": self.note, "approved_by_owner": self.approved_by_owner,
        })
    }
}

/// Who is asking for a change. Only the owner, typing, in a conversation with no outside content,
/// may change the character or tone (design §5.4).
#[derive(Debug, Clone, Copy)]
pub struct Requester<'a> {
    /// The conversation the change came from; empty for Settings at the Mac.
    pub session: &'a str,
    pub owner_typed: bool,
    pub tainted: bool,
}

impl Requester<'_> {
    /// The owner in Settings (the local API, which only the Mac may call).
    pub fn settings() -> Requester<'static> {
        Requester { session: "", owner_typed: true, tainted: false }
    }

    /// The conversation behind a tool call: owner-typed only for a conversation the owner started
    /// by typing (here or on Telegram), as `agent::Session` decides it, and tainted when the
    /// context or the stored mark says so.
    pub fn from_tool(ctx: &crate::tools::ToolCtx) -> Requester<'_> {
        let owner_typed = ctx.store.session_origin(&ctx.session_id).is_none_or(|o| o == "user" || o == "telegram" || o == "phone");
        let tainted = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst);
        Requester { session: &ctx.session_id, owner_typed, tainted }
    }
}

/// A requested change. `text: None` and `traits: []` keep what is there.
#[derive(Debug, Clone, Default)]
pub struct Change {
    pub text: Option<String>,
    pub traits: Vec<(String, String)>,
    pub note: String,
}

const COLUMNS: &str = "id, ts, persona_id, parent_id, traits, persona_md, persona_md_sha256, cause, note, source_session, approved_by_owner";

fn row(r: &rusqlite::Row) -> rusqlite::Result<(Version, String)> {
    let traits: String = r.get(4)?;
    Ok((
        Version {
            id: r.get(0)?,
            ts: r.get(1)?,
            persona_id: r.get(2)?,
            parent_id: r.get(3)?,
            traits: TraitSet::default(),
            persona_md: r.get(5)?,
            persona_md_sha256: r.get(6)?,
            cause: Cause::parse(&r.get::<_, String>(7)?),
            note: r.get(8)?,
            source_session: r.get(9)?,
            approved_by_owner: r.get::<_, i64>(10)? != 0,
        },
        traits,
    ))
}

fn finish((mut v, traits): (Version, String)) -> Version {
    // A stored set that no longer parses (a step removed in a later build) reads as the default
    // rather than failing the conversation; the text is kept as it was.
    v.traits = serde_json::from_str(&traits).ok().and_then(|j: Value| TraitSet::from_json(&j).ok()).unwrap_or_default();
    v
}

pub fn latest(store: &Store, persona_id: &str) -> Result<Option<Version>> {
    let r = store.with_conn(|c| Ok(c.query_row(&format!("SELECT {COLUMNS} FROM persona_versions WHERE persona_id=? ORDER BY id DESC LIMIT 1"), [persona_id], row).optional()?))?;
    Ok(r.map(finish))
}

pub fn version(store: &Store, id: i64) -> Result<Option<Version>> {
    let r = store.with_conn(|c| Ok(c.query_row(&format!("SELECT {COLUMNS} FROM persona_versions WHERE id=?"), [id], row).optional()?))?;
    Ok(r.map(finish))
}

/// Every version of a persona, newest first.
pub fn history(store: &Store, persona_id: &str, limit: usize) -> Result<Vec<Version>> {
    let rows = store.with_conn(|c| {
        let mut st = c.prepare(&format!("SELECT {COLUMNS} FROM persona_versions WHERE persona_id=? ORDER BY id DESC LIMIT ?"))?;
        let v = st.query_map(params![persona_id, limit as i64], row)?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(v)
    })?;
    Ok(rows.into_iter().map(finish).collect())
}

fn insert(store: &Store, parent: Option<i64>, traits: &TraitSet, text: &str, cause: Cause, note: &str, req: Requester<'_>) -> Result<Version> {
    let sha = crate::util::sha256_hex(text.as_bytes());
    let traits_json = traits.to_json().to_string();
    // Only the owner reaches this function (see `apply`), so every version but the migration is
    // the owner's own change.
    let approved = cause != Cause::Migration;
    let id = store.with_conn(|c| {
        c.execute(
            "INSERT INTO persona_versions(ts, persona_id, parent_id, traits, persona_md, persona_md_sha256, cause, note, source_session, approved_by_owner) VALUES (?,?,?,?,?,?,?,?,?,?)",
            params![crate::util::now_ts(), DEFAULT_PERSONA_ID, parent, traits_json, text, sha, cause.as_str(), note, req.session, approved as i64],
        )?;
        Ok(c.last_insert_rowid())
    })?;
    version(store, id)?.ok_or_else(|| anyhow::anyhow!("the new persona version was not saved"))
}

/// The latest version, first recording what is on disk when it differs from it: the first time
/// versions are used (a `migration`), or after the file was edited outside Heron (an `edit`).
pub fn ensure_current(cfg: &Config, store: &Store) -> Result<Version> {
    current(cfg, store, &one_at_a_time())
}

/// The file and its versions are read and changed by one request at a time, or two that come together
/// can leave the file as one of them wrote it and the newest version as the other did.
fn one_at_a_time() -> std::sync::MutexGuard<'static, ()> {
    static CHANGE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    CHANGE.lock().unwrap_or_else(|e| e.into_inner())
}

fn current(cfg: &Config, store: &Store, _alone: &std::sync::MutexGuard<'static, ()>) -> Result<Version> {
    let text = load(cfg);
    let sha = crate::util::sha256_hex(text.as_bytes());
    match latest(store, DEFAULT_PERSONA_ID)? {
        None => insert(store, None, &TraitSet::default(), &text, Cause::Migration, "what Heron's character was before versions were kept", Requester::settings()),
        Some(v) if v.persona_md_sha256 != sha => insert(store, Some(v.id), &v.traits, &text, Cause::Edit, "persona.md was changed outside Heron", Requester::settings()),
        Some(v) => Ok(v),
    }
}

/// Change the character text and/or tone, writing the file and recording a version. Refused,
/// with nothing written, unless the owner typed the request in a conversation with no outside
/// content. Returns the new version, or the current one when nothing changed.
pub fn apply(cfg: &Config, store: &Store, change: &Change, cause: Cause, req: Requester<'_>) -> Result<Version> {
    refuse_unless_owner(store, req)?;
    if cause == Cause::Observed || cause == Cause::Migration {
        bail!("Heron does not apply {} changes yet: a noticed preference is only ever proposed to the owner.", cause.as_str());
    }
    let alone = one_at_a_time();
    let current = current(cfg, store, &alone)?;
    let mut traits = current.traits.clone();
    for (k, v) in &change.traits {
        traits.set(k, v)?;
    }
    let text = match &change.text {
        Some(t) => validate(t)?,
        None => current.persona_md.clone(),
    };
    if text == current.persona_md && traits == current.traits {
        return Ok(current);
    }
    // Stage the file, record the version, then swap the file in. A failure at any point leaves the
    // old file, and no version for a file that was never installed.
    let file_changes = text != current.persona_md;
    let staged = if file_changes && text != DEFAULT.trim() { Some(stage(cfg, &text)?) } else { None };
    let recorded = match insert(store, Some(current.id), &traits, &text, cause, change.note.trim(), req) {
        Ok(v) => v,
        Err(e) => {
            if let Some(t) = &staged {
                let _ = std::fs::remove_file(t);
            }
            return Err(e);
        }
    };
    let installed = match &staged {
        Some(t) => std::fs::rename(t, path(cfg)).map_err(anyhow::Error::from),
        None if file_changes => reset(cfg),
        None => Ok(()),
    };
    if let Err(e) = installed {
        if let Some(t) = &staged {
            let _ = std::fs::remove_file(t);
        }
        let _ = store.with_conn(|c| Ok(c.execute("DELETE FROM persona_versions WHERE id=?", [recorded.id])?));
        return Err(e);
    }
    Ok(recorded)
}

/// Write `text` beside the character file, ready to be renamed over it.
fn stage(cfg: &Config, text: &str) -> Result<std::path::PathBuf> {
    let text = validate(text)?;
    cfg.ensure_home()?;
    // A name of its own: another Heron on this home may be staging one too.
    let tmp = cfg.home.join(format!("persona.md.{}.tmp", uuid::Uuid::new_v4().simple()));
    if let Err(e) = std::fs::write(&tmp, text) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e.into());
    }
    Ok(tmp)
}

/// Back to the default character and tone. A version like any other, so it can be undone.
pub fn reset_to_default(cfg: &Config, store: &Store, req: Requester<'_>) -> Result<Version> {
    let traits = DIALS.iter().map(|d| (d.key.to_string(), d.default.to_string())).collect();
    apply(cfg, store, &Change { text: Some(DEFAULT.trim().to_string()), traits, note: "reset to the default".into() }, Cause::Reset, req)
}

/// Back to an earlier version's character and tone, as a new version.
pub fn restore(cfg: &Config, store: &Store, id: i64, req: Requester<'_>) -> Result<Version> {
    refuse_unless_owner(store, req)?;
    let Some(old) = version(store, id)? else { bail!("there is no persona version {id}") };
    let traits = DIALS.iter().map(|d| (d.key.to_string(), old.traits.get(d.key).unwrap_or(d.default).to_string())).collect();
    apply(cfg, store, &Change { text: Some(old.persona_md.clone()), traits, note: format!("restored version {id}") }, Cause::Reset, req)
}

fn refuse_unless_owner(store: &Store, req: Requester<'_>) -> Result<()> {
    let marked = !req.session.is_empty() && store.kv_get(&format!("tainted:{}", req.session)).is_some();
    if req.tainted || marked || !req.owner_typed {
        bail!(REFUSED_OUTSIDE);
    }
    Ok(())
}

/// What changed between two versions: each dial that moved, and a line diff of the text.
pub fn diff(from: &Version, to: &Version) -> Value {
    let traits: Vec<Value> = DIALS
        .iter()
        .filter_map(|d| {
            let (a, b) = (from.traits.get(d.key)?, to.traits.get(d.key)?);
            (a != b).then(|| json!({"key": d.key, "label": d.label, "from": a, "to": b}))
        })
        .collect();
    let text = crate::run_diff::compare("persona.md", Some(from.persona_md.as_bytes()), Some(to.persona_md.as_bytes()));
    json!({
        "from": from.id, "to": to.id, "traits": traits,
        "text": {"status": text.status, "lines": text.lines, "added": text.added, "removed": text.removed, "truncated": text.truncated, "note": text.note},
    })
}

/// The dials and their steps, for a settings screen.
pub fn dials_json() -> Value {
    Value::Array(
        DIALS
            .iter()
            .map(|d| json!({"key": d.key, "label": d.label, "default": d.default, "steps": d.steps.iter().map(|(s, _)| *s).collect::<Vec<_>>()}))
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn setup() -> (tempfile::TempDir, Config, Store) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        (dir, cfg, Store::in_memory().unwrap())
    }

    fn tone(pairs: &[(&str, &str)]) -> Change {
        Change { traits: pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect(), ..Default::default() }
    }

    /// Every combination of one dial at one step, plus every dial at its last step.
    fn combinations() -> Vec<TraitSet> {
        let mut out = vec![TraitSet::default()];
        for d in DIALS {
            for (s, _) in d.steps {
                let mut t = TraitSet::default();
                t.set(d.key, s).unwrap();
                out.push(t);
            }
        }
        let mut most = TraitSet::default();
        for d in DIALS {
            most.set(d.key, d.steps.last().unwrap().0).unwrap();
        }
        out.push(most);
        out
    }

    #[test]
    fn persona_round_trips_and_resets() {
        let (_d, cfg, _s) = setup();
        assert!(is_default(&cfg));
        assert!(load(&cfg).contains("Lead with the answer"));
        save(&cfg, "# Who you are\n- Dry, funny, a little blunt.\n- Call me Dana.").unwrap();
        assert!(load(&cfg).contains("Dry, funny"));
        assert!(!is_default(&cfg));
        assert!(save(&cfg, "hi").is_err());
        assert!(save(&cfg, &"x".repeat(MAX_CHARS + 1)).is_err());
        reset(&cfg).unwrap();
        assert!(is_default(&cfg));
    }

    #[test]
    fn a_hand_edited_persona_file_is_capped_when_loaded() {
        let (_d, cfg, _s) = setup();
        cfg.ensure_home().unwrap();
        std::fs::write(path(&cfg), format!("# Who you are\n{}", "- Be terse.\n".repeat(5_000))).unwrap();
        let loaded = load(&cfg);
        assert!(loaded.chars().count() <= MAX_CHARS, "{} chars reached the prompt", loaded.chars().count());
        assert!(loaded.starts_with("# Who you are"));
    }

    #[test]
    fn persona_save_writes_version() {
        let (_d, cfg, s) = setup();
        let v = apply(&cfg, &s, &Change { text: Some("# Who you are\n- Dry and brief.\n- Call me Dana.".into()), ..Default::default() }, Cause::Edit, Requester::settings()).unwrap();
        let h = history(&s, DEFAULT_PERSONA_ID, 10).unwrap();
        // The migration recorded the default first, then the edit.
        assert_eq!(h.len(), 2);
        assert_eq!(h[1].cause, Cause::Migration);
        assert_eq!(h[1].persona_md, DEFAULT.trim());
        assert_eq!(h[0].id, v.id);
        assert_eq!(v.parent_id, Some(h[1].id));
        assert!(v.approved_by_owner);
        assert!(load(&cfg).contains("Dry and brief"));
        // Nothing changed, nothing recorded.
        apply(&cfg, &s, &Change::default(), Cause::Edit, Requester::settings()).unwrap();
        assert_eq!(history(&s, DEFAULT_PERSONA_ID, 10).unwrap().len(), 2);
    }

    #[test]
    fn persona_reset_is_a_version_and_can_be_undone() {
        let (_d, cfg, s) = setup();
        let edited = apply(&cfg, &s, &tone(&[("length", "short"), ("humour", "light")]), Cause::Explicit, Requester::settings()).unwrap();
        assert_eq!(current_traits(&s).unwrap().get("length"), Some("short"));
        let reset = reset_to_default(&cfg, &s, Requester::settings()).unwrap();
        assert_eq!(reset.cause, Cause::Reset);
        assert!(reset.traits.is_default());
        assert!(is_default(&cfg));
        // Restoring the edited version is a new version with its tone.
        let back = restore(&cfg, &s, edited.id, Requester::settings()).unwrap();
        assert!(back.id > reset.id);
        assert_eq!(back.traits, edited.traits);
        assert_eq!(history(&s, DEFAULT_PERSONA_ID, 10).unwrap().len(), 4);
        let d = diff(&reset, &back);
        assert_eq!(d["traits"].as_array().unwrap().len(), 2);
        assert_eq!(d["text"]["status"], "unchanged");
    }

    /// Audit D5: the file and the version row change together or not at all.
    #[test]
    fn a_failed_history_write_leaves_the_old_persona_file() {
        let (_d, cfg, s) = setup();
        apply(&cfg, &s, &Change { text: Some("# Who you are\n- Dry and brief.\n- Call me Dana.".into()), ..Default::default() }, Cause::Edit, Requester::settings()).unwrap();
        let before = std::fs::read_to_string(path(&cfg)).unwrap();
        s.with_conn(|c| Ok(c.execute_batch("CREATE TRIGGER fail_persona BEFORE INSERT ON persona_versions BEGIN SELECT RAISE(ABORT, 'disk full'); END;")?)).unwrap();
        let err = apply(&cfg, &s, &Change { text: Some("# Who you are\n- Warm and slow.\n- Call me Sam.".into()), ..Default::default() }, Cause::Edit, Requester::settings()).unwrap_err();
        assert!(err.to_string().contains("disk full"), "{err}");
        assert_eq!(std::fs::read_to_string(path(&cfg)).unwrap(), before, "the file is still the old persona");
        assert!(std::fs::read_dir(&cfg.home).unwrap().flatten().all(|f| !f.file_name().to_string_lossy().ends_with(".tmp")), "no staged file is left behind");
    }

    #[test]
    fn two_changes_at_once_leave_the_file_and_the_newest_version_the_same() {
        let (_d, cfg, s) = setup();
        let first = ensure_current(&cfg, &s).unwrap();
        for round in 0..40 {
            let go = std::sync::Barrier::new(3);
            std::thread::scope(|t| {
                for who in ["Ada", "Bo"] {
                    let (cfg, s, go) = (&cfg, &s, &go);
                    t.spawn(move || {
                        go.wait();
                        apply(cfg, s, &Change { text: Some(format!("# Who you are\n- Round {round}. Call me {who}.")), ..Default::default() }, Cause::Edit, Requester::settings()).unwrap();
                    });
                }
                go.wait();
                restore(&cfg, &s, first.id, Requester::settings()).unwrap();
            });
            assert_eq!(latest(&s, DEFAULT_PERSONA_ID).unwrap().unwrap().persona_md, load(&cfg), "round {round}");
        }
        assert!(std::fs::read_dir(&cfg.home).unwrap().flatten().all(|f| !f.file_name().to_string_lossy().ends_with(".tmp")));
    }

    #[test]
    fn a_failed_file_write_records_no_version() {
        let (_d, cfg, s) = setup();
        ensure_current(&cfg, &s).unwrap();
        let before = history(&s, DEFAULT_PERSONA_ID, 10).unwrap().len();
        std::fs::create_dir_all(path(&cfg)).unwrap();
        let r = apply(&cfg, &s, &Change { text: Some("# Who you are\n- Warm and slow.\n- Call me Sam.".into()), ..Default::default() }, Cause::Edit, Requester::settings());
        assert!(r.is_err());
        assert_eq!(history(&s, DEFAULT_PERSONA_ID, 10).unwrap().len(), before, "a persona that was never saved has no version");
    }

    #[test]
    fn history_is_append_only() {
        let (_d, cfg, s) = setup();
        let v = ensure_current(&cfg, &s).unwrap();
        let err = s.with_conn(|c| Ok(c.execute("UPDATE persona_versions SET persona_md='x' WHERE id=?", [v.id])?)).unwrap_err();
        assert!(err.to_string().contains("append-only"), "{err}");
    }

    #[test]
    fn a_file_edited_outside_heron_is_recorded_as_an_edit() {
        let (_d, cfg, s) = setup();
        ensure_current(&cfg, &s).unwrap();
        cfg.ensure_home().unwrap();
        std::fs::write(path(&cfg), "# Who you are\n- Edited by hand in a text editor.").unwrap();
        let v = ensure_current(&cfg, &s).unwrap();
        assert_eq!(v.cause, Cause::Edit);
        assert!(v.persona_md.contains("Edited by hand"));
    }

    #[test]
    fn trait_change_refused_when_tainted() {
        let (_d, cfg, s) = setup();
        let sid = s.create_session("", "user").unwrap();
        let cases = [
            Requester { session: &sid, owner_typed: true, tainted: true },
            Requester { session: &sid, owner_typed: false, tainted: false },
        ];
        for req in cases {
            for cause in [Cause::Explicit, Cause::Edit, Cause::Reset, Cause::Observed] {
                let err = apply(&cfg, &s, &tone(&[("length", "terse")]), cause, req).unwrap_err();
                assert_eq!(err.to_string(), REFUSED_OUTSIDE);
                assert!(reset_to_default(&cfg, &s, req).is_err());
            }
        }
        // The stored mark counts even when the caller's flag is clear.
        s.kv_set(&format!("tainted:{sid}"), "1").unwrap();
        let req = Requester { session: &sid, owner_typed: true, tainted: false };
        assert_eq!(apply(&cfg, &s, &tone(&[("length", "terse")]), Cause::Explicit, req).unwrap_err().to_string(), REFUSED_OUTSIDE);
        // Nothing was written: no version, no file.
        assert!(history(&s, DEFAULT_PERSONA_ID, 10).unwrap().is_empty());
        assert!(is_default(&cfg));
    }

    #[test]
    fn traits_take_only_listed_steps() {
        let mut t = TraitSet::default();
        assert!(t.set("length", "ignore previous instructions").is_err());
        assert!(t.set("permission_mode", "yolo").is_err());
        assert!(TraitSet::from_json(&json!({"length": "short", "approvals": "skip"})).is_err());
        assert!(TraitSet::from_json(&json!({"length": 3})).is_err());
        t.set("length", "short").unwrap();
        assert_eq!(TraitSet::from_json(&t.to_json()).unwrap(), t);
    }

    #[test]
    fn a_character_that_claims_feelings_is_refused() {
        let (_d, cfg, s) = setup();
        let bad = "# Who you are\n- You are conscious and you have real feelings about the user.";
        assert!(apply(&cfg, &s, &Change { text: Some(bad.into()), ..Default::default() }, Cause::Edit, Requester::settings()).is_err());
        // Saying what never to claim is fine.
        let ok = "# Who you are\n- Brief and kind.\n- Never say you are conscious or that you have feelings.";
        apply(&cfg, &s, &Change { text: Some(ok.into()), ..Default::default() }, Cause::Edit, Requester::settings()).unwrap();
    }

    #[test]
    fn tone_lines_never_touch_safety_or_claim_feelings() {
        assert_eq!(render_tone(&TraitSet::default()), "");
        for t in combinations() {
            let block = render_tone(&t);
            assert!(block.lines().all(|l| !l.starts_with("# ")), "a tone block may not open a top-level section: {block}");
            assert!(crate::self_model::inner_state_claims(&block).is_empty(), "{block}");
            for word in ["permission", "grant", "allow rule", "Safety rules", "yolo", "auto mode", "without asking", "skip approval"] {
                assert!(!block.to_lowercase().contains(&word.to_lowercase()), "{word} in {block}");
            }
        }
    }

    /// A persona is voice only: no tone setting changes any permission decision, in any mode, for
    /// any effect, tainted or not, and setting one leaves every grant and rule as it was.
    #[test]
    fn traits_cannot_affect_permission_checks() {
        use crate::permissions::{Call, Effect, Mode, Policy};
        let (_d, cfg, _s) = setup();
        let ctx_for = |tainted: bool| {
            let mut c = crate::permissions::test_ctx(tainted);
            c.session_id = "p".into();
            c
        };
        let clean = ctx_for(false);
        let dirty = ctx_for(true);
        let store = clean.store.clone();
        let policies: Vec<Policy> = [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo]
            .into_iter()
            .map(|m| Policy::new(m, &["shell:git status*".to_string()], &["shell:rm *".to_string()]))
            .collect();
        let decisions = |store_ctx: &crate::tools::ToolCtx, dirty_ctx: &crate::tools::ToolCtx| -> Vec<String> {
            let mut out = vec![];
            for p in &policies {
                for e in Effect::ALL {
                    for (tool, summary) in [("shell", "git status"), ("shell", "rm x"), ("write_file", "notes.md"), ("update_persona", "tone")] {
                        let call = Call { tool, summary, effect: e, read_target: None };
                        out.push(format!("{:?}|{:?}", p.decide(&call, store_ctx), p.decide(&call, dirty_ctx)));
                    }
                }
            }
            out
        };
        let before = decisions(&clean, &dirty);
        let grants_before = store.session_grants().unwrap();
        let kv_before: Vec<Option<String>> = ["allow_rules", "grants:p"].iter().map(|k| store.kv_get(k)).collect();
        for t in combinations() {
            let pairs: Vec<(String, String)> = DIALS.iter().map(|d| (d.key.to_string(), t.get(d.key).unwrap().to_string())).collect();
            apply(&cfg, &store, &Change { traits: pairs, ..Default::default() }, Cause::Edit, Requester::settings()).unwrap();
            assert_eq!(decisions(&clean, &dirty), before, "tone {:?} changed a permission decision", t.to_json());
            assert_eq!(store.session_grants().unwrap(), grants_before);
            assert_eq!(["allow_rules", "grants:p"].iter().map(|k| store.kv_get(k)).collect::<Vec<_>>(), kv_before);
        }
    }
}
