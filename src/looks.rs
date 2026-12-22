//! How an agent looks in the office (`assets/office/office.js`): a few choices from fixed lists. It is
//! part of the agent's saved identity ([`crate::agents::NamedAgent`]) and changes nothing it may do.
//! Heron has no saved agent, so its look has a key of its own.

use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

const HERON_KEY: &str = "heron_look";

const BODIES: &[&str] = &["heron", "robot", "cat", "person"];
/// No gold or violet: those two mean "waiting for you" and "outside content" everywhere in Heron.
const COLORS: &[&str] = &["slate", "sky", "lagoon", "reed", "rose", "clay", "cream", "night"];
const SKINS: &[&str] = &["s1", "s2", "s3", "s4", "s5"];
const HATS: &[&str] = &["none", "cap", "beanie", "headphones", "party", "flower", "tophat"];
const GLASSES: &[&str] = &["none", "round", "shades"];
const DESKS: &[&str] = &["plant", "lamp", "mug", "books", "duck"];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Look {
    pub body: String,
    pub color: String,
    pub outfit: String,
    /// Used by `person` only.
    pub skin: String,
    pub hat: String,
    pub glasses: String,
    pub desk: String,
}

/// Heron's own look, and what a missing field means.
impl Default for Look {
    fn default() -> Self {
        let s = str::to_string;
        Look { body: s("heron"), color: s("slate"), outfit: s("clay"), skin: s("s2"), hat: s("none"), glasses: s("none"), desk: s("plant") }
    }
}

impl Look {
    /// Every choice is one the office can draw.
    pub fn validate(&self) -> Result<()> {
        for (value, known) in [(&self.body, BODIES), (&self.color, COLORS), (&self.outfit, COLORS), (&self.skin, SKINS), (&self.hat, HATS), (&self.glasses, GLASSES), (&self.desk, DESKS)] {
            if !known.contains(&value.as_str()) {
                bail!("bad_agent look");
            }
        }
        Ok(())
    }

    /// The look of an agent the owner has not dressed: always the same for the same `seed`.
    pub fn from_seed(seed: &str) -> Look {
        // FNV-1a: stable across versions, which the standard hasher does not promise.
        let mut h = seed.bytes().fold(0xcbf2_9ce4_8422_2325_u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3));
        let mut pick = |from: &[&str]| {
            h ^= h >> 29;
            h = h.wrapping_mul(0xbf58_476d_1ce4_e5b9);
            from[((h >> 32) % from.len() as u64) as usize].to_string()
        };
        // Heron is the heron, so another agent starts as something else.
        let (body, color) = (pick(&BODIES[1..]), pick(COLORS));
        let others: Vec<&str> = COLORS.iter().copied().filter(|c| *c != color).collect();
        Look { body, color, outfit: pick(&others), skin: pick(SKINS), hat: pick(HATS), glasses: pick(GLASSES), desk: pick(DESKS) }
    }
}

pub fn heron(store: &Store) -> Look {
    store.kv_get(HERON_KEY).and_then(|raw| serde_json::from_str(&raw).ok()).unwrap_or_default()
}

/// Save Heron's look. None puts back the first one.
pub fn set_heron(store: &Store, look: Option<&Look>) -> Result<()> {
    let look = look.cloned().unwrap_or_default();
    look.validate()?;
    store.kv_set(HERON_KEY, &serde_json::to_string(&look)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_undressed_agent_always_gets_the_same_valid_look() {
        let looks: Vec<Look> = (0..200).map(|i| Look::from_seed(&format!("agent-{i}"))).collect();
        assert!(looks.iter().all(|l| l.validate().is_ok() && l.body != "heron" && l.color != l.outfit));
        assert_eq!(looks[7], Look::from_seed("agent-7"));
        for body in &BODIES[1..] {
            assert!(looks.iter().any(|l| l.body == *body), "no {body}");
        }
    }

    #[test]
    fn the_office_script_offers_exactly_these_choices() {
        let js = include_str!("../assets/office/office.js");
        let list = |known: &[&str]| format!("[{}]", known.iter().map(|k| format!("'{k}'")).collect::<Vec<_>>().join(", "));
        for (name, known) in [("body", BODIES), ("hat", HATS), ("glasses", GLASSES), ("desk", DESKS)] {
            assert!(js.contains(&format!("{name}: {}", list(known))), "{name}");
        }
        let keys = |start: &str| -> Vec<String> {
            let line = js.lines().find(|l| l.trim_start().starts_with(start)).unwrap();
            line.split_once('{').unwrap().1.split(',').map(|p| p.split(':').next().unwrap().trim().to_string()).collect()
        };
        assert_eq!(keys("const COLORS"), COLORS);
        assert_eq!(keys("const SKINS"), SKINS);
    }

    #[test]
    fn herons_look_is_kept_and_checked() {
        let store = Store::in_memory().unwrap();
        assert_eq!(heron(&store), Look::default());
        let hat = Look { hat: "tophat".into(), ..Look::default() };
        set_heron(&store, Some(&hat)).unwrap();
        assert!(set_heron(&store, Some(&Look { hat: "crown".into(), ..Look::default() })).is_err());
        assert_eq!(heron(&store), hat);
        set_heron(&store, None).unwrap();
        assert_eq!(heron(&store), Look::default());
    }
}
