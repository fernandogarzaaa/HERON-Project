//! Local speech. Kokoro is the default file. Pocket is optional.
//! A file is kept only when its SHA-256 matches the pin. Synthesis never takes a URL.

use crate::voices::{AgentVoice, KOKORO, OWNER, POCKET, SYSTEM};
use anyhow::{bail, Result};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};

/// Kokoro-82M v1.0 ONNX, 8-bit mixed precision, as published by onnx-community.
pub const KOKORO_FILE: &str = "model_q8f16.onnx";
pub const KOKORO_SHA256: &str = "04c658aec1b6008857c2ad10f8c589d4180d0ec427e7e6118ceb487e215c3cd0";
/// Default Kokoro voice bank, `af_heart`, raw little-endian f32, 510 rows by 256.
pub const KOKORO_HEART_SHA256: &str =
    "d583ccff3cdca2f7fae535cb998ac07e9fcb90f09737b9a41fa2734ec44a8f0b";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SpeechPlan {
    /// The macOS system voice. Used when a model file is missing or fails its check.
    System,
    /// A checksum-verified file on this computer.
    Local {
        engine: String,
        voice_id: String,
        model: PathBuf,
    },
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn engine_dir(home: &Path, engine: &str) -> Result<PathBuf> {
    if engine != KOKORO && engine != POCKET {
        bail!("unknown voice engine");
    }
    let dir = home.join("voices").join(engine);
    if !dir.starts_with(home) {
        bail!("voice files stay inside the Heron home");
    }
    Ok(dir)
}

/// Write `bytes` under the Heron home only if they match `expected_sha256`. A mismatch leaves nothing.
pub fn accept_model(
    home: &Path,
    engine: &str,
    file_name: &str,
    bytes: &[u8],
    expected_sha256: &str,
) -> Result<PathBuf> {
    if file_name.contains(['/', '\\']) || file_name.is_empty() {
        bail!("bad model file");
    }
    let got = sha256_hex(bytes);
    let dir = engine_dir(home, engine)?;
    let path = dir.join(file_name);
    if got != expected_sha256 {
        if path.exists() {
            let _ = fs::remove_file(&path);
        }
        bail!("checksum");
    }
    fs::create_dir_all(&dir)?;
    fs::write(&path, bytes)?;
    Ok(path)
}

/// Install the pinned Kokoro file. Anything else is deleted and refused.
pub fn install_kokoro(home: &Path, bytes: &[u8]) -> Result<PathBuf> {
    accept_model(home, KOKORO, KOKORO_FILE, bytes, KOKORO_SHA256)
}

pub fn file_is_kokoro(path: &Path) -> bool {
    file_matches(path, KOKORO_SHA256)
}

/// `af_heart` must match the published pin. Any other Kokoro voice needs a sibling `.sha256` file.
pub fn kokoro_voice_ok(path: &Path, voice_id: &str) -> bool {
    if voice_id == "af_heart" {
        return file_matches(path, KOKORO_HEART_SHA256);
    }
    let expected = fs::read_to_string(path.with_extension("sha256")).unwrap_or_default();
    let expected = expected.trim();
    !expected.is_empty() && file_matches(path, expected)
}

/// Checksum the plan, then put Kokoro audio in the live session. Pocket is a later engine.
pub fn speak(
    home: &Path,
    voice: &AgentVoice,
    owner_ready: bool,
    text: &str,
    session: &mut crate::voice::LiveVoice,
) -> Result<SpeechPlan> {
    let plan = prepare(home, voice, owner_ready)?;
    if let SpeechPlan::Local {
        engine,
        voice_id,
        model,
    } = &plan
    {
        if engine == KOKORO {
            let dir = model.parent().unwrap_or(home);
            crate::kokoro::speak_kokoro(dir, voice_id, text, session)?;
        }
    }
    Ok(plan)
}

fn file_matches(path: &Path, expected_sha256: &str) -> bool {
    fs::read(path)
        .map(|bytes| sha256_hex(&bytes) == expected_sha256)
        .unwrap_or(false)
}

/// What Talk should use. No network address is accepted. A failed check falls back to the system voice.
pub fn prepare(home: &Path, voice: &AgentVoice, owner_ready: bool) -> Result<SpeechPlan> {
    let engine = voice.engine.trim();
    let id = voice.voice_id.trim();
    if engine == SYSTEM || engine.is_empty() {
        return Ok(SpeechPlan::System);
    }
    if engine != KOKORO && engine != POCKET {
        bail!("unknown voice engine");
    }
    if id == OWNER && (engine != POCKET || !owner_ready) {
        bail!("record your own voice before an agent can use it");
    }
    if engine == KOKORO {
        let path = engine_dir(home, KOKORO)?.join(KOKORO_FILE);
        if file_matches(&path, KOKORO_SHA256) {
            return Ok(SpeechPlan::Local {
                engine: KOKORO.into(),
                voice_id: id.into(),
                model: path,
            });
        }
        if path.exists() {
            let _ = fs::remove_file(&path);
        }
        return Ok(SpeechPlan::System);
    }
    let path = engine_dir(home, POCKET)?.join("model.onnx");
    let pin = home.join("voices").join(POCKET).join("model.onnx.sha256");
    let expected = fs::read_to_string(&pin).unwrap_or_default();
    let expected = expected.trim();
    if expected.is_empty() || !file_matches(&path, expected) {
        if path.exists() {
            let _ = fs::remove_file(&path);
        }
        return Ok(SpeechPlan::System);
    }
    Ok(SpeechPlan::Local {
        engine: POCKET.into(),
        voice_id: id.into(),
        model: path,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_wrong_checksum_is_not_kept() {
        let home = tempfile::tempdir().unwrap();
        let err = accept_model(
            home.path(),
            KOKORO,
            "model.onnx",
            b"not the model",
            &"ab".repeat(32),
        )
        .unwrap_err();
        assert!(err.to_string().contains("checksum"));
        assert!(
            fs::read_dir(home.path().join("voices")).is_err()
                || fs::read_dir(home.path().join("voices"))
                    .unwrap()
                    .next()
                    .is_none()
                || !home.path().join("voices/kokoro/model.onnx").exists()
        );
    }

    #[test]
    fn a_matching_file_is_the_plan_and_a_tampered_one_falls_back() {
        let home = tempfile::tempdir().unwrap();
        let bytes = b"kokoro-test-weights";
        let hash = sha256_hex(bytes);
        let path = accept_model(home.path(), KOKORO, KOKORO_FILE, bytes, &hash).unwrap();
        assert_eq!(fs::read(&path).unwrap(), bytes);
        let voice = AgentVoice {
            engine: KOKORO.into(),
            voice_id: "af_heart".into(),
        };
        // The production pin is the published model, so a test file falls back.
        assert_eq!(
            prepare(home.path(), &voice, false).unwrap(),
            SpeechPlan::System
        );
        assert!(!path.exists(), "a file that misses the pin is removed");

        let pocket = AgentVoice {
            engine: POCKET.into(),
            voice_id: "alba".into(),
        };
        let pocket_bytes = b"pocket-test-weights";
        let pocket_hash = sha256_hex(pocket_bytes);
        let pocket_path = accept_model(
            home.path(),
            POCKET,
            "model.onnx",
            pocket_bytes,
            &pocket_hash,
        )
        .unwrap();
        fs::write(pocket_path.with_extension("onnx.sha256"), &pocket_hash).unwrap();
        match prepare(home.path(), &pocket, false).unwrap() {
            SpeechPlan::Local {
                engine, voice_id, ..
            } => assert_eq!((engine.as_str(), voice_id.as_str()), (POCKET, "alba")),
            SpeechPlan::System => panic!("a pinned pocket file should be used"),
        }
        let own = AgentVoice {
            engine: POCKET.into(),
            voice_id: OWNER.into(),
        };
        assert!(prepare(home.path(), &own, false).is_err());
        assert!(matches!(
            prepare(home.path(), &own, true).unwrap(),
            SpeechPlan::Local { .. }
        ));
    }

    #[test]
    fn the_published_kokoro_pin_is_a_full_sha256() {
        assert_eq!(KOKORO_SHA256.len(), 64);
        assert!(KOKORO_SHA256.chars().all(|c| c.is_ascii_hexdigit()));
        assert_eq!(KOKORO_HEART_SHA256.len(), 64);
        assert!(install_kokoro(tempfile::tempdir().unwrap().path(), b"nope").is_err());
        let home = tempfile::tempdir().unwrap();
        assert!(accept_model(
            home.path(),
            KOKORO,
            "af_heart.bin",
            b"not the voice",
            KOKORO_HEART_SHA256
        )
        .is_err());
        assert!(!kokoro_voice_ok(
            &home.path().join("voices/kokoro/af_heart.bin"),
            "af_heart"
        ));
    }
}
