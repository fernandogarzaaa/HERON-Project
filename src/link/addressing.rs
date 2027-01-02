//! What Heron said out loud, kept so it can tell its own voice from the owner's. After each
//! sentence, whatever engine spoke it, the Mac app reports it to `POST /api/voice/played`. The core
//! keeps the last [`KEEP`] sentences, in memory only: nothing here reaches `heron.db`, a log or the
//! audit trail. The echo drop for hands-free transcripts reads them (a transcript that matches one
//! of them is Heron's own speech coming back through the microphone).
//!
//! It also decides what a hands-free transcript is before any trust check: a stop command, Heron's
//! own echo, speech meant for someone else, or a line for the agent ([`screen`]). It is pure, so the
//! rules sit under `cargo test` and in one place; Swift only posts what it heard.

use super::verdict::{Source, UtteranceInput};
use crate::wake;
use std::collections::VecDeque;
use std::sync::Mutex;

/// A hands-free transcript that starts within this long after Heron went quiet needs no name.
pub const FOLLOW_UP_MS: i64 = 8_000;

/// A transcript is Heron's echo when at least this share of its words, in percent, appear in the
/// last sentences it said. A transcript contained in one of them is the 100% case.
pub const ECHO_SHARE_PERCENT: usize = 80;

/// How long after a sentence its echo may still start: the room, wireless speakers and the microphone
/// each add a little. Speech that starts later is someone answering.
pub const ECHO_TAIL_MS: i64 = 500;

/// How many spoken sentences are kept.
pub const KEEP: usize = 3;

/// The longest sentence the played route takes; the speak route takes no more text than this.
pub const MAX_PLAYED_CHARS: usize = 2_000;

/// One sentence Heron said, and when, on the host clock ([`super::clock`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Played {
    pub text: String,
    pub start_ms: i64,
    pub end_ms: i64,
}

/// The last [`KEEP`] sentences Heron said, oldest first.
#[derive(Debug, Default)]
pub struct PlayedStore {
    sentences: Mutex<VecDeque<Played>>,
}

impl PlayedStore {
    /// Check and read a `POST /api/voice/played` body. The error is the message for a 400.
    pub fn parse(body: &serde_json::Value) -> std::result::Result<Played, String> {
        #[derive(serde::Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Wire {
            text: String,
            start_ms: i64,
            end_ms: i64,
        }
        let wire: Wire = serde_json::from_value(body.clone()).map_err(|e| format!("malformed played report: {e}"))?;
        let text = wire.text.trim().to_string();
        if text.is_empty() {
            return Err("text is empty".into());
        }
        if text.chars().count() > MAX_PLAYED_CHARS {
            return Err(format!("text is over {MAX_PLAYED_CHARS} characters"));
        }
        if wire.end_ms < wire.start_ms {
            return Err("the sentence ends before it starts".into());
        }
        Ok(Played { text, start_ms: wire.start_ms, end_ms: wire.end_ms })
    }

    /// Keep `played`, dropping the oldest once there are more than [`KEEP`].
    pub fn record(&self, played: Played) {
        let mut sentences = self.sentences.lock().unwrap_or_else(|p| p.into_inner());
        sentences.push_back(played);
        while sentences.len() > KEEP {
            sentences.pop_front();
        }
    }

    /// The kept sentences, oldest first.
    pub fn last(&self) -> Vec<Played> {
        self.sentences.lock().unwrap_or_else(|p| p.into_inner()).iter().cloned().collect()
    }

    /// When Heron last went quiet, on the host clock. `None` before it has said anything.
    pub fn last_end_ms(&self) -> Option<i64> {
        self.sentences.lock().unwrap_or_else(|p| p.into_inner()).iter().map(|p| p.end_ms).max()
    }
}

/// A spoken command that quiets Heron.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stop {
    /// "stop", "quiet", "be quiet": playback stops.
    Stop,
    /// "not now": playback stops and spoken alerts are muted for an hour.
    NotNow,
}

impl Stop {
    pub fn as_str(self) -> &'static str {
        match self {
            Stop::Stop => "stop",
            Stop::NotNow => "not_now",
        }
    }

    /// Whether the command also mutes spoken alerts.
    pub fn mutes(self) -> bool {
        self == Stop::NotNow
    }

    fn parse(plain: &str) -> Option<Stop> {
        match plain {
            "stop" | "quiet" | "be quiet" => Some(Stop::Stop),
            "not now" => Some(Stop::NotNow),
            _ => None,
        }
    }
}

/// What speech recognition writes when someone says "Heron": Karen most of all. Measured with Apple's
/// on-device recognizer and synthetic voices, plus the other spellings of the same sounds.
const HEARD_FOR_HERON: [&str; 15] = ["karen", "karin", "caren", "aaron", "aron", "arron", "erin", "helen", "halen", "herron", "harron", "heren", "haron", "faron", "hairon"];

/// The shortest name that may be one letter off. Shorter ones are too close to ordinary words.
const NEAR_NAME_CHARS: usize = 5;

/// Whether a recognizer could have written `word` for `name`. Both are single lowercase words.
fn sounds_like(word: &str, name: &str) -> bool {
    if name == "heron" {
        return HEARD_FOR_HERON.contains(&word);
    }
    let (word, name): (Vec<char>, Vec<char>) = (word.chars().collect(), name.chars().collect());
    word.len() >= NEAR_NAME_CHARS && name.len() >= NEAR_NAME_CHARS && word != name && word[0] == name[0] && one_letter_apart(&word, &name)
}

/// One letter is changed, added or left out.
fn one_letter_apart(a: &[char], b: &[char]) -> bool {
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    if long.len() - short.len() > 1 {
        return false;
    }
    let same = short.iter().zip(long).take_while(|(x, y)| x == y).count();
    let after = if short.len() == long.len() { same + 1 } else { same };
    short.get(after..) == long.get(same + 1..)
}

/// `text` with the name it most likely began with, when the recognizer misheard it: "Karen, what
/// time is it?" is "Heron, what time is it?". `None` when it does not start the way one calls
/// someone (a greeting before the name, or a pause after it) or could mean two of `names`.
///
/// A real Karen is called just the same way, so the caller asks only when nobody else is in view.
pub fn misheard_name(text: &str, names: &[String]) -> Option<String> {
    let greeted = ["hey", "hi", "ok", "okay"].iter().find_map(|w| wake::strip_prefix(w, text));
    let call = greeted.as_deref().unwrap_or(text);
    let (word, end) = wake::words(call).into_iter().next()?;
    let after = call[end..].trim_start();
    if greeted.is_none() && !after.is_empty() && !after.starts_with([',', ':', '?', '!', '.']) {
        return None;
    }
    let mut meant = names.iter().filter(|name| match wake::words(name).as_slice() {
        [(name, _)] => sounds_like(&word, name),
        _ => false,
    });
    let name = meant.next()?;
    if meant.any(|other| !other.eq_ignore_ascii_case(name)) {
        return None;
    }
    let rest = after.trim_start_matches(|c: char| !c.is_alphanumeric());
    Some(if rest.is_empty() { name.clone() } else { format!("{name}, {rest}") })
}

/// Why a hands-free transcript was dropped. Neither is stored, logged or sent to a model.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dropped {
    /// Heron's own voice coming back through the microphone.
    Echo,
    /// Not meant for the agent: no name, no follow-up window, or nothing after the name.
    Unaddressed,
}

/// What the core does with one spoken transcript before it asks who said it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Screened {
    /// A stop command. It needs no verdict: it only makes Heron quieter.
    Stop(Stop),
    Dropped(Dropped),
    /// Go on to the verdict with this text: the transcript, or what follows the agent's name.
    Forward(String),
}

/// The stop command `text` is, if it is one: exactly "stop", "not now", "quiet" or "be quiet", with
/// or without one of the agent's `names` before it ("Heron, stop").
pub fn stop_command(text: &str, names: &[String]) -> Option<Stop> {
    Stop::parse(&wake::plain(text)).or_else(|| names.iter().filter_map(|name| wake::strip_prefix(name, text)).find_map(|rest| Stop::parse(&wake::plain(&rest))))
}

/// Whether `text` is the `played` sentences coming back through the microphone: at least
/// [`ECHO_SHARE_PERCENT`] of its words appear in them, taken together, because one phrase can hold
/// several sentences in a row. Case, punctuation and spacing do not matter. A transcript with no
/// words is not an echo of anything.
pub fn is_echo(text: &str, played: &[Played]) -> bool {
    let heard: Vec<String> = wake::words(text).into_iter().map(|(word, _)| word).collect();
    if heard.is_empty() {
        return false;
    }
    let said: Vec<String> = played.iter().flat_map(|sentence| wake::words(&sentence.text)).map(|(word, _)| word).collect();
    heard.iter().filter(|word| said.contains(word)).count() * 100 >= heard.len() * ECHO_SHARE_PERCENT
}

/// Whether an utterance starting at `start_ms` follows Heron's playback, which ended at
/// `last_playback_end_ms`, within [`FOLLOW_UP_MS`]. One that began before the playback ended did
/// not follow it: it overlapped it, so it needs a name like any other.
fn follows_playback(start_ms: i64, last_playback_end_ms: Option<i64>) -> bool {
    last_playback_end_ms.is_some_and(|end| (0..=FOLLOW_UP_MS).contains(&start_ms.saturating_sub(end)))
}

/// Whether `heard` was said while `sentence` played, or right after it.
fn could_be_echo(heard: &super::verdict::Span, sentence: &Played) -> bool {
    heard.end >= sentence.start_ms && heard.start <= sentence.end_ms.saturating_add(ECHO_TAIL_MS)
}

/// Whether the microphone heard Heron itself: words over its voice, or the sentences it just said.
pub fn is_own_voice(input: &UtteranceInput, played: &[Played]) -> bool {
    let played: Vec<Played> = played.iter().filter(|sentence| could_be_echo(&input.utterance, sentence)).cloned().collect();
    input.overlaps_playback || is_echo(&input.text, &played)
}

/// Screen one spoken transcript. `names` are what may start it to address the agent (its name, its
/// call names, the configured wake phrase) and `played` is what Heron last said.
///
/// Both sources: a stop command is matched first, from any voice and during playback, and is exempt
/// from the echo drop. Hands-free (`desk`) transcripts then pass, in this order:
/// 1. the echo drop: anything that overlaps Heron's own voice, since the microphone hears both, and
///    what sounds like the sentences that played meanwhile or just before;
/// 2. addressing: kept only when it starts with one of `names`, and then only what follows the name
///    goes on, or when it starts within [`FOLLOW_UP_MS`] after Heron finished speaking and no other
///    app was playing sound.
///
/// Talk is deliberate, so a Talk turn is neither dropped as echo nor needs a name.
pub fn screen(input: &UtteranceInput, names: &[String], played: &[Played]) -> Screened {
    if let Some(stop) = stop_command(&input.text, names) {
        return Screened::Stop(stop);
    }
    if input.source != Source::Desk {
        return Screened::Forward(input.text.clone());
    }
    // Nothing but punctuation says nothing to anyone.
    if wake::words(&input.text).is_empty() {
        return Screened::Dropped(Dropped::Unaddressed);
    }
    if is_own_voice(input, played) {
        return Screened::Dropped(Dropped::Echo);
    }
    // Of the names that start it, the longest: "Heron two, hi" is for "Heron two", not "Heron".
    let named = names.iter().filter_map(|name| wake::strip_prefix(name, &input.text)).min_by_key(|rest| rest.len());
    match named {
        Some(rest) if rest.is_empty() => Screened::Dropped(Dropped::Unaddressed),
        Some(rest) => Screened::Forward(rest),
        None if !input.others_playing && follows_playback(input.utterance.start, input.last_playback_end_ms) => Screened::Forward(input.text.clone()),
        None => Screened::Dropped(Dropped::Unaddressed),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn said(n: i64) -> Played {
        Played { text: format!("sentence {n}"), start_ms: n * 1_000, end_ms: n * 1_000 + 800 }
    }

    #[test]
    fn the_store_keeps_only_the_last_three_sentences() {
        let store = PlayedStore::default();
        assert!(store.last().is_empty());
        assert_eq!(store.last_end_ms(), None);
        for n in 1..=2 {
            store.record(said(n));
        }
        assert_eq!(store.last(), [said(1), said(2)]);
        for n in 3..=5 {
            store.record(said(n));
        }
        assert_eq!(store.last(), [said(3), said(4), said(5)], "oldest first, oldest dropped");
        assert_eq!(store.last_end_ms(), Some(5_800));
    }

    #[test]
    fn a_played_report_is_checked() {
        let ok = json!({"text": "  Good morning.  ", "start_ms": 10, "end_ms": 900});
        assert_eq!(PlayedStore::parse(&ok).unwrap(), Played { text: "Good morning.".into(), start_ms: 10, end_ms: 900 });
        // An instant sentence is fine; a backwards one is not.
        assert!(PlayedStore::parse(&json!({"text": "x", "start_ms": 5, "end_ms": 5})).is_ok());
        for (bad, why) in [
            (json!({"text": "x", "start_ms": 9, "end_ms": 8}), "backwards"),
            (json!({"text": "   ", "start_ms": 1, "end_ms": 2}), "blank"),
            (json!({"text": "x".repeat(MAX_PLAYED_CHARS + 1), "start_ms": 1, "end_ms": 2}), "too long"),
            (json!({"start_ms": 1, "end_ms": 2}), "no text"),
            (json!({"text": "x", "end_ms": 2}), "no start"),
            (json!({"text": "x", "start_ms": "1", "end_ms": 2}), "start is not a number"),
            (json!({"text": "x", "start_ms": 1, "end_ms": 2, "extra": true}), "unknown field"),
            (json!("hello"), "not an object"),
        ] {
            assert!(PlayedStore::parse(&bad).is_err(), "{why}");
        }
        assert!(PlayedStore::parse(&json!({"text": "x".repeat(MAX_PLAYED_CHARS), "start_ms": 1, "end_ms": 2})).is_ok());
    }

    use super::super::verdict::tests::{passing, NOW};

    fn names() -> Vec<String> {
        vec!["Heron".into(), "Mango".into(), "heron".into()]
    }

    fn said_text(text: &str) -> Played {
        // While the turn of `passing` is spoken.
        let during = passing(Source::Desk).utterance;
        Played { text: text.into(), start_ms: during.start - 300, end_ms: during.end }
    }

    #[test]
    fn a_misheard_name_is_read_only_where_one_calls_someone() {
        let names: Vec<String> = ["Heron", "Heron", "Mango", "Atlas", "Ada"].map(String::from).into();
        for (text, meant) in [
            ("Karen, what time is it?", "Heron, what time is it?"),
            ("Aaron, stop.", "Heron, stop."),
            ("Hey Karen what's up", "Heron, what's up"),
            ("Helen?", "Heron"),
            ("Karen", "Heron"),
            ("Mengo, what's new?", "Mango, what's new?"),
            ("Atlass: open the notes", "Atlas, open the notes"),
        ] {
            assert_eq!(misheard_name(text, &names).as_deref(), Some(meant), "{text}");
        }
        for text in [
            "Karen said she would be late.",
            "Karen's car is outside.",
            "I told Karen, what time is it?",
            "Sharon, what time is it?",
            "Parents, what time is it?",
            "Tango, what's new?",
            "Eda, hello",
            "Heron, what time is it?",
            "Hey, what time is it?",
            "",
            "...",
        ] {
            assert_eq!(misheard_name(text, &names), None, "{text}");
        }
        // Two agents it could mean: neither is guessed.
        assert_eq!(misheard_name("Marra, hello", &["Marla".into(), "Marta".into()]), None);
    }

    #[test]
    fn an_answer_that_repeats_the_question_is_heard() {
        let start = passing(Source::Desk).utterance.start;
        let asked = |ended: i64| [Played { text: "Shall I send it now or later?".into(), start_ms: ended - 2_000, end_ms: ended }];
        for (ended_before, echo) in [(-1_000, true), (0, true), (ECHO_TAIL_MS, true), (ECHO_TAIL_MS + 1, false), (3_000, false), (FOLLOW_UP_MS, false)] {
            let ended = start - ended_before;
            let screened = screen(&heard("later", Source::Desk, Some(ended.min(start))), &names(), &asked(ended));
            assert_eq!(screened, if echo { Screened::Dropped(Dropped::Echo) } else { Screened::Forward("later".into()) }, "{ended_before} ms");
        }
        // Hours later the words mean nothing, so a name is all it takes.
        assert_eq!(screen(&desk("Heron, send it now"), &names(), &asked(start - 7_200_000)), Screened::Forward("send it now".into()));
        // What was said before Heron spoke is no echo of it.
        let before = [Played { text: "Send it later.".into(), start_ms: start + 60_000, end_ms: start + 61_000 }];
        assert_eq!(screen(&desk("Heron, send it"), &names(), &before), Screened::Forward("send it".into()));
    }

    /// A passing turn with `text` and `source`, and Heron's playback last ending at `last_end`.
    fn heard(text: &str, source: Source, last_end: Option<i64>) -> UtteranceInput {
        let mut input = passing(source);
        input.text = text.into();
        input.last_playback_end_ms = last_end;
        input
    }

    fn desk(text: &str) -> UtteranceInput {
        heard(text, Source::Desk, None)
    }

    #[test]
    fn stop_command_matches_during_playback() {
        // Heron is speaking, its last sentence is the very word, and nothing else is verified: it still stops.
        let played = [said_text("Stop."), said_text("Not now.")];
        for (words, stop) in [
            ("stop", Stop::Stop),
            ("Stop.", Stop::Stop),
            ("STOP!", Stop::Stop),
            ("quiet", Stop::Stop),
            ("Be quiet", Stop::Stop),
            ("be, quiet...", Stop::Stop),
            ("not now", Stop::NotNow),
            ("Not now!", Stop::NotNow),
            ("Heron, stop", Stop::Stop),
            ("heron stop.", Stop::Stop),
            ("Mango, not now", Stop::NotNow),
            ("Heron, be quiet", Stop::Stop),
        ] {
            for source in [Source::Desk, Source::Talk] {
                for speaking in [false, true] {
                    let mut input = heard(words, source, Some(NOW - 3_000 - 100));
                    input.heron_speaking = speaking;
                    input.evidence = None;
                    assert_eq!(screen(&input, &names(), &played), Screened::Stop(stop), "{words:?} {source:?} speaking={speaking}");
                }
            }
        }
        assert_eq!((Stop::Stop.as_str(), Stop::NotNow.as_str()), ("stop", "not_now"));
        assert!(Stop::NotNow.mutes() && !Stop::Stop.mutes(), "only not now mutes");
        // Only the whole utterance is a command.
        for words in ["stop it", "please stop", "don't stop", "not now please", "stopwatch", "quiet down", "stop stop", "Heron, stop that", "Heron and stop", "be", "not", "now", "stop, Heron"] {
            assert_eq!(stop_command(words, &names()), None, "{words:?}");
        }
        assert_eq!(stop_command("stop", &[]), Some(Stop::Stop), "no names needed");
        assert_eq!(stop_command("Heron, stop", &[]), None);
        // The longest name that starts the transcript is not required: any name followed by the command is enough.
        let two = vec!["Heron".to_string(), "Heron two".to_string()];
        assert_eq!(stop_command("Heron two, stop", &two), Some(Stop::Stop));
    }

    #[test]
    fn unaddressed_desk_transcript_is_dropped() {
        let dropped = Screened::Dropped(Dropped::Unaddressed);
        for words in ["what's on my calendar", "the weather is nice", "tell heron to wait", "heronimus", "heron's calendar", "...", "?!", "Heron", "Heron,", "mango."] {
            assert_eq!(screen(&desk(words), &names(), &[]), dropped, "{words:?}");
        }
        // Addressed: the name or the wake phrase, with the rest forwarded.
        for (words, rest) in [
            ("Heron, what's on my calendar after lunch?", "what's on my calendar after lunch?"),
            ("heron what's next", "what's next"),
            ("Mango: play something", "play something"),
            ("  HERON!  hi ", "hi"),
        ] {
            assert_eq!(screen(&desk(words), &names(), &[]), Screened::Forward(rest.into()), "{words:?}");
        }
        // The configured wake phrase addresses too, even when it is not the agent's name.
        let named = vec!["Jarvis".to_string(), "hey computer".to_string()];
        assert_eq!(screen(&desk("Hey computer, lights"), &named, &[]), Screened::Forward("lights".into()));
        assert_eq!(screen(&desk("heron, lights"), &named, &[]), Screened::Dropped(Dropped::Unaddressed));
        assert_eq!(screen(&desk("what's next"), &[], &[]), dropped, "an agent with no names hears nothing unprompted");
        // The longest name that starts it wins, so the agent's whole name is not left in the text.
        let two = vec!["Heron".to_string(), "Heron two".to_string()];
        assert_eq!(screen(&desk("Heron two, what's next"), &two, &[]), Screened::Forward("what's next".into()));
        // Punctuation is ignored, so a comma does not tell "Heron two" from "Heron" and "two".
        assert_eq!(screen(&desk("Heron, two things"), &two, &[]), Screened::Forward("things".into()));
        // Talk is deliberate: no name needed, and nothing is dropped as unaddressed.
        for words in ["what's on my calendar", "...", "heron"] {
            let input = heard(words, Source::Talk, None);
            assert_eq!(screen(&input, &names(), &[]), Screened::Forward(words.into()), "{words:?}");
        }
    }

    #[test]
    fn follow_up_window_is_eight_seconds() {
        assert_eq!(FOLLOW_UP_MS, 8_000);
        let start = passing(Source::Desk).utterance.start;
        let after = |gap: i64| heard("what's on my calendar", Source::Desk, Some(start - gap));
        let kept = Screened::Forward("what's on my calendar".into());
        let dropped = Screened::Dropped(Dropped::Unaddressed);
        assert_eq!(screen(&after(0), &names(), &[]), kept, "the instant Heron went quiet");
        assert_eq!(screen(&after(1), &names(), &[]), kept);
        assert_eq!(screen(&after(7_999), &names(), &[]), kept);
        assert_eq!(screen(&after(8_000), &names(), &[]), kept, "eight seconds exactly is inside");
        assert_eq!(screen(&after(8_001), &names(), &[]), dropped, "a millisecond later it needs a name");
        // Began before the playback ended: that overlapped it, so it did not follow it.
        assert_eq!(screen(&after(-1), &names(), &[]), dropped);
        assert_eq!(screen(&desk("what's on my calendar"), &names(), &[]), dropped, "Heron has said nothing yet");
        // Inside the window the name is still taken off.
        let mut named = after(2_000);
        named.text = "Heron, and tomorrow?".into();
        assert_eq!(screen(&named, &names(), &[]), Screened::Forward("and tomorrow?".into()));
        // A bare name has nothing to forward, window or not.
        let mut bare = after(2_000);
        bare.text = "Heron".into();
        assert_eq!(screen(&bare, &names(), &[]), dropped);
        // Talk needs no window.
        assert_eq!(screen(&heard("hello", Source::Talk, Some(start - 60_000)), &names(), &[]), Screened::Forward("hello".into()));
        // A huge or reversed clock does not wrap around into the window.
        assert_eq!(screen(&heard("hi", Source::Desk, Some(i64::MIN)), &names(), &[]), dropped);
        assert_eq!(screen(&heard("hi", Source::Desk, Some(i64::MAX)), &names(), &[]), dropped);
    }

    #[test]
    fn several_sentences_in_one_phrase_are_still_echo() {
        let played = [said_text("Mango is ready."), said_text("You have an urgent email from Dana."), said_text("Your meeting starts soon.")];
        let phrase = "Mango is ready you have an urgent email from Dana your meeting starts soon";
        assert_eq!(screen(&desk(phrase), &names(), &played), Screened::Dropped(Dropped::Echo));
        assert_eq!(screen(&desk("Mango, what did she write about?"), &names(), &played), Screened::Forward("what did she write about?".into()));
    }

    #[test]
    fn words_over_herons_own_voice_are_dropped_except_a_stop() {
        let mut input = desk("Heron, open the door");
        input.overlaps_playback = true;
        assert_eq!(screen(&input, &names(), &[]), Screened::Dropped(Dropped::Echo));
        input.text = "Heron, stop".into();
        assert_eq!(screen(&input, &names(), &[]), Screened::Stop(Stop::Stop));
        // Talk is deliberate, and the margin around playback alone drops nothing: people answer fast.
        let mut talk = heard("open the door", Source::Talk, None);
        talk.overlaps_playback = true;
        assert_eq!(screen(&talk, &names(), &[]), Screened::Forward("open the door".into()));
        let mut quick = heard("yes please", Source::Desk, Some(NOW - 3_000 - 100));
        quick.heron_speaking = true;
        assert_eq!(screen(&quick, &names(), &[]), Screened::Forward("yes please".into()));
    }

    #[test]
    fn a_follow_up_needs_a_name_while_another_app_plays() {
        let mut input = heard("open the door", Source::Desk, Some(NOW - 3_000 - 1_000));
        assert_eq!(screen(&input, &names(), &[]), Screened::Forward("open the door".into()));
        input.others_playing = true;
        assert_eq!(screen(&input, &names(), &[]), Screened::Dropped(Dropped::Unaddressed));
        input.text = "Heron, open the door".into();
        assert_eq!(screen(&input, &names(), &[]), Screened::Forward("open the door".into()));
    }

    #[test]
    fn echo_of_last_sentence_is_dropped() {
        let store = PlayedStore::default();
        for text in ["Good morning.", "You have an urgent email from Dana.", "The subject is: Contract signed!", "Your meeting starts in 5 minutes."] {
            store.record(said_text(text));
        }
        let played = store.last();
        assert_eq!(played.len(), KEEP);
        let echo = Screened::Dropped(Dropped::Echo);
        // Whole sentences, in any case and punctuation; a part of one; and a clipped recognition of one.
        for words in [
            "you have an urgent email from dana",
            "YOU HAVE AN URGENT EMAIL FROM DANA!",
            "urgent email from Dana",
            "the subject is contract signed",
            "Contract signed",
            "your meeting starts in five minutes", // 5 of 6 words: "five" was heard for "5"
            "Your meeting starts in 5 minutes",
        ] {
            assert_eq!(screen(&desk(words), &names(), &played), echo, "{words:?}");
        }
        // Echo is dropped before addressing, so a name does not save it, and the name counts as a word that does not match.
        assert_eq!(screen(&desk("Heron, you have an urgent email from Dana"), &names(), &played), echo);
        // Only the last three sentences count: "Good morning" is not among them any more.
        assert_eq!(screen(&desk("Heron, good morning"), &names(), &played), Screened::Forward("good morning".into()));
        // The share is at least 80% of the transcript's words, not of the sentence's.
        let one = [said_text("alpha beta gamma delta epsilon")];
        assert_eq!(screen(&desk("alpha beta gamma delta zulu"), &names(), &one), echo, "4 of 5 is 80%");
        assert_eq!(screen(&desk("Heron, alpha beta gamma yankee zulu"), &names(), &one), Screened::Forward("alpha beta gamma yankee zulu".into()), "3 of 6 words is not");
        assert_eq!(screen(&desk("Heron, alpha beta gamma delta zulu yankee"), &names(), &one), Screened::Forward("alpha beta gamma delta zulu yankee".into()), "4 of 7 is under");
        assert!(!is_echo("alpha beta gamma yankee zulu", &one), "3 of 5 is 60%");
        assert!(is_echo("alpha", &one) && is_echo("epsilon alpha", &one), "short phrases inside it are echo");
        assert!(!is_echo("zulu", &one));
        assert!(!is_echo("alpha zulu", &one), "half is not enough");
        // Nothing said yet, nothing to echo; and no words is no echo of anything.
        assert!(!is_echo("anything at all", &[]));
        assert!(!is_echo("...", &one));
        // Talk is deliberate: repeating what Heron said is a normal turn there.
        assert_eq!(screen(&heard("you have an urgent email from Dana", Source::Talk, None), &names(), &played), Screened::Forward("you have an urgent email from Dana".into()));
        // A stop command is exempt, even when Heron just said exactly that.
        assert_eq!(screen(&desk("stop"), &names(), &[said_text("Stop")]), Screened::Stop(Stop::Stop));
    }
}
