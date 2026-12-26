//! Windsurf keeps each Cascade conversation as one `.pb` file under `~/.codeium/windsurf/cascade`.
//! The file is AES-256-GCM with a key the language server carries; a file that does not open is
//! skipped. Implicit trajectories and plans sit in other folders and are not read.

use super::read::{bytes, End, Parsed};
use super::{Stop, TurnText};
use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use anyhow::Result;
use std::path::Path;

/// The key Windsurf's language server uses for every local Cascade file.
const KEY: &[u8; 32] = b"safeCodeiumworldKeYsecretBalloon";

pub fn read(path: &Path) -> Result<Option<Parsed>> {
    let raw = bytes(path)?;
    let plain = open(&raw).unwrap_or(raw);
    let Some(traj) = Fields::parse(&plain) else { return Ok(None) };
    let id = traj.string(6).or_else(|| path.file_stem().map(|n| n.to_string_lossy().into_owned())).unwrap_or_default();
    let mut out = Parsed { id, title: traj.string(10).unwrap_or_default(), cwd: workspace(&traj), ..Default::default() };
    for step in traj.messages(2) {
        if let Some(user) = step.message(19) {
            let text = user.string(2).or_else(|| user.string(1)).unwrap_or_default();
            if !text.trim().is_empty() {
                out.end = End::Open;
                out.push(TurnText { user: true, text: text.trim().into(), at: stamp(&step) });
            }
        }
        if let Some(reply) = step.message(20) {
            let text = reply.string(1).or_else(|| reply.string(8)).unwrap_or_default();
            out.end = End::Ended(Stop::Finished);
            if !text.trim().is_empty() {
                out.push(TurnText { user: false, text: text.trim().into(), at: stamp(&step) });
            }
        }
    }
    Ok(Some(out))
}

fn open(raw: &[u8]) -> Option<Vec<u8>> {
    if raw.len() < 12 + 16 {
        return None;
    }
    let cipher = Aes256Gcm::new_from_slice(KEY).ok()?;
    cipher.decrypt(Nonce::from_slice(&raw[..12]), &raw[12..]).ok()
}

fn workspace(traj: &Fields) -> String {
    let Some(meta) = traj.message(7) else { return String::new() };
    let Some(space) = meta.messages(1).into_iter().next() else { return String::new() };
    let uri = space.string(2).or_else(|| space.string(1)).unwrap_or_default();
    uri.strip_prefix("file://").unwrap_or(&uri).to_string()
}

fn stamp(step: &Fields) -> String {
    step.message(5).and_then(|m| m.varint(1)).and_then(|n| chrono::DateTime::from_timestamp(n as i64, 0)).map(|t| t.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)).unwrap_or_default()
}

/// A protobuf message, kept as field number to length-delimited or varint values.
struct Fields {
    bytes: Vec<(u32, Vec<u8>)>,
    vars: Vec<(u32, u64)>,
}

impl Fields {
    fn parse(raw: &[u8]) -> Option<Self> {
        let mut i = 0;
        let mut bytes = vec![];
        let mut vars = vec![];
        while i < raw.len() {
            let (key, n) = varint(&raw[i..])?;
            i += n;
            let field = (key >> 3) as u32;
            match key & 7 {
                0 => {
                    let (v, n) = varint(&raw[i..])?;
                    i += n;
                    vars.push((field, v));
                }
                1 => i = i.checked_add(8)?,
                2 => {
                    let (len, n) = varint(&raw[i..])?;
                    i += n;
                    let end = i.checked_add(len as usize)?;
                    bytes.push((field, raw.get(i..end)?.to_vec()));
                    i = end;
                }
                5 => i = i.checked_add(4)?,
                _ => return None,
            }
        }
        Some(Fields { bytes, vars })
    }

    fn string(&self, field: u32) -> Option<String> {
        self.bytes.iter().find(|(f, _)| *f == field).and_then(|(_, b)| String::from_utf8(b.clone()).ok()).filter(|s| !s.is_empty())
    }

    fn message(&self, field: u32) -> Option<Fields> {
        self.bytes.iter().find(|(f, _)| *f == field).and_then(|(_, b)| Fields::parse(b))
    }

    fn messages(&self, field: u32) -> Vec<Fields> {
        self.bytes.iter().filter(|(f, _)| *f == field).filter_map(|(_, b)| Fields::parse(b)).collect()
    }

    fn varint(&self, field: u32) -> Option<u64> {
        self.vars.iter().find(|(f, _)| *f == field).map(|(_, v)| *v)
    }
}

fn varint(raw: &[u8]) -> Option<(u64, usize)> {
    let mut n = 0u64;
    for (i, b) in raw.iter().enumerate().take(10) {
        n |= u64::from(b & 0x7f) << (7 * i);
        if b & 0x80 == 0 {
            return Some((n, i + 1));
        }
    }
    None
}

#[cfg(test)]
pub fn seal_for_test(plain: &[u8]) -> Vec<u8> {
    let cipher = Aes256Gcm::new_from_slice(KEY).unwrap();
    let nonce = [7u8; 12];
    let mut out = nonce.to_vec();
    out.extend(cipher.encrypt(Nonce::from_slice(&nonce), plain).unwrap());
    out
}

#[cfg(test)]
pub fn encode_for_test(id: &str, title: &str, cwd: &str, turns: &[(&str, &str)]) -> Vec<u8> {
    let mut traj = vec![];
    put_str(&mut traj, 6, id);
    put_str(&mut traj, 10, title);
    let mut space = vec![];
    put_str(&mut space, 2, &format!("file://{cwd}"));
    let mut meta = vec![];
    put_msg(&mut meta, 1, &space);
    put_msg(&mut traj, 7, &meta);
    for (user, reply) in turns {
        let mut step = vec![];
        if !user.is_empty() {
            let mut u = vec![];
            put_str(&mut u, 2, user);
            put_msg(&mut step, 19, &u);
        }
        if !reply.is_empty() {
            let mut r = vec![];
            put_str(&mut r, 1, reply);
            put_msg(&mut step, 20, &r);
        }
        put_msg(&mut traj, 2, &step);
    }
    traj
}

#[cfg(test)]
fn put_str(out: &mut Vec<u8>, field: u32, text: &str) {
    put_msg(out, field, text.as_bytes());
}

#[cfg(test)]
fn put_msg(out: &mut Vec<u8>, field: u32, body: &[u8]) {
    put_varint(out, u64::from((field << 3) | 2));
    put_varint(out, body.len() as u64);
    out.extend(body);
}

#[cfg(test)]
fn put_varint(out: &mut Vec<u8>, mut n: u64) {
    while n >= 0x80 {
        out.push((n as u8) | 0x80);
        n >>= 7;
    }
    out.push(n as u8);
}
