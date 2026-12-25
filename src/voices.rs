//! Voices a named agent can use. Kokoro is the default. Pocket is optional.
//! A voice copied from a person is a `clone-…` id on Pocket ([`crate::voice_clones`]). `owner` is an older id for the owner's own.

use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

pub const KOKORO: &str = "kokoro";
pub const POCKET: &str = "pocket";
pub const SYSTEM: &str = "system";
pub const OWNER: &str = "owner";
/// How the id of a voice copied from a person begins ([`crate::voice_clones`]).
pub const CLONE: &str = "clone-";

/// The Kokoro v1.0 voices, English and others. Each has its checksum in `packaging/macos/kokoro.sha256`.
const KOKORO_VOICES: &[&str] = &[
    "af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore", "af_nicole", "af_nova", "af_river", "af_sarah", "af_sky",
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
        if engine_linked(KOKORO) {
            Self { engine: KOKORO.into(), voice_id: "af_heart".into() }
        } else {
            Self { engine: SYSTEM.into(), voice_id: SYSTEM.into() }
        }
    }
}

/// Whether this build can speak with `engine`. A catalog entry is not enough:
/// Kokoro and Pocket are optional features and are absent from the default binary.
pub fn engine_linked(engine: &str) -> bool {
    match engine {
        KOKORO => cfg!(feature = "kokoro"),
        POCKET => cfg!(feature = "pocket"),
        SYSTEM => true,
        _ => false,
    }
}

/// The voices agents are given, best first, neighbours easy to tell apart. Heron's own default is not one.
const CAST: &[&str] = &["af_bella", "bm_george", "bf_emma", "am_michael", "af_nicole", "am_fenrir", "bf_isabella", "bm_fable", "af_aoede", "am_puck", "af_kore", "bm_lewis"];

/// The `n`th free voice for someone who has not been given one, passing over those in `taken`. When
/// all are taken they are shared. A build without Kokoro has only the Mac's voice.
pub fn cast(n: usize, taken: &[AgentVoice]) -> AgentVoice {
    if !engine_linked(KOKORO) {
        return AgentVoice::default();
    }
    let id = cast_id(n, |id| taken.iter().any(|v| v.engine == KOKORO && v.voice_id == id));
    AgentVoice { engine: KOKORO.into(), voice_id: id.into() }
}

/// Every voice [`cast`] can give.
#[cfg(test)]
pub(crate) fn cast_ids() -> &'static [&'static str] {
    CAST
}

fn cast_id(n: usize, taken: impl Fn(&str) -> bool) -> &'static str {
    let free: Vec<&str> = CAST.iter().copied().filter(|id| !taken(id)).collect();
    let from = if free.is_empty() { CAST } else { &free };
    from[n % from.len()]
}

/// The Kokoro voice to use for a saved choice. `af` was the default of the model before v1.0, which
/// has no such file: `af_heart`, the default since, speaks for it.
pub fn current_kokoro_id(id: &str) -> &str {
    if id == "af" {
        "af_heart"
    } else {
        id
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
        KOKORO if !engine_linked(KOKORO) => bail!("the Kokoro voice engine is not linked into this build"),
        POCKET if !engine_linked(POCKET) => bail!("the Pocket voice engine is not linked into this build"),
        KOKORO if KOKORO_VOICES.contains(&current_kokoro_id(id)) => Ok(()),
        POCKET if POCKET_VOICES.contains(&id) => Ok(()),
        POCKET if id == OWNER && owner_ready => Ok(()),
        // Whether there is such a copy is for `voice_clones::check`, which knows the list.
        POCKET if id.strip_prefix(CLONE).is_some_and(|rest| !rest.is_empty() && rest.chars().all(|c| c.is_ascii_alphanumeric())) => Ok(()),
        POCKET if id == OWNER => bail!("record your own voice before an agent can use it"),
        KOKORO | POCKET | SYSTEM => bail!("unknown voice"),
        _ => bail!("unknown voice engine"),
    }
}

/// What the owner sees when Agent Link and the cloned voice meet.
pub const CLONE_LINK_MESSAGE: &str =
    "A cloned voice is off while Agent Link is on: Heron's own microphone could take its speech for the person's. Pick another voice.";

/// A voice copied from a person, the owner included. With Agent Link on it is refused everywhere (T1).
pub fn is_clone(voice: &AgentVoice) -> bool {
    voice.engine.trim() == POCKET && (voice.voice_id.trim() == OWNER || voice.voice_id.trim().starts_with(CLONE))
}

/// [`validate_voice`], plus the Agent Link rule: a cloned voice is refused while Agent Link is on.
/// The rule comes first, so it holds in a build that has no Pocket too.
pub fn validate_voice_for(voice: &AgentVoice, owner_ready: bool, agent_link: bool) -> Result<()> {
    if agent_link && is_clone(voice) {
        bail!(CLONE_LINK_MESSAGE);
    }
    validate_voice(voice, owner_ready)
}

/// A name for a voice picker row. Kokoro ids read `<accent><f|m>_<name>`: `af_heart` is
/// "Heart (American, female)". Other ids are shown as written, capitalised.
pub fn display_name(engine: &str, id: &str) -> String {
    let title = |s: &str| {
        s.split('_')
            .filter(|w| !w.is_empty())
            .map(|w| {
                let mut chars = w.chars();
                chars.next().map(|c| c.to_uppercase().collect::<String>() + chars.as_str()).unwrap_or_default()
            })
            .collect::<Vec<_>>()
            .join(" ")
    };
    match engine {
        SYSTEM => "This Mac's voice".to_string(),
        KOKORO => {
            let (tag, name) = id.split_once('_').unwrap_or((id, ""));
            let accent = match tag.chars().next() {
                Some('a') => "American",
                Some('b') => "British",
                Some('e') => "Spanish",
                Some('f') => "French",
                Some('h') => "Hindi",
                Some('i') => "Italian",
                Some('j') => "Japanese",
                Some('p') => "Portuguese",
                Some('z') => "Chinese",
                _ => return title(id),
            };
            let who = match tag.chars().nth(1) {
                Some('f') => "female",
                Some('m') => "male",
                _ => "",
            };
            let name = if name.is_empty() { "Default".to_string() } else { title(name) };
            if who.is_empty() { format!("{name} ({accent})") } else { format!("{name} ({accent}, {who})") }
        }
        _ => title(id),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn owner_clone_refused_with_link_on() {
        let own = AgentVoice { engine: POCKET.into(), voice_id: OWNER.into() };
        // Refused whatever else is true: recorded or not, and in a build with or without Pocket.
        for owner_ready in [false, true] {
            let err = validate_voice_for(&own, owner_ready, true).unwrap_err();
            assert_eq!(err.to_string(), CLONE_LINK_MESSAGE, "owner_ready={owner_ready}");
        }
        // With the link off the older rules apply unchanged.
        assert_eq!(validate_voice_for(&own, true, false).is_ok(), validate_voice(&own, true).is_ok());
        // Nothing else is refused by the link rule.
        let kokoro = AgentVoice { engine: KOKORO.into(), voice_id: "af_heart".into() };
        assert_eq!(validate_voice_for(&kokoro, false, true).is_ok(), validate_voice(&kokoro, false).is_ok());
        let system = AgentVoice { engine: SYSTEM.into(), voice_id: SYSTEM.into() };
        validate_voice_for(&system, false, true).unwrap();
        assert!(is_clone(&own) && !is_clone(&kokoro));
        // `owner` on another engine is not the clone.
        assert!(!is_clone(&AgentVoice { engine: KOKORO.into(), voice_id: OWNER.into() }));
    }

    #[test]
    fn everyone_is_cast_with_a_voice_of_their_own() {
        for id in CAST {
            assert!(KOKORO_VOICES.contains(id), "{id}");
        }
        let mut used: Vec<&str> = vec![];
        for _ in CAST {
            let next = cast_id(0, |id| used.contains(&id));
            assert!(!used.contains(&next), "{next} was given twice");
            used.push(next);
        }
        assert_eq!(cast_id(1, |id| used.contains(&id)), CAST[1], "all taken: shared");
        assert_ne!(cast_id(0, |_| false), cast_id(1, |_| false));
        validate_voice(&cast(0, &[]), false).unwrap();
    }

    #[test]
    fn a_choice_of_the_old_default_still_works() {
        assert!(!KOKORO_VOICES.contains(&"af"), "v1.0 has no such file");
        assert_eq!((current_kokoro_id("af"), current_kokoro_id("bm_george")), ("af_heart", "bm_george"));
        let saved = AgentVoice { engine: KOKORO.into(), voice_id: "af".into() };
        assert_eq!(validate_voice(&saved, false).is_ok(), engine_linked(KOKORO));
    }

    #[test]
    fn voices_get_display_names() {
        assert_eq!(display_name(KOKORO, "af_heart"), "Heart (American, female)");
        assert_eq!(display_name(KOKORO, "bm_george"), "George (British, male)");
        assert_eq!(display_name(KOKORO, "af"), "Default (American, female)");
        assert_eq!(display_name(POCKET, "bill_boerst"), "Bill Boerst");
        assert_eq!(display_name(SYSTEM, SYSTEM), "This Mac's voice");
        // Every catalogued id gets a non-empty name.
        for id in KOKORO_VOICES {
            assert!(!display_name(KOKORO, id).is_empty(), "{id}");
        }
    }

    #[test]
    fn every_kokoro_accent_and_gender_is_named() {
        for (id, name) in [
            ("af_heart", "Heart (American, female)"),
            ("bf_emma", "Emma (British, female)"),
            ("ef_dora", "Dora (Spanish, female)"),
            ("em_alex", "Alex (Spanish, male)"),
            ("ff_siwis", "Siwis (French, female)"),
            ("hf_alpha", "Alpha (Hindi, female)"),
            ("hm_omega", "Omega (Hindi, male)"),
            ("if_sara", "Sara (Italian, female)"),
            ("im_nicola", "Nicola (Italian, male)"),
            ("jf_alpha", "Alpha (Japanese, female)"),
            ("jm_kumo", "Kumo (Japanese, male)"),
            ("pf_dora", "Dora (Portuguese, female)"),
            ("pm_alex", "Alex (Portuguese, male)"),
            ("zf_xiaobei", "Xiaobei (Chinese, female)"),
            ("zm_yunxi", "Yunxi (Chinese, male)"),
        ] {
            assert_eq!(display_name(KOKORO, id), name, "{id}");
        }
        // A tag with no known accent is shown as written; an unknown gender letter is left out.
        assert_eq!(display_name(KOKORO, "xx_some_name"), "Xx Some Name");
        assert_eq!(display_name(KOKORO, "ax_odd"), "Odd (American)");
    }

    #[test]
    fn kokoro_is_the_default_only_when_it_is_linked() {
        let voice = AgentVoice::default();
        validate_voice(&voice, false).unwrap();
        let kokoro = AgentVoice { engine: KOKORO.into(), voice_id: "af_heart".into() };
        if cfg!(feature = "kokoro") {
            assert_eq!((voice.engine.as_str(), voice.voice_id.as_str()), (KOKORO, "af_heart"));
            validate_voice(&kokoro, false).unwrap();
        } else {
            assert_eq!((voice.engine.as_str(), voice.voice_id.as_str()), (SYSTEM, SYSTEM));
            let err = validate_voice(&kokoro, false).unwrap_err();
            assert!(err.to_string().contains("not linked"), "{err}");
        }
        if cfg!(feature = "pocket") {
            validate_voice(&AgentVoice { engine: POCKET.into(), voice_id: "alba".into() }, false).unwrap();
        } else {
            let err = validate_voice(&AgentVoice { engine: POCKET.into(), voice_id: "alba".into() }, false).unwrap_err();
            assert!(err.to_string().contains("not linked"), "{err}");
        }
        assert!(validate_voice(&AgentVoice { engine: KOKORO.into(), voice_id: "alba".into() }, false).is_err());
    }

    #[test]
    fn cloning_stays_off_until_the_owner_has_recorded() {
        let own = AgentVoice { engine: POCKET.into(), voice_id: OWNER.into() };
        if cfg!(feature = "pocket") {
            assert!(validate_voice(&own, false).unwrap_err().to_string().contains("record your own voice"));
            validate_voice(&own, true).unwrap();
        } else {
            let err = validate_voice(&own, true).unwrap_err();
            assert!(err.to_string().contains("not linked"), "{err}");
        }
        assert!(validate_voice(&AgentVoice { engine: KOKORO.into(), voice_id: OWNER.into() }, true).is_err());
    }
}
