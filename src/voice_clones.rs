//! Voices copied from a person who agreed to it, for the agents to speak with inside Heron.
//!
//! A copy starts with that person reading three short texts aloud. The first is their yes. All three
//! hold words picked at random for this one time. This computer listens to each recording: it must hold
//! those words, in the voice that said yes. So an old recording or a clip of somebody else does not fit.
//!
//! The recording is the copy. It stays in the Heron home, and the engine ([`crate::pocket`]) reads it
//! each time it speaks, so another engine can later speak from the same recording. Copies are never used
//! while Agent Link is on, nor in video calls, where others could take one for the person.

use crate::speech;
use crate::store::Store;
use crate::voices::{AgentVoice, CLONE, POCKET};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

const KEY: &str = "voice_clones";
pub const MAX: usize = 10;
/// The recordings are 16-bit mono at this rate, as Heron's voices are.
pub const RATE: usize = 24_000;
const SECONDS: std::ops::RangeInclusive<f32> = 3.0..=30.0;
/// The most one recording may weigh: thirty seconds, and a little.
pub const MAX_BYTES: usize = RATE * 2 * 31;
/// How long the words of one session are good.
const GOOD_FOR: Duration = Duration::from_secs(15 * 60);
/// How alike two recordings of one session must be, as a cosine of centred WeSpeaker embeddings. The
/// same voice scored 0.86 to 0.94 and different ones up to 0.74 when this was set (2026-12-24), with
/// few real people among them. Too strict costs another try; too loose lets a second voice in.
const SAME_VOICE: f32 = 0.78;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VoiceClone {
    pub id: String,
    /// Whose voice it is.
    pub name: String,
    /// The owner's own voice.
    pub mine: bool,
    pub made_at: i64,
    /// What the person read out to agree.
    pub agreed: String,
}

impl VoiceClone {
    pub fn voice(&self) -> AgentVoice {
        AgentVoice { engine: POCKET.into(), voice_id: self.id.clone() }
    }

    /// Never without the word: nobody should take a copy for the person.
    pub fn title(&self) -> String {
        format!("{} (cloned)", self.name)
    }
}

pub fn list(store: &Store) -> Vec<VoiceClone> {
    store.kv_get(KEY).and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
}

/// Every file of one copy: the recording, its checksum and what the closer engine made of it.
fn files_of(home: &Path, is: impl Fn(&str) -> bool) -> Result<Vec<PathBuf>> {
    let all = match std::fs::read_dir(folder(home)) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(vec![]),
        all => all?,
    };
    let of = |path: &Path| path.file_name().and_then(|n| n.to_str()).and_then(|n| n.split('.').next()).is_some_and(|id| id.starts_with(CLONE) && is(id));
    Ok(all.flatten().map(|f| f.path()).filter(|path| path.is_file() && of(path)).collect())
}

/// Delete recordings that never became a copy, such as when Heron stopped while it saved one. Only
/// after an hour: another Heron may be saving one now.
pub fn sweep(store: &Store, home: &Path, older: Duration) -> Result<()> {
    let known: Vec<VoiceClone> = store.kv_read(KEY)?.map(|s| serde_json::from_str(&s)).transpose()?.unwrap_or_default();
    for path in files_of(home, |id| !known.iter().any(|c| c.id == id))? {
        if std::fs::metadata(&path)?.modified()?.elapsed().is_ok_and(|age| age >= older) {
            std::fs::remove_file(path)?;
        }
    }
    Ok(())
}

/// Refuses a copy that is not here (any more). Other voices pass.
pub fn check(store: &Store, voice: &AgentVoice) -> Result<()> {
    if voice.engine.trim() == POCKET && voice.voice_id.trim().starts_with(CLONE) && !list(store).iter().any(|c| c.id == voice.voice_id.trim()) {
        bail!("That cloned voice is no longer on this computer.");
    }
    Ok(())
}

/// Where the engine and the recordings are.
pub fn folder(home: &Path) -> PathBuf {
    home.join("voices").join(POCKET)
}

/// Delete a copy and its recording. False when there is none. The caller gives its agents another voice first.
pub fn remove(store: &Store, home: &Path, id: &str) -> Result<bool> {
    let mut found = false;
    // The list stays locked until the files are gone, so a copy saved meanwhile is kept.
    store.try_kv_update(KEY, |saved| {
        let mut all: Vec<VoiceClone> = saved.map(|s| serde_json::from_str(&s)).transpose()?.unwrap_or_default();
        found = all.iter().any(|c| c.id == id);
        if found {
            all.retain(|c| c.id != id);
            // `id` is one Heron made, since it was on the list.
            let clip = folder(home).join(format!("{id}.wav"));
            for file in [clip.with_extension("sha256"), clip.clone()] {
                match std::fs::remove_file(file) {
                    Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e).context("The recording could not be deleted"),
                    _ => {}
                }
            }
            crate::qwen::forget(&clip).context("The recording could not be deleted")?;
        }
        Ok(serde_json::to_string(&all)?)
    })?;
    if found {
        // Afterwards: it waits for a voice that is being loaded, and nothing else may be saved until the list is.
        crate::pocket::forget();
    }
    Ok(found)
}

// ---------- reading aloud ----------

/// Everyday things that speech recognition hears well and spells one way.
const WORDS: &[&str] = &[
    "basket", "blanket", "bottle", "button", "camera", "candle", "carpet", "castle", "cookie", "dragon", "garden", "guitar", "hammer", "helmet", "jacket", "lemon", "monkey", "mountain",
    "napkin", "pencil", "pillow", "rabbit", "rocket", "salad", "spider", "suitcase", "tiger", "tunnel", "violin", "wallet", "window", "zebra",
];
const PER_PAGE: usize = 4;
pub const PAGES: usize = 3;

#[derive(Debug, Clone, PartialEq)]
struct Page {
    text: String,
    statement: Option<&'static str>,
    words: Vec<&'static str>,
}

fn pages(name: &str, mine: bool) -> Vec<Page> {
    let mut left = WORDS.to_vec();
    (0..PAGES)
        .map(|n| {
            let words: Vec<&str> = (0..PER_PAGE).map(|_| left.swap_remove(uuid::Uuid::new_v4().as_u128() as usize % left.len())).collect();
            let [a, b, c, d] = [words[0], words[1], words[2], words[3]];
            let statement = match (n, mine) {
                (0, true) => Some("This is my own voice, and I agree that Heron may copy it."),
                (0, false) => Some("I agree that Heron may copy my voice."),
                _ => None,
            };
            let text = match (n, statement) {
                (0, Some(consent)) => {
                    let intro = if mine { String::new() } else { format!("My name is {name}. ") };
                    format!("{intro}{consent} My words for today are {a}, {b}, {c} and {d}.")
                }
                (1, _) => format!("Yesterday I found a {a} right beside the {b}. I put it down near the {c}, and then I went home to look for the {d}."),
                _ => format!("Can you see the {a} from here? I would like a {b}, a {c} and a {d}, please, and after that we can all sit down for a while."),
            };
            Page { text, words, statement }
        })
        .collect()
}

fn tokens(text: &str) -> Vec<String> {
    text.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(str::to_lowercase).collect()
}

/// Any of these in the first text, and it is no yes. "Don't" is heard as "don" and "t".
const NO: &[&str] = &["no", "not", "never", "don", "dont"];

/// Whether two words are the same but for one letter, as "rocket" and "rockets".
fn close(a: &str, b: &str) -> bool {
    let same = a.bytes().zip(b.bytes()).take_while(|(x, y)| x == y).count();
    let (a, b) = (&a.as_bytes()[same..], &b.as_bytes()[same..]);
    let after = |s: &[u8]| s.get(1..).unwrap_or_default().to_vec();
    a == b || after(a) == b || a == after(b) || after(a) == after(b)
}

/// Whether `heard` is this page read aloud: most of it in order, and the random words, give or take a letter.
/// One of those may be misheard. `name` is left out, since names are spelled many ways.
fn was_read(page: &Page, name: &str, heard: &str) -> bool {
    let mut heard = tokens(heard);
    let mut wanted = tokens(&page.text);
    if let Some(statement) = page.statement {
        if page.text.starts_with("My name is ") {
            let name = tokens(name);
            let end = 3 + name.len();
            let Some(spoken) = heard.get(3..end) else { return false };
            if wanted.get(3..end) != Some(name.as_slice()) || heard[..3] != ["my", "name", "is"]
                || (spoken != name && spoken.iter().any(|s| NO.contains(&s.as_str()))) {
                return false;
            }
            heard.drain(..end);
            wanted.drain(..end);
        }
        if !heard.starts_with(&tokens(statement)) || heard.iter().any(|s| NO.contains(&s.as_str())) {
            return false;
        }
    }
    // The longest common subsequence.
    let mut row = vec![0usize; heard.len() + 1];
    for w in &wanted {
        let mut corner = 0;
        for (i, h) in heard.iter().enumerate() {
            let above = row[i + 1];
            row[i + 1] = if w == h { corner + 1 } else { above.max(row[i]) };
            corner = above;
        }
    }
    let read = page.words.iter().filter(|w| heard.iter().any(|h| close(w, h))).count();
    row[heard.len()] * 10 >= wanted.len() * 7 && read + 1 >= page.words.len()
}

/// What is wrong with a recording as sound, in words for the person who made it.
fn flaw(samples: &[f32]) -> Option<&'static str> {
    let seconds = samples.len() as f32 / RATE as f32;
    if !SECONDS.contains(&seconds) {
        return Some("Read the whole text, in your normal voice and at your normal speed.");
    }
    let loud = (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt();
    if loud < 0.006 {
        return Some("That was too quiet. Hold the phone a little closer and read it again.");
    }
    let clipped = samples.iter().filter(|s| s.abs() > 0.99).count();
    (clipped * 100 > samples.len()).then_some("That was too loud. Hold the phone a little farther away and read it again.")
}

/// The voice in a recording, as numbers that are alike for one person. Tests bring their own.
type Ears = fn(&Path, &[f32]) -> Result<Vec<f32>>;
/// The words in a recording. Tests bring their own.
type Words = fn(&Path, &[f32]) -> Result<String>;

fn alike(a: &[f32], b: &[f32]) -> f32 {
    let dot = |x: &[f32], y: &[f32]| x.iter().zip(y).map(|(p, q)| p * q).sum::<f32>();
    let size = (dot(a, a) * dot(b, b)).sqrt();
    if size > 0.0 && a.len() == b.len() { dot(a, b) / size } else { 0.0 }
}

struct Session {
    id: String,
    name: String,
    mine: bool,
    until: Instant,
    pages: Vec<Page>,
    /// The recordings that passed, and the voice in the first.
    takes: Vec<Vec<f32>>,
    voice: Vec<f32>,
}

/// Why something was refused, in words for the owner.
#[derive(Debug, PartialEq, Eq)]
pub struct Refused(pub String);

fn no<T>(why: &str) -> Result<T> {
    Err(anyhow::Error::new(Refused(why.into())))
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for Refused {}

/// The one reading session.
pub struct Studio {
    session: Mutex<Option<Session>>,
    ears: Ears,
    words: Words,
}

impl Default for Studio {
    fn default() -> Self {
        #[cfg(not(test))]
        let (ears, words): (Ears, Words) = (crate::pocket::voice_print, crate::pocket::words);
        #[cfg(test)]
        let (ears, words): (Ears, Words) = (tests::pitch, tests::words);
        Studio { session: Default::default(), ears, words }
    }
}

impl Studio {
    /// Begin: the texts to read, in order. A session under way is dropped.
    pub fn start(&self, store: &Store, name: &str, mine: bool) -> Result<Value> {
        let name: String = name.split_whitespace().collect::<Vec<_>>().join(" ");
        if name.is_empty() || name.chars().count() > 40 || name.chars().any(char::is_control) || crate::hidden_text::strip(&name).1 > 0 {
            return no("Say whose voice it is, in up to 40 characters.");
        }
        if list(store).len() >= MAX {
            return no(&format!("There are {MAX} cloned voices already. Delete one first."));
        }
        let session = Session { id: format!("{CLONE}{}", &uuid::Uuid::new_v4().simple().to_string()[..12]), pages: pages(&name, mine), name, mine, until: Instant::now() + GOOD_FOR, takes: vec![], voice: vec![] };
        let answer = json!({"id": session.id, "pages": session.pages.iter().map(|p| &p.text).collect::<Vec<_>>()});
        *self.lock() = Some(session);
        Ok(answer)
    }

    pub fn stop(&self) {
        *self.lock() = None;
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Option<Session>> {
        self.session.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// One page as it was read. The last one makes the copy. Call it where blocking is fine.
    pub fn take(&self, store: &Store, home: &Path, id: &str, page: usize, samples: Vec<f32>) -> Result<Option<VoiceClone>> {
        let mut slot = self.lock();
        if slot.as_ref().is_some_and(|s| s.until < Instant::now()) {
            *slot = None;
        }
        let Some(session) = slot.as_mut().filter(|s| s.id == id && s.takes.len() == page && page < PAGES) else {
            return no("These texts are no longer good. Start again.");
        };
        if let Some(why) = flaw(&samples) {
            return no(why);
        }
        if !was_read(&session.pages[page], &session.name, &(self.words)(home, &samples)?) {
            return no("Some words were missing or hard to hear. Read the text exactly as it is shown, somewhere quiet.");
        }
        let voice = (self.ears)(home, &samples)?;
        if page == 0 {
            session.voice = voice;
        } else if alike(&session.voice, &voice) < SAME_VOICE {
            return no("That didn't sound like the voice that agreed. The same person reads every text, in a quiet place.");
        }
        session.takes.push(samples);
        if session.takes.len() < PAGES {
            return Ok(None);
        }
        let made = VoiceClone { id: session.id.clone(), name: session.name.clone(), mine: session.mine, made_at: crate::util::now_ts(), agreed: session.pages[0].text.clone() };
        let kept = keep(home, &made.id, &session.takes).and_then(|()| {
            store.try_kv_update(KEY, |saved| {
                let mut all: Vec<VoiceClone> = saved.map(|s| serde_json::from_str(&s)).transpose()?.unwrap_or_default();
                all.push(made.clone());
                Ok(serde_json::to_string(&all)?)
            })
        });
        if let Err(e) = kept {
            // No recording stays without its place on the list, where it could be deleted. The page can be read again.
            session.takes.pop();
            for file in files_of(home, |id| id == made.id).unwrap_or_default() {
                let _ = std::fs::remove_file(file);
            }
            return Err(e);
        }
        *slot = None;
        crate::qwen::prepare_all(home);
        Ok(Some(made))
    }
}

/// Write the recording, for this user only, with the checksum that the engine's files must have.
fn keep(home: &Path, id: &str, takes: &[Vec<f32>]) -> Result<()> {
    let mut samples: Vec<f32> = vec![];
    for take in takes {
        samples.extend(take);
        samples.extend(std::iter::repeat_n(0.0, RATE / 4));
    }
    let bytes = wav(&samples);
    std::fs::create_dir_all(folder(home))?;
    write_private(&folder(home).join(format!("{id}.wav")), &bytes)?;
    write_private(&folder(home).join(format!("{id}.sha256")), speech::sha256_hex(&bytes).as_bytes())
}

fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path).and_then(|mut f| f.write_all(bytes)).context("The recording could not be saved")
}

fn wav(samples: &[f32]) -> Vec<u8> {
    let size = samples.len() as u32 * 2;
    let mut out = Vec::with_capacity(44 + size as usize);
    out.extend(b"RIFF");
    out.extend((36 + size).to_le_bytes());
    out.extend(b"WAVEfmt ");
    out.extend(16u32.to_le_bytes());
    // PCM, one channel, then rate, bytes a second, bytes a sample, bits.
    out.extend([1u16, 1].iter().flat_map(|v| v.to_le_bytes()));
    out.extend([RATE as u32, RATE as u32 * 2].iter().flat_map(|v| v.to_le_bytes()));
    out.extend([2u16, 16].iter().flat_map(|v| v.to_le_bytes()));
    out.extend(b"data");
    out.extend(size.to_le_bytes());
    out.extend(samples.iter().flat_map(|s| ((s.clamp(-1.0, 1.0) * 32_767.0) as i16).to_le_bytes()));
    out
}

// ---------- the engine's files ----------

/// WeSpeaker ResNet34, VoxCeleb: the voice in a recording. Agent Link's Core ML model is made from the same weights.
/// It comes with the engine ([`crate::voice_packs`]).
pub const SPEAKER_FILE: &str = "wespeaker_en_voxceleb_resnet34.onnx";
pub const SPEAKER_SHA256: &str = "6928c40c3b5c695352998c261cb6f2250c4e52a991e324c0f63c2e10fe7c31f8";

/// Parakeet 110M by NVIDIA, English: the words in a recording. It comes with the engine too, in a folder of its own.
pub const WORDS_FILES: &[(&str, &str)] = &[
    ("model.int8.onnx", "9177a9146cf32ee0cc8152276ef95116f312018d316be37ccf57f7efea81fc1a"),
    ("tokens.txt", "450e56bd2f036fe5b6aa821865838cc5aa9d8b0106134ce9a9ba0664abe6cd10"),
];

pub fn words_folder(home: &Path) -> PathBuf {
    folder(home).join("words")
}

pub fn words_ready(home: &Path) -> bool {
    WORDS_FILES.iter().all(|(name, sha)| speech::file_matches_pin(&words_folder(home).join(name), sha))
}

pub fn speaker_ready(home: &Path) -> bool {
    speech::file_matches_pin(&folder(home).join(SPEAKER_FILE), SPEAKER_SHA256)
}

/// Whether the engine and what checks a reading are on this computer, as they were published.
pub fn ready(home: &Path) -> bool {
    speech::pocket_files_ok(&folder(home)) && speaker_ready(home) && words_ready(home)
}

/// The numbers to take from a voice print before comparing: the average of many people.
#[cfg(any(test, feature = "pocket"))]
pub(crate) fn mean() -> &'static [f32] {
    static MEAN: std::sync::OnceLock<Vec<f32>> = std::sync::OnceLock::new();
    MEAN.get_or_init(|| {
        #[derive(Deserialize)]
        struct File {
            mean: Vec<f32>,
        }
        serde_json::from_str::<File>(include_str!("../packaging/macos/identity/voice_mean.json")).map(|f| f.mean).unwrap_or_default()
    })
}

impl Studio {
    /// Whether voices can be cloned, and the copies. Reads files, so call it where blocking is fine.
    pub fn status(&self, store: &Store, home: &Path) -> Value {
        json!({
            "available": crate::voices::engine_linked(POCKET), "ready": ready(home),
            "clones": list(store).iter().map(|c| json!({"id": c.id, "engine": POCKET, "name": c.name, "title": c.title(), "mine": c.mine, "made_at": c.made_at})).collect::<Vec<_>>(),
        })
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// Six seconds of a hum. The pitch stands for the person.
    pub(crate) fn hum(pitch: f32) -> Vec<f32> {
        (0..RATE * 6).map(|i| (i as f32 / RATE as f32 * pitch * std::f32::consts::TAU).sin() * 0.3).collect()
    }

    /// Tells hums apart by how often they cross zero.
    pub(crate) fn pitch(_home: &Path, samples: &[f32]) -> Result<Vec<f32>> {
        let crossings = samples.windows(2).filter(|w| (w[0] < 0.0) != (w[1] < 0.0)).count();
        Ok(if crossings * RATE > 400 * samples.len() { vec![1.0, 0.0] } else { vec![0.0, 1.0] })
    }

    /// Samples in which [`words`] hears `text`: its length and letters come first, too faint to change the pitch.
    pub(crate) fn said(text: &str, pitch: f32) -> Vec<f32> {
        let mut samples = hum(pitch);
        for (sample, byte) in samples.iter_mut().zip(std::iter::once(text.len() as u8).chain(text.bytes())) {
            *sample = f32::from(byte) / 1_024.0;
        }
        samples
    }

    pub(crate) fn words(_home: &Path, samples: &[f32]) -> Result<String> {
        let mut bytes = samples.iter().map(|s| (s * 1_024.0).round() as u8);
        let length = bytes.next().unwrap_or_default().into();
        Ok(String::from_utf8_lossy(&bytes.take(length).collect::<Vec<_>>()).into_owned())
    }

    fn texts(started: &Value) -> Vec<String> {
        serde_json::from_value(started["pages"].clone()).unwrap()
    }

    fn why(result: Result<Option<VoiceClone>>) -> String {
        result.unwrap_err().downcast_ref::<Refused>().expect("a refusal in words").0.clone()
    }

    fn save(store: &Store, all: &[VoiceClone]) -> Result<()> {
        store.kv_set(KEY, &serde_json::to_string(all)?)
    }

    #[test]
    fn a_person_who_reads_every_text_gets_a_copy_that_can_be_deleted() {
        let (home, store, studio) = (tempfile::tempdir().unwrap(), Store::in_memory().unwrap(), Studio::default());
        let started = studio.start(&store, "  Ana  Cruz ", false).unwrap();
        let (id, texts) = (started["id"].as_str().unwrap().to_string(), texts(&started));
        assert!(texts[0].starts_with("My name is Ana Cruz. I agree that Heron may copy my voice."));
        assert_eq!(studio.take(&store, home.path(), &id, 0, said(&texts[0], 120.0)).unwrap(), None);
        assert_eq!(studio.take(&store, home.path(), &id, 1, said(&texts[1], 125.0)).unwrap(), None);
        assert!(list(&store).is_empty(), "nothing is kept before the last text");
        let made = studio.take(&store, home.path(), &id, 2, said(&texts[2], 118.0)).unwrap().unwrap();
        assert_eq!((made.title().as_str(), made.agreed.as_str(), made.mine), ("Ana Cruz (cloned)", texts[0].as_str(), false));
        let clip = folder(home.path()).join(format!("{id}.wav"));
        assert!(speech::pocket_voice_ok(&clip, &id), "the engine takes the recording");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&clip).unwrap().permissions().mode() & 0o777, 0o600);
        }
        check(&store, &made.voice()).unwrap();
        assert!(remove(&store, home.path(), &id).unwrap());
        assert!(!clip.exists() && list(&store).is_empty() && check(&store, &made.voice()).is_err());
        assert!(!remove(&store, home.path(), &id).unwrap());
    }

    #[test]
    fn deleting_a_copy_keeps_one_that_is_saved_meanwhile() {
        let (home, store) = (tempfile::tempdir().unwrap(), Store::in_memory().unwrap());
        let copy = |id: &str| VoiceClone { id: format!("{CLONE}{id}"), name: id.into(), mine: true, made_at: 0, agreed: String::new() };
        for round in 0..300 {
            save(&store, &[copy("old")]).unwrap();
            let start = std::sync::Barrier::new(2);
            std::thread::scope(|s| {
                s.spawn(|| {
                    start.wait();
                    store.try_kv_update(KEY, |saved| {
                        let mut all: Vec<VoiceClone> = serde_json::from_str(&saved.unwrap())?;
                        all.push(copy("new"));
                        Ok(serde_json::to_string(&all)?)
                    }).unwrap();
                });
                start.wait();
                assert!(remove(&store, home.path(), &copy("old").id).unwrap());
            });
            assert_eq!(list(&store).iter().map(|c| c.name.as_str()).collect::<Vec<_>>(), ["new"], "round {round}");
        }
    }

    #[test]
    fn a_recording_that_cannot_be_kept_whole_leaves_nothing_and_the_page_can_be_read_again() {
        let (home, store, studio) = (tempfile::tempdir().unwrap(), Store::in_memory().unwrap(), Studio::default());
        let started = studio.start(&store, "Ana", false).unwrap();
        let (id, texts) = (started["id"].as_str().unwrap().to_string(), texts(&started));
        for (page, text) in texts.iter().take(2).enumerate() {
            studio.take(&store, home.path(), &id, page, said(text, 120.0)).unwrap();
        }
        let files = || std::fs::read_dir(folder(home.path())).map(|all| all.flatten().map(|f| f.file_name().to_string_lossy().into_owned()).collect::<Vec<_>>()).unwrap_or_default();
        let last = || studio.take(&store, home.path(), &id, 2, said(&texts[2], 120.0));
        // The checksum beside the recording cannot be written.
        let taken = folder(home.path()).join(format!("{id}.sha256"));
        std::fs::create_dir_all(&taken).unwrap();
        assert!(last().is_err());
        assert_eq!(files(), [format!("{id}.sha256")]);
        std::fs::remove_dir(&taken).unwrap();
        // The list cannot be saved.
        store.execute_batch_for_test("CREATE TEMP TRIGGER stuck BEFORE INSERT ON kv WHEN new.k='voice_clones' BEGIN SELECT RAISE(ABORT, 'disk full'); END;");
        assert!(last().is_err());
        assert_eq!(files(), Vec::<String>::new());
        store.execute_batch_for_test("DROP TRIGGER stuck;");
        assert!(last().unwrap().is_some());
        assert_eq!(list(&store).len(), 1);
        // One that was left when Heron stopped goes later. What is on the list, and the engine's own files, stay.
        std::fs::write(folder(home.path()).join("clone-lost.wav"), "x").unwrap();
        std::fs::write(folder(home.path()).join("engine.onnx"), "x").unwrap();
        sweep(&store, home.path(), Duration::from_secs(3600)).unwrap();
        assert_eq!(files().len(), 4);
        sweep(&store, home.path(), Duration::ZERO).unwrap();
        let mut left = files();
        left.sort();
        assert_eq!(left, [format!("{id}.sha256"), format!("{id}.wav"), "engine.onnx".into()]);
    }

    #[test]
    fn another_voice_other_words_and_old_words_are_refused() {
        let (home, store, studio) = (tempfile::tempdir().unwrap(), Store::in_memory().unwrap(), Studio::default());
        let started = studio.start(&store, "Ana", false).unwrap();
        let (id, texts) = (started["id"].as_str().unwrap().to_string(), texts(&started));
        let take = |page: usize, sound: Vec<f32>| studio.take(&store, home.path(), &id, page, sound);
        assert!(why(take(0, said("Four score and seven years ago", 120.0))).contains("exactly"));
        for no in ["disagree", "do not agree", "don't agree"] {
            assert!(why(take(0, said(&texts[0].replace("agree", no), 120.0))).contains("exactly"), "it has to be a yes: {no}");
        }
        assert!(why(take(1, said(&texts[1], 120.0))).contains("Start again"), "the yes comes first");
        assert!(why(take(0, vec![0.0; RATE * 6])).contains("quiet"));
        assert!(why(take(0, said(&texts[0], 120.0)[..RATE].to_vec())).contains("whole text"));
        take(0, said(&texts[0], 120.0)).unwrap();
        assert!(why(take(1, said(&texts[1], 300.0))).contains("same person"));
        take(1, said(&texts[1], 120.0)).unwrap();
        // The words of a session that was replaced are no longer good.
        studio.start(&store, "Ana", false).unwrap();
        assert!(why(take(2, said(&texts[2], 120.0))).contains("Start again"));
        assert!(list(&store).is_empty() && !folder(home.path()).exists());
    }

    #[test]
    fn only_the_scripted_name_can_be_heard_differently_on_the_consent_page() {
        for name in ["Don", "Don West", "No", "Not", "Never", "Agree", "Copy"] {
            let page = &pages(name, false)[0];
            assert!(was_read(page, name, &page.text));
            for refusal in ["don't agree", "don’t agree", "do not agree", "never agree", "disagree"] {
                assert!(!was_read(page, name, &page.text.replace("I agree", &format!("I {refusal}"))), "{name}");
            }
            assert!(!was_read(page, name, &format!("{} No.", page.text)));
            assert!(!was_read(page, name, &page.text.replace("may copy", "may not copy")));
        }
        let mine = &pages("Don", true)[0];
        assert!(!was_read(mine, "Don", &mine.text.replace("I agree", "I don't agree")));
        assert!(!was_read(mine, "Don", &mine.text.replace("my own voice", "someone else's voice")));
    }

    #[test]
    fn the_words_change_and_one_may_be_misheard() {
        let (a, b) = (pages("Ana", true), pages("Ana", true));
        assert_ne!(a, b);
        for page in &a {
            assert!(was_read(page, "Ana", &page.text.to_uppercase().replace('.', "")));
            assert!(was_read(page, "Ana", &page.text.replace(page.words[0], "something")));
            assert!(!was_read(page, "Ana", &page.text.replace(page.words[0], "something").replace(page.words[1], "else")));
            let nearly = page.words.iter().fold(page.text.clone(), |t, w| t.replace(w, &format!("{w}s")));
            assert!(was_read(page, "Ana", &nearly), "{nearly}");
        }
        // By chance two texts share three of their four words once in 500 times, so this looks for two that don't.
        let other = std::iter::repeat_with(|| pages("Ana", true).remove(0)).find(|p| a[0].words.iter().filter(|w| p.words.contains(w)).count() < 3).unwrap();
        assert!(!was_read(&a[0], "Ana", &other.text), "yesterday's recording");
        let all: std::collections::HashSet<_> = WORDS.iter().collect();
        assert_eq!(all.len(), WORDS.len());
        assert!(WORDS.iter().all(|a| WORDS.iter().filter(|b| close(a, b)).count() == 1), "no word passes for another");
        assert!(close("tiger", "tier") && close("tiger", "tigers") && close("tiger", "tigar") && !close("rocket", "jacket") && !close("lemon", ""));
        // A name that is spelled another way does not stand in the way.
        let don = &pages("Don", false)[0];
        assert!(was_read(don, "Don", &don.text));
        let page = &pages("Siobhán", false)[0];
        assert!(was_read(page, "Siobhán", &page.text.replace("Siobhán", "Shivon")));
    }

    #[test]
    fn there_is_a_limit_and_a_name() {
        let (store, studio) = (Store::in_memory().unwrap(), Studio::default());
        assert!(studio.start(&store, "  ", true).is_err() && studio.start(&store, &"a".repeat(41), true).is_err());
        let one = VoiceClone { id: "clone-x".into(), name: "A".into(), mine: true, made_at: 0, agreed: String::new() };
        save(&store, &vec![one; MAX]).unwrap();
        assert!(studio.start(&store, "Ana", false).is_err());
        assert_eq!(mean().len(), 256);
    }

    /// With the real files: `HERON_TEST_CLONE_HOME` is a home with the engine in it, `HERON_TEST_CLONE_CLIPS` a folder with
    /// `a1.wav` and `a2.wav` of one person and `b.wav` of another, at 24 kHz.
    #[cfg(feature = "pocket")]
    #[test]
    #[ignore = "needs the downloaded engine and three recordings"]
    fn the_real_engine_tells_people_apart_and_speaks() {
        let home = PathBuf::from(std::env::var("HERON_TEST_CLONE_HOME").unwrap());
        let clips = PathBuf::from(std::env::var("HERON_TEST_CLONE_CLIPS").unwrap());
        assert!(ready(&home));
        let read = |f: &str| sherpa_onnx::Wave::read(clips.join(f).to_str().unwrap()).unwrap().samples().to_vec();
        let print = |s: &[f32]| crate::pocket::voice_print(&home, s).unwrap();
        let (a1, a2, b) = (read("a1.wav"), read("a2.wav"), read("b.wav"));
        let (same, other) = (alike(&print(&a1), &print(&a2)), alike(&print(&a1), &print(&b)));
        eprintln!("same {same:.2}, other {other:.2}");
        assert!(same >= SAME_VOICE && other < SAME_VOICE);
        let _ = std::fs::remove_file(folder(&home).join("clone-test.wav"));
        let _ = std::fs::remove_file(folder(&home).join("clone-test.sha256"));
        keep(&home, "clone-test", &[a1.clone(), a2]).unwrap();
        let clip = folder(&home).join("clone-test.wav");
        crate::qwen::forget(&clip).unwrap();
        let closer = crate::qwen::ready(&home) && crate::qwen::program().is_some();
        for turn in 0..3 {
            // The first sentence is Pocket's. Then the closer engine has had time to prepare, when it is here.
            if turn == 1 && closer {
                let began = Instant::now();
                while !clip.with_extension("qwen.bin").exists() {
                    assert!(began.elapsed() < Duration::from_secs(120), "the voice was never prepared");
                    std::thread::sleep(Duration::from_millis(200));
                }
                eprintln!("prepared after {:.1} s", began.elapsed().as_secs_f32());
                std::thread::sleep(Duration::from_millis(200));
            }
            let started = Instant::now();
            let voice = AgentVoice { engine: POCKET.into(), voice_id: "clone-test".into() };
            let (plan, why) = speech::prepare(&home, &voice, false).unwrap();
            assert_eq!(why, None);
            let speaker = speech::Speaker::open(&home, &plan, "").unwrap().unwrap();
            let said: Vec<f32> = speaker.sentences("The pictures are smaller now, so the website loads faster.").iter().flat_map(|s| speaker.render(s).unwrap()).collect();
            let (took, likeness) = (started.elapsed().as_secs_f32(), alike(&print(&a1), &print(&said)));
            eprintln!("{:.1} s of speech in {took:.1} s, likeness {likeness:.2}", said.len() as f32 / RATE as f32);
            assert!(turn == 0 || !closer || likeness > 0.7, "that was not the closer engine");
            assert!(said.len() > RATE);
        }
        // The copy reads the texts itself, and the real checks listen.
        let voice = AgentVoice { engine: POCKET.into(), voice_id: "clone-test".into() };
        let (plan, _) = speech::prepare(&home, &voice, false).unwrap();
        let speaker = speech::Speaker::open(&home, &plan, "").unwrap().unwrap();
        let read = |text: &str| speaker.sentences(text).iter().flat_map(|s| speaker.render(s).unwrap()).collect::<Vec<f32>>();
        let (store, studio) = (Store::in_memory().unwrap(), Studio { session: Default::default(), ears: crate::pocket::voice_print, words: crate::pocket::words });
        let started = studio.start(&store, "Ana", true).unwrap();
        let (id, texts) = (started["id"].as_str().unwrap().to_string(), texts(&started));
        assert!(why(studio.take(&store, &home, &id, 0, a1.clone())).contains("missing"), "any other recording");
        for (page, text) in texts.iter().enumerate() {
            let sound = read(text);
            eprintln!("{text}\n  heard: {}", crate::pocket::words(&home, &sound).unwrap());
            assert_eq!(studio.take(&store, &home, &id, page, sound).unwrap().is_some(), page + 1 == PAGES);
        }
        assert!(remove(&store, &home, &id).unwrap());
    }
}
