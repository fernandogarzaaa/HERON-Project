//! Moving to another computer over the API: make a file, look at it, set it ready, start again.

use super::*;

const PASSWORD: &str = "river otter 42";

/// The server over a home whose data is on disk, as a backup needs.
async fn on_disk(home: &str, bind: &str) -> Harness {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join(home), ..Default::default() };
    cfg.server.bind = bind.into();
    cfg.ensure_home().unwrap();
    let store = Store::open(&cfg.db_path()).unwrap();
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), store, scripted(vec![])).await.unwrap());
    serve_app(dir, app)
}

async fn refused(h: &Harness, path: &str, body: Value) -> Value {
    let reply = h.send("POST", path, body).await;
    assert_eq!(reply.status, 400, "{path}");
    reply.json().await
}

#[tokio::test]
async fn a_backup_is_made_looked_at_and_restored_over_the_api() {
    let old = on_disk("old", "127.0.0.1").await;
    let id = old.app.store.create_session("Ferry", "user").unwrap();
    old.app.store.append_message(&id, &Message::user("book the ferry")).unwrap();
    let start = old.json("GET", "/move-backup", Value::Null).await;
    assert_eq!((&start["last_made"], &start["pending"], &start["report"]), (&Value::Null, &json!(false), &Value::Null));
    assert_eq!((start["extension"].as_str(), start["min_password"].as_i64()), (Some("heronbackup"), Some(10)));
    let file = old.dir.path().join("mine.heronbackup");
    let given = json!({"path": file, "password": PASSWORD});
    let made = old.json("POST", "/move-backup", given.clone()).await;
    assert_eq!(made["manifest"]["conversations"], 1);
    assert!(made["left_out"].as_array().unwrap().len() > 3 && file.is_file());
    assert_eq!(old.json("GET", "/move-backup", Value::Null).await["last_made"], made["manifest"]["created_at"]);

    let new = on_disk("new", "127.0.0.1").await;
    assert_eq!(new.json("POST", "/move-backup/look", given.clone()).await["manifest"], made["manifest"]);
    let ready = new.json("POST", "/move-backup/restore", given.clone()).await;
    assert_eq!((&ready["manifest"], &ready["restart_needed"]), (&made["manifest"], &json!(true)));
    assert_eq!(new.json("GET", "/move-backup", Value::Null).await["pending"], true);
    assert_eq!(new.json("DELETE", "/move-backup/restore", Value::Null).await["pending"], false);
    assert_eq!(new.json("GET", "/move-backup", Value::Null).await["pending"], false);

    new.json("POST", "/move-backup/restore", given).await;
    assert!(!new.app.store.session_exists(&id), "not before the next start");
    let cfg = (*new.app.cfg()).clone();
    assert!(crate::backup_file::apply_pending(&cfg).unwrap().ok);
    assert_eq!(Store::open(&cfg.db_path()).unwrap().load_messages(&id).unwrap()[0].text(), "book the ferry");
    let after = new.json("GET", "/move-backup", Value::Null).await;
    assert_eq!((&after["pending"], &after["report"]["ok"]), (&json!(false), &json!(true)));
    new.json("DELETE", "/move-backup/report", Value::Null).await;
    assert_eq!(new.json("GET", "/move-backup", Value::Null).await["report"], Value::Null);
}

#[tokio::test]
async fn the_password_is_never_answered_or_logged() {
    let h = on_disk("home", "127.0.0.1").await;
    let file = h.dir.path().join("mine.heronbackup");
    h.json("POST", "/move-backup", json!({"path": file, "password": PASSWORD})).await;
    let wrong = "a wrong password 77";
    for path in ["/move-backup/look", "/move-backup/restore"] {
        let said = refused(&h, path, json!({"path": file, "password": wrong})).await;
        assert_eq!(said["error"], "wrong_password");
        assert!(!said.to_string().contains(wrong), "{said}");
    }
    for body in [json!({"path": file, "password": 1234567890123i64}), json!({"path": 5, "password": wrong}), json!({"path": "mine.heronbackup", "password": wrong}), json!({"password": wrong}), json!([wrong]), json!({"path": h.dir.path().join("none.heronbackup"), "password": wrong}), json!({"path": h.dir.path().join("x.zip"), "password": wrong})] {
        for path in ["/move-backup", "/move-backup/look", "/move-backup/restore"] {
            if path == "/move-backup" && body["path"].as_str().is_some_and(|p| p.ends_with("none.heronbackup")) {
                continue; // that one may be made
            }
            let said = refused(&h, path, body.clone()).await.to_string();
            assert!(!said.contains(wrong) && !said.contains("1234567890123"), "{said}");
        }
    }
    let log = format!("{:?}", h.app.store.audit_log(50).unwrap());
    assert!(log.contains("mine.heronbackup") && !log.contains(PASSWORD) && !log.contains(wrong), "{log}");
}

#[tokio::test]
async fn only_this_computer_with_the_token_may_move_heron() {
    let away = on_disk("home", "0.0.0.0").await;
    let here = on_disk("home", "127.0.0.1").await;
    for (method, path) in [("GET", "/move-backup"), ("POST", "/move-backup"), ("POST", "/move-backup/look"), ("POST", "/move-backup/restore"), ("DELETE", "/move-backup/restore"), ("DELETE", "/move-backup/report")] {
        assert_eq!(away.send(method, path, json!({})).await.status, 403, "{method} {path}");
        assert_eq!(here.send_with_token(method, path, json!({}), None).await.status, 401, "{method} {path}");
    }
}
