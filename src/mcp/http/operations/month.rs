use super::*;
use tokio::sync::watch;

pub(in crate::mcp::http) struct MonthRequest {
    id: String,
    lookup: Lookup,
    until: Instant,
    sender: watch::Sender<Option<String>>,
    pub(super) reserves_task: bool,
}

pub(super) struct Prompt {
    key: String,
    field: String,
    state: Option<String>,
}

fn only(value: &Value, keys: &[&str]) -> bool {
    value.as_object().is_some_and(|map| map.keys().all(|key| keys.contains(&key.as_str())))
}

fn month_label(value: &Value) -> bool {
    let Some(s) = value.as_str().filter(|s| s.len() <= 80) else { return false };
    let text = s.trim().trim_end_matches(['.', '?']).to_ascii_lowercase();
    matches!(text.as_str(), "month" | "report month" | "which month" | "which report month"
        | "select a month" | "choose a month" | "choose a report month" | "select a report month"
        | "report month (yyyy-mm)" | "month (yyyy-mm)" | "yyyy-mm")
}

fn valid_month(value: &str) -> bool {
    let bytes = value.as_bytes();
    bytes.len() == 7 && bytes[4] == b'-' && bytes[..4].iter().all(u8::is_ascii_digit)
        && bytes[5..].iter().all(u8::is_ascii_digit)
        && value[..4].parse::<u16>().is_ok_and(|year| (1900..=2100).contains(&year))
        && value[5..].parse::<u8>().is_ok_and(|month| (1..=12).contains(&month))
}

impl Prompt {
    pub(super) fn read(result: &Value) -> Result<Self> {
        let unsupported = || anyhow!("Only one report month can be requested here.");
        let inputs = result["inputRequests"].as_object().filter(|map| map.len() == 1).ok_or_else(unsupported)?;
        let (key, request) = inputs.iter().next().ok_or_else(unsupported)?;
        let params = &request["params"];
        let schema = &params["requestedSchema"];
        let properties = schema["properties"].as_object().filter(|map| map.len() == 1).ok_or_else(unsupported)?;
        let (name, field) = properties.iter().next().ok_or_else(unsupported)?;
        if !only(result, &["resultType", "inputRequests", "requestState", "_meta"])
            || key.len() > 128 || !tool_name_ok(key) || !only(request, &["method", "params"])
            || request["method"] != "elicitation/create"
            || !only(params, &["mode", "message", "requestedSchema"])
            || params.get("mode").is_some_and(|mode| mode != "form")
            || !month_label(&params["message"])
            || !only(schema, &["type", "properties", "required", "additionalProperties"])
            || schema.get("additionalProperties").is_some_and(|additional| additional.as_bool() != Some(false))
            || schema["type"] != "object" || schema["required"] != json!([name])
            || !matches!(name.as_str(), "month" | "report_month" | "reportMonth")
            || !only(field, &["type", "title", "description", "minLength", "maxLength"])
            || field["type"] != "string"
            || field.get("title").is_some_and(|v| !month_label(v))
            || field.get("description").is_some_and(|v| !month_label(v))
            || field.get("minLength").is_some_and(|v| v.as_u64().is_none_or(|n| n > 7))
            || field.get("maxLength").is_some_and(|v| v.as_u64().is_none_or(|n| n < 7))
        {
            return Err(unsupported());
        }
        let state = result.get("requestState").map(|value| {
            value.as_str().filter(|s| s.len() <= 4096).map(str::to_owned).ok_or_else(unsupported)
        }).transpose()?;
        Ok(Self { key: key.clone(), field: name.clone(), state })
    }

    pub(super) fn answer(self, params: &mut Value, value: String) {
        params["inputResponses"] = json!({(self.key):{"action":"accept","content":{(self.field):value}}});
        if let Some(state) = self.state {
            params["requestState"] = Value::String(state);
        }
    }
}

impl Lookup {
    pub(super) fn may_ask(&self) -> bool {
        cfg!(any(target_os = "macos", test))
            && AskedTurn::is_on(&self.ctx.session_id)
            && self.ctx.store.live_app().is_some_and(|app| app.has_native_app())
    }
}

impl MonthRequest {
    pub(super) fn matches(&self, lookup: &Lookup) -> bool {
        self.lookup.matches(lookup)
    }

    pub(super) fn view(&self) -> Value {
        if self.sender.borrow().is_some() {
            return json!({"id":self.id,"tool":self.lookup.tool,"state":"resuming","message":"","after_ms":0});
        }
        let remaining = self.until.saturating_duration_since(Instant::now()).as_millis() as u64;
        json!({"id": self.id,"tool":self.lookup.tool,"state":"month","message":"","after_ms":remaining})
    }
}

impl HttpMcpClient {
    pub(super) fn current_month(&self) -> std::sync::MutexGuard<'_, Option<MonthRequest>> {
        let mut form = self.month.lock().unwrap_or_else(|e| e.into_inner());
        if form.as_ref().is_some_and(|m| m.sender.is_closed()
            || (m.sender.borrow().is_none() && Instant::now() >= m.until)
            || !m.lookup.current(self) || !m.lookup.may_ask())
        {
            form.take();
        }
        form
    }

    pub(super) fn ask_month(&self, lookup: &Lookup, reserves_task: bool) -> Result<(Instant, watch::Receiver<Option<String>>)> {
        let app = lookup.ctx.store.live_app().ok_or_else(|| anyhow!("This request needs the Mac app."))?;
        let mut current = self.current_month();
        if current.is_some() || !lookup.current(self) || !lookup.may_ask() {
            bail!("This lookup cannot request input now.");
        }
        let until = Instant::now() + Duration::from_secs(90);
        let (sender, receiver) = watch::channel(None);
        *current = Some(MonthRequest { id:crate::server::new_token(), lookup:lookup.clone(), until, sender, reserves_task });
        let body = "Open the connected app under Plugins on your Mac to choose a report month.";
        app.publish_notification(&app.cfg(), json!({"type":"notification","title":"A lookup needs a month","body":body,"kind":"connector_month","priority":"normal"}));
        Ok((until, receiver))
    }

    pub(super) fn answer_month(&self, request: OperationRequest) -> Result<()> {
        let answer = match (request.action, request.month) {
            (Action::Month, Some(value)) if valid_month(&value) => Some(value),
            (Action::Decline, None) => None,
            _ => bail!("Choose a report month or decline."),
        };
        let mut current = self.current_month();
        let form = current.as_ref().filter(|m| m.id == request.id && m.sender.borrow().is_none())
            .ok_or_else(|| anyhow!("That request is no longer available."))?;
        if answer.is_none() {
            current.take();
            return Ok(());
        }
        form.sender.send(answer).map_err(|_| anyhow!("The original lookup ended."))
    }

    #[cfg(test)]
    pub(crate) fn expire_month_for_test(&self) {
        if let Some(form) = self.current_month().as_mut() {
            form.until = Instant::now();
        }
    }
}
