//! This build accepts no passive Mac observation. Existing sealed visits remain available for
//! counting, retention and Forget. Quick Heron and Show Heron still use the app exclusions.

use crate::proactive::evidence::{sender_of, Evidence, Source};
use crate::store::Store;
use anyhow::{anyhow, Result};
use regex::Regex;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

const DAY: i64 = 86_400;
pub const RETENTION_DAYS: i64 = 14;
const SETTINGS: &str = "observe_settings";
pub(crate) const UNAVAILABLE: &str = "Watching this Mac is unavailable in this version.";
/// Samples of the same window this close together are one visit.
const JOIN_SECS: i64 = 90;
const MAX_TITLE: usize = 200;
const MAX_TEXT: usize = 4_000;
/// One upload from the app.
pub const MAX_BATCH: usize = 200;

/// Work in hand: what the last hours were spent on, once it has had this many minutes and is still recent.
const WORK_WINDOW: i64 = 3 * 3_600;
const WORK_MIN_SECS: i64 = 10 * 60;
const WORK_FRESH: i64 = 30 * 60;
const MAX_RELATED: usize = 3;

/// A routine: the same apps in the same order on this many days.
const MIN_DAYS: usize = 3;
const STEPS: std::ops::RangeInclusive<usize> = 3..=5;
const MAX_ROUTINES: usize = 2;
/// A shorter look at an app is passing through, not a step.
const MIN_STEP: i64 = 10;
/// A gap this long ends a run of steps.
const MAX_GAP: i64 = 30 * 60;

const EXCLUDED: &[&str] = &[
    "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.lastpass",
    "com.apple.keychainaccess", "com.apple.passwords", "com.apple.systempreferences", "com.dashlane.dashlanephonefinal",
    "org.keepassxc.keepassxc", "com.nordsec.nordpass", "me.proton.pass.electron", "in.sinew.enpass-desktop.app",
];
/// Password apps by name, for the ones with several bundle ids.
const PASSWORD_APPS: &[&str] = &[
    "1password", "bitwarden", "lastpass", "dashlane", "nordpass", "proton pass", "keepass", "strongbox", "enpass", "keeper password", "roboform",
];
/// Other password managers, by a part of the app's id: their small pop-up windows are apps of their own.
const PASSWORD_MANAGERS: &[&str] = &["1password", "bitwarden", "lastpass", "dashlane", "keepass", "enpass", "nordpass", "strongbox", "protonpass", "proton.pass"];
/// In a window title these mean a private window, or a site whose contents are nobody's business.
const PRIVATE_TITLES: &[&str] = &[
    "private browsing", "incognito", "inprivate", "navigation privée", "navegación privada", "navegação privada", "navigazione privata",
    "incógnito", "inkognito", "privates surfen", "privates fenster", "プライベート", "シークレット", "시크릿", "无痕", "無痕", "隐身", "bank", "health", "patient", "pharmacy", "1password", "bitwarden", "lastpass", "paypal",
];

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    // Read old settings without reactivating any capture mode. Only the history fixtures
    // construct enabled settings, so the recorder cannot be enabled by a caller.
    #[serde(skip_deserializing)]
    apps: bool,
    #[serde(skip_deserializing)]
    screen: bool,
    #[serde(skip_deserializing)]
    keys: bool,
    /// Kept for clients that still display a pause deadline.
    pub paused_until: i64,
    /// Bundle ids the owner added to the fixed list.
    pub exclude: Vec<String>,
}

impl Settings {
    pub fn load(store: &Store) -> Settings {
        Self::read(store).unwrap_or_default()
    }

    pub(crate) fn read(store: &Store) -> Result<Self> {
        match store.kv_read(SETTINGS)? {
            Some(raw) => Ok(serde_json::from_str(&raw)?),
            None => Ok(Self::default()),
        }
    }

    pub fn save(&self, store: &Store) -> Result<()> {
        anyhow::ensure!(!self.on(), UNAVAILABLE);
        store.kv_set(SETTINGS, &serde_json::to_string(self)?)
    }

    pub fn on(&self) -> bool {
        self.apps || self.screen || self.keys
    }

    fn records(&self, now: i64) -> bool {
        self.on() && now >= self.paused_until
    }

    /// Whether this window must not be kept.
    pub fn excludes(&self, bundle: &str, app: &str, title: &str) -> bool {
        let (bundle, app, title) = (bundle.to_lowercase(), app.to_lowercase(), title.to_lowercase());
        EXCLUDED.contains(&bundle.as_str())
            || PASSWORD_MANAGERS.iter().any(|w| bundle.contains(w))
            || self.exclude.iter().any(|x| x.eq_ignore_ascii_case(&bundle))
            || bundle.contains("bank")
            || app.contains("bank")
            || PASSWORD_APPS.iter().any(|w| app.contains(w))
            || PRIVATE_TITLES.iter().any(|w| title.contains(w))
    }
}

/// One stretch of time with one window in front.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Visit {
    pub start: i64,
    pub end: i64,
    pub app: String,
    pub bundle: String,
    #[serde(default)]
    pub title: String,
    /// The words on the screen, when that switch is on.
    #[serde(default)]
    pub text: String,
    /// What was typed in it, when that switch is on.
    #[serde(default)]
    pub typed: String,
}

/// The sealed part of a row, without the words, which only the work in hand needs.
#[derive(Serialize, Deserialize)]
struct Window {
    app: String,
    bundle: String,
    title: String,
}

/// Credentials, card numbers and one-time codes, out.
pub(crate) fn clean(text: &str, max: usize) -> String {
    static P: OnceLock<[Regex; 2]> = OnceLock::new();
    let [card, code] = P.get_or_init(|| {
        [
            Regex::new(r"\b\d(?:[ -]?\d){12,18}\b").expect("valid pattern"),
            Regex::new(r"(?i)\b(code|otp|passcode|pin|verification)\b([^\d\n]{0,30})\d[\d -]{2,8}\d\b").expect("valid pattern"),
        ]
    });
    let text = crate::util::redact_secrets(text);
    let text = card.replace_all(&text, "[REDACTED]");
    let text = code.replace_all(&text, "$1$2[REDACTED]");
    text.chars().filter(|c| !c.is_control() || *c == '\n').take(max).collect()
}

fn folder(home: &Path) -> PathBuf {
    home.join("observe")
}

/// The recorded visits. The file is separate from `heron.db`, so snapshots and backups never hold it.
pub struct Log {
    db: Connection,
    key: String,
}

impl Log {
    pub fn open(home: &Path) -> Result<Log> {
        let dir = folder(home);
        std::fs::create_dir_all(&dir)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700))?;
        }
        let db = Connection::open(dir.join("observe.db"))?;
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        // `secure_delete` overwrites what retention removes.
        db.execute_batch(
            "PRAGMA secure_delete=ON;
             CREATE TABLE IF NOT EXISTS visits(id INTEGER PRIMARY KEY, start INTEGER NOT NULL, end INTEGER NOT NULL, window TEXT NOT NULL, words TEXT NOT NULL, typed TEXT NOT NULL);
             CREATE INDEX IF NOT EXISTS visits_end ON visits(end);",
        )?;
        Ok(Log { db, key: crate::config::Config::database_key(home)? })
    }

    /// The log, unless nothing was ever recorded.
    pub fn existing(home: &Path) -> Option<Log> {
        Self::try_existing(home).ok().flatten()
    }

    pub(crate) fn try_existing(home: &Path) -> Result<Option<Log>> {
        folder(home).join("observe.db").try_exists()?.then(|| Self::open(home)).transpose()
    }

    fn seal(&self, text: &str) -> Result<String> {
        crate::fieldcrypt::seal(&self.key, text).map_err(|_| anyhow!("could not seal an observation"))
    }

    /// Keep what the settings allow. Returns how many visits were kept.
    pub fn record(&self, settings: &Settings, visits: &[Visit], now: i64) -> Result<usize> {
        if !settings.records(now) {
            return Ok(0);
        }
        let mut kept = 0;
        for v in visits.iter().take(MAX_BATCH) {
            // A clock that is off, or an upload held back for days, is not evidence of anything.
            let sane = v.start <= v.end && v.end <= now + 60 && v.start > now - DAY && v.end - v.start <= DAY;
            if !sane || v.app.trim().is_empty() || settings.excludes(&v.bundle, &v.app, &v.title) {
                continue;
            }
            let window = Window { app: clean(&v.app, 80), bundle: clean(&v.bundle, 160), title: clean(&v.title, MAX_TITLE) };
            let words = if settings.screen { clean(&v.text, MAX_TEXT) } else { String::new() };
            let typed = if settings.keys { clean(&v.typed, MAX_TEXT) } else { String::new() };
            let last = self.db.query_row("SELECT id, end, window, typed FROM visits ORDER BY id DESC LIMIT 1", [], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, String>(2)?, r.get::<_, String>(3)?))).ok();
            let same = last.filter(|(_, end, sealed, _)| {
                (0..=JOIN_SECS).contains(&(v.start - end)) && self.window(sealed).is_some_and(|w| w.bundle == window.bundle && w.title == window.title)
            });
            match same {
                Some((id, _, _, before)) => {
                    // The newest words on the screen stand for the visit; typing adds up, and a code split over
                    // two uploads is caught by cleaning the whole.
                    if !typed.is_empty() {
                        let all = format!("{}{}", crate::fieldcrypt::try_open(&self.key, &before).unwrap_or_default(), v.typed);
                        self.db.execute("UPDATE visits SET typed=?2 WHERE id=?1", params![id, self.seal(&clean(&all, MAX_TEXT))?])?;
                    }
                    if !words.is_empty() {
                        self.db.execute("UPDATE visits SET words=?2 WHERE id=?1", params![id, self.seal(&words)?])?;
                    }
                    self.db.execute("UPDATE visits SET end=?2 WHERE id=?1", params![id, v.end])?
                }
                None => self.db.execute(
                    "INSERT INTO visits(start, end, window, words, typed) VALUES(?1,?2,?3,?4,?5)",
                    params![v.start, v.end, self.seal(&serde_json::to_string(&window)?)?, self.seal(&words)?, self.seal(&typed)?],
                )?,
            };
            kept += 1;
        }
        Ok(kept)
    }

    fn window(&self, sealed: &str) -> Option<Window> {
        serde_json::from_str(&crate::fieldcrypt::try_open(&self.key, sealed).ok()?).ok()
    }

    /// Visits that ended after `since`, oldest first.
    fn visits(&self, since: i64, with_words: bool) -> Result<Vec<Visit>> {
        let mut q = self.db.prepare("SELECT start, end, window, words, typed FROM visits WHERE end>?1 ORDER BY start, id")?;
        let rows = q.query_map([since], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, String>(2)?, r.get::<_, String>(3)?, r.get::<_, String>(4)?)))?;
        let mut out = vec![];
        for row in rows {
            let (start, end, window, words, typed) = row?;
            let Some(w) = self.window(&window) else { continue };
            let open = |sealed: &str| if with_words { crate::fieldcrypt::try_open(&self.key, sealed).unwrap_or_default() } else { String::new() };
            out.push(Visit { start, end, app: w.app, bundle: w.bundle, title: w.title, text: open(&words), typed: open(&typed) });
        }
        Ok(out)
    }

    pub fn prune(&self, now: i64) -> Result<usize> {
        Ok(self.db.execute("DELETE FROM visits WHERE end<?1", [now - RETENTION_DAYS * DAY])?)
    }

    /// How many visits are kept, and since when.
    pub fn held(&self) -> Result<(i64, Option<i64>)> {
        Ok(self.db.query_row("SELECT COUNT(*), MIN(start) FROM visits", [], |r| Ok((r.get(0)?, r.get(1)?)))?)
    }
}

/// Switch everything off and delete every visit, and every card made from one. Conversations the owner started
/// from such a card are theirs and stay.
pub fn forget(store: &Store, home: &Path) -> Result<usize> {
    let keep = Settings { exclude: Settings::read(store)?.exclude, ..Default::default() };
    keep.save(store)?;
    match std::fs::remove_dir_all(folder(home)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
        _ => {}
    }
    store.delete_cards_from(&[Source::Activity.as_str(), Source::Routine.as_str()])
}

/// Words worth matching on: long enough to mean something, lower case.
fn terms(text: &str) -> BTreeSet<String> {
    const COMMON: &[&str] = &[
        "about", "after", "again", "from", "have", "hello", "into", "just", "meeting", "message", "more", "need", "please", "reply", "that", "their",
        "there", "this", "today", "tomorrow", "update", "what", "when", "will", "with", "your",
    ];
    text.split(|c: char| !c.is_alphanumeric()).map(str::to_lowercase).filter(|w| w.chars().count() >= 4 && !w.chars().all(|c| c.is_ascii_digit()) && !COMMON.contains(&w.as_str())).collect()
}

/// Whether the work in hand is about `subject`: two of its words are in the window titles or on the screen, or its
/// only word is.
fn about(subject: &BTreeSet<String>, seen: &BTreeSet<String>) -> usize {
    let hits = subject.intersection(seen).count();
    if hits >= 2 || (hits == 1 && subject.len() == 1) { hits } else { 0 }
}

fn minutes(secs: i64) -> String {
    match secs / 60 {
        m if m >= 120 => format!("{} hours", m / 60),
        1 => "1 minute".into(),
        m => format!("{m} minutes"),
    }
}

/// The window the last hours were mostly spent in, with the owner's emails and open tasks it is about.
fn work_in_hand(visits: &[Visit], store: &Store, sources: &[String], now: i64) -> Option<Evidence> {
    let mut spent: BTreeMap<(&str, &str), (i64, i64, &str)> = BTreeMap::new();
    for v in visits.iter().filter(|v| !v.title.trim().is_empty()) {
        let e = spent.entry((&v.bundle, &v.title)).or_insert((0, 0, &v.app));
        e.0 += v.end - v.start.max(now - WORK_WINDOW);
        e.1 = e.1.max(v.end);
    }
    let ((bundle, title), (secs, last, app)) = spent.into_iter().filter(|(_, (secs, last, _))| *secs >= WORK_MIN_SECS && *last > now - WORK_FRESH).max_by_key(|(_, (secs, ..))| *secs)?;
    let seen = terms(&visits.iter().filter(|v| v.bundle == bundle && v.title == title).map(|v| format!("{} {} {}", v.title, v.text, v.typed)).collect::<Vec<_>>().join(" "));
    let on = |s: Source| sources.iter().any(|x| x == s.as_str());
    let mut related: Vec<(usize, String, String)> = vec![];
    if on(Source::Mail) {
        for k in crate::sources::mail_between(store, now - 7 * DAY, now, 200) {
            let hits = about(&terms(&k.title), &seen);
            if let (1.., Some(from)) = (hits, sender_of(&k.body)) {
                related.push((hits, format!("mail{}", k.id), format!("An email from {from}: {}", crate::util::preview(&k.title, 120))));
            }
        }
    }
    if on(Source::Task) {
        for t in store.list_tasks(Some("open")).unwrap_or_default().iter().filter(|t| t.owner != "heron") {
            let hits = about(&terms(&t.title), &seen);
            if hits > 0 {
                related.push((hits, format!("task{}", t.id), format!("An open task: {}", crate::util::preview(&t.title, 120))));
            }
        }
    }
    related.sort_by_key(|r| std::cmp::Reverse(r.0));
    related.truncate(MAX_RELATED);
    // New once a day for one window, and again when mail or a task joins it.
    let mut ids: Vec<&str> = related.iter().map(|r| r.1.as_str()).collect();
    ids.sort();
    let id = crate::util::sha256_hex(format!("{bundle}\n{title}\n{}\n{}", now / DAY, ids.join(",")).as_bytes())[..16].to_string();
    let lines = related.iter().map(|r| format!("- {}", r.2)).collect::<Vec<_>>().join("\n");
    Some(Evidence {
        id: String::new(),
        source: Source::Activity,
        origin: "observe".into(),
        reference: format!("activity:{id}"),
        label: match related.len() {
            0 => format!("{} in {app} today", minutes(secs)),
            n => format!("{} in {app} today, and {n} related item{}", minutes(secs), if n == 1 { "" } else { "s" }),
        },
        key: bundle.to_string(),
        title: title.to_string(),
        excerpt: format!("App: {app}\nTime in the last 3 hours: {}\nRelated:\n{}", minutes(secs), if lines.is_empty() { "(nothing found)" } else { &lines }),
        ts: last,
    })
}

fn local(ts: i64) -> chrono::DateTime<chrono::Local> {
    use chrono::TimeZone;
    chrono::Local.timestamp_opt(ts, 0).single().unwrap_or_default()
}

/// The same apps in the same order on several days, most repeated first (Ghost Chimera's workflow learner:
/// short runs of steps, counted by the days they were seen on).
fn routines(visits: &[Visit], now: i64) -> Vec<Evidence> {
    struct Step<'a> {
        visit: &'a Visit,
        end: i64,
    }
    let mut runs: Vec<Vec<Step>> = vec![];
    for v in visits {
        let day = |t: i64| local(t).date_naive();
        let joined = match runs.last_mut().and_then(|r| r.last_mut()) {
            Some(last) if last.visit.bundle == v.bundle && v.start - last.end <= MAX_GAP && day(last.end) == day(v.start) => {
                last.end = v.end;
                true
            }
            _ => false,
        };
        if joined || v.end - v.start < MIN_STEP {
            continue;
        }
        match runs.last_mut() {
            Some(run) if run.last().is_some_and(|l| v.start - l.end <= MAX_GAP && day(l.end) == day(v.start)) => run.push(Step { visit: v, end: v.end }),
            _ => runs.push(vec![Step { visit: v, end: v.end }]),
        }
    }
    // The steps, and for each day the time of day they first started.
    let mut seen: BTreeMap<Vec<&str>, BTreeMap<chrono::NaiveDate, i64>> = BTreeMap::new();
    let mut names: BTreeMap<&str, &str> = BTreeMap::new();
    for run in &runs {
        for step in run {
            names.insert(&step.visit.bundle, &step.visit.app);
        }
        for len in STEPS {
            for w in run.windows(len) {
                let steps: Vec<&str> = w.iter().map(|s| s.visit.bundle.as_str()).collect();
                // Going back and forth between two apps is just working.
                if steps.iter().collect::<HashSet<_>>().len() < len {
                    continue;
                }
                let start = local(w[0].visit.start);
                let at = i64::from(chrono::Timelike::num_seconds_from_midnight(&start));
                seen.entry(steps).or_default().entry(start.date_naive()).and_modify(|t| *t = at.min(*t)).or_insert(at);
            }
        }
    }
    let mut found: Vec<_> = seen.into_iter().filter(|(_, days)| days.len() >= MIN_DAYS).collect();
    found.sort_by_key(|(steps, days)| std::cmp::Reverse(days.len() * steps.len()));
    let mut picked: Vec<(Vec<&str>, BTreeMap<chrono::NaiveDate, i64>)> = vec![];
    for (steps, days) in found {
        // One routine, not each of its parts.
        if picked.len() < MAX_ROUTINES && !picked.iter().any(|(p, _)| steps.iter().filter(|s| p.contains(s)).count() >= 2) {
            picked.push((steps, days));
        }
    }
    picked
        .into_iter()
        .map(|(steps, days)| {
            let mut at: Vec<i64> = days.values().copied().collect();
            at.sort();
            let mid = at[at.len() / 2];
            let line = steps.iter().map(|b| names[b]).collect::<Vec<_>>().join(", then ");
            let when = format!("{:02}:{:02}", mid / 3600, mid % 3600 / 60);
            Evidence {
                id: String::new(),
                source: Source::Routine,
                origin: "observe".into(),
                reference: format!("routine:{}", &crate::util::sha256_hex(steps.join("\n").as_bytes())[..16]),
                label: format!("Seen on {} of the last {RETENTION_DAYS} days", days.len()),
                key: steps.join("+"),
                title: line,
                excerpt: format!("Days seen: {}\nUsually starts around: {when}", days.len()),
                ts: now,
            }
        })
        .collect()
}

/// What the recorded visits offer a card pass.
pub fn evidence(store: &Store, home: &Path, sources: &[String], now: i64) -> Vec<Evidence> {
    evidence_for(&Settings::load(store), store, home, sources, now)
}

fn evidence_for(settings: &Settings, store: &Store, home: &Path, sources: &[String], now: i64) -> Vec<Evidence> {
    if !settings.on() || !sources.iter().any(|s| s == Source::Activity.as_str()) {
        return vec![];
    }
    let Some(log) = Log::existing(home) else { return vec![] };
    let recent = log.visits(now - WORK_WINDOW, true).unwrap_or_default();
    let all = log.visits(now - RETENTION_DAYS * DAY, false).unwrap_or_default();
    let mut items: Vec<Evidence> = work_in_hand(&recent, store, sources, now).into_iter().collect();
    items.extend(routines(&all, now));
    items
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    fn visit(start: i64, mins: i64, app: &str, title: &str, text: &str) -> Visit {
        Visit { start, end: start + mins * 60, app: app.into(), bundle: format!("test.{}", app.to_lowercase()), title: title.into(), text: text.into(), typed: String::new() }
    }

    fn setup(settings: Settings) -> (tempfile::TempDir, Store, Log) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::in_memory().unwrap();
        store.kv_set(SETTINGS, &serde_json::to_string(&settings).unwrap()).unwrap();
        let log = Log::open(dir.path()).unwrap();
        (dir, store, log)
    }

    const BOTH: Settings = Settings { apps: true, screen: true, keys: false, paused_until: 0, exclude: vec![] };

    /// The settings and two sealed rows an earlier install could leave behind.
    pub(crate) fn seed_history(store: &Store, home: &Path, now: i64) {
        let settings = Settings { keys: true, exclude: vec!["test.private".into()], ..BOTH };
        store.kv_set(SETTINGS, &serde_json::to_string(&settings).unwrap()).unwrap();
        let log = Log::open(home).unwrap();
        for at in [now - 15 * DAY, now] {
            let sample = visit(at - 1_500, 20, "Numbers", "Legacy window", "Old screen words");
            assert_eq!(log.record(&settings, &[sample], at).unwrap(), 1);
        }
    }

    #[test]
    fn passive_observation_ignores_old_switches_and_preserves_exclusions() {
        let now = crate::util::now_ts();
        let (dir, store, log) = setup(Settings::default());
        seed_history(&store, dir.path(), now);
        let effective = Settings::load(&store);
        assert!(!effective.on());
        assert!(effective.excludes("TEST.PRIVATE", "Notes", "Draft"));
        assert!(!effective.excludes("test.allowed", "Notes", "Draft"));
        assert_eq!(log.record(&effective, &[visit(now - 200, 1, "Mail", "Draft", "text")], now).unwrap(), 0);
        assert_eq!(log.held().unwrap(), (2, Some(now - 15 * DAY - 1_500)));
        assert!(evidence(&store, dir.path(), &["activity".into()], now).is_empty());
        assert!(BOTH.save(&store).is_err());
        assert_eq!(Settings::load(&store), effective);
    }

    #[test]
    fn nothing_is_kept_while_off_paused_or_excluded() {
        let now = crate::util::now_ts();
        let (_dir, _store, log) = setup(Settings::default());
        let v = [visit(now - 600, 5, "Numbers", "Invoices", "words")];
        assert_eq!(log.record(&Settings::default(), &v, now).unwrap(), 0);
        assert_eq!(log.record(&Settings { paused_until: now + 60, ..BOTH }, &v, now).unwrap(), 0);
        assert_eq!(log.record(&Settings { exclude: vec!["test.numbers".into()], ..BOTH }, &v, now).unwrap(), 0);
        for (app, title) in [("MyBank", "Home"), ("Strongbox Pro", "Home"), ("Safari", "Start Page, Private Browsing"), ("Chrome", "Example Bank - Accounts")] {
            assert_eq!(log.record(&BOTH, &[visit(now - 600, 5, app, title, "")], now).unwrap(), 0, "{app} {title}");
        }
        assert_eq!(log.record(&BOTH, &[visit(now + 9_000, 5, "Numbers", "x", ""), visit(now - 5 * DAY, 5, "Numbers", "x", "")], now).unwrap(), 0, "times that can't be right");
        assert_eq!(log.held().unwrap(), (0, None));
        // With only the app switch on, words the app sent anyway are dropped.
        log.record(&Settings { screen: false, ..BOTH }, &v, now).unwrap();
        assert_eq!(log.visits(0, true).unwrap()[0].text, "");
    }

    #[test]
    fn what_is_kept_is_sealed_joined_and_cleaned() {
        let now = crate::util::now_ts();
        let (dir, _store, log) = setup(BOTH);
        let start = now - 1_200;
        log.record(&BOTH, &[visit(start, 1, "Numbers", "Invoices", "one"), visit(start + 90, 1, "Numbers", "Invoices", "Card 4111 1111 1111 1111, your code is 482913, password: hunter2hunter2")], now).unwrap();
        let got = log.visits(0, true).unwrap();
        assert_eq!(got.len(), 1, "samples of one window are one visit");
        assert_eq!((got[0].start, got[0].end), (start, start + 150));
        for secret in ["4111", "482913", "hunter2"] {
            assert!(!got[0].text.contains(secret), "{}", got[0].text);
        }
        let raw = std::fs::read(dir.path().join("observe/observe.db")).unwrap();
        for word in ["Invoices", "Numbers", "Card"] {
            assert!(!raw.windows(word.len()).any(|w| w == word.as_bytes()), "{word} is readable in the file");
        }
        assert_eq!(log.prune(now + 15 * DAY).unwrap(), 1);
    }

    #[test]
    fn typing_has_its_own_switch_adds_up_and_only_matches() {
        let now = crate::util::now_ts();
        let settings = Settings { keys: true, screen: false, ..BOTH };
        let (dir, store, log) = setup(settings.clone());
        store.add_task("Send harbor invoice", "", 2, None).unwrap();
        let typed = |start, mins, t: &str| Visit { typed: t.into(), ..visit(start, mins, "Notes", "Draft", "") };
        log.record(&settings, &[typed(now - 1_500, 10, "harbor invoice zebra my code is 48"), typed(now - 900, 10, "2913 done")], now).unwrap();
        let got = log.visits(0, true).unwrap();
        assert_eq!(got.len(), 1);
        assert_eq!(got[0].typed, "harbor invoice zebra my code is [REDACTED] done");
        let items = evidence_for(&settings, &store, dir.path(), &["tasks".to_string(), "activity".to_string()], now);
        assert!(items[0].excerpt.contains("Send harbor invoice"), "{items:?}");
        assert!(!format!("{items:?}").contains("zebra"), "typed text stays here");
        // Off: what the app sent anyway is dropped.
        log.record(&BOTH, &[Visit { title: "Other".into(), ..typed(now - 60, 1, "secret") }], now).unwrap();
        assert_eq!(log.visits(0, true).unwrap()[1].typed, "");
    }

    #[test]
    fn work_in_hand_is_matched_with_mail_and_tasks_and_never_carries_screen_words() {
        let now = crate::util::now_ts();
        let (dir, store, log) = setup(BOTH);
        store.upsert_knowledge("mail_local", "m1", "Harbor invoice totals", "From: ana@example.com\nDate: x\n\nhi", now - 3_600).unwrap();
        store.upsert_knowledge("mail_local", "m2", "Lunch on Friday", "From: bo@example.com\nDate: x\n\nhi", now - 3_600).unwrap();
        store.add_task("Send harbor invoice", "", 2, None).unwrap();
        log.record(&BOTH, &[visit(now - 1_500, 20, "Numbers", "Q3 sheet", "Harbor project invoice line zebra")], now).unwrap();
        let all: Vec<String> = ["mail", "tasks", "activity"].map(String::from).to_vec();
        let items = evidence_for(&BOTH, &store, dir.path(), &all, now);
        assert_eq!(items.len(), 1, "{items:?}");
        let e = &items[0];
        assert_eq!((e.source, e.title.as_str(), e.key.as_str()), (Source::Activity, "Q3 sheet", "test.numbers"));
        assert!(e.excerpt.contains("ana@example.com") && e.excerpt.contains("Send harbor invoice"), "{}", e.excerpt);
        assert!(!e.excerpt.contains("Lunch"), "{}", e.excerpt);
        assert!(!format!("{e:?}").contains("zebra"), "the words on the screen stay here");
        assert!(!evidence_for(&BOTH, &store, dir.path(), &["activity".to_string()], now)[0].excerpt.contains("ana@"), "mail is not read when it is not a source");
        assert!(evidence_for(&BOTH, &store, dir.path(), &["mail".to_string()], now).is_empty());
    }

    #[test]
    fn a_routine_needs_three_days_and_is_offered_once() {
        // Noon local time, so no run crosses midnight.
        let noon = |back: i64| {
            let day = local(crate::util::now_ts() - back * DAY).date_naive().and_hms_opt(12, 0, 0).unwrap();
            day.and_local_timezone(chrono::Local).unwrap().timestamp()
        };
        let mut visits = vec![];
        for back in [4, 3] {
            for (i, app) in ["Mail", "Numbers", "Preview", "Slack"].iter().enumerate() {
                visits.push(visit(noon(back) + i as i64 * 300, 4, app, "w", ""));
            }
        }
        assert!(routines(&visits, 0).is_empty(), "two days are a coincidence");
        for (i, app) in ["Mail", "Numbers", "Preview", "Slack"].iter().enumerate() {
            visits.push(visit(noon(2) + i as i64 * 300, 4, app, "w", ""));
        }
        let found = routines(&visits, 0);
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].title, "Mail, then Numbers, then Preview, then Slack");
        assert_eq!(found[0].label, "Seen on 3 of the last 14 days");
        assert!(found[0].excerpt.contains("around: 12:00"), "{}", found[0].excerpt);
        // Switching between two apps all day is not a routine.
        let back_and_forth: Vec<Visit> = (1..6).flat_map(|d| (0..8).map(move |i| (d, i))).map(|(d, i)| visit(noon(d) + i * 300, 4, if i % 2 == 0 { "Mail" } else { "Slack" }, "w", "")).collect();
        assert!(routines(&back_and_forth, 0).is_empty());
    }

    #[test]
    fn forgetting_leaves_nothing_behind() {
        let now = crate::util::now_ts();
        let (dir, store, log) = setup(Settings { exclude: vec!["test.private".into()], ..BOTH });
        log.record(&BOTH, &[visit(now - 1_500, 20, "Numbers", "Q3 sheet", "")], now).unwrap();
        let e = evidence_for(&BOTH, &store, dir.path(), &["activity".to_string()], now).remove(0);
        let card = |kind: &str, evidence| crate::store::NewCard { kind: kind.into(), class: "run".into(), title: "t".into(), why: "w".into(), prompt: "p".into(), evidence, params: serde_json::json!({}), expires_at: None };
        store.add_card(&card("help_with", serde_json::json!([e.stored()]))).unwrap();
        store.add_card(&card("draft_reply", serde_json::json!([{"source": "mail", "ref": "knowledge:1"}]))).unwrap();
        drop(log);
        assert_eq!(forget(&store, dir.path()).unwrap(), 1);
        assert_eq!(store.list_cards(false, 10).unwrap().len(), 1, "other cards stay");
        assert!(!dir.path().join("observe").exists());
        let after = Settings::load(&store);
        assert!(!after.on() && after.exclude == ["test.private"]);
    }
}
