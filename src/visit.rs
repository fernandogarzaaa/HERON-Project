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
pub(crate) const FINISHES: &[&str] = &["matte", "satin", "wood", "ceramic", "anodized", "glass"];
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

    /// The phone shows the last treat given.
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

pub fn saved(store: &Store) -> Result<VisitStage> {
    decode(store.kv_read(KEY)?)
}

fn decode(raw: Option<String>) -> Result<VisitStage> {
    match raw {
        None => Ok(VisitStage::default()),
        Some(text) => serde_json::from_str::<VisitStage>(&text)?.checked(),
    }
}

fn update(store: &Store, change: impl FnOnce(VisitStage) -> Result<VisitStage>) -> Result<VisitStage> {
    let saved = store.try_kv_update(KEY, |raw| {
        let next = change(decode(raw)?)?;
        Ok(serde_json::to_string(&next)?)
    })?;
    Ok(serde_json::from_str(&saved)?)
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Change {
    Travel,
    Finish,
}

/// Older clients send both the room and finish. Neither may change the number of treats.
pub fn save(store: &Store, stage: VisitStage, change: Option<Change>) -> Result<VisitStage> {
    update(store, |mut current| {
        if !matches!(change, Some(Change::Finish)) {
            current.visit = stage.visit;
        }
        if !matches!(change, Some(Change::Travel)) {
            current.finish = stage.finish;
        }
        current.checked()
    })
}

#[derive(Debug)]
pub(crate) struct FinishChanged;

impl std::fmt::Display for FinishChanged {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("The finish changed. Review it before saving again.")
    }
}

impl std::error::Error for FinishChanged {}

pub(crate) fn replace_finish(store: &Store, expected: &str, next: String) -> Result<VisitStage> {
    update(store, |mut current| {
        if current.finish != expected {
            return Err(FinishChanged.into());
        }
        current.finish = next;
        current.checked()
    })
}

pub fn feed(store: &Store, treat: &str, at: f64) -> Result<VisitStage> {
    update(store, |current| current.feed(treat, at))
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

    #[test]
    fn simultaneous_treats_are_all_counted() {
        let store = Store::in_memory().unwrap();
        let start = std::sync::Barrier::new(3);
        std::thread::scope(|scope| {
            for _ in 0..2 {
                scope.spawn(|| {
                    start.wait();
                    for tick in 1..=20 {
                        feed(&store, "golden-fish", f64::from(tick)).unwrap();
                    }
                });
            }
            start.wait();
        });
        assert_eq!(saved(&store).unwrap().fed_count, 40);
    }

    #[test]
    fn damaged_visit_data_is_not_replaced_by_a_single_treat() {
        let store = Store::in_memory().unwrap();
        store.kv_set(KEY, "damaged").unwrap();
        assert!(saved(&store).is_err());
        assert!(feed(&store, "golden-fish", 11.0).is_err());
        assert_eq!(store.kv_get(KEY).as_deref(), Some("damaged"));
    }
}
