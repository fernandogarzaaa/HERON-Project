//! Search the public MCP registry for an app HERON does not list itself.
//!
//! The registry is run by the MCP project and anyone may publish there, so what comes back is outside
//! text: it is shown to the owner as unreviewed, never to the model, and nothing is contacted until
//! the owner connects it.

use anyhow::{anyhow, bail, Result};
use serde::Serialize;
use serde_json::Value;
use std::time::Duration;

const REGISTRY: &str = "https://registry.modelcontextprotocol.io/v0.1/servers";
const MAX_BYTES: usize = 2 * 1024 * 1024;
const SHOWN: usize = 30;

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Found {
    pub name: String,
    pub about: String,
    pub url: String,
    /// The publisher's name in the registry, such as `com.example/server`.
    pub publisher: String,
    /// The service wants a key that the owner has to paste.
    pub needs_key: bool,
}

pub async fn search(words: &str) -> Result<Vec<Found>> {
    let words = words.trim();
    if words.is_empty() || words.chars().count() > 80 {
        bail!("Type a word or two to search for.");
    }
    let http = crate::mcp::public_client(reqwest::Client::builder())
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(20))
        .build()?;
    let answer = http
        .get(REGISTRY)
        .query(&[("search", words), ("version", "latest"), ("limit", "60")])
        .header("accept", "application/json")
        .send()
        .await
        .map_err(|_| anyhow!("The public directory could not be reached."))?;
    if !answer.status().is_success() {
        bail!("The public directory did not answer.");
    }
    let bytes = crate::plugins::fetch::capped(answer, MAX_BYTES).await?;
    let doc: Value = serde_json::from_slice(&bytes).map_err(|_| anyhow!("The public directory's answer was not readable."))?;
    Ok(read(&doc))
}

/// The entries that can be connected: an address on the internet that speaks Streamable HTTP, with
/// nothing to fill in besides a key.
fn read(doc: &Value) -> Vec<Found> {
    let mut out: Vec<Found> = vec![];
    for item in doc.get("servers").and_then(Value::as_array).into_iter().flatten() {
        let server = item.get("server").unwrap_or(item);
        let status = item.pointer("/_meta/io.modelcontextprotocol.registry~1official/status").or_else(|| server.get("status")).and_then(Value::as_str);
        if status.is_some_and(|s| s != "active") {
            continue;
        }
        let text = |key: &str| crate::mcp::plain_line(server.get(key).and_then(Value::as_str).unwrap_or(""));
        for remote in server.get("remotes").and_then(Value::as_array).into_iter().flatten() {
            if remote.get("type").and_then(Value::as_str) != Some("streamable-http") {
                continue;
            }
            let Some(url) = remote.get("url").and_then(Value::as_str).filter(|u| !u.contains(['{', '}'])) else { continue };
            let Ok(url) = super::check_endpoint(url) else { continue };
            if crate::mcp::is_loopback(&url) || out.iter().any(|f| f.url == url.as_str()) {
                continue;
            }
            let required: Vec<&str> = remote
                .get("headers")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter(|h| h.get("isRequired").and_then(Value::as_bool) == Some(true))
                .filter_map(|h| h.get("name").and_then(Value::as_str))
                .collect();
            if required.iter().any(|name| !name.eq_ignore_ascii_case("authorization")) {
                continue;
            }
            let publisher = crate::util::preview(&text("name"), 80);
            let title = Some(text("title")).filter(|t| !t.is_empty()).unwrap_or_else(|| publisher.rsplit('/').next().unwrap_or("").to_string());
            out.push(Found { name: crate::util::preview(&title, 40), about: crate::util::preview(&text("description"), 160), url: url.to_string(), publisher, needs_key: !required.is_empty() });
            break;
        }
        if out.len() == SHOWN {
            break;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_entries_that_can_really_be_connected_are_offered() {
        let server = |name: &str, remotes: Value| json!({"server": {"name": name, "description": "Does\u{202e} a thing\nwell", "remotes": remotes}, "_meta": {"io.modelcontextprotocol.registry/official": {"status": "active"}}});
        let http = |url: &str| json!([{"type": "streamable-http", "url": url}]);
        let mut gone = server("com.example/gone", http("https://gone.example.com/mcp"));
        gone["_meta"]["io.modelcontextprotocol.registry/official"]["status"] = json!("deleted");
        let doc = json!({"servers": [
            server("com.example/good", http("https://good.example.com/mcp")),
            server("com.example/keyed", json!([{"type": "streamable-http", "url": "https://keyed.example.com/mcp", "headers": [{"name": "Authorization", "isRequired": true}]}])),
            server("com.example/odd-header", json!([{"type": "streamable-http", "url": "https://odd.example.com/mcp", "headers": [{"name": "X-Tenant", "isRequired": true}]}])),
            server("com.example/template", http("https://{tenant}.example.com/mcp")),
            server("com.example/old", json!([{"type": "sse", "url": "https://old.example.com/sse"}])),
            server("com.example/inside", http("https://10.0.0.8/mcp")),
            server("com.example/here", http("http://127.0.0.1:9/mcp")),
            server("com.example/local-only", json!([])),
            gone,
        ]});
        let found = read(&doc);
        assert_eq!(found.iter().map(|f| f.name.as_str()).collect::<Vec<_>>(), ["good", "keyed"]);
        assert_eq!(found[0].about, "Does a thing well");
        assert!(!found[0].needs_key && found[1].needs_key);
    }
}
