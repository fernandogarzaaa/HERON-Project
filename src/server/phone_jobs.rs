//! What a paired phone may do with jobs, quiet hours and ask rules.
//!
//! A phone can be lost, so nothing here lets Heron do more without asking. It pauses a job, and
//! switches on again only one a phone paused. "Run now" runs a job that is switched on, under the job's
//! own policy, so what waits for a yes at its usual time waits now too. With the phone's key alone nobody
//! counts as present, and a job with permissions of its own needs a yes signed with the owner's face
//! ([`super::signed`]). The Mac says what a phone changed. An ask rule can be added and
//! never removed. Quiet hours decide when Heron makes a sound and allow nothing.

use super::*;
use crate::ask_rules::{check_rule, AskRule};
use crate::phones::Phone;

/// Conversations nobody asked for. The list of conversations leaves them out as well.
const OWN: &[&str] = &["proactive", "organism"];
/// "Run now" from phones, in one hour.
const MAX_RUNS_AN_HOUR: usize = 20;
/// Of these, for one job: one that sends something is not to be repeated all the time.
const MAX_RUNS_OF_ONE: usize = 3;
/// With this many ask rules in force, more are written at the Mac.
const MAX_RULES: usize = 100;
/// The longest word or name a phone can make a rule about.
const MAX_WORD_CHARS: usize = 60;

fn conflict(why: &str) -> super::ApiError {
    super::ApiError(StatusCode::CONFLICT, why.into())
}

fn no_job() -> super::ApiError {
    super::ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into())
}

// ---------- jobs ----------

/// The jobs phones started: those still going, and when the last ones began.
#[derive(Default)]
pub(super) struct Runs {
    going: HashSet<i64>,
    /// When, and which job.
    began: Vec<(i64, i64)>,
}

impl Runs {
    /// Count a run of this job, unless this hour's are used up.
    fn count(&mut self, id: i64) -> std::result::Result<(), super::ApiError> {
        let now = crate::util::now_ts();
        self.began.retain(|(at, _)| now - at < 3600);
        let too_many = |why: String| Err(super::ApiError(StatusCode::TOO_MANY_REQUESTS, why));
        if self.began.iter().filter(|(_, job)| *job == id).count() >= MAX_RUNS_OF_ONE {
            return too_many(format!("Phones started this job {MAX_RUNS_OF_ONE} times in the last hour. Start it at the computer."));
        }
        if self.began.len() >= MAX_RUNS_AN_HOUR {
            return too_many(format!("Phones started {MAX_RUNS_AN_HOUR} jobs in the last hour. Start this one at the computer."));
        }
        self.began.push((now, id));
        Ok(())
    }
}

/// Whether running this job now takes a signed yes: it acts without asking, or its model waits for the owner.
fn needs_face(st: &super::ServerState, job: &crate::store::Schedule) -> bool {
    !job.allow.trim().is_empty() || st.app.blocks_unattended_model(false)
}

/// Everything at work now, and every job that is still to come.
pub(super) fn phone_read_only(st: &super::ServerState) -> bool {
    st.app.channel_policy(crate::permissions::PHONE_CALL).mode() == Mode::ReadOnly
}

fn require_phone_changes(st: &super::ServerState) -> Result<(), super::ApiError> {
    if phone_read_only(st) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "This phone can only view these settings. Make changes on your Mac.".into()));
    }
    Ok(())
}

pub(super) async fn list_jobs(State(st): super::S) -> super::ApiResult {
    let store = &st.app.store;
    let running = store.running_jobs()?;
    let schedules = store.list_schedules()?;
    let of_job: HashMap<&str, i64> = running.iter().filter_map(|(id, sid)| Some((sid.as_deref()?, *id))).collect();

    let mut at_work: Vec<String> = st.running.lock().unwrap().keys().cloned().chain(st.app.runs.ids()).chain(of_job.keys().map(|s| s.to_string())).collect();
    at_work.sort();
    at_work.dedup();
    let now: Vec<Value> = at_work
        .iter()
        .filter(|sid| !crate::team::is_member(store, sid) && store.session_origin(sid).is_some_and(|o| !OWN.contains(&o.as_str())))
        .map(|sid| {
            let job = of_job.get(sid.as_str()).copied();
            let title = job.and_then(|id| schedules.iter().find(|s| s.id == id)).map_or_else(|| store.session_title(sid), |s| s.name.clone());
            json!({"session_id": sid, "title": title, "agent": crate::agents::session_agent(store, sid), "job": job})
        })
        .collect();

    let read_only = phone_read_only(&st);
    let paused_here = store.paused_from_phone()?;
    let jobs: Vec<Value> = schedules
        .iter()
        // A job that ran its one time is over.
        .filter(|s| s.enabled || s.next_run.is_some() || !s.cron.is_empty())
        .map(|s| {
            let (kind, when) = match s.cron.as_str() {
                "" => ("once", "Once".to_string()),
                c if c.starts_with('@') => ("event", crate::schedule::describe_trigger(c)),
                c => ("repeats", crate::schedule::describe_repeat(c)),
            };
            json!({"id": s.id, "name": s.name, "model_policy": s.model_policy, "kind": kind, "when": when, "on": s.enabled, "next": s.next_run.filter(|_| s.enabled), "last": s.last_run, "result": s.last_result,
                "may_resume": !read_only && !s.enabled && paused_here.contains(&s.id), "running": running.iter().any(|(id, _)| *id == s.id), "needs_face": needs_face(&st, s)})
        })
        .collect();
    Ok(Json(json!({"paused": st.app.paused(), "read_only": read_only, "now": now, "jobs": jobs})))
}

#[derive(Deserialize)]
pub(super) struct Switch {
    on: bool,
}

/// Pause a job, or go on with one that a phone paused.
pub(super) async fn switch_job(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Path(id): Path<i64>, Json(b): Json<Switch>) -> super::ApiResult {
    require_phone_changes(&st)?;
    let store = &st.app.store;
    let job = store.get_schedule(id).ok_or_else(no_job)?;
    if job.enabled != b.on {
        // A job for one time that has passed runs as soon as it is on again.
        if b.on && job.cron.is_empty() && job.next_run.is_some_and(|at| at <= crate::util::now_ts()) && store.paused_from_phone()?.contains(&id) {
            st.phones.jobs.lock().unwrap_or_else(|e| e.into_inner()).count(id)?;
        }
        if !if b.on { store.resume_from_phone(id)? } else { store.pause_from_phone(id)? } {
            return Err(if b.on { conflict("This job was switched off at your computer, so switch it on there.") } else { conflict("This job is off already.") });
        }
        store.audit("", if b.on { "job.resume" } else { "job.pause" }, &job.name, "allowed", &format!("from the phone {}", phone.name));
        super::signed::tell_change(&st, &phone, &format!("{} \u{201C}{}\u{201D}", if b.on { "went on with the job" } else { "paused the job" }, job.name));
    }
    list_jobs(State(st)).await
}

/// Run a job once, now, with nobody present. It has exactly the authority it has at its usual time.
pub(super) async fn run_job(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Path(id): Path<i64>) -> super::ApiResult {
    if st.app.store.get_schedule(id).is_some_and(|job| needs_face(&st, &job)) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "This job runs from a phone only after a yes with Face ID. Start it at the computer, or set up Face ID for Heron on the phone.".into()));
    }
    begin(&st, &phone, id, false)?;
    Ok(Json(json!({"started": true})))
}

/// Why this job can't be run from a phone now, if it can't.
pub(super) fn may_run(st: &super::ServerState, job: &crate::store::Schedule) -> std::result::Result<(), super::ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    if phone_read_only(st) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "Your settings let a phone only look. Start this job at the computer.".into()));
    }
    if st.app.paused() {
        return Err(conflict("Heron is paused at your computer. Switch it on there first."));
    }
    if !job.enabled {
        return Err(conflict("This job is off, so it can't run now."));
    }
    Ok(())
}

/// Start a job for a phone. `attended` only when the owner signed for it.
pub(super) fn begin(st: &Arc<super::ServerState>, phone: &Phone, id: i64, attended: bool) -> std::result::Result<(), super::ApiError> {
    let store = &st.app.store;
    let job = store.get_schedule(id).ok_or_else(no_job)?;
    may_run(st, &job)?;
    {
        let mut runs = st.phones.jobs.lock().unwrap_or_else(|e| e.into_inner());
        if runs.going.contains(&id) || store.running_jobs()?.iter().any(|(j, _)| *j == id) {
            return Err(conflict("This job is running already."));
        }
        runs.count(id)?;
        runs.going.insert(id);
    }
    store.audit("", "job.run", &job.name, "allowed", &format!("from the phone {}{}", phone.name, if attended { ", with a signed yes" } else { "" }));
    /// Lets the job be started again, also when its run panicked.
    struct Over(Arc<super::ServerState>, i64);
    impl Drop for Over {
        fn drop(&mut self) {
            self.0.phones.jobs.lock().unwrap_or_else(|e| e.into_inner()).going.remove(&self.1);
        }
    }
    let over = Over(st.clone(), id);
    tokio::spawn(async move {
        let _ = over.0.app.run_for_phone(id, attended).await;
    });
    Ok(())
}

// ---------- quiet hours ----------

fn quiet_json(st: &super::ServerState) -> Value {
    let hm = |m: u16| format!("{:02}:{:02}", m / 60, m % 60);
    let window = crate::alerts::parse_quiet(&st.app.cfg().agent.quiet_hours);
    // The hours are the computer's, and the phone may be somewhere else.
    json!({"read_only": phone_read_only(st), "from": window.map(|w| hm(w.0)), "to": window.map(|w| hm(w.1)), "utc_offset": chrono::Local::now().offset().local_minus_utc()})
}

pub(super) async fn quiet_hours(State(st): super::S) -> Json<Value> {
    Json(quiet_json(&st))
}

/// Without `from` and `to` there are no quiet hours.
#[derive(Deserialize)]
pub(super) struct Hours {
    from: Option<String>,
    to: Option<String>,
}

pub(super) async fn set_quiet_hours(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<Hours>) -> super::ApiResult {
    require_phone_changes(&st)?;
    let text = match (&b.from, &b.to) {
        (None, None) => String::new(),
        (Some(from), Some(to)) => {
            let text = format!("{from}-{to}");
            if text.len() != 11 || crate::alerts::parse_quiet(&text).is_none() {
                return Err(super::bad("Quiet hours go from one time to another, such as 22:00 to 07:00."));
            }
            text
        }
        _ => return Err(super::bad("Quiet hours need both ends.")),
    };
    // The one setting that the Mac, its calls and its notifications go by.
    let before = quiet_json(&st);
    super::settings::save_settings(&st.app, &json!({"quiet_hours": text}))?;
    st.app.store.audit("", "quiet_hours", if text.is_empty() { "off" } else { &text }, "allowed", &format!("from the phone {}", phone.name));
    let now = quiet_json(&st);
    if now != before {
        let what = if text.is_empty() { "switched quiet hours off".to_string() } else { format!("set quiet hours to {}", text.replace('-', " to ")) };
        super::signed::tell_change(&st, &phone, &what);
    }
    Ok(Json(now))
}

// ---------- ask rules ----------

/// A rule a phone offers in words, and the ask rules it stands for.
struct Ready {
    id: &'static str,
    words: &'static str,
    rules: &'static [&'static str],
}

/// In the order in which one is offered for a tool: the closest first.
const READY: &[Ready] = &[
    Ready { id: "send", words: "Before a connected app sends something", rules: &["mcp__*send*:*", "mcp__*reply*:*", "mcp__*forward*:*", "mcp__*post*:*", "mcp__*publish*:*"] },
    Ready { id: "apps", words: "Before using any connected app", rules: &["mcp__*:*"] },
    Ready { id: "commands", words: "Before running a command", rules: &["shell:*", "dev_server:*"] },
    Ready { id: "files", words: "Before changing a file", rules: &["write_file:*", "edit_file:*", "create_document:*", "create_slides:*"] },
    Ready { id: "sites", words: "Before clicking or typing on a website", rules: &["browser_click:*", "browser_type:*", "browser_fill_login:*"] },
    Ready { id: "screen", words: "Before using the apps on your computer", rules: &["computer_act:*", "computer_open_app:*"] },
    Ready { id: "later", words: "Before planning something for later", rules: &["schedule_add:*", "save_automation:*"] },
];

impl Ready {
    fn is_on(&self, now: &[AskRule]) -> bool {
        self.rules.iter().all(|r| now.iter().any(|n| n.rule == *r))
    }

    fn covers(&self, tool: &str) -> bool {
        // By the tool's name alone, so that the words of one call can't choose what is offered.
        self.rules.iter().any(|r| globset::GlobBuilder::new(r.trim_end_matches(":*")).case_insensitive(true).build().is_ok_and(|g| g.compile_matcher().is_match(tool)))
    }

    fn json(&self) -> Value {
        json!({"id": self.id, "words": self.words})
    }
}

/// What to offer after the owner said no to `tool`: a rule that isn't there yet.
pub(super) fn offer_for(st: &super::ServerState, tool: &str) -> Value {
    let now = st.app.ask_rules_now();
    READY.iter().find(|r| r.covers(tool)).filter(|r| !r.is_on(&now)).map_or(Value::Null, Ready::json)
}

/// `*:*word*`, the rule about a word.
fn about(word: &str) -> String {
    format!("*:*{}*", globset::escape(word))
}

/// The word of a rule that [`about`] made.
fn word_of(rule: &str) -> Option<String> {
    let mut rest = rule.strip_prefix("*:*")?.strip_suffix('*')?.chars();
    let mut word = String::new();
    while let Some(c) = rest.next() {
        // `escape` puts each special character in brackets of its own.
        word.push(if c == '[' { rest.next().filter(|_| rest.next() == Some(']'))? } else { c });
    }
    (about(&word) == rule).then_some(word)
}

fn rules_json(st: &super::ServerState) -> Value {
    let now = st.app.ask_rules_now();
    let (on, off): (Vec<&Ready>, Vec<&Ready>) = READY.iter().partition(|r| r.is_on(&now));
    let mut words: Vec<String> = on.iter().map(|r| r.words.to_string()).collect();
    // What was written at the Mac is shown as it is.
    words.extend(now.iter().filter(|n| !on.iter().any(|r| r.rules.contains(&n.rule.as_str()))).map(|n| match word_of(&n.rule) {
        Some(word) => format!("When it mentions \u{201C}{word}\u{201D}"),
        None => n.rule.clone(),
    }));
    json!({"rules": words, "offers": off.iter().map(|r| r.json()).collect::<Vec<_>>()})
}

pub(super) async fn ask_rules(State(st): super::S) -> Json<Value> {
    Json(rules_json(&st))
}

/// One of the offers by its `id`, or a word that has to be asked about.
#[derive(Deserialize)]
pub(super) struct NewRule {
    id: Option<String>,
    mentions: Option<String>,
}

pub(super) async fn add_ask_rule(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<NewRule>) -> super::ApiResult {
    let rules: Vec<String> = match (&b.id, &b.mentions) {
        (Some(id), None) => READY.iter().find(|r| r.id == id).ok_or_else(|| super::bad("There is no such rule."))?.rules.iter().map(|r| r.to_string()).collect(),
        (None, Some(word)) => {
            let word = word.trim();
            if word.chars().count() < 2 || word.chars().count() > MAX_WORD_CHARS || crate::hidden_text::reveal(word) != word {
                return Err(super::bad(&format!("Write a word or a name, of 2 to {MAX_WORD_CHARS} letters.")));
            }
            vec![about(word)]
        }
        _ => return Err(super::bad("Choose one rule.")),
    };
    for rule in &rules {
        check_rule(rule).map_err(|e| super::bad(&format!("{e:#}")))?;
    }
    let now = st.app.ask_rules_now();
    let new: Vec<&String> = rules.iter().filter(|r| !now.iter().any(|n| n.rule == **r)).collect();
    if !new.is_empty() && now.len() + new.len() > MAX_RULES {
        return Err(conflict("There are very many rules already. Write this one at your computer."));
    }
    let added = !new.is_empty();
    for rule in new {
        st.app.add_ask_rule(rule)?;
        st.app.store.audit("", "ask_rule", rule, "allowed", &format!("added from the phone {}", phone.name));
    }
    if added {
        let words = match (READY.iter().find(|r| b.id.as_deref() == Some(r.id)), &b.mentions) {
            (Some(ready), _) => ready.words.to_string(),
            (None, word) => format!("When it mentions \u{201C}{}\u{201D}", word.as_deref().unwrap_or_default().trim()),
        };
        super::signed::tell_change(&st, &phone, &format!("added the rule to always ask you first. {words}"));
    }
    Ok(Json(rules_json(&st)))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::{mac, write};
    use super::*;
    use crate::llm::Message;

    async fn until(what: &str, mut is: impl FnMut() -> bool) {
        for _ in 0..500 {
            if is() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("timed out: {what}");
    }

    fn job(list: &Value, id: i64) -> Value {
        list["jobs"].as_array().unwrap().iter().find(|j| j["id"] == id).cloned().unwrap_or(Value::Null)
    }

    #[tokio::test]
    async fn a_read_only_phone_can_view_jobs_without_pausing_or_resuming_them() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let later = crate::util::now_ts() + 5000;
        let scheduled = |name| store.add_schedule(name, "0 8 * * *", "news", later, "").unwrap();
        let active = scheduled("Morning news");
        let paused = scheduled("Evening news");
        let path = |id| format!("/jobs/{id}");
        phone.json("POST", &path(paused), json!({"on": false})).await;
        store.set_channel_ceiling(crate::permissions::PHONE_CALL, "readonly").unwrap();
        let before = phone.json("GET", "/jobs", Value::Null).await;
        let stop = phone.send("POST", &path(active), json!({"on": false})).await.status();
        let start = phone.send("POST", &path(paused), json!({"on": true})).await.status();
        assert_eq!((stop, start), (StatusCode::FORBIDDEN, StatusCode::FORBIDDEN));
        assert_eq!(before["read_only"], true);
        assert_eq!(job(&before, active)["on"], true);
        assert_eq!(job(&before, paused)["may_resume"], false);
        assert!(store.get_schedule(active).unwrap().enabled);
        assert!(!store.get_schedule(paused).unwrap().enabled);
        assert!(store.paused_from_phone().unwrap().contains(&paused));
        assert!(!store.paused_from_phone().unwrap().contains(&active));
        store.set_channel_ceiling(crate::permissions::PHONE_CALL, "ask").unwrap();
        let now = phone.json("GET", "/jobs", Value::Null).await;
        assert_eq!(now["read_only"], false);
        assert_eq!(job(&now, paused)["may_resume"], true);
        phone.json("POST", &path(paused), json!({"on": true})).await;
        assert!(store.get_schedule(paused).unwrap().enabled);
    }

    #[tokio::test]
    async fn a_read_only_phone_can_see_quiet_hours_without_changing_or_removing_them() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let initial = json!({"from": "22:30", "to": "07:00"});
        phone.json("POST", "/quiet-hours", initial).await;
        let store = &mac.st.app.store;
        store.set_channel_ceiling(crate::permissions::PHONE_CALL, "readonly").unwrap();
        let before = phone.json("GET", "/quiet-hours", Value::Null).await;
        let set = phone.send("POST", "/quiet-hours", json!({"from": "20:00", "to": "09:00"})).await.status();
        let clear = phone.send("POST", "/quiet-hours", json!({})).await.status();
        assert_eq!((set, clear), (StatusCode::FORBIDDEN, StatusCode::FORBIDDEN));
        assert_eq!(before["read_only"], true);
        assert_eq!(before["from"], "22:30");
        assert_eq!(before["to"], "07:00");
        assert_eq!(mac.st.app.cfg().agent.quiet_hours, "22:30-07:00");
        store.set_channel_ceiling(crate::permissions::PHONE_CALL, "ask").unwrap();
        let now = phone.json("POST", "/quiet-hours", json!({})).await;
        assert_eq!(now["read_only"], false);
        assert_eq!(mac.st.app.cfg().agent.quiet_hours, "");
    }

    #[tokio::test]
    async fn a_phone_pauses_a_job_and_goes_on_only_with_what_a_phone_paused() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let later = crate::util::now_ts() + 5000;
        let daily = store.add_schedule("Morning news", "0 8 * * 1-5", "secret prompt", later, "shell:*").unwrap();
        let off = store.add_schedule("Off at the Mac", "0 9 * * *", "x", later, "").unwrap();
        store.set_schedule_enabled(off, false).unwrap();
        let over = store.add_schedule("Over", "", "x", later, "").unwrap();
        store.advance_schedule(over, None).unwrap();
        let mail = store.add_trigger("Mail", "@email:Maria", "x", "").unwrap();

        let list = phone.json("GET", "/jobs", Value::Null).await;
        assert!(job(&list, over).is_null(), "a job that ran its one time is over");
        let first = job(&list, daily);
        assert_eq!((first["when"].as_str(), first["next"].as_i64(), first["on"].as_bool(), first["running"].as_bool()), (Some("Every weekday"), Some(later), Some(true), Some(false)));
        assert_eq!((job(&list, mail)["kind"].as_str(), job(&list, off)["may_resume"].as_bool()), (Some("event"), Some(false)));
        assert!(!list.to_string().contains("secret prompt") && !list.to_string().contains("shell"), "{list}");

        let path = format!("/jobs/{daily}");
        let paused = job(&phone.json("POST", &path, json!({"on": false})).await, daily);
        assert_eq!((paused["on"].as_bool(), paused["next"].is_null(), paused["may_resume"].as_bool()), (Some(false), true, Some(true)));
        // Its time passes meanwhile. It goes on at the next one instead of running at once.
        store.advance_schedule(daily, Some(1000)).unwrap();
        let on = job(&phone.json("POST", &path, json!({"on": true})).await, daily);
        assert!(on["on"] == true && on["next"].as_i64().unwrap() > crate::util::now_ts(), "{on}");

        // What the Mac decided last stands.
        assert_eq!(phone.send("POST", &format!("/jobs/{off}"), json!({"on": true})).await.status(), 409);
        phone.json("POST", &path, json!({"on": false})).await;
        store.set_schedule_enabled(daily, false).unwrap();
        assert_eq!(phone.send("POST", &path, json!({"on": true})).await.status(), 409);
        assert!(!store.get_schedule(daily).unwrap().enabled);
        assert_eq!(phone.send("POST", "/jobs/999", json!({"on": false})).await.status(), 404);

        // A new job may get the number of one that is gone, and not its mark.
        phone.json("POST", &format!("/jobs/{mail}"), json!({"on": false})).await;
        store.remove_schedule(mail).unwrap();
        assert!(store.paused_from_phone().unwrap().is_empty());
    }

    #[tokio::test]
    async fn run_now_from_a_phone_leaves_what_needs_a_yes_waiting() {
        let mac = mac(vec![write("a.txt"), Message::assistant("It waits.")], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let id = store.add_schedule("Notes", "0 8 * * *", "write a", crate::util::now_ts() + 5000, "").unwrap();
        let path = format!("/jobs/{id}/run");
        phone.json("POST", &path, json!({})).await;
        until("the job is over", || store.running_jobs().unwrap().is_empty() && store.get_schedule(id).unwrap().last_result.is_some()).await;
        assert_eq!(store.pending_approvals().unwrap().len(), 1, "the write waits for the owner");
        assert!(!mac.st.app.workspace.join("a.txt").exists());

        until("it may start again", || mac.st.phones.jobs.lock().unwrap().going.is_empty()).await;
        let run = store.start_job_run(id).unwrap();
        assert_eq!(phone.send("POST", &path, json!({})).await.status(), 409, "it is running");
        let list = phone.json("GET", "/jobs", Value::Null).await;
        assert_eq!(job(&list, id)["running"], true);
        store.finish_job_run(run, "ok", "").unwrap();

        store.set_schedule_enabled(id, false).unwrap();
        assert_eq!(phone.send("POST", &path, json!({})).await.status(), 409, "it is off");
        store.set_schedule_enabled(id, true).unwrap();
        mac.st.app.set_paused(true);
        assert_eq!(phone.send("POST", &path, json!({})).await.status(), 409, "Heron is paused");
        mac.st.app.set_paused(false);
        let now = crate::util::now_ts();
        for used in [vec![(now, id); MAX_RUNS_OF_ONE], (0..MAX_RUNS_AN_HOUR as i64).map(|n| (now, 1000 + n)).collect()] {
            mac.st.phones.jobs.lock().unwrap().began = used;
            assert_eq!(phone.send("POST", &path, json!({})).await.status(), 429);
        }
        mac.st.phones.jobs.lock().unwrap().began.clear();

        // A job with permissions of its own needs more than the phone's key.
        let own = store.add_schedule("Own", "0 8 * * *", "x", now + 5000, "write_file:*").unwrap();
        assert_eq!(job(&phone.json("GET", "/jobs", Value::Null).await, own)["needs_face"], true);
        assert_eq!(phone.send("POST", &format!("/jobs/{own}/run"), json!({})).await.status(), 403);
        assert!(store.running_jobs().unwrap().is_empty() && mac.st.phones.jobs.lock().unwrap().going.is_empty());
    }

    /// Phone "Run now" on a page watch looks at the page first. The follow-up job does not start
    /// just because the phone asked.
    #[tokio::test]
    async fn run_now_from_a_phone_checks_a_page_watch_before_its_job() {
        let mac = mac(vec![Message::assistant("Noted.")], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let url = "https://phone-jobs.example/lamp";
        crate::app::test_pages::serve(url, Ok("<title>Lamp</title><p>A lamp for your desk, and a good one</p>"));
        let trigger = crate::schedule::parse_trigger(&format!("when {url} changes")).unwrap();
        let id = store.add_trigger("Lamp", &trigger, "Note what changed", "").unwrap();
        let path = format!("/jobs/{id}/run");
        assert_eq!(phone.json("POST", &path, json!({})).await["started"], true);
        until("the page was checked", || {
            mac.st.app.page_state(&store.get_schedule(id).unwrap()).checked_at > 0 && mac.st.phones.jobs.lock().unwrap().going.is_empty()
        })
        .await;
        assert!(store.schedule_job_runs(id, 5).unwrap().is_empty(), "the follow-up job waits until the page has changed");
        assert!(store.get_schedule(id).unwrap().last_result.is_none());

        crate::app::test_pages::serve(url, Ok("<title>Lamp</title><p>A lamp for your desk, and a good one</p><p>Now on sale</p>"));
        assert_eq!(phone.json("POST", &path, json!({})).await["started"], true);
        until("the watch's job ran after the page changed", || store.get_schedule(id).unwrap().last_result.is_some()).await;
        assert_eq!(store.schedule_job_runs(id, 5).unwrap().len(), 1);

        // Permission and ceiling checks still apply to a page watch.
        store.set_schedule_enabled(id, false).unwrap();
        assert_eq!(phone.send("POST", &path, json!({})).await.status(), 409, "it is off");
        store.set_schedule_enabled(id, true).unwrap();
        mac.st.app.set_paused(true);
        assert_eq!(phone.send("POST", &path, json!({})).await.status(), 409, "Heron is paused");
        mac.st.app.set_paused(false);
        let own = store.add_trigger("Own lamp", &trigger, "Note what changed", "write_file:*").unwrap();
        assert_eq!(phone.send("POST", &format!("/jobs/{own}/run"), json!({})).await.status(), 403);
    }

    #[tokio::test]
    async fn going_on_with_a_job_whose_one_time_has_passed_counts_as_a_run_and_the_mac_hears_of_changes() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let once = store.add_schedule("Call Anna", "", "x", crate::util::now_ts() - 5, "").unwrap();
        let path = format!("/jobs/{once}");
        phone.json("POST", &path, json!({"on": false})).await;
        mac.st.phones.jobs.lock().unwrap().began = vec![(crate::util::now_ts(), once); MAX_RUNS_OF_ONE];
        assert_eq!(phone.send("POST", &path, json!({"on": true})).await.status(), 429);
        mac.st.phones.jobs.lock().unwrap().began.clear();
        phone.json("POST", &path, json!({"on": true})).await;
        assert_eq!(mac.st.phones.jobs.lock().unwrap().began.len(), 1);

        phone.json("POST", "/quiet-hours", json!({"from": "22:00", "to": "07:00"})).await;
        phone.json("POST", "/quiet-hours", json!({"from": "22:00", "to": "07:00"})).await;
        phone.json("POST", "/ask-rules", json!({"mentions": "Invoice"})).await;
        let told: Vec<String> = store.inbox(false, 20).unwrap().into_iter().filter(|n| n.title == "Changed on your iPhone").map(|n| n.body).collect();
        assert_eq!(told.len(), 4, "{told:?}");
        assert!(told[0].contains("Invoice") && told[1].contains("22:00 to 07:00") && told[3].contains("paused the job"), "{told:?}");
    }

    #[tokio::test]
    async fn what_is_at_work_is_listed_without_what_heron_does_by_itself() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let chat = store.create_session("Fix the menu", "user").unwrap();
        let own = store.create_session("A thought", "proactive").unwrap();
        let id = store.add_schedule("Morning news", "0 8 * * *", "x", crate::util::now_ts() + 5000, "").unwrap();
        let sid = store.create_session("\u{23F0} Morning news", "schedule").unwrap();
        store.link_job_run(store.start_job_run(id).unwrap(), &sid).unwrap();
        let _held = (mac.st.app.runs.hold(&chat), mac.st.app.runs.hold(&own), mac.st.app.runs.hold(&sid));
        let list = phone.json("GET", "/jobs", Value::Null).await;
        let mut seen: Vec<(&str, Option<i64>)> = list["now"].as_array().unwrap().iter().map(|n| (n["title"].as_str().unwrap(), n["job"].as_i64())).collect();
        seen.sort();
        assert_eq!(seen, [("Fix the menu", None), ("Morning news", Some(id))]);
    }

    #[tokio::test]
    async fn quiet_hours_are_the_one_setting_and_nothing_else_can_be_changed_with_them() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        assert!(phone.json("GET", "/quiet-hours", Value::Null).await["from"].is_null());
        let set = phone.json("POST", "/quiet-hours", json!({"from": "22:30", "to": "07:00", "mode": "yolo"})).await;
        assert_eq!((set["from"].as_str(), set["to"].as_str()), (Some("22:30"), Some("07:00")));
        assert_eq!(mac.st.app.cfg().agent.quiet_hours, "22:30-07:00");
        assert_ne!(mac.st.app.policy.mode(), Mode::Yolo);
        for bad in [json!({"from": "22:30"}), json!({"from": "8", "to": "9"}), json!({"from": "25:00", "to": "07:00"}), json!({"from": "07:00", "to": "07:00"})] {
            assert_eq!(phone.send("POST", "/quiet-hours", bad.clone()).await.status(), 400, "{bad}");
        }
        assert_eq!(mac.st.app.cfg().agent.quiet_hours, "22:30-07:00");
        phone.json("POST", "/quiet-hours", json!({})).await;
        assert_eq!(mac.st.app.cfg().agent.quiet_hours, "");
    }

    #[tokio::test]
    async fn a_phone_adds_ask_rules_and_can_take_none_away() {
        let mac = mac(vec![], |c| c.permissions.mode = "yolo".into()).await;
        let phone = mac.pair().await;
        let asks = |tool: &str, summary: &str| mac.st.app.policy.once_only(tool, summary);
        assert!(!asks("mcp__gmail__SEND_EMAIL", "{}"));
        assert_eq!(offer_for(&mac.st, "mcp__gmail__send_email")["id"], "send");
        assert_eq!((offer_for(&mac.st, "mcp__notes__list")["id"].as_str(), offer_for(&mac.st, "shell")["id"].as_str()), (Some("apps"), Some("commands")));
        assert!(offer_for(&mac.st, "remember").is_null());

        let list = phone.json("POST", "/ask-rules", json!({"id": "send"})).await;
        assert!(asks("mcp__gmail__SEND_EMAIL", "{}") && asks("mcp__gmail__send_email", "{}") && !asks("mcp__gmail__read", "{}"));
        assert_eq!(list["rules"], json!(["Before a connected app sends something"]));
        assert!(offer_for(&mac.st, "mcp__gmail__send_email").is_null(), "it is there already");
        assert!(!list["offers"].to_string().contains("\"send\""));

        let list = phone.json("POST", "/ask-rules", json!({"mentions": " Invoice [2]* "})).await;
        assert!(asks("shell", "open invoice [2]*.pdf") && !asks("shell", "open invoice 2.pdf"), "the word is taken as it is written");
        assert_eq!(list["rules"][1], "When it mentions \u{201C}Invoice [2]*\u{201D}");

        for bad in [json!({"id": "none"}), json!({"mentions": "a"}), json!({"mentions": "a\nb"}), json!({"mentions": "x".repeat(61)}), json!({}), json!({"rule": "shell:*"})] {
            assert_eq!(phone.send("POST", "/ask-rules", bad.clone()).await.status(), 400, "{bad}");
        }
        assert_eq!(phone.send("DELETE", "/ask-rules", json!({"rule": "mcp__*send*:*"})).await.status(), 405);
        assert_eq!(Config::read_saved(&mac.st.app.cfg().home).unwrap().permissions.ask.len(), 6, "they are saved");
    }

    /// A job's own permissions don't open what the rule asks about, neither at its usual time nor with "Run now".
    #[tokio::test]
    async fn a_rule_from_the_phone_holds_for_jobs_with_permissions_of_their_own() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let app = &mac.st.app;
        let id = app.store.add_schedule("Notes", "0 8 * * *", "write b", crate::util::now_ts() + 5000, "write_file:*").unwrap();
        let sid = app.store.create_session("Notes", "schedule").unwrap();
        let verdict = || {
            let ctx = app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(&sid);
            let call = crate::permissions::Call { tool: "write_file", summary: "b.txt", effect: crate::permissions::Effect::WorkspaceWrite, read_target: None };
            app.job_policy(&app.store.get_schedule(id).unwrap()).decide(&call, &ctx)
        };
        assert_eq!(verdict(), crate::permissions::Verdict::Allow);
        phone.json("POST", "/ask-rules", json!({"id": "files"})).await;
        assert_eq!(verdict(), crate::permissions::Verdict::Ask);
    }

    /// Every tool named in an offer is one Heron has.
    #[tokio::test]
    async fn the_offers_name_real_tools() {
        let mac = mac(vec![], |_| {}).await;
        let names = mac.st.app.tools.names();
        for ready in READY.iter().filter(|r| !matches!(r.id, "send" | "apps" | "screen")) {
            assert!(ready.rules.iter().any(|r| names.iter().any(|n| *n == r.trim_end_matches(":*"))), "{}", ready.id);
        }
    }
}
