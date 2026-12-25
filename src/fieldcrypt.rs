//! Field encryption for conversation and audit text stored in `heron.db`.
//!
//! The database file stays ordinary SQLite. SQLCipher's bundled build refuses the online backup
//! API (`backup is not supported with encrypted databases`), which is how Heron snapshots a
//! database before an upgrade and how `heron restore` copies one. Encrypting the sensitive text
//! keeps that path, the migrations, FTS, and the universal Mac build.

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use base64::Engine;

const PREFIX: &str = "enc1:";

/// Always encrypts, also text that itself begins with the cipher prefix. A caller going over stored
/// values that may already be sealed asks [`is_sealed`] first.
pub fn seal(key_hex: &str, plain: &str) -> Result<String, ()> {
    let key = decode_key(key_hex)?;
    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|_| ())?;
    let mut nonce_bytes = [0u8; 12];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut nonce_bytes).map_err(|_| ())?;
    let ct = cipher.encrypt(Nonce::from_slice(&nonce_bytes), plain.as_bytes()).map_err(|_| ())?;
    let mut packed = nonce_bytes.to_vec();
    packed.extend(ct);
    Ok(format!("{PREFIX}{}", base64::engine::general_purpose::STANDARD.encode(packed)))
}

/// Plaintext rows (from before encryption, or from a restored older copy) come back unchanged.
pub fn open(key_hex: &str, stored: &str) -> String {
    let Some(rest) = stored.strip_prefix(PREFIX) else { return stored.to_string() };
    let Ok(key) = decode_key(key_hex) else { return stored.to_string() };
    let Ok(packed) = base64::engine::general_purpose::STANDARD.decode(rest) else { return stored.to_string() };
    if packed.len() < 12 {
        return stored.to_string();
    }
    let (nonce, ct) = packed.split_at(12);
    let Ok(cipher) = Aes256Gcm::new_from_slice(&key) else { return stored.to_string() };
    cipher.decrypt(Nonce::from_slice(nonce), ct).ok().and_then(|bytes| String::from_utf8(bytes).ok()).unwrap_or_else(|| stored.to_string())
}

/// Like [`open`], but a value that carries the cipher prefix and cannot be decrypted with this key
/// (a wrong or replaced key, a damaged row) is an error instead of coming back as ciphertext.
/// Plaintext without the prefix still comes back unchanged, so legacy rows read as before.
pub fn try_open(key_hex: &str, stored: &str) -> Result<String, ()> {
    if !stored.starts_with(PREFIX) {
        return Ok(stored.to_string());
    }
    let opened = open(key_hex, stored);
    if opened == stored {
        return Err(());
    }
    Ok(opened)
}

/// Whether a stored value carries the cipher prefix.
pub fn is_sealed(stored: &str) -> bool {
    stored.starts_with(PREFIX)
}

fn decode_key(text: &str) -> Result<[u8; 32], ()> {
    if text.len() != 64 {
        return Err(());
    }
    let mut out = [0u8; 32];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[i * 2..i * 2 + 2], 16).map_err(|_| ())?;
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_that_begins_like_sealed_text_is_sealed_too() {
        let key = "11".repeat(32);
        let plain = "enc1: is how the note starts";
        let sealed = seal(&key, plain).unwrap();
        assert!(is_sealed(&sealed) && !sealed.contains("note"));
        assert_eq!(open(&key, &sealed), plain);
        assert_eq!(try_open(&key, &sealed), Ok(plain.to_string()));
        assert_ne!(seal(&key, plain).unwrap(), sealed, "a new nonce each time");
    }

    #[test]
    fn a_sealed_value_round_trips_and_plaintext_is_left_alone() {
        let key = "ab".repeat(32);
        let sealed = seal(&key, "book the ferry").unwrap();
        assert!(sealed.starts_with(PREFIX));
        assert_eq!(open(&key, &sealed), "book the ferry");
        assert_eq!(open(&key, "book the ferry"), "book the ferry");
        assert_ne!(sealed, "book the ferry");
    }

    #[test]
    fn try_open_refuses_a_wrong_key_and_passes_plaintext_through() {
        let key = "ab".repeat(32);
        let other = "cd".repeat(32);
        let sealed = seal(&key, "meet at noon").unwrap();
        assert!(is_sealed(&sealed));
        assert_eq!(try_open(&key, &sealed), Ok("meet at noon".to_string()));
        assert_eq!(try_open(&other, &sealed), Err(()));
        assert_eq!(try_open("not-a-key", &sealed), Err(()));
        assert_eq!(try_open(&other, "legacy plain text"), Ok("legacy plain text".to_string()));
        assert!(!is_sealed("legacy plain text"));
    }
}
