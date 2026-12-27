//! Small talk: what free agents say to each other in the office.
//!
//! Every line is written here, so talking costs nothing and no model is called. It reads as small talk
//! and never as work: only free agents chat, and the one number a line can hold is a real count. Who
//! talks, where and about what follows from the time, so every open office shows the same talk.

use crate::lake::{capital, count, Season};
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};

/// A new talk can begin this often. One time in three the office stays quiet.
const SLOT: i64 = 75;
/// Too late in its time to walk over and say both lines.
const TOO_LATE: i64 = 25;

fn key(agent: &str) -> String {
    format!("manner:{agent}")
}

/// How an agent makes small talk. It changes nothing about how the agent works or answers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Manner {
    Cheerful,
    Dry,
    Calm,
    Curious,
    Careful,
}

impl Manner {
    pub const ALL: [Manner; 5] = [Manner::Cheerful, Manner::Dry, Manner::Calm, Manner::Curious, Manner::Careful];

    /// The first manner of an agent: the one its own personality names, or one worked out from its id.
    fn first(id: &str, personality: &str) -> Manner {
        const WORDS: [(Manner, &[&str]); 5] = [
            (Manner::Curious, &["curious", "digging", "explor"]),
            (Manner::Careful, &["careful", "sceptical", "skeptical", "cautious", "exact", "precise"]),
            (Manner::Calm, &["calm", "patient", "gentle", "quiet"]),
            (Manner::Cheerful, &["cheer", "warm", "friendly", "humour", "humor", "playful", "upbeat"]),
            (Manner::Dry, &["dry", "direct", "blunt", "sarcastic", "practical"]),
        ];
        let text = personality.to_lowercase();
        let named = WORDS.iter().filter_map(|(manner, words)| words.iter().filter_map(|w| text.find(w)).min().map(|at| (at, *manner))).min_by_key(|(at, _)| *at);
        named.map(|(_, manner)| manner).unwrap_or_else(|| Manner::ALL[mix(id.bytes().fold(7, |h, b| mix(h ^ u64::from(b)))) as usize % 5])
    }
}

/// The manner the owner chose, or the first one.
pub fn manner(store: &Store, id: &str, personality: &str) -> Manner {
    let chosen = store.kv_get(&key(id)).and_then(|m| serde_json::from_str(&m).ok());
    chosen.unwrap_or_else(|| if id == "heron" { Manner::Cheerful } else { Manner::first(id, personality) })
}

pub fn set_manner(store: &Store, id: &str, manner: Manner) -> Result<()> {
    store.kv_set(&key(id), &serde_json::to_string(&manner)?)
}

/// An agent that was removed leaves nothing behind.
pub fn forget(store: &Store, id: &str) -> Result<()> {
    store.kv_delete(&key(id))
}

/// A free agent.
#[derive(Debug, Clone)]
pub struct Free {
    pub id: String,
    pub name: String,
    pub manner: Manner,
    /// Jobs it finished today.
    pub today: usize,
    /// The title of a level it reached today.
    pub risen: Option<&'static str>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Line {
    pub agent: String,
    pub says: String,
}

/// Two agents, a place to stand, and one line each. An office shows a talk once, by its id.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Talk {
    pub id: i64,
    /// `coffee`, `pond` or `lounge`.
    pub place: &'static str,
    pub lines: [Line; 2],
}

/// What a talk is about: one opening and one answer for each manner, in the order of [`Manner::ALL`].
/// `{me}` is the first speaker and `{you}` the second.
struct Topic {
    place: &'static str,
    open: [&'static str; 5],
    reply: [&'static str; 5],
}

const COFFEE: Topic = Topic {
    place: "coffee",
    open: ["Coffee! Best part of any break.", "This coffee tastes like a meeting.", "I like how quiet it is by the coffee.", "Who invented the second cup?", "Mind the cup, it's hot."],
    reply: ["Pour me one too, {me}!", "I'm a bot. I just hold the cup.", "No hurry. It will still be warm.", "What happens if we add cocoa?", "I brought a coaster."],
};
const BISCUITS: Topic = Topic {
    place: "coffee",
    open: ["Someone left biscuits! Today is a good day.", "Biscuits. My one weakness, if I could eat.", "One biscuit, slowly. That is the way.", "Is a biscuit a small cake or a sweet cracker?", "I'd check the date on those biscuits."],
    reply: ["Save me the broken one, {me}!", "I'll look at them with you.", "There are enough for everyone.", "Let's find out. For science.", "Fresh. I asked."],
};
const POND: Topic = Topic {
    place: "pond",
    open: ["The fish waved at me. Really!", "That fish has done nothing all day. Respect.", "I could watch these ripples for hours.", "Do fish know it is called a pond?", "Not too close to the edge, {you}."],
    reply: ["Wave back, {me}, quick!", "It has better hours than we do.", "Then let's watch a little longer.", "Let me ask one.", "I'll stand right here, thank you."],
};
const PLANTS: Topic = Topic {
    place: "lounge",
    open: ["Look, the plant has a new leaf!", "The plant and I have an understanding. We don't talk.", "The plant looks happy there by the light.", "Do plants like music, or do they put up with it?", "I turned the plant a little, so it grows straight."],
    reply: ["Let's give it a name!", "It's the best listener in the room.", "It takes its time. Good for it.", "What if we hum to it?", "And I'll watch the watering."],
};
const COUNT: Topic = Topic {
    place: "lounge",
    open: ["{n} finished today, and I still have energy!", "{n} done today. Hold your applause.", "{n} finished today. A nice, even day.", "{n} finished today. Is that a pattern?", "{n} finished today. I kept count."],
    reply: ["High five, {me}!", "I was clapping on the inside.", "Well done. Sit down for a bit.", "Which one did you like best?", "Counting is half the fun."],
};
const SEASON: Topic = Topic {
    place: "pond",
    open: ["{season} on the lake! Look at that tree!", "{season} again. Nobody asked me.", "{season} suits the lake.", "Where do the ducks go after this season?", "{season}. I packed for all of it."],
    reply: ["Let's go and look!", "I liked the last one. It was shorter.", "Every season does, if you let it.", "I have a theory about that tree.", "Good. I only packed twice."],
};
const RISEN: Topic = Topic {
    place: "coffee",
    open: ["Guess who is {title} now!", "I'm {title} now. The pay is the same.", "They say I'm {title} now. It feels right.", "What does {title} do on weekends?", "I'm {title} now. I still ask first, of course."],
    reply: ["I knew it! Look at you!", "Do I have to bow?", "You earned that one, {me}.", "What comes after that?", "Congratulations. Mind the stairs."],
};

fn mix(x: u64) -> u64 {
    let x = (x ^ (x >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    let x = (x ^ (x >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    x ^ (x >> 31)
}

fn with_article(title: &str) -> String {
    let title = title.to_lowercase();
    format!("{} {title}", if title.starts_with(['a', 'e', 'i', 'o', 'u']) { "an" } else { "a" })
}

/// The talk going on now, if there is one.
pub fn talk(free: &[Free], season: Season, now: i64) -> Option<Talk> {
    let id = now.div_euclid(SLOT);
    let mut seed = mix((id as u64).wrapping_add(0x9e37_79b9_7f4a_7c15));
    let mut pick = |n: usize| {
        seed = mix(seed.wrapping_add(0x9e37_79b9_7f4a_7c15));
        (seed % n as u64) as usize
    };
    if free.len() < 2 || now.rem_euclid(SLOT) > SLOT - TOO_LATE || pick(3) == 0 {
        return None;
    }
    let first = pick(free.len());
    let second = (first + 1 + pick(free.len() - 1)) % free.len();
    let (me, you) = (&free[first], &free[second]);
    let mut topics = vec![&COFFEE, &POND, &PLANTS, &BISCUITS, &SEASON];
    if me.today > 0 {
        topics.push(&COUNT);
    }
    if me.risen.is_some() {
        topics.extend([&RISEN, &RISEN]);
    }
    let topic = topics[pick(topics.len())];
    // Names go in last, so nothing in a name is read as a place to fill.
    let fill = |line: &str| {
        let line = line.replace("{n}", &capital(&count(me.today))).replace("{season}", season.name()).replace("{title}", &with_article(me.risen.unwrap_or_default()));
        if line.contains("{me}") { line.replace("{me}", &me.name) } else { line.replace("{you}", &you.name) }
    };
    let line = |who: &Free, lines: &[&str; 5]| Line { agent: who.id.clone(), says: fill(lines[who.manner as usize]) };
    Some(Talk { id, place: topic.place, lines: [line(me, &topic.open), line(you, &topic.reply)] })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn free(id: &str, manner: Manner) -> Free {
        Free { id: id.into(), name: capital(id), manner, today: 0, risen: None }
    }

    /// Every talk of a long day.
    fn day(free: &[Free]) -> Vec<Talk> {
        (0..2000).filter_map(|i| talk(free, Season::Autumn, i * SLOT)).collect()
    }

    #[test]
    fn two_different_free_agents_talk_and_every_place_is_filled() {
        let mut bots = vec![free("mango", Manner::Dry), free("willow", Manner::Calm), free("heron", Manner::Cheerful), free("pip", Manner::Curious), free("moss", Manner::Careful)];
        bots[0].today = 3;
        bots[1].risen = Some("Inbox regular");
        let talks = day(&bots);
        assert!((1200..1500).contains(&talks.len()), "one time in three is quiet: {}", talks.len());
        assert!(talks.iter().all(|t| t.lines[0].agent != t.lines[1].agent));
        assert!(talks.iter().flat_map(|t| &t.lines).all(|l| !l.says.contains(['{', '}'])));
        assert!(talks.iter().any(|t| t.lines[0].says == "Three done today. Hold your applause."));
        assert!(talks.iter().any(|t| t.lines[0].says == "They say I'm an inbox regular now. It feels right."));
        assert!(bots.iter().all(|b| talks.iter().any(|t| t.lines[0].agent == b.id) && talks.iter().any(|t| t.lines[1].agent == b.id)));
    }

    /// A number or a level is only spoken of when it is there.
    #[test]
    fn nobody_boasts_about_nothing() {
        let talks = day(&[free("mango", Manner::Dry), free("willow", Manner::Calm)]);
        assert!(talks.iter().all(|t| ![COUNT.reply[1], COUNT.reply[2], RISEN.reply[1], "You earned that one, Mango."].contains(&t.lines[1].says.as_str())));
    }

    #[test]
    fn a_talk_stays_the_same_until_it_is_too_late_to_join() {
        let bots = [free("mango", Manner::Dry), free("willow", Manner::Calm)];
        let id = (0..).find(|i| talk(&bots, Season::Dry, i * SLOT).is_some()).unwrap();
        let first = talk(&bots, Season::Dry, id * SLOT);
        assert_eq!(talk(&bots, Season::Dry, id * SLOT + 40), first);
        assert_eq!(talk(&bots, Season::Dry, id * SLOT + SLOT - 5), None);
        assert_eq!(talk(&bots[..1], Season::Dry, id * SLOT), None);
    }

    #[test]
    fn a_manner_follows_the_personality_until_the_owner_picks_one() {
        let store = Store::in_memory().unwrap();
        for starter in &crate::agents::STARTERS {
            let expected = match starter.id {
                "planner" | "orchestrator" => Manner::Calm,
                "builder" => Manner::Dry,
                "reviewer" | "trader" | "finance" => Manner::Careful,
                "researcher" => Manner::Curious,
                _ => Manner::Cheerful,
            };
            assert_eq!(manner(&store, "x", starter.personality), expected, "{}", starter.id);
        }
        assert_eq!(manner(&store, "mango", ""), manner(&store, "mango", ""));
        set_manner(&store, "mango", Manner::Dry).unwrap();
        assert_eq!(manner(&store, "mango", "Calm"), Manner::Dry);
        forget(&store, "mango").unwrap();
        assert_eq!(manner(&store, "mango", "Calm"), Manner::Calm);
    }
}
