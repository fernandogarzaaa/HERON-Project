use super::{bot, own_prices, price, stop_on, today, Config, Price, Result, Stop, Store};
use serde::Serialize;

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ModelChange {
    pub requested: String,
    pub reported: Option<String>,
    pub billable: Option<String>,
    pub input_per_million: Option<f64>,
    pub output_per_million: Option<f64>,
    pub read_per_million: Option<f64>,
    pub owner_price: bool,
}

pub(crate) fn provider(cfg: &Config) -> String {
    let protocol = if crate::llm::uses_anthropic(cfg) { "anthropic" } else { "http" };
    let host = url::Url::parse(cfg.llm.base_url.trim()).ok().and_then(|u| u.host_str().map(str::to_owned)).unwrap_or_default();
    format!("{protocol}:{host}")
}

pub(crate) fn expected<'a>(provider: &str, requested: &'a str) -> &'a str {
    match (provider, requested) {
        ("http:generativelanguage.googleapis.com", "gemini-4-argon") => "gemini-4-carbon",
        _ => requested,
    }
}

fn key(provider: &str, requested: &str) -> String {
    format!("model_answer:{}", crate::util::sha256_hex(format!("{provider}\n{requested}").as_bytes()))
}

pub(crate) fn identifier(raw: &str) -> String {
    let id = raw.trim();
    if id.is_empty() || id.len() > 160 || id.contains("://") || id.starts_with('/') ||
        !id.bytes().all(|b| b.is_ascii_alphanumeric() || b"._:/-+".contains(&b)) || crate::trace::redact::text(id) != id {
        return "[unrecognized model]".into();
    }
    id.into()
}

pub(crate) fn observe(store: &Store, provider: &str, requested: &str, reported: &str) -> Result<()> {
    let observed = identifier(reported);
    let key = key(provider, requested);
    let previous = store.kv_read(&key)?;
    if observed == requested && observed == expected(provider, requested) {
        if previous.is_some() {
            store.kv_delete(&key)?;
        }
    } else if previous.as_deref() != Some(observed.as_str()) {
        store.kv_set(&key, &observed)?;
    }
    Ok(())
}

pub(crate) fn destination<'a>(provider: &str, asked: &'a str, answered: &'a str) -> &'a str {
    if answered.is_empty() || answered == asked { expected(provider, asked) } else { answered }
}

pub(crate) fn quoted(db: &rusqlite::Connection, provider: &str, requested: &str) -> Result<(Option<String>, String)> {
    use rusqlite::OptionalExtension;
    let reported: Option<String> = db.query_row(
        "SELECT v FROM kv WHERE k=?1", [key(provider, requested)], |row| row.get(0),
    ).optional()?;
    let to = destination(provider, requested, reported.as_deref().unwrap_or_default()).to_owned();
    Ok((reported, to))
}

pub(crate) fn before(store: &Store, provider: &str, requested: &str) -> Result<()> {
    let owner = bot();
    let initial = expected(provider, requested);
    stop_on(store, &owner, Some(initial), today())?;
    let soft = crate::spend_guardrails::config(store)?;
    let daily = soft.global.usd.is_some() || soft.bots.get(&owner).is_some_and(|cap| cap.usd.is_some())
        || crate::spend_guardrails::current_routine().and_then(|id| soft.routines.get(&id)).is_some_and(|cap| cap.usd.is_some());
    let Some(reported) = store.kv_read(&key(provider, requested))? else {
        if daily && price(store, initial)?.is_none() && crate::spend_guardrails::daily_override(store, provider, initial)?.is_none() {
            return Err(Stop(format!("Stopped. Check the price of {} in Usage before using a daily spending cap.", identifier(initial))).into());
        }
        return Ok(());
    };
    let hard = super::limits(store)?;
    let capped = hard.day.is_some() || hard.month.is_some() || hard.bots.contains_key(&owner) || daily;
    let billable = destination(provider, requested, &reported);
    if capped && verified_price(store, requested, billable)?.is_none() {
        return Err(Stop(format!("Stopped. The provider last reported {reported} for {}. Check its price in Usage or choose another model before using a spending limit.", identifier(requested))).into());
    }
    Ok(())
}

pub(crate) fn verified_price(store: &Store, asked: &str, answered: &str) -> Result<Option<Price>> {
    if answered == "[unrecognized model]" {
        return Ok(None);
    }
    if asked != answered {
        if answered.to_ascii_lowercase().ends_with(":free") || identifier(answered) != answered {
            return Ok(None);
        }
        let namespace = |id: &str| id.rsplit_once('/').map(|(prefix, _)| prefix.to_ascii_lowercase());
        if answered.contains('/') && namespace(asked) != namespace(answered) {
            return Ok(own_prices(store)?.remove(answered));
        }
    }
    price(store, answered)
}

pub(crate) fn describe(store: &Store, provider: &str, requested: &str) -> Result<(String, Option<ModelChange>)> {
    let (reported, billable) = store.with_conn(|db| quoted(db, provider, requested))?;
    if reported.is_none() && requested == billable {
        return Ok((billable, None));
    }
    let rate = verified_price(store, requested, &billable)?;
    let change = ModelChange {
        requested: identifier(requested),
        reported: reported.as_deref().map(identifier),
        billable: rate.as_ref().map(|_| identifier(&billable)),
        input_per_million: rate.as_ref().map(|r| r.input),
        output_per_million: rate.as_ref().map(|r| r.output),
        read_per_million: rate.as_ref().and_then(|r| r.read),
        owner_price: own_prices(store)?.contains_key(&billable),
    };
    Ok((billable, Some(change)))
}

pub(super) fn for_config<'a>(cfg: &Config, model: &'a str) -> &'a str {
    expected(&provider(cfg), model)
}
