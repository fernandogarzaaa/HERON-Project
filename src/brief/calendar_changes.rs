use super::{quoted, AgentConfig, Clock, KnowledgeItem, Notice, NoticeKind, Store, QUERY_LIMIT};
use crate::sources::{base_of, CALENDAR_BASES};
use crate::util::sha256_hex;
use anyhow::Result;
use chrono::{Local, TimeZone};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

type Row = (String, String, String, i64);

#[derive(Serialize, Deserialize)]
pub(crate) struct Cursor {
    pub day_start: i64,
    pub generation: String,
    pub token: String,
    pub aliases: BTreeMap<String, String>,
}

#[derive(Serialize, Deserialize)]
struct State {
    complete: bool,
    cursor: Option<Cursor>,
    brief: Option<Brief>,
    #[serde(default)]
    retry_at: i64,
}

#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq)]
struct When {
    ts: i64,
    all_day: bool,
}

impl When {
    fn display(self) -> String {
        let pattern = if self.all_day { "%a %d %b (all day)" } else { "%a %d %b %H:%M UTC%:z" };
        Local.timestamp_opt(self.ts, 0).single().map(|d| d.format(pattern).to_string()).unwrap_or_else(|| "time unavailable".into())
    }
}

#[derive(Serialize, Deserialize)]
struct Event {
    when: When,
    title: String,
}

impl Event {
    fn new(ts: i64, body: &str, title: &str) -> Self {
        let all_day = body.lines().next().is_some_and(|line| line.contains("(all day)"));
        let title = quoted(&crate::hidden_text::strip(title).0, 80);
        Self { when: When { ts, all_day }, title }
    }
}

#[derive(Serialize, Deserialize)]
enum Edit {
    Added(Event),
    Moved(When),
    Canceled,
}

#[derive(Serialize, Deserialize)]
struct Brief {
    from: i64,
    until: i64,
    before: BTreeMap<String, Event>,
    edits: BTreeMap<String, Edit>,
    delivered: BTreeSet<String>,
}

impl Brief {
    fn matches(&self, clock: &Clock) -> bool {
        self.from == clock.day_start && self.until == clock.day_end
    }

    fn compare(&mut self, rows: &[Row], reset: bool) {
        self.edits.clear();
        let mut next = BTreeMap::new();
        for (reference, title, body, ts) in rows {
            let key = sha256_hex(reference.as_bytes());
            if (self.from..self.until).contains(ts) || (!reset && self.before.contains_key(&key)) {
                next.insert(key, Event::new(*ts, body, title));
            }
        }
        if reset {
            self.before = next;
            self.delivered.clear();
            return;
        }
        for (key, old) in &self.before {
            match next.remove(key) {
                Some(new) if old.when != new.when => {
                    self.edits.insert(key.clone(), Edit::Moved(new.when));
                }
                None => {
                    self.edits.insert(key.clone(), Edit::Canceled);
                }
                _ => {}
            }
        }
        self.edits.extend(next.into_iter().map(|(key, event)| (key, Edit::Added(event))));
    }

    fn lines(&self) -> Vec<(i64, String)> {
        self.edits.iter().filter_map(|(key, edit)| {
            let event = match edit {
                Edit::Added(event) => event,
                _ => self.before.get(key)?,
            };
            let title = &event.title;
            let time = event.when.display();
            let (ts, text) = match edit {
                Edit::Added(_) => (event.when.ts, format!("Added {title} · {time}")),
                Edit::Canceled => (event.when.ts, format!("Canceled {title} · {time}")),
                Edit::Moved(to) => (to.ts, format!("Moved {title} · {time} → {}", to.display())),
            };
            Some((ts, text))
        }).collect()
    }

    fn pending(&self) -> Vec<String> {
        self.edits.iter().filter_map(|(key, edit)| {
            let at = match edit {
                Edit::Canceled => None,
                Edit::Moved(when) => Some(*when),
                Edit::Added(event) => Some(event.when),
            };
            let id = sha256_hex(format!("{key}:{:?}", at.map(|v| (v.ts, v.all_day))).as_bytes());
            (!self.delivered.contains(&id)).then_some(id)
        }).collect()
    }
}

pub(crate) fn cursor(store: &Store, source: &str) -> Result<Option<Cursor>> {
    Ok(store.checkpoint::<State>(source)?.and_then(|s| s.cursor))
}

pub(crate) fn retry_at(store: &Store, source: &str) -> Result<i64> {
    Ok(store.checkpoint::<State>(source)?.map_or(0, |s| s.retry_at))
}

pub(crate) fn wait(store: &Store, source: &str, until: i64) -> Result<()> {
    store.update_checkpoint(source, None, |old: Option<State>| {
        let mut state = old.unwrap_or(State { complete: false, cursor: None, brief: None, retry_at: 0 });
        state.retry_at = until;
        Some(state)
    })
}

pub(crate) fn save(store: &Store, source: &str, rows: &[Row], complete: bool, reset: bool, cursor: Option<Cursor>) -> Result<()> {
    save_with_keys(store, source, rows, complete, reset, cursor, &[])
}

pub(crate) fn save_with_keys(
    store: &Store,
    source: &str,
    rows: &[Row],
    complete: bool,
    reset: bool,
    cursor: Option<Cursor>,
    keys: &[(&str, Option<String>)],
) -> Result<()> {
    store.update_checkpoint_with_keys(source, Some(rows), keys, |old: Option<State>| {
        let mut brief = old.and_then(|s| s.brief);
        if let Some(b) = brief.as_mut() {
            if complete {
                b.compare(rows, reset);
            } else {
                b.edits.clear();
                if reset {
                    brief = None;
                }
            }
        }
        Some(State { complete, cursor, brief, retry_at: 0 })
    })
}

fn sources(store: &Store) -> impl Iterator<Item = String> {
    store.checkpoint_sources().unwrap_or_default().into_iter().filter(|s| CALENDAR_BASES.contains(&base_of(s)))
}

pub(super) fn capture(store: &Store, clock: &Clock, events: &[KnowledgeItem]) {
    if events.len() >= QUERY_LIMIT {
        return;
    }
    for source in sources(store) {
        let _ = store.update_checkpoint(&source, None, |old: Option<State>| {
            let mut state = old.filter(|s| s.complete)?;
            let before = events.iter().filter(|item| item.source == source).map(|item| {
                (sha256_hex(item.reference.as_bytes()), Event::new(item.ts, &item.body, &item.title))
            }).collect();
            state.brief = Some(Brief {
                from: clock.day_start, until: clock.day_end, before, edits: BTreeMap::new(), delivered: BTreeSet::new(),
            });
            Some(state)
        });
    }
}

pub(crate) fn lines(store: &Store, clock: &Clock) -> Vec<String> {
    let mut out = Vec::new();
    for source in sources(store) {
        if let Ok(Some(State { brief: Some(brief), .. })) = store.checkpoint(&source) {
            if brief.matches(clock) {
                out.extend(brief.lines());
            }
        }
    }
    out.sort();
    out.into_iter().map(|(_, line)| line).collect()
}

pub(super) fn poll(store: &Store, agent: &AgentConfig, clock: &Clock, out: &mut Vec<Notice>) {
    let quiet = crate::alerts::parse_quiet(&agent.quiet_hours).is_some_and(|window| crate::alerts::in_quiet(clock.minutes, window));
    let mine = |brief: &Brief| agent.morning_brief && brief.matches(clock);
    let changed: Vec<String> = sources(store).filter(|source| {
        let Ok(Some(State { brief: Some(brief), .. })) = store.checkpoint(source) else { return false };
        !mine(&brief) || !(quiet || brief.pending().is_empty())
    }).collect();
    if changed.is_empty() {
        return;
    }
    // All since the brief, also those told before. A second note with the same words would be left out.
    let earlier: usize = sources(store).filter_map(|source| store.checkpoint::<State>(&source).ok()??.brief).filter(mine).map(|b| b.delivered.len()).sum();
    let count = std::cell::Cell::new(0);
    let note = || (count.get() > 0).then(|| {
        let all = earlier + count.get();
        let what = if all == 1 { "change" } else { "changes" };
        ("Calendar update".to_string(), format!("{all} calendar {what} since your morning brief. Open Today to see the details."))
    });
    let told = store.update_checkpoints_telling(&changed, |mut state: State| {
        let b = state.brief.as_mut()?;
        if !mine(b) {
            state.brief = None;
        } else if !quiet {
            let fresh = b.pending();
            count.set(count.get() + fresh.len());
            b.delivered.extend(fresh);
        }
        Some(state)
    }, note);
    match (told, note()) {
        (Ok(()), Some((title, body))) => out.push(Notice { title, body, kind: NoticeKind::Brief }),
        (Err(e), _) => eprintln!("heron: news about the calendar could not be put in the inbox and is tried again: {e:#}"),
        _ => {}
    }
}

#[cfg(test)]
mod tests;
