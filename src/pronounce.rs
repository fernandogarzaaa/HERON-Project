//! English text to the sounds Kokoro was trained on, with nothing to install.
//!
//! The misaki dictionaries know about 180,000 American and 200,000 British words, and read numbers,
//! money and words with two pronunciations from their context. A word they do not have goes to the
//! espeak-ng the owner confirmed, one word at a time, or else to the spelling rules here
//! ([`spell_out`]), so no word is left out.

use misaki_rs::fallback::FallbackError;
use misaki_rs::{Fallback, Language, G2P};
use std::cell::RefCell;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

thread_local! {
    /// The espeak-ng for the text this thread is working on. Taken away at its first failure, so a
    /// program that hangs costs one wait and not one for each word.
    static ESPEAK: RefCell<Option<PathBuf>> = const { RefCell::new(None) };
}

struct Unknown {
    british: bool,
}

impl Fallback for Unknown {
    fn phonemize(&self, word: &str) -> std::result::Result<String, FallbackError> {
        if let Some(program) = ESPEAK.with_borrow(Clone::clone) {
            match crate::kokoro::espeak_ipa(&program, if self.british { "en-gb" } else { "en-us" }, word) {
                Some(ipa) if !ipa.trim().is_empty() => return Ok(from_ipa(&ipa, self.british)),
                _ => ESPEAK.set(None),
            }
        }
        Ok(spell_out(word, self.british))
    }
}

/// The sounds of `text`, or None when the dictionaries cannot be used on it. They are loaded the
/// first time each accent is needed, and kept.
pub fn phonemes(text: &str, british: bool, espeak: Option<&Path>) -> Option<String> {
    static ENGINES: [OnceLock<Option<G2P>>; 2] = [const { OnceLock::new() }; 2];
    let engine = ENGINES[usize::from(british)].get_or_init(|| {
        let accent = if british { Language::EnglishGB } else { Language::EnglishUS };
        catch_unwind(|| G2P::with_fallback(accent, Some(Box::new(Unknown { british })))).ok()
    });
    let engine = engine.as_ref()?;
    ESPEAK.set(espeak.map(Path::to_path_buf));
    // `[words](/sounds/)` is markup to the engine. In a reply it is only text.
    let text = clock_times(&text.replace("](", "] ("));
    let said = catch_unwind(AssertUnwindSafe(|| engine.g2p(&text)));
    ESPEAK.set(None);
    said.ok()?.ok().map(|(sounds, _)| sounds)
}

/// Times of day as they are said, because the engine reads the minutes digit by digit: "3:45" is
/// "3 45", "3:05" is "3 oh 5", "3:00 PM" is "3 PM" and "3:00" is "3 o'clock".
fn clock_times(text: &str) -> String {
    static TIME: OnceLock<regex::Regex> = OnceLock::new();
    let time = TIME.get_or_init(|| regex::Regex::new(r"\b([01]?\d|2[0-3]):([0-5]\d)(?:\s*((?i:[ap]\.?m))\b|\b)").expect("the time pattern"));
    let next_time = |text: &str| -> Option<(usize, usize, String)> {
        let m = time.captures(text)?;
        let whole = m.get(0)?;
        // 1:23:45 is a duration or a verse, not a time of day.
        let beside = |c: Option<char>| c == Some(':');
        if beside(text[..whole.start()].chars().last()) || beside(text[whole.end()..].chars().next()) {
            return Some((whole.start(), whole.end(), whole.as_str().replace(':', " ")));
        }
        let hour = m[1].trim_start_matches('0');
        let hour = if hour.is_empty() { "0" } else { hour };
        let half = m.get(3).map_or("", |h| h.as_str());
        let said = match &m[2] {
            "00" if !half.is_empty() => hour.to_string(),
            "00" if hour.len() < 2 || matches!(hour, "10" | "11" | "12") => format!("{hour} o'clock"),
            "00" => format!("{hour} hundred"),
            minutes => match minutes.strip_prefix('0') {
                Some(one) => format!("{hour} oh {one}"),
                None => format!("{hour} {minutes}"),
            },
        };
        Some((whole.start(), whole.end(), if half.is_empty() { said } else { format!("{said} {half}") }))
    };
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some((start, end, said)) = next_time(rest) {
        out.push_str(&rest[..start]);
        out.push_str(&said);
        rest = &rest[end..];
    }
    out.push_str(rest);
    out
}

/// espeak-ng's IPA in the symbols misaki uses, which are the ones Kokoro was trained on.
fn from_ipa(ipa: &str, british: bool) -> String {
    const BOTH: &[(&str, &str)] = &[
        ("aɪ", "I"), ("aʊ", "W"), ("eɪ", "A"), ("ɔɪ", "Y"), ("dʒ", "ʤ"), ("tʃ", "ʧ"), ("əl", "ᵊl"), ("ɚ", "əɹ"), ("g", "ɡ"), ("r", "ɹ"), ("ɐ", "ə"),
    ];
    const US: &[(&str, &str)] = &[("oʊ", "O"), ("ɜːɹ", "ɜɹ"), ("ɜː", "ɜɹ"), ("ː", "")];
    const GB: &[(&str, &str)] = &[("əʊ", "Q"), ("eə", "ɛː"), ("iə", "ɪə")];
    // Ties and the marks for joined or syllabic sounds say nothing Kokoro reads.
    let mut out: String = ipa.trim().chars().filter(|c| !matches!(c, '\u{200d}' | '\u{361}' | '\u{329}' | '\u{303}' | '^' | '_')).collect();
    for (from, to) in BOTH.iter().chain(if british { GB } else { US }) {
        out = out.replace(from, to);
    }
    out
}

/// The names of the letters, for a word that cannot be read as one.
fn letter_name(c: char, british: bool) -> &'static str {
    match c {
        'a' => "ˈA",
        'b' => "bˈi",
        'c' => "sˈi",
        'd' => "dˈi",
        'e' => "ˈi",
        'f' => "ˈɛf",
        'g' => "ʤˈi",
        'h' => "ˈAʧ",
        'i' => "ˈI",
        'j' => "ʤˈA",
        'k' => "kˈA",
        'l' => "ˈɛl",
        'm' => "ˈɛm",
        'n' => "ˈɛn",
        'o' if british => "ˈQ",
        'o' => "ˈO",
        'p' => "pˈi",
        'q' => "kjˈu",
        'r' if british => "ˈɑː",
        'r' => "ˈɑɹ",
        's' => "ˈɛs",
        't' => "tˈi",
        'u' => "jˈu",
        'v' => "vˈi",
        'w' => "dˈʌbᵊlju",
        'x' => "ˈɛks",
        'y' => "wˈI",
        'z' if british => "zˈɛd",
        'z' => "zˈi",
        '0' => "zˈɪɹO",
        '1' => "wˈʌn",
        '2' => "tˈu",
        '3' => "θɹˈi",
        '4' if british => "fˈɔː",
        '4' => "fˈɔɹ",
        '5' => "fˈIv",
        '6' => "sˈɪks",
        '7' => "sˈɛvᵊn",
        '8' => "ˈAt",
        '9' => "nˈIn",
        _ => "",
    }
}

/// Letters with marks, as the plain letters nearest to how English says them.
fn plain(c: char) -> &'static str {
    match c {
        'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' | 'ā' | 'ă' | 'ą' => "a",
        'ç' | 'ś' => "s",
        'ć' | 'č' => "ch",
        'š' | 'ş' | 'ș' => "sh",
        'ž' => "zh",
        'ź' | 'ż' => "z",
        'è' | 'ê' | 'ë' | 'ē' | 'ę' | 'ě' | 'é' => "e",
        'ì' | 'í' | 'î' | 'ï' | 'ī' | 'ı' => "i",
        'ñ' => "ny",
        'ń' | 'ň' => "n",
        'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'ø' | 'ō' | 'ő' => "o",
        'ù' | 'ú' | 'û' | 'ü' | 'ū' | 'ů' | 'ű' => "u",
        'ý' | 'ÿ' => "y",
        'ğ' => "g",
        'ł' => "l",
        'ř' => "r",
        'ß' => "ss",
        'æ' => "ae",
        'œ' => "oe",
        'ð' | 'þ' => "th",
        'đ' | 'ď' => "d",
        'ť' | 'ț' | 'ţ' => "t",
        _ => "",
    }
}

/// Where in the word a spelling has the sound given for it.
#[derive(Clone, Copy, PartialEq)]
enum At {
    Any,
    Start,
    End,
    /// Before `e`, `i` or `y`.
    Soft,
    /// Before a vowel.
    Vowel,
}

/// Spelling, place, American sound, British sound. The first that fits is taken, so longer and
/// narrower spellings come first. An empty sound is a silent spelling.
const SPELLINGS: &[(&str, At, &str, &str)] = &[
    ("tion", At::Any, "ʃən", "ʃən"),
    ("sion", At::Any, "ʒən", "ʒən"),
    ("cious", At::End, "ʃəs", "ʃəs"),
    ("tious", At::End, "ʃəs", "ʃəs"),
    ("ture", At::End, "ʧəɹ", "ʧə"),
    ("ough", At::Any, "O", "Q"),
    ("augh", At::Any, "ɔ", "ɔː"),
    ("eigh", At::Any, "A", "A"),
    ("igh", At::Any, "I", "I"),
    ("ous", At::End, "əs", "əs"),
    ("tch", At::Any, "ʧ", "ʧ"),
    ("sch", At::Any, "sk", "sk"),
    ("chr", At::Any, "kɹ", "kɹ"),
    ("ear", At::Any, "ɪɹ", "ɪə"),
    ("eer", At::Any, "ɪɹ", "ɪə"),
    ("air", At::Any, "ɛɹ", "ɛː"),
    ("oor", At::Any, "ɔɹ", "ɔː"),
    ("our", At::Any, "ɔɹ", "ɔː"),
    ("kn", At::Start, "n", "n"),
    ("gn", At::Start, "n", "n"),
    ("pn", At::Start, "n", "n"),
    ("ps", At::Start, "s", "s"),
    ("wr", At::Start, "ɹ", "ɹ"),
    ("rh", At::Start, "ɹ", "ɹ"),
    ("wh", At::Start, "w", "w"),
    ("gh", At::Start, "ɡ", "ɡ"),
    ("mc", At::Start, "mək", "mək"),
    ("x", At::Start, "z", "z"),
    ("fy", At::End, "fI", "fI"),
    ("le", At::End, "ᵊl", "ᵊl"),
    ("mb", At::End, "m", "m"),
    ("ch", At::Any, "ʧ", "ʧ"),
    ("sh", At::Any, "ʃ", "ʃ"),
    ("zh", At::Any, "ʒ", "ʒ"),
    ("th", At::Any, "θ", "θ"),
    ("ph", At::Any, "f", "f"),
    ("gh", At::Any, "", ""),
    ("ck", At::Any, "k", "k"),
    ("ng", At::Vowel, "ŋɡ", "ŋɡ"),
    ("ng", At::Any, "ŋ", "ŋ"),
    ("nk", At::Any, "ŋk", "ŋk"),
    ("qu", At::Any, "kw", "kw"),
    ("sc", At::Soft, "s", "s"),
    ("dg", At::Soft, "ʤ", "ʤ"),
    ("cc", At::Soft, "ks", "ks"),
    ("ar", At::Any, "ɑɹ", "ɑː"),
    ("or", At::Any, "ɔɹ", "ɔː"),
    ("er", At::Vowel, "ɛɹ", "ɛɹ"),
    ("ir", At::Vowel, "ɪɹ", "ɪɹ"),
    ("ur", At::Vowel, "ʊɹ", "ʊɹ"),
    ("er", At::End, "əɹ", "ə"),
    ("er", At::Any, "ɜɹ", "ɜː"),
    ("ir", At::Any, "ɜɹ", "ɜː"),
    ("ur", At::Any, "ɜɹ", "ɜː"),
    ("ai", At::Any, "A", "A"),
    ("ay", At::Any, "A", "A"),
    ("ei", At::Any, "A", "A"),
    ("ey", At::End, "i", "i"),
    ("ey", At::Any, "A", "A"),
    ("au", At::Any, "ɔ", "ɔː"),
    ("aw", At::Any, "ɔ", "ɔː"),
    ("ee", At::Any, "i", "iː"),
    ("ea", At::Any, "i", "iː"),
    ("ie", At::Any, "i", "iː"),
    ("eu", At::Any, "u", "uː"),
    ("ew", At::Any, "u", "uː"),
    ("oo", At::Any, "u", "uː"),
    ("ou", At::Any, "W", "W"),
    ("ow", At::End, "O", "Q"),
    ("ow", At::Any, "W", "W"),
    ("oa", At::Any, "O", "Q"),
    ("oi", At::Any, "Y", "Y"),
    ("oy", At::Any, "Y", "Y"),
    ("ue", At::End, "u", "uː"),
    ("ae", At::Any, "A", "A"),
    ("oe", At::Any, "O", "Q"),
    ("a", At::End, "ə", "ə"),
    ("e", At::End, "i", "i"),
    ("i", At::End, "i", "i"),
    ("o", At::End, "O", "Q"),
    ("u", At::End, "u", "uː"),
    ("y", At::End, "i", "i"),
    ("y", At::Vowel, "j", "j"),
    ("i", At::Vowel, "i", "i"),
    ("o", At::Vowel, "O", "Q"),
    ("u", At::Vowel, "u", "uː"),
    ("a", At::Any, "æ", "a"),
    ("e", At::Any, "ɛ", "ɛ"),
    ("i", At::Any, "ɪ", "ɪ"),
    ("o", At::Any, "ɑ", "ɒ"),
    ("u", At::Any, "ʌ", "ʌ"),
    ("y", At::Any, "ɪ", "ɪ"),
    ("c", At::Soft, "s", "s"),
    ("g", At::Soft, "ʤ", "ʤ"),
    ("b", At::Any, "b", "b"),
    ("c", At::Any, "k", "k"),
    ("d", At::Any, "d", "d"),
    ("f", At::Any, "f", "f"),
    ("g", At::Any, "ɡ", "ɡ"),
    ("h", At::Any, "h", "h"),
    ("j", At::Any, "ʤ", "ʤ"),
    ("k", At::Any, "k", "k"),
    ("l", At::Any, "l", "l"),
    ("m", At::Any, "m", "m"),
    ("n", At::Any, "n", "n"),
    ("p", At::Any, "p", "p"),
    ("q", At::Any, "k", "k"),
    ("r", At::Any, "ɹ", "ɹ"),
    ("s", At::Any, "s", "s"),
    ("t", At::Any, "t", "t"),
    ("v", At::Any, "v", "v"),
    ("w", At::Any, "w", "w"),
    ("x", At::Any, "ks", "ks"),
    ("z", At::Any, "z", "z"),
];

fn is_vowel(c: char) -> bool {
    matches!(c, 'a' | 'e' | 'i' | 'o' | 'u')
}

/// Whether a sound carries a syllable.
fn is_syllable(sound: &str) -> bool {
    sound.chars().any(|c| "AIOQWYæaɑɒɔɛɜəɪiʊuʌᵊ".contains(c))
}

/// Sounds for a word no dictionary has, from how it is spelled. Letters of another alphabet have
/// no sound here.
fn spell_out(word: &str, british: bool) -> String {
    let mut out = String::new();
    for part in word.split(|c: char| !c.is_alphanumeric()) {
        let mut letters = String::new();
        for c in part.chars().flat_map(char::to_lowercase) {
            if c.is_ascii_alphanumeric() {
                letters.push(c);
            } else if c == 'é' && part.ends_with(['é', 'É']) && letters.chars().count() + 1 >= part.chars().count() {
                letters.push_str("ay"); // purée
            } else {
                letters.push_str(plain(c));
            }
        }
        let said = part_sounds(&letters, british);
        if !out.is_empty() && !said.is_empty() {
            out.push(' ');
        }
        out.push_str(&said);
    }
    out
}

/// `part` holds only `a-z` and digits.
fn part_sounds(part: &str, british: bool) -> String {
    let has_vowel = part.chars().any(|c| is_vowel(c) || c == 'y');
    if !has_vowel || part.len() == 1 || part.chars().any(|c| c.is_ascii_digit()) {
        return part.chars().map(|c| letter_name(c, british)).collect::<Vec<_>>().join(" ");
    }
    let sounds = read(part, british);
    let syllables: Vec<usize> = (0..sounds.len()).filter(|&i| is_syllable(sounds[i])).collect();
    let Some(&stressed) = syllables.get(stress(part, syllables.len())) else { return sounds.concat() };
    let mut out = String::new();
    for (i, sound) in sounds.iter().enumerate() {
        if i == stressed {
            // The mark goes right before the vowel.
            let at = sound.find(|c: char| is_syllable(c.encode_utf8(&mut [0; 4]))).unwrap_or(0);
            out.push_str(&sound[..at]);
            out.push('ˈ');
            // A stressed vowel is never the weak one.
            out.push_str(&sound[at..].replacen('ə', if sound[at..].starts_with("əɹ") { "ɜ" } else { "ʌ" }, 1));
        } else if i > stressed && matches!(*sound, "æ" | "a" | "ɑ" | "ɒ" | "ʌ") {
            out.push('ə');
        } else {
            out.push_str(sound);
        }
    }
    out
}

/// Which of `n` syllables is said strongest.
fn stress(word: &str, n: usize) -> usize {
    if n >= 2 && ["tion", "sion", "ic", "ics", "cious", "tious"].iter().any(|end| word.ends_with(end)) {
        n - 2
    } else if n >= 3 && word.ends_with(['a', 'i', 'o']) && !["ia", "io", "eo"].iter().any(|end| word.ends_with(end)) {
        // Fernando, Toyota, Kawasaki.
        n - 2
    } else {
        n.saturating_sub(3)
    }
}

fn read(word: &str, british: bool) -> Vec<&'static str> {
    // `name`, `kite`, `code`: the last e is silent and makes the vowel before it long.
    let bytes = word.as_bytes();
    let n = bytes.len();
    let consonant = |i: usize| !is_vowel(bytes[i] as char) && bytes[i] != b'y';
    let long = (n >= 3 && bytes[n - 1] == b'e' && consonant(n - 2) && !matches!(bytes[n - 2], b'w' | b'x') && !consonant(n - 3) && (n == 3 || consonant(n - 4))).then(|| n - 3);
    let silent_e = n >= 3 && bytes[n - 1] == b'e' && consonant(n - 2) && word.bytes().take(n - 1).any(|b| is_vowel(b as char) || b == b'y') && !word.ends_with("le");
    let end = if silent_e { n - 1 } else { n };
    let mut out = vec![];
    let mut i = 0;
    while i < end {
        if Some(i) == long {
            out.push(match (bytes[i], british) {
                (b'a', _) => "A",
                (b'e', false) => "i",
                (b'e', true) => "iː",
                (b'o', false) => "O",
                (b'o', true) => "Q",
                (b'u', false) => "u",
                (b'u', true) => "uː",
                _ => "I",
            });
            i += 1;
            continue;
        }
        // Open before one consonant and a vowel: Codex, Supabase.
        if matches!(bytes[i], b'o' | b'u') && i + 2 < end && consonant(i + 1) && !matches!(bytes[i + 1], b'r' | b'w' | b'x') && !consonant(i + 2) && (i == 0 || consonant(i - 1)) {
            out.push(match (bytes[i], british) {
                (b'o', false) => "O",
                (b'o', true) => "Q",
                (_, false) => "u",
                (_, true) => "uː",
            });
            i += 1;
            continue;
        }
        // Two of the same consonant are said once.
        if i + 1 < n && bytes[i] == bytes[i + 1] && consonant(i) && !(bytes[i] == b'c' && matches!(bytes.get(i + 2), Some(b'e' | b'i' | b'y'))) {
            i += 1;
            continue;
        }
        let fits = SPELLINGS.iter().find(|(spelling, at, _, _)| {
            let after = i + spelling.len();
            word[i..].starts_with(spelling)
                && match at {
                    At::Any => true,
                    At::Start => i == 0,
                    // A silent e, and the s of a plural, still leave the spelling at the end.
                    At::End => i > 0 && after >= end,
                    At::Soft => matches!(bytes.get(after), Some(b'e' | b'i' | b'y')),
                    At::Vowel => bytes.get(after).is_some_and(|b| is_vowel(*b as char)),
                }
        });
        let Some((spelling, _, us, gb)) = fits else {
            i += 1;
            continue;
        };
        if !us.is_empty() {
            out.push(if british { gb } else { us });
        }
        i += spelling.len();
    }
    // A one-syllable word in y: spry, bly.
    if word.ends_with('y') && !word[..n - 1].contains(|c| is_vowel(c) || c == 'y') {
        if let Some(last) = out.last_mut() {
            *last = "I";
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn us(text: &str) -> String {
        phonemes(text, false, None).unwrap()
    }

    #[test]
    fn words_are_read_as_a_person_reads_them() {
        assert_eq!(us("Hello, I'm Heron."), "həlˈO, ˌIm hˈɛɹən.");
        // The same letters, two words.
        assert!(us("I'll record a record.").ends_with("ɹəkˈɔɹd ɐ ɹˈɛkəɹd."), "{}", us("I'll record a record."));
        assert_eq!(us("It costs $12.50."), us("It costs twelve dollars and fifty cents."));
        // Brackets in a reply are no way to dictate sounds.
        assert!(!us("[water](/faɪə/)").starts_with("fa"), "{}", us("[water](/faɪə/)"));
    }

    #[test]
    fn times_of_day_are_said_as_times() {
        for (written, said) in [
            ("at 3:45 PM.", "at 3 45 PM."),
            ("at 3:05", "at 3 oh 5"),
            ("9:00 am or 9:00am", "9 am or 9 am"),
            ("3:00, 12:00 and 15:00", "3 o'clock, 12 o'clock and 15 hundred"),
            ("08:30", "8 30"),
            ("00:15", "0 15"),
            ("1:23:45", "1 23:45"),
            ("a 2:1 ratio, 3:99, 25:00", "a 2:1 ratio, 3:99, 25:00"),
            ("no times \u{4f60}\u{597d}", "no times \u{4f60}\u{597d}"),
        ] {
            assert_eq!(clock_times(written), said);
        }
    }

    #[test]
    fn a_word_no_dictionary_has_is_read_from_its_letters() {
        for (word, american, british) in [
            ("Zorble", "zˈɔɹbᵊl", "zˈɔːbᵊl"),
            ("Supabase", "sˈupəbAs", "sˈuːpəbAs"),
            ("Kubernetes", "kubˈɜɹnɛtɛs", "kuːbˈɜːnɛtɛs"),
            ("Fernando", "fɜɹnˈændO", "fɜːnˈandQ"),
            ("M\u{fc}ller", "mˈʌləɹ", "mˈʌlə"),
            ("qzx", "kjˈu zˈi ˈɛks", "kjˈu zˈɛd ˈɛks"),
            ("x86", "ˈɛks ˈAt sˈɪks", "ˈɛks ˈAt sˈɪks"),
            ("zib-zab", "zˈɪb zˈæb", "zˈɪb zˈab"),
            // Another alphabet has no sound here.
            ("\u{43f}\u{440}\u{438}", "", ""),
            ("", "", ""),
        ] {
            assert_eq!(spell_out(word, false), american, "{word}");
            assert_eq!(spell_out(word, true), british, "{word}");
        }
        // In a sentence it is not left out.
        assert!(us("Ask Zorble now.").contains(" zˈɔɹbᵊl "), "{}", us("Ask Zorble now."));
    }

    #[test]
    fn any_text_becomes_sounds_the_model_knows() {
        let every_pair: String = ('a'..='z').flat_map(|a| ('a'..='z').map(move |b| format!("{a}{b}{a}e {b}{a}{b} "))).collect();
        let blob = "x".repeat(700);
        let texts = ["", " ", "...", "\u{1F600} \u{1F469}\u{200d}\u{1F467}", "\u{4f60}\u{597d} \u{43c}\u{438}\u{440}", "a\u{301}\u{302}", "[x](/foo/) [y](+2) [z](#a#)", "''\u{2019}", "$", "1e999 0x1F -5 3/4 1,000,000 99%", "e\u{0}f", "<b>&amp;</b>", "http://a.b/c?d=e", &every_pair, &blob];
        for text in texts {
            for british in [false, true] {
                let sounds = phonemes(text, british, None).unwrap_or_else(|| panic!("gave up on {text:?}"));
                let strange: String = sounds.chars().filter(|c| c.is_ascii_alphabetic() || ('\u{250}'..'\u{300}').contains(c)).filter(|c| !in_vocab(*c)).collect();
                assert!(strange.is_empty(), "{strange:?} from {text:?}");
            }
        }
        for word in every_pair.split(' ').filter(|w| !w.is_empty()) {
            for british in [false, true] {
                let sounds = spell_out(word, british);
                assert!(!sounds.is_empty() && sounds.chars().all(in_vocab), "{word}: {sounds}");
            }
        }
    }

    fn in_vocab(c: char) -> bool {
        crate::kokoro::tokenize(&c.to_string()).len() == 3
    }

    #[cfg(unix)]
    #[test]
    fn a_confirmed_espeak_is_asked_only_for_words_the_dictionaries_lack() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let heard = dir.path().join("heard");
        let program = |name: &str, body: String| {
            let program = dir.path().join(name);
            std::fs::write(&program, format!("#!/bin/sh\n{body}\n")).unwrap();
            std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
            program
        };
        let works = program("works", format!("echo \"$4 $(cat)\" >> '{}'\necho 'zˈɔːɹbə\u{200d}l'", heard.display()));
        assert!(phonemes("Ask Zorble now.", false, Some(&works)).unwrap().contains(" zˈɔɹbᵊl "));
        assert!(phonemes("Ask Zorble now.", true, Some(&works)).unwrap().contains(" zˈɔːɹbᵊl "));
        assert_eq!(std::fs::read_to_string(&heard).unwrap(), "en-us Zorble\nen-gb Zorble\n");
        // One that fails is asked once, and that word and the rest are read from their letters.
        std::fs::remove_file(&heard).unwrap();
        let fails = program("fails", format!("cat > /dev/null; echo x >> '{}'; exit 1", heard.display()));
        assert_eq!(phonemes("Zorble Blorfit", false, Some(&fails)).unwrap(), us("Zorble Blorfit"));
        assert_eq!(std::fs::read_to_string(&heard).unwrap(), "x\n");
    }
}
