//! Downloading Kokoro voices from Settings (`/api/voices/packs`).
//!
//! The app comes with the files in `packaging/macos/kokoro-starter.txt`. The owner downloads the
//! rest: one accent at a time, one voice, or all. Names, checksums and the address come only from
//! this build, so a request picks among them and never supplies one. A file is written beside its
//! place, checked against its pin, and only then moved there. One download runs at a time.

use crate::speech::{self, KOKORO_FILE};
use crate::voices::KOKORO;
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
const HOST: &str = "huggingface.co";
/// Every voice file has this size, and the model this one.
const VOICE_BYTES: u64 = 522_240;
const MODEL_BYTES: u64 = 86_033_585;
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

/// What to download.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Want {
    All,
    Pack(String),
    Voice(String),
}

#[derive(Debug, PartialEq, Eq)]
pub enum StartError {
    /// This build has no Kokoro.
    Unavailable,
    Unknown,
    Busy,
}

/// Where files come from and what each must be. Tests bring their own.
#[derive(Clone)]
struct Source {
    base: String,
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
            available: crate::voices::engine_linked(KOKORO),
            bundled: speech::bundled_dir(),
            pin: |file| match file.strip_suffix(".bin") {
                Some(id) => speech::kokoro_voice_pin(id).map(String::from),
                None => (file == KOKORO_FILE).then(|| speech::KOKORO_SHA256.to_string()),
            },
            size: |file| if file == KOKORO_FILE { MODEL_BYTES } else { VOICE_BYTES },
            retry_after: Duration::from_secs(1),
        }
    }

    fn url(&self, file: &str) -> String {
        format!("{}/{}/{file}", self.base, if file == KOKORO_FILE { "onnx" } else { "voices" })
    }

    /// Whether `file` is on this computer and matches its pin.
    fn here(&self, home: &Path, file: &str) -> bool {
        let Some(pin) = (self.pin)(file) else { return false };
        self.bundled.iter().chain([&downloads(home)]).any(|dir| speech::file_matches_pin(&dir.join(file), &pin))
    }
}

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
        let (pack, voice) = match &self.want {
            Want::All => (Some("all"), None),
            Want::Pack(id) => (Some(id.as_str()), None),
            Want::Voice(id) => (None, Some(id.as_str())),
        };
        json!({
            "id": self.id, "pack": pack, "voice_id": voice, "files": self.files, "done_files": self.done_files,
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
                json!({"id": id, "title": title, "voices": voices.len(), "missing": missing.len(), "bytes": if missing.is_empty() { 0 } else { bytes + model }})
            })
            .collect();
        let job = self.job.lock().unwrap().as_ref().map(Job::json);
        json!({
            "available": self.source.available, "packs": packs, "missing": missing_in_all,
            "bytes": bytes_in_all + model, "job": job,
        })
    }

    /// Start downloading what `want` still misses. Call it on the async runtime.
    pub fn start(&self, home: &Path, want: Want) -> Result<(), StartError> {
        if !self.source.available {
            return Err(StartError::Unavailable);
        }
        let voices = voices_of(&want).ok_or(StartError::Unknown)?;
        let mut slot = self.job.lock().unwrap();
        if slot.as_ref().is_some_and(|j| j.state == "running") {
            return Err(StartError::Busy);
        }
        // The model first: without it no voice speaks. A build outside the app may not have it.
        let files: Vec<String> = std::iter::once(KOKORO_FILE.to_string()).chain(voices.into_iter().map(bank)).filter(|f| !self.source.here(home, f)).collect();
        let id = slot.as_ref().map_or(1, |j| j.id + 1);
        let mut job = Job {
            id,
            want,
            files: files.len(),
            done_files: 0,
            finished: 0,
            current: 0,
            bytes: files.iter().map(|f| (self.source.size)(f)).sum(),
            state: "running",
            error: None,
            task: None,
        };
        let (source, dir, shared) = (self.source.clone(), downloads(home), self.job.clone());
        let task = tokio::spawn(async move {
            let result = fetch_all(&source, &dir, &files, id, &shared).await;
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

async fn fetch_all(source: &Source, dir: &Path, files: &[String], id: u64, job: &Mutex<Option<Job>>) -> Result<(), String> {
    let on_disk = |e: std::io::Error| disk_error(&e);
    std::fs::create_dir_all(dir).map_err(on_disk)?;
    // What a download left behind when Heron stopped in the middle of it.
    for entry in std::fs::read_dir(dir).map_err(on_disk)?.flatten() {
        if entry.path().extension().is_some_and(|e| e == "part") {
            let _ = std::fs::remove_file(entry.path());
        }
    }
    let client = reqwest::Client::builder()
        .https_only(source.base.starts_with("https://"))
        .connect_timeout(Duration::from_secs(15))
        .read_timeout(Duration::from_secs(30))
        .build()
        .map_err(|e| format!("The download could not start: {e}"))?;
    for file in files {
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
    }
    Ok(())
}

async fn fetch(source: &Source, client: &reqwest::Client, dir: &Path, file: &str, id: u64, job: &Mutex<Option<Job>>) -> Result<(), Failed> {
    let offline = |_| Failed { why: format!("Heron could not reach {HOST}. Check your internet connection, then try again."), again: true };
    let on_disk = |e: std::io::Error| Failed { why: disk_error(&e), again: false };
    let pin = (source.pin)(file).ok_or_else(|| Failed { why: format!("{file} has no checksum in this Heron."), again: false })?;
    update(job, id, |j| j.current = 0);
    let reply = client.get(source.url(file)).send().await.map_err(offline)?;
    if !reply.status().is_success() {
        return Err(Failed { why: format!("{HOST} answered with an error ({}). Try again later.", reply.status().as_u16()), again: true });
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

    pub(crate) async fn packs() -> (VoicePacks, Arc<Site>) {
        let site = Arc::new(Site::default());
        let app = axum::Router::new().route("/{folder}/{file}", axum::routing::get(serve)).with_state(site.clone());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let source = Source {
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
    async fn only_known_names_are_downloaded() {
        let home = tempfile::tempdir().unwrap();
        let (mut packs, site) = packs().await;
        for want in [Want::Pack("../x".into()), Want::Voice("../../x".into()), Want::Voice(String::new())] {
            assert_eq!(packs.start(home.path(), want), Err(StartError::Unknown));
        }
        packs.source.available = false;
        assert_eq!(packs.start(home.path(), Want::All), Err(StartError::Unavailable));
        assert_eq!(site.asked.load(SeqCst), 0);
    }
}
