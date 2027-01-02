//! Typed, reversible PII tokenizer with fieldcrypt-sealed Mac-only persistence
//! and streaming chunk-boundary detokenization.
//!
//! Tokens use the deterministic format ⟦EMAIL_1⟧, ⟦PHONE_1⟧, ⟦NAME_1⟧, etc.
//! Within one TokenMap (scoped to a single run/session), the same (PiiKind, normalized_value)
//! maps to the same token. Tokens from one run or session NEVER resolve in another TokenMap,
//! and a response can NEVER mint new real values it did not receive.
//!
//! Owner-only boundary: TokenMap::detokenize, detokenize_strict, StreamingDetokenizer, and
//! TokenMap::open_from_store are internal to Heron's Rust core and are never exposed as MCP
//! tools, agent tools, or phone APIs.

use crate::privacy::detector::{detect_with_limit, DetectorError, PiiKind, Span, DEFAULT_MAX_SCAN_BYTES};
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const TOKEN_OPEN: char = '⟦';
pub const TOKEN_CLOSE: char = '⟧';

const KV_PREFIX: &str = "privacy_token_map:";
/// Maximum byte length of a single valid token (e.g. ⟦ACCOUNT_18446744073709551615⟧ is < 40 bytes).
const MAX_TOKEN_BYTES: usize = 48;

/// Bidirectional mapping between normalized PII values and typed tokens ⟦KIND_N⟧,
/// strictly scoped to one run/session.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct TokenMap {
    /// Unique scope identifier for this run/session (prevents cross-session resolution).
    #[serde(default)]
    scope_id: String,
    /// Next 1-based counter per kind tag ("EMAIL" -> 1, ...).
    next_id: BTreeMap<String, u64>,
    /// "KIND\0normalized" -> "⟦KIND_N⟧"
    forward: BTreeMap<String, String>,
    /// "⟦KIND_N⟧" -> original raw value (exact value sent in this run)
    reverse: BTreeMap<String, String>,
}

impl TokenMap {
    pub fn new() -> Self {
        Self::for_scope(uuid::Uuid::new_v4().to_string())
    }

    pub fn for_scope(scope_id: impl Into<String>) -> Self {
        Self {
            scope_id: scope_id.into(),
            next_id: BTreeMap::new(),
            forward: BTreeMap::new(),
            reverse: BTreeMap::new(),
        }
    }

    pub fn scope_id(&self) -> &str {
        &self.scope_id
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

    /// Get or allocate a typed token for (kind, raw) within this scope.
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
        self.tokenize_with_limit(text, DEFAULT_MAX_SCAN_BYTES)
    }

    /// Detect and replace all PII spans in text using an explicit byte limit.
    pub fn tokenize_with_limit(
        &mut self,
        text: &str,
        max_bytes: usize,
    ) -> Result<(String, Vec<Span>), DetectorError> {
        let spans = detect_with_limit(text, max_bytes)?;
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

    /// Look up one exact token strictly within this scope.
    /// Returns None for any token not issued in this TokenMap (cannot mint or cross-resolve).
    pub(crate) fn resolve_exact(&self, token: &str) -> Option<&str> {
        self.reverse.get(token).map(String::as_str)
    }

    /// Restore every token issued in THIS TokenMap back to its original value, returning
    /// (restored_text, count_of_restorations). Unknown, forged, or cross-session tokens
    /// are left untouched and never mint real values.
    pub fn detokenize_strict(&self, text: &str) -> (String, usize) {
        if self.reverse.is_empty() || !text.contains(TOKEN_OPEN) {
            return (text.to_string(), 0);
        }
        let mut out = String::with_capacity(text.len());
        let mut restored = 0usize;
        let mut rest = text;
        while let Some(open_idx) = rest.find(TOKEN_OPEN) {
            out.push_str(&rest[..open_idx]);
            let after_open = &rest[open_idx..];
            if let Some(close_rel) = after_open.find(TOKEN_CLOSE) {
                let end = close_rel + TOKEN_CLOSE.len_utf8();
                let candidate = &after_open[..end];
                if let Some(original) = self.reverse.get(candidate) {
                    out.push_str(original);
                    restored += 1;
                } else {
                    // Check if another TOKEN_OPEN sits inside candidate before TOKEN_CLOSE (e.g. "⟦bad ⟦EMAIL_1⟧").
                    let inner_after_first = &after_open[TOKEN_OPEN.len_utf8()..];
                    if let Some(nested_open) = inner_after_first.find(TOKEN_OPEN) {
                        let emit_len = TOKEN_OPEN.len_utf8() + nested_open;
                        out.push_str(&after_open[..emit_len]);
                        rest = &after_open[emit_len..];
                        continue;
                    }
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
        (out, restored)
    }

    /// Restore every known ⟦KIND_N⟧ token in text back to its original value.
    /// Unknown tokens are left untouched. Owner-side only.
    pub fn detokenize(&self, text: &str) -> String {
        self.detokenize_strict(text).0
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

    /// Persist this token map using the Store's own database key (fieldcrypt::Sealer).
    /// When the Store has no database key (e.g. ephemeral in-memory test store without home key),
    /// returns Ok(false) without writing plaintext.
    pub(crate) fn seal_to_store_auto(&self, store: &Store, scope_id: &str) -> Result<bool> {
        if scope_id.trim().is_empty() {
            bail!("privacy token map scope_id cannot be empty");
        }
        let plain = serde_json::to_string(self)?;
        let sealed = store.with_conn(|db| store.seal_private_in(db, &plain))?;
        if !crate::fieldcrypt::is_sealed(&sealed) {
            // Never persist an unsealed token map at rest.
            return Ok(false);
        }
        store.kv_set(&format!("{KV_PREFIX}{scope_id}"), &sealed)?;
        Ok(true)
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

/// Streaming detokenizer that safely restores placeholders even when split across arbitrary
/// UTF-8 streaming chunks (e.g. "⟦EM" + "AIL_" + "1⟧").
pub struct StreamingDetokenizer<'a> {
    map: &'a TokenMap,
    pending: String,
    restored_count: usize,
}

impl<'a> StreamingDetokenizer<'a> {
    pub fn new(map: &'a TokenMap) -> Self {
        Self {
            map,
            pending: String::new(),
            restored_count: 0,
        }
    }

    pub fn restored_count(&self) -> usize {
        self.restored_count
    }

    /// Feed the next streamed chunk and return the safe-to-emit output slice.
    pub fn push(&mut self, chunk: &str) -> String {
        if self.map.is_empty() {
            return chunk.to_string();
        }
        if chunk.is_empty() {
            return String::new();
        }
        self.pending.push_str(chunk);
        let mut out = String::new();

        loop {
            let Some(open_idx) = self.pending.find(TOKEN_OPEN) else {
                out.push_str(&self.pending);
                self.pending.clear();
                break;
            };
            if open_idx > 0 {
                out.push_str(&self.pending[..open_idx]);
                self.pending.drain(..open_idx);
            }
            // Now self.pending starts with TOKEN_OPEN.
            if let Some(close_rel) = self.pending.find(TOKEN_CLOSE) {
                let end = close_rel + TOKEN_CLOSE.len_utf8();
                // Check if there is an earlier nested TOKEN_OPEN before TOKEN_CLOSE.
                let after_first = &self.pending[TOKEN_OPEN.len_utf8()..close_rel];
                if let Some(nested) = after_first.find(TOKEN_OPEN) {
                    let flush_len = TOKEN_OPEN.len_utf8() + nested;
                    out.push_str(&self.pending[..flush_len]);
                    self.pending.drain(..flush_len);
                    continue;
                }
                let candidate = &self.pending[..end];
                if let Some(original) = self.map.resolve_exact(candidate) {
                    out.push_str(original);
                    self.restored_count += 1;
                } else {
                    out.push_str(candidate);
                }
                self.pending.drain(..end);
                continue;
            }

            // No TOKEN_CLOSE yet. Check whether self.pending can still be a valid token prefix:
            // valid token body after '⟦' only contains [A-Z0-9_] and has length <= MAX_TOKEN_BYTES.
            let body = &self.pending[TOKEN_OPEN.len_utf8()..];
            let invalid_char = body
                .char_indices()
                .find(|&(_, c)| !(c.is_ascii_uppercase() || c.is_ascii_digit() || c == '_'));
            if let Some((bad_idx, _)) = invalid_char {
                // Flush up to (and including) the invalid char unless it is a new TOKEN_OPEN.
                let bad_abs = TOKEN_OPEN.len_utf8() + bad_idx;
                let flush_len = if self.pending[bad_abs..].starts_with(TOKEN_OPEN) {
                    bad_abs
                } else {
                    bad_abs + self.pending[bad_abs..].chars().next().map_or(0, char::len_utf8)
                };
                out.push_str(&self.pending[..flush_len]);
                self.pending.drain(..flush_len);
                continue;
            }
            if self.pending.len() > MAX_TOKEN_BYTES {
                out.push_str(&self.pending);
                self.pending.clear();
            }
            // Wait for more chunks to complete the candidate token.
            break;
        }
        out
    }

    /// Flush any remaining buffered text when the stream finishes.
    pub fn finish(&mut self) -> String {
        std::mem::take(&mut self.pending)
    }
}
