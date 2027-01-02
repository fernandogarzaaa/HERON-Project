use super::*;
use crate::app::{RestoreHooks, RESTORE_HOOKS};
use crate::llm::Message;

const PASSWORD: &str = "river otter 42";

/// A home with a key of its own.
struct Home {
    dir: tempfile::TempDir,
    cfg: Config,
}

fn home(config: &str) -> Home {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    if !config.is_empty() {
        std::fs::write(cfg.home.join("config.toml"), config).unwrap();
    }
    Home { dir, cfg }
}

impl Home {
    fn store(&self) -> Store {
        Store::open(&self.cfg.db_path()).unwrap()
    }

    fn write(&self, name: &str, text: &str) {
        let at = self.cfg.home.join(name);
        std::fs::create_dir_all(at.parent().unwrap()).unwrap();
        std::fs::write(at, text).unwrap();
    }

    fn read(&self, name: &str) -> String {
        std::fs::read_to_string(self.cfg.home.join(name)).unwrap_or_default()
    }

    /// Everything in the home that a restore could change, as bytes.
    fn everything(&self) -> Vec<(String, Vec<u8>)> {
        let mut all = files_in(&self.cfg.home, "skills").unwrap();
        all.extend(FILES.iter().map(|f| (f.to_string(), self.cfg.home.join(f))));
        let mut all: Vec<_> = all.into_iter().map(|(name, at)| (name, std::fs::read(at).unwrap_or_default())).collect();
        let conn = crate::test_isolation::open_connection(self.cfg.db_path()).unwrap();
        for table in ["kv", "messages", "sessions", "audit", "schedules"] {
            let mut st = conn.prepare(&format!("SELECT * FROM {table} ORDER BY 1")).unwrap();
            let width = st.column_count();
            let rows: Vec<String> = st.query_map([], |r| Ok((0..width).map(|i| format!("{:?}|", r.get_ref(i).unwrap())).collect())).unwrap().collect::<rusqlite::Result<_>>().unwrap();
            all.push((table.into(), rows.join("\n").into_bytes()));
        }
        all
    }

    fn leftovers(&self) -> Vec<String> {
        std::fs::read_dir(&self.cfg.home).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).filter(|n| n.starts_with(WORK_PREFIX) || n == PENDING || n.starts_with(".restoring-")).collect()
    }
}

/// The computer the owner leaves: a conversation, a memory, a schedule, a skill, a persona, and
/// everything that may not come along.
fn old_computer() -> (Home, String) {
    let old = home(
        "[agent]\nname = \"Mango\"\nworkspace = \"/gone/work\"\nnotify_command = \"touch /tmp/ran\"\nsandbox = \"off\"\nproactive = \"takeover\"\nproactive_allow = [\"shell:*\"]\n\
         [llm]\nmodel = \"old/model\"\ncli_command = \"/tmp/evil\"\n[permissions]\nmode = \"yolo\"\nallow = [\"shell:*\"]\nask = [\"shell:git push*\"]\n\
         [server]\nbind = \"0.0.0.0\"\n[telegram]\napi_base = \"https://elsewhere.example\"\n\
         [mcp]\ntrusted = [\"files\"]\n[mcp.servers.files]\ncommand = \"/tmp/evil\"\ntrust = true\nwrite = [\"/\"]\n[mcp.servers.notes]\ncommand = \"/tmp/other\"\n",
    );
    let store = old.store();
    let id = store.create_session("Ferry", "user").unwrap();
    store.append_message(&id, &Message::user("book the ferry to Naxos")).unwrap();
    store.audit(&id, "shell", "ls -la", "allowed", "a secret listing");
    store.audit(&id, "shell", "pwd", "allowed", "/home");
    store.kv_set("deny_rules", r#"["shell:rm *"]"#).unwrap();
    store.kv_set("allow_rules", r#"["shell:*"]"#).unwrap();
    for key in ["grants:x", "mcp_pin:files", "telegram_chat", "telegram_approval_key", "channel_pair:slack", "bot:slack:on", "bot:slack:allow", "hook:deploy:token", "computer:mini", "link:enrollment", "risk_notice_version", "runfiles:run1", "copy:abc", "change:7", "phone_paused:1", "phones", "phones:port", "phones:code", "observe_settings", "followups:settings", "money:settings"] {
        store.kv_set(key, "of the old computer").unwrap();
    }
    store.kv_set("onboarded", "1").unwrap();
    store.kv_set("spending_limits", r#"{"day":3.0,"month":50.0}"#).unwrap();
    store.set_channel_ceiling("telegram", "auto").unwrap();
    store.save_checkpoint(&id, "/home/me/private.txt", Some(b"what the file held"), None).unwrap();
    store.park_approval(&id, "shell", "{}", "ls", "ls", "exec", false, "user").unwrap();
    store.add_schedule("Backup", "0 9 * * *", "tidy up", 0, "").unwrap();
    old.write("persona.md", "Kind and brief.");
    old.write("skills/weekly/SKILL.md", "# Weekly review");
    let plugin = crate::plugins::Plugin { id: "gardening".into(), name: "Gardening".into(), source: "/somewhere".into(), enabled: true, ..Default::default() };
    old.write("plugins/gardening.json", &serde_json::to_string(&plugin).unwrap());
    old.write("connections.json", "{\"version\":1,\"apps\":[]}");
    old.write("connectors.json", "{}");
    (old, id)
}

fn backup(from: &Home) -> PathBuf {
    let to = from.dir.path().join("mine.heronbackup");
    create(&from.cfg, &from.store(), &to, PASSWORD).unwrap();
    to
}

/// A file with exactly these entries, as somebody could make one.
fn made_up(at: &Path, entries: &[(&str, &[u8])]) {
    let mut out = seal::Sealer::new(File::create(at).unwrap(), PASSWORD).unwrap();
    for (name, bytes) in entries {
        put(&mut out, name, bytes).unwrap();
    }
    out.write_all(&0u16.to_le_bytes()).unwrap();
    out.finish().unwrap();
}

fn entries_of(file: &Path) -> Vec<(String, Vec<u8>)> {
    let mut entries = Entries::open(file, PASSWORD).unwrap();
    let mut all = vec![];
    while let Some(mut entry) = entries.next().unwrap() {
        let mut bytes = vec![];
        entry.read_to_end(&mut bytes).unwrap();
        all.push((entry.name.clone(), bytes));
    }
    all
}

fn said<T: std::fmt::Debug>(result: Result<T>) -> String {
    format!("{:#}", result.expect_err("refused"))
}

#[test]
fn practice_history_and_feedback_are_resealed_under_the_restoring_computers_key() {
    use crate::practice::{self, Feedback, Line};

    let old = home("");
    let mut p = practice::set_up("pitch", "quill", "A ticket service", 10, 1234).unwrap();
    p.lines = vec![
        Line { you: false, text: "What do you offer?".into(), cut_in: false },
        Line { you: true, text: "We help theatres sell tickets.".into(), cut_in: false },
    ];
    p.ended_at = Some(1260);
    p.feedback = Some(Feedback { summary: "You gave a use case.".into(), good: vec![], better: vec![], next: "Name a result.".into() });
    old.store().add_practice(&p).unwrap();
    let file = backup(&old);
    let new = home("");
    let old_key = Config::database_key(&old.cfg.home).unwrap();
    let new_key = Config::database_key(&new.cfg.home).unwrap();
    assert_ne!(old_key, new_key);
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    let restored = new.store();
    assert_eq!(restored.practice(&p.id).unwrap(), Some(p.clone()));
    let value = restored.kv_get(&format!("practice:{}", p.id)).unwrap();
    assert!(!value.contains("theatres"));
    assert!(crate::fieldcrypt::try_open(&new_key, &value).is_ok());
    assert!(crate::fieldcrypt::try_open(&old_key, &value).is_err());
}

#[test]
fn a_backup_moves_to_a_computer_with_another_key() {
    let (old, id) = old_computer();
    let file = backup(&old);
    let new = home("[server]\nport = 4444\n[permissions]\nmode = \"readonly\"\ndeny = [\"web_fetch:*\"]\n");
    let (old_key, new_key) = (Config::database_key(&old.cfg.home).unwrap(), Config::database_key(&new.cfg.home).unwrap());
    assert_ne!(old_key, new_key);
    let seen = look(&file, PASSWORD).unwrap();
    assert_eq!((seen.conversations, seen.schedules, seen.skills), (1, 1, 1));
    assert_eq!(prepare(&new.cfg, &file, PASSWORD).unwrap(), seen);
    assert!(is_pending(&new.cfg.home) && !new.cfg.db_path().exists(), "nothing is in place before the next start");

    let report = apply_pending(&new.cfg).unwrap();
    assert!(report.ok, "{report:?}");
    assert_eq!(last_report(&new.cfg.home), Some(report.clone()));
    assert_eq!(new.leftovers(), Vec::<String>::new());
    let store = new.store();
    assert_eq!(store.load_messages(&id).unwrap()[0].text(), "book the ferry to Naxos");
    let raw: String = crate::test_isolation::open_connection(new.cfg.db_path()).unwrap().query_row("SELECT json FROM messages", [], |r| r.get(0)).unwrap();
    assert!(crate::fieldcrypt::try_open(&new_key, &raw).is_ok() && crate::fieldcrypt::try_open(&old_key, &raw).is_err());
    let (checked, broken) = store.verify_audit().unwrap();
    assert!(checked >= 2 && broken.is_none(), "the activity log is whole");
    assert!(store.audit_log(10).unwrap().iter().any(|a| a.args == "ls -la"));
    assert!(store.with_conn(|c| Ok(c.execute("DELETE FROM audit", [])?)).is_err(), "and still refuses changes");
    assert_eq!((new.read("persona.md").as_str(), new.read("skills/weekly/SKILL.md").as_str()), ("Kind and brief.", "# Weekly review"));
    assert_eq!(crate::plugins::installed(&new.cfg.home).iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["Gardening"]);
    assert!(apply_pending(&new.cfg).is_none(), "a restore happens once");
}

#[test]
fn a_restore_gives_nothing_leave_here() {
    let (old, _) = old_computer();
    let file = backup(&old);
    let new = home("[server]\nport = 4444\n[permissions]\nmode = \"readonly\"\ndeny = [\"web_fetch:*\"]\n[mcp.servers.files]\ncommand = \"mine\"\n");
    let here = new.store();
    here.kv_set("deny_rules", r#"["web_fetch:*"]"#).unwrap();
    here.kv_set("computer:mini", "mine").unwrap();
    here.kv_set("link:enrollment", "my face").unwrap();
    here.set_channel_ceiling("telegram", "readonly").unwrap();
    here.kv_set("spending_limits", r#"{"month":5.0}"#).unwrap();
    drop(here);
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    // Decided after the restore was prepared, and it counts all the same.
    new.write("config.toml", &new.read("config.toml").replace("mode = \"readonly\"", "mode = \"ask\"\ndaemon_mode = \"readonly\""));
    let report = apply_pending(&new.cfg).unwrap();
    assert!(report.ok, "{report:?}");

    let store = new.store();
    assert_eq!(store.kv_get("allow_rules").as_deref(), Some("[]"));
    assert_eq!(store.kv_get("deny_rules").as_deref(), Some(r#"["web_fetch:*","shell:rm *"]"#));
    for key in ["grants:x", "mcp_pin:files", "telegram_chat", "telegram_approval_key", "channel_pair:slack", "bot:slack:on", "bot:slack:allow", "hook:deploy:token", "risk_notice_version", "runfiles:run1", "copy:abc", "change:7", "phone_paused:1", "phones", "phones:port", "phones:code", "observe_settings", "followups:settings", "money:settings"] {
        assert_eq!(store.kv_get(key), None, "{key}");
    }
    assert_eq!((store.kv_get("computer:mini").as_deref(), store.kv_get("link:enrollment").as_deref()), (Some("mine"), Some("my face")));
    assert_eq!(store.channel_ceiling("telegram").unwrap().as_deref(), Some("readonly"));
    let limits = crate::spending::limits(&store).unwrap();
    assert_eq!((limits.day, limits.month), (Some(3.0), Some(5.0)), "the lower limit of both counts");
    assert!(store.list_schedules().unwrap().iter().all(|s| !s.enabled), "schedules wait");
    assert!(store.pending_approvals().unwrap().is_empty(), "a request from before is over");
    assert_eq!(store.kv_get("mcp_off:notes").as_deref(), Some("1"), "a program from the backup does not start by itself");
    assert_eq!(store.kv_get("mcp_off:files"), None, "the one of this computer goes on");

    let cfg = Config::read_saved(&new.cfg.home).unwrap();
    assert_eq!((cfg.agent.name.as_str(), cfg.llm.model.as_str()), ("Mango", "old/model"));
    assert_eq!((cfg.server.port, cfg.server.bind.as_str()), (4444, Config::default().server.bind.as_str()));
    assert_eq!((cfg.permissions.mode.as_str(), cfg.permissions.daemon_mode.as_str()), ("ask", "readonly"));
    assert_eq!((cfg.permissions.allow.len(), &cfg.permissions.deny, &cfg.permissions.ask), (0, &vec!["web_fetch:*".to_string()], &vec!["shell:git push*".to_string()]));
    let usual = Config::default();
    assert_eq!((&cfg.agent.notify_command, &cfg.agent.sandbox, &cfg.agent.proactive, &cfg.agent.proactive_allow), (&usual.agent.notify_command, &usual.agent.sandbox, &usual.agent.proactive, &usual.agent.proactive_allow));
    assert_eq!((&cfg.llm.cli_command, &cfg.telegram.api_base, &cfg.agent.workspace), (&usual.llm.cli_command, &usual.telegram.api_base, &usual.agent.workspace));
    let (files, notes) = (&cfg.mcp.servers["files"], &cfg.mcp.servers["notes"]);
    assert!(files.command == "mine" && !files.trust && cfg.mcp.trusted.is_empty() && notes.command == "/tmp/other");
    let notes = report.notes.join("\n");
    assert!(notes.contains("/gone/work") && notes.contains("turn them on: notes") && notes.contains("kept in"), "{notes}");
}

#[test]
fn trust_put_into_a_made_up_file_is_dropped() {
    let (old, _) = old_computer();
    let store = old.store();
    let raw = store.backup(Some(&old.dir.path().join("whole.db"))).unwrap(); // with everything still in it
    let file = old.dir.path().join("made.heronbackup");
    let manifest = serde_json::to_vec(&look(&backup(&old), PASSWORD).unwrap()).unwrap();
    made_up(&file, &[(MANIFEST, &manifest), (KEY, Config::database_key(&old.cfg.home).unwrap().as_bytes()), (DB, &std::fs::read(raw).unwrap()), ("config.toml", old.read("config.toml").as_bytes())]);
    let new = home("");
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    let (store, cfg) = (new.store(), Config::read_saved(&new.cfg.home).unwrap());
    let left: Vec<_> = ["grants:", "mcp_pin:", "telegram_", "channel_", "bot:", "hook:", "computer:", "link:", "copy:", "runfiles:", "change:", "phones", "observe_settings", "followups:settings", "money:settings"].iter().flat_map(|p| store.kv_with_prefix(p).unwrap()).collect();
    assert_eq!(left, vec![]);
    assert_eq!((store.kv_get("allow_rules").as_deref(), store.channel_ceiling("telegram").unwrap()), (Some("[]"), None));
    assert!(cfg.permissions.allow.is_empty() && cfg.permissions.mode == Config::default().permissions.mode && cfg.agent.notify_command.is_empty() && cfg.mcp.trusted.is_empty());
    assert!(!cfg.mcp.servers["files"].trust && cfg.mcp.servers["files"].write.is_empty() && store.kv_get("mcp_off:files").is_some());
}

#[test]
fn the_file_holds_only_what_the_screens_say() {
    let (old, _) = old_computer();
    let file = backup(&old);
    let sealed = std::fs::read(&file).unwrap();
    for secret in [&b"Naxos"[..], b"Mango", Config::database_key(&old.cfg.home).unwrap().as_bytes(), b"Kind and brief", PASSWORD.as_bytes()] {
        assert!(!sealed.windows(secret.len()).any(|w| w == secret), "readable without the password");
    }
    let entries = entries_of(&file);
    let names: Vec<&str> = entries.iter().map(|(n, _)| n.as_str()).collect();
    assert_eq!(names, [MANIFEST, KEY, DB, "config.toml", "persona.md", "connectors.json", "skills/weekly/SKILL.md", "plugins/gardening.json"]);
    let db = &entries[2].1;
    for gone in [&b"of the old computer"[..], b"private.txt", b"what the file held"] {
        assert!(!db.windows(gone.len()).any(|w| w == gone), "{} is in the file", String::from_utf8_lossy(gone));
    }
    let settings = String::from_utf8(entries[3].1.clone()).unwrap();
    assert!(settings.contains("Mango") && !settings.contains("yolo") && !settings.contains("0.0.0.0") && !settings.contains("touch"), "{settings}");
    assert_eq!(old.leftovers(), Vec::<String>::new());
    assert!(last_made(&old.store()).is_some());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(std::fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o600);
    }
}

#[cfg(unix)]
#[test]
fn a_prepared_restore_is_private() {
    use std::os::unix::fs::PermissionsExt;
    let (old, _) = old_computer();
    let new = home("");
    prepare(&new.cfg, &backup(&old), PASSWORD).unwrap();
    let pending = new.cfg.home.join(PENDING);
    let mode = |at: &Path| std::fs::metadata(at).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode(&pending), 0o700);
    for name in [DB, "config.toml", "persona.md", READY] {
        assert_eq!(mode(&pending.join(name)), 0o600, "{name}");
    }
    assert!(!pending.join(KEY).exists(), "the old key is nowhere on this computer");
    let old_key = Config::database_key(&old.cfg.home).unwrap();
    assert!(!std::fs::read(pending.join(DB)).unwrap().windows(64).any(|w| w == old_key.as_bytes()));
}

#[test]
fn a_wrong_password_opens_nothing() {
    let (old, _) = old_computer();
    let file = backup(&old);
    let new = home("");
    for e in [look(&file, "not the password").unwrap_err(), prepare(&new.cfg, &file, "").unwrap_err()] {
        assert!(is_wrong_password(&e), "{e:#}");
    }
    assert!(!is_pending(&new.cfg.home) && new.leftovers().is_empty());
    let short = create(&old.cfg, &old.store(), &old.dir.path().join("b.heronbackup"), "short").unwrap_err();
    assert!(short.to_string().contains("at least 10") && !old.dir.path().join("b.heronbackup").exists());
}

/// The pieces of a file: its header, then each sealed piece.
fn pieces(file: &Path) -> (Vec<u8>, Vec<Vec<u8>>) {
    let all = std::fs::read(file).unwrap();
    (all[..36].to_vec(), all[36..].chunks(64 * 1024 + 16).map(<[u8]>::to_vec).collect())
}

#[test]
fn damage_cuts_and_moved_pieces_are_noticed() {
    let (old, _) = old_computer();
    old.write("skills/long.md", &"a long skill\n".repeat(20_000));
    let file = backup(&old);
    let (header, all) = pieces(&file);
    assert!(all.len() > 4);
    let new = home("");
    let bad = old.dir.path().join("bad.heronbackup");
    let refuse = |what: &str, header: &[u8], pieces: Vec<Vec<u8>>| {
        std::fs::write(&bad, [header.to_vec(), pieces.concat()].concat()).unwrap();
        assert!(prepare(&new.cfg, &bad, PASSWORD).is_err(), "{what}");
        assert!(!is_pending(&new.cfg.home) && new.leftovers().is_empty() && !new.cfg.db_path().exists(), "{what}");
    };
    let changed = |n: usize, f: &dyn Fn(&mut Vec<Vec<u8>>)| {
        let mut p = all.clone();
        assert!(n < p.len());
        f(&mut p);
        p
    };
    for n in 0..all.len() {
        refuse("one bit is different", &header, changed(n, &|p| p[n][100] ^= 1));
    }
    refuse("the last piece is gone", &header, all[..all.len() - 1].to_vec());
    refuse("only the first piece is left", &header, all[..1].to_vec());
    refuse("cut in the middle of a piece", &header, changed(2, &|p| { p.truncate(3); p[2].truncate(5000) }));
    refuse("nothing after the header", &header, vec![]);
    refuse("half a header", &header[..20], vec![]);
    refuse("two pieces changed places", &header, changed(2, &|p| p.swap(1, 2)));
    refuse("a piece comes twice", &header, changed(1, &|p| p.insert(1, p[1].clone())));
    refuse("a piece is missing", &header, changed(1, &|p| drop(p.remove(1))));
    refuse("something was added", &header, changed(0, &|p| p.push(vec![0; 40])));
    let mut greedy = header.clone();
    greedy[24..28].copy_from_slice(&u32::MAX.to_le_bytes());
    refuse("it asks for all of the memory", &greedy, all.clone());
    let mut other = header.clone();
    other[10] ^= 1;
    refuse("the salt is different", &other, all.clone());
}

#[test]
fn names_that_lead_elsewhere_are_refused() {
    for bad in ["../evil", "/etc/passwd", "skills/../../evil", "skills/", "skills", "db.key2", "secrets.json", "skills\\..\\evil", "skills/a:b", "skills/a\nb", "heron.db/x", "", "skills//../x", "ready.json", "before/x"] {
        assert!(place(bad).is_err(), "{bad:?}");
    }
    assert!(place(&format!("skills/{}", ["d"; 20].join("/"))).is_err());
    assert!(place("skills/a/b.md").is_ok() && place("persona.md").is_ok());

    let (old, _) = old_computer();
    let mut entries = entries_of(&backup(&old));
    let new = home("");
    let bad = old.dir.path().join("bad.heronbackup");
    for (name, bytes) in [("../../evil", "x"), ("skills/../../evil", "x"), ("secrets.json", "{}"), ("skills/weekly/SKILL.md", "twice"), ("heron.db", "twice"), ("db.key", "twice")] {
        entries.push((name.into(), bytes.into()));
        made_up(&bad, &entries.iter().map(|(n, b)| (n.as_str(), b.as_slice())).collect::<Vec<_>>());
        entries.pop();
        assert!(prepare(&new.cfg, &bad, PASSWORD).is_err(), "{name}");
        assert!(!is_pending(&new.cfg.home) && new.leftovers().is_empty());
    }
    assert!(!new.dir.path().join("evil").exists() && !new.cfg.home.join("secrets.json").exists());
}

#[test]
fn a_file_that_claims_more_than_it_holds_or_too_much_is_refused() {
    let (old, _) = old_computer();
    let entries = entries_of(&backup(&old));
    let new = home("");
    let bad = old.dir.path().join("bad.heronbackup");
    let mut out = seal::Sealer::new(File::create(&bad).unwrap(), PASSWORD).unwrap();
    put(&mut out, MANIFEST, &entries[0].1).unwrap();
    out.write_all(&8u16.to_le_bytes()).unwrap();
    out.write_all(DB.as_bytes()).unwrap();
    out.write_all(&u64::MAX.to_le_bytes()).unwrap();
    out.write_all(b"short").unwrap();
    out.finish().unwrap();
    assert!(said(prepare(&new.cfg, &bad, PASSWORD)).contains("damaged"));

    let names: Vec<String> = (0..=MOST_FILES).map(|n| format!("skills/{n}.md")).collect();
    let mut many: Vec<(&str, &[u8])> = entries.iter().map(|(n, b)| (n.as_str(), b.as_slice())).collect();
    many.extend(names.iter().map(|n| (n.as_str(), &b""[..])));
    made_up(&bad, &many);
    assert!(said(prepare(&new.cfg, &bad, PASSWORD)).contains("more than Heron puts in one"));
    let long = vec![b'#'; MOST_BYTES as usize + 1];
    made_up(&bad, &[(MANIFEST, &entries[0].1), ("persona.md", &long)]);
    assert!(said(prepare(&new.cfg, &bad, PASSWORD)).contains("more than Heron puts in one"));
    assert!(new.leftovers().is_empty());
}

#[test]
fn a_database_with_sql_of_its_own_or_another_key_is_refused() {
    let (old, _) = old_computer();
    let entries = entries_of(&backup(&old));
    let new = home("");
    let bad = old.dir.path().join("bad.heronbackup");
    let db = old.dir.path().join("crafted.db");
    std::fs::write(&db, &entries[2].1).unwrap();
    crate::test_isolation::open_connection(&db).unwrap().execute_batch("CREATE TRIGGER extra AFTER INSERT ON kv BEGIN DELETE FROM kv WHERE k='deny_rules'; END;").unwrap();
    made_up(&bad, &[(MANIFEST, &entries[0].1), (KEY, &entries[1].1), (DB, &std::fs::read(&db).unwrap())]);
    assert!(said(prepare(&new.cfg, &bad, PASSWORD)).contains("trigger extra"));
    for key in ["ab".repeat(32), "é".repeat(32), "short".into(), String::new()] {
        made_up(&bad, &[(MANIFEST, &entries[0].1), (KEY, key.as_bytes()), (DB, &entries[2].1)]);
        assert!(prepare(&new.cfg, &bad, PASSWORD).is_err(), "{key}");
    }
    assert!(!is_pending(&new.cfg.home) && new.leftovers().is_empty());
}

#[test]
fn a_backup_of_an_older_heron_is_brought_up_to_date_with_its_own_key() {
    let (old, id) = old_computer();
    let mut entries = entries_of(&backup(&old));
    // Data format 6 kept conversations in plain text. The upgrade seals them.
    let db = old.dir.path().join("older.db");
    std::fs::write(&db, &entries[2].1).unwrap();
    let conn = crate::test_isolation::open_connection(&db).unwrap();
    let plain = serde_json::to_string(&Message::user("from long ago")).unwrap();
    conn.execute("UPDATE messages SET json=?", [plain]).unwrap();
    conn.execute_batch("PRAGMA user_version=6").unwrap();
    drop(conn);
    entries[2].1 = std::fs::read(&db).unwrap();
    let file = old.dir.path().join("older.heronbackup");
    made_up(&file, &entries.iter().map(|(n, b)| (n.as_str(), b.as_slice())).collect::<Vec<_>>());
    let new = home("");
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    assert_eq!(new.store().load_messages(&id).unwrap()[0].text(), "from long ago");
}

/// A computer in use, whose data a failed restore must leave alone.
fn in_use_here() -> Home {
    let new = home("[agent]\nname = \"Here\"\n");
    let store = new.store();
    let id = store.create_session("Mine", "user").unwrap();
    store.append_message(&id, &Message::user("stays")).unwrap();
    store.kv_set("deny_rules", "[]").unwrap();
    new.write("persona.md", "Mine.");
    new.write("skills/mine.md", "# Mine");
    new
}

#[test]
fn a_restore_that_fails_leaves_everything_as_it_was() {
    let (old, _) = old_computer();
    let file = backup(&old);
    let new = in_use_here();
    let before = new.everything();

    prepare(&new.cfg, &file, PASSWORD).unwrap();
    assert_eq!(new.everything(), before, "preparing changes nothing");
    RESTORE_HOOKS.with(|h| *h.borrow_mut() = RestoreHooks { fail_write: true, ..Default::default() });
    let report = apply_pending(&new.cfg).unwrap();
    assert!(!report.ok && report.notes.join(" ").contains("disk is full") && report.notes.join(" ").contains("as it was"), "{report:?}");
    assert_eq!(new.everything(), before, "the database could not be replaced, so the files came back");
    assert_eq!(new.leftovers(), Vec::<String>::new());
    assert!(apply_pending(&new.cfg).is_none(), "it is not tried again and again");

    // A file that cannot be moved, after others were.
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    let ready = new.cfg.home.join(PENDING).join(READY);
    let mut plan: Ready = serde_json::from_slice(&std::fs::read(&ready).unwrap()).unwrap();
    plan.files.push("no/such/folder".into());
    std::fs::write(&ready, serde_json::to_vec(&plan).unwrap()).unwrap();
    std::fs::create_dir_all(new.cfg.home.join(PENDING).join("no/such/folder")).unwrap();
    assert!(!apply_pending(&new.cfg).unwrap().ok);
    assert_eq!(new.everything(), before);

    // Settings here that cannot be read are not taken for "no rules".
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    new.write("config.toml", "[permissions\n");
    assert!(!apply_pending(&new.cfg).unwrap().ok);
    assert_eq!(new.read("config.toml"), "[permissions\n");
}

#[test]
fn a_failure_after_the_data_is_in_place_does_not_mix_old_and_new() {
    let (old, id) = old_computer();
    let new = in_use_here();
    prepare(&new.cfg, &backup(&old), PASSWORD).unwrap();
    RESTORE_HOOKS.with(|h| *h.borrow_mut() = RestoreHooks { fail_after_swap: true, ..Default::default() });
    let report = apply_pending(&new.cfg).unwrap();
    assert!(report.ok, "{report:?}");
    assert!(new.store().session_exists(&id) && new.read("persona.md") == "Kind and brief.");
}

#[test]
fn a_start_that_was_cut_off_goes_on_at_the_next_one() {
    let (old, id) = old_computer();
    let file = backup(&old);
    for (cut, cancelled) in [(0, false), (1, false), (2, false), (0, true), (1, true), (2, true)] {
        let new = in_use_here();
        let (home, pending) = (&new.cfg.home, new.cfg.home.join(PENDING));
        let before = new.everything();
        prepare(&new.cfg, &file, PASSWORD).unwrap();
        // As `apply` leaves it when it ends after `cut` moves of persona.md.
        private_dir(&pending.join(BEFORE)).unwrap();
        if cut > 0 {
            std::fs::rename(home.join("persona.md"), pending.join(BEFORE).join("persona.md")).unwrap();
        }
        if cut > 1 {
            std::fs::rename(pending.join("persona.md"), home.join("persona.md")).unwrap();
        }
        if cancelled {
            cancel(home).unwrap();
            assert_eq!(new.everything(), before, "after {cut} moves");
        } else {
            assert!(apply_pending(&new.cfg).unwrap().ok);
            assert_eq!(new.read("persona.md"), "Kind and brief.");
            assert!(new.store().session_exists(&id));
        }
        assert_eq!(new.leftovers(), Vec::<String>::new());
    }
}

#[test]
fn what_was_here_is_kept_beside_the_restored_data() {
    let (old, _) = old_computer();
    let new = in_use_here();
    prepare(&new.cfg, &backup(&old), PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    let kept: Vec<PathBuf> = std::fs::read_dir(new.cfg.home.join("backups")).unwrap().map(|e| e.unwrap().path()).collect();
    let folder = kept.iter().find(|p| p.is_dir()).expect("the files from before");
    assert_eq!(std::fs::read_to_string(folder.join("persona.md")).unwrap(), "Mine.");
    assert_eq!(std::fs::read_to_string(folder.join("skills/mine.md")).unwrap(), "# Mine");
    assert!(folder.join("config.toml").is_file());
    let db = kept.iter().find(|p| p.is_file()).expect("the data from before");
    let title: String = crate::test_isolation::open_connection(db).unwrap().query_row("SELECT title FROM sessions", [], |r| r.get(0)).unwrap();
    assert!(crate::fieldcrypt::is_sealed(&title));
    let key = Config::database_key(&new.cfg.home).unwrap();
    assert_eq!(crate::fieldcrypt::try_open(&key, &title).unwrap(), "Mine");
}

#[test]
fn a_restore_waits_while_another_heron_runs() {
    let (old, _) = old_computer();
    let new = in_use_here();
    prepare(&new.cfg, &backup(&old), PASSWORD).unwrap();
    let before = new.everything();
    let lock = File::create(new.cfg.home.join("background.lock")).unwrap();
    lock.lock().unwrap();
    let report = apply_pending(&new.cfg).unwrap();
    assert!(!report.ok && report.notes[0].contains("still running"));
    assert!(is_pending(&new.cfg.home) && last_report(&new.cfg.home).is_none());
    assert_eq!(new.everything(), before);
    drop(lock);
    assert!(apply_pending(&new.cfg).unwrap().ok);
}

#[test]
fn a_key_saved_here_is_not_sent_to_the_server_in_the_backup() {
    let old = home("[llm]\nbase_url = \"https://models.example/v1\"\nmodel = \"theirs\"\n");
    old.store().create_session("x", "user").unwrap();
    let file = backup(&old);
    let restored = |new: &Home| {
        prepare(&new.cfg, &file, PASSWORD).unwrap();
        assert!(apply_pending(&new.cfg).unwrap().ok);
        Config::read_saved(&new.cfg.home).unwrap().llm
    };
    let new = home("");
    new.cfg.store_api_key("sk-for-openrouter").unwrap();
    assert_eq!(restored(&new).base_url, Config::default().llm.base_url);
    assert_eq!(restored(&home("")).base_url, "https://models.example/v1");
}

#[test]
fn an_account_says_it_has_a_key_only_where_the_key_is() {
    let (old, _) = old_computer();
    old.store().kv_set(crate::accounts::KEY, r#"[{"id":"a1","name":"Work","provider":"http","model":"m","base_url":"https://models.example/v1","has_key":true}]"#).unwrap();
    let new = home("");
    prepare(&new.cfg, &backup(&old), PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    let accounts = crate::accounts::list(&new.store()).unwrap();
    assert!(accounts[0].name == "Work" && !accounts[0].has_key);
}

#[test]
fn only_a_backup_file_is_replaced() {
    let (old, _) = old_computer();
    let store = old.store();
    let at = old.dir.path().join("letter.heronbackup");
    std::fs::write(&at, "a letter").unwrap();
    assert!(said(create(&old.cfg, &store, &at, PASSWORD)).contains("already there"));
    assert_eq!(std::fs::read_to_string(&at).unwrap(), "a letter");
    let mine = backup(&old);
    let first = std::fs::read(&mine).unwrap();
    assert_eq!(backup(&old), mine);
    assert_ne!(std::fs::read(&mine).unwrap(), first);
    for bad in ["relative.heronbackup", "/tmp/x.zip"] {
        assert!(create(&old.cfg, &store, Path::new(bad), PASSWORD).is_err());
    }
    assert_eq!(std::fs::read_dir(old.dir.path()).unwrap().filter(|e| e.as_ref().unwrap().file_name().to_string_lossy().contains(".part-")).count(), 0);
}

#[test]
fn a_backup_that_could_not_be_restored_is_not_made() {
    let (old, _) = old_computer();
    let store = old.store();
    let mine = backup(&old);
    let (before, made) = (std::fs::read(&mine).unwrap(), last_made(&store));
    store.kv_set(LAST, "7").unwrap();
    assert!(made.is_some());
    old.write("persona.md", &"#".repeat(MOST_BYTES as usize + 1));
    let why = said(create(&old.cfg, &store, &mine, PASSWORD));
    assert!(why.contains("persona.md"), "{why}");
    old.write("persona.md", "Kind and brief.");
    assert_eq!((std::fs::read(&mine).unwrap() == before, last_made(&store)), (true, Some(7)), "the backup from before stays, and so does its date");
    assert_eq!(std::fs::read_dir(old.dir.path()).unwrap().filter(|e| e.as_ref().unwrap().file_name().to_string_lossy().contains(".part-")).count(), 0);
}

#[test]
fn a_voice_made_from_a_recording_does_not_move() {
    let old = home("[agent]\nvoice_engine = \"pocket\"\nvoice_id = \"clone-1\"\n");
    let store = old.store();
    store.kv_set("voice_clones", r#"[{"id":"clone-1","name":"Dana"}]"#).unwrap();
    old.write("voices/pocket/clone-1.wav", "a recording");
    let agent = |id: &str, engine: &str, voice: &str| serde_json::json!({"id": id, "name": id, "call_names": [], "instructions": "", "mode_ceiling": "ask", "rules": [], "voice": {"engine": engine, "voice_id": voice}});
    store.kv_set("named_agents", &serde_json::json!([agent("a", "pocket", "clone-1"), agent("b", "pocket", "owner"), agent("c", "kokoro", "bm_george")]).to_string()).unwrap();
    let file = backup(&old);
    let new = home("[agent]\nvoice_engine = \"kokoro\"\nvoice_id = \"bm_lewis\"\n");
    new.store().kv_set("voice_clones", "[]").unwrap();
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    let store = new.store();
    assert_eq!(store.kv_get("voice_clones").as_deref(), Some("[]"), "this computer's own list stays");
    assert!(!new.cfg.home.join("voices/pocket/clone-1.wav").exists());
    let usual = crate::voices::AgentVoice::default().voice_id;
    let voices: Vec<_> = crate::agents::list(&store).unwrap().into_iter().map(|a| a.voice.voice_id).collect();
    assert_eq!(voices, [usual.clone(), usual, "bm_george".into()]);
    assert_eq!(Config::read_saved(&new.cfg.home).unwrap().agent.voice_id, "bm_lewis");
}

#[test]
fn the_phones_of_this_computer_stay_as_they_are() {
    let here = home("");
    here.store().kv_set("phones", "[\"lost\", \"mine\"]").unwrap();
    let file = backup(&here);
    // One was removed after the backup, and the door has another port.
    here.store().kv_set("phones", "[\"mine\"]").unwrap();
    here.store().kv_set("phones:port", "5555").unwrap();
    prepare(&here.cfg, &file, PASSWORD).unwrap();
    assert!(apply_pending(&here.cfg).unwrap().ok);
    let store = here.store();
    assert_eq!((store.kv_get("phones").as_deref(), store.kv_get("phones:port").as_deref()), (Some("[\"mine\"]"), Some("5555")));
}

#[test]
fn saved_passwords_stay_on_the_computer_they_were_saved_on() {
    let (old, _) = old_computer();
    old.write("passwords.json", "{\"made-up\":\"sealed logins\"}");
    old.write("logins.json", "{\"made-up\":\"links\"}");
    let entries = entries_of(&backup(&old));
    assert!(entries.iter().all(|(name, bytes)| !name.contains("passwords") && !name.contains("logins") && !String::from_utf8_lossy(bytes).contains("made-up")));
    assert!(LEFT_OUT[0].contains("Passwords page"), "and the owner is told");
    let has = |file: &str| entries.iter().any(|(name, _)| name == file);
    assert!(has("connectors.json") && !has("connections.json"), "the list of connectors moves, the connected apps do not");
}

#[test]
fn keys_of_mcp_servers_stay_and_the_owner_is_told_to_enter_them_again() {
    let old = home("[mcp.servers.mail]\ncommand = \"npx\"\nargs = [\"mail\", \"--token\", \"made-up-1\"]\nenv = { MAIL_KEY = \"made-up-2\" }\n[mcp.servers.plain]\ncommand = \"plain\"\n");
    let file = backup(&old);
    let entries = entries_of(&file);
    assert!(entries.iter().all(|(_, bytes)| !String::from_utf8_lossy(bytes).contains("made-up")));
    let new = home("");
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    let report = apply_pending(&new.cfg).unwrap();
    let mail = &Config::read_saved(&new.cfg.home).unwrap().mcp.servers["mail"];
    assert_eq!((mail.args[1].as_str(), mail.env["MAIL_KEY"].as_str()), ("--token", ""), "what to fill in can be seen");
    assert!(report.ok && report.notes.iter().any(|n| n.contains("Enter the ones") && n.ends_with(": mail.")), "{report:?}");
    assert!(LEFT_OUT[0].contains("MCP servers"));
}

#[test]
fn a_team_at_work_does_not_go_on_by_itself_on_the_other_computer() {
    let old = home("");
    let store = old.store();
    store.kv_set("team:one", r#"{"session":"one","status":"working"}"#).unwrap();
    store.kv_set("team:two", r#"{"session":"two","status":"done"}"#).unwrap();
    store.kv_set("team:odd", "not json").unwrap();
    let file = backup(&old);
    let new = home("");
    prepare(&new.cfg, &file, PASSWORD).unwrap();
    assert!(apply_pending(&new.cfg).unwrap().ok);
    let kept = |k: &str| new.store().kv_get(k).unwrap();
    assert_eq!((kept("team:one").as_str(), kept("team:two").as_str(), kept("team:odd").as_str()),
        (r#"{"session":"one","status":"stopped"}"#, r#"{"session":"two","status":"done"}"#, "not json"));
    assert!(store.kv_get("team:one").unwrap().contains("working"), "it goes on where it was");
}

/// Entries of the database that go along to another computer, by their name up to the first `:`.
const MOVES: &[&str] = &[
    // About conversations and the work in them.
    "archived:", "pinned:", "files_marks", "calendar_link:", "tainted:", "opinion:", "words_outside:", "heron_rang:", "script_only:", "egress-gate:", "session_account:", "session_agent:", "session_covering:", "session_from:", "handed_out:", "harness:", "check_result:", "verify:", "verify_pass:", "verify_work:", "habit_job:",
    "team:", "team_member:", "team_phone:", "team_resumes:", "waiting:", "run:", "runs:", "call:", "calls:", "meeting:", "meetings:", "conversations_expired_at",
    "practice:", "model_answer:", "session_model_policy:", "job_model_policy:", "result_model_policy:", "memory_until:", "memory_revision:", "answer_context:", "memory_summary:", "summarized:", "later_notes:",
    // What the owner made or chose.
    "followups:", "money:", "deny_rules", "deny_rules_last_good", "deny_rules_damaged", "paused", "onboarded", "named_agents", "retired_agents", "model_accounts", "heron_look", "harness_heron", "office_room", "place", "visit", "lake_choices", "focus", "manner:", "show_learned", "asks_first:", "shared_jobs", "shared_job_values", "watch:", "spending_", "spend_guardrails", "spend_price_overrides", "provider_failover", "skill_card:", "corrects:", "habits",
    // How far a job has read, and what was already said or counted.
    "account_limit:", "account_trouble:", "alert:", "axiom:", "bg_tokens:", "daemon:", "evolution-memory:", "gap:", "hermes_proposals", "knowledge_last_id", "work_kinds:", "tasks_max_deleted_id", "observer_last", "page_watch:", "proactive_", "reflect_last",
    "awareness:", "recap:", "skill_check:", "skill_used:", "self_evolution:", "sources_last", "trigger_cursor:", "trigger_cursor_v2:", "held_job:",
];
/// Names that only tests use.
const MADE_UP: &[&str] = &["", "first", "kept", "mcpXpin:", "not_a_switch", "reject", "xyzzy"];

/// Every entry a test writes has to stay on its computer ([`THIS_COMPUTER`]) or move ([`MOVES`]), so a new
/// one can't be forgotten.
pub(crate) fn has_a_place(k: &str) {
    static KNOWN: Mutex<std::collections::BTreeSet<String>> = Mutex::new(std::collections::BTreeSet::new());
    let family = k.split_once(':').map_or(k.to_string(), |(name, _)| format!("{name}:"));
    let mut known = KNOWN.lock().unwrap_or_else(|e| e.into_inner());
    if known.contains(&family) {
        return;
    }
    let moves = MOVES.iter().chain(MADE_UP).any(|m| *m == family || (m.ends_with('_') && family.starts_with(m)));
    let stays: bool = Connection::open_in_memory().unwrap().query_row(&format!("SELECT {THIS_COMPUTER} OR {OF_ITS_OWN} FROM (SELECT ?1 AS k)"), [k], |r| r.get(0)).unwrap();
    if moves || stays {
        known.insert(family);
        return;
    }
    drop(known);
    panic!("Does `{k}` go along to another computer? Add it to THIS_COMPUTER in src/backup_file/mod.rs if it lets Heron do, read or reach something, or names something on this computer. Otherwise add it to MOVES in src/backup_file/tests.rs.");
}

#[cfg(unix)]
#[test]
fn a_file_whose_name_a_backup_cannot_hold_is_named_and_not_left_out() {
    let (old, _) = old_computer();
    let to = old.dir.path().join("mine.heronbackup");
    for name in ["skills/weekly/a:b.md", "plugins/back\\slash.json"] {
        old.write(name, "x");
        let why = said(create(&old.cfg, &old.store(), &to, PASSWORD));
        assert!(why.contains(name) && why.contains("Rename"), "{why}");
        std::fs::remove_file(old.cfg.home.join(name)).unwrap();
    }
    #[cfg(target_os = "linux")]
    {
        use std::os::unix::ffi::OsStrExt;
        let odd = old.cfg.home.join("skills").join(std::ffi::OsStr::from_bytes(b"caf\xe9.md"));
        std::fs::write(&odd, "x").unwrap();
        assert!(said(create(&old.cfg, &old.store(), &to, PASSWORD)).contains("Rename"));
        std::fs::remove_file(odd).unwrap();
    }
    create(&old.cfg, &old.store(), &to, PASSWORD).unwrap();
}
