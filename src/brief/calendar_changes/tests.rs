use super::*;
use crate::brief::due_notices;

fn clock() -> Clock {
    Clock { now: 8 * 3600, day_start: 0, day_end: 86_400, day: "1970-01-01".into(), minutes: 480 }
}

fn config() -> AgentConfig {
    AgentConfig { morning_brief: true, morning_brief_at: "08:00".into(), quiet_hours: String::new(), ..AgentConfig::default() }
}

fn row(reference: &str, title: &str, hour: i64) -> Row {
    (reference.into(), title.into(), "When: 10:00\nWhere: Confidential room\nNotes: private agenda".into(), hour * 3600)
}

fn snapshot(store: &Store, rows: &[Row]) {
    save(store, "calendar_local", rows, true, false, None).unwrap();
}

#[test]
fn calendar_changes_compare_each_occurrence_with_the_brief_not_the_previous_refresh() {
    let db = Store::in_memory().unwrap();
    let mut now = clock();
    let old = [row("tuesday-1", "Team", 9), row("tuesday-2", "Team", 177), row("id-3", "Lunch", 12)];
    snapshot(&db, &old);
    assert!(lines(&db, &now).is_empty());
    assert_eq!(due_notices(&db, &config(), &now, false).len(), 1);
    let new = [row("tuesday-1", "Team", 10), old[1].clone(), row("id-4", "Call", 14)];
    snapshot(&db, &new);
    let changes = lines(&db, &now);
    assert_eq!(changes.len(), 3);
    assert!(changes[0].contains("Moved") && changes[0].contains("Team") && changes[0].contains("UTC"));
    assert!(changes[1].contains("Canceled") && changes[1].contains("Lunch"));
    assert!(changes[2].contains("Added") && changes[2].contains("Call"));
    let mut quiet = config();
    quiet.quiet_hours = "22:00-09:00".into();
    assert!(due_notices(&db, &quiet, &now, false).is_empty());
    now.minutes = 540;
    assert!(due_notices(&db, &quiet, &now, true).is_empty());
    let notices = due_notices(&db, &quiet, &now, false);
    assert_eq!(notices.len(), 1);
    assert!(!notices[0].body.contains("Team"));
    snapshot(&db, &new);
    assert_eq!(lines(&db, &now), changes);
    assert!(due_notices(&db, &quiet, &now, false).is_empty());
    snapshot(&db, &old);
    assert!(lines(&db, &now).is_empty());
    let raw = db.kv_get("source-sync:calendar_local").unwrap();
    for private in ["Confidential room", "private agenda", "tuesday-1", "tuesday-2"] {
        assert!(!raw.contains(private));
    }
}

#[test]
fn calendar_changes_rebuild_stale_or_unreliable_sources_without_phantom_cancellations() {
    let db = Store::in_memory().unwrap();
    let old = [row("A", "One", 11)];
    snapshot(&db, &old);
    due_notices(&db, &config(), &clock(), false);
    save(&db, "calendar_local", &[], false, false, None).unwrap();
    assert!(lines(&db, &clock()).is_empty());
    save(&db, "calendar_local", &[row("A", "One", 12)], true, true, None).unwrap();
    snapshot(&db, &[row("A", "One", 12)]);
    assert!(lines(&db, &clock()).is_empty());
    assert!(due_notices(&db, &config(), &clock(), false).is_empty());
    snapshot(&db, &[row("A", "One", 36)]);
    assert_eq!(lines(&db, &clock()).len(), 1);
    assert!(lines(&db, &clock())[0].contains("Moved"));
    db.clear_knowledge("calendar_local").unwrap();
    assert!(lines(&db, &clock()).is_empty());
    assert!(db.kv_get("source-sync:calendar_local").is_none());
    snapshot(&db, &old);
    assert!(lines(&db, &clock()).is_empty());
}

#[test]
fn a_second_update_with_as_many_changes_says_something_new() {
    let db = Store::in_memory().unwrap();
    snapshot(&db, &[]);
    due_notices(&db, &config(), &clock(), false);
    snapshot(&db, &[row("A", "One", 11)]);
    let first = due_notices(&db, &config(), &clock(), false).remove(0).body;
    snapshot(&db, &[row("A", "One", 11), row("B", "Two", 13)]);
    let second = due_notices(&db, &config(), &clock(), false).remove(0).body;
    assert!(first.starts_with("1 calendar change since") && second.starts_with("2 calendar changes since"), "{first} {second}");
}

#[test]
fn calendar_changes_empty_calendar_and_all_day_edits_expire_with_the_brief() {
    let db = Store::in_memory().unwrap();
    snapshot(&db, &[]);
    due_notices(&db, &config(), &clock(), false);
    let mut added = row("A", "Day off", 0);
    added.2 = "When: 1970-01-01 (all day)".into();
    snapshot(&db, &[added]);
    assert!(lines(&db, &clock())[0].contains("all day"));
    let tomorrow = Clock { day_start: 86_400, day_end: 172_800, day: "1970-01-02".into(), ..clock() };
    assert!(lines(&db, &tomorrow).is_empty());
    due_notices(&db, &AgentConfig::default(), &tomorrow, false);
    assert!(!db.kv_get("source-sync:calendar_local").unwrap().contains("Day off"));
}
