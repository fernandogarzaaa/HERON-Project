//! Closer copies of a person's voice, with Qwen3-TTS 0.6B. It is an extra download on top of Pocket
//! ([`crate::voice_packs`]) and speaks the same clones ([`crate::voice_clones`]) once it is there.
//!
//! The engine is a program of its own beside Heron's (`qwen-tts`, built from pinned source by
//! `packaging/macos/build-app.sh`). It runs for one sentence and ends, so its memory is only taken while it
//! speaks. It opens no port and no URL. Whenever it can't speak, Pocket does.

use crate::voices::CLONE;
use anyhow::{bail, Context, Result};
use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
use std::sync::{mpsc, Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

pub const QWEN: &str = "qwen";
/// The commit of the public repository the files come from.
pub const SOURCE: &str = "https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/resolve/5d83992436eae1d760afd27aff78a71d676296fc";

/// Name, size and SHA-256 of every file of the model.
pub const FILES: &[(&str, u64, &str)] = &[
    ("config.json", 4_494, "2e714c787c8edb98b05432685cddb634add2de4d4e645f653d68251ef72ba011"),
    ("generation_config.json", 245, "f1b90b4513f3b34c62851049e2492d7b4c5940daf1276f89c82b8ef04127f3aa"),
    ("tokenizer_config.json", 7_344, "dc3c31c3bdaedd5016382bb3cbe07323026775ad51f5a4fb564505992ae4a670"),
    ("preprocessor_config.json", 127, "efdde1022ea9d76928bf7a9cd53139138f5ba2e466e837f08f6105ab1af1c119"),
    ("vocab.json", 2_776_833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
    ("merges.txt", 1_671_839, "599bab54075088774b1733fde865d5bd747cbcc7a547c5bc12610e874e26f5e3"),
    ("speech_tokenizer/config.json", 2_336, "ee65bb901c876664ab8707c487157aa1a6ee57c65969b28fb5ec9dc211e68167"),
    ("speech_tokenizer/configuration.json", 76, "6bc26d64eb5024b4d1dab5a52371958b429256d6c9d59787f1f5294a54e0cebd"),
    ("speech_tokenizer/preprocessor_config.json", 234, "fcb3805e597e786d4067706e602f6688524640f8d3396790e2e09b5942fcbdfb"),
    ("speech_tokenizer/model.safetensors", 682_293_092, "836b7b357f5ea43e889936a3709af68dfe3751881acefe4ecf0dbd30ba571258"),
    ("model.safetensors", 1_829_344_272, "180b3b10eb1c9f1b4db7806d5475bae3071c0243c299d49926bab1da3b6946f6"),
];

/// A sentence takes a few seconds and preparing a voice about twenty, on the slowest Mac several times that.
const LONGEST: Duration = Duration::from_secs(120);
/// What the engine writes for one voice.
const PRINT_BYTES: u64 = 4_096;

pub fn folder(home: &Path) -> PathBuf {
    home.join("voices").join(QWEN)
}

/// The engine beside this program.
pub fn program() -> Option<&'static Path> {
    static PROGRAM: OnceLock<Option<PathBuf>> = OnceLock::new();
    PROGRAM
        .get_or_init(|| {
            let beside = std::env::current_exe().ok()?.canonicalize().ok()?.parent()?.to_path_buf();
            Some(beside.join("qwen-tts")).filter(|p| p.is_file())
        })
        .as_deref()
}

/// This computer's memory in bytes, when it says.
pub fn memory() -> Option<u64> {
    #[cfg(unix)]
    {
        // SAFETY: both only read a number.
        let (pages, size) = unsafe { (libc::sysconf(libc::_SC_PHYS_PAGES), libc::sysconf(libc::_SC_PAGESIZE)) };
        u64::try_from(pages).ok()?.checked_mul(u64::try_from(size).ok()?)
    }
    #[cfg(not(unix))]
    None
}

/// Whether the whole model is here. Each file was checked against its SHA-256 when it arrived. Doing that
/// again after every start would keep the first sentence waiting for 2.5 GB to be read, so this looks at sizes.
pub fn ready(home: &Path) -> bool {
    has_model(&folder(home))
}

fn has_model(dir: &Path) -> bool {
    FILES.iter().all(|(name, bytes, _)| std::fs::metadata(dir.join(name)).is_ok_and(|m| m.is_file() && m.len() == *bytes))
}

/// What the engine keeps of a voice, beside the recording it was made from.
fn print_file(clip: &Path) -> PathBuf {
    clip.with_extension("qwen.bin")
}

/// One at a time: two would take twice the memory.
static ENGINE: Mutex<()> = Mutex::new(());
/// Voices being prepared, and those that failed with when to try them again.
static BEGUN: Mutex<Option<HashMap<PathBuf, Option<Instant>>>> = Mutex::new(None);
/// How long a voice that could not be prepared is left alone, so it isn't tried with every sentence.
const AGAIN: Duration = if cfg!(test) { Duration::from_millis(500) } else { Duration::from_secs(600) };
/// How many are being prepared now.
static PREPARING: AtomicUsize = AtomicUsize::new(0);

fn begun() -> std::sync::MutexGuard<'static, Option<HashMap<PathBuf, Option<Instant>>>> {
    BEGUN.lock().unwrap_or_else(|e| e.into_inner())
}

/// `text` in 24 kHz samples, in the voice of `clip`. None when Pocket has to say it: there is no engine, the voice
/// is still being prepared, or it failed. `clip` lies in `voices/pocket` and has passed its checksum.
pub fn speak(clip: &Path, text: &str) -> Option<Vec<f32>> {
    let model = clip.parent()?.parent()?.join(QWEN);
    if !clip.file_name()?.to_str()?.starts_with(CLONE) || !has_model(&model) {
        return None;
    }
    let program = program()?;
    let print = print_file(clip);
    if !prepared(&print) {
        prepare(program, &model, clip);
        return None;
    }
    // Preparing another voice takes long, and nobody should wait for that in the middle of a call.
    if PREPARING.load(SeqCst) > 0 {
        return None;
    }
    let mut run = engine(program, &model);
    run.arg("--load-voice").arg(&print).arg("--text").arg(text);
    match sound(run, LONGEST) {
        Ok(samples) => Some(samples),
        Err(e) => {
            eprintln!("the closer copy could not speak, so Pocket does: {e:#}");
            None
        }
    }
}

fn prepared(print: &Path) -> bool {
    std::fs::metadata(print).is_ok_and(|m| m.len() == PRINT_BYTES)
}

/// Prepare every copy that isn't yet, when the engine is here, so that each is ready before its first sentence.
pub fn prepare_all(home: &Path) {
    let Some(program) = program().filter(|_| ready(home)) else { return };
    let Ok(files) = std::fs::read_dir(crate::voice_clones::folder(home)) else { return };
    for clip in files.flatten().map(|f| f.path()) {
        let is_copy = clip.extension().is_some_and(|e| e == "wav") && clip.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with(CLONE));
        if is_copy && !prepared(&print_file(&clip)) {
            prepare(program, &folder(home), &clip);
        }
    }
}

fn prepare(program: &'static Path, model: &Path, clip: &Path) {
    {
        let mut begun = begun();
        let begun = begun.get_or_insert_default();
        if begun.get(clip).is_some_and(|again| again.is_none_or(|at| Instant::now() < at)) {
            return;
        }
        begun.insert(clip.to_path_buf(), None);
    }
    PREPARING.fetch_add(1, SeqCst);
    let (model, clip) = (model.to_path_buf(), clip.to_path_buf());
    std::thread::spawn(move || {
        match make_print(program, &model, &clip) {
            Ok(()) => {
                begun().get_or_insert_default().remove(&clip);
            }
            Err(e) => {
                eprintln!("a voice could not be prepared for closer copies: {e:#}");
                begun().get_or_insert_default().insert(clip, Some(Instant::now() + AGAIN));
            }
        }
        PREPARING.fetch_sub(1, SeqCst);
    });
}

/// The folder a voice is prepared in. It goes away however that ends.
struct Shelf(PathBuf);

impl Shelf {
    fn path(clip: &Path) -> PathBuf {
        clip.with_extension("qwen.new")
    }

    fn new(clip: &Path) -> std::io::Result<Self> {
        let path = Self::path(clip);
        // From a Heron that stopped in the middle of it.
        let _ = std::fs::remove_dir_all(&path);
        let mut folder = std::fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            folder.mode(0o700);
        }
        folder.create(&path)?;
        Ok(Shelf(path))
    }
}

impl Drop for Shelf {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Delete what was made of a recording. The recording itself goes first, or making this now could still finish.
pub fn forget(clip: &Path) -> std::io::Result<()> {
    let gone = |done: std::io::Result<()>| match done {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    };
    gone(std::fs::remove_file(print_file(clip)))?;
    gone(std::fs::remove_dir_all(Shelf::path(clip)))
}

fn make_print(program: &Path, model: &Path, clip: &Path) -> Result<()> {
    // Written by the engine with its own permissions, so into a folder that only this user can open.
    let shelf = Shelf::new(clip)?;
    let made = shelf.0.join("voice.bin");
    let mut run = engine(program, model);
    run.arg("--ref-audio").arg(clip).arg("--xvector-only").arg("--save-voice").arg(&made).args(["--text", "Hello."]);
    sound(run, LONGEST)?;
    if std::fs::metadata(&made)?.len() != PRINT_BYTES {
        bail!("the engine wrote something else than a voice");
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&made, std::fs::Permissions::from_mode(0o600))?;
    }
    let print = print_file(clip);
    std::fs::rename(&made, &print)?;
    // Deleted meanwhile: then nothing of the voice may stay.
    if !clip.exists() {
        std::fs::remove_file(&print)?;
    }
    Ok(())
}

/// The engine with what every run needs. The text is an argument, which other programs of this user can see
/// while the sentence is made; they could read Heron's own files as well.
fn engine(program: &Path, model: &Path) -> Command {
    let mut run = Command::new(program);
    run.arg("-d").arg(model).args(["--int8", "--silent", "--stdout", "--no-compose", "--max-duration", "60"]);
    run.env_clear().stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    run
}

/// Run it to its end and take the 16-bit sound it writes.
fn sound(mut run: Command, longest: Duration) -> Result<Vec<f32>> {
    let _one = ENGINE.lock().unwrap_or_else(|e| e.into_inner());
    let mut child = run.spawn().context("the engine did not start")?;
    let mut out = child.stdout.take().context("the engine has no output")?;
    let child = Arc::new(Mutex::new(child));
    let (ended, wait) = mpsc::channel::<()>();
    let watched = child.clone();
    let watch = std::thread::spawn(move || {
        if wait.recv_timeout(longest) == Err(mpsc::RecvTimeoutError::Timeout) {
            let _ = watched.lock().unwrap_or_else(|e| e.into_inner()).kill();
        }
    });
    let mut bytes = vec![];
    let read = out.read_to_end(&mut bytes);
    drop(ended);
    let _ = watch.join();
    let status = child.lock().unwrap_or_else(|e| e.into_inner()).wait()?;
    read?;
    if !status.success() {
        bail!("the engine stopped with {status}");
    }
    let samples: Vec<f32> = bytes.as_chunks::<2>().0.iter().map(|b| f32::from(i16::from_le_bytes(*b)) / 32_768.0).collect();
    if samples.is_empty() {
        bail!("the engine made no sound");
    }
    Ok(samples)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    /// A stand-in for the engine: a script.
    fn script(dir: &Path, body: &str) -> &'static Path {
        let path = dir.join("engine.sh");
        std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        Box::leak(path.into_boxed_path())
    }

    #[test]
    fn the_sound_is_read_and_a_failure_or_a_long_wait_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        let run = |body: &str, longest| sound(engine(script(dir.path(), body), dir.path()), longest);
        assert_eq!(run("printf '\\000\\100\\000\\300'", LONGEST).unwrap(), [0.5, -0.5]);
        assert!(run("printf '\\000\\100'; exit 3", LONGEST).is_err(), "half a sentence is no sentence");
        assert!(run("exit 0", LONGEST).unwrap_err().to_string().contains("no sound"));
        let began = std::time::Instant::now();
        assert!(run("exec /bin/sleep 30", Duration::from_millis(200)).is_err());
        assert!(began.elapsed() < Duration::from_secs(10));
    }

    #[test]
    fn a_voice_is_prepared_once_for_this_user_only_and_not_kept_when_deleted_meanwhile() {
        let home = tempfile::tempdir().unwrap();
        let pocket = home.path().join("voices/pocket");
        std::fs::create_dir_all(&pocket).unwrap();
        let clip = pocket.join("clone-1.wav");
        std::fs::write(&clip, "a recording").unwrap();
        // The tenth argument on: --ref-audio CLIP --xvector-only --save-voice FILE.
        let save = "while [ \"$1\" != --save-voice ]; do shift; done; /bin/dd if=/dev/zero of=\"$2\" bs=4096 count=1 2>/dev/null; printf 'ab'";
        make_print(script(home.path(), save), home.path(), &clip).unwrap();
        let print = print_file(&clip);
        assert_eq!(print, pocket.join("clone-1.qwen.bin"));
        let meta = std::fs::metadata(&print).unwrap();
        assert_eq!((meta.len(), meta.permissions().mode() & 0o777), (PRINT_BYTES, 0o600));
        std::fs::create_dir(Shelf::path(&clip)).unwrap();
        forget(&clip).unwrap();
        forget(&clip).unwrap();
        assert_eq!(std::fs::read_dir(&pocket).unwrap().count(), 1, "only the recording is left");
        let deleted = format!("/bin/rm \"{}\"; {save}", clip.display());
        make_print(script(home.path(), &deleted), home.path(), &clip).unwrap();
        assert_eq!(std::fs::read_dir(&pocket).unwrap().count(), 0, "nothing of a deleted voice stays");
    }

    #[test]
    fn a_voice_that_failed_once_is_prepared_later_and_not_at_once() {
        let home = tempfile::tempdir().unwrap();
        let clip = home.path().join("clone-again.wav");
        std::fs::write(&clip, "a recording").unwrap();
        let (tries, well) = (home.path().join("tries"), home.path().join("well"));
        let engine = script(home.path(), &format!(
            "echo x >> \"{}\"; [ -f \"{}\" ] || exit 1; while [ \"$1\" != --save-voice ]; do shift; done; /bin/dd if=/dev/zero of=\"$2\" bs=4096 count=1 2>/dev/null; printf 'ab'",
            tries.display(), well.display()
        ));
        let tried = || std::fs::read_to_string(&tries).map_or(0, |t| t.lines().count());
        let settle = || {
            while Shelf::path(&clip).exists() || PREPARING.load(SeqCst) > 0 {
                std::thread::sleep(Duration::from_millis(10));
            }
        };
        prepare(engine, home.path(), &clip);
        settle();
        std::fs::write(&well, "").unwrap();
        prepare(engine, home.path(), &clip);
        settle();
        assert_eq!((tried(), prepared(&print_file(&clip))), (1, false), "not with every sentence");
        std::thread::sleep(Duration::from_millis(700));
        prepare(engine, home.path(), &clip);
        settle();
        assert_eq!((tried(), prepared(&print_file(&clip))), (2, true));
    }

    #[test]
    fn without_the_model_or_for_another_voice_pocket_speaks() {
        let home = tempfile::tempdir().unwrap();
        assert!(!ready(home.path()));
        assert_eq!(speak(&home.path().join("voices/pocket/clone-1.wav"), "Hello."), None);
        assert_eq!(speak(&home.path().join("voices/pocket/bria.wav"), "Hello."), None);
        assert!(memory().unwrap() > 100_000_000);
    }
}
