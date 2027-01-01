use super::*;
use crate::llm::Message;
use crate::store::answer_context::{Answer, Supplied};
use crate::store::{MemoryItem, Store};
use crate::util::{now_ts, sha256_hex};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Action {
    Inspect { position: Option<usize>, answer: String },
    Omit { ticket: String, memory_id: i64 },
}

#[derive(serde::Serialize, Deserialize)]
struct Ticket {
    id: String,
    expires: i64,
    position: usize,
    count: usize,
    record: String,
}

fn fingerprint(answer: &Answer, facts: &[MemoryItem]) -> Result<String> {
    let policies: Vec<_> = facts.iter().map(MemoryItem::policy_revision).collect();
    Ok(sha256_hex(&serde_json::to_vec(&(answer, policies))?))
}

fn stale() -> ApiError {
    ApiError(StatusCode::CONFLICT, "That answer or its memories changed. Reopen the answer to review them.".into())
}

fn allowed(store: &Store, id: &str) -> bool {
    store.session_origin(id).as_deref() == Some(crate::agent::Origin::User.as_str())
        && !crate::show::borrowed(store, id) && !crate::agents::runs_borrowed(store, id)
        && !crate::team::is_team(store, id) && !crate::team::is_member(store, id)
}

fn record(store: &Store, id: &str, messages: &[Message], position: usize) -> Result<Option<Answer>> {
    let Some(message) = messages.get(position) else { return Ok(None) };
    Ok(store.answer_records(id)?.into_iter().rev().find(|r| r.position == position && r.matches(message)))
}

fn display_position(messages: &[Message], first: Option<usize>) -> Option<usize> {
    let Some(first) = first else { return messages.len().checked_sub(1) };
    let mut entries = Vec::new();
    let mut in_reply = false;
    for (index, message) in messages.iter().enumerate() {
        if message.role == "user" {
            entries.push(None);
            in_reply = false;
        } else if message.role == "assistant" {
            if in_reply {
                entries.pop();
            }
            entries.push(message.tool_calls.is_empty().then_some(index));
            in_reply = true;
        }
    }
    entries.get(first).copied().flatten()
}

fn can_retry(store: &Store, id: &str, answer: &Answer, messages: &[Message]) -> Result<bool> {
    Ok(answer.destination.is_some() && answer.question(messages).is_some()
        && !crate::egress::gate::secret_in(store, id)?
        && store.kv_read(&format!("tainted:{id}"))?.is_none() && store.kv_read(&format!("words_outside:{id}"))?.is_none())
}

fn inspect(st: &ServerState, id: &str, messages: &[Message], first: Option<usize>, shown: &str) -> ApiResult {
    let store = &st.app.store;
    // Clients count from the first message they show, also those only the summary stands for.
    let earlier = if first.is_some() { store.earlier_messages(id)? } else { vec![] };
    let shown_messages: Vec<Message> = earlier.iter().chain(messages).cloned().collect();
    let position = display_position(&shown_messages, first).ok_or_else(stale)?;
    let position = position.checked_sub(earlier.len()).ok_or_else(stale)?;
    let Some(answer) = record(store, id, messages, position)? else {
        return Ok(Json(json!({"supplied": []})));
    };
    let raw = messages[position].text();
    let presented = crate::my_files::cite::reply(&st.app.cfg().home, id, &messages[..=position])
        .map(|(text, _)| text);
    let text = presented.as_deref().unwrap_or(raw).trim();
    if text.is_empty() || !shown.trim().ends_with(text) {
        return Err(stale());
    }
    let facts = store.supplied_facts(&answer.facts)?;
    let ticket = if !facts.is_empty() && facts.len() == answer.facts.len() && can_retry(store, id, &answer, messages)? {
        let ticket = Ticket {
            id: uuid::Uuid::new_v4().simple().to_string(),
            expires: facts.iter().filter_map(|m| m.valid_until).fold(now_ts() + 300, i64::min),
            position,
            count: messages.len(),
            record: fingerprint(&answer, &facts)?,
        };
        store.kv_set(&format!("answer_ticket:{id}"), &serde_json::to_string(&ticket)?)?;
        Some(ticket.id)
    } else {
        None
    };
    let snippets = facts.iter().map(|m| json!({
        "id": m.id, "snippet": crate::util::preview(&m.content, 180), "valid_until": m.valid_until,
    })).collect::<Vec<_>>();
    Ok(Json(json!({"supplied": snippets, "ticket": ticket})))
}

pub(super) fn omit(facts: &[MemoryItem], selected: i64, question: &str) -> std::result::Result<Vec<Supplied>, ApiError> {
    let fact = facts.iter().find(|m| m.id == selected).ok_or_else(stale)?;
    let omit_text = fact.content.trim().trim_end_matches('.').to_lowercase();
    let contains = |text: &str| (!omit_text.is_empty() && text.to_lowercase().contains(&omit_text))
        || text.split('#').skip(1).any(|part| part.split(|c: char| !c.is_ascii_digit()).next()
            .and_then(|digits| digits.parse::<i64>().ok()) == Some(selected));
    if contains(question) {
        return Err(bad("The question includes that fact. Ask again with different wording."));
    }
    Ok(facts.iter().filter(|m| m.id != selected && !contains(&m.content))
        .map(Supplied::from).collect())
}

async fn alternate(st: &ServerState, id: &str, messages: &[Message], ticket: &str, memory_id: i64) -> ApiResult {
    let store = &st.app.store;
    let key = format!("answer_ticket:{id}");
    let raw = store.kv_read(&key)?.filter(|v| !v.is_empty()).ok_or_else(stale)?;
    let saved: Ticket = serde_json::from_str(&raw)?;
    if saved.id != ticket || saved.expires <= now_ts() || saved.count != messages.len() {
        return Err(stale());
    }
    let answer = record(store, id, messages, saved.position)?.ok_or_else(stale)?;
    if !can_retry(store, id, &answer, messages)? {
        return Err(stale());
    }
    let question = answer.question(messages).ok_or_else(stale)?;
    let destination = answer.destination.as_deref().ok_or_else(stale)?;
    let facts = store.supplied_facts(&answer.facts)?;
    if facts.len() != answer.facts.len() || fingerprint(&answer, &facts)? != saved.record {
        return Err(stale());
    }
    let remaining = omit(&facts, memory_id, question)?;
    if !store.kv_replace(&key, &raw, "")? || !allowed(store, id) {
        return Err(stale());
    }
    let agent = st.app.agent(Arc::new(crate::permissions::DenyAll));
    let text = agent.alternate_answer(id, question, destination, &remaining).await?;
    if !allowed(store, id) || fingerprint(&answer, &store.supplied_facts(&answer.facts)?)? != saved.record {
        return Err(stale());
    }
    Ok(Json(json!({"answer": text, "omitted": memory_id})))
}

pub(super) async fn handle(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(action): Json<Action>,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let store = &st.app.store;
    if !allowed(store, &id) {
        return Err(ApiError(StatusCode::NOT_FOUND, "No private memory list is available for this answer.".into()));
    }
    if st.running.lock().unwrap().contains_key(&id) || st.app.unattended.contains(&id) {
        return Err(ApiError(StatusCode::CONFLICT, "Wait for the current answer to finish.".into()));
    }
    let messages = store.load_messages(&id)?;
    match action {
        Action::Inspect { position, answer } => inspect(&st, &id, &messages, position, &answer),
        Action::Omit { ticket, memory_id } => alternate(&st, &id, &messages, &ticket, memory_id).await,
    }
}
