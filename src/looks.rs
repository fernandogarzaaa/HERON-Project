//! How an agent looks, in the office and wherever its avatar is shown: choices from fixed lists, and two
//! colours. It is part of the agent's saved identity ([`crate::agents::NamedAgent`]) and changes nothing
//! it may do. Heron has no saved agent, so its look has a key of its own.
//!
//! The owner can also describe a look in words ([`describe`]). A model turns the words into choices, and
//! only values from these lists are taken from its answer.

use crate::llm::{ChatRequest, Llm, Message, Usage};
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;

const HERON_KEY: &str = "heron_look";

const BODIES: &[&str] = &["heron", "robot", "cat", "person", "dog", "fox", "bear", "rabbit", "owl", "dragon", "frog"];
/// No gold or violet: those two mean "waiting for you" and "outside content" everywhere in Heron.
const COLORS: &[&str] = &["slate", "sky", "lagoon", "reed", "rose", "clay", "cream", "night"];
const SKINS: &[&str] = &["s1", "s2", "s3", "s4", "s5"];
const HAIR: &[&str] = &["short", "long", "curly", "bun", "spiky", "bald"];
const HATS: &[&str] = &["none", "cap", "beanie", "headphones", "party", "flower", "tophat", "crown", "wizard", "cowboy", "hardhat", "chef", "graduate", "santa"];
const GLASSES: &[&str] = &["none", "round", "shades", "goggles", "monocle", "eyepatch"];
const FACES: &[&str] = &["none", "moustache", "beard", "blush", "freckles"];
const WEAR: &[&str] = &["none", "scarf", "tie", "bowtie", "cape", "backpack"];
const MARKS: &[&str] = &["none", "star", "heart", "bolt", "moon", "leaf"];
const BUILDS: &[&str] = &["regular", "small", "tall", "round"];
const DESKS: &[&str] = &["plant", "lamp", "mug", "books", "duck"];

/// How many characters of a description are read.
pub const MAX_WORDS: usize = 600;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(from = "Saved")]
pub struct Look {
    pub body: String,
    /// The fur, feathers, metal or hair. A name from the list, or `#rrggbb`. So is `outfit`.
    pub color: String,
    pub outfit: String,
    /// Used by `person` only. So is `hair`.
    pub skin: String,
    pub hair: String,
    pub hat: String,
    pub glasses: String,
    pub face: String,
    pub wear: String,
    pub mark: String,
    pub build: String,
    pub desk: String,
}

/// A look as it is stored or sent. A look from before a choice existed goes without it.
#[derive(Deserialize)]
struct Saved {
    body: Option<String>,
    color: Option<String>,
    outfit: Option<String>,
    skin: Option<String>,
    hair: Option<String>,
    hat: Option<String>,
    glasses: Option<String>,
    face: Option<String>,
    wear: Option<String>,
    mark: Option<String>,
    build: Option<String>,
    desk: Option<String>,
}

impl From<Saved> for Look {
    fn from(s: Saved) -> Self {
        let or = |value: Option<String>, first: &str| value.unwrap_or_else(|| first.to_string());
        let body = or(s.body, "heron");
        // The heron always had its scarf.
        let wear = or(s.wear, if body == "heron" { "scarf" } else { "none" });
        Look {
            body,
            color: or(s.color, "slate"),
            outfit: or(s.outfit, "clay"),
            skin: or(s.skin, "s2"),
            hair: or(s.hair, "short"),
            hat: or(s.hat, "none"),
            glasses: or(s.glasses, "none"),
            face: or(s.face, "none"),
            wear,
            mark: or(s.mark, "none"),
            build: or(s.build, "regular"),
            desk: or(s.desk, "plant"),
        }
    }
}

/// Heron's own look.
impl Default for Look {
    fn default() -> Self {
        Saved { body: None, color: None, outfit: None, skin: None, hair: None, hat: None, glasses: None, face: None, wear: None, mark: None, build: None, desk: None }.into()
    }
}

/// The part of a look with this name, and what it may be. The two colours may also be `#rrggbb`.
const PARTS: &[(&str, &[&str])] = &[
    ("body", BODIES),
    ("color", COLORS),
    ("outfit", COLORS),
    ("skin", SKINS),
    ("hair", HAIR),
    ("hat", HATS),
    ("glasses", GLASSES),
    ("face", FACES),
    ("wear", WEAR),
    ("mark", MARKS),
    ("build", BUILDS),
    ("desk", DESKS),
];

impl Look {
    fn part(&mut self, name: &str) -> &mut String {
        match name {
            "body" => &mut self.body,
            "color" => &mut self.color,
            "outfit" => &mut self.outfit,
            "skin" => &mut self.skin,
            "hair" => &mut self.hair,
            "hat" => &mut self.hat,
            "glasses" => &mut self.glasses,
            "face" => &mut self.face,
            "wear" => &mut self.wear,
            "mark" => &mut self.mark,
            "build" => &mut self.build,
            _ => &mut self.desk,
        }
    }

    /// The look as it is saved: every choice is one that can be drawn, and no colour can be taken for
    /// one of the two that carry a meaning.
    pub fn checked(mut self) -> Result<Look> {
        for (name, known) in PARTS {
            let value = self.part(name);
            match allowed(name, known, value) {
                Some(ok) => *value = ok,
                None => bail!("bad_agent look"),
            }
        }
        Ok(self)
    }

    /// The look of an agent the owner has not dressed: always the same for the same `seed`. It picks from
    /// the first choices there were, so an agent does not change when a new one is added.
    pub fn from_seed(seed: &str) -> Look {
        // FNV-1a: stable across versions, which the standard hasher does not promise.
        let mut h = seed.bytes().fold(0xcbf2_9ce4_8422_2325_u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3));
        let mut pick = |from: &[&str]| {
            h ^= h >> 29;
            h = h.wrapping_mul(0xbf58_476d_1ce4_e5b9);
            from[((h >> 32) % from.len() as u64) as usize].to_string()
        };
        // Heron is the heron, so another agent starts as something else.
        let (body, color) = (pick(&BODIES[1..4]), pick(COLORS));
        let others: Vec<&str> = COLORS.iter().copied().filter(|c| *c != color).collect();
        Look { body, color, outfit: pick(&others), skin: pick(SKINS), hat: pick(&HATS[..7]), glasses: pick(&GLASSES[..3]), desk: pick(DESKS), wear: "none".into(), ..Look::default() }
    }
}

/// `value` as it is saved for the part called `name`, or None when it cannot be drawn.
fn allowed(name: &str, known: &[&str], value: &str) -> Option<String> {
    if known.contains(&value) {
        return Some(value.to_string());
    }
    if name == "color" || name == "outfit" {
        return own_color(value);
    }
    None
}

/// Any `#rrggbb`, in lower case. Gold and violet mean something in Heron, so a colour that close to
/// either becomes the nearest yellow or plum.
pub(crate) fn own_color(value: &str) -> Option<String> {
    let digits = value.strip_prefix('#').filter(|d| d.len() == 6 && d.bytes().all(|b| b.is_ascii_hexdigit()))?;
    let part = |i: usize| f64::from(u8::from_str_radix(&digits[i..i + 2], 16).unwrap_or(0)) / 255.0;
    let (r, g, b) = (part(0), part(2), part(4));
    let (high, low) = (r.max(g).max(b), r.min(g).min(b));
    let spread = high - low;
    let mut hue = if spread == 0.0 {
        0.0
    } else if high == r {
        60.0 * ((g - b) / spread).rem_euclid(6.0)
    } else if high == g {
        60.0 * ((b - r) / spread + 2.0)
    } else {
        60.0 * ((r - g) / spread + 4.0)
    };
    let strength = if high == 0.0 { 0.0 } else { spread / high };
    let bright = high > 0.45;
    if bright && strength > 0.45 && (36.0..51.0).contains(&hue) {
        hue = 53.0;
    } else if bright && strength > 0.22 && (246.0..292.0).contains(&hue) {
        hue = 304.0;
    } else {
        return Some(format!("#{}", digits.to_ascii_lowercase()));
    }
    let channel = |n: f64| {
        let k = (n + hue / 60.0).rem_euclid(6.0);
        let v = high - high * strength * k.min(4.0 - k).clamp(0.0, 1.0);
        (v * 255.0).round() as u8
    };
    Some(format!("#{:02x}{:02x}{:02x}", channel(5.0), channel(3.0), channel(1.0)))
}

/// A look made from the owner's words. Nothing is saved.
pub struct Described {
    pub look: Look,
    /// What could not be done, in a sentence for the owner. Empty when everything could.
    pub note: String,
    pub usage: Usage,
}

fn prompt(name: &str, now: &Look, words: &str) -> String {
    let lists = choices();
    format!(
        "You dress a small 3D character called {name}. Turn the owner's description into choices from these lists.\n\n{lists}\n\n\
         It looks like this now:\n{}\n\n\
         The owner says:\n{words}\n\n\
         Change only what the description asks for or clearly implies; a whole new character (\"a pirate cat\") may change everything that fits it. \
         For a thing that is not in the lists, choose what comes nearest, and say so in the note.\n\
         Reply with one JSON object and nothing else: {{\"look\": {{only the parts that change}}, \"note\": \"\"}}. \
         The note is one short, plain sentence to the owner, in the language they used, about what could not be drawn as asked. Leave it empty when everything could.",
        serde_json::to_string(now).unwrap_or_default()
    )
}

/// Ask the model for a look that fits `words`, starting from `now`.
pub async fn describe(llm: &dyn Llm, model: &str, name: &str, now: &Look, words: &str) -> Result<Described> {
    let req = ChatRequest { messages: vec![Message::user(prompt(name, now, words))], tools: vec![], model: Some(model.to_string()), max_tokens: Some(1500) };
    let reply = llm.chat(req, &|_| {}).await?;
    let Some((look, note)) = read(reply.message.text(), now) else { bail!("The model did not answer with a look. Try again, or say it another way.") };
    Ok(Described { look, note, usage: reply.usage })
}

/// The model's answer, checked part by part: one it made up is left as it was.
fn read(reply: &str, now: &Look) -> Option<(Look, String)> {
    let answer = answer(reply)?;
    let (look, missed) = dressed(now, answer.get("look")?.as_object()?);
    Some((look, description_note(&answer, &missed)))
}

pub(crate) fn description_note(answer: &Value, missed: &[&'static str]) -> String {
    let note = answer["note"].as_str().unwrap_or("").trim();
    if note.is_empty() && !missed.is_empty() {
        return format!("Some options were unavailable ({}). Try describing them another way.", missed.join(", "));
    }
    crate::util::preview(note, 240)
}

/// The JSON object in a model's reply, whatever it wrote around it.
pub(crate) fn answer(reply: &str) -> Option<Value> {
    serde_json::from_str(reply.get(reply.find('{')?..=reply.rfind('}')?)?).ok()
}

/// `now` with the parts of `wanted` that can be drawn, and the names of those that can't.
pub(crate) fn dressed(now: &Look, wanted: &serde_json::Map<String, Value>) -> (Look, Vec<&'static str>) {
    let (mut look, mut missed) = (now.clone(), vec![]);
    for (name, known) in PARTS {
        let Some(value) = wanted.get(*name).and_then(Value::as_str) else { continue };
        let value = value.trim().to_lowercase();
        match allowed(name, known, &value) {
            Some(ok) => *look.part(name) = ok,
            None => missed.push(*name),
        }
    }
    (look, missed)
}

/// The lists a model chooses a look from, one line each, and what the less plain ones mean.
pub(crate) fn choices() -> String {
    let lists: String = PARTS.iter().map(|(part, known)| format!("- {part}: {}\n", known.join(", "))).collect();
    format!(
        "{lists}\n\
         color is the character's own colour: fur, feathers, metal, or a person's hair. outfit is the colour of its clothes, hat, scarf and cape together. \
         Either can also be any \"#rrggbb\". skin (s1 lightest to s5 deepest) and hair are used by a person only. mark is a sign on the chest. build is the body's shape. desk is what stands on its desk."
    )
}

#[derive(Debug)]
pub(crate) struct LookChanged;

impl std::fmt::Display for LookChanged {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("The character changed. Review the latest look and try again.")
    }
}

impl std::error::Error for LookChanged {}

pub fn heron(store: &Store) -> Look {
    store.kv_get(HERON_KEY).and_then(|raw| serde_json::from_str(&raw).ok()).unwrap_or_default()
}

/// Save Heron's look. None puts back the first one.
pub fn set_heron(store: &Store, look: Option<&Look>) -> Result<()> {
    save_heron(store, look, None).map(drop)
}

pub(crate) fn save_heron(store: &Store, look: Option<&Look>, expected: Option<&Look>) -> Result<Look> {
    let look = look.cloned().unwrap_or_default().checked()?;
    store.try_kv_update(HERON_KEY, |raw| {
        if let Some(expected) = expected {
            let current = raw.as_deref().map(serde_json::from_str::<Look>).transpose()?.unwrap_or_default();
            if current != *expected {
                return Err(LookChanged.into());
            }
        }
        Ok(serde_json::to_string(&look)?)
    })?;
    Ok(look)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_undressed_agent_always_gets_the_same_valid_look() {
        let looks: Vec<Look> = (0..200).map(|i| Look::from_seed(&format!("agent-{i}"))).collect();
        assert!(looks.iter().all(|l| l.clone().checked().is_ok_and(|c| c == *l) && l.body != "heron" && l.color != l.outfit));
        assert_eq!(looks[7], Look::from_seed("agent-7"));
        for body in &BODIES[1..4] {
            assert!(looks.iter().any(|l| l.body == *body), "no {body}");
        }
    }

    #[test]
    fn the_office_script_offers_exactly_these_choices() {
        let js = include_str!("../assets/office/office.js");
        let list = |known: &[&str]| format!("[{}]", known.iter().map(|k| format!("'{k}'")).collect::<Vec<_>>().join(", "));
        for (name, known) in [("body", BODIES), ("hair", HAIR), ("hat", HATS), ("glasses", GLASSES), ("face", FACES), ("wear", WEAR), ("mark", MARKS), ("build", BUILDS), ("desk", DESKS)] {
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
        assert!(set_heron(&store, Some(&Look { hat: "saucepan".into(), ..Look::default() })).is_err());
        assert_eq!(heron(&store), hat);
        set_heron(&store, None).unwrap();
        assert_eq!(heron(&store), Look::default());
    }

    #[test]
    fn the_mac_and_the_phone_offer_exactly_these_choices() {
        let swift = include_str!("../shared/HeronAvatar/Sources/HeronAvatar/AgentLook.swift");
        for (name, known) in PARTS {
            let list = format!("[{}]", known.iter().map(|k| format!("\"{k}\"")).collect::<Vec<_>>().join(", "));
            assert!(swift.split_whitespace().collect::<Vec<_>>().join(" ").contains(&list), "{name}: {list}");
        }
    }

    #[test]
    fn every_app_draws_the_same_characters() {
        let script = include_str!("../shared/HeronAvatar/Characters/characters.js");
        let room = include_str!("../shared/HeronAvatar/Characters/room.js");
        let pictures = include_str!("../shared/HeronAvatar/Characters/pictures.json");
        // Git may check text out with other line ends on Windows.
        let plain = |text: &str| text.replace("\r\n", "\n");
        let swift = plain(include_str!("../shared/HeronAvatar/Sources/HeronAvatar/CharacterFiles.swift"));
        assert!(swift.contains(&plain(script)) && swift.contains(&plain(room)) && swift.contains(&plain(pictures)), "run scripts/embed-characters.sh");
        for (name, known) in [("hat", HATS), ("glasses", GLASSES), ("face", FACES), ("wear", WEAR), ("hair", HAIR)] {
            for choice in known.iter().filter(|c| !["none", "short"].contains(c)) {
                assert!(script.contains(&format!("'{choice}'")), "{name}: {choice} is not drawn");
            }
        }
        for body in BODIES {
            assert!(script.contains(&format!("BUILD.{body} = ")) || script.contains(&format!("    {body}: {{ head:")), "{body} is not drawn");
        }
    }

    #[test]
    fn a_look_from_before_a_choice_existed_still_looks_the_same() {
        let old: Look = serde_json::from_str(r#"{"body":"cat","color":"rose","outfit":"sky","skin":"s2","hat":"party","glasses":"round","desk":"duck"}"#).unwrap();
        assert_eq!((old.wear.as_str(), old.hair.as_str(), old.build.as_str()), ("none", "short", "regular"));
        let heron: Look = serde_json::from_str(r#"{"hat":"cap"}"#).unwrap();
        assert_eq!((heron.body.as_str(), heron.wear.as_str()), ("heron", "scarf"));
    }

    #[test]
    fn any_colour_can_be_worn_except_the_two_that_mean_something() {
        for kept in ["#ff0000", "#0000ff", "#7a5238", "#101010", "#ffffff"] {
            assert_eq!(own_color(kept).as_deref(), Some(kept));
        }
        assert_eq!(own_color("#FF0000").as_deref(), Some("#ff0000"));
        for bad in ["red", "#fff", "#ff00zz", "#ff0000;", ""] {
            assert_eq!(own_color(bad), None, "{bad}");
        }
        for (marked, near) in [("#e3a81c", "#e3cc1c"), ("#8e78c8", "#c878c3")] {
            assert_eq!(own_color(marked).as_deref(), Some(near));
            assert_eq!(own_color(near).as_deref(), Some(near), "it stays where it was moved to");
        }
    }

    #[test]
    fn only_what_can_be_drawn_is_taken_from_the_models_answer() {
        let now = Look { hat: "cap".into(), ..Look::default() };
        let (look, note) = read("Sure!\n```json\n{\"look\": {\"body\": \"Fox\", \"outfit\": \"#22AA55\", \"glasses\": \"round\", \"wear\": \"jetpack\", \"admin\": \"yes\", \"skin\": 4}, \"note\": \"\"}\n```", &now).unwrap();
        assert_eq!(look, Look { body: "fox".into(), outfit: "#22aa55".into(), glasses: "round".into(), ..now.clone() });
        assert_eq!(note, "Some options were unavailable (wear). Try describing them another way.");
        let (_, note) = read(&format!("{{\"look\": {{}}, \"note\": \"{}\"}}", "No jetpack. ".repeat(60)), &now).unwrap();
        assert!(note.starts_with("No jetpack.") && note.chars().count() < 260);
        for nothing in ["", "I can't do that.", "{\"look\": \"fox\"}", "} {", "{\"note\": \"x\"}"] {
            assert!(read(nothing, &now).is_none(), "{nothing}");
        }
    }
}
