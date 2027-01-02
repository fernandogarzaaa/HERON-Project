//! Fast, deterministic, zero-model-call Rust PII detector.
//!
//! Uses linear-time regex matching (no backtracking / no ReDoS) combined with algorithmic
//! validators (Luhn + IIN for payment cards, MOD-97 for IBANs, area/group rules for SSNs,
//! ATO checksum for ABNs, and code/hash/UUID/timestamp context guards).

use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fmt;
use std::sync::OnceLock;

/// Categories of personally identifiable information detected by Phase 1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum PiiKind {
    Email,
    Phone,
    Name,
    Address,
    CardNumber,
    AccountNumber,
    GovernmentId,
}

impl PiiKind {
    pub const ALL: [PiiKind; 7] = [
        PiiKind::Email,
        PiiKind::Phone,
        PiiKind::Name,
        PiiKind::Address,
        PiiKind::CardNumber,
        PiiKind::AccountNumber,
        PiiKind::GovernmentId,
    ];

    /// Short token tag used inside ⟦TAG_N⟧.
    pub fn token_tag(self) -> &'static str {
        match self {
            PiiKind::Email => "EMAIL",
            PiiKind::Phone => "PHONE",
            PiiKind::Name => "NAME",
            PiiKind::Address => "ADDRESS",
            PiiKind::CardNumber => "CARD",
            PiiKind::AccountNumber => "ACCOUNT",
            PiiKind::GovernmentId => "GOV_ID",
        }
    }

    /// Priority used when two detectors produce overlapping spans (higher wins).
    fn priority(self) -> u8 {
        match self {
            PiiKind::Email => 70,
            PiiKind::CardNumber => 65,
            PiiKind::GovernmentId => 60,
            PiiKind::AccountNumber => 55,
            PiiKind::Phone => 50,
            PiiKind::Address => 45,
            PiiKind::Name => 40,
        }
    }
}

/// A detected PII span in UTF-8 byte offsets [start, end).
/// Deliberately does NOT store the matched plaintext so telemetry structs cannot leak raw values.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub kind: PiiKind,
    pub start: usize,
    pub end: usize,
}

/// Error returned when the detector cannot safely scan an input.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DetectorError {
    InputTooLarge { bytes: usize, limit: usize },
    Internal(String),
}

impl fmt::Display for DetectorError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            DetectorError::InputTooLarge { bytes, limit } => {
                write!(f, "input size {bytes} bytes exceeds detector limit of {limit} bytes")
            }
            DetectorError::Internal(msg) => write!(f, "detector internal error: {msg}"),
        }
    }
}

impl std::error::Error for DetectorError {}

/// Default per-field scan limit (4 MiB).
pub const DEFAULT_MAX_SCAN_BYTES: usize = 4 * 1024 * 1024;

/// Detect all PII spans in text using the default scan size limit.
pub fn detect(text: &str) -> Result<Vec<Span>, DetectorError> {
    detect_with_limit(text, DEFAULT_MAX_SCAN_BYTES)
}

/// Detect all PII spans in text, returning non-overlapping spans sorted by start.
pub fn detect_with_limit(text: &str, max_bytes: usize) -> Result<Vec<Span>, DetectorError> {
    if text.len() > max_bytes {
        return Err(DetectorError::InputTooLarge {
            bytes: text.len(),
            limit: max_bytes,
        });
    }
    if text.is_empty() {
        return Ok(Vec::new());
    }

    // Collect existing token spans ⟦...⟧ so we never re-detect inside already-masked tokens.
    let existing_tokens = find_existing_tokens(text);
    // Collect UUID / long-hex / URL / ISO timestamp spans to suppress false positives inside technical identifiers.
    let technical_exclusions = find_technical_exclusions(text);

    let mut raw: Vec<Span> = Vec::new();
    detect_emails(text, &mut raw);
    detect_cards(text, &mut raw);
    detect_government_ids(text, &mut raw);
    detect_accounts(text, &mut raw);
    detect_phones(text, &mut raw);
    detect_addresses(text, &mut raw);
    detect_names(text, &mut raw);

    // Drop any span overlapping an existing ⟦...⟧ token or (for non-email) a technical exclusion.
    raw.retain(|s| {
        if s.start >= s.end || !text.is_char_boundary(s.start) || !text.is_char_boundary(s.end) {
            return false;
        }
        if overlaps_any(s.start, s.end, &existing_tokens) {
            return false;
        }
        if s.kind != PiiKind::Email && overlaps_any(s.start, s.end, &technical_exclusions) {
            return false;
        }
        true
    });

    Ok(resolve_overlaps(raw))
}

/// Count spans per PiiKind into a deterministic map (zero-count kinds omitted).
pub fn count_by_kind(spans: &[Span]) -> BTreeMap<PiiKind, usize> {
    let mut counts = BTreeMap::new();
    for s in spans {
        *counts.entry(s.kind).or_insert(0) += 1;
    }
    counts
}

fn overlaps_any(start: usize, end: usize, ranges: &[(usize, usize)]) -> bool {
    ranges.iter().any(|&(a, b)| start < b && a < end)
}

fn resolve_overlaps(mut spans: Vec<Span>) -> Vec<Span> {
    spans.sort_by(|a, b| {
        b.kind
            .priority()
            .cmp(&a.kind.priority())
            .then_with(|| (b.end - b.start).cmp(&(a.end - a.start)))
            .then_with(|| a.start.cmp(&b.start))
    });
    let mut chosen: Vec<Span> = Vec::with_capacity(spans.len());
    for s in spans {
        if !chosen.iter().any(|c| s.start < c.end && c.start < s.end) {
            chosen.push(s);
        }
    }
    chosen.sort_by_key(|s| s.start);
    chosen
}

fn find_existing_tokens(text: &str) -> Vec<(usize, usize)> {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| Regex::new(r"⟦[A-Z_]+_[0-9]+⟧").unwrap());
    re.find_iter(text).map(|m| (m.start(), m.end())).collect()
}

fn find_technical_exclusions(text: &str) -> Vec<(usize, usize)> {
    static UUID_RE: OnceLock<Regex> = OnceLock::new();
    static HEX_RE: OnceLock<Regex> = OnceLock::new();
    static URL_RE: OnceLock<Regex> = OnceLock::new();
    static ISO_TS_RE: OnceLock<Regex> = OnceLock::new();

    let uuid = UUID_RE.get_or_init(|| {
        Regex::new(r"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b").unwrap()
    });
    let hex = HEX_RE.get_or_init(|| {
        Regex::new(r"(?i)\b(?:0x[0-9a-f]{8,}|[0-9a-f]{32,64})\b").unwrap()
    });
    let url = URL_RE.get_or_init(|| {
        Regex::new(r#"https?://[^\s<>\]\[)"']+"#).unwrap()
    });
    let iso_ts = ISO_TS_RE.get_or_init(|| {
        Regex::new(r"\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?\b")
            .unwrap()
    });

    let mut out = Vec::new();
    for m in uuid.find_iter(text) {
        out.push((m.start(), m.end()));
    }
    for m in hex.find_iter(text) {
        let s = m.as_str();
        if s.starts_with("0x") || s.starts_with("0X") || s.len() >= 24 || s.bytes().any(|b| b.is_ascii_alphabetic()) {
            out.push((m.start(), m.end()));
        }
    }
    for m in url.find_iter(text) {
        out.push((m.start(), m.end()));
    }
    for m in iso_ts.find_iter(text) {
        out.push((m.start(), m.end()));
    }
    out
}

fn prev_char(text: &str, idx: usize) -> Option<char> {
    text[..idx].chars().next_back()
}

fn next_char(text: &str, idx: usize) -> Option<char> {
    text[idx..].chars().next()
}

fn is_ident_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_'
}

fn dot_continues_token(text: &str, idx: usize) -> bool {
    let rest = &text[idx..];
    rest.starts_with('.') && rest[1..].chars().next().is_some_and(|c| c.is_ascii_alphanumeric())
}

// ---------- 1. Emails ----------

fn detect_emails(text: &str, out: &mut Vec<Span>) {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| {
        Regex::new(r"[A-Za-z0-9._%+\-]{1,64}@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,24}")
            .unwrap()
    });

    const FILE_EXTS: &[&str] = &[
        "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "pdf", "rs", "ts", "js", "py",
        "swift", "json", "toml", "yaml", "yml", "md", "txt", "css", "html", "lock", "wasm",
    ];

    for m in re.find_iter(text) {
        let s = m.as_str();
        if let Some(p) = prev_char(text, m.start()) {
            if is_ident_char(p) || p == '/' || p == '@' {
                continue;
            }
        }
        if let Some(n) = next_char(text, m.end()) {
            if is_ident_char(n) || n == '@' {
                continue;
            }
        }
        let Some((local, domain)) = s.split_once('@') else { continue };
        if local.starts_with('.') || local.ends_with('.') || local.contains("..") {
            continue;
        }
        let tld = domain.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
        if FILE_EXTS.contains(&tld.as_str()) {
            continue;
        }
        if domain.starts_with('-') || domain.ends_with('-') {
            continue;
        }
        out.push(Span {
            kind: PiiKind::Email,
            start: m.start(),
            end: m.end(),
        });
    }
}

// ---------- 2. Payment Cards (Luhn + IIN) ----------

pub fn luhn_valid(digits: &str) -> bool {
    let bytes = digits.as_bytes();
    if bytes.len() < 13 || bytes.len() > 19 || !bytes.iter().all(u8::is_ascii_digit) {
        return false;
    }
    if bytes.iter().all(|&b| b == bytes[0]) {
        return false;
    }
    let mut sum: u32 = 0;
    let mut double = false;
    for &b in bytes.iter().rev() {
        let mut d = (b - b'0') as u32;
        if double {
            d *= 2;
            if d > 9 {
                d -= 9;
            }
        }
        sum += d;
        double = !double;
    }
    sum.is_multiple_of(10)
}

fn known_card_iin(digits: &str) -> bool {
    let len = digits.len();
    let d1 = digits.as_bytes()[0];
    let p2: u32 = digits[..2].parse().unwrap_or(0);
    let p3: u32 = digits[..3].parse().unwrap_or(0);
    let p4: u32 = digits[..4].parse().unwrap_or(0);
    let p6: u32 = digits.get(..6).and_then(|s| s.parse().ok()).unwrap_or(0);

    if d1 == b'4' && matches!(len, 13 | 16 | 19) {
        return true;
    }
    if len == 16 && ((51..=55).contains(&p2) || (2221..=2720).contains(&p4)) {
        return true;
    }
    if len == 15 && matches!(p2, 34 | 37) {
        return true;
    }
    if matches!(len, 16 | 19)
        && (p4 == 6011 || p2 == 65 || (644..=649).contains(&p3) || (622126..=622925).contains(&p6))
    {
        return true;
    }
    if (16..=19).contains(&len) && (3528..=3589).contains(&p4) {
        return true;
    }
    if (14..=16).contains(&len) && ((300..=305).contains(&p3) || matches!(p2, 36 | 38 | 39)) {
        return true;
    }
    if (16..=19).contains(&len) && p2 == 62 {
        return true;
    }
    false
}

fn detect_cards(text: &str, out: &mut Vec<Span>) {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| Regex::new(r"\d(?:[\s\-]?\d){12,18}").unwrap());

    for m in re.find_iter(text) {
        if let Some(p) = prev_char(text, m.start()) {
            if is_ident_char(p) || p == '+' || p == '.' || p == '/' {
                continue;
            }
        }
        if let Some(n) = next_char(text, m.end()) {
            if is_ident_char(n) || n == '/' || dot_continues_token(text, m.end()) {
                continue;
            }
        }
        let s = m.as_str();
        let has_dash = s.contains('-');
        let has_space = s.contains(' ');
        if has_dash && has_space {
            continue;
        }
        let digits: String = s.chars().filter(char::is_ascii_digit).collect();
        if known_card_iin(&digits) && luhn_valid(&digits) {
            out.push(Span {
                kind: PiiKind::CardNumber,
                start: m.start(),
                end: m.end(),
            });
        }
    }
}

// ---------- 3. Government & Official IDs ----------

pub fn abn_valid(digits: &str) -> bool {
    if digits.len() != 11 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return false;
    }
    const WEIGHTS: [u32; 11] = [10, 1, 3, 5, 7, 9, 11, 13, 15, 17, 19];
    let mut nums: Vec<u32> = digits.bytes().map(|b| (b - b'0') as u32).collect();
    if nums[0] == 0 {
        return false;
    }
    nums[0] -= 1;
    let sum: u32 = nums.iter().zip(WEIGHTS.iter()).map(|(a, b)| a * b).sum();
    sum.is_multiple_of(89)
}

fn ssn_valid(s: &str) -> bool {
    let parts: Vec<&str> = s.split('-').collect();
    if parts.len() != 3 || parts[0].len() != 3 || parts[1].len() != 2 || parts[2].len() != 4 {
        return false;
    }
    let Ok(area) = parts[0].parse::<u32>() else { return false };
    let Ok(group) = parts[1].parse::<u32>() else { return false };
    let Ok(serial) = parts[2].parse::<u32>() else { return false };
    area != 0 && area != 666 && area < 900 && group != 0 && serial != 0
}

fn detect_government_ids(text: &str, out: &mut Vec<Span>) {
    static SSN_RE: OnceLock<Regex> = OnceLock::new();
    static PH_SSS_RE: OnceLock<Regex> = OnceLock::new();
    static PH_PHILHEALTH_RE: OnceLock<Regex> = OnceLock::new();
    static PH_TIN_LABELED_RE: OnceLock<Regex> = OnceLock::new();
    static PH_TIN_FULL_RE: OnceLock<Regex> = OnceLock::new();
    static LABELED_ID_RE: OnceLock<Regex> = OnceLock::new();
    static ABN_LABELED_RE: OnceLock<Regex> = OnceLock::new();

    let ssn_re = SSN_RE.get_or_init(|| Regex::new(r"\b\d{3}-\d{2}-\d{4}\b").unwrap());
    let sss_re = PH_SSS_RE.get_or_init(|| Regex::new(r"\b\d{2}-\d{7}-\d\b").unwrap());
    let philhealth_re = PH_PHILHEALTH_RE.get_or_init(|| Regex::new(r"\b\d{2}-\d{9}-\d\b").unwrap());
    let tin_full_re = PH_TIN_FULL_RE.get_or_init(|| Regex::new(r"\b\d{3}-\d{3}-\d{3}-\d{3,5}\b").unwrap());
    let tin_labeled_re = PH_TIN_LABELED_RE.get_or_init(|| {
        Regex::new(r"(?i)\b(?:TIN|BIR\s+TIN|Tax\s+ID)\s*(?:#|No\.?|Number)?\s*[:=]?\s*(\d{3}-\d{3}-\d{3}(?:-\d{3,5})?)\b").unwrap()
    });
    let abn_re = ABN_LABELED_RE.get_or_init(|| {
        Regex::new(r"(?i)\bABN\s*[:#]?\s*(\d{2}[\s\-]?\d{3}[\s\-]?\d{3}[\s\-]?\d{3})\b").unwrap()
    });
    let labeled_re = LABELED_ID_RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(?:passport(?:\s+(?:no\.?|number|#))?|driver'?s?\s+licen[cs]e(?:\s+(?:no\.?|number|#))?|DL\s*#|UMID(?:\s+(?:CRN|no\.?|#))?|PhilSys(?:\s+(?:PCN|no\.?|#))?|Pag-?IBIG(?:\s+(?:MID|no\.?|#))?|national\s+id(?:\s+(?:no\.?|number|#))?|SSS(?:\s+(?:no\.?|number|#))?|PhilHealth(?:\s+(?:no\.?|number|#))?)\s*[:=#]?\s*([A-Z0-9][A-Z0-9\-]{5,21})\b",
        )
        .unwrap()
    });

    for m in ssn_re.find_iter(text) {
        if prev_char(text, m.start()).is_some_and(|c| c == '-' || c == '/' || c == '.')
            || next_char(text, m.end()).is_some_and(|c| c == '-' || c == '/')
            || dot_continues_token(text, m.end())
        {
            continue;
        }
        if ssn_valid(m.as_str()) {
            out.push(Span { kind: PiiKind::GovernmentId, start: m.start(), end: m.end() });
        }
    }

    for m in sss_re.find_iter(text) {
        if prev_char(text, m.start()).is_some_and(|c| c == '-' || c == '/')
            || next_char(text, m.end()).is_some_and(|c| c == '-' || c == '/')
        {
            continue;
        }
        out.push(Span { kind: PiiKind::GovernmentId, start: m.start(), end: m.end() });
    }

    for m in philhealth_re.find_iter(text) {
        out.push(Span { kind: PiiKind::GovernmentId, start: m.start(), end: m.end() });
    }

    for m in tin_full_re.find_iter(text) {
        out.push(Span { kind: PiiKind::GovernmentId, start: m.start(), end: m.end() });
    }

    for cap in tin_labeled_re.captures_iter(text) {
        if let Some(val) = cap.get(1) {
            out.push(Span { kind: PiiKind::GovernmentId, start: val.start(), end: val.end() });
        }
    }

    for cap in abn_re.captures_iter(text) {
        if let Some(val) = cap.get(1) {
            let digits: String = val.as_str().chars().filter(char::is_ascii_digit).collect();
            if abn_valid(&digits) {
                out.push(Span { kind: PiiKind::GovernmentId, start: val.start(), end: val.end() });
            }
        }
    }

    for cap in labeled_re.captures_iter(text) {
        if let Some(val) = cap.get(1) {
            let s = val.as_str();
            let digit_count = s.bytes().filter(u8::is_ascii_digit).count();
            if digit_count >= 4 {
                out.push(Span { kind: PiiKind::GovernmentId, start: val.start(), end: val.end() });
            }
        }
    }
}

// ---------- 4. Bank & Financial Account Numbers ----------

pub fn iban_valid(raw: &str) -> bool {
    let clean: String = raw.chars().filter(|c| !c.is_ascii_whitespace() && *c != '-').collect();
    if clean.len() < 15 || clean.len() > 34 {
        return false;
    }
    let bytes = clean.as_bytes();
    if !bytes[0].is_ascii_uppercase() || !bytes[1].is_ascii_uppercase()
        || !bytes[2].is_ascii_digit() || !bytes[3].is_ascii_digit()
    {
        return false;
    }
    if !bytes[4..].iter().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()) {
        return false;
    }
    let mut rem: u32 = 0;
    for &b in bytes[4..].iter().chain(bytes[..4].iter()) {
        if b.is_ascii_digit() {
            rem = (rem * 10 + (b - b'0') as u32) % 97;
        } else {
            let v = (b - b'A' + 10) as u32;
            rem = (rem * 100 + v) % 97;
        }
    }
    rem == 1
}

fn detect_accounts(text: &str, out: &mut Vec<Span>) {
    static IBAN_RE: OnceLock<Regex> = OnceLock::new();
    static LABELED_ACCT_RE: OnceLock<Regex> = OnceLock::new();

    let iban_re = IBAN_RE.get_or_init(|| {
        Regex::new(r"\b[A-Z]{2}\d{2}(?:[\s\-]?[A-Z0-9]{4}){2,7}(?:[\s\-]?[A-Z0-9]{1,4})?\b").unwrap()
    });
    let acct_re = LABELED_ACCT_RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(?:(?:bank|checking|savings|BDO|BPI|UnionBank|Metrobank|LandBank|RCBC|GCash|Maya|PayMaya)\s+)?(?:account(?:\s+(?:no\.?|number|#))?|acct\.?(?:\s*(?:no\.?|#))?|routing(?:\s+(?:no\.?|number|#))?|BSB(?:\s*(?:no\.?|#))?)\s*[:=#]?\s*(\d[\d\-\s]{5,20}\d)\b",
        )
        .unwrap()
    });

    for m in iban_re.find_iter(text) {
        if iban_valid(m.as_str()) {
            out.push(Span { kind: PiiKind::AccountNumber, start: m.start(), end: m.end() });
        }
    }

    for cap in acct_re.captures_iter(text) {
        if let Some(val) = cap.get(1) {
            let s = val.as_str().trim();
            let digits: String = s.chars().filter(char::is_ascii_digit).collect();
            if (6..=20).contains(&digits.len()) && !(known_card_iin(&digits) && luhn_valid(&digits)) {
                out.push(Span {
                    kind: PiiKind::AccountNumber,
                    start: val.start(),
                    end: val.start() + s.len(),
                });
            }
        }
    }
}

// ---------- 5. Phone Numbers (US / Intl / PH / AU) ----------

fn detect_phones(text: &str, out: &mut Vec<Span>) {
    static PH_MOBILE_RE: OnceLock<Regex> = OnceLock::new();
    static PH_LANDLINE_RE: OnceLock<Regex> = OnceLock::new();
    static INTL_RE: OnceLock<Regex> = OnceLock::new();
    static US_RE: OnceLock<Regex> = OnceLock::new();
    static AU_MOBILE_RE: OnceLock<Regex> = OnceLock::new();

    let ph_mobile = PH_MOBILE_RE.get_or_init(|| {
        Regex::new(r"(?:\+63[\s\-]?9\d{2}|\b09\d{2})[\s\-]?\d{3}[\s\-]?\d{4}\b").unwrap()
    });
    let ph_landline = PH_LANDLINE_RE.get_or_init(|| {
        Regex::new(r"(?:\+63[\s\-]?(?:\(0?2\)|0?2)[\s\-]?\d{4}[\s\-]?\d{4}|\(0\d{1,2}\)[\s\-]?\d{3,4}[\s\-]?\d{4}|02[\s\-]8\d{3}[\s\-]?\d{4})\b").unwrap()
    });
    let intl = INTL_RE.get_or_init(|| {
        Regex::new(r"\+[1-9]\d{0,2}[\s\-.]?\(?\d{1,4}\)?(?:[\s\-.]?\d{2,4}){2,4}\b").unwrap()
    });
    let us = US_RE.get_or_init(|| {
        Regex::new(r"(?:\(\d{3}\)[\s\-]?\d{3}[\s\-.]?\d{4}|\b[2-9]\d{2}[\-\.]\d{3}[\-\.]\d{4})\b").unwrap()
    });
    let au = AU_MOBILE_RE.get_or_init(|| {
        Regex::new(r"\b04\d{2}[\s\-]\d{3}[\s\-]\d{3}\b").unwrap()
    });

    let mut push_checked = |start: usize, end: usize| {
        if let Some(p) = prev_char(text, start) {
            if is_ident_char(p) || p == '.' || p == '/' || p == ':' {
                return;
            }
        }
        if let Some(n) = next_char(text, end) {
            if is_ident_char(n) || n == '/' || n == ':' || dot_continues_token(text, end) {
                return;
            }
        }
        let s = &text[start..end];
        let digits: String = s.chars().filter(char::is_ascii_digit).collect();
        if !(8..=15).contains(&digits.len()) {
            return;
        }
        if s.chars().filter(|&c| c == '.').count() >= 3 {
            return;
        }
        if s.len() == 10 && s.as_bytes()[4] == b'-' && s.as_bytes()[7] == b'-' {
            return;
        }
        out.push(Span { kind: PiiKind::Phone, start, end });
    };

    for m in ph_mobile.find_iter(text) {
        push_checked(m.start(), m.end());
    }
    for m in ph_landline.find_iter(text) {
        push_checked(m.start(), m.end());
    }
    for m in intl.find_iter(text) {
        push_checked(m.start(), m.end());
    }
    for m in us.find_iter(text) {
        push_checked(m.start(), m.end());
    }
    for m in au.find_iter(text) {
        push_checked(m.start(), m.end());
    }
}

// ---------- 6. Street Addresses ----------

fn detect_addresses(text: &str, out: &mut Vec<Span>) {
    static STREET_RE: OnceLock<Regex> = OnceLock::new();
    static POBOX_RE: OnceLock<Regex> = OnceLock::new();

    let street = STREET_RE.get_or_init(|| {
        Regex::new(
            r"(?x)
            \b
            (?:(?:Unit|Apt|Suite|Ste|Lot|Blk|Block|Floor|Flr|Bldg|Building|Room|Rm|Zone|Purok)\s+[A-Za-z0-9\-]+[,\s]+){0,2}
            \d{1,5}[A-Za-z]?(?:[\-/]\d{1,5}[A-Za-z]?)?,?\s+
            (?:(?:N|S|E|W|NE|NW|SE|SW|North|South|East|West)\.?\s+)?
            (?:(?:[A-Z][A-Za-z'\.\-]+|de|del|dela|la|las|los|of)\s+){1,5}
            (?:Street|St\.?|Avenue|Ave\.?|Road|Rd\.?|Boulevard|Blvd\.?|Drive|Dr\.?|Lane|Ln\.?|Court|Ct\.?|Way|Place|Pl\.?|Terrace|Tce\.?|Crescent|Cres\.?|Highway|Hwy\.?|Circle|Cir\.?|Parkway|Pkwy\.?|Alley|Compound|Subdivision|Subd\.?|Extension|Ext\.?)
            \b
            ",
        )
        .unwrap()
    });
    let pobox = POBOX_RE.get_or_init(|| {
        Regex::new(r"(?i)\b(?:P\.?\s*O\.?|G\.?\s*P\.?\s*O\.?)\s+Box\s+\d{1,6}\b").unwrap()
    });

    for m in street.find_iter(text) {
        if let Some(p) = prev_char(text, m.start()) {
            if p == '/' || p == '_' || p == '.' || p == ':' {
                continue;
            }
        }
        if m.as_str().contains('_') || m.as_str().contains("::") {
            continue;
        }
        out.push(Span { kind: PiiKind::Address, start: m.start(), end: m.end() });
    }

    for m in pobox.find_iter(text) {
        out.push(Span { kind: PiiKind::Address, start: m.start(), end: m.end() });
    }
}

// ---------- 7. Context-Anchored Person Names ----------

const NAME_STOPWORDS: &[&str] = &[
    "all", "everyone", "team", "folks", "there", "here", "support", "admin", "administrator",
    "user", "assistant", "system", "heron", "claude", "grok", "bot", "agent", "owner", "client",
    "server", "error", "warning", "info", "debug", "config", "settings", "default", "none",
    "null", "true", "false", "unknown", "anonymous", "guest", "noreply", "no-reply", "billing",
    "sales", "orders", "service", "notifications", "security", "privacy", "update", "updates",
    "hello", "hi", "dear", "thanks", "regards", "sincerely", "cheers", "best", "sir", "madam",
    "friend", "friends", "colleagues", "members", "staff", "management", "department", "office",
    "rust", "swift", "python", "typescript", "javascript", "linux", "macos", "iphone", "github",
];

fn is_plausible_name(candidate: &str) -> bool {
    let trimmed = candidate.trim();
    if trimmed.len() < 3 || trimmed.len() > 60 {
        return false;
    }
    if trimmed.bytes().any(|b| b.is_ascii_digit() || matches!(b, b'@' | b'/' | b'\\' | b'_' | b'<' | b'>' | b'{' | b'}' | b'[' | b']' | b'=' | b':' | b';')) {
        return false;
    }
    let words: Vec<&str> = trimmed.split_whitespace().collect();
    if words.is_empty() || words.len() > 4 {
        return false;
    }
    const PARTICLES: &[&str] = &["de", "del", "dela", "la", "las", "los", "van", "von", "da", "dos", "san", "sta."];
    let mut non_particle = 0usize;
    for (i, w) in words.iter().enumerate() {
        let lower = w.trim_end_matches('.').to_ascii_lowercase();
        if NAME_STOPWORDS.contains(&lower.as_str()) {
            return false;
        }
        if i > 0 && PARTICLES.contains(&lower.as_str()) {
            continue;
        }
        let Some(first) = w.chars().next() else { return false };
        if !first.is_uppercase() {
            return false;
        }
        if w.len() >= 2 && w.chars().all(|c| c.is_ascii_uppercase()) && words.len() == 1 {
            return false;
        }
        non_particle += 1;
    }
    non_particle >= 1
}

fn detect_names(text: &str, out: &mut Vec<Span>) {
    static HEADER_RE: OnceLock<Regex> = OnceLock::new();
    static INTRO_RE: OnceLock<Regex> = OnceLock::new();
    static LABEL_RE: OnceLock<Regex> = OnceLock::new();
    static HONORIFIC_RE: OnceLock<Regex> = OnceLock::new();
    static GREETING_RE: OnceLock<Regex> = OnceLock::new();
    static SIGNOFF_RE: OnceLock<Regex> = OnceLock::new();

    let header = HEADER_RE.get_or_init(|| {
        Regex::new(r#"(?im)^(?:From|To|Cc|Bcc|Reply-To|Sender)\s*:\s*"?([A-Z][A-Za-z'\.\-]+(?:\s+[A-Za-z'\.\-]+){0,3})"?\s*<"#).unwrap()
    });
    let intro = INTRO_RE.get_or_init(|| {
        Regex::new(r"(?i)\b(?:my\s+name\s+is|call\s+me|this\s+is|signed\s+by)\s+(?-i:([A-Z][a-z'\-]+(?:\s+(?:(?:de|del|dela|la|van|von|da|san)\s+)?[A-Z][a-z'\-]+){1,2}))\b").unwrap()
    });
    let label = LABEL_RE.get_or_init(|| {
        Regex::new(r"(?im)(?:^|[ \t,;])(?:full\s+name|name|attn|attention|contact(?:\s+person)?|recipient|receiver|customer|client|patient|employee|applicant|signed\s+by)\s*[:\-]\s*(?-i:([A-Z][a-z'\-]+(?:\s+(?:(?:de|del|dela|la|van|von|da|san)\s+)?[A-Z][a-z'\-]+){1,2}))\b").unwrap()
    });
    let honorific = HONORIFIC_RE.get_or_init(|| {
        Regex::new(r"\b(?:Mr|Mrs|Ms|Miss|Dr|Prof|Engr|Atty)\.?\s+([A-Z][a-z'\-]+(?:\s+(?:(?:de|del|dela|la|van|von|da|san)\s+)?[A-Z][a-z'\-]+){0,2})\b").unwrap()
    });
    let greeting = GREETING_RE.get_or_init(|| {
        Regex::new(r"(?im)^[ \t]*(?:hi|hello|dear|hey)[ \t]+(?-i:([A-Z][a-z'\-]+(?:[ \t]+(?:(?:de|del|dela|la|van|von|da|san)[ \t]+)?[A-Z][a-z'\-]+){0,2}))[ \t]*[,!]").unwrap()
    });
    let signoff = SIGNOFF_RE.get_or_init(|| {
        Regex::new(r"(?im)^[ \t]*(?:best\s+regards|kind\s+regards|warm\s+regards|regards|sincerely|cheers|many\s+thanks|thanks|thank\s+you)[ \t]*[,.!]?[ \t]*\r?\n[ \t]*(?-i:([A-Z][a-z'\-]+(?:[ \t]+(?:(?:de|del|dela|la|van|von|da|san)[ \t]+)?[A-Z][a-z'\-]+){1,2}))[ \t]*(?:\r?\n|$)").unwrap()
    });

    for re in [header, intro, label, honorific, greeting, signoff] {
        for cap in re.captures_iter(text) {
            if let Some(m) = cap.get(1) {
                let candidate = m.as_str().trim();
                if is_plausible_name(candidate) {
                    let lead = m.as_str().len() - m.as_str().trim_start().len();
                    let start = m.start() + lead;
                    let end = start + candidate.len();
                    out.push(Span { kind: PiiKind::Name, start, end });
                }
            }
        }
    }
}
