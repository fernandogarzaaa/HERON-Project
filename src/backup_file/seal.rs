//! The encryption of a backup file: Argon2id turns the password into a key, and AES-256-GCM seals the
//! content in pieces, so a file of any size needs little memory. Each piece is numbered and the last
//! one is marked, so pieces cannot be moved, repeated or cut off unnoticed.

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use anyhow::{bail, Result};
use std::io::{Error, Read, Write};
use zeroize::Zeroizing;

const MAGIC: &[u8; 8] = b"HERONBK1";
const PIECE: usize = 64 * 1024;
const TAG: usize = 16;
/// The magic, 16 bytes of salt, and the memory (KiB), passes and lanes of Argon2id.
const HEADER: usize = 8 + 16 + 12;
const COST: [u32; 3] = if cfg!(test) { [64, 1, 1] } else { [64 * 1024, 3, 1] };
/// The most a file may ask for, so a made-up one cannot use up the computer's memory.
const MOST: [u32; 3] = [1024 * 1024, 16, 8];

pub const DAMAGED: &str = "This backup file is damaged or incomplete.";
pub const WRONG: &str = "That is not the password of this backup, or the file is damaged.";

/// Whether opening a file failed at its first piece, as it does with the wrong password.
pub fn is_wrong_password(e: &anyhow::Error) -> bool {
    e.root_cause().to_string() == WRONG
}

/// Whether the file at `path` starts as a backup file does.
pub fn is_backup_file(path: &std::path::Path) -> bool {
    let mut start = [0; 8];
    std::fs::File::open(path).and_then(|mut f| f.read_exact(&mut start)).is_ok() && &start == MAGIC
}

struct Cipher {
    cipher: Aes256Gcm,
    header: [u8; HEADER],
    piece: u32,
}

impl Cipher {
    fn new(password: &str, header: [u8; HEADER]) -> Result<Cipher> {
        let number = |i: usize| u32::from_le_bytes(std::array::from_fn(|n| header[24 + i * 4 + n]));
        let cost: [u32; 3] = std::array::from_fn(number);
        if cost.iter().zip(MOST).any(|(c, most)| *c > most) {
            bail!(DAMAGED);
        }
        let params = argon2::Params::new(cost[0], cost[1], cost[2], Some(32)).map_err(|_| anyhow::anyhow!(DAMAGED))?;
        let mut key = Zeroizing::new([0; 32]);
        argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params)
            .hash_password_into(password.as_bytes(), &header[8..24], key.as_mut())
            .map_err(|e| anyhow::anyhow!("the password could not be used: {e}"))?;
        Ok(Cipher { cipher: Aes256Gcm::new_from_slice(key.as_ref())?, header, piece: 0 })
    }

    /// The nonce of the next piece. The key is new for every file, so a count is never used twice.
    fn nonce(&mut self, last: bool) -> std::io::Result<[u8; 12]> {
        let mut nonce = [0; 12];
        nonce[..4].copy_from_slice(&self.piece.to_be_bytes());
        nonce[11] = last as u8;
        self.piece = self.piece.checked_add(1).ok_or_else(|| Error::other("there is too much data for one backup file"))?;
        Ok(nonce)
    }

    fn seal(&mut self, plain: &[u8], last: bool) -> std::io::Result<Vec<u8>> {
        let nonce = self.nonce(last)?;
        self.cipher.encrypt(Nonce::from_slice(&nonce), Payload { msg: plain, aad: &self.header }).map_err(|_| Error::other("the backup could not be encrypted"))
    }

    fn open(&mut self, sealed: &[u8], last: bool) -> std::io::Result<Vec<u8>> {
        let why = if self.piece == 0 { WRONG } else { DAMAGED };
        let nonce = self.nonce(last)?;
        self.cipher.decrypt(Nonce::from_slice(&nonce), Payload { msg: sealed, aad: &self.header }).map_err(|_| Error::other(why))
    }
}

pub struct Sealer<W: Write> {
    out: W,
    cipher: Cipher,
    waiting: Vec<u8>,
}

impl<W: Write> Sealer<W> {
    pub fn new(mut out: W, password: &str) -> Result<Self> {
        let mut header = [0; HEADER];
        header[..8].copy_from_slice(MAGIC);
        header[8..24].copy_from_slice(uuid::Uuid::new_v4().as_bytes());
        for (i, n) in COST.iter().enumerate() {
            header[24 + i * 4..28 + i * 4].copy_from_slice(&n.to_le_bytes());
        }
        out.write_all(&header)?;
        Ok(Sealer { out, cipher: Cipher::new(password, header)?, waiting: Vec::with_capacity(PIECE) })
    }

    pub fn finish(mut self) -> Result<W> {
        let last = self.cipher.seal(&self.waiting, true)?;
        self.out.write_all(&last)?;
        self.out.flush()?;
        Ok(self.out)
    }
}

impl<W: Write> Write for Sealer<W> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        if self.waiting.len() == PIECE {
            let sealed = self.cipher.seal(&self.waiting, false)?;
            self.out.write_all(&sealed)?;
            self.waiting.clear();
        }
        let n = bytes.len().min(PIECE - self.waiting.len());
        self.waiting.extend_from_slice(&bytes[..n]);
        Ok(n)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.out.flush()
    }
}

pub struct Opener<R: Read> {
    from: R,
    cipher: Cipher,
    /// The piece after the one being read. Empty means that one is the last.
    next: Vec<u8>,
    plain: Vec<u8>,
    at: usize,
    done: bool,
}

impl<R: Read> Opener<R> {
    pub fn new(mut from: R, password: &str) -> Result<Self> {
        let mut header = [0; HEADER];
        if from.read_exact(&mut header).is_err() || &header[..8] != MAGIC {
            bail!("This is not a Heron backup file.");
        }
        let next = piece(&mut from)?;
        let mut opener = Opener { from, cipher: Cipher::new(password, header)?, next, plain: vec![], at: 0, done: false };
        opener.advance()?;
        Ok(opener)
    }

    fn advance(&mut self) -> std::io::Result<()> {
        let after = piece(&mut self.from)?;
        let sealed = std::mem::replace(&mut self.next, after);
        self.done = self.next.is_empty();
        self.plain = self.cipher.open(&sealed, self.done)?;
        self.at = 0;
        Ok(())
    }
}

fn piece(from: &mut impl Read) -> std::io::Result<Vec<u8>> {
    let mut piece = Vec::with_capacity(PIECE + TAG);
    from.take((PIECE + TAG) as u64).read_to_end(&mut piece)?;
    Ok(piece)
}

impl<R: Read> Read for Opener<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        while self.at == self.plain.len() {
            if self.done {
                return Ok(0);
            }
            self.advance()?;
        }
        let n = buf.len().min(self.plain.len() - self.at);
        buf[..n].copy_from_slice(&self.plain[self.at..self.at + n]);
        self.at += n;
        Ok(n)
    }
}
