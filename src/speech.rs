//! Local speech. Kokoro is the default file. Pocket is optional.
//! A file is kept only when its SHA-256 matches the pin. Synthesis never takes a URL.
//!
//! Kokoro's files come from two places. The app bundles the model (and the `af_heart` voice) in
//! `Contents/Resources/kokoro/`, which the core is told about through `HERON_KOKORO_DIR`: those
//! files are checked against the pin and never deleted, whatever the check says. Files downloaded
//! into the Heron home keep the older rule: one that misses its pin is deleted.

use crate::voices::{AgentVoice, KOKORO, OWNER, POCKET, SYSTEM};
use anyhow::{bail, Result};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::SystemTime;

/// Kokoro-82M v1.0 ONNX, 8-bit mixed precision, as published by onnx-community.
pub const KOKORO_FILE: &str = "model_q8f16.onnx";
pub const KOKORO_SHA256: &str = "04c658aec1b6008857c2ad10f8c589d4180d0ec427e7e6118ceb487e215c3cd0";
/// Default Kokoro voice bank, `af_heart`, raw little-endian f32, 510 rows by 256.
pub const KOKORO_HEART_SHA256: &str =
    "d583ccff3cdca2f7fae535cb998ac07e9fcb90f09737b9a41fa2734ec44a8f0b";

/// The folder of Kokoro files that ship inside the app. Set by the Mac app for the core it starts.
pub const BUNDLED_ENV: &str = "HERON_KOKORO_DIR";

/// The two Kokoro pins. Production code uses [`PINNED`]; tests pass their own, so a stand-in file
/// can take the checked path without being the 86 MB model.
#[derive(Debug, Clone, Copy)]
pub struct Pins<'a> {
    pub model: &'a str,
    pub heart: &'a str,
}

pub const PINNED: Pins<'static> = Pins {
    model: KOKORO_SHA256,
    heart: KOKORO_HEART_SHA256,
};

/// Where a model came from. A bundled file is never deleted; a downloaded one is when it fails.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ModelSource {
    Bundled,
    Downloaded,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SpeechPlan {
    /// The macOS system voice. Used when a model file is missing or fails its check.
    System,
    /// A checksum-verified file on this computer.
    Local {
        engine: String,
        voice_id: String,
        model: PathBuf,
        source: ModelSource,
    },
}

/// The bundled Kokoro folder, when the app named one. It must be an absolute path.
pub fn bundled_dir() -> Option<PathBuf> {
    let dir = PathBuf::from(std::env::var_os(BUNDLED_ENV)?);
    dir.is_absolute().then_some(dir)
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

/// `path` has exactly the SHA-256 `expected`.
pub fn file_matches_pin(path: &Path, expected: &str) -> bool {
    file_matches(path, expected)
}

/// The published SHA-256 of a Kokoro v1.0 voice bank. The list is the one the app is built from.
pub fn kokoro_voice_pin(voice_id: &str) -> Option<&'static str> {
    static PINS: OnceLock<HashMap<&'static str, &'static str>> = OnceLock::new();
    let pins = PINS.get_or_init(|| {
        let list = include_str!("../packaging/macos/kokoro.sha256");
        list.lines().filter_map(|line| line.split_once("  ")).filter_map(|(sha, file)| Some((file.trim().strip_suffix(".bin")?, sha))).collect()
    });
    pins.get(voice_id).copied()
}

/// A published Kokoro voice must match its pin. Any other needs a sibling `.sha256` file.
pub fn kokoro_voice_ok(path: &Path, voice_id: &str) -> bool {
    kokoro_voice_ok_with(path, voice_id, KOKORO_HEART_SHA256)
}

/// [`kokoro_voice_ok`] with the `af_heart` pin given.
pub fn kokoro_voice_ok_with(path: &Path, voice_id: &str, heart_sha256: &str) -> bool {
    if voice_id == "af_heart" {
        return file_matches(path, heart_sha256);
    }
    if let Some(pin) = kokoro_voice_pin(voice_id) {
        return file_matches(path, pin);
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

/// Checksum the plan, then put local audio in the live session. `espeak_path` is the confirmed
/// absolute path to espeak-ng, or empty. A plan of [`SpeechPlan::System`] makes no sound here.
pub fn speak(
    home: &Path,
    voice: &AgentVoice,
    owner_ready: bool,
    espeak_path: &str,
    text: &str,
    session: &mut crate::voice::LiveVoice,
) -> Result<SpeechPlan> {
    let (plan, _) = prepare(home, voice, owner_ready)?;
    if let SpeechPlan::Local {
        engine,
        voice_id,
        model,
        ..
    } = &plan
    {
        let dir = model.parent().unwrap_or(home);
        if engine == KOKORO {
            let downloaded = engine_dir(home, KOKORO)?;
            crate::kokoro::speak_kokoro(dir, &downloaded, voice_id, espeak_path, text, session)?;
        } else if engine == POCKET {
            crate::pocket::speak(dir, voice_id, text, session)?;
        }
    }
    Ok(plan)
}

/// A speaker that has checked its files and renders one sentence at a time, for streaming.
pub struct Speaker {
    kind: SpeakerKind,
}

enum SpeakerKind {
    Kokoro(crate::kokoro::Ready),
    Pocket { dir: PathBuf, voice_id: String },
}

/// Pocket renders at 24 kHz, the same as Kokoro, so one stream format serves both.
const POCKET_SENTENCE_CAP: usize = 400;

impl Speaker {
    /// Open the speaker for a [`SpeechPlan::Local`]. `None` for the system voice, which has no
    /// audio to stream.
    pub fn open(home: &Path, plan: &SpeechPlan, espeak_path: &str) -> Result<Option<Speaker>> {
        let SpeechPlan::Local {
            engine,
            voice_id,
            model,
            ..
        } = plan
        else {
            return Ok(None);
        };
        let dir = model.parent().unwrap_or(home);
        let kind = if engine == KOKORO {
            let downloaded = engine_dir(home, KOKORO)?;
            SpeakerKind::Kokoro(crate::kokoro::ready(dir, &downloaded, voice_id, espeak_path)?)
        } else if engine == POCKET {
            SpeakerKind::Pocket {
                dir: dir.to_path_buf(),
                voice_id: voice_id.clone(),
            }
        } else {
            bail!("unknown voice engine");
        };
        Ok(Some(Speaker { kind }))
    }

    /// `text` as sentences that fit the engine.
    pub fn sentences(&self, text: &str) -> Vec<crate::kokoro::Sentence> {
        match &self.kind {
            SpeakerKind::Kokoro(ready) => ready.sentences(text),
            SpeakerKind::Pocket { .. } => {
                crate::kokoro::split_sentences(text, POCKET_SENTENCE_CAP, &|s| s.to_string())
            }
        }
    }

    /// 24 kHz mono samples for one sentence.
    pub fn render(&self, sentence: &crate::kokoro::Sentence) -> Result<Vec<f32>> {
        match &self.kind {
            SpeakerKind::Kokoro(ready) => ready.render(sentence),
            SpeakerKind::Pocket { dir, voice_id } => {
                let mut scratch = crate::voice::LiveVoice::new();
                crate::pocket::speak(dir, voice_id, &sentence.text, &mut scratch)?;
                Ok(scratch.playback().to_vec())
            }
        }
    }
}

/// Whether `path` has the SHA-256 `expected_sha256`. A file that passed is not read again while its
/// stamp ([`FileStamp`]) stays the same: the Kokoro model is 86 MB, and every spoken sentence and
/// every voice-list request asks. A failure is never remembered.
fn file_matches(path: &Path, expected_sha256: &str) -> bool {
    type Passed = HashMap<(PathBuf, String), FileStamp>;
    static PASSED: OnceLock<Mutex<Passed>> = OnceLock::new();
    let Ok(meta) = fs::metadata(path) else {
        return false;
    };
    let stamp = FileStamp::of(&meta);
    let key = (path.to_path_buf(), expected_sha256.to_string());
    let passed = PASSED.get_or_init(|| Mutex::new(HashMap::new()));
    if let Some(stamp) = &stamp {
        let seen = passed.lock().unwrap_or_else(|p| p.into_inner());
        if seen.get(&key) == Some(stamp) {
            return true;
        }
    }
    let ok = fs::File::open(path)
        .and_then(|mut file| {
            let mut hasher = Sha256::new();
            std::io::copy(&mut file, &mut hasher)?;
            Ok(hasher.finalize())
        })
        .map(|digest| {
            digest.iter().map(|b| format!("{b:02x}")).collect::<String>() == expected_sha256
        })
        .unwrap_or(false);
    let mut seen = passed.lock().unwrap_or_else(|p| p.into_inner());
    match (ok, stamp) {
        (true, Some(stamp)) => {
            seen.insert(key, stamp);
        }
        _ => {
            seen.remove(&key);
        }
    }
    ok
}

/// What a checked file looked like. The modification time alone can be set back by anyone who can
/// write the file, so a file swapped in under the same name (another inode) or rewritten in place
/// (a new change time, which no one can set back) is hashed again.
#[derive(Debug, Clone, PartialEq, Eq)]
struct FileStamp {
    len: u64,
    modified: SystemTime,
    #[cfg(unix)]
    inode: (u64, u64),
    #[cfg(unix)]
    changed: (i64, i64),
}

impl FileStamp {
    fn of(meta: &fs::Metadata) -> Option<FileStamp> {
        #[cfg(unix)]
        use std::os::unix::fs::MetadataExt;
        Some(FileStamp {
            len: meta.len(),
            modified: meta.modified().ok()?,
            #[cfg(unix)]
            inode: (meta.dev(), meta.ino()),
            #[cfg(unix)]
            changed: (meta.ctime(), meta.ctime_nsec()),
        })
    }
}

const NOT_BUILT_IN: &str = "isn't built into this copy of Heron";

/// What Talk should use, and why not what was asked for. No network address is accepted. A failed
/// check falls back to the system voice, and the second value says why, in words for the owner;
/// it is `None` when nothing fell back.
pub fn prepare(
    home: &Path,
    voice: &AgentVoice,
    owner_ready: bool,
) -> Result<(SpeechPlan, Option<String>)> {
    prepare_in(
        home,
        bundled_dir().as_deref(),
        PINNED,
        crate::voices::engine_linked,
        voice,
        owner_ready,
    )
}

/// [`prepare`] with the bundled folder, the pins and the build's engines given.
pub fn prepare_in(
    home: &Path,
    bundled: Option<&Path>,
    pins: Pins,
    linked: fn(&str) -> bool,
    voice: &AgentVoice,
    owner_ready: bool,
) -> Result<(SpeechPlan, Option<String>)> {
    let engine = voice.engine.trim();
    let id = voice.voice_id.trim();
    if engine == SYSTEM || engine.is_empty() {
        return Ok((SpeechPlan::System, None));
    }
    if engine != KOKORO && engine != POCKET {
        bail!("unknown voice engine");
    }
    if id == OWNER && (engine != POCKET || !owner_ready) {
        bail!("record your own voice before an agent can use it");
    }
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
        bail!("unknown voice");
    }
    let fall_back = |reason: String| Ok((SpeechPlan::System, Some(reason)));
    if !linked(engine) {
        let name = if engine == KOKORO { "Kokoro" } else { "Pocket" };
        return fall_back(format!("{name} {NOT_BUILT_IN}."));
    }
    if engine == KOKORO {
        let id = crate::voices::current_kokoro_id(id);
        let (model, source) = match kokoro_model(home, bundled, pins) {
            Ok(found) => found,
            Err(reason) => return fall_back(reason),
        };
        let downloaded = engine_dir(home, KOKORO)?;
        let mut dirs = vec![model.parent().unwrap_or(home).to_path_buf()];
        if !dirs.contains(&downloaded) {
            dirs.push(downloaded.clone());
        }
        let mut reason = format!("The Kokoro voice {id} isn't installed.");
        for dir in dirs {
            let bank = dir.join(format!("{id}.bin"));
            if !bank.exists() {
                continue;
            }
            if kokoro_voice_ok_with(&bank, id, pins.heart) {
                let plan = SpeechPlan::Local {
                    engine: KOKORO.into(),
                    voice_id: id.into(),
                    model,
                    source,
                };
                return Ok((plan, None));
            }
            if dir == downloaded {
                let _ = fs::remove_file(&bank);
                reason = format!("The Kokoro voice {id} failed its checksum and was removed.");
            } else {
                reason = format!("The Kokoro voice {id} that came with Heron failed its checksum, so it is off.");
            }
        }
        return fall_back(reason);
    }
    let dir = match pocket_dir(home) {
        Ok(dir) => dir,
        Err(reason) => return fall_back(reason),
    };
    let clip = dir.join(format!("{id}.wav"));
    if !clip.exists() {
        return fall_back(format!("The Pocket voice {id} isn't downloaded."));
    }
    if !pocket_voice_ok(&clip, id) {
        let _ = fs::remove_file(&clip);
        return fall_back(format!("The Pocket voice {id} failed its checksum and was removed."));
    }
    Ok((
        SpeechPlan::Local {
            engine: POCKET.into(),
            voice_id: id.into(),
            model: dir.join("lm_main.int8.onnx"),
            source: ModelSource::Downloaded,
        },
        None,
    ))
}

/// The checked Kokoro model: the bundled one first, then one downloaded into the Heron home. The
/// error is why there is none. A bundled file that misses its pin is left alone and reported; a
/// downloaded one is deleted.
fn kokoro_model(
    home: &Path,
    bundled: Option<&Path>,
    pins: Pins,
) -> std::result::Result<(PathBuf, ModelSource), String> {
    let mut why: Option<String> = None;
    if let Some(dir) = bundled {
        let path = dir.join(KOKORO_FILE);
        if file_matches(&path, pins.model) {
            return Ok((path, ModelSource::Bundled));
        }
        if path.exists() {
            why = Some(
                "The Kokoro model that came with Heron failed its checksum, so Kokoro is off."
                    .into(),
            );
        }
    }
    let path = engine_dir(home, KOKORO)
        .map_err(|e| e.to_string())?
        .join(KOKORO_FILE);
    if file_matches(&path, pins.model) {
        return Ok((path, ModelSource::Downloaded));
    }
    if path.exists() {
        let _ = fs::remove_file(&path);
        why.get_or_insert_with(|| {
            "The downloaded Kokoro model failed its checksum and was removed.".into()
        });
    }
    Err(why.unwrap_or_else(|| "Kokoro isn't installed on this Mac.".into()))
}

/// The Pocket folder once every pinned file is there. The error is why not. A file that fails its
/// pin is deleted, as downloaded files are.
fn pocket_dir(home: &Path) -> std::result::Result<PathBuf, String> {
    let dir = engine_dir(home, POCKET).map_err(|e| e.to_string())?;
    for (name, sha) in POCKET_FILES {
        let path = dir.join(name);
        if !file_matches(&path, sha) {
            if path.exists() {
                let _ = fs::remove_file(&path);
                return Err("A downloaded Pocket file failed its checksum and was removed.".into());
            }
            return Err("Pocket isn't downloaded.".into());
        }
    }
    Ok(dir)
}

/// Whether an engine can speak on this Mac, and if not, why.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EngineStatus {
    pub id: &'static str,
    pub available: bool,
    pub reason: Option<String>,
}

/// The status of every engine, for `GET /api/voices`.
pub fn engine_statuses(home: &Path) -> Vec<EngineStatus> {
    engine_statuses_in(home, bundled_dir().as_deref(), PINNED, crate::voices::engine_linked)
}

/// Whether each of `voices` can speak right now with files that passed their check. Files that
/// passed before are not read again.
pub fn installed(home: &Path, voices: &[AgentVoice], owner_ready: bool) -> Vec<bool> {
    installed_in(home, bundled_dir().as_deref(), PINNED, crate::voices::engine_linked, voices, owner_ready)
}

pub fn installed_in(
    home: &Path,
    bundled: Option<&Path>,
    pins: Pins,
    linked: fn(&str) -> bool,
    voices: &[AgentVoice],
    owner_ready: bool,
) -> Vec<bool> {
    // The engines first: a model that fails its check is read every time, so it is asked once and
    // not once for each of its voices.
    let engines = engine_statuses_in(home, bundled, pins, linked);
    let speaks = |voice: &AgentVoice| {
        engines.iter().any(|e| e.id == voice.engine && e.available)
            && (voice.engine == SYSTEM
                || matches!(prepare_in(home, bundled, pins, linked, voice, owner_ready), Ok((SpeechPlan::Local { .. }, _))))
    };
    voices.iter().map(speaks).collect()
}

pub fn engine_statuses_in(
    home: &Path,
    bundled: Option<&Path>,
    pins: Pins,
    linked: fn(&str) -> bool,
) -> Vec<EngineStatus> {
    let status = |id: &'static str, label: &str, check: &dyn Fn() -> std::result::Result<(), String>| {
        let result = if linked(id) {
            check()
        } else {
            Err(format!("{label} {NOT_BUILT_IN}."))
        };
        EngineStatus {
            id,
            available: result.is_ok(),
            reason: result.err(),
        }
    };
    vec![
        EngineStatus {
            id: SYSTEM,
            available: true,
            reason: None,
        },
        status(KOKORO, "Kokoro", &|| {
            kokoro_model(home, bundled, pins).map(|_| ())
        }),
        status(POCKET, "Pocket", &|| pocket_dir(home).map(|_| ())),
    ]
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

    /// A model, an `af_heart` bank and the pins that match them, standing in for the real files.
    struct Stand {
        model: &'static [u8],
        heart: &'static [u8],
        model_sha: String,
        heart_sha: String,
    }

    impl Stand {
        fn new() -> Stand {
            let (model, heart): (&'static [u8], &'static [u8]) =
                (b"kokoro-test-weights", b"heart-test-bank");
            Stand {
                model,
                heart,
                model_sha: sha256_hex(model),
                heart_sha: sha256_hex(heart),
            }
        }

        fn pins(&self) -> Pins<'_> {
            Pins {
                model: &self.model_sha,
                heart: &self.heart_sha,
            }
        }

        /// Both files in `dir`.
        fn put(&self, dir: &Path) {
            fs::create_dir_all(dir).unwrap();
            fs::write(dir.join(KOKORO_FILE), self.model).unwrap();
            fs::write(dir.join("af_heart.bin"), self.heart).unwrap();
        }
    }

    fn linked(_: &str) -> bool {
        true
    }

    fn heart() -> AgentVoice {
        AgentVoice {
            engine: KOKORO.into(),
            voice_id: "af_heart".into(),
        }
    }

    #[test]
    fn a_matching_file_is_the_plan_and_a_tampered_one_falls_back() {
        let home = tempfile::tempdir().unwrap();
        let stand = Stand::new();
        let downloaded = home.path().join("voices").join(KOKORO);
        stand.put(&downloaded);
        let (plan, reason) =
            prepare_in(home.path(), None, stand.pins(), linked, &heart(), false).unwrap();
        assert_eq!(reason, None);
        assert_eq!(
            plan,
            SpeechPlan::Local {
                engine: KOKORO.into(),
                voice_id: "af_heart".into(),
                model: downloaded.join(KOKORO_FILE),
                source: ModelSource::Downloaded,
            }
        );
        // Tampered with, a downloaded file misses its pin and is removed.
        fs::write(downloaded.join(KOKORO_FILE), b"tampered, and longer").unwrap();
        let (plan, reason) =
            prepare_in(home.path(), None, stand.pins(), linked, &heart(), false).unwrap();
        assert_eq!(plan, SpeechPlan::System);
        assert!(reason.unwrap().contains("removed"));
        assert!(!downloaded.join(KOKORO_FILE).exists());
        // The published pin is the real model, so a stand-in file falls back in production.
        stand.put(&downloaded);
        assert_ne!(stand.model_sha, KOKORO_SHA256);
        assert_eq!(
            prepare_in(home.path(), None, PINNED, linked, &heart(), false).unwrap().0,
            SpeechPlan::System
        );
        assert!(!downloaded.join(KOKORO_FILE).exists());

        let pocket = AgentVoice {
            engine: POCKET.into(),
            voice_id: "bria".into(),
        };
        let pocket_dir = home.path().join("voices").join(POCKET);
        fs::create_dir_all(&pocket_dir).unwrap();
        let bad = pocket_dir.join("lm_flow.int8.onnx");
        fs::write(&bad, b"not the pocket model").unwrap();
        assert_eq!(
            prepare_in(home.path(), None, PINNED, linked, &pocket, false).unwrap().0,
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
        assert!(prepare_in(home.path(), None, PINNED, linked, &own, false).is_err());
        assert_eq!(
            prepare_in(home.path(), None, PINNED, linked, &own, true).unwrap().0,
            SpeechPlan::System
        );
        // A voice id is a file name and nothing else.
        let sneaky = AgentVoice {
            engine: KOKORO.into(),
            voice_id: "../../x".into(),
        };
        assert!(prepare_in(home.path(), None, PINNED, linked, &sneaky, false).is_err());
    }

    #[test]
    fn bundled_model_is_never_deleted() {
        let home = tempfile::tempdir().unwrap();
        let bundle = tempfile::tempdir().unwrap();
        let stand = Stand::new();
        stand.put(bundle.path());
        let (plan, reason) =
            prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &heart(), false)
                .unwrap();
        assert_eq!(reason, None);
        assert_eq!(
            plan,
            SpeechPlan::Local {
                engine: KOKORO.into(),
                voice_id: "af_heart".into(),
                model: bundle.path().join(KOKORO_FILE),
                source: ModelSource::Bundled,
            }
        );
        // The bundled model is damaged: Kokoro is off, and the file is left exactly as it was.
        let damaged: &[u8] = b"a bundled model that misses its pin";
        fs::write(bundle.path().join(KOKORO_FILE), damaged).unwrap();
        let (plan, reason) =
            prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &heart(), false)
                .unwrap();
        assert_eq!(plan, SpeechPlan::System);
        assert!(reason.unwrap().contains("came with Heron"));
        assert_eq!(fs::read(bundle.path().join(KOKORO_FILE)).unwrap(), damaged);
        // So is the bundled voice bank, even with the model sound.
        stand.put(bundle.path());
        fs::write(bundle.path().join("af_heart.bin"), b"damaged bank").unwrap();
        let (plan, reason) =
            prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &heart(), false)
                .unwrap();
        assert_eq!(plan, SpeechPlan::System);
        assert!(reason.unwrap().contains("came with Heron"));
        assert_eq!(fs::read(bundle.path().join("af_heart.bin")).unwrap(), b"damaged bank");
        // A downloaded copy that misses its pin is still deleted; the bundled one beside it is not.
        let downloaded = home.path().join("voices").join(KOKORO);
        fs::create_dir_all(&downloaded).unwrap();
        fs::write(bundle.path().join(KOKORO_FILE), damaged).unwrap();
        fs::write(downloaded.join(KOKORO_FILE), b"downloaded and damaged").unwrap();
        let (plan, reason) =
            prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &heart(), false)
                .unwrap();
        assert_eq!(plan, SpeechPlan::System);
        assert!(reason.unwrap().contains("came with Heron"), "the bundled problem is named first");
        assert!(!downloaded.join(KOKORO_FILE).exists(), "downloaded files keep the old rule");
        assert_eq!(fs::read(bundle.path().join(KOKORO_FILE)).unwrap(), damaged);
        // A good download covers for a damaged bundle, and the bundle still stays.
        stand.put(&downloaded);
        let (plan, reason) =
            prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &heart(), false)
                .unwrap();
        assert_eq!(reason, None);
        assert!(matches!(
            plan,
            SpeechPlan::Local { source: ModelSource::Downloaded, .. }
        ));
        assert_eq!(fs::read(bundle.path().join(KOKORO_FILE)).unwrap(), damaged);
    }

    #[test]
    fn fallback_reports_reason() {
        let home = tempfile::tempdir().unwrap();
        let bundle = tempfile::tempdir().unwrap();
        let stand = Stand::new();
        let reason_for = |bundled: Option<&Path>, linked: fn(&str) -> bool, voice: &AgentVoice| {
            let (plan, reason) =
                prepare_in(home.path(), bundled, stand.pins(), linked, voice, false).unwrap();
            assert_eq!(plan, SpeechPlan::System, "{voice:?}");
            reason.unwrap_or_else(|| panic!("a fallback with no reason for {voice:?}"))
        };
        let not_built = |_: &str| false;
        // Not linked: says so, and touches no file.
        assert!(reason_for(None, not_built, &heart()).contains("isn't built into"));
        assert!(reason_for(None, not_built, &AgentVoice { engine: POCKET.into(), voice_id: "bria".into() })
            .starts_with("Pocket"));
        // Nothing installed.
        assert_eq!(reason_for(None, linked, &heart()), "Kokoro isn't installed on this Mac.");
        assert!(reason_for(Some(bundle.path()), linked, &heart()).contains("isn't installed"));
        // A model with no such voice.
        stand.put(bundle.path());
        let other = AgentVoice { engine: KOKORO.into(), voice_id: "bm_george".into() };
        assert!(reason_for(Some(bundle.path()), linked, &other).contains("bm_george"));
        // Nothing falls back when everything is in place, and the system voice never needs a reason.
        let (_, reason) =
            prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &heart(), false).unwrap();
        assert_eq!(reason, None);
        let system = AgentVoice { engine: SYSTEM.into(), voice_id: SYSTEM.into() };
        assert_eq!(prepare_in(home.path(), None, PINNED, linked, &system, false).unwrap(), (SpeechPlan::System, None));
        // Pocket with no files.
        assert_eq!(
            reason_for(None, linked, &AgentVoice { engine: POCKET.into(), voice_id: "bria".into() }),
            "Pocket isn't downloaded."
        );
        // The engine list carries the same reasons.
        let statuses = engine_statuses_in(home.path(), Some(bundle.path()), stand.pins(), linked);
        let by = |id: &str| statuses.iter().find(|s| s.id == id).unwrap().clone();
        assert_eq!((by(SYSTEM).available, by(SYSTEM).reason), (true, None));
        assert_eq!((by(KOKORO).available, by(KOKORO).reason), (true, None));
        assert_eq!(by(POCKET).reason.as_deref(), Some("Pocket isn't downloaded."));
        assert!(!by(POCKET).available);
        let none = engine_statuses_in(home.path(), None, stand.pins(), not_built);
        assert!(none.iter().filter(|s| s.id != SYSTEM).all(|s| !s.available && s.reason.as_deref().is_some_and(|r| r.contains("isn't built into"))));
        // This build says what it really has.
        let real = engine_statuses(home.path());
        let kokoro = real.iter().find(|s| s.id == KOKORO).unwrap();
        assert_eq!(kokoro.reason.is_none(), kokoro.available);
        if !cfg!(feature = "kokoro") {
            assert!(!kokoro.available);
            assert!(kokoro.reason.as_deref().unwrap().contains("isn't built into"));
        }
    }

    #[test]
    fn a_file_that_passed_is_checked_again_when_it_changes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.bin");
        fs::write(&path, b"first").unwrap();
        let first = sha256_hex(b"first");
        assert!(file_matches(&path, &first));
        assert!(file_matches(&path, &first), "the second look is served from memory");
        fs::write(&path, b"second, and longer").unwrap();
        assert!(!file_matches(&path, &first), "a changed file is read again");
        fs::remove_file(&path).unwrap();
        assert!(!file_matches(&path, &first));
    }

    #[test]
    fn a_voice_bank_may_be_downloaded_beside_a_bundled_model() {
        // The app bundles the model and `af_heart`; a voice of the owner's own sits in the
        // Heron home, with its own `.sha256` beside it.
        let home = tempfile::tempdir().unwrap();
        let bundle = tempfile::tempdir().unwrap();
        let stand = Stand::new();
        stand.put(bundle.path());
        let downloaded = home.path().join("voices").join(KOKORO);
        fs::create_dir_all(&downloaded).unwrap();
        fs::write(downloaded.join("my_voice.bin"), b"mine bank").unwrap();
        fs::write(downloaded.join("my_voice.sha256"), sha256_hex(b"mine bank")).unwrap();
        let mine = AgentVoice { engine: KOKORO.into(), voice_id: "my_voice".into() };
        let (plan, reason) = prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &mine, false).unwrap();
        assert_eq!(reason, None);
        assert_eq!(
            plan,
            SpeechPlan::Local { engine: KOKORO.into(), voice_id: "my_voice".into(), model: bundle.path().join(KOKORO_FILE), source: ModelSource::Bundled }
        );
        // A downloaded bank that misses its check is removed and named.
        fs::write(downloaded.join("my_voice.bin"), b"tampered").unwrap();
        let (plan, reason) = prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &mine, false).unwrap();
        assert_eq!(plan, SpeechPlan::System);
        assert!(reason.unwrap().contains("failed its checksum and was removed"));
        assert!(!downloaded.join("my_voice.bin").exists());
    }

    #[test]
    fn every_catalogued_kokoro_voice_is_pinned_and_only_its_own_file_passes() {
        assert_eq!(kokoro_voice_pin("af_heart"), Some(KOKORO_HEART_SHA256));
        let list = include_str!("../packaging/macos/kokoro.sha256");
        assert!(list.contains(&format!("{KOKORO_SHA256}  {KOKORO_FILE}\n")));
        let mut seen = std::collections::HashSet::new();
        for id in crate::voices::kokoro_voices() {
            let pin = kokoro_voice_pin(id).unwrap_or_else(|| panic!("{id} has no pin"));
            assert!(pin.len() == 64 && pin.bytes().all(|b| b.is_ascii_hexdigit()), "{id}: {pin}");
            assert!(seen.insert(pin), "{id} has another voice's pin");
        }
        // Nothing is shipped that no one can choose.
        assert_eq!(list.lines().count(), crate::voices::kokoro_voices().len() + 1);
        // A checksum written beside a published voice does not vouch for it.
        let dir = tempfile::tempdir().unwrap();
        let bank = dir.path().join("bm_george.bin");
        fs::write(&bank, b"not george").unwrap();
        fs::write(dir.path().join("bm_george.sha256"), sha256_hex(b"not george")).unwrap();
        assert!(!kokoro_voice_ok(&bank, "bm_george"));
    }

    #[test]
    fn a_voice_is_installed_when_its_model_and_its_file_both_pass() {
        let home = tempfile::tempdir().unwrap();
        let bundle = tempfile::tempdir().unwrap();
        let stand = Stand::new();
        stand.put(bundle.path());
        fs::write(bundle.path().join("bm_george.bin"), b"damaged").unwrap();
        let voice = |engine: &str, id: &str| AgentVoice { engine: engine.into(), voice_id: id.into() };
        let voices = [voice(SYSTEM, SYSTEM), heart(), voice(KOKORO, "bm_george"), voice(KOKORO, "bf_emma"), voice(POCKET, "bria")];
        let look = |linked: fn(&str) -> bool| installed_in(home.path(), Some(bundle.path()), stand.pins(), linked, &voices, false);
        assert_eq!(look(linked), [true, true, false, false, false]);
        assert_eq!(look(|engine| engine == SYSTEM), [true, false, false, false, false], "an engine that is not built in");
        // Without a sound model no Kokoro voice speaks, whatever its own file.
        fs::write(bundle.path().join(KOKORO_FILE), b"damaged").unwrap();
        assert_eq!(look(linked), [true, false, false, false, false]);
        // The old default's name answers with the voice that took its place.
        stand.put(bundle.path());
        let (plan, _) = prepare_in(home.path(), Some(bundle.path()), stand.pins(), linked, &voice(KOKORO, "af"), false).unwrap();
        assert!(matches!(plan, SpeechPlan::Local { voice_id, .. } if voice_id == "af_heart"));
    }

    #[test]
    fn the_bundled_folder_is_the_app_named_absolute_one() {
        let _guard = ENV.lock().unwrap_or_else(|p| p.into_inner());
        let before = std::env::var_os(BUNDLED_ENV);
        std::env::remove_var(BUNDLED_ENV);
        assert_eq!(bundled_dir(), None, "the app named none");
        std::env::set_var(BUNDLED_ENV, "kokoro");
        assert_eq!(bundled_dir(), None, "a relative path is not taken");
        let absolute = std::env::temp_dir().join("heron-bundled-kokoro");
        std::env::set_var(BUNDLED_ENV, &absolute);
        assert_eq!(bundled_dir(), Some(absolute));
        match before {
            Some(value) => std::env::set_var(BUNDLED_ENV, value),
            None => std::env::remove_var(BUNDLED_ENV),
        }
    }

    /// Tests that change the process environment take turns.
    static ENV: Mutex<()> = Mutex::new(());

    #[test]
    fn a_pin_check_says_whether_the_file_matches() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("bank.bin");
        fs::write(&path, b"some bank").unwrap();
        assert!(file_matches_pin(&path, &sha256_hex(b"some bank")));
        assert!(!file_matches_pin(&path, &sha256_hex(b"another bank")));
        assert!(!file_matches_pin(&dir.path().join("missing.bin"), &sha256_hex(b"some bank")));
        assert!(!file_is_kokoro(&path));
    }

    #[cfg(unix)]
    #[test]
    fn a_passed_file_is_hashed_again_once_it_was_swapped_or_rewritten() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model.bin");
        fs::write(&path, b"aaaa").unwrap();
        let pin = sha256_hex(b"aaaa");
        assert!(file_matches(&path, &pin));
        assert!(file_matches(&path, &pin), "an unchanged file still passes");
        let stamp = fs::metadata(&path).unwrap().modified().unwrap();
        // Some file systems keep the change time to a clock tick: let one pass.
        std::thread::sleep(std::time::Duration::from_millis(50));
        // Rewritten in place, same size, its modification time set back.
        fs::write(&path, b"bbbb").unwrap();
        fs::File::options().write(true).open(&path).unwrap().set_modified(stamp).unwrap();
        assert!(!file_matches(&path, &pin), "rewritten in place: hashed again");
        // Put right, then swapped for another file of the same size and time under the same name.
        fs::write(&path, b"aaaa").unwrap();
        assert!(file_matches(&path, &pin));
        let stamp = fs::metadata(&path).unwrap().modified().unwrap();
        let swap = dir.path().join("swap.bin");
        fs::write(&swap, b"cccc").unwrap();
        fs::File::options().write(true).open(&swap).unwrap().set_modified(stamp).unwrap();
        fs::rename(&swap, &path).unwrap();
        assert_eq!(fs::metadata(&path).unwrap().len(), 4);
        assert_eq!(fs::metadata(&path).unwrap().modified().unwrap(), stamp);
        assert!(!file_matches(&path, &pin), "swapped in under the same name: hashed again");
        // A failure is never remembered: a file that fails is read again once it is right.
        let other = dir.path().join("other.bin");
        fs::write(&other, b"cccc").unwrap();
        assert!(!file_matches(&other, &pin));
        fs::write(&other, b"aaaa").unwrap();
        assert!(file_matches(&other, &pin));
    }

    #[test]
    fn a_speaker_opens_only_for_a_local_plan_of_a_known_engine() {
        let home = tempfile::tempdir().unwrap();
        let local = |engine: &str| SpeechPlan::Local {
            engine: engine.into(),
            voice_id: "alba".into(),
            model: home.path().join("voices").join(engine).join("lm_main.int8.onnx"),
            source: ModelSource::Downloaded,
        };
        // The system voice has no audio to stream.
        assert!(Speaker::open(home.path(), &SpeechPlan::System, "").unwrap().is_none());
        // Pocket opens (its files are checked when it renders).
        let pocket = Speaker::open(home.path(), &local(POCKET), "").unwrap().expect("a pocket speaker");
        // Kokoro checks its model and bank first, and there are none here.
        assert!(Speaker::open(home.path(), &local(KOKORO), "").is_err());
        assert_eq!(Speaker::open(home.path(), &local("mystery"), "").err().map(|e| e.to_string()).as_deref(), Some("unknown voice engine"));
        // A pocket speaker cuts text into sentences and fails to render without its files.
        let sentences = pocket.sentences("One thing. Another thing!");
        assert_eq!(sentences.iter().map(|s| s.text.as_str()).collect::<Vec<_>>(), ["One thing.", "Another thing!"]);
        assert!(pocket.render(&sentences[0]).is_err(), "no Pocket files here");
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
