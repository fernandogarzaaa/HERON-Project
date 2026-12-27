//! Where the visit stage stands, how the light hits Heron, and the treats the phone has given.
//!
//! Travel rooms, outdoor floors, the PBR finish, and feeding live here so a paired phone and
//! the computer keep the same visit. Looks stay in [`crate::looks`]. Decoration only.

use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

const KEY: &str = "visit";

const OFFICES: &[&str] = &[
    "lakeside", "cabin", "loft", "garden", "seaside", "space", "snowday",
];
const OUTDOORS: &[&str] = &["terrace", "deck", "plaza", "lawn", "sand", "snowfield"];
const FINISHES: &[&str] = &["matte", "satin", "wood", "ceramic", "anodized", "glass"];
pub const TREATS: &[&str] = &[
    "golden-fish",
    "espresso-bean",
    "berry-tart",
    "warm-croissant",
];

/// The lake, one Mobile Office room, or an outdoor floor.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct VisitPlace {
    pub kind: String,
    pub id: String,
}

impl Default for VisitPlace {
    fn default() -> Self {
        Self {
            kind: "lake".into(),
            id: "lake".into(),
        }
    }
}

/// What the phone keeps for Travel, Dress-Up finish, and feeding.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct VisitStage {
    pub visit: VisitPlace,
    pub finish: String,
    pub last_fed_at: f64,
    pub favorite_treat: String,
    pub fed_count: u32,
}

impl Default for VisitStage {
    fn default() -> Self {
        Self {
            visit: VisitPlace::default(),
            finish: "satin".into(),
            last_fed_at: 0.0,
            favorite_treat: String::new(),
            fed_count: 0,
        }
    }
}

impl VisitPlace {
    pub fn checked(self) -> Result<VisitPlace> {
        match self.kind.as_str() {
            "lake" => Ok(VisitPlace::default()),
            "office" if OFFICES.contains(&self.id.as_str()) => Ok(self),
            "outdoor" if OUTDOORS.contains(&self.id.as_str()) => Ok(self),
            _ => bail!("bad_visit"),
        }
    }
}

impl VisitStage {
    pub fn checked(mut self) -> Result<VisitStage> {
        self.visit = self.visit.checked()?;
        if !FINISHES.contains(&self.finish.as_str()) {
            bail!("bad_visit finish");
        }
        if !self.favorite_treat.is_empty() && !TREATS.contains(&self.favorite_treat.as_str()) {
            bail!("bad_visit treat");
        }
        if self.last_fed_at < 0.0 || !self.last_fed_at.is_finite() {
            bail!("bad_visit fed");
        }
        Ok(self)
    }

    /// Record one treat. The favourite is whichever treat has been given most recently when counts tie,
    /// and the latest treat otherwise — the phone only needs a name to show.
    pub fn feed(mut self, treat: &str, at: f64) -> Result<VisitStage> {
        if !TREATS.contains(&treat) {
            bail!("bad_visit treat");
        }
        if at < 0.0 || !at.is_finite() {
            bail!("bad_visit fed");
        }
        self.fed_count = self.fed_count.saturating_add(1);
        self.last_fed_at = at;
        self.favorite_treat = treat.to_string();
        self.checked()
    }
}

/// The saved visit, or the lake when none is saved or an older Heron cannot draw it.
pub fn saved(store: &Store) -> VisitStage {
    store
        .kv_get(KEY)
        .and_then(|raw| serde_json::from_str::<VisitStage>(&raw).ok())
        .and_then(|v| v.checked().ok())
        .unwrap_or_default()
}

/// Save the visit. Unknown rooms and finishes are refused.
pub fn save(store: &Store, stage: VisitStage) -> Result<VisitStage> {
    let stage = stage.checked()?;
    store.kv_set(KEY, &serde_json::to_string(&stage)?)?;
    Ok(stage)
}

/// Give Heron a treat and keep the new count.
pub fn feed(store: &Store, treat: &str, at: f64) -> Result<VisitStage> {
    save(store, saved(store).feed(treat, at)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_rooms_and_treats_are_refused() {
        assert!(VisitPlace {
            kind: "office".into(),
            id: "attic".into()
        }
        .checked()
        .is_err());
        assert!(VisitStage {
            finish: "neon".into(),
            ..VisitStage::default()
        }
        .checked()
        .is_err());
        assert!(VisitStage::default().feed("pizza", 1.0).is_err());
        let fed = VisitStage::default().feed("golden-fish", 12.0).unwrap();
        assert_eq!(
            (fed.fed_count, fed.favorite_treat.as_str(), fed.last_fed_at),
            (1, "golden-fish", 12.0)
        );
        assert_eq!(
            VisitPlace {
                kind: "office".into(),
                id: "loft".into()
            }
            .checked()
            .unwrap()
            .id,
            "loft"
        );
    }
}
