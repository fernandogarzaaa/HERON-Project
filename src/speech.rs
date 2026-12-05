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

/// sherpa-onnx Pocket TTS, int8, English, release 2026-01-26.
pub const POCKET_FILES: &[(&str, &str)] = &[
    (
        "lm_flow.int8.onnx",
        "8d627d235c44a597da908e1085ebe241cbbe358964c502c5a5063d18851a5529",
    ),
    (
        "lm_main.int8.onnx",
        "bfc0c7e7e3d72864fa3bb2ee499f62f21ddc1474b885f5f3ca570f8be73e787e",
    ),
    (
        "encoder.onnx",
        "e8f2f6d301ffb96e398b138a7dc6d3038622d236044636b73d920bab85890260",
    ),
    (
        "decoder.int8.onnx",
        "12b0857402d31aead94df19d6783b4350d1f740e811f3a3202c70ad89ae11eea",
    ),
    (
        "text_conditioner.onnx",
        "0b84e837d7bfaf2c896627b03e3f080320309f37f4fc7df7698c644f7ba5e6b1",
    ),
    (
        "vocab.json",
        "6fb646346cf931016f70c4921aab0900ce7a304b893cb02135c74e294abfea01",
    ),
    (
        "token_scores.json",
        "5be2f278caf9b9800741f0fd82bff677f4943ec764c356f907213434b622d958",
    ),
];
pub const POCKET_BRIA_SHA256: &str =
    "4ff24b228cd0e44e9174689ce5c4aa8c00a570554aed39044cb76d9640e6896d";
pub const POCKET_LOONA_SHA256: &str =
    "166323125381b84025786ae3eb2b313ec2451cf846fcabb5fac45ef268f05736";

pub fn pocket_files_ok(dir: &Path) -> bool {
    POCKET_FILES
        .iter()
        .all(|(name, sha)| file_matches(&dir.join(name), sha))
}

/// Published reference clips are pinned. Any other Pocket voice needs a sibling `.sha256`.
pub fn pocket_voice_ok(path: &Path, voice_id: &str) -> bool {
    let pinned = match voice_id {
        "bria" => Some(POCKET_BRIA_SHA256),
        "loona" => Some(POCKET_LOONA_SHA256),
        _ => None,
    };
    if let Some(sha) = pinned {
        return file_matches(path, sha);
    }
    let expected = fs::read_to_string(path.with_extension("sha256")).unwrap_or_default();
    let expected = expected.trim();
    !expected.is_empty() && file_matches(path, expected)
}

/// Checksum the plan, then put local audio in the live session.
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
        let dir = model.parent().unwrap_or(home);
        if engine == KOKORO {
            crate::kokoro::speak_kokoro(dir, voice_id, text, session)?;
        } else if engine == POCKET {
            crate::pocket::speak(dir, voice_id, text, session)?;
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
    let dir = engine_dir(home, POCKET)?;
    for (name, sha) in POCKET_FILES {
        let path = dir.join(name);
        if !file_matches(&path, sha) {
            if path.exists() {
                let _ = fs::remove_file(&path);
            }
            return Ok(SpeechPlan::System);
        }
    }
    let clip = dir.join(format!("{id}.wav"));
    if !pocket_voice_ok(&clip, id) {
        if clip.exists() {
            let _ = fs::remove_file(&clip);
        }
        return Ok(SpeechPlan::System);
    }
    Ok(SpeechPlan::Local {
        engine: POCKET.into(),
        voice_id: id.into(),
        model: dir.join("lm_main.int8.onnx"),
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
            voice_id: "bria".into(),
        };
        let pocket_dir = home.path().join("voices").join(POCKET);
        fs::create_dir_all(&pocket_dir).unwrap();
        let bad = pocket_dir.join("lm_flow.int8.onnx");
        fs::write(&bad, b"not the pocket model").unwrap();
        assert_eq!(
            prepare(home.path(), &pocket, false).unwrap(),
            SpeechPlan::System
        );
        assert!(
            !bad.exists(),
            "a pocket file that misses the pin is removed"
        );
        let own = AgentVoice {
            engine: POCKET.into(),
            voice_id: OWNER.into(),
        };
        assert!(prepare(home.path(), &own, false).is_err());
        assert_eq!(
            prepare(home.path(), &own, true).unwrap(),
            SpeechPlan::System
        );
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
