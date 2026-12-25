//! Webhooks: a signed delivery on this computer starts a job.

use super::*;

const BODY: &str = r#"{"build":"failed"}"#;

struct Hook {
    token: String,
    secret: String,
}

impl Hook {
    async fn new(h: &Harness, name: &str, job: i64) -> Hook {
        let made = h.json("POST", "/hooks", json!({"name": name, "job": job})).await;
        let part = |k: &str| made[k].as_str().unwrap().to_string();
        Hook { token: part("token"), secret: part("secret") }
    }

    /// The headers of a delivery made `age` seconds ago.
    fn headers(&self, age: i64) -> String {
        let at = (crate::util::now_ts() - age).to_string();
        let signature = crate::webhook::sign(&self.secret, &at, BODY.as_bytes());
        format!("x-heron-hook-token: {}\r\nx-heron-timestamp: {at}\r\nx-heron-signature: sha256={signature}\r\n", self.token)
    }
}

/// The status and text of a delivery's answer.
async fn deliver(h: &Harness, name: &str, headers: &str) -> (u16, String) {
    let reply = h.request("POST", &format!("/hooks/{name}"), serde_json::from_str(BODY).unwrap(), headers).await;
    (reply.status, reply.json().await["error"].to_string())
}

async fn with_hooks(llm: Arc<dyn Llm>) -> Harness {
    crate::webhook::ON_IN_TEST.set(true);
    let h = harness(llm, true, |_| {}).await;
    crate::webhook::ON_IN_TEST.set(false);
    h
}

async fn runs(h: &Harness) -> usize {
    h.app.store.job_runs(10).unwrap().len()
}

/// Wait until the hook's last run is over.
async fn settled(h: &Harness, count: usize) {
    for _ in 0..200 {
        if h.app.store.job_runs(10).unwrap().iter().filter(|r| r.4 != "running").count() >= count {
            return;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    panic!("the job did not finish: {:?}", h.app.store.job_runs(10).unwrap());
}

#[tokio::test]
async fn webhooks_are_not_in_this_release() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let job = h.app.store.add_schedule("build", "0 8 * * *", "look", crate::util::now_ts() + 9999, "").unwrap();
    assert_eq!(h.send("POST", "/hooks", json!({"name": "ci", "job": job})).await.status, 404);
    assert_eq!(h.request("POST", "/hooks/ci", Value::Null, "").await.status, 404);
}

#[tokio::test]
async fn a_signed_delivery_starts_its_job_once() {
    let h = with_hooks(scripted(vec![write("out.txt", "x"), Message::assistant("Done."), Message::assistant("Again.")])).await;
    let job = h.app.store.add_schedule("build", "0 8 * * *", "look", crate::util::now_ts() + 9999, "write_file:*").unwrap();
    let hook = Hook::new(&h, "ci", job).await;
    let good = hook.headers(0);

    let (status, wrong) = deliver(&h, "ci", "").await;
    assert_eq!(status, 401);
    assert_eq!(deliver(&h, "ci", &hook.headers(600)).await, (401, wrong.clone()), "too old");
    assert_eq!(deliver(&h, "nosuch", &good).await, (401, wrong.clone()), "the answer says nothing about which hooks there are");
    assert_eq!(runs(&h).await, 0);

    assert_eq!(deliver(&h, "ci", &good).await.0, 200);
    settled(&h, 1).await;
    assert!(!h.app.workspace.join("out.txt").exists(), "a delivery is outside content, so the job asks before it writes");
    assert_eq!(deliver(&h, "ci", &good).await.0, 409, "the same delivery again");

    // Another time than `good`, however long the steps above took.
    let later = hook.headers(120);
    h.app.store.set_schedule_enabled(job, false).unwrap();
    assert_eq!(deliver(&h, "ci", &later).await.0, 409, "the job is off");
    h.app.store.set_schedule_enabled(job, true).unwrap();
    assert_eq!(runs(&h).await, 1);
    // The run is written down as finished just before its hook takes the next delivery.
    let mut answer = deliver(&h, "ci", &later).await;
    for _ in 0..200 {
        if !answer.1.contains("still being worked on") {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
        answer = deliver(&h, "ci", &later).await;
    }
    assert_eq!(answer.0, 200, "{}", answer.1);
    settled(&h, 2).await;
}

#[tokio::test]
async fn a_hook_goes_with_its_job_and_can_be_deleted() {
    let h = with_hooks(scripted(vec![])).await;
    let add = |name: &str| h.app.store.add_schedule(name, "0 8 * * *", "look", crate::util::now_ts() + 9999, "").unwrap();
    let old = add("old");
    let hook = Hook::new(&h, "ci", old).await;
    assert_eq!(h.json("GET", "/hooks", Value::Null).await, json!([{"name": "ci", "job": old, "job_name": "old"}]));
    h.app.store.start_job_run(old).unwrap();
    assert!(h.app.store.remove_schedule(old).unwrap());
    let new = add("new");
    assert!(h.app.store.schedule_job_runs(new, 5).unwrap().is_empty() && runs(&h).await == 1, "the old job's run is not the new one's");
    assert_eq!(h.json("GET", "/hooks", Value::Null).await, json!([]));
    assert_eq!(deliver(&h, "ci", &hook.headers(0)).await.0, 401);

    let hook = Hook::new(&h, "ci", add("third")).await;
    assert_eq!(h.send("DELETE", "/hooks/ci", Value::Null).await.status, 204);
    assert_eq!(h.send("DELETE", "/hooks/ci", Value::Null).await.status, 404);
    assert_eq!(deliver(&h, "ci", &hook.headers(0)).await.0, 401);
}
