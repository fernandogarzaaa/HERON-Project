use super::*;
use crate::config::{test_vault, Config};
use crate::privacy::tokenizer::TokenMap;
use crate::trace::RunTrace;
use serde_json::json;

const KEY: &str = "1111111111111111111111111111111111111111111111111111111111111111";
const OTHER: &str = "2222222222222222222222222222222222222222222222222222222222222222";
const ROWS: &str = include_str!("../../../tests/fixtures/privacy-legacy-sessions.sql");

fn home(dir: &Path, key: Option<&str>) -> PathBuf {
    std::fs::create_dir_all(dir).unwrap();
    let home = dunce::canonicalize(dir).unwrap();
    test_vault::enroll(&home);
    if let Some(key) = key {
        test_vault::write(&home, "heron_db_key", key).unwrap();
    }
    home
}

fn trace() -> RunTrace {
    // Fresh traces contain several timestamps. Every fixture and assertion uses the same trace.
    static TRACE: std::sync::LazyLock<RunTrace> = std::sync::LazyLock::new(|| {
        let mut t = RunTrace::fresh("legacy-run");
        t.session_id = "legacy".into();
        t.title = "Ferry plans for Lucía".into();
        t.ended_ms = Some(300);
        t
    });
    TRACE.clone()
}

fn legacy_db(dir: &Path, key: Option<&str>) -> (PathBuf, PathBuf) {
    let home = home(dir, key);
    let db = home.join("heron.db");
    let mut conn = crate::test_isolation::open_connection(&db).unwrap();
    conn.execute_batch(PRAGMAS).unwrap();
    // Format 21 is the format shipped by Heron 0.4.3.
    migrate(&mut conn, &STEPS[..21]).unwrap();
    conn.execute_batch(ROWS).unwrap();
    let mut raw = serde_json::to_value(trace()).unwrap();
    raw["future_field"] = json!("preserve unknown trace fields during migration");
    conn.execute("INSERT INTO kv(k,v) VALUES ('trace:legacy-run', ?)", [raw.to_string()]).unwrap();
    conn.execute("INSERT INTO kv(k,v) VALUES (?,?)", rusqlite::params!["traces:order", json!(["legacy-run"]).to_string()]).unwrap();
    (home, db)
}

type Stored = (Vec<(String, String, Option<String>, i64, i64)>, Vec<(String, String)>);

fn stored(db: &Path) -> Stored {
    let conn = crate::test_isolation::open_connection(db).unwrap();
    let sessions = conn.prepare("SELECT id,title,summary,created_at,updated_at FROM sessions ORDER BY id").unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))).unwrap()
        .collect::<rusqlite::Result<_>>().unwrap();
    let kv = conn.prepare("SELECT k,v FROM kv WHERE k IN ('trace:legacy-run','traces:order','fixture:unrelated','trace:new-run') OR substr(k,1,18)='privacy_token_map:' ORDER BY k").unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap()
        .collect::<rusqlite::Result<_>>().unwrap();
    (sessions, kv)
}

fn kv<'a>(data: &'a Stored, key: &str) -> &'a str {
    &data.1.iter().find(|(k, _)| k == key).unwrap().1
}

fn assert_readable(s: &Store) {
    assert_eq!(s.session_title("legacy"), "Ferry plans for Lucía");
    assert_eq!(s.session_summary("legacy").as_deref(), Some("Take the morning ferry to the island"));
    assert_eq!(s.list_sessions(10, true).unwrap().iter().find(|x| x.id == "legacy").unwrap().title, "Ferry plans for Lucía");
    assert_eq!(s.chats(10, true, false).unwrap().iter().find(|(x, _)| x.id == "legacy").unwrap().0.title, "Ferry plans for Lucía");
    let hits = s.search_session_summaries("morning ferry", 10).unwrap();
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].1, "Ferry plans for Lucía");
    assert_eq!(crate::trace::store::load(s, "legacy-run").unwrap().unwrap(), trace());
    assert_eq!(crate::trace::store::list(s).unwrap().len(), 1);
    assert!(s.conversations_open());
}

#[test]
fn legacy_plaintext_is_sealed_on_upgrade_once_and_remains_readable() {
    let dir = tempfile::tempdir().unwrap();
    let (home, db) = legacy_db(&dir.path().join("home"), Some(KEY));
    let before = stored(&db);
    let sealed_title = crate::fieldcrypt::seal(KEY, "Already encrypted").unwrap();
    {
        let conn = crate::test_isolation::open_connection(&db).unwrap();
        conn.execute("INSERT INTO sessions(id,title,created_at,updated_at) VALUES ('sealed',?,100,100)", [&sealed_title]).unwrap();
    }

    let s = Store::open(&db).unwrap();
    assert_readable(&s);
    let after = stored(&db);
    for (id, title, summary, created, updated) in &after.0 {
        match id.as_str() {
            "legacy" => {
                assert!(crate::fieldcrypt::is_sealed(title));
                assert_eq!(crate::fieldcrypt::try_open(KEY, title).unwrap(), "Ferry plans for Lucía");
                assert_eq!(crate::fieldcrypt::try_open(KEY, summary.as_ref().unwrap()).unwrap(), "Take the morning ferry to the island");
            }
            "empty" => {
                assert_eq!(title, "");
                assert_eq!(summary, &None);
            }
            "blank" => {
                assert!(crate::fieldcrypt::is_sealed(title));
                assert_eq!(summary.as_deref(), Some(""));
            }
            "sealed" => assert_eq!(title, &sealed_title),
            _ => panic!("unexpected session {id}"),
        }
        if let Some(old) = before.0.iter().find(|row| &row.0 == id) {
            assert_eq!((created, updated), (&old.3, &old.4));
        }
    }
    let raw_trace = kv(&after, "trace:legacy-run");
    assert!(crate::fieldcrypt::is_sealed(raw_trace));
    assert_eq!(crate::fieldcrypt::try_open(KEY, raw_trace).unwrap(), kv(&before, "trace:legacy-run"));
    assert_eq!(kv(&after, "traces:order"), kv(&before, "traces:order"));
    assert_eq!(kv(&after, "fixture:unrelated"), "leave this value unchanged");

    assert_eq!(crate::store::private_text::reseal(&mut s.db(), &home).unwrap(), 0);
    assert_eq!(stored(&db), after);
    s.finish_job("job", "legacy", "heron").unwrap();
    assert_eq!(s.finished_jobs(10).unwrap()[0].title, "Ferry plans for Lucía");
    drop(s);

    let s = Store::open(&db).unwrap();
    assert_readable(&s);
    assert_eq!(stored(&db), after, "reopening must not rewrite sealed values");

    // A plaintext row restored into an otherwise upgraded database is sealed at the next open.
    s.db().execute("UPDATE sessions SET title='Restored legacy title' WHERE id='sealed'", []).unwrap();
    drop(s);
    let s = Store::open(&db).unwrap();
    assert_eq!(s.session_title("sealed"), "Restored legacy title");
    assert!(crate::fieldcrypt::is_sealed(&stored(&db).0.iter().find(|r| r.0 == "sealed").unwrap().1));
}

#[test]
fn failed_encryption_migration_rolls_back_every_row_and_can_be_retried() {
    let dir = tempfile::tempdir().unwrap();
    let (_, db) = legacy_db(&dir.path().join("home"), Some(KEY));
    let before = stored(&db);
    {
        let conn = crate::test_isolation::open_connection(&db).unwrap();
        conn.execute_batch("CREATE TRIGGER stop_reseal BEFORE UPDATE ON kv WHEN NEW.k='trace:legacy-run' BEGIN SELECT RAISE(ABORT, 'test write failure'); END;").unwrap();
    }
    assert!(Store::open(&db).is_err());
    assert_eq!(stored(&db), before);
    crate::test_isolation::open_connection(&db).unwrap().execute_batch("DROP TRIGGER stop_reseal").unwrap();
    let s = Store::open(&db).unwrap();
    assert_readable(&s);
    assert!(crate::fieldcrypt::is_sealed(kv(&stored(&db), "trace:legacy-run")));
}

fn copy_to(s: &Store, dir: &Path, key: Option<&str>) -> (PathBuf, PathBuf) {
    let h = home(dir, key);
    let db = h.join("heron.db");
    s.backup(Some(&db)).unwrap();
    (h, db)
}

#[test]
fn missing_unreadable_and_changed_keys_fail_closed_without_changing_data() {
    for mode in ["missing", "unreadable", "changed"] {
        let dir = tempfile::tempdir().unwrap();
        let (_, db) = legacy_db(&dir.path().join("original"), Some(KEY));
        let original = Store::open(&db).unwrap();
        let mut map = TokenMap::for_scope("scope");
        map.tokenize("Email lucia@example.com").unwrap();
        map.seal_to_store_auto(&original, "scope").unwrap();
        original.finish_job("job", "legacy", "heron").unwrap();

        let supplied = match mode {
            "changed" => Some(OTHER),
            "unreadable" => Some(KEY),
            _ => None,
        };
        let target = dir.path().join("copy");
        let h = home(&target, supplied);
        if mode == "unreadable" {
            test_vault::set_unreadable(&h, "heron_db_key", true);
        }
        let copy = h.join("heron.db");
        original.backup(Some(&copy)).unwrap();
        // Leave one legacy plaintext row so the migration must also refuse to rewrite it.
        crate::test_isolation::open_connection(&copy).unwrap()
            .execute("UPDATE sessions SET title='Legacy plaintext title' WHERE id='blank'", []).unwrap();
        let before = stored(&copy);

        let s = Store::open(&copy).unwrap();
        assert_eq!(stored(&copy), before, "{mode}: opening changed stored data");
        assert!(!s.conversations_open(), "{mode}");
        assert!(s.list_sessions(10, true).is_err(), "{mode}");
        assert!(s.chats(10, true, false).is_err(), "{mode}");
        assert!(s.search_session_summaries("ferry", 10).is_err(), "{mode}");
        assert!(s.finished_jobs(10).is_err(), "{mode}");
        assert_eq!(s.session_title("legacy"), "", "{mode}");
        assert_eq!(s.session_summary("legacy"), None, "{mode}");
        assert!(crate::trace::store::load(&s, "legacy-run").is_err(), "{mode}");
        assert!(crate::trace::store::list(&s).is_err(), "{mode}");
        assert!(crate::trace::store::abandoned(&s, |_| false).is_err(), "{mode}");

        assert!(s.set_session_title("legacy", "replacement").is_err(), "{mode}");
        assert!(s.set_session_summary("legacy", "replacement").is_err(), "{mode}");
        assert!(s.create_session("new conversation", "user").is_err(), "{mode}");
        assert!(crate::trace::store::begin(&s, &RunTrace::fresh("new-run")).is_err(), "{mode}");
        assert!(crate::trace::store::update(&s, "legacy-run", |t| t.title = "replacement".into()).is_err(), "{mode}");
        assert!(map.seal_to_store_auto(&s, "another-scope").is_err(), "{mode}");
        if mode == "changed" {
            assert!(TokenMap::open_from_store(&s, OTHER, "scope").is_err());
        }
        assert_eq!(stored(&copy), before, "{mode}: failed access changed stored data");
        assert!(!h.join("db.key").exists(), "{mode}: a replacement key was created");
        let expected = supplied.map(|k| vec![("heron_db_key".to_string(), k.to_string())]).unwrap_or_default();
        assert_eq!(test_vault::entries(&h), expected, "{mode}: stored keys changed");
        drop(s);

        // Restore the original key in a fresh folder, as a new process would read it.
        let restored = Store::open(&copy).unwrap();
        let (back_home, back) = copy_to(&restored, &dir.path().join("restored"), Some(KEY));
        drop(restored);
        let s = Store::open(&back).unwrap();
        assert_readable(&s);
        assert_eq!(TokenMap::open_from_store(&s, KEY, "scope").unwrap().unwrap(), map);
        assert_eq!(Config::database_key(&back_home).unwrap(), KEY);
        assert!(crate::fieldcrypt::is_sealed(kv(&stored(&back), "trace:legacy-run")));
    }
}

#[test]
fn plaintext_only_legacy_database_gets_its_first_key_unless_the_key_is_unavailable() {
    let dir = tempfile::tempdir().unwrap();

    // Earlier schema migrations read the key, so copy the plaintext fixture into a fresh home.
    let (_, source) = legacy_db(&dir.path().join("source-locked"), Some(KEY));
    let locked = home(&dir.path().join("locked"), None);
    let db = locked.join("heron.db");
    std::fs::copy(&source, &db).unwrap();
    test_vault::set_unreadable(&locked, "heron_db_key", true);
    let before = stored(&db);
    let s = Store::open(&db).unwrap();
    assert_eq!(stored(&db), before);
    assert!(!locked.join("db.key").exists());
    drop(s);
    test_vault::set_unreadable(&locked, "heron_db_key", false);
    let s = Store::open(&db).unwrap();
    assert_readable(&s);

    let fresh_home = home(&dir.path().join("fresh"), None);
    let fresh = fresh_home.join("heron.db");
    std::fs::copy(&source, &fresh).unwrap();
    let s = Store::open(&fresh).unwrap();
    assert_readable(&s);
    assert!(crate::fieldcrypt::is_sealed(kv(&stored(&fresh), "trace:legacy-run")));
}
