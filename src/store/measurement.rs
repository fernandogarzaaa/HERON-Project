use super::{MemoryItem, Store};
use crate::agent::{null_sink, RunFrame, RUN};
use crate::llm::{Message, Usage};
use crate::self_evolution::{persist, timeline, MemoryProposal, ProposalStatus, SkillProposal};
use crate::trace;
use anyhow::Result;
use serde_json::json;
use std::time::Instant;

const CORE: &[&str] = &["profile", "preference", "workflow"];

const WARMUPS: usize = 8;
const SAMPLES: usize = 41;

fn measure<T>(
    metric: &str,
    rows: usize,
    mut run: impl FnMut() -> Result<Vec<T>>,
    valid: impl Fn(&[T]) -> bool,
) -> Result<()> {
    let mut ns = Vec::with_capacity(SAMPLES);
    for i in 0..WARMUPS + SAMPLES {
        let start = Instant::now();
        let result = run()?;
        let elapsed = start.elapsed().as_nanos();
        assert_eq!(result.len(), rows, "{metric} read {i}");
        assert!(valid(&result), "{metric} read {i} returned incorrect rows");
        if i >= WARMUPS {
            ns.push(elapsed);
        }
    }
    ns.sort_unstable();
    println!("{}", json!({
        "metric": metric, "warmups": WARMUPS, "samples": SAMPLES, "rows": rows, "errors": 0,
        "min_ns": ns[0], "median_ns": ns[SAMPLES / 2],
        "p95_ns": ns[(95 * SAMPLES).div_ceil(100) - 1], "max_ns": ns[SAMPLES - 1],
    }));
    Ok(())
}

fn explain(store: &Store, probe: &str, sql: &str, params: impl rusqlite::Params) -> Result<()> {
    let db = store.read();
    let mut stmt = db.prepare(&format!("EXPLAIN QUERY PLAN {sql}"))?;
    let rows = stmt.query_map(params, |row| row.get::<_, String>(3))?;
    let plan = rows.collect::<rusqlite::Result<Vec<_>>>()?;
    println!("{}", json!({"probe": probe, "plan": plan}));
    if probe.starts_with("memory.") {
        let indexed = super::user_version(&db)? >= 21;
        assert_eq!(plan.iter().any(|line| line.contains("idx_memories_live_rank")), indexed, "{probe}: {plan:?}");
        if indexed {
            assert!(!plan.iter().any(|line| line.contains("TEMP B-TREE")), "{probe}: {plan:?}");
        }
    }
    Ok(())
}

fn note(id: i64) -> String {
    format!("File the receipts for project {id} in the monthly report and review them each Friday.")
}

fn seed_history(store: &Store) -> Result<()> {
    store.db().execute_batch("BEGIN")?;
    let kinds = ["profile", "preference", "workflow", "fact"];
    for id in 1..=12_000 {
        let text = note(id);
        let embedding: Vec<u8> = crate::memory::local_embed(&text).into_iter().flat_map(f32::to_le_bytes).collect();
        let confirmed = !matches!(id % 5, 1 | 2);
        let source = if confirmed { "user" } else { "outside" };
        let kind = kinds[(id % 4) as usize];
        let saved = store.insert_memory(kind, &text, "reports", (id % 11) as f64 / 10.0, source, Some(&embedding), confirmed, crate::embed::HASH_TAG)?;
        assert_eq!(saved, id);
    }
    store.db().execute_batch(
        r#"UPDATE memories SET created_at=1750000000+id*900, updated_at=1750000000+id*900,
              invalid_at=CASE WHEN id%13=0 AND id<=10400 THEN 1761000000 END;
           INSERT INTO evolution_signals(id,kind,location,summary,context_hash,count,first_seen,last_seen,version,"commit",origin_tainted)
           SELECT printf('%032x',id),'Limitation','read_file','Missing report '||id,printf('%064x',id),
                  3,1761000000+id,1761000000+id*7200,'fixture','local',0 FROM memories WHERE id<=500;"#,
    )?;

    for n in 1..=6_000 {
        let created_at = 1_761_000_000 + n * 600;
        let pending = n > 5_960;
        let a = 5 * ((n - 1) % 2_000 + 400) + 1;
        let members = [a, a + 1].map(|id| json!({
            "id": id, "content": note(id), "source": "outside", "outside": true, "confirmed": false,
        }));
        persist::insert_memory_proposal(store, &MemoryProposal {
            id: format!("1{n:031x}"), kind: "cluster".into(),
            status: if pending { ProposalStatus::Pending } else { ProposalStatus::Rejected },
            valid_until: None,
            memory_ids: vec![a, a + 1], summary: "Two waiting memories look related.".into(),
            detail: json!({"keep_id": a, "members": members, "never_auto_confirm": true, "outside": true}),
            origin_tainted: true, outside: true, created_at, decided_at: if pending { 0 } else { created_at + 60 },
        })?;
    }
    for n in 1..=3_500 {
        let created_at = 1_761_100_000 + n * 1000;
        let pending = n > 3_460;
        let signal = (n - 1) % 500 + 1;
        let body = format!("For report {signal}, check the date and the project folder before reading the file. Ask before making any changes.");
        persist::insert_skill_proposal(store, &SkillProposal {
            id: format!("2{n:031x}"), kind: "skill".into(),
            status: if pending { ProposalStatus::Pending } else { ProposalStatus::Rejected },
            name: format!("check-report-{signal}"), title: format!("Check report {signal}"),
            diff: crate::self_evolution::unified_diff("", &body), body, previous_body: String::new(),
            signal_ids: vec![format!("{signal:032x}")], origin_tainted: false, created_at,
            decided_at: if pending { 0 } else { created_at + 60 },
        })?;
    }
    store.db().execute_batch("COMMIT")?;
    Ok(())
}

fn seed_traces(store: &Store) -> Result<()> {
    let session = "reports-2026";
    store.db().execute(
        "INSERT INTO sessions(id,title,created_at,updated_at,origin) VALUES (?,'Review the monthly reports',1764600000,1764600000,'user')",
        [session],
    )?;
    let workspace = store.directory().unwrap();
    let usage = Usage { prompt_tokens: 640, completion_tokens: 54, ..Default::default() };
    for n in 1..=200 {
        let id = format!("turn:report-{n:03}");
        let frame = RunFrame::new(id.clone(), workspace.into(), store.clone(), null_sink());
        trace::begin_run(store, &id);
        RUN.sync_scope(frame.into(), || {
            let call = trace::begin_model(store, session, "example", "local").unwrap();
            trace::end_model(store, &call, true, &usage, 175, None);
            trace::note_policy(store, session, "read_file", "allowed", false, "monthly report");
            trace::begin_tool(store, session, "c1", "read_file", r#"{"path":"report.md"}"#, false);
            trace::end_tool(store, "c1", "read_file", true, "Receipts ready for review.", false);
        });
        trace::end_run(store, &id, "done");
    }
    let newest = trace::get(store, "turn:report-200")?.unwrap();
    assert!(newest.steps.iter().any(|step| step.kind == "tool_result" && step.status == "ok"));
    Ok(())
}

fn ordered(items: &[MemoryItem], first: i64) -> bool {
    items[0].id == first
        && items.iter().all(|m| m.id > 10_400 || m.id % 13 != 0)
        && items.windows(2).all(|w| (w[0].importance, w[0].updated_at) > (w[1].importance, w[1].updated_at))
}

fn benchmark_store(path: &std::path::Path, schema: i64) -> Result<Store> {
    if schema == super::SCHEMA_VERSION {
        return Store::open(path);
    }
    assert!(matches!(schema, 19 | 20));
    let mut conn = crate::test_isolation::open_connection(path)?;
    conn.execute_batch(super::PRAGMAS)?;
    super::migrate(&mut conn, &super::STEPS[..schema as usize])?;
    let readers = super::open_file_readers(path, &conn);
    Ok(super::assemble(conn, Some(path.to_owned()), readers))
}

#[test]
fn v19_workloads() -> Result<()> {
    let (seed_schema, schema) = match std::env::var("HERON_MEASURE_STORE").as_deref() {
        Ok("19") => (19, 19),
        Ok("20") => (20, 20),
        Ok("1") => (19, super::SCHEMA_VERSION),
        Ok("20-1") => (20, super::SCHEMA_VERSION),
        Err(std::env::VarError::NotPresent) => return Ok(()),
        _ => anyhow::bail!("HERON_MEASURE_STORE expects 19, 20, 1 or 20-1"),
    };
    assert_eq!(std::env::var("HERON_TEST_ISOLATION").as_deref(), Ok("1"));
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("store.db");
    let store = benchmark_store(&path, seed_schema)?;
    assert_eq!(store.schema_version()?, seed_schema);
    seed_history(&store)?;
    seed_traces(&store)?;
    let conversation = store.create_session("Reports", "web")?;
    for id in 1..=512 {
        store.append_message(&conversation, &Message::user(note(id)))?;
    }
    drop(store);

    let opened = Instant::now();
    let store = benchmark_store(&path, schema)?;
    let open_us = opened.elapsed().as_micros();
    let bytes: i64 = store.read().query_row(
        "SELECT page_count * page_size FROM pragma_page_count, pragma_page_size", [], |row| row.get(0),
    )?;
    assert_eq!(store.memory_count(), 11_200);
    assert_eq!(store.schema_version()?, schema);
    let snapshot = super::find_pre_upgrade_snapshot(&path, seed_schema);
    assert_eq!(snapshot.is_some(), seed_schema < schema);
    println!("\n{}", json!({
        "fixture": "v19_workloads", "seed_schema": seed_schema, "schema": schema, "sqlite": rusqlite::version(),
        "snapshot": snapshot.is_some(), "production_open": schema == super::SCHEMA_VERSION,
        "readers": store.reader_pool_len(), "bytes": bytes, "open_us": open_us, "debug": cfg!(debug_assertions),
    }));

    measure("conversation.load_512", 512, || store.load_messages(&conversation),
        |v| v.iter().enumerate().all(|(n, m)| m.text() == note(n as i64 + 1)))?;
    let mut live: Vec<i64> = (1..=12_000).filter(|id| *id > 10_400 || id % 13 != 0).collect();
    live.sort_unstable_by_key(|&id| std::cmp::Reverse((id % 11, id)));
    let core_ids: Vec<_> = live.iter().copied().filter(|id| !matches!(id % 5, 1 | 2) && id % 4 != 3).take(40).collect();
    let waiting_ids: Vec<_> = live.iter().copied().filter(|id| matches!(id % 5, 1 | 2)).take(200).collect();
    let matches_ids = |rows: &[MemoryItem], ids: &[i64]| rows.iter().map(|m| m.id).eq(ids.iter().copied());
    measure("memory.confirmed_40", 40, || store.list_confirmed_memories(CORE, 40), |v| {
        ordered(v, 12_000) && matches_ids(v, &core_ids) && v.iter().all(|m| m.confirmed && CORE.contains(&m.kind.as_str()))
    })?;
    measure("memory.waiting_200", 200, || store.list_memories_filtered(None, Some(false), Some(200)),
        |v| ordered(v, 11_967) && matches_ids(v, &waiting_ids) && v.iter().all(|m| !m.confirmed))?;
    measure("memory.list_500", 500, || store.list_memories(None, 500), |v| ordered(v, 12_000) && matches_ids(v, &live[..500]))?;
    measure("memory.spelling_3000", 3000, || store.list_memories_filtered(None, None, Some(3000)), |v| ordered(v, 12_000) && matches_ids(v, &live[..3000]))?;

    measure("evolution.memory_proposals", 6000, || persist::list_memory_proposals(&store), |v| {
        v[0].detail["keep_id"] == 11996 && v.windows(2).all(|w| w[0].created_at > w[1].created_at)
    })?;
    measure("evolution.skill_proposals", 3500, || persist::list_skill_proposals(&store), |v| {
        v[0].name == "check-report-500" && v.windows(2).all(|w| w[0].created_at > w[1].created_at)
    })?;
    measure("evolution.pending_memory_ids", 80, || persist::pending_memory_ids(&store),
        |v| v.iter().copied().eq((2360_i64..2400).flat_map(|n| [5 * n + 1, 5 * n + 2])))?;
    let names: Vec<_> = (461..=500).rev().map(|n| format!("check-report-{n}")).collect();
    measure("evolution.pending_skill_names", 40, || persist::pending_skill_names(&store), |v| v == names.as_slice())?;
    measure("evolution.timeline", 10_200, || timeline::list(&store), |v| {
        v[0].kind == "memory_proposal" && v.windows(2).all(|w| w[0].at > w[1].at || w[0].at == w[1].at && w[0].id < w[1].id)
    })?;
    measure("trace.list", 200, || trace::list(&store), |v| {
        v.iter().enumerate().all(|(i, r)| r["id"] == format!("turn:report-{:03}", 200 - i)
            && r["status"] == "done" && r["step_count"] == 5 && r["span_count"] == 4 && r["output_tokens"] == 54)
    })?;

    let core = super::memory::confirmed_sql(CORE.len(), 40);
    let page = super::memory::page_sql(Some(500));
    explain(&store, "memory.confirmed_40", &core, rusqlite::params_from_iter(CORE))?;
    explain(&store, "memory.list_500", &page, rusqlite::params![None::<&str>, None::<i64>, 500])?;
    explain(&store, "memory.waiting_200", &page, rusqlite::params![None::<&str>, 0, 200])?;
    explain(&store, "memory.spelling_3000", &page, rusqlite::params![None::<&str>, None::<i64>, 3000])?;
    explain(&store, "evolution.memory_proposals", "SELECT id, kind, status, memory_ids, summary, detail, origin_tainted, outside, created_at, decided_at FROM memory_proposals ORDER BY created_at DESC, id", [])?;
    explain(&store, "evolution.skill_proposals", "SELECT id, kind, status, name, title, body, diff, previous_body, signal_ids, origin_tainted, created_at, decided_at FROM skill_proposals ORDER BY created_at DESC, id", [])?;
    explain(&store, "evolution.pending_skill_names", "SELECT name, created_at, id FROM skill_proposals WHERE status=? ORDER BY created_at DESC, id", [ProposalStatus::Pending.as_str()])?;
    explain(&store, "evolution.timeline_skills", "SELECT id, name, status, title, diff, origin_tainted, created_at FROM skill_proposals", [])?;
    explain(&store, "trace.lookup", "SELECT v FROM kv WHERE k=?", ["trace:turn:report-200"])?;
    explain(&store, "conversation.load_512", "SELECT json FROM messages WHERE session_id=? ORDER BY id", [&conversation])?;
    let session = store.create_session("Append", "web")?;
    let message = Message::assistant(note(7));
    measure("conversation.append", 1, || {
        store.append_message(&session, &message)?;
        Ok(vec![()])
    }, |_| true)?;

    let content = note(12_001);
    let vector: Vec<u8> = crate::memory::local_embed(&content).into_iter().flat_map(f32::to_le_bytes).collect();
    let mut last = 12_000;
    measure("memory.insert", 1, || {
        last += 1;
        let id = store.insert_memory("profile", &content, "work", 0.7, "user", Some(&vector), true, crate::embed::HASH_TAG)?;
        Ok(vec![id == last])
    }, |v| v[0])?;
    drop(store);
    let reopened = benchmark_store(&path, schema)?;
    assert_eq!(reopened.memory_count(), 11_200 + (WARMUPS + SAMPLES) as i64);
    assert_eq!(reopened.get_memory(last)?.unwrap().content, content);
    let persisted = reopened.load_messages(&session)?;
    assert_eq!(persisted.len(), WARMUPS + SAMPLES);
    assert!(persisted.iter().all(|m| m.text() == message.text()));
    Ok(())
}

#[test]
fn existing_wrong_index_cannot_mark_the_rank_upgrade_complete() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("library.db");
    let mut db = crate::test_isolation::open_connection(&path)?;
    db.execute_batch(super::PRAGMAS)?;
    super::migrate(&mut db, &super::STEPS[..20])?;
    db.execute_batch("CREATE INDEX idx_memories_live_rank ON memories(kind)")?;
    let error = super::migrate(&mut db, super::STEPS).unwrap_err();
    assert_eq!(error.to_string(), "step to data format 21");
    assert_eq!(super::user_version(&db)?, 20);
    let column: String = db.query_row("SELECT name FROM pragma_index_info('idx_memories_live_rank')", [], |row| row.get(0))?;
    assert_eq!(column, "kind");

    db.execute_batch("DROP INDEX idx_memories_live_rank")?;
    super::migrate(&mut db, super::STEPS)?;
    assert_eq!(super::user_version(&db)?, super::SCHEMA_VERSION);
    let indexed: i64 = db.query_row(
        "SELECT count(*) FROM pragma_index_list('memories') WHERE name='idx_memories_live_rank' AND partial=1",
        [], |row| row.get(0),
    )?;
    assert_eq!(indexed, 1);
    let generation = || db.query_row("PRAGMA schema_version", [], |row| row.get::<_, i64>(0));
    let before = generation()?;
    super::STEPS[20](&db)?;
    assert_eq!(generation()?, before);
    Ok(())
}

#[test]
fn format_20_preserves_live_ranks_through_revision_confirmation_and_reopen() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("library.db");
    let old = benchmark_store(&path, 20)?;
    let original = old.insert_memory("profile", "Original", "", 0.9, "user", None, true, crate::embed::HASH_TAG)?;
    let waiting = old.insert_memory("workflow", "Waiting", "", 0.8, "outside", None, false, crate::embed::HASH_TAG)?;
    let other = old.insert_memory("profile", "Other", "", 0.6, "user", None, true, crate::embed::HASH_TAG)?;
    let revised = old.replace_memory(original, "profile", "Revised", "", 0.5, "documents", None, true, crate::embed::HASH_TAG)?;
    let confirmed = |store: &Store| -> Result<Vec<i64>> {
        Ok(store.list_confirmed_memories(CORE, 2)?.into_iter().map(|m| m.id).collect())
    };
    assert_eq!(confirmed(&old)?, [other, revised]);
    drop(old);

    let store = Store::open(&path)?;
    assert_eq!(store.schema_version()?, super::SCHEMA_VERSION);
    assert_eq!(confirmed(&store)?, [other, revised]);
    assert_eq!(store.list_memories(None, 1)?[0].id, waiting);
    assert!(store.confirm_memory(waiting)?);
    assert_eq!(confirmed(&store)?, [waiting, other]);
    assert_eq!(store.delete_memories_by_source("documents")?, 1);
    assert_eq!(confirmed(&store)?, [original, waiting]);
    store.retire_memory(original)?;
    assert_eq!(confirmed(&store)?, [waiting, other]);
    drop(store);

    let reopened = Store::open(&path)?;
    assert_eq!(confirmed(&reopened)?, [waiting, other]);
    assert!(reopened.list_memories_filtered(None, Some(false), None)?.is_empty());
    Ok(())
}

#[test]
fn ranked_reads_keep_the_earlier_deadline_before_and_after_upgrade() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("linked.db");
    let old = benchmark_store(&path, 19)?;
    let add = |text, rank, confirmed| old.insert_memory("profile", text, "", rank, "user", None, confirmed, "");
    let target = add("Main office", 0.7, true)?;
    let early = add("North office", 0.9, false)?;
    let late = add("South office", 0.8, false)?;
    let waiting = add("Volunteer day", 0.3, false)?;
    let keep = add("Opening hours", 0.1, true)?;
    let end = crate::util::now_ts() + 7200;
    for (id, until) in [(early, end - 3600), (late, end + 3600)] {
        old.set_correction(id, target)?;
        old.kv_set(&format!("memory_until:{id}"), &until.to_string())?;
    }
    let deadline = format!("memory_until:{target}");
    old.kv_set(&deadline, &end.to_string())?;
    let rows = |page: Vec<MemoryItem>| page.into_iter().map(|m| (m.id, m.valid_until)).collect::<Vec<_>>();
    let check = |store: &Store| -> Result<()> {
        let expected = [(early, Some(end - 3600)), (late, Some(end))];
        assert_eq!(rows(store.list_memories(None, 2)?), expected);
        assert_eq!(rows(store.list_memories_filtered(None, Some(false), Some(2))?), expected);
        for limit in [Some(500), None] {
            let all = store.list_memories_filtered(None, Some(false), limit)?;
            assert_eq!(&rows(all)[..2], &expected);
        }
        assert_eq!(store.get_memory(late)?.unwrap().valid_until, Some(end));
        assert_eq!(rows(store.list_confirmed_memories(CORE, 1)?), [(target, Some(end))]);
        Ok(())
    };
    check(&old)?;
    drop(old);
    let store = Store::open(&path)?;
    check(&store)?;
    store.kv_set(&deadline, "1")?;
    assert_eq!(rows(store.list_memories(None, 2)?), [(waiting, None), (keep, None)]);
    assert_eq!(rows(store.list_confirmed_memories(CORE, 1)?), [(keep, None)]);
    assert_eq!(rows(store.expired_memories()?), [(target, Some(1))]);
    store.kv_delete(&deadline)?;
    assert_eq!(rows(store.list_memories(None, 2)?), [(early, Some(end - 3600)), (late, Some(end + 3600))]);
    Ok(())
}

#[test]
fn waiting_pages_check_link_identity_even_without_deadlines() -> Result<()> {
    let store = Store::in_memory()?;
    let target = store.insert_memory("fact", "Office", "", 0.8, "user", None, true, "")?;
    let linked = store.insert_memory("fact", "North", "", 0.9, "email", None, false, "")?;
    let other = store.insert_memory("fact", "South", "", 0.2, "email", None, false, "")?;
    let page = || -> Result<Vec<i64>> {
        Ok(store.list_memories_filtered(None, Some(false), Some(1))?.into_iter().map(|m| m.id).collect())
    };
    store.kv_set(&format!("memory_summary:{linked}"), "1")?;
    assert_eq!(page()?, [linked]);
    store.kv_set(&format!("corrects:{linked}"), &format!("{target}:0:0"))?;
    assert_eq!(page()?, [other]);
    assert!(store.get_memory(linked)?.is_none());
    store.set_correction(linked, target)?;
    assert_eq!(page()?, [linked]);
    assert_eq!(store.correction_of(linked)?.unwrap().id, target);
    Ok(())
}

#[test]
fn ranked_reads_refresh_revisions_and_report_invalid_metadata() -> Result<()> {
    let store = Store::in_memory()?;
    let id = store.insert_memory("profile", "Office", "", 0.8, "user", None, true, "")?;
    let key = format!("memory_revision:{id}");
    let read = || -> Result<MemoryItem> { Ok(store.list_confirmed_memories(CORE, 1)?.remove(0)) };
    let initial = read()?;
    store.kv_set(&key, "second")?;
    let revised = read()?;
    assert_ne!(revised.revision(), initial.revision());
    store.kv_set(&key, "second:renewed")?;
    let renewed = read()?;
    assert_eq!(renewed.revision(), revised.revision());
    assert_ne!(renewed.policy_revision(), revised.policy_revision());
    assert_eq!(store.list_memories(None, 1)?[0].policy_revision(), renewed.policy_revision());
    store.db().execute("UPDATE kv SET v=X'FF' WHERE k=?1", [key.as_str()])?;
    assert!(store.list_confirmed_memories(CORE, 200).is_err());
    assert!(store.list_memories(None, 200).is_err());
    let error = read().unwrap_err();
    assert!(matches!(error.downcast_ref::<rusqlite::Error>(),
        Some(rusqlite::Error::InvalidColumnType(_, _, rusqlite::types::Type::Blob))));
    store.kv_delete(&key)?;
    assert_eq!(read()?.policy_revision(), initial.policy_revision());
    Ok(())
}

#[tokio::test]
async fn a_search_never_mixes_two_versions_of_the_same_library() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let store = Store::open(&dir.path().join("search.db"))?;
    let memory = crate::memory::Memory::new(store.clone(), None);
    assert!(store.reader_pool_len() > 1);
    for n in 1..=12 {
        store.insert_memory("fact", &format!("Quartz {n}"), "before", 0.5, "user", None, true, "")?;
    }
    let reader = &store.pool.readers[0];
    {
        let pinned = reader.lock().unwrap();
        pinned.execute_batch("BEGIN")?;
        let tags: String = pinned.query_row("SELECT tags FROM memories LIMIT 1", [], |r| r.get(0))?;
        assert_eq!(tags, "before");
    }
    store.db().execute("UPDATE memories SET tags='after'", [])?;
    let results = memory.search("quartz", 12).await;
    reader.lock().unwrap().execute_batch("ROLLBACK")?;
    let rows = results?;
    assert_eq!(rows.len(), 12);
    assert!(rows.iter().all(|m| m.tags == rows[0].tags), "One search mixed two committed versions");
    let fresh = memory.search("quartz", 12).await?;
    assert_eq!(fresh.len(), 12);
    assert!(fresh.iter().all(|m| m.tags == "after"));
    Ok(())
}

#[tokio::test]
async fn ranking_keeps_tied_votes_and_rechecks_changed_candidates() -> Result<()> {
    let store = Store::in_memory()?;
    let memory = crate::memory::Memory::new(store.clone(), None);
    let insert = |content, embedding| {
        let bytes: Vec<u8> = crate::memory::local_embed(embedding).into_iter().flat_map(f32::to_le_bytes).collect();
        store.insert_memory("fact", content, "", 0.5, "user", Some(&bytes), true, crate::embed::HASH_TAG)
    };
    let short = insert("Quartz", "quartz reference")?;
    let long = insert("Quartz reference", "quartz")?;
    store.db().execute("UPDATE memories SET updated_at=1", [])?;
    let rows = memory.search_filtered("quartz", 2, Some(true)).await?;
    assert_eq!(rows.iter().map(|m| m.id).collect::<Vec<_>>(), [short, long]);
    assert!(rows.iter().all(|m| m.matched == ["words", "likeness"]));
    assert!(rows[0].score.is_some());
    assert_eq!(rows[0].score, rows[1].score);

    store.db().execute("UPDATE memories SET confirmed=0 WHERE id=?", [short])?;
    let rows = memory.search_filtered("quartz", 2, Some(true)).await?;
    assert_eq!(rows.iter().map(|m| m.id).collect::<Vec<_>>(), [long]);
    store.db().execute("INSERT OR REPLACE INTO kv(k,v) VALUES('memory_revision:' || ?1, X'FF')", [short])?;
    let error = memory.search_filtered("quartz", 2, Some(true)).await.unwrap_err();
    assert!(matches!(error.downcast_ref::<rusqlite::Error>(),
        Some(rusqlite::Error::InvalidColumnType(_, _, rusqlite::types::Type::Blob))));
    store.db().execute("UPDATE memories SET invalid_at=1 WHERE id=?", [short])?;
    let visible = memory.search_filtered("quartz", 2, Some(true)).await?;
    assert_eq!(visible.iter().map(|m| m.id).collect::<Vec<_>>(), [long]);
    Ok(())
}

#[test]
fn answer_sources_stay_confirmed_and_revision_checked_when_search_also_shows_waiting_rows() -> Result<()> {
    let store = Store::in_memory()?;
    let mut facts = Vec::new();
    let mut expected = Vec::new();
    for n in 0..60 {
        let confirmed = n % 3 != 0;
        let id = store.insert_memory("fact", &note(n), "", 0.5, "user", None, confirmed, "")?;
        let memory = store.get_memory(id)?.unwrap();
        facts.push(super::answer_context::Supplied::from(&memory));
        if confirmed && n >= 6 {
            expected.push(id);
        }
        match n {
            1 => { store.db().execute("UPDATE memories SET invalid_at=1 WHERE id=?", [id])?; }
            2 => { store.kv_set(&format!("memory_until:{id}"), "1")?; }
            4 => { store.db().execute("UPDATE memories SET content='Edited' WHERE id=?", [id])?; }
            5 => { store.db().execute("UPDATE memories SET confirmed=0 WHERE id=?", [id])?; }
            _ => {}
        }
    }
    let visible = store.supplied_facts(&facts)?;
    assert_eq!(visible.iter().map(|m| m.id).collect::<Vec<_>>(), expected);
    assert!(visible.iter().all(|m| m.confirmed));
    assert!(store.supplied_facts(&facts[..6])?.is_empty());
    assert!(store.supplied_facts(&[])?.is_empty());
    assert_eq!(store.list_memories_filtered(None, Some(false), Some(100))?.len(), 21);
    Ok(())
}

#[test]
fn short_reads_agree_with_full_pages_without_repeating_metadata_checks() -> Result<()> {
    let store = Store::in_memory()?;
    let id = store.insert_memory("profile", "Desk position", "", 0.8, "user", None, true, "")?;
    let deadline = crate::util::now_ts() + 3600;
    store.kv_set(&format!("memory_until:{id}"), &deadline.to_string())?;
    store.kv_set(&format!("memory_revision:{id}"), "revised")?;
    let read = |limit| -> Result<(i64, Option<i64>, String, i32)> {
        let db = store.read();
        let mut st = db.prepare(&super::memory::confirmed_sql(CORE.len(), limit))?;
        let mut rows = st.query_map(rusqlite::params_from_iter(CORE), super::row_to_memory)?;
        let entry = rows.next().unwrap()?;
        assert!(rows.next().is_none());
        drop(rows);
        Ok((entry.id, entry.valid_until, entry.nonce, st.get_status(rusqlite::StatementStatus::VmStep)))
    };
    let (last, expires, version, full) = read(500)?;
    assert_eq!((last, expires, version.as_str()), (id, Some(deadline), "revised"));
    for limit in [2, 40, 80] {
        let (first, until, revision, short) = read(limit)?;
        assert_eq!((first, until, &revision), (last, expires, &version));
        assert!(short < full, "Limit {limit} used {short} instructions, full page used {full}");
    }
    Ok(())
}

#[test]
fn ranking_a_page_skips_unused_metadata_lookups() -> Result<()> {
    let store = Store::in_memory()?;
    store.kv_set("memory_summary:1", "1")?;
    for id in 1..=128 {
        store.insert_memory("fact", &note(id), "", 0.6, "outside", None, false, "")?;
    }
    let page = || -> Result<(Vec<i64>, i32)> {
        let db = store.read();
        let mut query = db.prepare(&super::memory::page_sql(Some(128)))?;
        let rows = query.query_map(rusqlite::params![None::<&str>, 0, 128], super::row_to_memory)?;
        let mut ids = Vec::new();
        for row in rows {
            let memory = row?;
            assert!(memory.valid_until.is_none());
            ids.push(memory.id);
        }
        Ok((ids, query.get_status(rusqlite::StatementStatus::VmStep)))
    };
    let candidate = store.insert_memory("fact", "Other option", "", 0.1, "outside", None, false, "")?;
    let target = store.insert_memory("fact", "Other fact", "", 0.1, "user", None, true, "")?;
    let (first, empty) = page()?;
    assert_eq!(first.len(), 128);
    assert!(!first.contains(&candidate));
    store.kv_set(&format!("memory_until:{target}"), "4102444800")?;
    let (second, deadlines) = page()?;
    store.set_correction(candidate, target)?;
    let (third, corrections) = page()?;
    store.kv_set(&format!("memory_revision:{target}"), "edit")?;
    let (last, revisions) = page()?;
    assert_eq!(first, second);
    assert_eq!(first, third);
    assert_eq!(first, last);
    let work = [empty, deadlines, corrections, revisions];
    assert!(work.windows(2).all(|pair| pair[1] - pair[0] > first.len() as i32),
        "Expected to skip at least one SQLite step per result for each unused lookup. Measured {work:?}");
    Ok(())
}

#[test]
fn a_format_19_library_keeps_its_pages_and_needs_no_sort() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("library.db");
    let old = benchmark_store(&path, 19)?;
    for (n, kind, confirmed) in [(1, "profile", true), (2, "preference", true), (3, "fact", false),
                                  (4, "profile", false), (5, "profile", true), (6, "workflow", true)] {
        let id = old.insert_memory(kind, &note(n), "", 0.5, if confirmed { "user" } else { "outside" },
                                   None, confirmed, crate::embed::HASH_TAG)?;
        assert_eq!(id, n);
    }
    old.db().execute_batch(
        "UPDATE memories SET updated_at=100,
             importance=CASE WHEN id IN (3,4,5) THEN 1.0 ELSE 0.5 END,
             invalid_at=CASE WHEN id=5 THEN 200 END;
         UPDATE memories SET updated_at=101 WHERE id=6;"
    )?;
    fn pages(store: &Store) -> Result<Vec<Vec<i64>>> {
        let ids = |items: Vec<MemoryItem>| items.into_iter().map(|m| m.id).collect::<Vec<_>>();
        Ok(vec![
            ids(store.list_confirmed_memories(CORE, 2)?),
            ids(store.list_memories_filtered(None, Some(false), Some(2))?),
            ids(store.list_memories(Some("profile"), 10)?),
            ids(store.list_memories(None, 0)?),
        ])
    }
    let expected = vec![vec![6, 1], vec![3, 4], vec![4, 1], vec![]];
    assert_eq!(pages(&old)?, expected);
    drop(old);
    let store = Store::open(&path)?;
    assert_eq!(pages(&store)?, expected);
    let db = store.read();
    let mut ranked = db.prepare(&super::memory::confirmed_sql(CORE.len(), 2))?;
    let mut waiting = db.prepare(&super::memory::page_sql(Some(2)))?;
    let from_core = ranked.query_map(rusqlite::params_from_iter(CORE), |r| r.get::<_, i64>(0))?;
    let from_queue = waiting.query_map(rusqlite::params![None::<&str>, 0, 2], |r| r.get::<_, i64>(0))?;
    assert_eq!(from_core.collect::<rusqlite::Result<Vec<_>>>()?, expected[0]);
    assert_eq!(from_queue.collect::<rusqlite::Result<Vec<_>>>()?, expected[1]);
    for query in [ranked, waiting] {
        assert_eq!(query.get_status(rusqlite::StatementStatus::Sort), 0, "Ranked page sorted before applying its limit");
    }
    Ok(())
}
