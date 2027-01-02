//! Typed, reversible PII tokenizer with fieldcrypt-sealed Mac-only persistence.
//!
//! Tokens use the deterministic format ⟦EMAIL_1⟧, ⟦PHONE_1⟧, ⟦NAME_1⟧, etc.
//! Within one TokenMap, the same (PiiKind, normalized_value) always maps to the same token,
//! so a model can still correlate entities across turns without seeing raw PII.
//!
//! Owner-only boundary: TokenMap::detokenize and TokenMap::open_from_store are
//! internal to Heron's Rust core and are never exposed as MCP tools, agent tools, or phone APIs.

use crate::privacy::detector::{detect, DetectorError, PiiKind, Span};
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const TOKEN_OPEN: char = '⟦';
pub const TOKEN_CLOSE: char = '⟧';

const KV_PREFIX: &str = "privacy_token_map:";

/// Bidirectional mapping between normalized PII values and typed tokens ⟦KIND_N⟧.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct TokenMap {
    /// Next 1-based counter per kind tag ("EMAIL" -> 1, ...).
    next_id: BTreeMap<String, u64>,
    /// "KIND\0normalized" -> "⟦KIND_N⟧"
    forward: BTreeMap<String, String>,
    /// "⟦KIND_N⟧" -> original raw value (first seen exact spelling)
    reverse: BTreeMap<String, String>,
}

impl TokenMap {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn len(&self) -> usize {
        self.reverse.len()
    }

    pub fn is_empty(&self) -> bool {
        self.reverse.is_empty()
    }

    fn normalize(kind: PiiKind, raw: &str) -> String {
        let trimmed = raw.trim();
        match kind {
            PiiKind::Email => trimmed.to_ascii_lowercase(),
            PiiKind::Phone | PiiKind::CardNumber => {
                let mut digits: String = trimmed.chars().filter(char::is_ascii_digit).collect();
                if kind == PiiKind::Phone && digits.starts_with("639") && digits.len() == 12 {
                    digits = format!("0{}", &digits[2..]);
                }
                digits
            }
            PiiKind::AccountNumber | PiiKind::GovernmentId => trimmed
                .chars()
                .filter(|c| !c.is_ascii_whitespace() && *c != '-')
                .map(|c| c.to_ascii_uppercase())
                .collect(),
            PiiKind::Name | PiiKind::Address => trimmed
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
                .to_lowercase(),
        }
    }

    /// Get or allocate a typed token for (kind, raw).
    pub fn token_for(&mut self, kind: PiiKind, raw: &str) -> String {
        let tag = kind.token_tag();
        let key = format!("{tag}\0{}", Self::normalize(kind, raw));
        if let Some(existing) = self.forward.get(&key) {
            return existing.clone();
        }
        let counter = self.next_id.entry(tag.to_string()).or_insert(0);
        *counter += 1;
        let tok = format!("{TOKEN_OPEN}{tag}_{}{TOKEN_CLOSE}", *counter);
        self.forward.insert(key, tok.clone());
        self.reverse.insert(tok.clone(), raw.to_string());
        tok
    }

    /// Detect and replace all PII spans in text with typed tokens ⟦KIND_N⟧.
    pub fn tokenize(&mut self, text: &str) -> Result<(String, Vec<Span>), DetectorError> {
        let spans = detect(text)?;
        if spans.is_empty() {
            return Ok((text.to_string(), spans));
        }
        let mut out = String::with_capacity(text.len());
        let mut cursor = 0usize;
        for s in &spans {
            out.push_str(&text[cursor..s.start]);
            let raw = &text[s.start..s.end];
            let tok = self.token_for(s.kind, raw);
            out.push_str(&tok);
            cursor = s.end;
        }
        out.push_str(&text[cursor..]);
        Ok((out, spans))
    }

    /// Restore every known ⟦KIND_N⟧ token in text back to its original value.
    /// Unknown tokens are left untouched. Owner-side only.
    pub fn detokenize(&self, text: &str) -> String {
        if self.reverse.is_empty() || !text.contains(TOKEN_OPEN) {
            return text.to_string();
        }
        let mut out = String::with_capacity(text.len());
        let mut rest = text;
        while let Some(open_idx) = rest.find(TOKEN_OPEN) {
            out.push_str(&rest[..open_idx]);
            let after_open = &rest[open_idx..];
            if let Some(close_rel) = after_open.find(TOKEN_CLOSE) {
                let end = close_rel + TOKEN_CLOSE.len_utf8();
                let candidate = &after_open[..end];
                if let Some(original) = self.reverse.get(candidate) {
                    out.push_str(original);
                } else {
                    out.push_str(candidate);
                }
                rest = &after_open[end..];
            } else {
                out.push_str(after_open);
                rest = "";
                break;
            }
        }
        out.push_str(rest);
        out
    }

    /// Persist this token map locally in SQLite kv, sealed with Heron's fieldcrypt.
    /// Fails closed: refuses to write if sealing fails or does not produce an enc1: payload.
    pub fn seal_to_store(&self, store: &Store, key_hex: &str, scope_id: &str) -> Result<()> {
        if scope_id.trim().is_empty() {
            bail!("privacy token map scope_id cannot be empty");
        }
        let plain = serde_json::to_string(self)?;
        let sealed = crate::fieldcrypt::seal(key_hex, &plain)
            .map_err(|_| anyhow!("could not seal privacy token map"))?;
        if !crate::fieldcrypt::is_sealed(&sealed) || sealed == plain {
            bail!("privacy token map sealing invariant violated");
        }
        store.kv_set(&format!("{KV_PREFIX}{scope_id}"), &sealed)?;
        Ok(())
    }

    /// Open a sealed token map from SQLite kv using Heron's fieldcrypt.
    /// Rejects unsealed (plaintext) rows and wrong-key/corrupted rows.
    pub fn open_from_store(store: &Store, key_hex: &str, scope_id: &str) -> Result<Option<Self>> {
        let Some(raw) = store.kv_get(&format!("{KV_PREFIX}{scope_id}")) else {
            return Ok(None);
        };
        if !crate::fieldcrypt::is_sealed(&raw) {
            bail!("refusing to load unsealed privacy token map");
        }
        let plain = crate::fieldcrypt::try_open(key_hex, &raw)
            .map_err(|_| anyhow!("could not decrypt privacy token map with this key"))?;
        let map: Self = serde_json::from_str(&plain)?;
        Ok(Some(map))
    }
}
