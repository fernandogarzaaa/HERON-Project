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

fn load_summary(store: &Store, run_id: &str) -> Result<RunSummary> {
    if let Some(rec) = load_conversation_run(store, run_id)? {
        let mut summary = summary_from_record(&rec);
        summary.tainted = session_tainted(store, &rec.session_id);
        return Ok(summary);
    }
    match load_organism_run(store, run_id)? {
        Some(run) => {
            let mut summary = summary_from_organism(&run);
            summary.tainted = summary.tainted || session_tainted(store, &run.session_id);
            Ok(summary)
        }
        None => bail!("That run is not on this computer."),
    }
}

fn card_from_summary(summary: &RunSummary) -> Result<SkillCard> {
    let title = if summary.title.trim().is_empty() { summary.goal.trim() } else { summary.title.trim() };
    let title = if title.is_empty() { "Saved run" } else { title };
    let slug = slugify(title)?;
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
    format!(
        "---\ndescription: {}\nwhen_to_use: {}\ntools: {}\ntags: {}\nsource_run_id: {}\neditable: true\n---\n# {}\n\n{}\n\n{}\n",
        card.description.replace('\n', " "),
        card.when_to_use.replace('\n', " "),
        card.tools.join(", "),
        card.tags.join(", "),
        card.source_run_id,
        card.title,
        card.when_to_use,
        card.prompt_body
    )
}

fn persist_card(store: &Store, cfg: &Config, card: &SkillCard) -> Result<()> {
    crate::skills::validate_skill_size(&markdown_for(card))?;
    crate::skills::write_or_replace(cfg, &card.slug, &markdown_for(card))?;
    store.kv_set(&card_key(&card.id), &serde_json::to_string(card)?)
}

/// Save a stored run as a skill card.
pub fn save_run(store: &Store, cfg: &Config, run_id: &str) -> Result<SkillCard> {
    let summary = load_summary(store, run_id)?;
    save_summary(store, cfg, summary)
}

/// Save a structured run summary as a skill card.
pub fn save_summary(store: &Store, cfg: &Config, mut summary: RunSummary) -> Result<SkillCard> {
    if summary.session_id.is_empty() {
        if let Ok(loaded) = load_summary(store, &summary.id) {
            if summary.status.is_empty() {
                summary.status = loaded.status;
            }
            if summary.title.is_empty() {
                summary.title = loaded.title;
            }
            summary.session_id = loaded.session_id;
            summary.origin = if summary.origin.is_empty() { loaded.origin } else { summary.origin };
            summary.tainted = summary.tainted || loaded.tainted;
            if summary.steps.is_empty() {
                summary.steps = loaded.steps;
            }
            if summary.tools.is_empty() {
                summary.tools = loaded.tools;
            }
        }
    }
    if session_tainted(store, &summary.session_id) {
        summary.tainted = true;
    }
    refuse_incomplete(&summary)?;
    refuse_untrusted(&summary)?;
    let card = card_from_summary(&summary)?;
    persist_card(store, cfg, &card)?;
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

/// Update an editable card. The slug stays.
pub fn update_card(store: &Store, cfg: &Config, id: &str, mut card: SkillCard) -> Result<SkillCard> {
    let current = get_card(store, id)?;
    if !current.editable {
        bail!("This skill card cannot be edited.");
    }
    card.id = current.id;
    card.slug = current.slug;
    card.source_run_id = current.source_run_id;
    card.created_at = current.created_at;
    card.editable = true;
    persist_card(store, cfg, &card)?;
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
        out = self.apply(&out, "bearer", r"(?i)bearer\s+[A-Za-z0-9_\-\.=]{8,}");
        out = self.apply(&out, "basic_auth", r"(?i)basic\s+[A-Za-z0-9+/=]{8,}");
        out = self.apply(&out, "webhook_token", r"whsec_[A-Za-z0-9]{8,}");
        out = self.apply(&out, "webhook_token", r"https://hooks\.slack\.com/[A-Za-z0-9/_\-]+");
        out = self.apply(&out, "env_secret", r#"(?i)\b([A-Z0-9_]*(?:SECRET|TOKEN|PASSWORD|API_KEY|APIKEY)[A-Z0-9_]*)\s*[:=]\s*['"]?[^\s'"]{4,}['"]?"#);
        out = self.apply(&out, "home_path", r"/(?:Users|home)/[^/\s]+(?:/[^\s]*)?");
        out = self.apply(&out, "email", r"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}");
        out = self.apply(&out, "phone", r"\+?\d[\d\-\s().]{8,}\d");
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
    (clean, r.report)
}

/// Build a shareable pack from a saved card. Secrets and private memory are stripped first.
pub fn export_card(store: &Store, id: &str) -> Result<SkillPack> {
    let card = get_card(store, id)?;
    export_clean(&card)
}

pub fn export_clean(card: &SkillCard) -> Result<SkillPack> {
    let (clean, redaction) = redact_card(card);
    let markdown = markdown_for(&clean);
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
    fn a_successful_run_becomes_an_editable_skill_card() {
        let (_dir, cfg, store) = setup();
        let sid = store.create_session("Plan the week", "user").unwrap();
        finished_run(&store, "turn:ok", &sid, "done");
        let card = save_run(&store, &cfg, "turn:ok").unwrap();
        assert!(card.editable);
        assert_eq!(card.source_run_id, "turn:ok");
        assert!(!card.slug.is_empty());
        assert!(card.steps.contains("write_file"));
        assert!(crate::skills::find(&cfg.skills_dir(), &card.slug).is_some());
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
    fn export_strips_secrets_and_private_memory_and_keeps_instructions() {
        let card = SkillCard {
            id: "weekly-plan".into(),
            slug: "weekly-plan".into(),
            title: "Weekly plan".into(),
            description: "Plan the week".into(),
            when_to_use: "On Monday morning".into(),
            steps: "1. Open the calendar\n2. Use sk-abcdefghijklmnopqrstuvwxyz1234\n3. Mail owner@example.com\n4. Read /Users/fernando/Documents/plan.md\n5. Token ghp_abcdefghijklmnopqrstuvwxyz1234\n6. Key xai-abcdefghijklmnop\n7. AWS AKIAIOSFODNN7EXAMPLE\n8. Authorization: Bearer abcdefghijklmnopqrstuvwxyz\n9. Call +1 415-555-0100\n10. Host mac.tailnet.ts.net at 100.64.1.2\n11. [[memory:home address]]\n12. API_KEY=super-secret-value\n13. Keep the Monday review as written.".into(),
            prompt_body: "Follow the Monday review. password=hunter2-secret".into(),
            tools: vec!["calendar".into()],
            tags: vec!["from-run".into()],
            source_run_id: "turn:ok".into(),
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
        ] {
            assert!(!dumped.contains(leaked), "leaked {leaked} in {dumped}");
        }
        assert!(pack.markdown.contains("Monday review") || pack.json.contains("Monday review"));
        assert!(pack.redaction.total > 0);
        assert!(pack.redaction.categories.contains_key("api_key"));
        assert!(pack.redaction.categories.contains_key("email"));
        assert!(pack.redaction.categories.contains_key("home_path"));
        let report = serde_json::to_string(&pack.redaction).unwrap();
        assert!(!report.contains("sk-"));
        assert!(!report.contains("owner@example.com"));
    }
}
