//! Where the phone app's characters live: the lake, or one of the other places. A place is a few choices
//! from the lists in `shared/HeronPlaces/Places/places.json`, which every app draws from, so whatever is
//! chosen looks right and is drawn without the network. It is decoration only.
//!
//! The owner can also describe a place in words ([`describe`]). A model turns the words into choices, and
//! only values from the lists are taken from its answer.

use crate::llm::{ChatRequest, Llm, Message, Usage};
use crate::looks::{answer, own_color};
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
use std::sync::LazyLock;

const KEY: &str = "place";
/// The first place. Its weather follows the owner's day, so nothing else is put in its air.
const LAKE: &str = "lake";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Place {
    pub scene: String,
    /// `clock` follows the time of day where the phone is.
    pub hour: String,
    /// What falls or floats in the air.
    pub air: String,
    pub things: Vec<String>,
    /// The colour of the ground and hills, `#rrggbb`. None keeps the scene's own. So does `water`.
    pub land: Option<String>,
    pub water: Option<String>,
}

impl Default for Place {
    fn default() -> Self {
        Self { scene: LAKE.into(), hour: "clock".into(), air: "none".into(), things: vec![], land: None, water: None }
    }
}

/// The parts of `places.json` that say what may be chosen. The rest is for drawing.
#[derive(Deserialize)]
struct Choices {
    scenes: BTreeMap<String, Scene>,
    things: BTreeMap<String, Thing>,
    hours: Vec<String>,
    airs: BTreeMap<String, String>,
    most: usize,
}

#[derive(Deserialize)]
struct Scene {
    about: String,
    /// What is in the air there unless the owner chooses otherwise.
    air: Option<String>,
}

#[derive(Deserialize)]
struct Thing {
    name: String,
}

static CHOICES: LazyLock<Choices> = LazyLock::new(|| serde_json::from_str(include_str!("../shared/HeronPlaces/Places/places.json")).expect("places.json is checked by the tests"));

impl Place {
    /// The place as it is saved: every choice is one that can be drawn.
    pub fn checked(self) -> Result<Place> {
        let known = &*CHOICES;
        let mut things: Vec<String> = vec![];
        for thing in self.things {
            if !known.things.contains_key(&thing) {
                bail!("bad_place thing");
            }
            if !things.contains(&thing) {
                things.push(thing);
            }
        }
        if !known.scenes.contains_key(&self.scene) || !known.hours.contains(&self.hour) || !known.airs.contains_key(&self.air) || things.len() > known.most {
            bail!("bad_place");
        }
        let color = |c: Option<String>| c.map(|c| own_color(&c).ok_or_else(|| anyhow::anyhow!("bad_place colour"))).transpose();
        let air = if self.scene == LAKE { "none".into() } else { self.air };
        Ok(Place { things, air, land: color(self.land)?, water: color(self.water)?, ..self })
    }
}

/// The saved place, or the lake when none is saved or an older Heron can't draw it.
pub fn saved(store: &Store) -> Place {
    store.kv_get(KEY).and_then(|raw| serde_json::from_str::<Place>(&raw).ok()).and_then(|p| p.checked().ok()).unwrap_or_default()
}

/// Save the place. None goes back to the lake.
pub fn save(store: &Store, place: Option<Place>) -> Result<Place> {
    let place = place.unwrap_or_default().checked()?;
    store.kv_set(KEY, &serde_json::to_string(&place)?)?;
    Ok(place)
}

/// A place made from the owner's words. Nothing is saved.
pub struct Described {
    pub place: Place,
    /// What could not be done, in a sentence for the owner. Empty when everything could.
    pub note: String,
    pub usage: Usage,
}

fn prompt(now: &Place, words: &str) -> String {
    let known = &*CHOICES;
    let scenes = known.scenes.iter().map(|(id, s)| format!("{id} ({})", s.about)).collect::<Vec<_>>().join(", ");
    let things = known.things.iter().map(|(id, t)| format!("{id} ({})", t.name)).collect::<Vec<_>>().join(", ");
    let airs = known.airs.keys().cloned().collect::<Vec<_>>().join(", ");
    format!(
        "You arrange the place where a phone app's small 3D characters live. Turn the owner's description into choices from these lists.\n\n\
         - scene: {scenes}\n- hour: {} (\"clock\" follows the real time of day)\n- air: {airs}. The lake has weather of its own, so there it is always none\n- things, a list of at most {}: {things}\n\
         - land and water: a colour \"#rrggbb\" for the ground and hills, or for the water. null keeps the scene's own.\n\n\
         It is like this now:\n{}\n\n\
         The owner says:\n{words}\n\n\
         Change only what the description asks for or clearly implies; a whole new place may change everything that fits it. \
         For something that is not in the lists, choose what comes nearest, and say so in the note.\n\
         Reply with one JSON object and nothing else: {{\"place\": {{only the parts that change}}, \"note\": \"\"}}. \
         The note is one short, plain sentence to the owner, in the language they used, about what could not be made as asked. Leave it empty when everything could.",
        known.hours.join(", "),
        known.most,
        serde_json::to_string(now).unwrap_or_default()
    )
}

/// Ask the model for a place that fits `words`, starting from `now`.
pub async fn describe(llm: &dyn Llm, model: &str, now: &Place, words: &str) -> Result<Described> {
    let req = ChatRequest { messages: vec![Message::user(prompt(now, words))], tools: vec![], model: Some(model.to_string()), max_tokens: Some(1500) };
    let reply = llm.chat(req, &|_| {}).await?;
    let Some((place, note)) = read(reply.message.text(), now) else { bail!("The model did not answer with a place. Try again, or say it another way.") };
    Ok(Described { place, note, usage: reply.usage })
}

/// The model's answer, checked part by part: one it made up is left as it was.
fn read(reply: &str, now: &Place) -> Option<(Place, String)> {
    let known = &*CHOICES;
    let answer = answer(reply)?;
    let wanted = answer.get("place")?.as_object()?;
    let text = |part: &str| wanted.get(part).and_then(Value::as_str).map(|v| v.trim().to_lowercase());
    let (mut place, mut missed) = (now.clone(), vec![]);
    match text("scene") {
        Some(scene) if known.scenes.contains_key(&scene) => {
            if scene != place.scene {
                // A new scene comes with its own air and colours.
                place = Place { air: known.scenes[&scene].air.clone().unwrap_or_else(|| "none".into()), land: None, water: None, scene, ..place };
            }
        }
        Some(_) => missed.push("scene"),
        None => {}
    }
    match text("hour") {
        Some(hour) if known.hours.contains(&hour) => place.hour = hour,
        Some(_) => missed.push("hour"),
        None => {}
    }
    match text("air") {
        Some(air) if air == "none" || (known.airs.contains_key(&air) && place.scene != LAKE) => place.air = air,
        Some(_) => missed.push("air"),
        None => {}
    }
    if let Some(things) = wanted.get("things").and_then(Value::as_array) {
        place.things.clear();
        for thing in things.iter().filter_map(Value::as_str).map(|t| t.trim().to_lowercase()) {
            if !known.things.contains_key(&thing) || place.things.len() == known.most {
                missed.push("things");
            } else if !place.things.contains(&thing) {
                place.things.push(thing);
            }
        }
    }
    for (part, color) in [("land", &mut place.land), ("water", &mut place.water)] {
        match wanted.get(part) {
            Some(Value::Null) => *color = None,
            Some(value) => match value.as_str().and_then(|v| own_color(v.trim())) {
                Some(ok) => *color = Some(ok),
                None => missed.push(part),
            },
            None => {}
        }
    }
    missed.dedup();
    let mut note = crate::util::preview(answer["note"].as_str().unwrap_or("").trim(), 240);
    if note.is_empty() && !missed.is_empty() {
        note = format!("Heron could not make all that was asked for: {}.", missed.join(", "));
    }
    Some((place, note))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_scene_can_be_drawn_and_names_only_what_there_is() {
        let raw: Value = serde_json::from_str(include_str!("../shared/HeronPlaces/Places/places.json")).unwrap();
        for (id, scene) in &CHOICES.scenes {
            assert!(scene.air.as_ref().is_none_or(|a| CHOICES.airs.contains_key(a)), "{id}");
            assert!(!scene.about.is_empty());
            let homes = raw["scenes"][id]["homes"].as_array().unwrap();
            assert_eq!(homes.len(), 3, "{id}");
            assert!(homes.iter().all(|h| raw["homes"][h.as_str().unwrap()].is_array()), "{id}");
        }
        assert!(Place::default().checked().is_ok_and(|p| p == Place::default()));
        assert!(CHOICES.things.values().all(|t| !t.name.is_empty()));
    }

    #[test]
    fn the_apps_draw_from_the_same_file() {
        // Git may check text out with other line ends on Windows.
        let plain = |text: &str| text.replace("\r\n", "\n");
        let swift = plain(include_str!("../shared/HeronPlaces/Sources/HeronPlaces/PlaceFile.swift"));
        assert!(swift.contains(&plain(include_str!("../shared/HeronPlaces/Places/places.json"))), "run scripts/embed-places.sh");
    }

    #[test]
    fn the_lake_keeps_its_own_weather() {
        let rain = Place { air: "rain".into(), ..Place::default() };
        assert_eq!(rain.checked().unwrap(), Place::default());
        let (place, note) = read(r#"{"place": {"air": "rain"}}"#, &Place::default()).unwrap();
        assert_eq!(place, Place::default());
        assert!(note.contains("air"), "{note}");
    }

    #[test]
    fn a_place_is_kept_and_one_that_cannot_be_drawn_is_refused() {
        let store = Store::in_memory().unwrap();
        assert_eq!(saved(&store), Place::default());
        let beach = Place { scene: "beach".into(), hour: "dusk".into(), things: vec!["lighthouse".into(), "lighthouse".into()], land: Some("#E6A5B4".into()), ..Place::default() };
        let kept = save(&store, Some(beach.clone())).unwrap();
        assert_eq!((kept.things.len(), kept.land.as_deref()), (1, Some("#e6a5b4")));
        assert_eq!(saved(&store), kept);
        let four = ["palm", "pine", "castle", "boat"].map(String::from).to_vec();
        for wrong in [Place { scene: "volcano".into(), ..beach.clone() }, Place { hour: "noon".into(), ..beach.clone() }, Place { air: "fog".into(), ..beach.clone() }, Place { things: vec!["shark".into()], ..beach.clone() }, Place { things: four, ..beach.clone() }, Place { land: Some("pink".into()), ..beach }] {
            assert!(save(&store, Some(wrong)).is_err());
        }
        assert_eq!(saved(&store), kept, "a refused place changes nothing");
        save(&store, None).unwrap();
        assert_eq!(saved(&store), Place::default());
        store.kv_set(KEY, r#"{"scene":"from a newer Heron"}"#).unwrap();
        assert_eq!(saved(&store), Place::default());
    }

    #[test]
    fn only_real_choices_are_taken_from_a_models_answer() {
        let now = Place { things: vec!["pine".into()], water: Some("#2f9a93".into()), ..Place::default() };
        let (place, note) = read(r##"Sure! {"place": {"scene": "Snow", "things": ["snowman", "dragon", "campfire"], "land": "#7c4dff", "admin": true}, "note": ""}"##, &now).unwrap();
        assert_eq!((place.scene.as_str(), place.hour.as_str(), place.air.as_str(), place.water.as_deref()), ("snow", "clock", "snow", None));
        assert_eq!(place.things, ["snowman", "campfire"]);
        assert_ne!(place.land.as_deref(), Some("#7c4dff"), "violet means outside content");
        assert!(note.contains("things"), "{note}");
        assert!(place.checked().is_ok());
        assert!(read("I would rather not.", &now).is_none());
        assert!(read(r#"{"look": {}}"#, &now).is_none());
    }
}
