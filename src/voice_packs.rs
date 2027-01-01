//! Downloading and removing voices and voice engines (`/api/voices/packs`).
//!
//! The app comes with the files in `packaging/macos/kokoro-starter.txt`. The owner downloads the
//! rest: one accent at a time, one voice, or all. Names, checksums and the address come only from
//! this build, so a request picks among them and never supplies one. A file is written beside its
//! place, checked against its pin, and only then moved there. One download runs at a time.
//! An engine ([`ENGINES`]) speaks with voices copied from a person ([`crate::voice_clones`]).

use crate::qwen::{self, QWEN};
use crate::speech::{self, KOKORO_FILE, POCKET_FILES};
use crate::voice_clones::{self, SPEAKER_FILE, SPEAKER_SHA256, WORDS_FILES};
use crate::voices::{AgentVoice, KOKORO, POCKET};
use futures_util::StreamExt;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// The commit of the public repository whose files match `packaging/macos/kokoro.sha256`. Kept
/// equal to `KOKORO_REVISION` in `packaging/macos/build-app.sh` by a test.
const SOURCE: &str = "https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX/resolve/1939ad2a8e416c0acfeecc08a694d14ef25f2231";
/// Every voice file has this size, and the model this one.
const VOICE_BYTES: u64 = 522_240;
const MODEL_BYTES: u64 = 86_033_585;
/// Where Pocket's files are published.
const RELEASES: &str = "https://github.com/k2-fsa/sherpa-onnx/releases/download";

/// Name, size and SHA-256 of a file of an engine.
type EngineFile = (&'static str, u64, &'static str);

const POCKET_ARCHIVE: &str = "sherpa-onnx-pocket-tts-int8-2026-01-26.tar.bz2";
/// What hears the words of a reading.
const WORDS_ARCHIVE: &str = "sherpa-onnx-nemo-parakeet_tdt_ctc_110m-en-36000-int8.tar.bz2";

/// An engine that is not part of the app. What it says of itself is shown before the download.
struct Engine {
    id: &'static str,
    title: &'static str,
    about: &'static str,
    languages: &'static str,
    /// Of memory, while it speaks.
    memory: u64,
    credit: &'static str,
    files: &'static [EngineFile],
}

const ENGINES: &[Engine] = &[
    Engine {
        id: POCKET,
        title: "Pocket TTS",
        about: "Clones a voice from a short reading. The copy sounds related to the person, not the same.",
        languages: "English",
        memory: 650_000_000,
        credit: "Pocket TTS by Kyutai and Parakeet by NVIDIA, both CC BY 4.0",
        files: &[
            (SPEAKER_FILE, 26_534_404, SPEAKER_SHA256),
            (WORDS_ARCHIVE, 104_337_827, "17f945007b52ccd8b7200ffc7c5652e9e8e961dfdf479cefcabd06cf5703630b"),
            (POCKET_ARCHIVE, 98_337_865, "f4da7c7bd465f7b91e89191487fe90504396a51d6f0bcf94d0787633e2657293"),
        ],
    },
    // It speaks the copies that Pocket's voice check let through, and Pocket steps in when it can't, so Pocket comes with it.
    Engine {
        id: QWEN,
        title: "Qwen3-TTS",
        about: "Makes copies sound much closer to the person, though still not the same. The copies you have get closer too.",
        languages: "English, Spanish, French, German, Italian, Portuguese, Russian, Chinese, Japanese and Korean",
        memory: 4_000_000_000,
        credit: "Qwen3-TTS by Alibaba's Qwen team, Apache 2.0",
        files: qwen::FILES,
    },
];

/// Below this much memory, an engine that needs gigabytes comes with a warning. A 16 GB Mac reports all of its 16.
const ROOMY: u64 = 15 << 30;

impl Engine {
    fn folder(&self, home: &Path) -> PathBuf {
        if self.id == QWEN { qwen::folder(home) } else { crate::voice_clones::folder(home) }
    }

    fn installed(&self, home: &Path) -> bool {
        if self.id == QWEN { qwen::ready(home) } else { crate::voice_clones::ready(home) }
    }

    fn available(&self) -> bool {
        crate::voices::engine_linked(POCKET) && (self.id != QWEN || qwen::program().is_some())
    }

    /// Said before the download, on a Mac with `memory` bytes that will have a hard time.
    fn warning(&self, memory: Option<u64>) -> Option<String> {
        let memory = memory.filter(|m| *m < ROOMY && self.memory > 2_000_000_000)?;
        Some(format!("Your Mac has {} GB of memory, and 16 GB or more is best for this one. Other apps may slow down while a copy speaks.", memory.div_ceil(1 << 30)))
    }
}

fn pocket() -> &'static Engine {
    &ENGINES[0]
}

fn engine_file(name: &str) -> Option<&'static EngineFile> {
    ENGINES.iter().flat_map(|e| e.files).find(|f| f.0 == name)
}

/// How often one file is asked for before the download gives up.
const TRIES: u32 = 3;

/// Pack ids, titles, and the letter their voices' ids start with.
const PACKS: &[(&str, &str, char)] = &[
    ("american", "American English", 'a'),
    ("british", "British English", 'b'),
    ("spanish", "Spanish", 'e'),
    ("french", "French", 'f'),
    ("hindi", "Hindi", 'h'),
    ("italian", "Italian", 'i'),
    ("japanese", "Japanese", 'j'),
    ("portuguese", "Portuguese", 'p'),
    ("chinese", "Chinese", 'z'),
];

/// What to download or remove.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Want {
    All,
    Pack(String),
    Voice(String),
    Engine(String),
}

#[derive(Debug, PartialEq, Eq)]
pub enum StartError {
    /// This build has not the engine that speaks it.
    Unavailable,
    Unknown,
    Busy,
    /// Another engine that is here can't do without it.
    Needed,
    Disk(String),
}

/// Where files come from and what each must be. Tests bring their own.
#[derive(Clone)]
struct Source {
    base: String,
    releases: String,
    qwen: String,
    available: bool,
    bundled: Option<PathBuf>,
    pin: fn(&str) -> Option<String>,
    size: fn(&str) -> u64,
    retry_after: Duration,
}

impl Source {
    fn real() -> Self {
        Source {
            base: SOURCE.into(),
            releases: RELEASES.into(),
            qwen: qwen::SOURCE.into(),
            available: crate::voices::engine_linked(KOKORO),
            bundled: speech::bundled_dir(),
            pin: |file| match file.strip_suffix(".bin") {
                Some(id) => speech::kokoro_voice_pin(id).map(String::from),
                None if file == KOKORO_FILE => Some(speech::KOKORO_SHA256.to_string()),
                None => engine_file(file).map(|f| f.2.to_string()),
            },
            size: |file| if file == KOKORO_FILE { MODEL_BYTES } else { engine_file(file).map_or(VOICE_BYTES, |f| f.1) },
            retry_after: Duration::from_secs(1),
        }
    }

    fn url(&self, file: &str) -> String {
        if qwen::FILES.iter().any(|f| f.0 == file) {
            return format!("{}/{file}", self.qwen);
        }
        if engine_file(file).is_some() {
            // Spelled as it is published.
            let release = match file {
                SPEAKER_FILE => "speaker-recongition-models",
                WORDS_ARCHIVE => "asr-models",
                _ => "tts-models",
            };
            return format!("{}/{release}/{file}", self.releases);
        }
        format!("{}/{}/{file}", self.base, if file == KOKORO_FILE { "onnx" } else { "voices" })
    }

    /// Whether `file` is on this computer and matches its pin.
    fn here(&self, home: &Path, file: &str) -> bool {
        let Some(pin) = (self.pin)(file) else { return false };
        self.bundled.iter().chain([&downloads(home)]).any(|dir| speech::file_matches_pin(&dir.join(file), &pin))
    }
}

/// A file to download, and the folder it goes to.
type Missing = (PathBuf, String);

fn downloads(home: &Path) -> PathBuf {
    home.join("voices").join(KOKORO)
}

fn bank(id: &str) -> String {
    format!("{id}.bin")
}

fn voices_of(want: &Want) -> Option<Vec<&'static str>> {
    let all = crate::voices::kokoro_voices().iter().copied();
    let picked: Vec<&'static str> = match want {
        Want::All => all.collect(),
        Want::Pack(id) => {
            let letter = PACKS.iter().find(|p| p.0 == id)?.2;
            all.filter(|v| v.starts_with(letter)).collect()
        }
        Want::Voice(id) => {
            let id = crate::voices::current_kokoro_id(id);
            all.filter(|v| *v == id).collect()
        }
        Want::Engine(_) => return None,
    };
    (!picked.is_empty()).then_some(picked)
}

struct Job {
    id: u64,
    want: Want,
    files: usize,
    done_files: usize,
    /// Of files that are finished, and of the one under way.
    finished: u64,
    current: u64,
    bytes: u64,
    state: &'static str,
    error: Option<String>,
    task: Option<tokio::task::AbortHandle>,
}

impl Job {
    fn json(&self) -> Value {
        let (pack, voice, engine) = match &self.want {
            Want::All => (Some("all"), None, None),
            Want::Pack(id) => (Some(id.as_str()), None, None),
            Want::Voice(id) => (None, Some(id.as_str()), None),
            Want::Engine(id) => (None, None, Some(id.as_str())),
        };
        json!({
            "id": self.id, "pack": pack, "voice_id": voice, "engine": engine, "files": self.files, "done_files": self.done_files,
            "received": (self.finished + self.current).min(self.bytes), "bytes": self.bytes, "state": self.state, "error": self.error,
        })
    }
}

/// The one voice download: running, or how the last one ended.
pub struct VoicePacks {
    source: Source,
    job: Arc<Mutex<Option<Job>>>,
}

impl Default for VoicePacks {
    fn default() -> Self {
        VoicePacks { source: Source::real(), job: Default::default() }
    }
}

impl VoicePacks {
    /// Every pack with what is missing from it, and the download. Reads files, so call it where
    /// blocking is fine.
    pub fn status(&self, home: &Path) -> Value {
        let model = if self.source.here(home, KOKORO_FILE) { 0 } else { (self.source.size)(KOKORO_FILE) };
        let mut missing_in_all = 0;
        let mut bytes_in_all = 0;
        let packs: Vec<Value> = PACKS
            .iter()
            .map(|(id, title, _)| {
                let voices = voices_of(&Want::Pack((*id).into())).unwrap_or_default();
                let missing: Vec<&str> = voices.iter().copied().filter(|v| !self.source.here(home, &bank(v))).collect();
                let bytes: u64 = missing.iter().map(|v| (self.source.size)(&bank(v))).sum();
                missing_in_all += missing.len();
                bytes_in_all += bytes;
                // Those in the app itself can't be removed.
                let removable = voices.iter().filter(|v| downloads(home).join(bank(v)).exists()).count();
                json!({"id": id, "title": title, "voices": voices.len(), "missing": missing.len(), "removable": removable, "bytes": if missing.is_empty() { 0 } else { bytes + model }})
            })
            .collect();
        let engines: Vec<Value> = ENGINES
            .iter()
            .map(|e| {
                let missing = self.engine_needs(home, e);
                // What is here already is not downloaded again. An engine that is all here still says how large it is.
                let bytes: u64 = if missing.is_empty() { e.files.iter().map(|f| f.1).sum() } else { missing.iter().map(|(_, f)| (self.source.size)(f)).sum() };
                json!({
                    "id": e.id, "title": e.title, "about": e.about, "languages": e.languages, "bytes": bytes, "memory": e.memory,
                    "credit": e.credit, "available": e.available(), "installed": e.installed(home), "warning": e.warning(qwen::memory()),
                })
            })
            .collect();
        let job = self.job.lock().unwrap().as_ref().map(Job::json);
        json!({
            "available": self.source.available, "packs": packs, "engines": engines, "missing": missing_in_all,
            "bytes": bytes_in_all + model, "job": job,
        })
    }

    fn engine_needs(&self, home: &Path, engine: &Engine) -> Vec<Missing> {
        let part = |file: &str| match file {
            SPEAKER_FILE => voice_clones::speaker_ready(home),
            WORDS_ARCHIVE => voice_clones::words_ready(home),
            _ => speech::pocket_files_ok(&voice_clones::folder(home)),
        };
        let mut missing: Vec<Missing> = pocket().files.iter().filter(|f| !part(f.0)).map(|f| (pocket().folder(home), f.0.to_string())).collect();
        if engine.id == QWEN {
            // Each file was checked before it came to its place, so its size is enough to know it by.
            let here = |file: &str| std::fs::metadata(engine.folder(home).join(file)).is_ok_and(|m| m.len() == (self.source.size)(file));
            missing.extend(engine.files.iter().filter(|f| !here(f.0)).map(|f| (engine.folder(home), f.0.to_string())));
        }
        missing
    }

    /// The files that `want` still misses.
    fn needs(&self, home: &Path, want: &Want) -> Result<Vec<Missing>, StartError> {
        if let Want::Engine(id) = want {
            let engine = ENGINES.iter().find(|e| e.id == id).ok_or(StartError::Unknown)?;
            if !self.source.available || !(cfg!(test) || engine.available()) {
                return Err(StartError::Unavailable);
            }
            return Ok(self.engine_needs(home, engine));
        }
        if !self.source.available {
            return Err(StartError::Unavailable);
        }
        let voices = voices_of(want).ok_or(StartError::Unknown)?;
        // The model first: without it no voice speaks. A build outside the app may not have it.
        Ok(std::iter::once(KOKORO_FILE.to_string()).chain(voices.into_iter().map(bank)).filter(|f| !self.source.here(home, f)).map(|f| (downloads(home), f)).collect())
    }

    /// Delete what was downloaded for `want`, except the voices in `used`. Recordings of people stay when their
    /// engine goes, and speak again when it is back. Reads files, so call it where blocking is fine.
    pub fn remove(&self, home: &Path, want: &Want, used: &[AgentVoice]) -> Result<(), StartError> {
        // Held, so that no download starts meanwhile.
        let slot = self.job.lock().unwrap();
        if slot.as_ref().is_some_and(|j| j.state == "running") {
            return Err(StartError::Busy);
        }
        let paths: Vec<PathBuf> = match want {
            Want::Engine(id) if id == QWEN => qwen::FILES.iter().map(|f| qwen::folder(home).join(f.0)).collect(),
            Want::Engine(id) if id == POCKET && qwen::ready(home) => return Err(StartError::Needed),
            Want::Engine(id) if id == POCKET => {
                let (dir, words) = (voice_clones::folder(home), voice_clones::words_folder(home));
                let files = POCKET_FILES.iter().map(|(f, _)| *f).chain([SPEAKER_FILE, LICENSE]).map(|f| dir.join(f));
                files.chain(WORDS_FILES.iter().map(|(f, _)| words.join(f))).collect()
            }
            _ => {
                let voices = voices_of(want).ok_or(StartError::Unknown)?;
                let used = |id: &str| used.iter().any(|u| u.engine == KOKORO && crate::voices::current_kokoro_id(&u.voice_id) == id);
                voices.into_iter().filter(|v| !used(v)).map(|v| downloads(home).join(bank(v))).collect()
            }
        };
        for path in paths {
            match std::fs::remove_file(&path) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(StartError::Disk(e.to_string())),
                _ => {}
            }
        }
        if matches!(want, Want::Engine(_)) {
            crate::pocket::forget();
        }
        Ok(())
    }

    /// Start downloading what `want` still misses. Call it on the async runtime.
    pub fn start(&self, home: &Path, want: Want) -> Result<(), StartError> {
        let files = self.needs(home, &want)?;
        let mut slot = self.job.lock().unwrap();
        if slot.as_ref().is_some_and(|j| j.state == "running") {
            return Err(StartError::Busy);
        }
        let id = slot.as_ref().map_or(1, |j| j.id + 1);
        let closer = want == Want::Engine(QWEN.into());
        let mut job = Job {
            id,
            want,
            files: files.len(),
            done_files: 0,
            finished: 0,
            current: 0,
            bytes: files.iter().map(|(_, f)| (self.source.size)(f)).sum(),
            state: "running",
            error: None,
            task: None,
        };
        let (source, shared, home) = (self.source.clone(), self.job.clone(), home.to_path_buf());
        let task = tokio::spawn(async move {
            let result = fetch_all(&source, &files, id, &shared).await;
            if closer && result.is_ok() {
                qwen::prepare_all(&home);
            }
            update(&shared, id, |j| {
                j.state = if result.is_ok() { "done" } else { "failed" };
                j.error = result.err();
                j.task = None;
            });
        });
        job.task = Some(task.abort_handle());
        *slot = Some(job);
        Ok(())
    }

    /// Stop the download. Voices that are already here stay. False when none is running.
    pub fn cancel(&self) -> bool {
        let mut slot = self.job.lock().unwrap();
        let Some(job) = slot.as_mut().filter(|j| j.state == "running") else { return false };
        job.state = "cancelled";
        if let Some(task) = job.task.take() {
            task.abort();
        }
        true
    }
}

/// Change the job if it is still this one and still running.
fn update(job: &Mutex<Option<Job>>, id: u64, change: impl FnOnce(&mut Job)) {
    let mut slot = job.lock().unwrap();
    if let Some(job) = slot.as_mut().filter(|j| j.id == id && j.state == "running") {
        change(job);
    }
}

/// Why a file did not arrive, and whether asking again can help.
struct Failed {
    why: String,
    again: bool,
}

async fn fetch_all(source: &Source, files: &[Missing], id: u64, job: &Mutex<Option<Job>>) -> Result<(), String> {
    let on_disk = |e: std::io::Error| disk_error(&e);
    let mut folders: Vec<PathBuf> = files.iter().filter_map(|(dir, f)| dir.join(f).parent().map(Path::to_path_buf)).collect();
    folders.dedup();
    // What a download left behind when Heron stopped in the middle of it.
    for dir in folders {
        std::fs::create_dir_all(&dir).map_err(on_disk)?;
        for entry in std::fs::read_dir(&dir).map_err(on_disk)?.flatten() {
            if entry.path().extension().is_some_and(|e| e == "part") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    let client = reqwest::Client::builder()
        .https_only(source.base.starts_with("https://"))
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(30))
        .build()
        .map_err(|e| format!("The download could not start: {e}"))?;
    for (dir, file) in files {
        let mut tries = 1;
        while let Err(failed) = fetch(source, &client, dir, file, id, job).await {
            if !failed.again || tries == TRIES {
                return Err(failed.why);
            }
            tokio::time::sleep(source.retry_after * tries).await;
            tries += 1;
        }
        update(job, id, |j| {
            j.done_files += 1;
            j.finished += (source.size)(file);
            j.current = 0;
        });
        if file.ends_with(".tar.bz2") {
            unpack(dir, file).await?;
        }
    }
    Ok(())
}

const LICENSE: &str = "LICENSE";

/// Take the engine's files out of the published archive, which goes away. Only the files named here are taken.
async fn unpack(dir: &Path, archive: &str) -> Result<(), String> {
    let archive_file = Part(dir.join(archive));
    // The names in the one archive begin with "./", which counts as a folder.
    let (to, before, files): (PathBuf, &str, Vec<&str>) = match archive {
        WORDS_ARCHIVE => (dir.join("words"), "./", WORDS_FILES.iter().map(|(f, _)| *f).collect()),
        _ => (dir.into(), "", POCKET_FILES.iter().map(|(f, _)| *f).chain([LICENSE]).collect()),
    };
    std::fs::create_dir_all(&to).map_err(|e| disk_error(&e))?;
    let mut tar = tokio::process::Command::new("tar");
    let top = archive.trim_end_matches(".tar.bz2");
    tar.arg("-xjf").arg(&archive_file.0).arg("-C").arg(&to).arg(format!("--strip-components={}", before.matches('/').count() + 1));
    tar.args(files.iter().map(|f| format!("{before}{top}/{f}"))).kill_on_drop(true);
    let done = tar.output().await.map_err(|e| format!("The voice engine could not be unpacked: {e}"))?;
    if !done.status.success() {
        return Err("The voice engine could not be unpacked. Is there enough free space?".into());
    }
    Ok(())
}

async fn fetch(source: &Source, client: &reqwest::Client, dir: &Path, file: &str, id: u64, job: &Mutex<Option<Job>>) -> Result<(), Failed> {
    let url = source.url(file);
    let host = url::Url::parse(&url).ok().and_then(|u| u.host_str().map(String::from)).unwrap_or_default();
    let offline = |_| Failed { why: format!("Heron could not reach {host}. Check your internet connection, then try again."), again: true };
    let on_disk = |e: std::io::Error| Failed { why: disk_error(&e), again: false };
    let pin = (source.pin)(file).ok_or_else(|| Failed { why: format!("{file} has no checksum in this Heron."), again: false })?;
    update(job, id, |j| j.current = 0);
    let reply = client.get(&url).send().await.map_err(offline)?;
    if !reply.status().is_success() {
        return Err(Failed { why: format!("{host} answered with an error ({}). Try again later.", reply.status().as_u16()), again: true });
    }
    let part = Part::create(dir.join(format!("{file}.{id}.part"))).map_err(on_disk)?;
    let mut out = std::fs::File::create(&part.0).map_err(on_disk)?;
    let mut hasher = Sha256::new();
    let mut received = 0u64;
    let wrong = || Failed { why: "A voice file arrived damaged, so Heron did not keep it. Try again.".into(), again: true };
    let mut body = reply.bytes_stream();
    while let Some(chunk) = body.next().await {
        let chunk = chunk.map_err(offline)?;
        received += chunk.len() as u64;
        if received > (source.size)(file) {
            return Err(wrong());
        }
        hasher.update(&chunk);
        out.write_all(&chunk).map_err(on_disk)?;
        update(job, id, |j| j.current = received);
    }
    let digest: String = hasher.finalize().iter().map(|b| format!("{b:02x}")).collect();
    if digest != pin {
        return Err(wrong());
    }
    out.sync_all().map_err(on_disk)?;
    drop(out);
    std::fs::rename(&part.0, dir.join(file)).map_err(on_disk)
}

fn disk_error(e: &std::io::Error) -> String {
    if e.kind() == std::io::ErrorKind::StorageFull {
        "There is not enough space on this Mac for the voices. Free some space, then try again.".into()
    } else {
        format!("The voices could not be saved: {e}")
    }
}

/// A file being written. It is removed when the download stops for any reason, a cancel included;
/// once moved to its place there is nothing left to remove.
struct Part(PathBuf);

impl Part {
    fn create(path: PathBuf) -> std::io::Result<Self> {
        match std::fs::remove_file(&path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(Part(path)),
        }
    }
}

impl Drop for Part {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use axum::extract::{Path as UrlPath, State};
    use axum::http::StatusCode;
    use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};

    /// A stand-in for the download site. Every file holds its own name.
    #[derive(Default)]
    pub(crate) struct Site {
        asked: AtomicUsize,
        /// This many requests fail first.
        down: AtomicUsize,
        damaged: std::sync::atomic::AtomicBool,
        /// Requests wait here forever.
        stuck: std::sync::atomic::AtomicBool,
    }

    async fn serve(State(site): State<Arc<Site>>, UrlPath((_, file)): UrlPath<(String, String)>) -> Result<Vec<u8>, StatusCode> {
        site.asked.fetch_add(1, SeqCst);
        if site.stuck.load(SeqCst) {
            std::future::pending::<()>().await;
        }
        if site.down.try_update(SeqCst, SeqCst, |n| n.checked_sub(1)).is_ok() {
            return Err(StatusCode::SERVICE_UNAVAILABLE);
        }
        Ok(if site.damaged.load(SeqCst) { file.to_uppercase() } else { file }.into_bytes())
    }

    async fn serve_deep(site: State<Arc<Site>>, UrlPath(file): UrlPath<String>) -> Result<Vec<u8>, StatusCode> {
        serve(site, UrlPath(("qwen".into(), file))).await
    }

    pub(crate) async fn packs() -> (VoicePacks, Arc<Site>) {
        let site = Arc::new(Site::default());
        let app = axum::Router::new().route("/{folder}/{file}", axum::routing::get(serve)).route("/qwen/{*file}", axum::routing::get(serve_deep)).with_state(site.clone());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let source = Source {
            releases: base.clone(),
            qwen: format!("{base}/qwen"),
            base,
            available: true,
            bundled: None,
            pin: |file| Some(speech::sha256_hex(file.as_bytes())),
            size: |file| file.len() as u64,
            retry_after: Duration::from_millis(1),
        };
        (VoicePacks { source, job: Default::default() }, site)
    }

    pub(crate) async fn finished(packs: &VoicePacks, home: &Path) -> Value {
        for _ in 0..1000 {
            let job = packs.status(home)["job"].clone();
            if job["state"] != "running" {
                return job;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        panic!("the download never ended");
    }

    const NOTHING: [&str; 0] = [];

    fn names(home: &Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(downloads(home)).map(|d| d.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect()).unwrap_or_default();
        names.sort();
        names
    }

    #[test]
    fn the_starter_set_covers_every_voice_heron_gives_out() {
        let starter: Vec<&str> = include_str!("../packaging/macos/kokoro-starter.txt").lines().collect();
        let real = Source::real();
        assert!(starter.contains(&KOKORO_FILE) && starter.contains(&"af_heart.bin"));
        for id in crate::voices::cast_ids() {
            assert!(starter.contains(&bank(id).as_str()), "{id} is given to agents, so it comes with the app");
        }
        assert!(starter.iter().all(|f| (real.pin)(f).is_some()));
    }

    #[test]
    fn every_voice_is_in_one_pack_and_has_a_checksum() {
        let mut packed: Vec<&str> = PACKS.iter().flat_map(|p| voices_of(&Want::Pack(p.0.into())).unwrap()).collect();
        let mut all = crate::voices::kokoro_voices().to_vec();
        packed.sort();
        all.sort();
        assert_eq!(packed, all);
        assert!(all.iter().all(|id| (Source::real().pin)(&bank(id)).is_some()));
    }

    #[test]
    fn the_app_and_the_download_use_the_same_revision() {
        let script = include_str!("../packaging/macos/build-app.sh");
        let (repo, revision) = SOURCE.trim_start_matches("https://huggingface.co/").split_once("/resolve/").unwrap();
        assert!(script.contains(&format!("KOKORO_REPO={repo}\n")));
        assert!(script.contains(&format!("KOKORO_REVISION:-{revision}")));
    }

    #[tokio::test]
    async fn a_pack_downloads_only_what_is_missing() {
        let home = tempfile::tempdir().unwrap();
        let (packs, site) = packs().await;
        packs.start(home.path(), Want::Voice("bf_emma".into())).unwrap();
        assert_eq!(finished(&packs, home.path()).await["state"], "done");
        assert_eq!(names(home.path()), ["bf_emma.bin", KOKORO_FILE], "the model comes with the first voice");
        packs.start(home.path(), Want::Pack("british".into())).unwrap();
        let job = finished(&packs, home.path()).await;
        assert_eq!((job["state"].clone(), job["files"].clone(), job["done_files"].clone()), (json!("done"), json!(7), json!(7)));
        assert_eq!(job["received"], job["bytes"]);
        assert_eq!(site.asked.load(SeqCst), 9);
        let status = packs.status(home.path());
        assert_eq!(status["packs"][1]["missing"], 0);
        assert_eq!(status["missing"], 46);
        packs.start(home.path(), Want::All).unwrap();
        assert_eq!(finished(&packs, home.path()).await["state"], "done");
        assert_eq!((packs.status(home.path())["missing"].clone(), packs.status(home.path())["bytes"].clone()), (json!(0), json!(0)));
    }

    #[tokio::test]
    async fn a_short_outage_is_ridden_out_and_a_long_one_can_be_tried_again() {
        let home = tempfile::tempdir().unwrap();
        let (packs, site) = packs().await;
        site.down.store(2, SeqCst);
        packs.start(home.path(), Want::Voice("ff_siwis".into())).unwrap();
        assert_eq!(finished(&packs, home.path()).await["state"], "done");
        site.down.store(3, SeqCst);
        packs.start(home.path(), Want::Pack("italian".into())).unwrap();
        let job = finished(&packs, home.path()).await;
        assert_eq!(job["state"], "failed");
        assert!(job["error"].as_str().unwrap().contains("503"));
        packs.start(home.path(), Want::Pack("italian".into())).unwrap();
        assert_eq!(finished(&packs, home.path()).await["state"], "done");
    }

    #[tokio::test]
    async fn an_unreachable_site_says_to_check_the_connection() {
        let home = tempfile::tempdir().unwrap();
        let (mut packs, _site) = packs().await;
        let closed = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap().local_addr().unwrap();
        packs.source.base = format!("http://{closed}");
        packs.start(home.path(), Want::All).unwrap();
        let job = finished(&packs, home.path()).await;
        assert!(job["error"].as_str().unwrap().contains("internet connection"));
    }

    #[tokio::test]
    async fn a_damaged_file_is_never_kept() {
        let home = tempfile::tempdir().unwrap();
        let (packs, site) = packs().await;
        site.damaged.store(true, SeqCst);
        packs.start(home.path(), Want::Voice("af_sky".into())).unwrap();
        let job = finished(&packs, home.path()).await;
        assert_eq!(job["state"], "failed");
        assert!(job["error"].as_str().unwrap().contains("damaged"));
        assert_eq!(names(home.path()), NOTHING);
    }

    #[tokio::test]
    async fn one_download_at_a_time_and_cancel_leaves_nothing_half_done() {
        let home = tempfile::tempdir().unwrap();
        let (packs, site) = packs().await;
        assert!(!packs.cancel());
        site.stuck.store(true, SeqCst);
        packs.start(home.path(), Want::All).unwrap();
        assert_eq!(packs.start(home.path(), Want::All), Err(StartError::Busy));
        assert!(packs.cancel());
        assert_eq!(packs.status(home.path())["job"]["state"], "cancelled");
        assert_eq!(names(home.path()), NOTHING);
        site.stuck.store(false, SeqCst);
        packs.start(home.path(), Want::Voice("af_sky".into())).unwrap();
        assert_eq!(finished(&packs, home.path()).await["state"], "done");
    }

    #[tokio::test]
    async fn downloaded_voices_can_be_removed_but_not_one_in_use() {
        let home = tempfile::tempdir().unwrap();
        let (packs, _site) = packs().await;
        packs.start(home.path(), Want::Pack("british".into())).unwrap();
        finished(&packs, home.path()).await;
        assert_eq!(packs.status(home.path())["packs"][1]["removable"], 8);
        let used = [AgentVoice { engine: KOKORO.into(), voice_id: "bf_emma".into() }];
        packs.remove(home.path(), &Want::Pack("british".into()), &used).unwrap();
        assert_eq!(names(home.path()), ["bf_emma.bin", KOKORO_FILE]);
        assert_eq!(packs.remove(home.path(), &Want::Engine("../x".into()), &[]), Err(StartError::Unknown));
    }

    #[tokio::test]
    async fn an_engine_that_cannot_be_unpacked_leaves_no_archive_and_removing_it_keeps_recordings() {
        let home = tempfile::tempdir().unwrap();
        let (packs, site) = packs().await;
        let dir = crate::voice_clones::folder(home.path());
        packs.start(home.path(), Want::Engine(POCKET.into())).unwrap();
        let job = finished(&packs, home.path()).await;
        assert_eq!((job["state"].clone(), job["engine"].clone()), (json!("failed"), json!("pocket")));
        assert!(job["error"].as_str().unwrap().contains("unpacked"), "the stand-in's archive is only a name: {job}");
        assert_eq!(site.asked.load(SeqCst), 2);
        std::fs::write(dir.join("clone-1.wav"), "x").unwrap();
        packs.remove(home.path(), &Want::Engine(POCKET.into()), &[]).unwrap();
        let left: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name()).collect();
        assert_eq!(left.iter().filter(|f| *f != "words").collect::<Vec<_>>(), ["clone-1.wav"]);
        assert_eq!(packs.status(home.path())["engines"][0]["installed"], false);
    }

    #[tokio::test]
    async fn the_closer_engine_downloads_only_what_is_missing_and_goes_without_the_other() {
        let home = tempfile::tempdir().unwrap();
        let (packs, site) = packs().await;
        let (closer, dir) = (Want::Engine(QWEN.into()), qwen::folder(home.path()));
        // Pocket is missing too, so it comes first. The stand-in's archive can't be unpacked.
        packs.start(home.path(), closer.clone()).unwrap();
        assert!(finished(&packs, home.path()).await["error"].as_str().unwrap().contains("unpacked"));
        assert_eq!(site.asked.load(SeqCst), 2);
        let missing = |packs: &VoicePacks| packs.engine_needs(home.path(), &ENGINES[1]).into_iter().filter(|(d, _)| *d == dir).collect::<Vec<_>>();
        let files = missing(&packs);
        assert_eq!(files.len(), qwen::FILES.len());
        fetch_all(&packs.source, &files, 0, &packs.job).await.unwrap();
        assert_eq!(std::fs::read(dir.join("speech_tokenizer/config.json")).unwrap(), b"speech_tokenizer/config.json");
        assert_eq!(missing(&packs), []);
        std::fs::remove_file(dir.join("vocab.json")).unwrap();
        assert_eq!(missing(&packs), [(dir.clone(), "vocab.json".into())], "what arrived before a cut is not asked for again");
        packs.remove(home.path(), &closer, &[]).unwrap();
        assert!(qwen::FILES.iter().all(|f| !dir.join(f.0).exists()));
    }

    #[test]
    fn pocket_stays_while_the_closer_engine_needs_it_and_a_small_mac_is_warned() {
        let home = tempfile::tempdir().unwrap();
        for (name, bytes, _) in qwen::FILES {
            let path = qwen::folder(home.path()).join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            // Holes only, so no gigabytes are written.
            std::fs::File::create(path).unwrap().set_len(*bytes).unwrap();
        }
        assert!(qwen::ready(home.path()));
        assert_eq!(VoicePacks::default().remove(home.path(), &Want::Engine(POCKET.into()), &[]), Err(StartError::Needed));
        let warning = |engine: usize, gb: u64| ENGINES[engine].warning(Some(gb << 30));
        assert!(warning(1, 8).unwrap().starts_with("Your Mac has 8 GB"));
        assert_eq!((warning(1, 16), warning(0, 8), ENGINES[1].warning(None)), (None, None, None));
    }

    /// Downloads 230 MB, or 2.5 GB more with `HERON_TEST_ENGINE=qwen`. `HERON_TEST_CLONE_HOME` is the home it goes to.
    #[tokio::test]
    #[ignore = "downloads the real engine"]
    async fn the_real_engine_arrives_and_is_ready() {
        let home = PathBuf::from(std::env::var("HERON_TEST_CLONE_HOME").unwrap());
        let packs = VoicePacks { source: Source { available: true, ..Source::real() }, job: Default::default() };
        let wanted = std::env::var("HERON_TEST_ENGINE").unwrap_or(POCKET.into());
        packs.start(&home, Want::Engine(wanted.clone())).unwrap();
        while packs.status(&home)["job"]["state"] == "running" {
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let status = packs.status(&home);
        let engine = status["engines"].as_array().unwrap().iter().find(|e| e["id"] == wanted.as_str()).unwrap();
        assert_eq!((&status["job"]["error"], &engine["installed"]), (&Value::Null, &json!(true)));
    }

    #[tokio::test]
    async fn only_known_names_are_downloaded() {
        let home = tempfile::tempdir().unwrap();
        let (mut packs, site) = packs().await;
        for want in [Want::Pack("../x".into()), Want::Voice("../../x".into()), Want::Voice(String::new()), Want::Engine("../x".into())] {
            assert_eq!(packs.start(home.path(), want), Err(StartError::Unknown));
        }
        packs.source.available = false;
        assert_eq!(packs.start(home.path(), Want::All), Err(StartError::Unavailable));
        assert_eq!(site.asked.load(SeqCst), 0);
    }
}
