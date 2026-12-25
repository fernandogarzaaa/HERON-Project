//! Whether each connected source could be refreshed the last time Heron tried.
//!
//! A background refresh has nobody to answer to, so its outcome is kept here: the time and the
//! reason of the last failure per source, removed again by the next refresh that works. The
//! sources page reads the list; the model is told only which kinds of source are out of date,
//! never the reason, because the reason can hold words a server sent.

use crate::store::Store;
use serde_json::{json, Value};

const PREFIX: &str = "sources_problem:";
/// The sources a background refresh can name, in the order they are shown.
pub const NAMES: [&str; 5] = ["email", "calendar", "google", "microsoft", "documents"];

/// Keep the outcome of one refresh of `name`. Returns the result unchanged.
pub fn note<T>(store: &Store, name: &str, outcome: anyhow::Result<T>) -> anyhow::Result<T> {
    match &outcome {
        Ok(_) => {
            let _ = store.kv_delete(&format!("{PREFIX}{name}"));
        }
        Err(e) => {
            let why = crate::util::clean_preview(&format!("{e:#}"), 300);
            // Keep the time of the first failure in a row: "not refreshed since".
            let since = problem(store, name).map(|(since, _)| since).unwrap_or_else(crate::util::now_ts);
            eprintln!("HERON: could not refresh {name}: {why}");
            let _ = store.kv_set(&format!("{PREFIX}{name}"), &json!({"since": since, "why": why}).to_string());
        }
    }
    outcome
}

fn problem(store: &Store, name: &str) -> Option<(i64, String)> {
    let v: Value = serde_json::from_str(&store.kv_get(&format!("{PREFIX}{name}"))?).ok()?;
    Some((v["since"].as_i64()?, v["why"].as_str().unwrap_or_default().to_string()))
}

/// Every source whose last refresh failed: its name, since when, and why.
pub fn problems(store: &Store) -> Vec<(&'static str, i64, String)> {
    NAMES.iter().filter_map(|name| problem(store, name).map(|(since, why)| (*name, since, why))).collect()
}

/// The same list for the sources page.
pub fn as_json(store: &Store) -> Value {
    Value::Array(problems(store).into_iter().map(|(name, since, why)| json!({"source": name, "since": since, "message": why})).collect())
}

/// One sentence for the model, or nothing when every source is current. It names kinds of
/// source and a date only.
pub fn stale_line(store: &Store) -> Option<String> {
    let stale: Vec<String> = problems(store).into_iter().map(|(name, since, _)| format!("{name} (not refreshed since {})", crate::util::fmt_ts(since))).collect();
    (!stale.is_empty()).then(|| format!("Could not be refreshed, so it may be out of date: {}. Say so when you answer from it.", stale.join(", ")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_failed_refresh_is_kept_until_one_works() {
        let store = Store::in_memory().unwrap();
        assert!(problems(&store).is_empty() && stale_line(&store).is_none());
        let _ = note::<()>(&store, "email", Err(anyhow::anyhow!("sign-in refused, password=hunter2hunter2")));
        let first = problems(&store);
        assert_eq!(first.len(), 1);
        assert_eq!(first[0].0, "email");
        assert!(first[0].2.contains("sign-in refused") && !first[0].2.contains("hunter2"), "{}", first[0].2);
        // A second failure keeps the first time.
        let since = first[0].1;
        store.kv_set("sources_problem:email", &json!({"since": since - 500, "why": "x"}).to_string()).unwrap();
        let _ = note::<()>(&store, "email", Err(anyhow::anyhow!("still refused")));
        assert_eq!(problems(&store)[0].1, since - 500);
        let line = stale_line(&store).unwrap();
        assert!(line.contains("email") && !line.contains("refused"), "{line}");
        assert_eq!(note(&store, "email", Ok(3)).unwrap(), 3);
        assert!(problems(&store).is_empty());
    }
}
