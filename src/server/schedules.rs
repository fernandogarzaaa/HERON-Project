//! Tasks, schedules, hooks, recipes, and the inbox.

use super::*;

pub(super) async fn list_tasks(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!(st.app.store.list_tasks(None)?)))
}

async fn add_slack_task(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let title = body["title"].as_str().map(str::trim).filter(|s| !s.is_empty()).ok_or_else(|| super::bad("Give the task a title."))?;
    let url = body["permalink"].as_str().map(str::trim).ok_or_else(|| super::bad("Choose a Slack message."))?;
    let id = crate::slack_bot::task_link::create(&st.app, title, url).await
        .map_err(|_| super::bad("Slack message unavailable. Check the message link and your paired Slack connection."))?;
    Ok(Json(json!({"id": id})))
}

async fn open_slack_task(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<i64>,
) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let link = crate::slack_bot::task_link::open(&st.app, id).await
        .map_err(|_| super::ApiError(StatusCode::NOT_FOUND, "Slack message unavailable.".into()))?;
    Ok(Json(json!({"permalink": link})))
}

/// A due date as the list sorts it. Empty text takes the date away.
fn said_due(said: Option<&str>) -> Result<Option<String>, super::ApiError> {
    match said.map(str::trim) {
        None => Ok(None),
        Some("") => Ok(Some(String::new())),
        Some(said) => crate::schedule::due_date(said, chrono::Local::now()).map(Some).map_err(|_| super::bad("Give the due date as YYYY-MM-DD, or say it like \"tomorrow\" or \"friday\".")),
    }
}

pub(super) async fn add_task(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let title = b.get("title").and_then(|c| c.as_str()).map(str::trim).filter(|c| !c.is_empty()).ok_or_else(|| super::bad("Give the task a title."))?;
    let due = said_due(b.get("due").and_then(|d| d.as_str()))?.filter(|d| !d.is_empty());
    let id = st.app.store.add_task(title, "", 2, due.as_deref())?;
    if b.get("owner").and_then(|o| o.as_str()) == Some("heron") {
        st.app.store.set_task_owner(id, "heron")?;
    }
    Ok(Json(json!({"id": id})))
}

pub(super) async fn update_task(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Value>) -> super::ApiResult {
    let s = |k: &str| b.get(k).and_then(|v| v.as_str());
    let title = b.get("title").and_then(|v| v.as_str()).map(str::trim);
    if b.get("title").is_some() && title.unwrap_or("").is_empty() {
        return Err(super::bad("Give the task a title."));
    }
    if s("status").is_some_and(|status| !["open", "in_progress", "done"].contains(&status)) {
        return Err(super::bad("A task is open, in_progress or done."));
    }
    let due = said_due(s("due"))?;
    if let Some(owner) = s("owner") {
        st.app.store.set_task_owner(id, owner)?;
    }
    let updated = st.app.store.update_task(id, title, s("notes"), s("status"), b.get("priority").and_then(|p| p.as_i64()).map(|p| p.clamp(1, 3)), due.as_deref())?;
    if !updated {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That task is no longer on the list.".into()));
    }
    // The owner's own words, or words the owner has read and kept.
    if title.is_some() || s("notes").is_some() {
        st.app.store.set_task_outside(id, false)?;
    }
    Ok(Json(json!({"updated": true})))
}

pub(super) async fn delete_task(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    match st.app.store.delete_task(id) {
        Ok(removed) => Ok(Json(json!({"deleted": removed.is_some(), "plans_removed": removed.unwrap_or(0)}))),
        Err(e) if e.downcast_ref::<crate::store::TaskBusy>().is_some() => Err(super::ApiError(StatusCode::CONFLICT, format!("{e:#}"))),
        Err(e) => Err(e.into()),
    }
}

pub(super) async fn list_schedules(State(st): super::S) -> super::ApiResult {
    let items: Vec<Value> = st
        .app
        .store
        .list_schedules()?
        .into_iter()
        .map(|s| {
            let trigger = if s.cron.starts_with('@') { Some(crate::schedule::describe_trigger(&s.cron)) } else { None };
            let workflow = if s.workflow.is_empty() { None } else { serde_json::from_str::<Value>(&s.workflow).ok().and_then(|w| crate::workflow::Workflow::parse(&w).ok()) };
            let mut v = json!(s);
            v["trigger"] = json!(trigger);
            if let Some(page) = st.app.page_summary(&s) {
                v["page"] = page;
            }
            v["outline"] = json!(workflow.as_ref().map(|w| w.describe()));
            v["uses_model"] = json!(workflow.as_ref().map(|w| w.uses_model()));
            v.as_object_mut().map(|o| o.remove("workflow"));
            v
        })
        .collect();
    Ok(Json(json!(items)))
}

pub(super) async fn add_schedule(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let s = |k: &str| b.get(k).and_then(|v| v.as_str()).map(str::trim).filter(|v| !v.is_empty());
    let prompt = s("prompt").ok_or_else(|| super::bad("Describe what Heron should do."))?;
    let when_text = s("when").ok_or_else(|| super::bad("Say when it should run, e.g. \"tomorrow 9:00\", \"daily 08:00\" or \"when an email arrives from Maria\"."))?;
    let name = s("name").map(|n| n.to_string()).unwrap_or_else(|| crate::util::preview(prompt, 40));
    let quiet = b.get("quiet").and_then(|q| q.as_bool()).unwrap_or(false);
    // What this job may do while nobody is watching. Granted here by the user, never by the agent.
    let allow = grants_for(s("may").unwrap_or("read")).ok_or_else(|| super::bad("Unknown permission level for this reminder."))?;
    let id = match crate::schedule::parse_trigger(when_text) {
        Some(trigger) => {
            if let Some(why) = crate::sources::trigger_problem(&st.app.cfg(), &st.app.store, &trigger) {
                return Err(super::bad(why));
            }
            crate::page_watch::may_add(&st.app.store, &trigger).await.map_err(|e| super::bad(&e.to_string()))?;
            st.app.store.add_trigger(&name, &trigger, prompt, allow)?
        }
        None => {
            let when = crate::schedule::parse_when(when_text, chrono::Local::now())?;
            st.app.store.add_schedule(&name, &when.cron, prompt, when.next_run, allow)?
        }
    };
    st.app.store.finish_or_remove_schedule(id, st.app.store.set_schedule_quiet(id, quiet))?;
    st.app.wake_idle();
    Ok(Json(json!({"id": id})))
}

pub(super) fn grants_for(may: &str) -> Option<&'static str> {
    match may {
        "read" => Some(""),
        "write" => Some("write_file:*\nedit_file:*"),
        "commands" => Some("write_file:*\nedit_file:*\nshell:*"),
        _ => None,
    }
}

/// What Heron sees on a page, before a watch is made for it.
pub(super) async fn look_at_page(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let url = b.get("url").and_then(|u| u.as_str()).map(str::trim).filter(|u| !u.is_empty()).ok_or_else(|| super::bad("Paste the page's link."))?;
    Ok(Json(st.app.preview_page(url).await.map_err(|e| super::bad(&e.to_string()))?))
}

/// Watch a page. Without a `prompt`, Heron only tells the owner; with one, it does that as a
/// triggered job, with the page as outside content.
pub(super) async fn add_page_watch(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let s = |k: &str| b.get(k).and_then(|v| v.as_str()).map(str::trim).unwrap_or("");
    let mut when = b.get("when").cloned().unwrap_or(Value::Null);
    // An amount as the owner typed it: "49,90" or "$1,299".
    if let Some(typed) = when.get("amount").and_then(|a| a.as_str()) {
        let typed = crate::page_watch::price::typed(typed).ok_or_else(|| super::bad("Type an amount, like 50 or 49.90."))?;
        when["amount"] = json!(typed.amount);
        if !typed.currency.is_empty() {
            let chosen = when.get("currency").and_then(|c| c.as_str()).unwrap_or("").to_string();
            if !typed.same_currency(&chosen) {
                return Err(super::bad(&format!("The amount is in {}, and the price on the page is in {chosen}. Type the amount in {chosen}.", typed.currency)));
            }
            if chosen.is_empty() {
                when["currency"] = json!(typed.currency);
            }
        }
    }
    let when: crate::page_watch::When = serde_json::from_value(when).map_err(|_| super::bad("Say what should happen on the page."))?;
    let price = match b.get("price") {
        None | Some(Value::Null) => None,
        Some(pick) => Some(serde_json::from_value(pick.clone()).map_err(|_| super::bad("Pick one of the prices on the page."))?),
    };
    let watch = crate::page_watch::Watch {
        url: s("url").to_string(),
        once: b.get("once").and_then(|o| o.as_bool()).unwrap_or_else(|| when.once_by_default()),
        price: price.filter(|_| when.about_price()),
        every: b.get("every").and_then(|e| e.as_u64()).map_or(crate::page_watch::DEFAULT_EVERY, |e| e.min(u64::from(u32::MAX)) as u32),
        when,
    };
    let trigger = watch.trigger().map_err(|e| super::bad(&e.to_string()))?;
    crate::page_watch::may_add(&st.app.store, &trigger).await.map_err(|e| super::bad(&e.to_string()))?;
    let allow = grants_for(if s("may").is_empty() { "read" } else { s("may") }).ok_or_else(|| super::bad("Unknown permission level for this watch."))?;
    let name = if s("name").is_empty() { crate::util::preview(&watch.describe(), 80) } else { crate::util::preview(s("name"), 80) };
    let id = st.app.store.add_trigger(&name, &trigger, s("prompt"), allow)?;
    st.app.wake_idle();
    // The first look sets what later ones are compared with.
    let app = st.app.clone();
    tokio::spawn(async move {
        let _ = app.check_page_now(id, true).await;
    });
    Ok(Json(json!({"id": id})))
}

/// Change what a job may do while unattended. Only the user can do this, here.
pub(super) async fn update_schedule(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Value>) -> super::ApiResult {
    if let Some(enabled) = b.get("enabled").and_then(|v| v.as_bool()) {
        if enabled && st.app.store.get_schedule(id).is_some_and(|s| !s.enabled && s.cron.starts_with(crate::page_watch::PREFIX)) {
            crate::page_watch::room(&st.app.store).map_err(|e| super::bad(&e.to_string()))?;
        }
        if !st.app.store.set_schedule_enabled(id, enabled)? {
            if enabled && st.app.store.get_schedule(id).is_some_and(|job| job.cron.is_empty() && job.next_run.is_none()) {
                return Err(super::ApiError(StatusCode::CONFLICT, "This one-time job has finished. Choose a new time.".into()));
            }
            return Err(super::ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into()));
        }
        st.app.wake_idle();
        return Ok(Json(json!({"ok": true, "enabled": enabled})));
    }
    let may = b.get("may").and_then(|m| m.as_str()).and_then(grants_for).ok_or_else(|| super::bad("Unknown permission level."))?;
    if !st.app.store.set_schedule_allow(id, may)? {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into()));
    }
    Ok(Json(json!({"ok": true})))
}

pub(super) async fn create_hook(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let name = b.get("name").and_then(|v| v.as_str()).unwrap_or("");
    if !crate::webhook::check_name(name) {
        return Err(super::bad("The hook name uses lowercase letters, digits, and dashes."));
    }
    let job = b.get("job").and_then(|v| v.as_i64()).ok_or_else(|| super::bad("Name the job this hook starts."))?;
    if st.app.store.get_schedule(job).is_none() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into()));
    }
    let token = uuid::Uuid::new_v4().simple().to_string();
    let secret = uuid::Uuid::new_v4().simple().to_string();
    st.app.store.remove_hook(name)?;
    st.app.store.kv_set(&format!("hook:{name}:token"), &token)?;
    st.app.store.kv_set(&format!("hook:{name}:secret"), &secret)?;
    st.app.store.kv_set(&format!("hook:{name}:job"), &job.to_string())?;
    st.app.store.audit("", "hook_create", name, "allowed", "token stored");
    Ok(Json(json!({"name": name, "job": job, "token": token, "secret": secret})))
}

/// The hooks there are and the job each one starts. Their token and secret are shown only once, when made.
pub(super) async fn list_hooks(State(st): super::S) -> super::ApiResult {
    let hooks: Vec<Value> = st.app.store.hooks()?.into_iter().map(|(name, job)| json!({"name": name, "job": job, "job_name": st.app.store.get_schedule(job).map(|j| j.name)})).collect();
    Ok(Json(json!(hooks)))
}

pub(super) async fn delete_hook(State(st): super::S, Path(name): Path<String>) -> std::result::Result<StatusCode, super::ApiError> {
    if !crate::webhook::check_name(&name) || !st.app.store.remove_hook(&name)? {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "There is no such hook.".into()));
    }
    st.app.store.audit("", "hook_delete", &name, "allowed", "");
    Ok(StatusCode::NO_CONTENT)
}

/// Marks a hook's run as finished, however it ends.
struct HookRun(Arc<super::ServerState>, String);

impl Drop for HookRun {
    fn drop(&mut self) {
        self.0.hooks_running.lock().unwrap_or_else(|e| e.into_inner()).remove(&self.1);
    }
}

/// A loopback caller with the hook token and HMAC. The body is outside content and is not repeated.
pub(super) async fn trigger_hook(State(st): super::S, Path(name): Path<String>, headers: HeaderMap, body: axum::body::Bytes) -> super::ApiResult {
    if st.loopback_only && !super::auth::request_is_local(&headers) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "Hooks answer only on this computer.".into()));
    }
    let store = &st.app.store;
    let saved = |part: &str| if crate::webhook::check_name(&name) { store.kv_get(&format!("hook:{name}:{part}")).unwrap_or_default() } else { String::new() };
    let header = |name: &str| headers.get(name).and_then(|v| v.to_str().ok()).unwrap_or("");
    let shown = crate::webhook::Presented { token: header("x-heron-hook-token"), timestamp: header("x-heron-timestamp"), signature: header("x-heron-signature") };
    let now = crate::util::now_ts();
    // One answer for every reason, so it says nothing about which hooks there are.
    let refused = || super::ApiError(StatusCode::UNAUTHORIZED, "This delivery was not accepted. Check the hook's name, its token, the time and the signature.".into());
    let untrusted = crate::webhook::accept(&saved("token"), &saved("secret"), &shown, now, &body).ok_or_else(refused)?;
    let job = saved("job").parse().ok().and_then(|id| store.get_schedule(id)).ok_or_else(refused)?;
    let not_now = |why: &str| super::ApiError(StatusCode::CONFLICT, why.into());
    if st.app.paused() {
        return Err(not_now("Heron is paused, so nothing was started."));
    }
    if !job.enabled {
        return Err(not_now("This job is turned off, so nothing was started."));
    }
    if !st.hooks_running.lock().unwrap_or_else(|e| e.into_inner()).insert(name.clone()) {
        return Err(not_now("The last delivery is still being worked on."));
    }
    let run = HookRun(st.clone(), name.clone());
    let mut first = false;
    store.kv_update(&format!("hook:{name}:seen"), |old| {
        let mut seen = old.and_then(|raw| serde_json::from_str(&raw).ok()).unwrap_or_default();
        first = crate::webhook::first_time(&mut seen, shown.timestamp, &body, now);
        json!(seen).to_string()
    })?;
    if !first {
        return Err(not_now("This delivery was already accepted."));
    }
    let text = String::from_utf8_lossy(&untrusted.0).chars().take(8_000).collect::<String>();
    let app = st.app.clone();
    tokio::spawn(async move {
        let _ = app.run_hook(job.id, text).await;
        drop(run);
    });
    Ok(Json(json!({"started": true})))
}

pub(super) async fn run_schedule(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let job = st.app.store.get_schedule(id).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into()))?;
    if !job.enabled && job.cron.starts_with(crate::page_watch::PREFIX) {
        return Err(super::ApiError(StatusCode::CONFLICT, "This watch is off. Turn it on first.".into()));
    }
    let app = st.app.clone();
    tokio::spawn(async move {
        let _ = app.run_now(id).await;
    });
    Ok(Json(json!({"started": true})))
}

/// What each step of a saved automation would do. Nothing runs, and no run is recorded.
pub(super) async fn dry_run_schedule(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let job = st.app.store.get_schedule(id).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into()))?;
    let report = crate::dry_run::schedule(&st.app, &job).map_err(|e| super::bad(&format!("{e:#}")))?;
    Ok(Json(json!(report)))
}

#[derive(Deserialize)]
pub(super) struct ScheduleRunsQuery {
    limit: Option<usize>,
}

/// A schedule's recent runs, newest first, from both records: `job_runs` (a plain job's runs) and
/// `runs` (an automation's step record). `session_id` is the conversation the run wrote to, null when
/// the run is older than the link or the conversation was deleted.
pub(super) async fn schedule_runs(State(st): super::S, Path(id): Path<i64>, Query(q): Query<ScheduleRunsQuery>) -> super::ApiResult {
    let limit = q.limit.unwrap_or(10).clamp(1, 50);
    let mut rows: Vec<Value> = st
        .app
        .store
        .schedule_job_runs(id, limit)?
        .into_iter()
        .map(|(ts, finished_at, status, note, session_id)| json!({"source": "job", "ts": ts, "finished_at": finished_at, "status": status, "note": note, "tokens": 0, "record": {}, "session_id": session_id}))
        .collect();
    for (ts, status, tokens, record) in st.app.store.list_runs(id, limit)? {
        let record = serde_json::from_str::<Value>(&record).unwrap_or(Value::Null);
        let session_id = record["session_id"].as_str().filter(|sid| st.app.store.session_exists(sid)).map(String::from);
        rows.push(json!({"source": "automation", "ts": ts, "finished_at": ts, "status": status, "note": "", "tokens": tokens, "record": record, "session_id": session_id}));
    }
    rows.sort_by_key(|row| std::cmp::Reverse(row["ts"].as_i64().unwrap_or(0)));
    rows.truncate(limit);
    Ok(Json(json!(rows)))
}

pub(super) async fn delete_schedule(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    Ok(Json(json!({"deleted": st.app.store.remove_schedule(id)?})))
}

pub(super) async fn get_inbox(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!(st.app.store.inbox(false, 100)?)))
}

/// Mark the messages in `ids` as read, or all of them when none are named.
pub(super) async fn read_inbox(State(st): super::S, body: Option<Json<Value>>) -> super::ApiResult {
    match body.as_ref().and_then(|b| b.get("ids")) {
        Some(ids) => {
            let ids: Vec<i64> = serde_json::from_value(ids.clone()).map_err(|_| super::bad("`ids` is a list of message numbers."))?;
            st.app.store.mark_inbox_shown(&ids)?;
        }
        None => st.app.store.mark_inbox_read()?,
    }
    Ok(Json(json!({"ok": true})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/tasks", get(list_tasks).post(add_task))
        .route("/tasks/slack", post(add_slack_task))
        .route("/tasks/{id}/slack", post(open_slack_task))
        .route("/tasks/{id}", post(update_task).delete(delete_task))
        .merge(super::model_privacy::routes())
        .route("/schedules", get(list_schedules).post(add_schedule))
        .route("/schedules/{id}", post(update_schedule).delete(delete_schedule))
        .route("/schedules/{id}/run", post(run_schedule))
        .route("/schedules/{id}/dry-run", get(dry_run_schedule))
        .route("/schedules/{id}/runs", get(schedule_runs))
        .route("/page-watches", post(add_page_watch))
        .route("/page-watches/look", post(look_at_page))
        .route("/recipes", get(super::recipes_api::list_recipes))
        .route("/recipes/preview", post(super::recipes_api::preview_recipe))
        .route("/recipes/dry-run", post(super::recipes_api::dry_run_recipe))
        .route("/recipes/import", post(super::recipes_api::import_recipe))
        .route("/recipes/export/{id}", get(super::recipes_api::export_recipe))
        .route("/inbox", get(get_inbox))
        .route("/inbox/read", post(read_inbox))
}

/// Making, listing and deleting webhooks. Only while [`crate::webhook::offered`].
pub(super) fn hook_routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/hooks", get(list_hooks).post(create_hook)).route("/hooks/{name}", axum::routing::delete(delete_hook))
}
