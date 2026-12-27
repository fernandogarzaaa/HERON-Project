//! Shared filesystem checks for every session reader.
//!
//! A reader never follows a link, never opens a credential file, and never
//! reads more than the size cap. Directory walks stop at a depth and an entry
//! count so a planted tree cannot stall a pass.

use anyhow::Result;
use std::io::Read;
use std::path::Path;

/// The most read from one JSON, text, or binary session file.
pub const MAX_BYTES: u64 = 256 * 1024 * 1024;
/// How deep a recursive session walk may go.
pub const MAX_DEPTH: usize = 8;

/// Files that hold keys, tokens or environment secrets are never opened.
pub fn secret(path: &Path) -> bool {
    path.components().any(|c| {
        let name = c.as_os_str().to_string_lossy().to_ascii_lowercase();
        name == ".env"
            || name.starts_with(".env.")
            || name.ends_with(".key")
            || name.contains("credential")
            || name == "auth.json"
            || name == "oauth.json"
            || name.ends_with(".pem")
            || name == "id_rsa"
            || name == "id_ed25519"
    })
}

/// A regular file that is not a link. Missing, a folder, or a link is false.
pub fn regular_file(path: &Path) -> bool {
    std::fs::symlink_metadata(path).is_ok_and(|meta| meta.is_file())
}

/// A folder that is not a link.
pub fn regular_dir(path: &Path) -> bool {
    std::fs::symlink_metadata(path).is_ok_and(|meta| meta.is_dir())
}

/// Refuse a path that is a secret, a link, or not a regular file.
pub fn openable(path: &Path) -> Result<()> {
    anyhow::ensure!(!secret(path), "not a session file");
    anyhow::ensure!(regular_file(path), "not a file");
    Ok(())
}

/// Bytes of a regular file, with the shared size cap. Links are not followed.
pub fn bytes(path: &Path) -> Result<Vec<u8>> {
    openable(path)?;
    let file = std::fs::File::open(path)?;
    let meta = file.metadata()?;
    anyhow::ensure!(meta.is_file(), "not a file");
    anyhow::ensure!(meta.len() <= MAX_BYTES, "too large");
    let mut raw = vec![];
    file.take(MAX_BYTES + 1).read_to_end(&mut raw)?;
    anyhow::ensure!(raw.len() as u64 <= MAX_BYTES, "too large");
    Ok(raw)
}

/// Text of a regular file, with the shared size cap. Links are not followed.
pub fn text(path: &Path) -> Result<String> {
    let raw = bytes(path)?;
    Ok(String::from_utf8_lossy(&raw).into_owned())
}

/// Change time and size of a regular file. Links and missing files are None.
pub fn stamp(path: &Path) -> Option<(i64, u64)> {
    let meta = std::fs::symlink_metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    let changed = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_secs() as i64);
    Some((changed, meta.len()))
}
