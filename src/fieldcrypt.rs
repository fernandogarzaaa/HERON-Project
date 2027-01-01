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
    Sealer::new(key_hex)?.seal(plain)
}

/// Plaintext rows (from before encryption, or from a restored older copy) come back unchanged.
pub fn open(key_hex: &str, stored: &str) -> String {
    if !stored.starts_with(PREFIX) {
        return stored.to_string();
    }
    match Sealer::new(key_hex) {
        Ok(sealer) => sealer.open(stored),
        Err(()) => stored.to_string(),
    }
}

/// One key, made ready once. [`seal`] and [`open`] decode the key and set the cipher up on every
/// call; a caller that reads or writes many values with one key (a conversation, the activity log)
/// keeps this instead. What it writes and reads is exactly what those two do.
#[derive(Clone)]
pub struct Sealer {
    cipher: Aes256Gcm,
}

impl Sealer {
    pub fn new(key_hex: &str) -> Result<Sealer, ()> {
        let key = decode_key(key_hex)?;
        Ok(Sealer { cipher: Aes256Gcm::new_from_slice(&key).map_err(|_| ())? })
    }

    /// Always encrypts, as [`seal`] does.
    pub fn seal(&self, plain: &str) -> Result<String, ()> {
        let mut nonce_bytes = [0u8; 12];
        ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut nonce_bytes).map_err(|_| ())?;
        let ct = self.cipher.encrypt(Nonce::from_slice(&nonce_bytes), plain.as_bytes()).map_err(|_| ())?;
        let mut packed = nonce_bytes.to_vec();
        packed.extend(ct);
        Ok(format!("{PREFIX}{}", base64::engine::general_purpose::STANDARD.encode(packed)))
    }

    /// Like [`try_open`]: a sealed value this key cannot open is an error.
    pub fn try_open(&self, stored: &str) -> Result<String, ()> {
        if !stored.starts_with(PREFIX) {
            return Ok(stored.to_string());
        }
        let opened = self.open(stored);
        if opened == stored {
            return Err(());
        }
        Ok(opened)
    }

    /// Plaintext rows come back unchanged, and so does a value this key cannot open.
    pub fn open(&self, stored: &str) -> String {
        let Some(rest) = stored.strip_prefix(PREFIX) else { return stored.to_string() };
        let Ok(packed) = base64::engine::general_purpose::STANDARD.decode(rest) else { return stored.to_string() };
        if packed.len() < 12 {
            return stored.to_string();
        }
        let (nonce, ct) = packed.split_at(12);
        self.cipher.decrypt(Nonce::from_slice(nonce), ct).ok().and_then(|bytes| String::from_utf8(bytes).ok()).unwrap_or_else(|| stored.to_string())
    }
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
    fn a_prepared_key_reads_and_writes_what_the_plain_functions_do() {
        let key = "ab".repeat(32);
        let sealer = Sealer::new(&key).unwrap();
        let by_sealer = sealer.seal("book the ferry").unwrap();
        assert!(by_sealer.starts_with(PREFIX));
        assert_eq!(open(&key, &by_sealer), "book the ferry");
        assert_eq!(sealer.open(&seal(&key, "book the ferry").unwrap()), "book the ferry");
        assert_eq!(sealer.open(&sealer.open(&sealer.seal(&by_sealer).unwrap())), "book the ferry", "it always encrypts, as seal does");
        for odd in ["plain text", "enc1:", "enc1:not base64!", "enc1:AAAA"] {
            assert_eq!(sealer.open(odd), open(&key, odd), "{odd}");
            assert_eq!(sealer.open(odd), odd);
        }
        let other = Sealer::new(&"cd".repeat(32)).unwrap();
        assert_eq!(other.open(&by_sealer), by_sealer, "another key leaves it as stored");
        assert_eq!(other.try_open(&by_sealer), Err(()));
        assert_eq!(sealer.try_open(&by_sealer).as_deref(), Ok("book the ferry"));
        assert_eq!(sealer.try_open("plain text").as_deref(), Ok("plain text"));
        assert!(Sealer::new("short").is_err());
    }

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
