//! The office as its owner arranged it: a style, colours, and where each piece of furniture stands.
//!
//! `shared/HeronAvatar/Characters/room.js` knows how a room is drawn and what fits where, and every app runs it.
//! Here a plan is checked against the same lists and kept. Anything a plan leaves out comes from its style, so
//! `{"style": "seaside"}` is a whole room.
//!
//! The owner can also say what they want ([`describe`]). A model turns the words into a change made of choices
//! from these lists, and the app works out where the furniture goes. The office never shows anything about work
//! that a plan could change: desks, the team's table and the spot where agents wait can move, but not leave.

use crate::llm::{ChatRequest, Llm, Message, Usage};
use crate::looks::own_color;
use crate::store::Store;
use anyhow::{bail, Result};
use serde_json::{json, Map, Value};

const KEY: &str = "office_room";

/// How many characters of a wish are read.
pub const MAX_WORDS: usize = 400;
/// How many pieces a room holds, and how many of one a single wish may add.
const MOST: usize = 40;
const AT_ONCE: u64 = 6;

type List = &'static [(&'static str, &'static str)];

const STYLES: List = &[("lakeside", "Lakeside"), ("cabin", "Cabin"), ("loft", "City loft"), ("garden", "Garden room"), ("seaside", "Beach house"), ("space", "Space station"), ("snowday", "Snow day")];
const WALLS: List = &[("plain", "Plain"), ("half", "Two colours"), ("slats", "Panels"), ("stripes", "Stripes"), ("brick", "Bricks"), ("logs", "Logs")];
const FLOORS: List = &[("planks", "Boards"), ("tiles", "Tiles"), ("carpet", "Carpet"), ("stone", "Stone"), ("grass", "Grass")];
const VIEWS: List = &[("hills", "Hills"), ("sea", "Sea"), ("city", "City"), ("forest", "Forest"), ("snow", "Snowy mountains"), ("space", "Space")];
const ARTS: List = &[("heron", "Heron"), ("lake", "Lake"), ("mountain", "Mountain"), ("shapes", "Shapes"), ("rainbow", "Rainbow")];
const COLORS: &[&str] = &["slate", "sky", "lagoon", "reed", "rose", "clay", "cream", "night", "white", "brick", "forest", "stone", "oak", "walnut", "charcoal", "mint", "blush", "lemon"];
const SIZES: &[f64] = &[0.8, 1.0, 1.25];
/// Furniture the owner may add and take away.
const KINDS: List = &[
    ("sofa", "Sofa"),
    ("armchair", "Armchair"),
    ("beanbag", "Beanbag"),
    ("bench", "Bench"),
    ("lowtable", "Low table"),
    ("hightable", "High table"),
    ("coffee", "Coffee bar"),
    ("shelf", "Bookshelf"),
    ("cooler", "Water cooler"),
    ("lamp", "Floor lamp"),
    ("fireplace", "Fireplace"),
    ("plant", "Plant"),
    ("tree", "Tree in a pot"),
    ("cactus", "Cactus"),
    ("flowers", "Flower box"),
    ("pond", "Pond"),
    ("arcade", "Arcade machine"),
    ("pingpong", "Ping-pong table"),
    ("telescope", "Telescope"),
    ("fishtank", "Fish tank"),
    ("piano", "Piano"),
    ("records", "Record player"),
    ("globe", "Globe"),
    ("easel", "Easel"),
    ("statue", "Heron statue"),
    ("snowman", "Snowman"),
    ("xmas", "Festive tree"),
    ("rug", "Round rug"),
    ("carpet", "Long rug"),
    ("stripes", "Striped rug"),
    ("clock", "Clock"),
    ("picture", "Picture"),
    ("wallshelf", "Wall shelf"),
    ("bunting", "Bunting"),
    ("lights", "String lights"),
    ("neon", "Glowing heart"),
    ("surfboard", "Surfboard"),
];
/// The parts of a room with a list of their own, and those that take a colour.
const SURFACES: &[(&str, List)] = &[("wall", WALLS), ("floor", FLOORS), ("view", VIEWS)];
const PAINTS: &[&str] = &["wallColor", "floorColor", "wood", "cloth", "accent"];

fn known(list: List, value: &Value) -> Option<&str> {
    value.as_str().filter(|v| list.iter().any(|(key, _)| key == v))
}

/// A name from the list, or any `#rrggbb` but gold and violet, which become their nearest neighbours.
fn color(value: &Value) -> Option<String> {
    let value = value.as_str()?.trim();
    if COLORS.contains(&value) {
        return Some(value.to_string());
    }
    own_color(value)
}

/// A desk, the team's table or the mat where agents wait: they can move, and nothing else about them is kept.
fn is_core(id: &str) -> bool {
    matches!(id, "table" | "mat") || id.strip_prefix("desk").is_some_and(|n| n.len() < 3 && !(n.len() > 1 && n.starts_with('0')) && n.parse::<u8>().is_ok_and(|n| n < 12))
}

/// Where a piece stands, with the numbers held inside the largest room there is.
fn place(from: &Value) -> Option<Map<String, Value>> {
    let number = |key: &str, low: f64, high: f64| from[key].as_f64().map(|v| v.clamp(low, high));
    let mut at = Map::new();
    at.insert("x".into(), json!(number("x", -7.0, 7.0)?));
    at.insert("z".into(), json!(number("z", -9.0, 12.0)?));
    at.insert("turn".into(), json!(from["turn"].as_f64().unwrap_or(0.0).round().rem_euclid(4.0) as u8));
    if from["end"] == "front" {
        at.insert("end".into(), json!("front"));
    }
    Some(at)
}

fn thing(from: &Value) -> Option<Value> {
    let kind = known(KINDS, &from["kind"])?;
    let mut one = place(from)?;
    one.insert("kind".into(), json!(kind));
    if let Some(id) = from["id"].as_str().filter(|id| id.len() < 6 && id.strip_prefix('t').is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))) {
        one.insert("id".into(), json!(id));
    }
    if let Some(wall @ ("left" | "back")) = from["wall"].as_str() {
        one.insert("wall".into(), json!(wall));
    }
    if let Some(y) = from["y"].as_f64() {
        one.insert("y".into(), json!(y.clamp(0.4, 2.7)));
    }
    if let Some(color) = color(&from["color"]) {
        one.insert("color".into(), json!(color));
    }
    if let Some(size) = from["size"].as_f64().filter(|s| SIZES.contains(s)) {
        one.insert("size".into(), json!(size));
    }
    if let Some(art) = known(ARTS, &from["art"]) {
        one.insert("art".into(), json!(art));
    }
    Some(Value::Object(one))
}

/// A plan as it is kept: only what can be drawn. A plan without a style that exists is refused, and so is one with
/// too much in it; a part this version does not know is left out, so a newer app can talk to an older Heron.
pub fn checked(raw: &Value) -> Result<Value> {
    let Some(style) = known(STYLES, &raw["style"]) else { bail!("Say which room style.") };
    let mut plan = Map::from_iter([("style".to_string(), json!(style))]);
    if raw["big"] == true {
        plan.insert("big".into(), json!(true));
    }
    for (part, list) in SURFACES {
        if let Some(value) = known(list, &raw[*part]) {
            plan.insert((*part).into(), json!(value));
        }
    }
    for part in PAINTS {
        if let Some(value) = color(&raw[*part]) {
            plan.insert((*part).into(), json!(value));
        }
    }
    if let Some(moved) = raw["moved"].as_object() {
        let moved: Map<String, Value> = moved.iter().filter(|(id, _)| is_core(id)).filter_map(|(id, at)| Some((id.clone(), Value::Object(place(at)?)))).collect();
        if !moved.is_empty() {
            plan.insert("moved".into(), Value::Object(moved));
        }
    }
    if let Some(things) = raw["things"].as_array() {
        if things.len() > MOST {
            bail!("The office is full: it can hold {MOST} things.");
        }
        plan.insert("things".into(), things.iter().filter_map(thing).collect());
    }
    Ok(Value::Object(plan))
}

/// The owner's room, or the first one.
pub fn load(store: &Store) -> Value {
    store.kv_get(KEY).and_then(|raw| serde_json::from_str(&raw).ok()).and_then(|raw| checked(&raw).ok()).unwrap_or_else(|| json!({"style": STYLES[0].0}))
}

pub fn save(store: &Store, plan: &Value) -> Result<Value> {
    let plan = checked(plan)?;
    store.kv_set(KEY, &plan.to_string())?;
    Ok(plan)
}

/// Change to another style. What the owner arranged stays where it is; the walls, floor, colours and view are the
/// new style's.
pub fn set_style(store: &Store, style: &str) -> Result<Value> {
    let (now, mut next) = (load(store), json!({"style": style}));
    for kept in ["big", "moved", "things"] {
        if let Some(value) = now.get(kept) {
            next[kept] = value.clone();
        }
    }
    save(store, &next)
}

/// A change made from the owner's words. Nothing is saved.
pub struct Described {
    /// Only choices from the lists above, or null when there was nothing to change. `HeronRoom.apply` carries it out.
    pub change: Value,
    /// What could not be done, in a sentence for the owner. Empty when everything could.
    pub note: String,
    pub usage: Usage,
}

fn prompt(now: &Value, words: &str) -> String {
    let named = |list: List| list.iter().map(|(key, name)| if key.eq_ignore_ascii_case(name) { (*key).to_string() } else { format!("{key} ({name})") }).collect::<Vec<_>>().join(", ");
    let mut looks = now.clone();
    let mut inside: Vec<String> = vec![];
    if let Some(plan) = looks.as_object_mut() {
        plan.remove("moved");
        for thing in plan.remove("things").iter().filter_map(Value::as_array).flatten() {
            let kind = thing["kind"].as_str().unwrap_or_default();
            inside.push(thing["color"].as_str().map_or_else(|| kind.to_string(), |c| format!("{kind} in {c}")));
        }
    }
    let inside = if now["things"].is_array() { format!("Furniture in it: {}.", if inside.is_empty() { "none".into() } else { inside.join(", ") }) } else { "It has the furniture that comes with its style.".into() };
    format!(
        "You decorate a small 3D office. Turn the owner's wish into choices from these lists.\n\n\
         style: {}\nwall: {}\nfloor: {}\nview, outside the windows: {}\nfurniture: {}\npictures (art): {}\ncolours: {}\n\n\
         A style is a whole room with its own walls, floor, colours, view and furniture. wallColor and floorColor are self-explanatory; wood is the colour of desks and tables, \
         cloth of chairs and sofas, accent of lampshades, pots and cushions. A colour can also be any \"#rrggbb\". Desks, the team's table, its board and the spot where agents wait always stay.\n\n\
         The room now: {looks}\n{inside}\n\n\
         The owner says:\n{words}\n\n\
         Reply with one JSON object and nothing else: {{\"change\": {{…}}, \"note\": \"\"}}. Put in \"change\" only what the wish asks for or clearly implies, with any of these keys:\n\
         \"style\", \"wall\", \"wallColor\", \"floor\", \"floorColor\", \"wood\", \"cloth\", \"accent\", \"view\"; \"big\": true or false for a bigger or regular room; \
         \"furniture\": true to also swap the furniture for the style's; \"empty\": true to take all furniture out; \
         \"add\": [{{\"kind\": \"plant\", \"count\": 2, \"color\": \"rose\", \"art\": \"lake\"}}] (colour, art and count are optional, up to {AT_ONCE} each); \
         \"remove\": [\"rug\"] (every one of that kind); \"paint\": [{{\"kind\": \"sofa\", \"color\": \"brick\"}}] for furniture that is already there.\n\
         The app finds the places, so you cannot say where something goes. For a thing that is not in the lists, choose what comes nearest, and say so in the note. \
         The note is one short, plain sentence to the owner, in the language they used, about what could not be done as asked. Leave it empty when everything could.",
        named(STYLES),
        named(WALLS),
        named(FLOORS),
        named(VIEWS),
        named(KINDS),
        named(ARTS),
        COLORS.join(", ")
    )
}

/// Ask the model for a change to the room `now` that fits `words`.
pub async fn describe(llm: &dyn Llm, model: &str, now: &Value, words: &str) -> Result<Described> {
    let req = ChatRequest { messages: vec![Message::user(prompt(now, words))], tools: vec![], model: Some(model.to_string()), max_tokens: Some(2000) };
    let reply = llm.chat(req, &|_| {}).await?;
    let Some((change, note)) = read(reply.message.text()) else { bail!("The model did not answer with a change. Try again, or say it another way.") };
    Ok(Described { change, note, usage: reply.usage })
}

/// The model's answer, checked part by part: whatever it made up is left out.
fn read(reply: &str) -> Option<(Value, String)> {
    let (from, to) = (reply.find('{')?, reply.rfind('}')?);
    let answer: Value = serde_json::from_str(reply.get(from..=to)?).ok()?;
    let wanted = answer.get("change")?;
    if !wanted.is_object() && !wanted.is_null() {
        return None;
    }
    let (mut change, mut missed) = (Map::new(), vec![]);
    let given = |key: &str| Some(&wanted[key]).filter(|v| !v.is_null());
    for (part, list) in [("style", STYLES)].iter().chain(SURFACES) {
        match given(part).map(|v| known(list, v)) {
            Some(Some(value)) => _ = change.insert((*part).into(), json!(value)),
            Some(None) => missed.push((*part).to_string()),
            None => {}
        }
    }
    for part in PAINTS {
        match given(part).map(color) {
            Some(Some(value)) => _ = change.insert((*part).into(), json!(value)),
            Some(None) => missed.push((*part).to_string()),
            None => {}
        }
    }
    for part in ["big", "furniture", "empty"] {
        if let Some(yes) = wanted[part].as_bool() {
            change.insert(part.into(), json!(yes));
        }
    }
    let rows = |key: &str| wanted[key].as_array().map(Vec::as_slice).unwrap_or_default().iter().take(MOST);
    let (mut add, mut remove, mut paint) = (vec![], vec![], vec![]);
    let mut kind = |value: &Value| {
        let found = known(KINDS, value).map(str::to_string);
        if found.is_none() {
            missed.push(crate::util::preview(value.as_str().unwrap_or("something"), 30));
        }
        found
    };
    for row in rows("add") {
        let Some(kind) = kind(if row.is_string() { row } else { &row["kind"] }) else { continue };
        let mut one = Map::from_iter([("kind".to_string(), json!(kind)), ("count".to_string(), json!(row["count"].as_u64().unwrap_or(1).clamp(1, AT_ONCE)))]);
        if let Some(color) = color(&row["color"]) {
            one.insert("color".into(), json!(color));
        }
        if let Some(art) = known(ARTS, &row["art"]) {
            one.insert("art".into(), json!(art));
        }
        add.push(Value::Object(one));
    }
    remove.extend(rows("remove").filter_map(&mut kind));
    for row in rows("paint") {
        if let (Some(kind), Some(color)) = (kind(&row["kind"]), color(&row["color"])) {
            paint.push(json!({"kind": kind, "color": color}));
        }
    }
    for (key, list) in [("add", json!(add)), ("remove", json!(remove)), ("paint", json!(paint))] {
        if list.as_array().is_some_and(|l| !l.is_empty()) {
            change.insert(key.into(), list);
        }
    }
    let mut note = crate::util::preview(answer["note"].as_str().unwrap_or("").trim(), 240);
    if note.is_empty() && !missed.is_empty() {
        note = format!("Heron could not do this part: {}.", missed.join(", "));
    }
    Some((if change.is_empty() { Value::Null } else { Value::Object(change) }, note))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ROOM: &str = include_str!("../shared/HeronAvatar/Characters/room.js");

    /// The keys and names of `const NAME = { key: 'Name', … }` in room.js.
    fn listed(name: &str) -> Vec<(String, String)> {
        let start = ROOM.find(&format!("{name} = {{")).unwrap_or_else(|| panic!("{name}")) + name.len() + 4;
        let body = &ROOM[start..start + ROOM[start..].find('}').unwrap()];
        body.split(", ").map(|pair| pair.trim().split_once(": ").map(|(k, v)| (k.to_string(), v.trim().trim_matches('\'').to_string())).unwrap()).collect()
    }

    #[test]
    fn the_room_script_offers_exactly_these_choices() {
        let own = |list: List| list.iter().map(|(k, n)| (k.to_string(), n.to_string())).collect::<Vec<_>>();
        for (name, list) in [("WALLS", WALLS), ("FLOORS", FLOORS), ("VIEWS", VIEWS), ("ARTS", ARTS)] {
            assert_eq!(listed(name), own(list), "{name}");
        }
        assert_eq!(listed("COLORS").into_iter().map(|(k, _)| k).collect::<Vec<_>>(), COLORS);
        // One line each: `    sofa: { name: 'Sofa', group: 'Sit', …` and `    cabin: { name: 'Cabin', wall: …`.
        let named = |next: &str| -> Vec<(String, String)> {
            ROOM.lines()
                .filter_map(|l| l.strip_prefix("    ")?.split_once(": { name: '"))
                .filter_map(|(key, rest)| rest.split_once("', ").filter(|(_, more)| more.starts_with(next)).map(|(name, _)| (key.to_string(), name.to_string())))
                .collect()
        };
        assert_eq!(named("group: "), own(KINDS));
        assert_eq!(named("wall: "), own(STYLES));
        assert!(ROOM.contains("SIZES = [0.8, 1, 1.25], MOST = 40;"));
        assert!(ROOM.contains("PAINTS = ['wallColor', 'floorColor', 'wood', 'cloth', 'accent'];"));
    }

    #[test]
    fn a_plan_keeps_only_what_can_be_drawn() {
        let plan = checked(&json!({"style": "cabin", "big": true, "wall": "lava", "floor": "grass", "wallColor": "#E3A81C", "wood": "red; }", "admin": true,
            "moved": {"desk3": {"x": 99, "z": 1.0, "turn": 5}, "desk12": {"x": 0, "z": 0}, "desk03": {"x": 0, "z": 0}, "mat": {"x": 1}, "sofa": {"x": 1, "z": 1}},
            "things": [{"id": "t1", "kind": "sofa", "x": 1, "z": 2, "end": "front", "turn": -1, "color": "rose", "size": 3, "note": "x"}, {"kind": "throne", "x": 0, "z": 0}, {"id": "t1x", "kind": "picture", "x": 0, "z": 0, "wall": "roof", "y": 9, "art": "lake", "size": 0.8}]}))
        .unwrap();
        assert_eq!(
            plan,
            json!({"style": "cabin", "big": true, "floor": "grass", "wallColor": "#e3cc1c", "moved": {"desk3": {"x": 7.0, "z": 1.0, "turn": 1}},
                "things": [{"id": "t1", "kind": "sofa", "x": 1.0, "z": 2.0, "end": "front", "turn": 3, "color": "rose"}, {"kind": "picture", "x": 0.0, "z": 0.0, "turn": 0, "y": 2.7, "art": "lake", "size": 0.8}]})
        );
        assert_eq!(checked(&plan).unwrap(), plan);
        for bad in [json!(null), json!("cabin"), json!({}), json!({"style": "castle"}), json!({"style": 3}), json!({"style": "cabin", "things": vec![json!({}); 41]})] {
            assert!(checked(&bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn a_new_style_keeps_what_the_owner_arranged() {
        let store = Store::in_memory().unwrap();
        assert_eq!(load(&store), json!({"style": "lakeside"}));
        assert_eq!(set_style(&store, "space").unwrap(), json!({"style": "space"}));
        let sofa = json!({"id": "t1", "kind": "sofa", "x": 1.0, "z": 2.0, "turn": 0});
        save(&store, &json!({"style": "cabin", "wallColor": "rose", "things": [sofa], "moved": {"mat": {"x": 1.0, "z": 2.0}}})).unwrap();
        assert_eq!(set_style(&store, "seaside").unwrap(), json!({"style": "seaside", "things": [sofa], "moved": {"mat": {"x": 1.0, "z": 2.0, "turn": 0}}}));
        assert!(set_style(&store, "castle").is_err());
        assert_eq!(load(&store)["style"], "seaside");
        store.kv_set(KEY, "{broken").unwrap();
        assert_eq!(load(&store), json!({"style": "lakeside"}));
    }

    #[test]
    fn only_choices_from_the_lists_are_taken_from_the_models_answer() {
        let (change, note) = read(
            "Here you go:\n```json\n{\"change\": {\"style\": \"castle\", \"wall\": \"brick\", \"wallColor\": \"#8E78C8\", \"big\": \"yes\", \"empty\": false, \"add\": [{\"kind\": \"plant\", \"count\": 900, \"color\": \"red\"}, \"lamp\", {\"kind\": \"throne\"}, {\"kind\": \"picture\", \"art\": \"lake\", \"x\": 4}], \"remove\": [\"rug\", 7], \"paint\": [{\"kind\": \"sofa\", \"color\": \"brick\"}, {\"kind\": \"sofa\"}], \"admin\": 1}, \"note\": \"\"}\n```",
        )
        .unwrap();
        assert_eq!(
            change,
            json!({"wall": "brick", "wallColor": "#c878c3", "empty": false, "add": [{"kind": "plant", "count": 6}, {"kind": "lamp", "count": 1}, {"kind": "picture", "count": 1, "art": "lake"}], "remove": ["rug"], "paint": [{"kind": "sofa", "color": "brick"}]})
        );
        assert_eq!(note, "Heron could not do this part: style, throne, something.");
        assert_eq!(read(r#"{"change": {}, "note": "There is no swimming pool."}"#).unwrap(), (Value::Null, "There is no swimming pool.".into()));
        assert_eq!(read(r#"{"change": null, "note": ""}"#).unwrap().0, Value::Null);
        for nothing in ["", "No.", "} {", r#"{"change": "cabin"}"#, r#"{"note": "x"}"#] {
            assert!(read(nothing).is_none(), "{nothing}");
        }
    }

    #[test]
    fn the_model_is_told_what_is_in_the_room() {
        let text = prompt(&json!({"style": "cabin", "moved": {"mat": {"x": 1}}, "things": [{"kind": "sofa", "color": "rose", "x": 1}, {"kind": "rug"}]}), "more plants");
        assert!(text.contains("Furniture in it: sofa in rose, rug.") && text.contains(r#"The room now: {"style":"cabin"}"#) && text.contains("more plants") && text.contains("lowtable (Low table)"));
        assert!(prompt(&json!({"style": "cabin"}), "x").contains("furniture that comes with its style"));
    }
}
