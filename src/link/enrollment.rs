//! The owner's enrolled face and voice (U9). The Mac app computes the embeddings on the Mac with the
//! pinned models ([`FACE_MODEL`], [`VOICE_MODEL`]) and posts their averages once; the core keeps
//! them sealed with the field key in kv [`KV_KEY`], never in a log, and hands back an
//! `enrollment_version` that every later utterance and presence report must carry.
//!
//! The version is a SHA-256 over the templates, the model ids and hashes, and the thresholds. When
//! Heron ships a different model id or threshold, the version the core recomputes no longer matches
//! the one the app holds, so every verdict is `Outside(enrollment_stale)` until the owner
//! re-enrolls ([`load`] reports `stale`).
//!
//! Scores never cross from here: the core only stores the templates and compares the app's scores
//! with the thresholds below. Frames and audio never reach the core at all.

use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use super::verdict::Enrollment;
use crate::store::Store;

/// Where the sealed templates live.
pub const KV_KEY: &str = "link:enrollment";

/// SFace 2021dec, fp32 (docs/spikes/agent-link-identity.md, "Chosen models").
pub const FACE_MODEL: &str = "sface-2021dec";
/// SHA-256 of the pinned SFace ONNX file the Core ML model is converted from.
pub const FACE_ONNX_SHA256: &str = "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79";
/// SFace's embedding length.
pub const FACE_DIM: usize = 128;

/// WeSpeaker ResNet34, VoxCeleb, without large-margin fine-tuning.
pub const VOICE_MODEL: &str = "wespeaker-voxceleb-resnet34";
/// SHA-256 of the pinned WeSpeaker ONNX file.
pub const VOICE_ONNX_SHA256: &str = "9fea6516d7ad6bf0a76c7689f5a49b65d330fad6dde96c91bb4435ffbfe056a1";
/// WeSpeaker ResNet34's embedding length (`embed_dim: 256`).
pub const VOICE_DIM: usize = 256;

/// Starting thresholds from the U0 spike ("Thresholds"). These are estimates until the owner's Mac
/// measurement (U10) replaces them; changing either makes every stored enrollment stale.
pub const FACE_THRESHOLD: f32 = 0.45;
pub const VOICE_THRESHOLD: f32 = 0.55;

/// The models the app scored with, as it reports them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Models {
    pub face: String,
    pub voice: String,
    /// SHA-256 of the compiled Core ML model folders the app loaded (`identity.sha256`).
    pub face_sha256: String,
    pub voice_sha256: String,
    /// SHA-256 of the fixed voice centering mean, when the app uses one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub voice_mean_sha256: Option<String>,
}

/// What `POST /api/link/enrollment` carries.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub face: Vec<f32>,
    pub voice: Vec<f32>,
    pub models: Models,
}

/// What is sealed in kv.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Record {
    face: Vec<f32>,
    voice: Vec<f32>,
    models: Models,
    face_threshold: f32,
    voice_threshold: f32,
    version: String,
}

/// The stored enrollment, as the app needs it to score.
#[derive(Debug, Clone, PartialEq)]
pub struct Stored {
    pub face: Vec<f32>,
    pub voice: Vec<f32>,
    pub models: Models,
    /// The version recomputed with this build's pins. Equal to the version handed out at enrollment
    /// unless a pin changed.
    pub version: String,
    /// A model id or threshold changed since enrollment: no verdict can be `Owner` until re-enrolled.
    pub stale: bool,
}

impl Stored {
    pub fn enrollment(&self) -> Enrollment {
        Enrollment { version: self.version.clone(), face_threshold: FACE_THRESHOLD, voice_threshold: VOICE_THRESHOLD, stale: self.stale }
    }

    /// `GET /api/link/enrollment`: what the Mac app scores against. The templates travel only over
    /// the token-guarded loopback API to the app that computed them.
    pub fn to_json(&self) -> Value {
        json!({
            "enrolled": true,
            "stale": self.stale,
            "enrollment_version": self.version,
            "face_threshold": threshold_for_display(FACE_THRESHOLD),
            "voice_threshold": threshold_for_display(VOICE_THRESHOLD),
            "models": self.models,
            "face": self.face,
            "voice": self.voice,
        })
    }
}

fn is_sha256(text: &str) -> bool {
    text.len() == 64 && text.bytes().all(|b| b.is_ascii_hexdigit())
}

/// Parse and check an enrollment body. Wrong lengths, other models, non-finite or zero vectors and
/// malformed hashes are refused, so a template that can never match is never stored.
pub fn parse(body: &Value) -> std::result::Result<Request, String> {
    let req: Request = serde_json::from_value(body.clone()).map_err(|e| format!("malformed enrollment: {e}"))?;
    if req.models.face != FACE_MODEL {
        return Err(format!("face model must be {FACE_MODEL}"));
    }
    if req.models.voice != VOICE_MODEL {
        return Err(format!("voice model must be {VOICE_MODEL}"));
    }
    for (name, hash) in [("face_sha256", Some(&req.models.face_sha256)), ("voice_sha256", Some(&req.models.voice_sha256)), ("voice_mean_sha256", req.models.voice_mean_sha256.as_ref())] {
        if let Some(hash) = hash {
            if !is_sha256(hash) {
                return Err(format!("{name} must be a SHA-256 in hex"));
            }
        }
    }
    check_vector("face", &req.face, FACE_DIM)?;
    check_vector("voice", &req.voice, VOICE_DIM)?;
    Ok(req)
}

fn check_vector(name: &str, v: &[f32], dim: usize) -> std::result::Result<(), String> {
    if v.len() != dim {
        return Err(format!("{name} must have {dim} values, not {}", v.len()));
    }
    if v.iter().any(|x| !x.is_finite()) {
        return Err(format!("{name} has a value that is not a number"));
    }
    if v.iter().map(|x| x * x).sum::<f32>() <= f32::EPSILON {
        return Err(format!("{name} is all zeros"));
    }
    Ok(())
}

/// A threshold as JSON shows it: 0.45, not the f32's 0.44999998807907104.
fn threshold_for_display(t: f32) -> f64 {
    (f64::from(t) * 1e4).round() / 1e4
}

/// The enrollment version: SHA-256 over templates, models and thresholds, in a fixed order.
pub fn version(face: &[f32], voice: &[f32], models: &Models, face_threshold: f32, voice_threshold: f32) -> String {
    let mut h = Sha256::new();
    h.update(b"heron-link-enrollment-v1\0");
    for v in [face, voice] {
        h.update((v.len() as u32).to_le_bytes());
        for x in v {
            h.update(x.to_le_bytes());
        }
    }
    for field in [models.face.as_str(), models.voice.as_str(), models.face_sha256.as_str(), models.voice_sha256.as_str(), models.voice_mean_sha256.as_deref().unwrap_or(""), FACE_ONNX_SHA256, VOICE_ONNX_SHA256] {
        h.update((field.len() as u32).to_le_bytes());
        h.update(field.as_bytes());
    }
    h.update(face_threshold.to_le_bytes());
    h.update(voice_threshold.to_le_bytes());
    let digest = h.finalize();
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

/// Store a new enrollment, sealed with `key` (the field key, hex). Replaces any earlier one.
/// Returns the enrollment version the app attaches to evidence from now on.
pub fn save(store: &Store, key: &str, req: &Request) -> Result<String> {
    let version = version(&req.face, &req.voice, &req.models, FACE_THRESHOLD, VOICE_THRESHOLD);
    let record = Record { face: req.face.clone(), voice: req.voice.clone(), models: req.models.clone(), face_threshold: FACE_THRESHOLD, voice_threshold: VOICE_THRESHOLD, version: version.clone() };
    let plain = serde_json::to_string(&record)?;
    let sealed = crate::fieldcrypt::seal(key, &plain).map_err(|_| anyhow!("cannot encrypt the enrollment"))?;
    if !crate::fieldcrypt::is_sealed(&sealed) || plain == sealed {
        bail!("cannot encrypt the enrollment");
    }
    store.kv_set(KV_KEY, &sealed)?;
    store.audit("", "link enrollment", "", "saved", &format!("face={} voice={}", req.models.face, req.models.voice));
    Ok(version)
}

/// The stored enrollment, or `None` when there is none or it cannot be opened with `key` (a
/// replaced key or a damaged row reads as not enrolled, so nothing can be verified against it).
pub fn load(store: &Store, key: &str) -> Option<Stored> {
    let sealed = store.kv_get(KV_KEY)?;
    // Templates are never stored in the clear; a plaintext row is not trusted.
    if !crate::fieldcrypt::is_sealed(&sealed) {
        return None;
    }
    let plain = crate::fieldcrypt::try_open(key, &sealed).ok()?;
    let record: Record = serde_json::from_str(&plain).ok()?;
    let current = version(&record.face, &record.voice, &record.models, FACE_THRESHOLD, VOICE_THRESHOLD);
    let stale = current != record.version || record.models.face != FACE_MODEL || record.models.voice != VOICE_MODEL || record.face.len() != FACE_DIM || record.voice.len() != VOICE_DIM;
    Some(Stored { face: record.face, voice: record.voice, models: record.models, version: current, stale })
}

/// Delete the templates. Turning Agent Link off does this too.
pub fn delete(store: &Store) -> Result<bool> {
    let had = store.kv_get(KV_KEY).is_some();
    store.kv_delete(KV_KEY)?;
    if had {
        store.audit("", "link enrollment", "", "deleted", "");
    }
    Ok(had)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> String {
        "ab".repeat(32)
    }

    fn unit(dim: usize, seed: f32) -> Vec<f32> {
        (0..dim).map(|i| ((i as f32 + 1.0) * seed).sin()).collect()
    }

    fn request() -> Request {
        Request {
            face: unit(FACE_DIM, 0.3),
            voice: unit(VOICE_DIM, 0.7),
            models: Models { face: FACE_MODEL.into(), voice: VOICE_MODEL.into(), face_sha256: "1".repeat(64), voice_sha256: "2".repeat(64), voice_mean_sha256: None },
        }
    }

    fn body(req: &Request) -> Value {
        json!({"face": req.face, "voice": req.voice, "models": {"face": req.models.face, "voice": req.models.voice, "face_sha256": req.models.face_sha256, "voice_sha256": req.models.voice_sha256}})
    }

    #[test]
    fn templates_are_encrypted() {
        let store = Store::in_memory().unwrap();
        let req = request();
        let version = save(&store, &key(), &req).unwrap();
        let raw = store.kv_get(KV_KEY).unwrap();
        assert!(crate::fieldcrypt::is_sealed(&raw), "stored sealed");
        // No template value and no model id is readable in the stored row.
        assert!(!raw.contains(FACE_MODEL), "{raw}");
        assert!(!raw.contains(&format!("{}", req.face[0])), "a template value leaked");
        let loaded = load(&store, &key()).unwrap();
        assert_eq!((loaded.face, loaded.voice, loaded.version.clone(), loaded.stale), (req.face.clone(), req.voice.clone(), version, false));
        // Another key cannot open it, and a plaintext row put in its place is not trusted.
        assert!(load(&store, &"cd".repeat(32)).is_none());
        store.kv_set(KV_KEY, &serde_json::to_string(&json!({"face": req.face})).unwrap()).unwrap();
        assert!(load(&store, &key()).is_none(), "plaintext templates are refused");
    }

    #[test]
    fn enrollment_stale_after_model_change() {
        let req = request();
        let now = version(&req.face, &req.voice, &req.models, FACE_THRESHOLD, VOICE_THRESHOLD);
        // A different threshold, compiled model or template each gives another version.
        assert_ne!(now, version(&req.face, &req.voice, &req.models, FACE_THRESHOLD + 0.01, VOICE_THRESHOLD));
        assert_ne!(now, version(&req.face, &req.voice, &req.models, FACE_THRESHOLD, VOICE_THRESHOLD - 0.01));
        let other = Models { face_sha256: "3".repeat(64), ..req.models.clone() };
        assert_ne!(now, version(&req.face, &req.voice, &other, FACE_THRESHOLD, VOICE_THRESHOLD));
        // A record enrolled under other thresholds (an older build) loads as stale, and its recomputed
        // version no longer matches the one the app was given, so the verdict refuses it.
        let store = Store::in_memory().unwrap();
        let old_version = version(&req.face, &req.voice, &req.models, 0.40, 0.50);
        let record = Record { face: req.face.clone(), voice: req.voice.clone(), models: req.models.clone(), face_threshold: 0.40, voice_threshold: 0.50, version: old_version.clone() };
        store.kv_set(KV_KEY, &crate::fieldcrypt::seal(&key(), &serde_json::to_string(&record).unwrap()).unwrap()).unwrap();
        let loaded = load(&store, &key()).unwrap();
        assert!(loaded.stale);
        assert_ne!(loaded.enrollment().version, old_version);
        let input = crate::link::verdict::tests::passing_with_version(&old_version);
        assert_eq!(
            crate::link::verdict::verdict(&input, Some(&loaded.enrollment()), crate::link::verdict::tests::NOW, true),
            crate::link::Verdict::Outside(crate::link::Reason::EnrollmentStale)
        );
        // The recomputed version, which `GET /api/link/enrollment` shows, does not get around it.
        let recomputed = crate::link::verdict::tests::passing_with_version(&loaded.version);
        assert_eq!(
            crate::link::verdict::verdict(&recomputed, Some(&loaded.enrollment()), crate::link::verdict::tests::NOW, true),
            crate::link::Verdict::Outside(crate::link::Reason::EnrollmentStale)
        );
        let report = crate::link::presence::Report { faces: 1, face_score: Some(0.99), enrollment_version: Some(loaded.version.clone()) };
        assert!(!crate::link::Presence::decide(&report, Some(&loaded.enrollment()), 0).owner, "nor does presence take it");
        // A fresh enrollment is not stale and passes the same check.
        let fresh = save(&store, &key(), &req).unwrap();
        let loaded = load(&store, &key()).unwrap();
        assert!(!loaded.stale);
        let input = crate::link::verdict::tests::passing_with_version(&fresh);
        assert_eq!(crate::link::verdict::verdict(&input, Some(&loaded.enrollment()), crate::link::verdict::tests::NOW, true), crate::link::Verdict::Owner);
    }

    /// Each reason on its own makes a record stale, even one whose version matches its contents.
    #[test]
    fn any_single_mismatch_makes_the_enrollment_stale() {
        let good = request();
        let with = |change: fn(&mut Request)| {
            let mut r = good.clone();
            change(&mut r);
            r
        };
        let store = Store::in_memory().unwrap();
        for (what, req) in [
            ("face model", with(|r| r.models.face = "old-face".into())),
            ("voice model", with(|r| r.models.voice = "old-voice".into())),
            ("face length", with(|r| r.face.truncate(FACE_DIM - 1))),
            ("voice length", with(|r| r.voice.truncate(VOICE_DIM - 1))),
        ] {
            save(&store, &key(), &req).unwrap();
            assert!(load(&store, &key()).unwrap().stale, "{what}");
        }
        save(&store, &key(), &good).unwrap();
        assert!(!load(&store, &key()).unwrap().stale);
    }

    #[test]
    fn enrollment_json_shows_the_thresholds_as_written() {
        let store = Store::in_memory().unwrap();
        save(&store, &key(), &request()).unwrap();
        let shown = load(&store, &key()).unwrap().to_json();
        assert_eq!((&shown["face_threshold"], &shown["voice_threshold"]), (&json!(0.45), &json!(0.55)));
    }

    #[test]
    fn delete_removes_templates() {
        let store = Store::in_memory().unwrap();
        save(&store, &key(), &request()).unwrap();
        assert!(delete(&store).unwrap());
        assert!(store.kv_get(KV_KEY).is_none());
        assert!(load(&store, &key()).is_none());
        assert!(!delete(&store).unwrap(), "deleting nothing is fine");
    }

    #[test]
    fn enrollment_body_is_checked() {
        let req = request();
        assert_eq!(parse(&body(&req)).unwrap(), req);
        let mut short = body(&req);
        short["face"] = json!(vec![0.5; FACE_DIM - 1]);
        assert!(parse(&short).unwrap_err().contains("128 values"));
        let mut zeros = body(&req);
        zeros["voice"] = json!(vec![0.0; VOICE_DIM]);
        assert!(parse(&zeros).unwrap_err().contains("all zeros"));
        let mut negative = body(&req);
        negative["voice"] = json!(vec![-0.5; VOICE_DIM]);
        assert!(parse(&negative).is_ok(), "only a zero vector has no direction");
        let mut other = body(&req);
        other["models"]["face"] = json!("arcface");
        assert!(parse(&other).unwrap_err().contains(FACE_MODEL));
        let mut hash = body(&req);
        hash["models"]["voice_sha256"] = json!("abc");
        assert!(parse(&hash).unwrap_err().contains("SHA-256"));
        let mut extra = body(&req);
        extra["frames"] = json!([1]);
        assert!(parse(&extra).is_err(), "no other field, such as a frame, is accepted");
    }
}
