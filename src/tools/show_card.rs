//! `show_card`: something to look at while the agent talks on a call held on a phone.
//!
//! A card is plain text the agent chose, so the phone draws it as that and nothing more: it has no
//! button but the one that opens its link, and it can't ask or approve anything. What the core knows
//! better it fills in itself: a file's name, size and date come from the disk, and the site a link
//! leads to comes from the address. The result of the call is the card, so it stays in the
//! conversation after the call is over.

use super::{arg_str, fs, opt_str, schema, Tool, ToolCtx};
use crate::permissions::{resolve_path, Effect};
use crate::util::preview;
use anyhow::{bail, Context, Result};
use async_trait::async_trait;
use serde_json::{json, Value};
use std::path::PathBuf;

pub const TOOL: &str = "show_card";

const MAX_TITLE: usize = 80;
const MAX_NOTE: usize = 160;
const MAX_FACT: usize = 80;
const MAX_FACTS: usize = 4;
const MAX_URL: usize = 2_000;
const NO_LINK: &str = "The card has no link. A card only links to an address that was already in this conversation, letter for letter.";

pub struct ShowCard;

/// One line without hidden characters, cut to what fits a card.
fn line(text: &str, max: usize) -> String {
    let plain: String = crate::hidden_text::strip(text).0.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    preview(&plain.split_whitespace().collect::<Vec<_>>().join(" "), max)
}

/// The address and its site, when the card may link to it. One the agent made up could carry the
/// owner's data to whoever runs the site, so it has to have been in the conversation before.
fn link(raw: &str, ctx: &ToolCtx) -> Option<(String, String)> {
    let url = url::Url::parse(raw.trim()).ok()?;
    let site = url.host_str()?.trim_start_matches("www.").to_string();
    let plain = matches!(url.scheme(), "http" | "https") && url.username().is_empty() && url.password().is_none();
    (plain && url.as_str().len() <= MAX_URL && ctx.seen_urls.contains(raw)).then(|| (url.to_string(), site))
}

/// What the disk says about a file.
fn file(raw: &str, ctx: &ToolCtx) -> Result<Value> {
    let path = resolve_path(&ctx.workspace, raw);
    let meta = std::fs::metadata(&path).with_context(|| format!("no file at {raw}"))?;
    if !meta.is_file() {
        bail!("{raw} is not a file");
    }
    let named = |p: Option<&std::ffi::OsStr>| line(&p.unwrap_or_default().to_string_lossy(), MAX_TITLE);
    let modified = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_secs());
    Ok(json!({"name": named(path.file_name()), "folder": named(path.parent().and_then(|p| p.file_name())), "bytes": meta.len(), "modified": modified}))
}

fn card(args: &Value, ctx: &ToolCtx) -> Result<Value> {
    let mut card = json!({"title": line(arg_str(args, "title")?, MAX_TITLE)});
    if card["title"] == "" {
        bail!("a card needs a title");
    }
    if let Some(note) = opt_str(args, "note").map(|n| line(n, MAX_NOTE)).filter(|n| !n.is_empty()) {
        card["note"] = json!(note);
    }
    let facts: Vec<String> = args.get("facts").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).map(|f| line(f, MAX_FACT)).filter(|f| !f.is_empty()).take(MAX_FACTS).collect();
    if !facts.is_empty() {
        card["facts"] = json!(facts);
    }
    if let Some((url, site)) = opt_str(args, "url").and_then(|u| link(u, ctx)) {
        card["url"] = json!(url);
        card["site"] = json!(site);
    }
    if let Some(path) = opt_str(args, "path") {
        card["file"] = file(path, ctx)?;
    }
    Ok(card)
}

#[async_trait]
impl Tool for ShowCard {
    fn name(&self) -> &str {
        TOOL
    }
    fn description(&self) -> &str {
        "Show a small card on the phone during a call, about the one thing you are speaking of: a place, a product, a page, a file, an event. It stays in the chat afterwards. Give `url` exactly as it stood in a result, or `path` for a file on this computer."
    }
    fn parameters(&self) -> Value {
        schema(
            json!({
                "title": {"type": "string", "description": "What it is, such as the hotel's name"},
                "note": {"type": "string", "description": "One short line about it"},
                "facts": {"type": "array", "items": {"type": "string"}, "maxItems": MAX_FACTS, "description": "Up to four short facts, such as \"€140 a night\""},
                "url": {"type": "string"},
                "path": {"type": "string", "description": "Path (relative to the workspace, absolute, or ~/...)"}
            }),
            &["title"],
        )
    }
    fn summary(&self, args: &Value) -> String {
        opt_str(args, "path").or_else(|| opt_str(args, "title")).unwrap_or("a card").to_string()
    }
    /// A file's name and date are read as the file itself would be, under the same rules.
    fn risk(&self, args: &Value, ctx: &ToolCtx) -> Effect {
        if opt_str(args, "path").is_some() { fs::read_risk(args, ctx) } else { Effect::LocalRead }
    }
    fn read_target(&self, args: &Value, ctx: &ToolCtx) -> Option<PathBuf> {
        opt_str(args, "path").map(|p| resolve_path(&ctx.workspace, p))
    }
    async fn call(&self, args: &Value, ctx: &ToolCtx) -> Result<String> {
        let card = card(args, ctx)?;
        if let Some(run) = crate::agent::current_run() {
            run.tell(crate::agent::Event::Card(card.clone()));
        }
        let mut done = json!({"card": card});
        if opt_str(args, "url").is_some() && done["card"].get("url").is_none() {
            done["left_out"] = json!(NO_LINK);
        }
        Ok(done.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ctx(dir: &std::path::Path) -> ToolCtx {
        let store = crate::store::Store::in_memory().unwrap();
        ToolCtx { workspace: dunce::canonicalize(dir).unwrap(), memory: crate::memory::Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Default::default(), tainted: Default::default(), seen_urls: Default::default(), from_phone: true, own_grants: None }
    }

    #[test]
    fn a_card_links_only_to_an_address_from_the_conversation() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = ctx(dir.path());
        ctx.seen_urls.note("1. Hotel Avenida https://www.avenida.example/rooms and https://me:pw@avenida.example/ and ftp://avenida.example/a");
        let made = card(&json!({"title": "Hotel Avenida", "url": "https://www.avenida.example/rooms"}), &ctx).unwrap();
        assert_eq!((made["url"].as_str(), made["site"].as_str()), (Some("https://www.avenida.example/rooms"), Some("avenida.example")));
        for bad in ["https://www.avenida.example/rooms?guest=inan", "https://me:pw@avenida.example/", "ftp://avenida.example/a", "javascript:alert(1)", "heron://pair?code=1", "avenida"] {
            let made = card(&json!({"title": "Hotel Avenida", "url": bad}), &ctx).unwrap();
            assert!(made.get("url").is_none() && made.get("site").is_none(), "{bad}: {made}");
        }
    }

    #[test]
    fn a_card_is_a_few_plain_lines() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = ctx(dir.path());
        let made = card(&json!({"title": "Hotel\n\u{202E}Avenida\u{1b}[2K", "note": "n".repeat(900), "facts": ["a", " ", 7, "b", "c", "d", "e"]}), &ctx).unwrap();
        assert_eq!(made["title"], "Hotel Avenida [2K");
        assert!(made["note"].as_str().unwrap().chars().count() <= MAX_NOTE + 1);
        assert_eq!(made["facts"], json!(["a", "b", "c", "d"]));
        assert!(card(&json!({"title": " \n"}), &ctx).is_err());
    }

    #[test]
    fn a_file_is_described_by_the_disk_and_read_under_the_rules_for_files() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = ctx(dir.path());
        std::fs::create_dir(dir.path().join("trip")).unwrap();
        std::fs::write(dir.path().join("trip/plan.md"), "Day 1").unwrap();
        let made = card(&json!({"title": "The plan", "path": "trip/plan.md"}), &ctx).unwrap();
        assert_eq!((made["file"]["name"].as_str(), made["file"]["folder"].as_str(), made["file"]["bytes"].as_u64()), (Some("plan.md"), Some("trip"), Some(5)));
        assert!(made["file"]["modified"].as_u64().unwrap() > 1_700_000_000);
        assert!(card(&json!({"title": "x", "path": "trip"}), &ctx).is_err());
        assert!(card(&json!({"title": "x", "path": "gone.md"}), &ctx).is_err());
        assert_eq!(ShowCard.risk(&json!({"title": "x", "path": "trip/plan.md"}), &ctx), Effect::LocalRead);
        assert_eq!(ShowCard.risk(&json!({"title": "x", "path": "~/.ssh/id_rsa"}), &ctx), Effect::SensitiveRead);
        assert!(ShowCard.read_target(&json!({"title": "x", "path": "trip/plan.md"}), &ctx).unwrap().ends_with("trip/plan.md"));
        assert_eq!(ShowCard.read_target(&json!({"title": "x"}), &ctx), None);
    }
}
