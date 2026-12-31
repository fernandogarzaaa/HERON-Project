use super::*;

const URL: &str = "https://api.openai.com/v1/responses";
const INVALID: &str = "OpenAI returned an unexpected review. The saved request will not be resubmitted.";

pub(super) fn body(cfg: &Config, window: Window, doc: &Document) -> Result<Vec<u8>> {
    doc.validate()?;
    ensure!(direct(cfg), "{UNSUPPORTED}");
    let mut body = json!({
        "model":cfg.llm.model,"instructions":INSTRUCTIONS,"input":crate::util::wrap_untrusted("document", &doc.text),
        "max_output_tokens":cfg.llm.max_tokens.clamp(16,1536),
        "service_tier":"default", "prompt_cache_options":{"mode":"explicit"}, "store":false, "stream":false,
    });
    if window != Window::Standard {
        ensure!(doc.nonurgent && !doc.strict_retention, "This document cannot use delayed processing.");
        body["background"] = json!(true);
        body["background_options"] = json!({"completion_window":window});
    }
    Ok(serde_json::to_vec(&body)?)
}

pub(super) enum Action<'a> {
    Submit(Vec<u8>),
    Poll(&'a str),
}

fn valid_id(id: &str) -> bool {
    id.starts_with("resp_") && id.len() > 5 && id.len() <= 200
        && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

pub(super) fn prepare(client: &reqwest::Client, key: &str, action: Action<'_>) -> Result<reqwest::Request> {
    let request = match action {
        Action::Submit(data) => client.post(URL).header("content-type", "application/json").body(data),
        Action::Poll(id) => {
            ensure!(valid_id(id), "{INVALID}");
            client.get(format!("{URL}/{id}"))
        }
    };
    request.bearer_auth(key).build().map_err(|_| anyhow!("Check the OpenAI account. No request was sent."))
}

pub(super) async fn send(store: &Store, client: &reqwest::Client, request: reqwest::Request) -> Result<Value> {
    paid_text::record(store, &request, "");
    const UNKNOWN: &str = "OpenAI could not confirm this review. It remains saved. Heron won’t submit it again.";
    let interrupted = || anyhow!(UNKNOWN);
    let mut reply = if request.method() == reqwest::Method::POST {
        crate::llm::resumption::send_once(client, request, "OpenAI", UNKNOWN).await?
    } else {
        let reply = client.execute(request).await.map_err(|_| interrupted())?;
        ensure!(reply.status().is_success(), "The review is unavailable or expired. Checking its status won’t submit a new request.");
        reply
    };
    let mut data = vec![];
    while let Some(bytes) = reply.chunk().await.map_err(|_| interrupted())? {
        ensure!(data.len() + bytes.len() <= 2 * 1024 * 1024, "{INVALID}");
        data.extend_from_slice(&bytes);
    }
    serde_json::from_slice(&data).map_err(|_| interrupted())
}

fn answer(raw: &Value) -> Option<String> {
    let mut parts = vec![];
    for item in raw["output"].as_array()? {
        match item["type"].as_str()? {
            "reasoning" => continue,
            "message" if item["role"] == "assistant" && item["status"] == "completed" => {
                for part in item["content"].as_array()? {
                    if part["type"] != "output_text" { return None; }
                    parts.push(part["text"].as_str()?);
                }
            }
            _ => return None,
        }
    }
    let text = parts.join("\n\n");
    (!text.trim().is_empty() && text.len() <= 128 * 1024).then_some(text)
}

fn usage(raw: &Value) -> Option<Usage> {
    let u = &raw["usage"];
    let details = &u["input_tokens_details"];
    let count = |value: &Value| value.as_u64().filter(|n| *n <= 10_000_000);
    let optional = |value: &Value| if value.is_null() { Some(0) } else { count(value) };
    let usage = Usage {
        prompt_tokens: count(&u["input_tokens"])?,
        completion_tokens: count(&u["output_tokens"])?,
        cache_read_tokens: optional(&details["cached_tokens"])?,
        cache_creation_tokens: optional(&details["cache_write_tokens"])?,
    };
    (usage.prompt_tokens >= usage.cache_read_tokens + usage.cache_creation_tokens).then_some(usage)
}

pub(super) fn result(store: &Store, raw: &Value, model: &str, previous: &ReviewState) -> Result<(ReviewState, Option<Usage>)> {
    let id = raw["id"].as_str().filter(|id| valid_id(id)).ok_or_else(|| anyhow!("{INVALID}"))?;
    ensure!(raw["object"] == "response", "{INVALID}");
    if let ReviewState::Waiting { response_id, .. } = previous {
        ensure!(response_id == id, "{INVALID}");
    }
    paid_text::check_reply_model(store, PROVIDER, model, raw["model"].as_str())?;
    let status = raw["status"].as_str().ok_or_else(|| anyhow!("{INVALID}"))?;
    let state = match status {
        "queued" | "in_progress" => {
            let active = status == "in_progress" || matches!(previous, ReviewState::Waiting { active:true, .. });
            return Ok((ReviewState::Waiting { response_id: id.to_string(), active }, None));
        }
        "completed" => match answer(raw) {
            Some(text) => ReviewState::Done { text },
            None => ReviewState::Stopped,
        },
        "cancelled" | "failed" | "incomplete" => ReviewState::Stopped,
        _ => anyhow::bail!("{INVALID}"),
    };
    let usage = usage(raw).filter(|u| status != "completed" || (u.prompt_tokens > 0 && u.completion_tokens > 0));
    Ok((state, usage))
}
