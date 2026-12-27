use super::{MemoryItem, Store, MEM_COLS};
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
    assert_eq!(schema, 19);
    let mut conn = crate::test_isolation::open_connection(path)?;
    conn.execute_batch(super::PRAGMAS)?;
    super::migrate(&mut conn, &super::STEPS[..19])?;
    let readers = super::open_file_readers(path, &conn);
    Ok(super::assemble(conn, Some(path.to_owned()), readers))
}

#[test]
fn v19_workloads() -> Result<()> {
    let schema = match std::env::var("HERON_MEASURE_STORE").as_deref() {
        Ok("19") => 19,
        Ok("1") => super::SCHEMA_VERSION,
        _ => return Ok(()),
    };
    assert_eq!(std::env::var("HERON_TEST_ISOLATION").as_deref(), Ok("1"));
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("store.db");
    let store = benchmark_store(&path, 19)?;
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
    println!("\n{}", json!({
        "fixture": "v19_workloads", "schema": schema, "sqlite": rusqlite::version(),
        "readers": store.reader_pool_len(), "bytes": bytes, "open_us": open_us, "debug": cfg!(debug_assertions),
    }));

    measure("conversation.load_512", 512, || store.load_messages(&conversation),
        |v| v.iter().enumerate().all(|(n, m)| m.text() == note(n as i64 + 1)))?;
    measure("memory.confirmed_40", 40, || store.list_confirmed_memories(CORE, 40), |v| {
        ordered(v, 12_000) && v.iter().all(|m| m.confirmed && CORE.contains(&m.kind.as_str()))
    })?;
    measure("memory.waiting_200", 200, || store.list_memories_filtered(None, Some(false), Some(200)),
        |v| ordered(v, 11_967) && v.iter().all(|m| !m.confirmed))?;
    measure("memory.list_500", 500, || store.list_memories(None, 500), |v| ordered(v, 12_000))?;
    measure("memory.spelling_3000", 3000, || store.list_memories_filtered(None, None, Some(3000)), |v| ordered(v, 12_000))?;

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

    let active = format!("SELECT {MEM_COLS} FROM memories WHERE invalid_at IS NULL");
    let order = "ORDER BY importance DESC, updated_at DESC";
    let core = format!("{active} AND confirmed=1 AND kind IN (?,?,?) {order} LIMIT 40");
    let page = format!("{active} AND (?1 IS NULL OR kind=?1) AND (?2 IS NULL OR confirmed=?2) {order} LIMIT ?3");
    explain(&store, "memory.confirmed_40", &core, rusqlite::params_from_iter(CORE))?;
    explain(&store, "memory.list_500", &page, rusqlite::params![None::<&str>, None::<i64>, 500])?;
    explain(&store, "memory.waiting_200", &page, rusqlite::params![None::<&str>, 0, 200])?;
    for table in ["memory_proposals", "skill_proposals"] {
        let sql = format!("SELECT * FROM {table} ORDER BY created_at DESC, id");
        explain(&store, &format!("evolution.{table}"), &sql, [])?;
    }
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
