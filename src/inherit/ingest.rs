//! Save inherited session text as waiting outside memories.
//!
//! Each session is hashed after redaction. The same hash is stored once, even
//! when two tools wrote the same words. A file whose change time and size
//! match the last pass is not read again. Watermarks and hashes live in the
//! existing key-value table. Nothing here confirms a memory.

use super::read::Parsed;
use super::{find, list};
use crate::config::Config;
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};

const HASH_PREFIX: &str = "inherit:hash:";
const WM_PREFIX: &str = "inherit:wm:";
const MAX_CONTENT: usize = 8_000;
const MAX_INGEST: usize = 80;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
struct Mark {
    changed: i64,
    size: u64,
    hash: String,
}

/// What one ingest pass did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Report {
    pub seen: usize,
    pub skipped: usize,
    pub saved: usize,
    pub duplicates: usize,
}

/// Read recent sessions and store new redacted text as unconfirmed outside memories.
pub fn run(store: &Store, cfg: &Config) -> Result<Report> {
    let mut report = Report::default();
    if !cfg.inherit.enabled {
        return Ok(report);
    }
    for found in list(cfg)?.into_iter().take(MAX_INGEST) {
        report.seen += 1;
        let Some((source, _)) = found.key.split_once(':') else {
            continue;
        };
        let wm_key = format!(
            "{WM_PREFIX}{}",
            crate::util::sha256_hex(found.key.as_bytes())
        );
        if let Some(raw) = store.kv_get(&wm_key) {
            if let Ok(mark) = serde_json::from_str::<Mark>(&raw) {
                if mark.changed == found.last_activity && mark.size == found.size {
                    report.skipped += 1;
                    continue;
                }
            }
        }
        let Some(detail) = find(cfg, &found.key)? else {
            continue;
        };
        let body = session_text(&detail.parsed);
        if body.trim().is_empty() {
            continue;
        }
        let hash = crate::util::sha256_hex(body.as_bytes());
        let hash_key = format!("{HASH_PREFIX}{hash}");
        if store.kv_get(&hash_key).is_some() {
            report.duplicates += 1;
            store.kv_set(
                &wm_key,
                &serde_json::to_string(&Mark {
                    changed: found.last_activity,
                    size: found.size,
                    hash,
                })?,
            )?;
            continue;
        }
        let tags = format!("inherit,{source},{hash}");
        let id =
            store.insert_memory("fact", &body, &tags, 0.3, "outside", None, false, "hash-v1")?;
        store.kv_set(&hash_key, &id.to_string())?;
        store.kv_set(
            &wm_key,
            &serde_json::to_string(&Mark {
                changed: found.last_activity,
                size: found.size,
                hash,
            })?,
        )?;
        report.saved += 1;
    }
    Ok(report)
}

fn session_text(parsed: &Parsed) -> String {
    let mut parts = Vec::new();
    if !parsed.title.is_empty() {
        parts.push(parsed.title.clone());
    }
    if !parsed.summary.is_empty() {
        parts.push(parsed.summary.clone());
    }
    if let Some(first) = &parsed.first_request {
        parts.push(first.text.clone());
    }
    for turn in &parsed.turns {
        parts.push(turn.text.clone());
    }
    let joined = parts.join("\n");
    let clean = super::redact::text(&joined);
    if clean.chars().count() <= MAX_CONTENT {
        clean
    } else {
        crate::util::truncate_middle(&clean, MAX_CONTENT)
    }
}
