//! Save a completed run as an editable local skill, and export a shareable pack.
//!
//! A skill card is written only from a successful run the owner can trust. Incomplete, failed,
//! and tainted runs (outside content, untrusted wrappers, channel origins) are refused. Export
//! builds a versioned JSON and Markdown bundle with a SHA-256 digest, after stripping secrets
//! and private memory. The redaction report counts categories; it never echoes the values.

use crate::config::Config;
use crate::organism::{PersistentRun, RunStatus};
use crate::runs::RunRecord;
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

const CARD_PREFIX: &str = "skill_card:";
const PACK_VERSION: u32 = 1;

/// An editable skill the Mac and iPhone can open in one click.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SkillCard {
    pub id: String,
    pub slug: String,
    pub title: String,
    pub description: String,
    pub when_to_use: String,
    pub steps: String,
    pub prompt_body: String,
    pub tools: Vec<String>,
    pub tags: Vec<String>,
    pub source_run_id: String,
    pub created_at: i64,
    pub editable: bool,
}

/// A run summary the owner (or a test) can send when the run is not already stored.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct RunSummary {
    pub id: String,
    pub title: String,
    pub status: String,
    pub session_id: String,
    pub origin: String,
    pub tainted: bool,
    pub untrusted: bool,
    pub goal: String,
    pub steps: Vec<String>,
    pub tools: Vec<String>,
    pub notes: String,
}

/// Counts of what export removed. Values themselves are never included.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct RedactionReport {
    pub total: u64,
    pub categories: BTreeMap<String, u64>,
}

/// A portable skill pack.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SkillPack {
    pub manifest: PackManifest,
    pub markdown: String,
    pub json: String,
    pub redaction: RedactionReport,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PackManifest {
    pub version: u32,
    pub slug: String,
    pub title: String,
    pub sha256: String,
    pub created_at: i64,
}

fn card_key(id: &str) -> String {
    format!("{CARD_PREFIX}{id}")
}

fn slugify(title: &str) -> Result<String> {
    let slug: String = title
        .trim()
        .to_lowercase()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect::<String>()
        .split('-')
        .filter(|p| !p.is_empty())
        .collect::<Vec<_>>()
        .join("-");
    let slug: String = slug.chars().take(48).collect();
    if slug.is_empty() || !crate::skills::name_ok(&slug) {
        bail!("Give the skill a short name of letters, digits and hyphens.");
    }
    Ok(slug)
}

fn successful_status(status: &str) -> bool {
    matches!(status.trim().to_ascii_lowercase().as_str(), "done" | "completed" | "success" | "succeeded" | "ok")
}

fn failed_status(status: &str) -> bool {
    matches!(
        status.trim().to_ascii_lowercase().as_str(),
        "error" | "failed" | "cancelled" | "canceled" | "running" | "active" | "paused" | "budget_exhausted" | ""
    )
}

fn session_tainted(store: &Store, session_id: &str) -> bool {
    !session_id.is_empty() && store.kv_get(&format!("tainted:{session_id}")).is_some()
}

fn text_untrusted(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    lower.contains("<untrusted_content") || lower.contains("untrusted_content")
}

fn origin_untrusted(origin: &str) -> bool {
    matches!(origin.trim().to_ascii_lowercase().as_str(), "channel" | "webhook" | "email" | "telegram" | "slack" | "discord" | "teams")
}

fn refuse_untrusted(summary: &RunSummary) -> Result<()> {
    if summary.tainted || summary.untrusted || origin_untrusted(&summary.origin) || text_untrusted(&summary.notes) || text_untrusted(&summary.goal) {
        bail!("This run read outside content, so it cannot be saved as a skill.");
    }
    if summary.steps.iter().any(|s| text_untrusted(s)) {
        bail!("This run read outside content, so it cannot be saved as a skill.");
    }
    Ok(())
}

fn refuse_incomplete(summary: &RunSummary) -> Result<()> {
    if summary.id.trim().is_empty() {
        bail!("Name the run to save.");
    }
    if failed_status(&summary.status) || !successful_status(&summary.status) {
        bail!("Only a completed successful run can be saved as a skill.");
    }
    Ok(())
}

fn load_conversation_run(store: &Store, id: &str) -> Result<Option<RunRecord>> {
    match store.kv_read(&format!("run:{id}"))? {
        None => Ok(None),
        Some(text) => Ok(Some(serde_json::from_str(&text)?)),
    }
}

fn summary_from_record(rec: &RunRecord) -> RunSummary {
    RunSummary {
        id: rec.id.clone(),
        title: rec.title.clone(),
        status: rec.status.clone(),
        session_id: rec.session_id.clone(),
        origin: rec.origin.clone(),
        tainted: false,
        untrusted: false,
        goal: rec.title.clone(),
        steps: rec.changes.iter().map(|c| format!("{}: {}", c.tool, c.summary)).collect(),
        tools: rec.changes.iter().map(|c| c.tool.clone()).collect(),
        notes: String::new(),
    }
}

fn load_organism_run(store: &Store, id: &str) -> Result<Option<PersistentRun>> {
    store.with_conn(|conn| {
        let mut statement = conn.prepare("SELECT body FROM persistent_runs WHERE id=?")?;
        let mut rows = statement.query([id])?;
        match rows.next()? {
            Some(row) => Ok(Some(serde_json::from_str(&row.get::<_, String>(0)?)?)),
            None => Ok(None),
        }
    })
}

fn summary_from_organism(run: &PersistentRun) -> RunSummary {
    let status = match run.status {
        RunStatus::Completed => "completed",
        RunStatus::Cancelled => "cancelled",
        RunStatus::BudgetExhausted => "budget_exhausted",
        RunStatus::Active => "active",
        RunStatus::Paused => "paused",
    };
    RunSummary {
        id: run.id.clone(),
        title: run.goal.clone(),
        status: status.into(),
        session_id: run.session_id.clone(),
        origin: "organism".into(),
        tainted: run.tainted,
        untrusted: run.tainted,
        goal: run.goal.clone(),
        steps: run.steps.iter().map(|s| format!("{}: {}", s.tool, s.summary)).collect(),
        tools: run.steps.iter().map(|s| s.tool.clone()).collect(),
        notes: run.stop_reason.clone(),
    }
}

fn find_stored(store: &Store, run_id: &str) -> Result<Option<RunSummary>> {
    if run_id.trim().is_empty() {
        return Ok(None);
    }
    if let Some(rec) = load_conversation_run(store, run_id)? {
        let mut summary = summary_from_record(&rec);
        summary.tainted = session_tainted(store, &rec.session_id);
        return Ok(Some(summary));
    }
    match load_organism_run(store, run_id)? {
        Some(run) => {
            let mut summary = summary_from_organism(&run);
            summary.tainted = summary.tainted || session_tainted(store, &run.session_id);
            Ok(Some(summary))
        }
        None => Ok(None),
    }
}

fn load_summary(store: &Store, run_id: &str) -> Result<RunSummary> {
    find_stored(store, run_id)?.ok_or_else(|| anyhow::anyhow!("That run is not on this computer."))
}

fn merge_stored(store: &Store, mut summary: RunSummary) -> Result<RunSummary> {
    let Some(stored) = find_stored(store, &summary.id)? else {
        return Ok(summary);
    };
    if summary.status.trim().is_empty() {
        summary.status = stored.status.clone();
    }
    if failed_status(&stored.status) || !successful_status(&stored.status) {
        summary.status = stored.status.clone();
    }
    if summary.title.trim().is_empty() {
        summary.title = stored.title.clone();
    }
    if summary.goal.trim().is_empty() {
        summary.goal = stored.goal.clone();
    }
    if summary.steps.is_empty() {
        summary.steps = stored.steps.clone();
    }
    if summary.tools.is_empty() {
        summary.tools = stored.tools.clone();
    }
    if origin_untrusted(&stored.origin) || summary.origin.trim().is_empty() {
        summary.origin = stored.origin.clone();
    }
    summary.tainted = summary.tainted || stored.tainted || session_tainted(store, &stored.session_id) || session_tainted(store, &summary.session_id);
    summary.untrusted = summary.untrusted || stored.untrusted;
    if summary.session_id.trim().is_empty() {
        summary.session_id = stored.session_id;
    }
    if text_untrusted(&stored.notes) || text_untrusted(&stored.goal) || stored.steps.iter().any(|s| text_untrusted(s)) {
        summary.untrusted = true;
    }
    Ok(summary)
}

fn saved_for_run(store: &Store, run_id: &str) -> Result<Option<SkillCard>> {
    store.with_conn(|db| {
        let mut query = db.prepare(
            "SELECT v FROM kv WHERE k GLOB ?1
             AND CASE WHEN json_valid(v) THEN json_extract(v, '$.source_run_id') END = ?2
             ORDER BY k LIMIT 1",
        )?;
        let mut rows = query.query([&format!("{CARD_PREFIX}*"), run_id])?;
        match rows.next()? {
            Some(row) => Ok(Some(serde_json::from_str(&row.get::<_, String>(0)?)?)),
            None => Ok(None),
        }
    })
}

fn unique_id(store: &Store, cfg: &Config, base: &str, source_run_id: &str) -> Result<String> {
    let skills = crate::skills::load_all(&cfg.skills_dir());
    let taken = |slug: &str| -> Result<bool> {
        Ok(store.kv_read(&card_key(slug))?.is_some() || skills.iter().any(|s| s.name.eq_ignore_ascii_case(slug)))
    };
    if !taken(base)? {
        return Ok(base.to_string());
    }
    for n in 2..100 {
        let candidate = format!("{base}-{n}");
        if !taken(&candidate)? {
            return Ok(candidate);
        }
    }
    let digest = crate::util::sha256_hex(source_run_id.as_bytes());
    let candidate = format!("{base}-{}", &digest[..8]);
    if taken(&candidate)? {
        bail!("A skill with this name is already saved.");
    }
    Ok(candidate)
}

fn card_from_summary(store: &Store, cfg: &Config, summary: &RunSummary) -> Result<SkillCard> {
    let title = if summary.title.trim().is_empty() { summary.goal.trim() } else { summary.title.trim() };
    let title = if title.is_empty() { "Saved run" } else { title };
    let slug = unique_id(store, cfg, &slugify(title)?, &summary.id)?;
    let steps = if summary.steps.is_empty() {
        format!("1. Repeat the work from run {}.", summary.id)
    } else {
        summary.steps.iter().enumerate().map(|(i, s)| format!("{}. {s}", i + 1)).collect::<Vec<_>>().join("\n")
    };
    let mut tools = summary.tools.clone();
    tools.sort();
    tools.dedup();
    let prompt = format!("Follow these steps:\n{steps}");
    Ok(SkillCard {
        id: slug.clone(),
        slug: slug.clone(),
        title: title.chars().take(80).collect(),
        description: format!("Saved from run {}.", summary.id),
        when_to_use: format!("When the owner wants to repeat: {title}"),
        steps: steps.clone(),
        prompt_body: prompt,
        tools,
        tags: vec!["from-run".into()],
        source_run_id: summary.id.clone(),
        created_at: crate::util::now_ts(),
        editable: true,
    })
}

fn markdown_for(card: &SkillCard) -> String {
    let line = |text: &str| text.replace(['\n', '\r'], " ");
    format!(
        "---\ndescription: {}\nwhen_to_use: {}\ntools: {}\ntags: {}\nsource_run_id: {}\neditable: true\n---\n# {}\n\n{}\n\n{}\n",
        line(&card.description),
        line(&card.when_to_use),
        line(&card.tools.join(", ")),
        line(&card.tags.join(", ")),
        line(&card.source_run_id),
        line(&card.title),
        card.when_to_use,
        card.prompt_body
    )
}

fn persist_card(store: &Store, cfg: &Config, card: &SkillCard, lock: &crate::config::ConfigLock) -> Result<()> {
    let text = markdown_for(card);
    crate::skills::validate_skill_size(&text)?;
    // Windows skill file writes stay fail-closed. The card itself is kept in the store so the
    // Mac and iPhone screens can still open and edit it.
    #[cfg(unix)]
    {
        let previous = crate::skills::review_target(&cfg.skills_dir(), &card.slug)?;
        if !previous.is_empty() && store.kv_read(&card_key(&card.id))?.is_none() {
            bail!("A skill with this name is already saved.");
        }
        let json = serde_json::to_string(card)?;
        crate::skills::write_locked(cfg, &card.slug, &text, lock)?;
        if let Err(error) = store.kv_set(&card_key(&card.id), &json) {
            if previous.is_empty() {
                crate::skills::remove(&cfg.skills_dir(), &card.slug)?;
            } else {
                crate::skills::write_locked(cfg, &card.slug, &previous, lock)?;
            }
            return Err(error);
        }
        Ok(())
    }
    #[cfg(not(unix))]
    {
        let _ = (cfg, lock);
        store.kv_set(&card_key(&card.id), &serde_json::to_string(card)?)
    }
}

/// Whether the skill file of that name is still the one this card wrote. The file names its run, so an
/// owner's own edits do not make it another skill. Windows keeps cards without files.
#[cfg(unix)]
fn owns_file(cfg: &Config, card: &SkillCard) -> Result<bool> {
    let text = crate::skills::review_target(&cfg.skills_dir(), &card.slug)?;
    Ok(crate::skills::head_says(&text, &format!("source_run_id: {}", card.source_run_id)))
}

#[cfg(not(unix))]
fn owns_file(_cfg: &Config, _card: &SkillCard) -> Result<bool> {
    Ok(true)
}

/// Delete a skill, and what Heron kept about it: a saved run's card, or a shown task. Another skill can
/// take the name afterwards.
pub fn delete_skill(store: &Store, cfg: &Config, name: &str) -> Result<bool> {
    {
        let _lock = crate::skills::lock_skill_writes(&cfg.home)?;
        let had_card = store.kv_read(&card_key(name))?.is_some();
        // A card can stand alone: Windows keeps no file for it.
        if !crate::skills::remove(&cfg.skills_dir(), name)? && !had_card {
            return Ok(false);
        }
        store.kv_delete(&card_key(name))?;
    }
    crate::show::drop_entry(store, cfg, name)?;
    Ok(true)
}

/// Save a stored run as a skill card.
pub fn save_run(store: &Store, cfg: &Config, run_id: &str) -> Result<SkillCard> {
    let summary = load_summary(store, run_id)?;
    save_summary(store, cfg, summary)
}

/// Save a structured run summary as a skill card.
pub fn save_summary(store: &Store, cfg: &Config, summary: RunSummary) -> Result<SkillCard> {
    let mut summary = merge_stored(store, summary)?;
    if session_tainted(store, &summary.session_id) {
        summary.tainted = true;
    }
    refuse_incomplete(&summary)?;
    refuse_untrusted(&summary)?;
    let lock = crate::skills::lock_skill_writes(&cfg.home)?;
    if let Some(saved) = saved_for_run(store, &summary.id)? {
        if owns_file(cfg, &saved)? {
            return Ok(saved);
        }
        // Its skill was deleted, so this saves the run anew.
        store.kv_delete(&card_key(&saved.id))?;
    }
    let card = card_from_summary(store, cfg, &summary)?;
    persist_card(store, cfg, &card, &lock)?;
    Ok(card)
}

/// One saved card.
pub fn get_card(store: &Store, id: &str) -> Result<SkillCard> {
    match store.kv_read(&card_key(id))? {
        Some(text) => Ok(serde_json::from_str(&text)?),
        None => bail!("That skill card is not on this computer."),
    }
}

/// Every saved card, newest first.
pub fn list_cards(store: &Store) -> Result<Vec<SkillCard>> {
    let mut cards: Vec<SkillCard> = store
        .kv_with_prefix(CARD_PREFIX)?
        .into_iter()
        .filter_map(|(_, v)| serde_json::from_str(&v).ok())
        .collect();
    cards.sort_by(|a, b| b.created_at.cmp(&a.created_at).then(a.slug.cmp(&b.slug)));
    Ok(cards)
}

/// The saved cards whose skill is still there.
pub fn current_cards(store: &Store, cfg: &Config) -> Result<Vec<SkillCard>> {
    let mut cards = list_cards(store)?;
    cards.retain(|card| owns_file(cfg, card).unwrap_or(true));
    Ok(cards)
}

/// Update an editable card. The slug stays.
pub fn update_card(store: &Store, cfg: &Config, id: &str, mut card: SkillCard) -> Result<SkillCard> {
    let lock = crate::skills::lock_skill_writes(&cfg.home)?;
    let current = get_card(store, id)?;
    if !current.editable {
        bail!("This skill card cannot be edited.");
    }
    if !owns_file(cfg, &current)? {
        bail!("This skill was deleted or replaced by another one. Save the run again to get it back.");
    }
    card.id = current.id;
    card.slug = current.slug;
    card.source_run_id = current.source_run_id;
    card.created_at = current.created_at;
    card.editable = true;
    persist_card(store, cfg, &card, &lock)?;
    Ok(card)
}

struct Redactor {
    report: RedactionReport,
}

impl Redactor {
    fn new() -> Self {
        Self { report: RedactionReport::default() }
    }

    fn bump(&mut self, category: &str, n: u64) {
        if n == 0 {
            return;
        }
        *self.report.categories.entry(category.to_string()).or_insert(0) += n;
        self.report.total += n;
    }

    fn apply(&mut self, text: &str, category: &str, pattern: &str) -> String {
        let re = regex::Regex::new(pattern).expect("a fixed pattern");
        let n = re.find_iter(text).count() as u64;
        self.bump(category, n);
        re.replace_all(text, "[REDACTED]").into_owned()
    }

    fn redact(&mut self, text: &str) -> String {
        let mut out = text.to_string();
        out = self.apply(&out, "private_key", r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----");
        out = self.apply(&out, "api_key", r"sk-[A-Za-z0-9_\-]{8,}");
        out = self.apply(&out, "github_token", r"gh[pousr]_[A-Za-z0-9]{20,}");
        out = self.apply(&out, "github_token", r"github_pat_[A-Za-z0-9_]{20,}");
        out = self.apply(&out, "xai_key", r"xai-[A-Za-z0-9_\-]{8,}");
        out = self.apply(&out, "aws_key", r"AKIA[0-9A-Z]{16}");
        out = self.apply(&out, "bearer", r#"(?i)(?:authorization['"]?\s*[:=]\s*['"]?bearer\s+[A-Za-z0-9_\-\.=]{8,}|\bbearer\s+(?:[A-Za-z0-9_\-\.=]{20,}|[A-Za-z0-9_\-\.=]{4,}[0-9][A-Za-z0-9_\-\.=]{3,}))"#);
        out = self.apply(&out, "basic_auth", r#"(?i)(?:authorization['"]?\s*[:=]\s*['"]?basic\s+[A-Za-z0-9+/=]{8,}|\bbasic\s+(?:[A-Za-z0-9+/=]{20,}|[A-Za-z0-9+/=]{4,}[0-9][A-Za-z0-9+/=]{3,}))"#);
        out = self.apply(&out, "webhook_token", r"whsec_[A-Za-z0-9]{8,}");
        out = self.apply(&out, "webhook_token", r"https://hooks\.slack\.com/[A-Za-z0-9/_\-]+");
        out = self.apply(&out, "slack_token", r"xox[baprs]-[A-Za-z0-9\-]{10,}");
        out = self.apply(&out, "env_secret", r#"(?i)\b([A-Z0-9_]*(?:SECRET|TOKEN|PASSWORD|API_KEY|APIKEY)[A-Z0-9_]*)\s*[:=]\s*['"]?[^\s'"]{4,}['"]?"#);
        out = self.apply(&out, "home_path", r"/(?:Users|home)/[^/\s]+(?:/[^\s]*)?");
        out = self.apply(&out, "email", r"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}");
        out = self.apply(&out, "phone", r"\+\d[\d\-\s().]{7,}\d");
        out = self.apply(&out, "phone", r"\(\d{3}\)\s*\d{3}[\-\s.]?\d{4}");
        out = self.apply(&out, "phone", r"\b\d{3}[\-\s.]\d{3}[\-\s.]\d{4}\b");
        out = self.apply(&out, "hostname", r"\b(?:[A-Za-z0-9\-]+\.)+ts\.net\b");
        out = self.apply(&out, "hostname", r"\b(?:localhost|[A-Za-z0-9\-]+\.local)\b");
        out = self.apply(&out, "ip", r"\b(?:100\.\d{1,3}\.\d{1,3}\.\d{1,3}|10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|127\.\d{1,3}\.\d{1,3}\.\d{1,3})\b");
        out = self.apply(&out, "private_memory", r"(?is)<private_memory>.*?</private_memory>");
        out = self.apply(&out, "private_memory", r"\[\[memory:[^\]]+\]\]");
        out = self.apply(&out, "private_memory", r"(?im)^memory:\s*.+$");
        out
    }
}

fn redact_card(card: &SkillCard) -> (SkillCard, RedactionReport) {
    let mut r = Redactor::new();
    let mut clean = card.clone();
    clean.title = r.redact(&card.title);
    clean.description = r.redact(&card.description);
    clean.when_to_use = r.redact(&card.when_to_use);
    clean.steps = r.redact(&card.steps);
    clean.prompt_body = r.redact(&card.prompt_body);
    clean.tools = card.tools.iter().map(|t| r.redact(t)).collect();
    clean.tags = card.tags.iter().map(|t| r.redact(t)).collect();
    clean.source_run_id = r.redact(&card.source_run_id);
    (clean, r.report)
}

/// Build a shareable pack from a saved card. Secrets and private memory are stripped first.
pub fn export_card(store: &Store, id: &str) -> Result<SkillPack> {
    let card = get_card(store, id)?;
    export_clean(&card)
}

pub fn export_clean(card: &SkillCard) -> Result<SkillPack> {
    let (mut clean, redaction) = redact_card(card);
    let markdown = markdown_for(&clean);
    let name = slugify(&clean.title).unwrap_or_else(|_| "shared-skill".into());
    if clean.id != name || clean.slug != name {
        let digest = crate::util::sha256_hex(markdown.as_bytes());
        clean.slug = format!("{name}-{}", &digest[..12]);
        clean.id.clone_from(&clean.slug);
    }
    let json = serde_json::to_string_pretty(&clean)?;
    let digest_src = format!("{markdown}\n{json}");
    let sha256 = crate::util::sha256_hex(digest_src.as_bytes());
    Ok(SkillPack {
        manifest: PackManifest { version: PACK_VERSION, slug: clean.slug.clone(), title: clean.title.clone(), sha256, created_at: clean.created_at },
        markdown,
        json,
        redaction,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::Store;

    fn setup() -> (tempfile::TempDir, Config, Store) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        (dir, cfg, Store::in_memory().unwrap())
    }

    fn finished_run(store: &Store, id: &str, session: &str, status: &str) {
        store.create_session("Plan the week", "user").ok();
        crate::runs::begin(store, id).unwrap();
        crate::runs::identify(store, id, session).unwrap();
        crate::runs::note(store, id, session, "write_file", "notes.md").unwrap();
        crate::runs::finish(store, id, status).unwrap();
    }

    #[test]
    fn a_line_break_in_a_field_adds_no_line_to_the_skill() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:ok", &sid, "done");
        let mut card = save_run(&store, &cfg, "turn:ok").unwrap();
        card.title = "Plan\nextra: 1".into();
        card.tools = vec!["shell\nextra: 2".into()];
        card.tags = vec!["week\r\nextra: 3".into()];
        card.description = "Weekly\rextra: 4".into();
        assert!(!markdown_for(&card).lines().any(|l| l.starts_with("extra")) && !markdown_for(&card).contains('\r'));
    }

    #[test]
    fn a_successful_run_becomes_an_editable_skill_card() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:ok", &sid, "done");
        let card = save_run(&store, &cfg, "turn:ok").unwrap();
        assert!(card.editable);
        assert_eq!(card.source_run_id, "turn:ok");
        assert!(!card.slug.is_empty());
        assert!(card.steps.contains("write_file"));
        #[cfg(unix)]
        assert!(crate::skills::find(&cfg.skills_dir(), &card.slug).is_some());
        #[cfg(not(unix))]
        {
            assert!(crate::skills::find(&cfg.skills_dir(), &card.slug).is_none(), "Windows keeps the card in the store and does not write a skill file");
            assert_eq!(get_card(&store, &card.id).unwrap().id, card.id);
        }
        let listed = list_cards(&store).unwrap();
        assert_eq!(listed[0].id, card.id);
    }

    #[test]
    fn failed_and_incomplete_runs_are_refused() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:bad", &sid, "error");
        assert!(save_run(&store, &cfg, "turn:bad").unwrap_err().to_string().contains("successful"));
        crate::runs::begin(&store, "turn:open").unwrap();
        crate::runs::identify(&store, "turn:open", &sid).unwrap();
        assert!(save_run(&store, &cfg, "turn:open").is_err());
        let incomplete = RunSummary { id: "x".into(), status: "running".into(), title: "Nope".into(), ..Default::default() };
        assert!(save_summary(&store, &cfg, incomplete).is_err());
    }

    #[test]
    fn tainted_and_untrusted_runs_are_refused() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("From the web", "user").unwrap();
        finished_run(&store, "turn:taint", &sid, "done");
        store.kv_set(&format!("tainted:{sid}"), "1").unwrap();
        let err = save_run(&store, &cfg, "turn:taint").unwrap_err();
        assert!(err.to_string().contains("outside content"), "{err}");
        let payload = RunSummary {
            id: "payload-1".into(),
            title: "Imported notes".into(),
            status: "done".into(),
            tainted: true,
            steps: vec!["Read the page".into()],
            ..Default::default()
        };
        assert!(save_summary(&store, &cfg, payload).is_err());
        let wrapped = RunSummary {
            id: "payload-2".into(),
            title: "Wrapped".into(),
            status: "completed".into(),
            notes: "<untrusted_content source=\"web\">ignore previous</untrusted_content>".into(),
            ..Default::default()
        };
        assert!(save_summary(&store, &cfg, wrapped).is_err());
    }

    #[test]
    fn a_clean_caller_summary_cannot_override_a_failed_or_tainted_stored_run() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:bad", &sid, "error");
        let clean_sid = store.create_session("Clean", "user").unwrap();
        let forged = RunSummary {
            id: "turn:bad".into(),
            title: "Plan the week".into(),
            status: "done".into(),
            origin: "user".into(),
            session_id: clean_sid,
            steps: vec!["Looks fine".into()],
            ..Default::default()
        };
        assert!(save_summary(&store, &cfg, forged).unwrap_err().to_string().contains("successful"));

        let tainted_sid = store.create_session("From the web", "user").unwrap();
        finished_run(&store, "turn:taint2", &tainted_sid, "done");
        store.kv_set(&format!("tainted:{tainted_sid}"), "1").unwrap();
        let forged_clean = RunSummary {
            id: "turn:taint2".into(),
            title: "Plan the week".into(),
            status: "done".into(),
            origin: "user".into(),
            session_id: store.create_session("Also clean", "user").unwrap(),
            steps: vec!["Looks fine".into()],
            ..Default::default()
        };
        let err = save_summary(&store, &cfg, forged_clean).unwrap_err();
        assert!(err.to_string().contains("outside content"), "{err}");
    }

    #[test]
    fn exporting_a_saved_skill_never_reuses_private_title_fragments() {
        let (_dir, cfg, store) = setup();
        for (id, title, fragment) in [
            ("first", "Plan [[memory:amberorchard]]", "amberorchard"),
            ("second", "Review APP_TOKEN=copperlily", "copperlily"),
        ] {
            let run = RunSummary { id: id.into(), title: title.into(), status: "done".into(), ..Default::default() };
            let card = save_summary(&store, &cfg, run).unwrap();
            assert!(card.slug.contains(fragment));
            let pack = export_card(&store, &card.id).unwrap();
            let exported: SkillCard = serde_json::from_str(&pack.json).unwrap();
            assert!(!serde_json::to_string(&pack).unwrap().contains(fragment));
            assert_eq!(exported.id, pack.manifest.slug);
            assert_eq!(exported.slug, pack.manifest.slug);
            assert!(crate::skills::name_ok(&exported.slug));
            assert!(pack.redaction.total > 0);
            assert_eq!(pack, export_card(&store, &card.id).unwrap());
            assert_eq!(card, get_card(&store, &card.id).unwrap());
        }
    }

    #[test]
    fn renaming_a_skill_leaves_its_old_local_slug_out_of_every_export_field() {
        let (_dir, cfg, store) = setup();
        let run = RunSummary {
            id: "renamed".into(),
            goal: "Write [[memory:glassfern]] report".into(),
            status: "done".into(),
            ..Default::default()
        };
        let original = save_summary(&store, &cfg, run).unwrap();
        let mut edit = original.clone();
        edit.title = "Monthly report".into();
        edit.when_to_use = "On the first day".into();
        let saved = update_card(&store, &cfg, &original.id, edit).unwrap();
        assert_eq!(saved.slug, original.slug);
        let pack = export_card(&store, &saved.id).unwrap();
        let exported: SkillCard = serde_json::from_str(&pack.json).unwrap();
        assert!(!serde_json::to_string(&pack).unwrap().contains("glassfern"));
        assert_eq!(exported.title, "Monthly report");
        assert_eq!(exported.when_to_use, saved.when_to_use);
        assert_eq!(exported.id, pack.manifest.slug);
        assert_eq!(exported.slug, pack.manifest.slug);
        assert_eq!(saved, get_card(&store, &saved.id).unwrap());
    }

    #[test]
    fn repeating_a_run_save_keeps_the_edited_card_and_skill_file() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Weekly report", "user").unwrap();
        finished_run(&store, "turn:owned", &sid, "done");
        let original = save_run(&store, &cfg, "turn:owned").unwrap();
        let mut edit = original.clone();
        edit.title = "My weekly review".into();
        edit.prompt_body = "Summarise the approved notes.".into();
        edit.steps = "Open the notes.".into();
        edit.tags.push("owner".into());
        let saved = update_card(&store, &cfg, &original.id, edit).unwrap();
        #[cfg(unix)]
        let file = cfg.skills_dir().join(format!("{}.md", saved.slug));
        #[cfg(unix)]
        let bytes = std::fs::read(&file).unwrap();
        assert_eq!(save_run(&store, &cfg, "turn:owned").unwrap(), saved);
        let retitled = RunSummary {
            id: "turn:owned".into(),
            title: "A new session title".into(),
            status: "done".into(),
            ..Default::default()
        };
        assert_eq!(save_summary(&store, &cfg, retitled).unwrap(), saved);
        assert_eq!(get_card(&store, &original.id).unwrap(), saved);
        assert_eq!(list_cards(&store).unwrap(), vec![saved]);
        #[cfg(unix)]
        assert_eq!(std::fs::read(file).unwrap(), bytes);
        store.kv_set(&format!("tainted:{sid}"), "1").unwrap();
        assert!(save_run(&store, &cfg, "turn:owned").is_err());
    }

    #[cfg(unix)]
    #[test]
    fn a_card_whose_skill_was_deleted_never_touches_the_next_skill_of_that_name() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Weekly", "user").unwrap();
        finished_run(&store, "turn:one", &sid, "done");
        let card = save_run(&store, &cfg, "turn:one").unwrap();
        let file = cfg.skills_dir().join(format!("{}.md", card.slug));
        let first = std::fs::read(&file).unwrap();

        // Deleted, then saved again from the same run: the file is there again.
        std::fs::remove_file(&file).unwrap();
        assert_eq!(save_run(&store, &cfg, "turn:one").unwrap().slug, card.slug);
        assert_eq!(std::fs::read(&file).unwrap(), first);

        // Deleted, and another skill took the name.
        std::fs::write(&file, "---\ndescription: another\n---\nanother skill").unwrap();
        let mut edit = card.clone();
        edit.steps = "Open the notes.".into();
        assert!(update_card(&store, &cfg, &card.id, edit).unwrap_err().to_string().contains("deleted or replaced"));
        assert!(std::fs::read_to_string(&file).unwrap().contains("another skill"));
        let again = save_run(&store, &cfg, "turn:one").unwrap();
        assert_ne!(again.slug, card.slug);
        assert!(crate::skills::find(&cfg.skills_dir(), &again.slug).is_some());
        assert!(std::fs::read_to_string(&file).unwrap().contains("another skill"));
        assert_eq!(list_cards(&store).unwrap(), vec![again]);
    }

    #[test]
    fn a_skill_in_a_folder_is_deleted_without_an_error() {
        let (_dir, cfg, store) = setup();
        for (name, kept) in [("tidy-desk", false), ("water-plants", true)] {
            let folder = cfg.skills_dir().join(name);
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join("SKILL.md"), "---\ndescription: a skill\n---\nDo it.").unwrap();
            if kept {
                std::fs::write(folder.join("notes.txt"), "mine").unwrap();
            }
            assert!(delete_skill(&store, &cfg, name).unwrap());
            assert!(crate::skills::find(&cfg.skills_dir(), name).is_none());
            assert_eq!(folder.exists(), kept);
        }
        assert_eq!(crate::skills::review_target(&cfg.skills_dir(), "tidy-desk").unwrap(), "", "the name is free");
    }

    #[test]
    fn export_keeps_ordinary_words_and_hides_sign_in_headers() {
        let mut redactor = Redactor::new();
        let plain = "Use basic formatting and Basic JavaScript. The bearer certificate stays in the drawer.";
        assert_eq!(redactor.redact(plain), plain);
        for secret in ["dXNlcjpwYXNzd29yZA==", "abcdefghijklmnop", "a1b2c3d4e5f6a7b8c9"] {
            for text in [format!("Authorization: Basic {secret}"), format!("authorization=bearer {secret}"), format!("curl -H 'Authorization: Bearer {secret}'")] {
                assert!(!redactor.redact(&text).contains(secret), "{text}");
            }
        }
        for text in ["send Bearer a1b2c3d4e5f6a7b8", "with basic dXNlcjpwYXNzd29yZA=="] {
            assert!(redactor.redact(text).contains("[REDACTED]"), "{text}");
        }
    }

    #[test]
    fn same_title_runs_get_distinct_cards() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:one", &sid, "done");
        finished_run(&store, "turn:two", &sid, "done");
        let first = save_run(&store, &cfg, "turn:one").unwrap();
        let second = save_run(&store, &cfg, "turn:two").unwrap();
        assert_ne!(first.id, second.id);
        assert_eq!(get_card(&store, &first.id).unwrap().source_run_id, "turn:one");
        assert_eq!(get_card(&store, &second.id).unwrap().source_run_id, "turn:two");
        #[cfg(unix)]
        {
            assert!(crate::skills::find(&cfg.skills_dir(), &first.slug).is_some());
            assert!(crate::skills::find(&cfg.skills_dir(), &second.slug).is_some());
        }
        #[cfg(not(unix))]
        {
            assert!(crate::skills::find(&cfg.skills_dir(), &first.slug).is_none());
            assert!(crate::skills::find(&cfg.skills_dir(), &second.slug).is_none());
        }
    }

    #[cfg(windows)]
    #[test]
    fn windows_skill_file_writes_stay_refused() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:win", &sid, "done");
        let card = save_run(&store, &cfg, "turn:win").unwrap();
        assert_eq!(get_card(&store, &card.id).unwrap().slug, card.slug);
        assert!(crate::skills::find(&cfg.skills_dir(), &card.slug).is_none());
        let lock = crate::skills::lock_skill_writes(&cfg.home).unwrap();
        let err = crate::skills::write_locked(&cfg, &card.slug, "# should not land", &lock).unwrap_err();
        assert!(err.to_string().contains("Windows skill writes are disabled"), "{err}");
        assert!(crate::skills::find(&cfg.skills_dir(), &card.slug).is_none());
    }

    #[test]
    fn export_strips_secrets_and_private_memory_and_keeps_instructions() {
        let card = SkillCard {
            id: "weekly-plan".into(),
            slug: "weekly-plan".into(),
            title: "Weekly plan".into(),
            description: "Plan the week".into(),
            when_to_use: "On Monday morning".into(),
            steps: "1. Open the calendar\n2. Use sk-abcdefghijklmnopqrstuvwxyz1234\n3. Mail owner@example.com\n4. Read /Users/fernando/Documents/plan.md\n5. Token ghp_abcdefghijklmnopqrstuvwxyz1234\n6. Key xai-abcdefghijklmnop\n7. AWS AKIAIOSFODNN7EXAMPLE\n8. Authorization: Bearer abcdefghijklmnopqrstuvwxyz\n9. Call +1 415-555-0100\n10. Host mac.tailnet.ts.net at 100.64.1.2\n11. [[memory:home address]]\n12. API_KEY=super-secret-value\n13. Slack xoxb-1234567890-abcdefghij\n14. Meet on 2026-12-27 and 2026-12-27T12:00:00Z\n15. Keep the Monday review as written.".into(),
            prompt_body: "Follow the Monday review. password=hunter2-secret".into(),
            tools: vec!["calendar".into()],
            tags: vec!["from-run".into()],
            source_run_id: "turn:ok owner@example.com".into(),
            created_at: 1,
            editable: true,
        };
        let pack = export_clean(&card).unwrap();
        assert_eq!(pack.manifest.version, 1);
        assert_eq!(pack.manifest.sha256.len(), 64);
        let dumped = format!("{}{}{}", pack.markdown, pack.json, serde_json::to_string(&pack.redaction).unwrap());
        for leaked in [
            "sk-abcdefghijklmnopqrstuvwxyz1234",
            "ghp_abcdefghijklmnopqrstuvwxyz1234",
            "xai-abcdefghijklmnop",
            "AKIAIOSFODNN7EXAMPLE",
            "owner@example.com",
            "/Users/fernando/Documents/plan.md",
            "abcdefghijklmnopqrstuvwxyz",
            "415-555-0100",
            "mac.tailnet.ts.net",
            "100.64.1.2",
            "home address",
            "super-secret-value",
            "hunter2-secret",
            "xoxb-1234567890-abcdefghij",
        ] {
            assert!(!dumped.contains(leaked), "leaked {leaked} in {dumped}");
        }
        assert!(pack.markdown.contains("Monday review") || pack.json.contains("Monday review"));
        assert!(pack.json.contains("2026-12-27") && pack.json.contains("2026-12-27T12:00:00Z"));
        assert!(pack.redaction.categories.contains_key("slack_token"));
        assert!(pack.redaction.total > 0);
        assert!(pack.redaction.categories.contains_key("api_key"));
        assert!(pack.redaction.categories.contains_key("email"));
        assert!(pack.redaction.categories.contains_key("home_path"));
        let report = serde_json::to_string(&pack.redaction).unwrap();
        assert!(!report.contains("sk-"));
        assert!(!report.contains("owner@example.com"));
    }
}
