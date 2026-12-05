//! Voices a named agent can use. Kokoro is the default. Pocket is optional.
//! Cloning is the id `owner` on Pocket, and only after the owner has recorded himself.

use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

pub const KOKORO: &str = "kokoro";
pub const POCKET: &str = "pocket";
pub const SYSTEM: &str = "system";
pub const OWNER: &str = "owner";

/// English and the other Kokoro v1.0 ONNX voices published with the model.
const KOKORO_VOICES: &[&str] = &[
    "af", "af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore", "af_nicole", "af_nova", "af_river", "af_sarah", "af_sky",
    "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_michael", "am_onyx", "am_puck", "am_santa",
    "bf_alice", "bf_emma", "bf_isabella", "bf_lily", "bm_daniel", "bm_fable", "bm_george", "bm_lewis",
    "ef_dora", "em_alex", "em_santa", "ff_siwis", "hf_alpha", "hf_beta", "hm_omega", "hm_psi", "if_sara", "im_nicola",
    "jf_alpha", "jf_gongitsune", "jf_nezumi", "jf_tebukuro", "jm_kumo", "pf_dora", "pm_alex", "pm_santa",
    "zf_xiaobei", "zf_xiaoni", "zf_xiaoxiao", "zf_xiaoyi", "zm_yunjian", "zm_yunxi", "zm_yunxia", "zm_yunyang",
];

/// Pocket catalog voices. `owner` is not in this list.
const POCKET_VOICES: &[&str] = &[
    "alba", "anna", "azelma", "bill_boerst", "caro_davy", "charles", "cosette", "eponine", "eve", "fantine", "george", "jane", "jean", "javert",
    "marius", "mary", "michael", "paul", "peter_yearsley", "stuart_bell", "vera", "estelle", "giovanni", "juergen", "lola", "rafael", "bria", "loona",
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AgentVoice {
    pub engine: String,
    pub voice_id: String,
}

impl Default for AgentVoice {
    fn default() -> Self {
        Self { engine: KOKORO.into(), voice_id: "af_heart".into() }
    }
}

pub fn kokoro_voices() -> &'static [&'static str] {
    KOKORO_VOICES
}

pub fn pocket_voices() -> &'static [&'static str] {
    POCKET_VOICES
}

/// Whether this choice is allowed. `owner_ready` is true only after the owner recorded his own voice.
pub fn validate_voice(voice: &AgentVoice, owner_ready: bool) -> Result<()> {
    let engine = voice.engine.trim();
    let id = voice.voice_id.trim();
    match engine {
        SYSTEM if id == SYSTEM => Ok(()),
        KOKORO if KOKORO_VOICES.contains(&id) => Ok(()),
        POCKET if POCKET_VOICES.contains(&id) => Ok(()),
        POCKET if id == OWNER && owner_ready => Ok(()),
        POCKET if id == OWNER => bail!("record your own voice before an agent can use it"),
        KOKORO | POCKET | SYSTEM => bail!("unknown voice"),
        _ => bail!("unknown voice engine"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kokoro_is_the_default_and_each_catalog_voice_is_allowed() {
        let voice = AgentVoice::default();
        assert_eq!((voice.engine.as_str(), voice.voice_id.as_str()), (KOKORO, "af_heart"));
        validate_voice(&voice, false).unwrap();
        validate_voice(&AgentVoice { engine: POCKET.into(), voice_id: "alba".into() }, false).unwrap();
        assert!(validate_voice(&AgentVoice { engine: KOKORO.into(), voice_id: "alba".into() }, false).is_err());
    }

    #[test]
    fn cloning_stays_off_until_the_owner_has_recorded() {
        let own = AgentVoice { engine: POCKET.into(), voice_id: OWNER.into() };
        assert!(validate_voice(&own, false).unwrap_err().to_string().contains("record your own voice"));
        validate_voice(&own, true).unwrap();
        assert!(validate_voice(&AgentVoice { engine: KOKORO.into(), voice_id: OWNER.into() }, true).is_err());
    }
}
