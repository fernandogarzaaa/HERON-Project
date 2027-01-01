use super::*;
use crate::self_evolution::persist::{bump_scorecard, list_scorecards, scorecard, ScoreField};

const SCHEMA_0_4_1: &str = "cf3290c9efa8af7c";
const SCHEMA_FORMAT_19: &str = "f8c361858b1904ba";
const SNAPSHOT: &str = "heron-before-upgrade-from-v11-";

fn assert_format_11(conn: &Connection) {
    // From the_schema_cannot_change_without_a_new_version at the v0.4.1 tag.
    let fingerprint = crate::util::sha256_hex(shape(conn).join("\n").as_bytes());
    assert_eq!((user_version(conn).unwrap(), &fingerprint[..16]), (11, SCHEMA_0_4_1));
}

fn assert_sealed(conn: &Connection) {
    for (column, table, expected) in [("json", "messages", 2), ("args", "approvals", 1), ("args", "audit", 2), ("payload", "projects", 1)] {
        let sql = format!("SELECT count(*) FROM {table} WHERE substr({column}, 1, 5) = 'enc1:'");
        assert_eq!(conn.query_row(&sql, [], |r| r.get::<_, i64>(0)).unwrap(), expected, "{table}.{column}");
    }
}

fn populated_database(path: &Path) {
    let home = dunce::canonicalize(path.parent().unwrap()).unwrap();
    crate::config::Config { home, ..Default::default() }.enroll_test_vault();
    let mut conn = crate::test_isolation::open_connection(path).unwrap();
    conn.execute_batch(PRAGMAS).unwrap();
    migrate(&mut conn, &STEPS[..11]).unwrap();
    conn.execute_batch(
        "INSERT INTO sessions(id, title, created_at, updated_at) VALUES ('trip', 'Ferry', 100, 100);
         INSERT INTO schedules(name, cron, prompt, next_run, created_at, enabled) VALUES ('Departures', '0 8 * * *', 'Check times', 4102444800, 100, 0);
         INSERT INTO job_runs(schedule_id, name, due_at, started_at, finished_at, status, note) VALUES (1, 'Departures', 100, 101, 102, 'ok', 'On time');",
    )
    .unwrap();

    // Store::open would upgrade the file before we could write the encrypted rows.
    let s = assemble(conn, Some(path.to_path_buf()), Vec::new());
    let project = s.create_project("Island", "Plan a trip").unwrap();
    s.bind_session_project("trip", Some(project.id)).unwrap();
    s.append_message("trip", &Message::user("When is the ferry?")).unwrap();
    s.append_message("trip", &Message::assistant("At seven.")).unwrap();
    s.insert_memory("fact", "Prefers mornings", "", 0.8, "user", None, true, "hash-v1").unwrap();
    s.insert_memory("fact", "Try the catamaran", "", 0.5, "outside", None, false, "hash-v1").unwrap();
    s.upsert_knowledge("mail", "notice", "Timetable", "Leaves at seven", 101).unwrap();
    s.add_task("Renew passport", "", 1, None).unwrap();
    s.record_usage("2026-12-01", "demo", 120, 45).unwrap();
    s.kv_set("deny_rules", r#"["web_fetch:*"]"#).unwrap();
    s.kv_set("tainted:trip", "1").unwrap();
    s.set_channel_ceiling("telegram", "readonly").unwrap();
    s.park_approval("trip", "write_file", r#"{"path":"trip.md"}"#, "Save plan", "Ferry times", "write", true, "desktop").unwrap();
    s.audit("trip", "read_file", "trip.md", "allowed", "ok");
    s.audit_row(&AuditRow { session_id: "trip", tool: "write_file", args: "trip.md", decision: "asked", tainted: true, ..Default::default() });
    assert_format_11(&s.db());
    assert_preserved(&s);
}

fn assert_preserved(s: &Store) {
    assert!(s.integrity().unwrap().is_empty());
    assert_sealed(&s.db());
    assert_eq!(s.load_messages("trip").unwrap(), [Message::user("When is the ferry?"), Message::assistant("At seven.")]);
    let project = s.session_project("trip").unwrap().unwrap();
    assert_eq!(s.project(project).unwrap().unwrap().name, "Island");
    assert_eq!(s.fts_memories_where("mornings", 10, Some(true)).unwrap(), [1]);
    assert_eq!(s.get_memory(1).unwrap().unwrap().content, "Prefers mornings");
    assert_eq!(s.fts_memories_where("catamaran", 10, Some(false)).unwrap(), [2]);
    let outside = s.get_memory(2).unwrap().unwrap();
    assert!(outside.outside && !outside.confirmed);
    assert_eq!(outside.content, "Try the catamaran");
    assert_eq!(s.search_knowledge("timetable", Some("mail"), 10).unwrap()[0].body, "Leaves at seven");
    let tasks = s.list_tasks(None).unwrap();
    assert_eq!(tasks.len(), 1);
    assert_eq!((tasks[0].title.as_str(), tasks[0].priority, tasks[0].status.as_str()), ("Renew passport", 1, "open"));
    let jobs = s.list_schedules().unwrap();
    assert_eq!(jobs.len(), 1);
    assert_eq!((jobs[0].name.as_str(), jobs[0].enabled, jobs[0].next_run), ("Departures", false, Some(4102444800)));
    assert_eq!(s.job_runs(10).unwrap(), [("Departures".to_string(), 100, 101, Some(102), "ok".to_string(), "On time".to_string())]);
    assert_eq!(s.usage_per_model("2026-12-01").unwrap(), [("demo".to_string(), 120, 45, 1)]);
    assert_eq!(s.kv_get("deny_rules").as_deref(), Some(r#"["web_fetch:*"]"#));
    assert_eq!(s.kv_get("tainted:trip").as_deref(), Some("1"));
    assert_eq!(s.channel_ceiling("telegram").unwrap().as_deref(), Some("readonly"));
    let pending = s.pending_approvals().unwrap();
    assert_eq!(pending.len(), 1);
    let card = &pending[0];
    assert_eq!((card.session_id.as_str(), card.tool.as_str(), card.risk.as_str(), card.tainted), ("trip", "write_file", "write", true));
    assert_eq!((card.args.as_str(), card.summary.as_str(), card.detail.as_str()), (r#"{"path":"trip.md"}"#, "Save plan", "Ferry times"));
    assert_eq!(s.verify_audit().unwrap(), (2, None));
    let log = s.audit_log(2).unwrap();
    assert_eq!((log[0].args.as_str(), log[0].tainted), ("trip.md", true));
}

#[test]
fn the_populated_v19_checkpoint_preserves_0_4_1_data() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("heron.db");
    populated_database(&db);
    let mut conn = crate::test_isolation::open_connection(&db).unwrap();
    conn.execute_batch(PRAGMAS).unwrap();
    let start = std::time::Instant::now();
    migrate(&mut conn, &STEPS[..19]).unwrap();
    let elapsed = start.elapsed().as_micros();
    for query in [
        "SELECT count(*) FROM knowledge WHERE sender IS NULL AND dmarc_pass IS NULL",
        "SELECT count(*) FROM job_runs WHERE session_id IS NULL",
        "SELECT count(*) FROM approvals WHERE ask_reason = '' AND status = 'new'",
    ] {
        assert_eq!(conn.query_row(query, [], |row| row.get::<_, i64>(0)).unwrap(), 1, "{query}");
    }
    let fingerprint = crate::util::sha256_hex(shape(&conn).join("\n").as_bytes());
    assert_eq!((user_version(&conn).unwrap(), &fingerprint[..16]), (19, SCHEMA_FORMAT_19));
    let checkpoint = assemble(conn, Some(db.clone()), Vec::new());
    assert_preserved(&checkpoint);
    bump_scorecard(&checkpoint, "itinerary", ScoreField::Uses).unwrap();
    checkpoint.record_spending("2026-12-01", "guide", Some(250_000)).unwrap();
    drop(checkpoint);

    let latest = Store::open(&db).unwrap();
    assert_eq!(latest.schema_version().unwrap(), SCHEMA_VERSION);
    assert_preserved(&latest);
    assert_eq!(scorecard(&latest, "itinerary").unwrap().uses, 1);
    assert_eq!(latest.spending_by_bot("2026-12-01").unwrap(), [("guide".to_string(), 0.25, 0)]);
    let kept = copies(&db, "heron-before-upgrade-from-v19-");
    assert_eq!(kept.len(), 1);
    assert_eq!(peek_user_version(&kept[0]).unwrap(), Some(19));
    eprintln!("Format 11 to 19 migration, microseconds: {elapsed}");
}

const FORMAT_20_COPIES: &str = "heron-before-upgrade-from-v20-";

fn populate_format_20(db: &Path) -> crate::provider_failover::FailoverEvent {
    use crate::{provider_failover, spend_guardrails};
    populated_database(db);
    let mut conn = crate::test_isolation::open_connection(db).unwrap();
    conn.execute_batch(PRAGMAS).unwrap();
    migrate(&mut conn, &STEPS[..20]).unwrap();
    let fingerprint = crate::util::sha256_hex(shape(&conn).join("\n").as_bytes());
    assert_eq!((user_version(&conn).unwrap(), &fingerprint[..16]), (20, "5d43e682b337bdd6"));

    let checkpoint = assemble(conn, Some(db.to_path_buf()), Vec::new());
    let old = checkpoint.insert_memory("fact", "Outdated note", "", 1.0, "user", None, true, "hash-v1").unwrap();
    checkpoint.retire_memory(old).unwrap();
    let event = provider_failover::FailoverEvent {
        from_provider: "primary".into(),
        to_provider: "backup".into(),
        reason_code: "rate_limit".into(),
        ts: 1_796_126_400,
    };
    provider_failover::record_event(&checkpoint, &event).unwrap();
    spend_guardrails::record(&checkpoint, spend_guardrails::UsageEvent {
        bot_id: "guide".into(),
        routine_id: Some("trip".into()),
        provider: event.to_provider.clone(),
        model: "demo".into(),
        input_tokens: 12,
        output_tokens: 5,
        estimated_cost_usd: 0.125,
        status: "ok".into(),
        ts: event.ts,
    }).unwrap();
    event
}

fn assert_format_20_data(store: &Store, event: &crate::provider_failover::FailoverEvent) {
    assert_preserved(store);
    let ranked = store.list_confirmed_memories(&["fact"], 10).unwrap();
    assert_eq!(ranked.iter().map(|m| m.id).collect::<Vec<_>>(), [1]);
    let hops = crate::provider_failover::recent_events(store, 10).unwrap();
    assert_eq!(hops.as_slice(), std::slice::from_ref(event));
    let counts: (i64, i64) = store.db().query_row(
        "SELECT count(*), count(CASE WHEN bot_id='guide' AND routine_id='trip' AND provider='backup' AND model='demo'
         AND input_tokens=12 AND output_tokens=5 AND estimated_cost_usd=0.125 AND status='ok' AND ts=1796126400
         THEN 1 END) FROM spend_events",
        [], |row| Ok((row.get(0)?, row.get(1)?)),
    ).unwrap();
    assert_eq!(counts, (1, 1));
    let usage = crate::spend_guardrails::rollup_utc(store, "2026-12-01").unwrap();
    assert_eq!((usage.calls, usage.tokens, usage.usd), (1, 17, 0.125));
}

#[test]
fn reopening_format_20_preserves_spending_failover_and_memory_rank() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("heron.db");
    let event = populate_format_20(&db);
    let latest = Store::open(&db).unwrap();
    assert_eq!(latest.schema_version().unwrap(), SCHEMA_VERSION);
    assert_eq!(shape(&latest.db()), shape(&Store::in_memory().unwrap().db()));
    assert_format_20_data(&latest, &event);
    drop(latest);
    let kept = copies(&db, FORMAT_20_COPIES);
    assert_eq!(kept.len(), usize::from(SCHEMA_VERSION > 20));
    if let Some(snapshot) = kept.first() {
        assert_eq!(peek_user_version(snapshot).unwrap(), Some(20));
        let saved = assemble(peek_connection(snapshot).unwrap(), Some(db.clone()), Vec::new());
        assert_format_20_data(&saved, &event);
    }
    assert_format_20_data(&Store::open(&db).unwrap(), &event);
    assert_eq!(copies(&db, FORMAT_20_COPIES), kept);
}

fn retry_ranking_with_paid_history() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("heron.db");
    let event = populate_format_20(&db);
    let conn = crate::test_isolation::open_connection(&db).unwrap();
    let clean = shape(&conn);
    conn.execute_batch("CREATE INDEX idx_memories_live_rank ON memories(kind)").unwrap();
    let conflicted = shape(&conn);
    drop(conn);

    let err = Store::open(&db).err().expect("a different index must prevent the upgrade");
    assert!(err.chain().any(|cause| cause.to_string() == "step to data format 21"), "{err:#}");
    let failed = copies(&db, FORMAT_20_COPIES);
    assert_eq!(failed.len(), 1);
    for path in [&db, &failed[0]] {
        let conn = peek_connection(path).unwrap();
        assert_eq!(user_version(&conn).unwrap(), 20);
        assert_eq!(shape(&conn), conflicted);
        assert_format_20_data(&assemble(conn, Some(db.clone()), Vec::new()), &event);
    }

    let conn = crate::test_isolation::open_connection(&db).unwrap();
    conn.execute_batch("DROP INDEX idx_memories_live_rank").unwrap();
    drop(conn);
    let latest = Store::open(&db).unwrap();
    assert_eq!(latest.schema_version().unwrap(), SCHEMA_VERSION);
    assert_eq!(shape(&latest.db()), shape(&Store::in_memory().unwrap().db()));
    assert_format_20_data(&latest, &event);
    drop(latest);
    assert_format_20_data(&Store::open(&db).unwrap(), &event);
    let kept = copies(&db, FORMAT_20_COPIES);
    assert_eq!(kept.len(), 2);
    assert!(kept.contains(&failed[0]));
    for path in &kept {
        let conn = peek_connection(path).unwrap();
        assert_eq!(user_version(&conn).unwrap(), 20);
        let expected = if path == &failed[0] { &conflicted } else { &clean };
        assert_eq!(&shape(&conn), expected);
        assert_format_20_data(&assemble(conn, Some(db.clone()), Vec::new()), &event);
    }
}

#[test]
fn upgrade_preserves_data_and_restores_the_original_snapshot() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("heron.db");
    populated_database(&db);

    let start = std::time::Instant::now();
    let s = Store::open(&db).unwrap();
    let elapsed = start.elapsed().as_micros();
    assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
    assert_eq!(shape(&s.db()), shape(&Store::in_memory().unwrap().db()));
    assert_preserved(&s);
    let kept = copies(&db, SNAPSHOT);
    assert_eq!(kept.len(), 1);
    {
        let old = peek_connection(&kept[0]).unwrap();
        assert_format_11(&old);
        // Open the copy with its original home’s data key and no migrations.
        let original = assemble(old, Some(db.clone()), Vec::new());
        assert_preserved(&original);
    }
    let original = std::fs::read(&kept[0]).unwrap();
    assert!(list_scorecards(&s).unwrap().is_empty());
    bump_scorecard(&s, "itinerary", ScoreField::Uses).unwrap();
    drop(s);

    let reopened = Store::open(&db).unwrap();
    assert_preserved(&reopened);
    assert_eq!(scorecard(&reopened, "itinerary").unwrap().uses, 1);
    assert_eq!(copies(&db, "heron-before-upgrade-"), kept);
    drop(reopened);

    // A newer file can have the right name but belong to a different format.
    let newer = backup_dir(&db).join("heron-before-upgrade-from-v11-zzz.db");
    std::fs::copy(&db, &newer).unwrap();
    assert_eq!(peek_user_version(&newer).unwrap(), Some(SCHEMA_VERSION));
    let selected = find_pre_upgrade_snapshot(&db, 11).expect("original format 11 snapshot");
    assert_eq!(selected, kept[0]);
    let undo = Store::restore(&db, &selected).unwrap().expect("copy of the upgraded database");
    let restored = Store::open(&db).unwrap();
    assert_eq!(restored.schema_version().unwrap(), SCHEMA_VERSION);
    assert_preserved(&restored);
    assert!(list_scorecards(&restored).unwrap().is_empty());
    drop(restored);
    Store::restore(&db, &undo).unwrap();
    assert_eq!(scorecard(&Store::open(&db).unwrap(), "itinerary").unwrap().uses, 1);
    assert_format_11(&peek_connection(&kept[0]).unwrap());
    assert!(std::fs::read(&kept[0]).unwrap() == original, "restoring changed the format 11 backup");
    eprintln!("Format 11 to {SCHEMA_VERSION} open with snapshot, microseconds: {elapsed}");
}

#[test]
fn restoring_twice_keeps_the_higher_cost_and_unpriced_count_per_bot() {
    let dir = tempfile::tempdir().unwrap();
    let cfg = crate::config::Config { home: dunce::canonicalize(dir.path()).unwrap(), ..Default::default() };
    let day = crate::usage::day_key(chrono::Local::now().date_naive());
    let old = Store::open(&dir.path().join("old.db")).unwrap();
    old.kv_set("spending_limits", r#"{"day":1.25}"#).unwrap();
    old.record_spending(&day, "guide", Some(750_000)).unwrap();
    old.record_spending(&day, "scout", Some(250_000)).unwrap();
    old.record_spending(&day, "scout", None).unwrap();
    let snapshot = old.backup(None).unwrap();
    drop(old);

    let live = Store::open(&cfg.db_path()).unwrap();
    live.kv_set("spending_limits", r#"{"day":2.0}"#).unwrap();
    live.record_spending(&day, "guide", Some(250_000)).unwrap();
    live.record_spending(&day, "guide", None).unwrap();
    live.record_spending(&day, "guide", None).unwrap();
    live.record_spending(&day, "scout", Some(500_000)).unwrap();
    live.record_spending("2000-01-01", "expired", Some(500_000)).unwrap();
    drop(live);

    for _ in 0..2 {
        crate::app::restore_keeping_nevers(&cfg, &snapshot).unwrap();
        let restored = Store::open(&cfg.db_path()).unwrap();
        assert_eq!(restored.spending_by_bot("2000-01-01").unwrap(),
                   [("guide".to_string(), 0.75, 2), ("scout".to_string(), 0.5, 1)]);
        assert_eq!(crate::spending::limits(&restored).unwrap().day, Some(1.25));
        assert!(!crate::spending::allows_background(&restored));
    }
}

#[test]
fn restoring_a_format_11_snapshot_keeps_current_restrictions() {
    let dir = tempfile::tempdir().unwrap();
    let cfg = crate::config::Config { home: dunce::canonicalize(dir.path()).unwrap(), ..Default::default() };
    let db = cfg.db_path();
    populated_database(&db);
    let live = Store::open(&db).unwrap();
    let snapshot = find_pre_upgrade_snapshot(&db, 11).unwrap();
    live.kv_set("deny_rules", r#"["write_file:*"]"#).unwrap();
    live.kv_set("spending_limits", r#"{"day":1.25,"month":null,"bots":{}}"#).unwrap();
    let day = crate::usage::day_key(chrono::Local::now().date_naive());
    assert!(crate::spending::allows_background(&live));
    live.record_spending(&day, "guide", Some(1_250_000)).unwrap();
    live.record_spending(&day, "guide", None).unwrap();
    assert!(!crate::spending::allows_background(&live));
    live.kv_set("paused", "1").unwrap();
    live.append_message("trip", &Message::user("Check the return route.")).unwrap();
    drop(live);

    let previous = crate::app::restore_keeping_nevers(&cfg, &snapshot).unwrap().unwrap();
    let restored = Store::open(&db).unwrap();
    assert_eq!(restored.schema_version().unwrap(), SCHEMA_VERSION);
    assert!(restored.integrity().unwrap().is_empty());
    assert_eq!(restored.load_messages("trip").unwrap(), [Message::user("When is the ferry?"), Message::assistant("At seven.")]);
    let mut rules: Vec<String> = serde_json::from_str(&restored.kv_get("deny_rules").unwrap()).unwrap();
    rules.sort();
    assert_eq!(rules, ["web_fetch:*", "write_file:*"]);
    assert_eq!(crate::spending::limits(&restored).unwrap().day, Some(1.25));
    assert_eq!(restored.spending_by_bot(&day).unwrap(), [("guide".to_string(), 1.25, 1)]);
    assert!(!crate::spending::allows_background(&restored));
    assert_eq!(restored.kv_get("paused").as_deref(), Some("1"));
    assert_eq!(restored.channel_ceiling("telegram").unwrap().as_deref(), Some("readonly"));
    assert!(!restored.list_schedules().unwrap()[0].enabled);
    assert_eq!(peek_user_version(&previous).unwrap(), Some(SCHEMA_VERSION));
    assert_format_11(&peek_connection(&snapshot).unwrap());
}

#[test]
fn failure_at_step_19_rolls_back_every_step_and_retry_keeps_both_copies() {
    rollback_and_retry("skill_revisions", 19);
}

#[test]
fn conflicts_during_spending_and_ranking_upgrades_roll_back_and_keep_both_copies() {
    rollback_and_retry("spend_events", 20);
    if SCHEMA_VERSION >= 21 {
        rollback_and_retry("idx_memories_live_rank", 21);
        retry_ranking_with_paid_history();
    }
}

fn rollback_and_retry(table: &str, step: usize) {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("heron.db");
    populated_database(&db);
    let conn = crate::test_isolation::open_connection(&db).unwrap();
    conn.execute_batch(&format!("CREATE TABLE {table}(id TEXT PRIMARY KEY);")).unwrap();
    let before = shape(&conn);
    drop(conn);

    let err = Store::open(&db).err().expect("the conflicting table must prevent the upgrade");
    assert!(err.chain().any(|cause| cause.to_string() == format!("step to data format {step}")), "{err:#}");
    let kept = copies(&db, SNAPSHOT);
    assert_eq!(kept.len(), 1);
    for path in [&db, &kept[0]] {
        let conn = peek_connection(path).unwrap();
        assert_eq!(user_version(&conn).unwrap(), 11);
        assert_eq!(shape(&conn), before);
        assert_preserved(&assemble(conn, Some(db.clone()), Vec::new()));
    }

    let conn = crate::test_isolation::open_connection(&db).unwrap();
    conn.execute_batch(&format!("DROP TABLE {table};")).unwrap();
    assert_format_11(&conn);
    drop(conn);
    let s = Store::open(&db).unwrap();
    assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
    assert_eq!(shape(&s.db()), shape(&Store::in_memory().unwrap().db()));
    assert_preserved(&s);
    let snapshots = copies(&db, SNAPSHOT);
    assert_eq!(snapshots.len(), 2);
    assert_eq!(shape(&peek_connection(&kept[0]).unwrap()), before);
    let retry = snapshots.into_iter().find(|path| path != &kept[0]).unwrap();
    assert_format_11(&peek_connection(&retry).unwrap());
}
