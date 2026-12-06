//! An exportable signature over the activity log's current head.
//!
//! The key stays in Heron's home. The export carries the entry count, the head
//! hash, and the signature. It does not carry the key. A changed hash or a
//! changed signature does not check.

use anyhow::{bail, Context, Result};
use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use std::fs;
#[cfg(unix)]
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

type HmacSha256 = Hmac<Sha256>;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SignedHead {
    pub entries: usize,
    pub hash: String,
    pub signature: String,
}

pub fn export(home: &Path, entries: usize, hash: &str) -> Result<SignedHead> {
    if hash.chars().any(|c| !c.is_ascii_hexdigit()) && !hash.is_empty() {
        bail!("the audit head is not a hash");
    }
    let key = load_or_create_key(home)?;
    Ok(SignedHead {
        entries,
        hash: hash.to_string(),
        signature: sign(&key, entries, hash),
    })
}

pub fn signature_ok(home: &Path, signed: &SignedHead) -> Result<bool> {
    let key = fs::read(key_path(home)).context("this computer has no audit signing key")?;
    let want = sign(&key, signed.entries, &signed.hash);
    Ok(constant_time_eq(&want, &signed.signature))
}

fn key_path(home: &Path) -> std::path::PathBuf {
    home.join("audit.key")
}

fn load_or_create_key(home: &Path) -> Result<Vec<u8>> {
    let path = key_path(home);
    if path.is_file() {
        let key = fs::read(&path)?;
        if key.len() == 32 {
            return Ok(key);
        }
        bail!("the audit signing key is damaged");
    }
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let mut bytes = [0u8; 32];
    bytes[..16].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
    bytes[16..].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
    fs::write(&path, bytes)?;
    #[cfg(unix)]
    {
        let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    }
    Ok(bytes.to_vec())
}

fn sign(key: &[u8], entries: usize, hash: &str) -> String {
    let mut mac = HmacSha256::new_from_slice(key).expect("hmac accepts a 32 byte key");
    mac.update(&(entries as u64).to_le_bytes());
    mac.update(&(hash.len() as u64).to_le_bytes());
    mac.update(hash.as_bytes());
    hex_encode(&mac.finalize().into_bytes())
}

fn constant_time_eq(a: &str, b: &str) -> bool {
    if a.len() != b.len() {
        return false;
    }
    a.bytes()
        .zip(b.bytes())
        .fold(0u8, |acc, (x, y)| acc | (x ^ y))
        == 0
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(HEX[(byte >> 4) as usize] as char);
        out.push(HEX[(byte & 0xf) as usize] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_export_is_signed_and_does_not_carry_the_key() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let signed = export(&home, 2, "abc123").unwrap();
        let text = serde_json::to_string(&signed).unwrap();
        let key = fs::read(home.join("audit.key")).unwrap();
        let key_hex = hex_encode(&key);
        assert!(!text.contains(&key_hex), "{text}");
        assert!(signature_ok(&home, &signed).unwrap());
        let mut changed = signed.clone();
        changed.hash = "abc124".into();
        assert!(!signature_ok(&home, &changed).unwrap());
        let mut resigned = signed.clone();
        let flipped = if resigned.signature.starts_with('a') {
            'b'
        } else {
            'a'
        };
        resigned.signature.replace_range(0..1, &flipped.to_string());
        assert!(!signature_ok(&home, &resigned).unwrap());
    }

    #[test]
    fn a_later_entry_moves_the_head_the_export_signed() {
        let store = crate::store::Store::in_memory().unwrap();
        store.audit("s", "tool", "", "allowed", "one");
        let chain = store.audit_chain().unwrap();
        assert!(chain.broken_at.is_none());
        let dir = tempfile::tempdir().unwrap();
        let signed = export(dir.path(), chain.entries, &chain.hash).unwrap();
        assert!(signature_ok(dir.path(), &signed).unwrap());
        store.audit("s", "tool", "", "allowed", "two");
        let later = store.audit_chain().unwrap();
        assert_ne!(later.hash, signed.hash);
        assert_ne!(later.entries, signed.entries);
    }
}
