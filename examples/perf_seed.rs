//! Fill a throwaway Heron folder with a year's worth of made-up use, and time the store while doing it.
//!   HERON_HOME=/tmp/heron-perf cargo run --release --example perf_seed -- [sessions] [messages-per-session]
//! Prints one `name<TAB>milliseconds` line per measurement, so two builds can be compared.
//! It refuses a folder that already holds a database: it is never to be pointed at real data.
use heron::config::Config;
use heron::llm::Message;
use heron::store::Store;
use std::time::Instant;

fn timed<T>(name: &str, f: impl FnOnce() -> T) -> T {
    let start = Instant::now();
    let out = f();
    println!("{name}\t{:.1}", start.elapsed().as_secs_f64() * 1000.0);
    out
}

/// The best of seven, for reads: the machine's own noise is larger than most of these.
fn best<T>(name: &str, mut f: impl FnMut() -> T) {
    let mut least = f64::MAX;
    for _ in 0..7 {
        let start = Instant::now();
        std::hint::black_box(f());
        least = least.min(start.elapsed().as_secs_f64() * 1000.0);
    }
    println!("{name}\t{least:.2}");
}

fn main() -> anyhow::Result<()> {
    let mut args = std::env::args().skip(1);
    let sessions: usize = args.next().and_then(|a| a.parse().ok()).unwrap_or(1000);
    let per_session: usize = args.next().and_then(|a| a.parse().ok()).unwrap_or(20);
    if std::env::var_os("HERON_HOME").is_none() {
        anyhow::bail!("set HERON_HOME to an empty throwaway folder first");
    }
    let cfg = Config::load()?;
    if cfg.db_path().exists() {
        anyhow::bail!("{} already exists; perf_seed only fills a new, empty folder", cfg.db_path().display());
    }
    cfg.ensure_home()?;
    let store = timed("open_new_database", || Store::open(&cfg.db_path()))?;
    let body = "The quarterly numbers came in a little under plan, mostly from the two late renewals. ".repeat(6);

    let ids: Vec<String> = timed("create_sessions", || (0..sessions).map(|i| store.create_session(&format!("Conversation {i}"), if i % 5 == 0 { "schedule" } else { "" }).unwrap()).collect());
    timed("append_messages", || {
        for (i, id) in ids.iter().enumerate() {
            for m in 0..per_session {
                let msg = match m % 4 {
                    0 => Message::user(format!("{i}.{m} {body}")),
                    1 => Message::assistant(format!("Reading notes/{i}.md")),
                    2 => Message::tool(format!("call_{m}"), body.repeat(3)),
                    _ => Message::assistant(body.clone()),
                };
                store.append_message(id, &msg).unwrap();
            }
        }
    });
    timed("audit_rows", || {
        for i in 0..sessions * 4 {
            store.audit(&ids[i % ids.len()], "read_file", &format!("{{\"path\":\"notes/{i}.md\"}}"), "allow", &body);
        }
    });
    timed("insert_memories", || {
        for i in 0..sessions {
            store.insert_memory("fact", &format!("Memory {i}: prefers the window seat on flight {i} and tea at {}", i % 24), "travel,taste", 0.5, "perf", None, true, "").unwrap();
        }
    });
    timed("inbox_tasks_usage", || {
        for i in 0..sessions / 2 {
            store.add_inbox(&format!("Note {i}"), &body).unwrap();
            store.add_task(&format!("Task {i}"), "", (i % 3) as i64, None).unwrap();
            store.record_usage(&format!("2026-{:02}-{:02}", 1 + i % 12, 1 + i % 28), "model-a", 1200, 300).unwrap();
        }
    });
    drop(store);

    let store = timed("reopen_database", || Store::open(&cfg.db_path()))?;
    best("list_sessions_50", || store.list_sessions(50, false).unwrap().len());
    best("list_sessions_all", || store.list_sessions(sessions, true).unwrap().len());
    best("load_100_conversations", || ids.iter().take(100).map(|id| store.load_messages(id).unwrap().len()).sum::<usize>());
    best("audit_log_200", || store.audit_log(200).unwrap().len());
    best("audit_log_2000", || store.audit_log(2000).unwrap().len());
    best("verify_audit_chain", || store.verify_audit().unwrap().0);
    best("list_memories_200", || store.list_memories(None, 200).unwrap().len());
    best("fts_memories", || (0..200).map(|i| store.fts_memories(&format!("flight AND {i}"), 10).unwrap().len()).sum::<usize>());
    best("inbox_100", || store.inbox(false, 100).unwrap().len());
    best("kv_get_1000", || (0..1000).filter(|i| store.kv_get(&format!("missing.{i}")).is_none()).count());
    println!("database_bytes\t{}", std::fs::metadata(cfg.db_path())?.len());
    Ok(())
}
