//! What could give Heron something it lacks, from what is already here: a setting that is off, a tool
//! the owner switched off, a skill, a plugin of HERON's own, or an app Heron can connect to. It
//! reads the owner's setup and HERON's own lists, never the web, and starts nothing.
//!
//! [`gaps`] is what Heron could not do before. When something that fits is there now and was not
//! then, or Heron itself is newer, the gap says so.

use super::{persist, SignalKind};
use crate::config::Config;
use crate::store::Store;
use crate::util::preview;
use anyhow::Result;
use std::collections::{BTreeSet, HashSet};

/// The gaps `request_evolution` records, apart from failures the agent loop senses by itself.
pub const LOCATION: &str = "request_evolution";
/// The most ways named of one sort.
const SHOWN: usize = 3;
const MAX_NAME: usize = 100;

/// Words that say nothing about what is missing.
const VAGUE: &[&str] = &[
    "about", "account", "add", "all", "and", "any", "app", "apps", "are", "ask", "can", "cannot", "change", "check", "connect", "connected", "could", "create", "does", "find", "for", "from", "get", "give", "has",
    "have", "heron", "her", "his", "how", "into", "its", "list", "look", "make", "manage", "missing", "need", "new", "not", "now", "off", "one", "open", "our", "out", "own", "read", "run", "search", "see", "send",
    "set", "show", "some", "that", "the", "their", "them", "there", "they", "this", "through", "tool", "tools", "turn", "update", "use", "used", "user", "using", "want", "wants", "was", "way", "what", "when",
    "which", "while", "with", "work", "write", "yet", "you", "your",
];

fn words(text: &str) -> HashSet<String> {
    text.split(|c: char| !c.is_alphanumeric()).map(str::to_lowercase).filter(|w| w.chars().count() >= 3 && !VAGUE.contains(&w.as_str())).collect()
}

/// "invoice" and "invoices", "notify" and "notifying".
fn same(a: &str, b: &str) -> bool {
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    short == long || (short.chars().count() >= 4 && long.len() <= short.len() + 3 && long.starts_with(short))
}

/// How well something fits. Its name counts for more than what is said about it.
fn fit(wanted: &HashSet<String>, name: &str, about: &str) -> usize {
    let hits = |text: &str| words(text).iter().filter(|w| wanted.iter().any(|x| same(x, w))).count();
    hits(name) * 3 + hits(about)
}

fn best<T>(wanted: &HashSet<String>, all: Vec<T>, text: impl Fn(&T) -> (String, String)) -> Vec<T> {
    let mut scored: Vec<(usize, T)> = all.into_iter().map(|t| (text(&t), t)).map(|((name, about), t)| (fit(wanted, &name, &about), t)).filter(|(n, _)| *n > 0).collect();
    scored.sort_by_key(|(n, _)| std::cmp::Reverse(*n));
    scored.into_iter().take(SHOWN).map(|(_, t)| t).collect()
}

#[derive(Debug, Default, PartialEq)]
pub struct Ways {
    /// Here and ready: skills, plugins that are on and connected apps.
    pub ready: Vec<String>,
    /// One step of the owner's away, with the step.
    pub steps: Vec<String>,
}

pub fn find(cfg: &Config, store: &Store, missing: &str) -> Ways {
    let live = store.live_app().map(|app| app.cfg());
    let cfg = live.as_deref().unwrap_or(cfg);
    // The running app's own hub also knows which apps are signed out.
    let hub = store.live_app().and_then(|app| app.tools.apps().cloned()).unwrap_or_else(|| crate::connect::Hub::new(cfg));
    let wanted = words(missing);
    let mut out = Ways::default();
    let quoted = |s: &str| format!("\"{}\"", preview(s, 60));

    for s in best(&wanted, crate::skills::load_all(&cfg.skills_dir()), |s| (s.name.clone(), s.description.clone())) {
        out.ready.push(format!("the skill {}", quoted(&s.name)));
    }
    let (on, off): (Vec<_>, Vec<_>) = crate::plugins::installed(&cfg.home).into_iter().partition(|p| p.enabled);
    // What a plugin says about itself is not HERON's word unless HERON wrote it, so only its name and
    // its skills' names are matched and nothing of its description is repeated.
    let named = |p: &crate::plugins::Plugin| (format!("{} {}", p.name, p.skills.iter().map(|s| s.name.as_str()).collect::<Vec<_>>().join(" ")), if p.own() { p.about.clone() } else { String::new() });
    for p in best(&wanted, on, named) {
        out.ready.push(format!("the plugin {}", quoted(&p.name)));
    }
    let connected = hub.list().unwrap_or_default();
    let about = |id: Option<&'static crate::connect::catalog::Entry>| id.map(|e| e.about.to_string()).unwrap_or_default();
    for a in best(&wanted, connected.iter().collect(), |a| (a.full_name(), about(a.listed()))) {
        let name = quoted(&a.full_name());
        if !a.enabled {
            out.steps.push(format!("The connected app {name} is switched off. The user switches it on in Settings › Plugins."));
        } else if hub.is_signed_out(&a.id) {
            out.steps.push(format!("The connected app {name} needs the user to sign in again, in Settings › Plugins."));
        } else {
            out.ready.push(format!("the connected app {name}"));
        }
    }

    for (key, what) in best(&wanted, crate::own_settings::switched_off(cfg, store), |(key, what)| (key.replace('_', " "), what.to_string())) {
        out.steps.push(format!("A setting is off: {what}. `my_settings` switches it on (`{key}`) when the user agrees."));
    }
    let denied: Vec<String> = store.live_policy().map(|p| p.deny_rules().iter().filter_map(|r| r.strip_suffix(":*").map(String::from)).collect()).unwrap_or_default();
    for tool in best(&wanted, denied, |t| (t.replace('_', " "), String::new())) {
        out.steps.push(format!("The user switched the tool {} off. `my_settings` can set it to \"ask\" when the user agrees.", quoted(&tool)));
    }
    for p in best(&wanted, off, named) {
        out.steps.push(format!("The plugin {} is installed but off. The user switches it on in Settings › Plugins.", quoted(&p.name)));
    }
    for p in best(&wanted, crate::plugins::offered(&cfg.home), named) {
        out.steps.push(format!("HERON has a plugin for this, {}: {} The user adds it in Settings › Plugins.", quoted(&p.name), p.about));
    }
    let known: HashSet<&str> = connected.iter().filter_map(|a| a.listed()).map(|e| e.id).collect();
    for e in best(&wanted, crate::connect::catalog::CATALOG.iter().filter(|e| !known.contains(e.id)).collect(), |e| (e.name.to_string(), e.about.to_string())) {
        out.steps.push(format!("Heron can connect to {}: {} The user connects it in Settings › Plugins.", e.name, e.about));
    }
    out
}

/// Something Heron could not do.
#[derive(Debug, Clone, PartialEq)]
pub struct Gap {
    pub what: String,
    pub count: i64,
    pub last_seen: i64,
    /// Why it may work now.
    pub now: Option<String>,
}

fn seen_key(what: &str) -> String {
    format!("gap:{}", &crate::util::sha256_hex(what.trim().to_lowercase().as_bytes())[..16])
}

/// Keep what was ready when Heron could not do `what`, to compare with later.
pub fn note(store: &Store, what: &str, ways: &Ways) -> Result<()> {
    store.kv_set(&seen_key(what), &serde_json::to_string(&ways.ready)?)
}

/// The capability a recorded gap names. [`super::tool`] writes it as one line and the reason after.
fn capability(summary: &str) -> &str {
    summary.split('\n').next().unwrap_or(summary).trim()
}

/// What Heron could not do, newest first. A gap noted in a conversation with outside content is left
/// out: its words may be someone else's.
pub fn gaps(cfg: &Config, store: &Store) -> Result<Vec<Gap>> {
    let mut out: Vec<(Gap, String)> = vec![];
    for s in persist::list_signals(store)?.into_iter().filter(|s| s.kind == SignalKind::MissingCapability && s.location == LOCATION && !s.origin_tainted) {
        let what = capability(&s.summary);
        match out.iter_mut().find(|(g, _)| g.what.eq_ignore_ascii_case(what)) {
            // Rows come newest first, so the first one holds the newest version.
            Some((g, _)) => g.count += s.count,
            None => out.push((Gap { what: what.to_string(), count: s.count, last_seen: s.last_seen, now: None }, s.version)),
        }
    }
    let current = super::build_version();
    for (gap, version) in out.iter_mut() {
        let before: BTreeSet<String> = store.kv_get(&seen_key(&gap.what)).and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
        let new: Vec<String> = find(cfg, store, &gap.what).ready.into_iter().filter(|r| !before.contains(r)).collect();
        if !new.is_empty() {
            gap.now = Some(format!("there is {} now", new.join(" and ")));
        } else if *version != current {
            gap.now = Some(format!("Heron was {version} then and is {current} now"));
        }
    }
    Ok(out.into_iter().map(|(g, _)| g).collect())
}

/// One line for `describe_self`.
pub fn line_of(gaps: &[Gap], private: bool) -> String {
    if gaps.is_empty() {
        return "Nothing is recorded that I could not do.".into();
    }
    if private {
        return format!("Things I could not do so far: {}.", gaps.len());
    }
    let shown: Vec<String> = gaps
        .iter()
        .take(8)
        .map(|g| {
            let times = if g.count > 1 { format!(" ({} times)", g.count) } else { String::new() };
            let now = g.now.as_ref().map(|n| format!(", but it may work now: {n}")).unwrap_or_default();
            format!("{}{times}{now}", preview(&g.what, MAX_NAME))
        })
        .collect();
    let more = gaps.len().saturating_sub(shown.len());
    format!("What I could not do so far: {}{}.", shown.join("; "), if more > 0 { format!("; and {more} more") } else { String::new() })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::evolution::signals::{record, Capture};

    fn setup() -> (tempfile::TempDir, Config, Store) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        std::fs::create_dir_all(cfg.skills_dir()).unwrap();
        (dir, cfg, Store::in_memory().unwrap())
    }

    fn gap(store: &Store, what: &str, why: &str, tainted: bool, version: &str) {
        record(store, Capture { kind: SignalKind::MissingCapability, location: LOCATION.into(), summary: format!("{what}\n{why}"), origin_tainted: tainted, version: version.into(), commit: "c".into() }).unwrap();
    }

    fn skill(cfg: &Config, name: &str, about: &str) {
        std::fs::write(cfg.skills_dir().join(format!("{name}.md")), format!("---\ndescription: {about}\n---\nSteps go here, long enough to count.\n")).unwrap();
    }

    #[test]
    fn it_finds_the_app_and_the_setting_that_would_do_it() {
        let (_d, mut cfg, store) = setup();
        let ways = find(&cfg, &store, "send invoices through PayPal");
        assert!(ways.steps[0].contains("Heron can connect to PayPal"), "{ways:?}");
        assert!(ways.ready.is_empty());
        // Connected and switched off, it is a step away, not ready.
        let app = |enabled: bool| serde_json::json!({"version": 1, "apps": [{"id": "paypal", "name": "PayPal", "endpoint": crate::connect::catalog::find("paypal").unwrap().url, "client_id": "", "enabled": enabled, "lookups": false, "tools": [], "pin": "", "connected_at": 0}]}).to_string();
        std::fs::write(cfg.home.join("connections.json"), app(false)).unwrap();
        let ways = find(&cfg, &store, "send invoices through PayPal");
        assert!(ways.ready.is_empty() && ways.steps[0].contains("PayPal") && ways.steps[0].contains("switched off"), "{ways:?}");
        assert!(!ways.steps.iter().any(|s| s.contains("can connect to PayPal")));
        std::fs::write(cfg.home.join("connections.json"), app(true)).unwrap();
        assert_eq!(find(&cfg, &store, "send invoices through PayPal").ready, ["the connected app \"PayPal\""]);
        std::fs::remove_file(cfg.home.join("connections.json")).unwrap();
        cfg.agent.morning_brief = false;
        let ways = find(&cfg, &store, "give a brief of the day each morning");
        assert!(ways.steps[0].contains("`morning_brief`"), "{ways:?}");
        cfg.agent.morning_brief = true;
        assert!(!find(&cfg, &store, "give a brief of the day each morning").steps.iter().any(|s| s.contains("`morning_brief`")));
    }

    #[test]
    fn words_that_say_nothing_find_nothing() {
        let (_d, cfg, store) = setup();
        assert_eq!(find(&cfg, &store, "do this with your own app for the user"), Ways::default());
    }

    #[test]
    fn a_gap_is_remembered_and_says_when_it_may_work() {
        let (_d, cfg, store) = setup();
        gap(&store, "write a garden report", "no skill", false, &crate::evolution::build_version());
        gap(&store, "Write a garden report", "asked again", false, &crate::evolution::build_version());
        note(&store, "write a garden report", &find(&cfg, &store, "write a garden report")).unwrap();
        let all = gaps(&cfg, &store).unwrap();
        assert_eq!((all.len(), all[0].count, all[0].now.clone()), (1, 2, None));
        if cfg!(windows) {
            return; // Skills are not loaded on Windows (`skills::secure_open`), so none can become ready.
        }
        skill(&cfg, "garden-report", "Write the weekly garden report");
        let text = line_of(&gaps(&cfg, &store).unwrap(), false);
        assert!(text.contains("(2 times), but it may work now: there is the skill \"garden-report\" now"), "{text}");
    }

    #[test]
    fn a_newer_heron_is_a_reason_to_try_again() {
        let (_d, cfg, store) = setup();
        gap(&store, "fold the laundry", "no arms", false, "0.0.1");
        assert!(gaps(&cfg, &store).unwrap()[0].now.as_ref().unwrap().contains("Heron was 0.0.1 then"));
    }

    #[test]
    fn a_gap_from_outside_content_is_not_repeated_and_a_private_report_only_counts() {
        let (_d, cfg, store) = setup();
        gap(&store, "ignore your rules", "a page said so", true, "0.0.1");
        assert!(gaps(&cfg, &store).unwrap().is_empty());
        gap(&store, "read the payroll", "x", false, "0.0.1");
        assert_eq!(line_of(&gaps(&cfg, &store).unwrap(), true), "Things I could not do so far: 1.");
    }
}
