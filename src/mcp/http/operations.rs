use super::*;
use crate::permissions::{Call, Verdict};
use std::sync::Weak;

mod month;
pub(super) use month::MonthRequest;

const TASKS: &str = "io.modelcontextprotocol/tasks";
const CLIENT_CAPS: &str = "io.modelcontextprotocol/clientCapabilities";
const MAX_OPERATIONS: usize = 8;
const MAX_POLLS: u8 = 30;
const MAX_AGE_MS: u64 = 30 * 60 * 1000;
const MIN_POLL_MS: u64 = 2000;

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct OperationRequest {
    id: String,
    action: Action,
    month: Option<String>,
}

impl OperationRequest {
    pub(crate) fn supplies_input(&self) -> bool {
        matches!(self.action, Action::Month | Action::Decline)
    }
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "snake_case")]
enum Action {
    Poll,
    Cancel,
    Month,
    Decline,
}

#[derive(Clone)]
struct Lookup {
    tool: String,
    full_name: String,
    signature: String,
    summary: String,
    account: u64,
    app: Weak<AppRules>,
    ctx: ToolCtx,
}

impl Lookup {
    fn matches(&self, other: &Lookup) -> bool {
        self.tool == other.tool && self.signature == other.signature
    }

    fn same_account(&self, client: &HttpMcpClient) -> bool {
        client.account_epoch() == self.account && !client.closed.load(Ordering::SeqCst)
    }

    fn current(&self, client: &HttpMcpClient) -> bool {
        let Some(app) = self.app.upgrade() else { return false };
        let ctx = &self.ctx;
        let call = Call { tool: &self.full_name, summary: &self.summary, effect: Effect::LocalRead, read_target: None };
        self.same_account(client)
            && !app.changed.load(Ordering::SeqCst)
            && !app.signed_out.load(Ordering::SeqCst)
            && app.free.read().unwrap_or_else(|e| e.into_inner()).contains(&self.tool)
            && !ctx.from_phone
            && ctx.store.session_origin(&ctx.session_id).as_deref() == Some("user")
            && crate::agents::session_agent(&ctx.store, &ctx.session_id) == "heron"
            && !crate::show::borrowed(&ctx.store, &ctx.session_id)
            && !crate::egress::gate::holds_secret(ctx)
            && ctx.store.live_policy().is_some_and(|policy| matches!(policy.decide(&call, ctx), Verdict::Allow))
    }
}

#[derive(Clone, Copy, PartialEq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
enum State {
    Working,
    CancelUnknown,
    CancelUnavailable,
    Cancelling,
    Finishing,
    Completed,
    Failed,
    Cancelled,
    Stopped,
}

#[derive(Clone)]
pub(super) struct Pending {
    lookup: Lookup,
    task: String,
    created: i64,
    updated: i64,
    expires: Instant,
    next: Instant,
    interval: Duration,
    polls: u8,
    state: State,
    message: String,
}

fn timestamp(reply: &Value, key: &str) -> Result<i64> {
    let raw = reply[key].as_str().ok_or_else(|| anyhow!("Missing task timestamp."))?;
    Ok(chrono::DateTime::parse_from_rfc3339(raw)?.timestamp_millis())
}

impl Pending {
    fn begin(lookup: Lookup, response: &Value, client: &HttpMcpClient) -> Result<Self> {
        let task = response["taskId"].as_str()
            .filter(|id| (1..=256).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_graphic()))
            .ok_or_else(|| anyhow!("The app returned an invalid task ID."))?;
        let now = Instant::now();
        let created = timestamp(response, "createdAt")?;
        let mut item = Self {
            lookup, task: task.into(), created, updated: created,
            expires: now + Duration::from_millis(MAX_AGE_MS), next: now,
            interval: Duration::from_millis(MIN_POLL_MS), polls: 0, state: State::Working, message: String::new(),
        };
        item.observe(response, client)?;
        Ok(item)
    }

    fn observe(&mut self, reply: &Value, client: &HttpMcpClient) -> Result<()> {
        let now = chrono::Utc::now().timestamp_millis();
        let updated = timestamp(reply, "lastUpdatedAt")?;
        if reply["taskId"] != self.task || timestamp(reply, "createdAt")? != self.created
            || updated < self.updated || updated > now + 60_000
        {
            bail!("This update does not match the original task.");
        }
        let ttl = match reply.get("ttlMs") {
            Some(Value::Null) => MAX_AGE_MS,
            Some(v) => v.as_u64().ok_or_else(|| anyhow!("Invalid task lifetime."))?.min(MAX_AGE_MS),
            None => bail!("Missing task lifetime."),
        };
        let left = self.created.saturating_add(ttl as i64).saturating_sub(now);
        if left <= 0 || ttl == 0 {
            bail!("This task expired.");
        }
        self.expires = self.expires.min(Instant::now() + Duration::from_millis(left as u64));
        self.updated = updated;
        self.schedule(reply)?;
        self.message = self.safe(reply["statusMessage"].as_str().unwrap_or(""));
        match reply["status"].as_str() {
            Some("working") if reply.get("inputRequests").is_none() && reply.get("result").is_none() && reply.get("error").is_none() => {
                if self.state == State::CancelUnknown {
                    self.state = State::Working;
                }
            }
            Some("completed" | "failed" | "cancelled") if reply["resultType"] == "task" => self.state = State::Finishing,
            Some("completed") if reply.get("inputRequests").is_none() && reply.get("error").is_none() => {
                let result = &reply["result"];
                if result.get("isError").is_some_and(|flag| !flag.is_boolean())
                    || result.get("error").is_some() || result.get("inputRequests").is_some()
                {
                    bail!("The service did not confirm the final tool result.");
                }
                self.message = self.safe(&client.completed_tool_text(result)?);
                self.state = if result["isError"] == true { State::Failed } else { State::Completed };
            }
            Some("failed") if reply["error"].is_object() && reply.get("result").is_none()
                && reply.get("inputRequests").is_none() => self.state = State::Failed,
            Some("cancelled") if reply.get("result").is_none() && reply.get("error").is_none()
                && reply.get("inputRequests").is_none() => self.state = State::Cancelled,
            _ => bail!("This task needs an unsupported response."),
        }
        Ok(())
    }

    fn safe(&self, text: &str) -> String {
        let redacted = crate::trace::redact::text(&text.replace(&self.task, "[hidden]"));
        crate::util::preview(&plain_line(&redacted), 800)
    }

    fn schedule(&mut self, reply: &Value) -> Result<()> {
        let interval = match reply.get("pollIntervalMs") {
            None => 5000,
            Some(n) => n.as_u64().ok_or_else(|| anyhow!("Invalid polling interval."))?,
        };
        self.interval = Duration::from_millis(interval.clamp(MIN_POLL_MS, MAX_AGE_MS));
        self.next = Instant::now() + self.interval;
        Ok(())
    }

    fn active(&self) -> bool {
        matches!(self.state, State::Working | State::CancelUnknown | State::CancelUnavailable | State::Cancelling | State::Finishing)
    }

    fn unresolved(&self) -> bool {
        self.active() || self.state == State::Stopped
    }

    fn stop(&mut self) {
        self.state = State::Stopped;
        self.message.clear();
    }

    fn visible(&self, client: &HttpMcpClient) -> bool {
        Instant::now() < self.expires && self.lookup.current(client)
    }

    fn view(&self, id: &str) -> Value {
        let delay = self.next.saturating_duration_since(Instant::now()).as_millis() as u64 + 1;
        json!({"id":id,"tool":self.lookup.tool,"state":self.state,"message":self.message,"after_ms":delay})
    }
}

impl HttpMcpClient {
    fn operations(&self) -> std::sync::MutexGuard<'_, BTreeMap<String, Pending>> {
        let mut entries = self.operations.lock().unwrap_or_else(|e| e.into_inner());
        entries.retain(|_, item| item.visible(self));
        entries
    }

    pub(crate) fn clear_operations(&self) {
        self.operations.lock().unwrap_or_else(|e| e.into_inner()).clear();
        self.month.lock().unwrap_or_else(|e| e.into_inner()).take();
    }

    pub(crate) fn operation_views(&self) -> Vec<Value> {
        let entries = self.operations();
        let mut views: Vec<_> = entries.iter().map(|(id, item)| item.view(id)).collect();
        if let Some(form) = self.current_month().as_ref() {
            views.insert(0, form.view());
        }
        views
    }

    #[cfg(test)]
    pub(crate) fn allow_next_poll_for_test(&self) {
        for item in self.operations().values_mut() {
            item.next = Instant::now();
        }
    }

    async fn lookup_capabilities(&self) -> Result<Value> {
        let spec = self.rpc("server/discover", json!({}), true).await.map_err(|err| self.plain(err))?;
        if spec["resultType"] != "complete"
            || !spec["protocolVersions"].as_array().is_some_and(|v| v.iter().any(|n| n == PROTOCOL_VERSION))
            || !spec["capabilities"]["tools"].is_object()
        {
            return Ok(Value::Null);
        }
        Ok(spec["capabilities"].clone())
    }

    pub(crate) async fn advance(self: &Arc<Self>, hub: &crate::connect::Hub, app: &str, request: OperationRequest) -> Result<()> {
        if request.supplies_input() {
            return self.answer_month(request);
        }
        if request.month.is_some() {
            bail!("The lookup does not take an input.");
        }
        let id = request.id;
        let mut entry = self.operations().get(&id).filter(|p| p.active()).cloned()
            .ok_or_else(|| anyhow!("The lookup is no longer active."))?;
        let method = match request.action {
            Action::Poll if Instant::now() >= entry.next && entry.polls < MAX_POLLS => "tasks/get",
            Action::Cancel if entry.state == State::Working => "tasks/cancel",
            _ => bail!("This lookup cannot take that request."),
        };
        hub.check_catalog(app, self, true).await?;
        if !entry.visible(self) {
            bail!("The original tool or account changed.");
        }
        let capabilities = self.lookup_capabilities().await?;
        if !capabilities["extensions"][TASKS].is_object() || !entry.visible(self) {
            bail!("The app or its access changed.");
        }
        self.budgets.admit(&entry.lookup.tool)?;
        {
            let mut entries = self.operations();
            let stored = entries.get_mut(&id).ok_or_else(|| anyhow!("The lookup has expired."))?;
            if method == "tasks/cancel" {
                entry.state = State::CancelUnknown;
            } else {
                entry.polls += 1;
                entry.next = Instant::now() + entry.interval;
            }
            *stored = entry.clone();
            if stored.polls >= MAX_POLLS {
                stored.stop();
            }
        }
        let params = json!({"taskId":entry.task,"_meta":{CLIENT_CAPS:{"extensions":{TASKS:{}}}}});
        let reply = self.rpc(method, params, true).await.map_err(|err| {
            if let (RpcError::TaskRejected(code), Some(stored)) = (&err, self.operations().get_mut(&id)) {
                match (method, *code) {
                    ("tasks/cancel", -32601) => stored.state = State::CancelUnavailable,
                    ("tasks/cancel", -32603) => {}
                    ("tasks/cancel", _) => stored.state = State::Working,
                    ("tasks/get", -32601 | -32602) => stored.stop(),
                    _ => {}
                }
            }
            self.plain(err)
        })?;
        if reply["resultType"] != "complete" {
            bail!("The service did not confirm this request.");
        }
        if method == "tasks/cancel" {
            if reply.as_object().is_none_or(|object| object.keys().any(|key| !matches!(key.as_str(), "resultType" | "_meta")))
                || reply.get("_meta").is_some_and(|meta| !meta.is_object())
            {
                bail!("The service did not acknowledge cancellation.");
            }
            entry.state = State::Cancelling;
        } else {
            if let Err(err) = entry.observe(&reply, self) {
                if let Some(stored) = self.operations().get_mut(&id) {
                    stored.stop();
                }
                return Err(err);
            }
            if entry.active() && entry.polls >= MAX_POLLS {
                entry.stop();
            }
        }
        let mut entries = self.operations();
        let stored = entries.get_mut(&id).ok_or_else(|| anyhow!("The original lookup is no longer available."))?;
        *stored = entry;
        Ok(())
    }
}

impl HttpTool {
    pub(super) async fn connected_call(&self, app: &Arc<AppRules>, args: &Value, ctx: &ToolCtx) -> Result<String> {
        let client = &self.client;
        let hub = app.hub.upgrade().ok_or_else(|| anyhow!("The app is no longer connected."))?;
        let read = self.risk(args, ctx) == Effect::LocalRead;
        let mut catalog = client.catalog_lock.lock().await;
        hub.check_catalog(&self.meta.server, client, false).await?;
        if app.changed.load(Ordering::SeqCst) {
            bail!("Review the changed tools under Plugins before using this app.");
        }
        client.ensure_open()?;
        let lookup = Lookup {
            tool: self.tool_name.clone(), full_name: self.full_name.clone(),
            signature: crate::journal::args_hash(args), summary: self.summary(args),
            account: client.account_epoch(), app: Arc::downgrade(app), ctx: ctx.clone(),
        };
        let eligible = !client.legacy.load(Ordering::SeqCst)
            && client.access.lock().unwrap_or_else(|e| e.into_inner()).is_some()
            && self.risk(args, ctx) == Effect::LocalRead && lookup.current(client);
        let mut params = json!({"name": self.tool_name, "arguments": args});
        if client.operations().values().any(|item| item.unresolved() && item.lookup.matches(&lookup))
            || client.current_month().as_ref().is_some_and(|item| item.matches(&lookup))
        {
            bail!("This lookup may still be in progress. Open Plugins to check it.");
        }
        let capabilities = if eligible { client.lookup_capabilities().await? } else { Value::Null };
        let supports_tasks = capabilities["extensions"][TASKS].is_object();
        let offers_form = capabilities.is_object() && lookup.may_ask() && client.current_month().is_none();
        if supports_tasks {
            params["_meta"][CLIENT_CAPS] = json!({"extensions":{TASKS:{}}});
            let reserved = client.current_month().as_ref().is_some_and(|form| form.reserves_task);
            let capacity = MAX_OPERATIONS - usize::from(reserved);
            let mut entries = client.operations();
            if entries.len() >= capacity {
                entries.retain(|_, item| item.unresolved());
            }
            if entries.len() >= capacity {
                bail!("Check recent lookups under Plugins or wait for one to expire before starting another.");
            }
        }
        if offers_form {
            params["_meta"][CLIENT_CAPS]["elicitation"] = json!({"form":{}});
        }
        if (eligible && !lookup.current(client)) || (read && self.risk(args, ctx) != Effect::LocalRead) {
            bail!("The app's lookup access changed.");
        }
        client.ensure_open()?;
        client.budgets.admit(&self.tool_name)?;
        let read_reply = |reply: Result<Value, RpcError>| {
            let current = if eligible { lookup.current(client) } else { lookup.same_account(client) };
            if !current {
                bail!("The connection or permissions changed. The request may have finished. Do not repeat it.");
            }
            reply.map_err(|err| client.plain(err))
        };
        let mut result = read_reply(client.rpc("tools/call", params.clone(), true).await)?;
        let mut month_response = None;
        if result["resultType"] == "input_required" && offers_form {
            let prompt = month::Prompt::read(&result)?;
            let (until, response) = client.ask_month(&lookup, supports_tasks)?;
            let choice = month_response.insert(response);
            drop(catalog);
            let answer = tokio::time::timeout_at(until.into(), choice.wait_for(Option::is_some)).await
                .ok().and_then(Result::ok).and_then(|value| (*value).clone())
                .ok_or_else(|| anyhow!("The report month was declined or expired."))?;
            catalog = client.catalog_lock.lock().await;
            hub.check_catalog(&self.meta.server, client, true).await?;
            if !lookup.current(client) || !lookup.may_ask() || self.risk(args, ctx) != Effect::LocalRead || Instant::now() >= until {
                bail!("The original lookup is no longer available.");
            }
            client.budgets.admit(&self.tool_name)?;
            prompt.answer(&mut params, answer);
            result = read_reply(client.rpc("tools/call", params, true).await)?;
        }
        if result["resultType"] == "task" && supports_tasks {
            let entry = Pending::begin(lookup, &result, client)?;
            let mut entries = client.operations();
            if entries.len() >= MAX_OPERATIONS || entries.values().any(|p| p.task == entry.task) {
                bail!("This lookup cannot be tracked safely.");
            }
            entries.insert(crate::server::new_token(), entry);
            drop(month_response);
            return Ok(format!("Open {} under Plugins to check the lookup. Do not start it again.", app.label));
        }
        drop(catalog);
        client.read_tool_result(&result)
    }
}
