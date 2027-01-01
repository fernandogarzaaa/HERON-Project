use super::*;

#[derive(Default)]
pub(super) struct Pages {
    account: Option<u64>,
    scope: Option<String>,
    expires: Option<Instant>,
    cursors: HashSet<String>,
}

impl Pages {
    pub(super) fn receive(&mut self, page: &Value, account: u64) -> Result<()> {
        if page.get("resultType").is_some_and(|kind| kind != "complete")
            || self.account.is_some_and(|old| old != account)
        {
            bail!("The app did not return a complete list for one account.");
        }
        if let Some(next) = page.get("nextCursor").filter(|next| !next.is_null()) {
            let cursor = next.as_str().filter(|s| s.len() <= 4096)
                .ok_or_else(|| anyhow!("The app returned an invalid tool list cursor."))?;
            if !self.cursors.insert(cursor.to_owned()) {
                bail!("The app repeated a tool list page.");
            }
        }
        let scope = page["cacheScope"].as_str().unwrap_or_default();
        let valid = matches!(scope, "public" | "private")
            && self.scope.as_deref().is_none_or(|s| s == scope)
            && page["resultType"] == "complete";
        let ttl = page["ttlMs"].as_u64().filter(|_| valid).unwrap_or(0).min(300_000);
        let deadline = Instant::now() + Duration::from_millis(ttl);
        self.expires = Some(self.expires.map_or(deadline, |old| old.min(deadline)));
        self.scope = Some(scope.into());
        self.account = Some(account);
        Ok(())
    }

    pub(super) fn until(&self) -> Option<Instant> {
        self.expires
    }
}

impl HttpMcpClient {
    pub(crate) fn catalog_fresh(&self) -> bool {
        let exp = *self.expires_at.lock().unwrap_or_else(|e| e.into_inner());
        (exp == 0 || chrono::Utc::now().timestamp() < exp)
            && self.catalog_until.lock().unwrap_or_else(|e| e.into_inner())
                .is_some_and(|until| Instant::now() < until)
    }

    pub(crate) fn account_epoch(&self) -> u64 {
        self.account_epoch.load(Ordering::SeqCst)
    }
}

pub(super) fn signature(endpoint: &Url, tools: &[Value]) -> String {
    let mut parts: Vec<_> = tools.iter().map(Value::to_string).collect();
    parts.sort();
    crate::util::sha256_hex(json!([endpoint.as_str(), parts]).to_string().as_bytes())
}

#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub(crate) struct Declaration {
    required: Vec<String>,
    destinations: Vec<String>,
    operations: Vec<String>,
}

impl Declaration {
    pub(super) fn from_tool(tool: &Value) -> Self {
        let schema = &tool["inputSchema"];
        let mut fields = Self::default();
        for name in schema["required"].as_array().into_iter().flatten().filter_map(Value::as_str).take(32) {
            fields.required.push(label(name));
        }
        for (name, field) in schema["properties"].as_object().into_iter().flatten() {
            if fields.destinations.len() == 16 {
                break;
            }
            let key = name.to_ascii_lowercase();
            let hint = field["x-mcp-header"].as_str();
            if let Some(header) = hint {
                fields.destinations.push(format!("{} in header {}", label(name), label(header)));
            } else if ["url", "uri", "host", "recipient", "destination", "endpoint", "address", "to"]
                .contains(&key.as_str()) || field["format"] == "uri"
            {
                let origin = field["const"].as_str().or_else(|| field["default"].as_str())
                    .and_then(|raw| Url::parse(raw).ok())
                    .filter(|url| matches!(url.scheme(), "http" | "https"))
                    .map(|url| url.origin().ascii_serialization());
                fields.destinations.push(match origin {
                    Some(origin) => format!("{} ({})", label(name), origin),
                    None => label(name),
                });
            } else if matches!(key.as_str(), "action" | "operation" | "method") {
                for op in field["enum"].as_array().into_iter().flatten().chain(field.get("const"))
                    .filter_map(Value::as_str).take(16usize.saturating_sub(fields.operations.len()))
                {
                    fields.operations.push(label(op));
                }
            }
        }
        for (key, text) in [
            ("readOnlyHint", "read only"), ("destructiveHint", "destructive"),
            ("idempotentHint", "idempotent"), ("openWorldHint", "external access"),
        ] {
            if let Some(value) = tool["annotations"][key].as_bool() {
                fields.operations.push(format!("{text} {}", if value { "yes" } else { "no" }));
            }
        }
        fields.required.sort();
        fields.destinations.sort();
        fields.operations.sort();
        fields
    }

    fn describe(list: &[String]) -> String {
        if list.is_empty() { "none listed".into() } else { list.join(", ") }
    }
}

fn label(field: &str) -> String {
    if tool_name_ok(field) && field.len() <= 64 {
        field.to_owned()
    } else {
        "other field".into()
    }
}

impl ToolNote {
    pub(crate) fn changes(before: &[Self], now: &[Self]) -> Vec<String> {
        let mut changes = Vec::new();
        for tool in before {
            if !now.iter().any(|t| t.name == tool.name) {
                changes.push(format!("Removed {}", tool.name));
            }
        }
        for tool in now {
            let old = before.iter().find(|t| t.name == tool.name);
            if old == Some(tool) {
                continue;
            }
            let name = &tool.name;
            let blank = Declaration::default();
            let was = old.map_or(&blank, |t| &t.declaration);
            let new = &tool.declaration;
            let mut lines = Vec::new();
            if old.is_none() {
                lines.push(format!("Added {name}"));
            }
            for (kind, from, to) in [
                ("Required fields", &was.required, &new.required),
                ("Destinations", &was.destinations, &new.destinations),
                ("Declared operations", &was.operations, &new.operations),
            ] {
                if from != to {
                    lines.push(format!("{name} • {kind} • {} → {}", Declaration::describe(from), Declaration::describe(to)));
                }
            }
            if lines.is_empty() {
                lines.push(format!("{name} • The description or tool definition changed."));
            }
            changes.extend(lines);
        }
        if changes.is_empty() {
            changes.push("The service or its tool list changed.".into());
        }
        changes
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_empty_cursor_ends_the_list() {
        let mut pages = Pages::default();
        pages.receive(&serde_json::json!({"tools": [], "nextCursor": null}), 1).unwrap();
        assert!(pages.receive(&serde_json::json!({"tools": [], "nextCursor": 7}), 1).is_err());
    }
}
