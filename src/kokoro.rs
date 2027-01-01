//! Kokoro-82M through ONNX Runtime. Text stays on this computer.
//! The model file must already match [`crate::speech::KOKORO_SHA256`].
//!
//! The ONNX session is built once and kept ([`with_session`]). Text is spoken one sentence at a
//! time, each sentence under the model's 510-phoneme cap ([`split_sentences`]). Words become sounds
//! through the built-in dictionaries (`pronounce`), which the `kokoro` feature brings. espeak-ng is
//! optional and helps with words they do not have: it is used only at the absolute path the owner confirmed, takes the text on stdin,
//! and is never looked up on `PATH` ([`espeak_program`]).

use crate::speech::{self, Pins, KOKORO_FILE};
use anyhow::{bail, Result};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::{mpsc, OnceLock};
use std::time::{Duration, Instant};

/// How long espeak-ng may take for one piece of text before it is killed and the letters are used.
const ESPEAK_TIMEOUT: Duration = Duration::from_secs(2);
/// The most IPA read back from espeak-ng. A request is at most 2,000 characters.
const ESPEAK_MAX_OUTPUT: u64 = 64 * 1024;

/// What Kokoro renders at.
pub const SAMPLE_RATE: u32 = 24_000;
/// The model reads at most this many phonemes at once (510 plus a pad on each side).
pub const MAX_PHONEMES: usize = 510;
#[cfg(feature = "kokoro")]
const STYLE_DIM: usize = 256;

fn vocab() -> &'static HashMap<char, i64> {
    static VOCAB: OnceLock<HashMap<char, i64>> = OnceLock::new();
    VOCAB.get_or_init(|| {
        let table: HashMap<String, i64> =
            serde_json::from_str(include_str!("kokoro_vocab.json")).expect("kokoro vocab");
        table
            .into_iter()
            .filter_map(|(k, v)| k.chars().next().map(|c| (c, v)))
            .collect()
    })
}

/// The espeak-ng the owner confirmed: a file at an absolute path. Anything else, a bare name
/// included, is off. `PATH` is never searched, so a program that happens to shadow the name
/// cannot run with the text Heron speaks (T9).
pub fn espeak_program(configured: &str) -> Option<PathBuf> {
    let configured = configured.trim();
    let path = Path::new(configured);
    if configured.is_empty() || !path.is_absolute() || !path.is_file() {
        return None;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if path.metadata().ok()?.permissions().mode() & 0o111 == 0 {
            return None;
        }
    }
    Some(path.to_path_buf())
}

/// What a voice says for `text`: from the built-in dictionaries, British for a British voice and
/// American for every other, else as [`phonemes`] has it.
pub fn voice_phonemes(text: &str, voice_id: &str, espeak: Option<&Path>) -> String {
    #[cfg(feature = "pronounce")]
    if let Some(sounds) = crate::pronounce::phonemes(text, voice_id.starts_with('b'), espeak) {
        let kept: String = sounds.chars().filter(|c| vocab().contains_key(c)).collect();
        if kept.chars().any(char::is_alphabetic) {
            return kept;
        }
    }
    #[cfg(not(feature = "pronounce"))]
    let _ = voice_id;
    phonemes(text, espeak)
}

/// IPA from espeak-ng when the owner confirmed one, otherwise the letters Kokoro already knows.
pub fn phonemes(text: &str, espeak: Option<&Path>) -> String {
    if let Some(ipa) = espeak.and_then(|program| espeak_ipa(program, "en-us", text)) {
        let kept: String = ipa.chars().filter(|c| vocab().contains_key(c)).collect();
        if !kept.trim().is_empty() {
            return kept;
        }
    }
    text.chars().filter(|c| vocab().contains_key(c)).collect()
}

/// Run espeak-ng with the text on stdin, in the accent `lang`. No outside content reaches the
/// command line, so a text that starts with `-` is only text.
pub(crate) fn espeak_ipa(program: &Path, lang: &'static str, text: &str) -> Option<String> {
    espeak_ipa_within(program, lang, text, ESPEAK_TIMEOUT, ESPEAK_MAX_OUTPUT)
}

/// [`espeak_ipa`], killing the program when it runs past `timeout` or says more than `max_output`
/// bytes. The reader and writer threads are not waited for then: a program that left a child
/// holding its pipes must not hold up speech.
fn espeak_ipa_within(program: &Path, lang: &'static str, text: &str, timeout: Duration, max_output: u64) -> Option<String> {
    let deadline = Instant::now() + timeout;
    let mut child = Command::new(program)
        .args(["-q", "--ipa=3", "-v", lang, "--stdin"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let (Some(mut stdin), Some(stdout)) = (child.stdin.take(), child.stdout.take()) else {
        stop(&mut child);
        return None;
    };
    let text = text.to_string();
    // A thread writes so a program that answers before it has read everything cannot stall us.
    std::thread::spawn(move || {
        let _ = stdin.write_all(text.as_bytes());
    });
    let (sent, read) = mpsc::channel();
    std::thread::spawn(move || {
        let mut out = Vec::new();
        let result = stdout.take(max_output + 1).read_to_end(&mut out).map(|_| out);
        let _ = sent.send(result);
    });
    let out = match read.recv_timeout(timeout) {
        Ok(Ok(out)) if out.len() as u64 <= max_output => out,
        _ => {
            stop(&mut child);
            return None;
        }
    };
    if !wait_until(&mut child, deadline).is_some_and(|status| status.success()) {
        stop(&mut child);
        return None;
    }
    let ipa = String::from_utf8(out).ok()?;
    Some(ipa.replace(['\n', '\r'], " "))
}

/// The child's exit status, if it ends before `deadline`.
fn wait_until(child: &mut Child, deadline: Instant) -> Option<ExitStatus> {
    loop {
        if let Some(status) = child.try_wait().ok()? {
            return Some(status);
        }
        if Instant::now() >= deadline {
            return None;
        }
        std::thread::sleep(Duration::from_millis(5));
    }
}

fn stop(child: &mut Child) {
    let _ = child.kill();
    let _ = child.wait();
}

/// How many phonemes the model will read for `phonemes`.
pub fn phoneme_len(phonemes: &str) -> usize {
    phonemes.chars().count()
}

pub fn tokenize(phonemes: &str) -> Vec<i64> {
    let vocab = vocab();
    let mut ids = vec![0];
    for c in phonemes.chars().take(MAX_PHONEMES) {
        if let Some(id) = vocab.get(&c) {
            ids.push(*id);
        }
    }
    ids.push(0);
    ids
}

/// One thing to say: the text and the phonemes it was measured as.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sentence {
    pub text: String,
    pub phonemes: String,
}

/// Sentence pieces of `text`: every line, then every run that ends in `. ! ? …` (or the full-width
/// forms) followed by a space or the end. `3.14` and `a.b` stay whole.
fn sentence_pieces(text: &str) -> Vec<&str> {
    const END: &[char] = &['.', '!', '?', '…', '。', '！', '？'];
    const CLOSE: &[char] = &['"', '\'', ')', '”', '’', '」'];
    let mut pieces = vec![];
    for line in text.lines() {
        let mut start = 0;
        let mut chars = line.char_indices().peekable();
        while let Some((i, c)) = chars.next() {
            if !END.contains(&c) {
                continue;
            }
            let mut end = i + c.len_utf8();
            while let Some(&(j, next)) = chars.peek() {
                if END.contains(&next) || CLOSE.contains(&next) {
                    end = j + next.len_utf8();
                    chars.next();
                } else {
                    break;
                }
            }
            if chars.peek().is_none_or(|&(_, next)| next.is_whitespace()) {
                pieces.push(&line[start..end]);
                start = end;
            }
        }
        if start < line.len() {
            pieces.push(&line[start..]);
        }
    }
    pieces
}

/// Where to cut `piece` in two: after the clause mark nearest the middle, else at the space
/// nearest the middle, else in the middle of the word. Always inside the string.
fn split_point(piece: &str) -> usize {
    let total = piece.chars().count();
    let mid = total / 2;
    let mut clause: Option<(usize, usize)> = None; // (distance from the middle, byte index)
    let mut space: Option<(usize, usize)> = None;
    let mut middle = piece.len();
    for (n, (i, c)) in piece.char_indices().enumerate() {
        if n == mid {
            middle = i;
        }
        let after = i + c.len_utf8();
        let near = n.abs_diff(mid);
        if after >= piece.len() || i == 0 {
            continue;
        }
        if matches!(c, ',' | ';' | ':' | '—' | '–' | ')') && clause.is_none_or(|(d, _)| near < d) {
            clause = Some((near, after));
        } else if c.is_whitespace() && space.is_none_or(|(d, _)| near < d) {
            space = Some((near, i));
        }
    }
    clause.or(space).map(|(_, at)| at).unwrap_or(middle).clamp(1, piece.len().saturating_sub(1).max(1))
}

fn fit(piece: &str, cap: usize, phonemes_of: &dyn Fn(&str) -> String, out: &mut Vec<Sentence>) {
    let piece = piece.trim();
    if piece.is_empty() {
        return;
    }
    let phonemes = phonemes_of(piece);
    if phoneme_len(&phonemes) <= cap || piece.chars().count() < 2 {
        if !phonemes.trim().is_empty() {
            out.push(Sentence { text: piece.to_string(), phonemes });
        }
        return;
    }
    let mut at = split_point(piece);
    while !piece.is_char_boundary(at) {
        at += 1;
    }
    let (head, tail) = piece.split_at(at);
    fit(head, cap, phonemes_of, out);
    fit(tail, cap, phonemes_of, out);
}

/// `text` as sentences that each measure at most `cap` phonemes under `phonemes_of`. A sentence
/// that is too long is cut at the clause mark, then the space, nearest its middle, and each half
/// is measured again, so no word is lost to the model's silent 510-phoneme truncation. A piece
/// with nothing the model can say (only symbols it has no sound for) is dropped.
pub fn split_sentences(text: &str, cap: usize, phonemes_of: &dyn Fn(&str) -> String) -> Vec<Sentence> {
    let mut out = vec![];
    for piece in sentence_pieces(text) {
        fit(piece, cap, phonemes_of, &mut out);
    }
    out
}

#[cfg(feature = "kokoro")]
fn style_row(bank: &[f32], phoneme_count: usize) -> Result<Vec<f32>> {
    let rows = bank.len() / STYLE_DIM;
    if rows == 0 || !bank.len().is_multiple_of(STYLE_DIM) {
        bail!("the voice file is not a Kokoro style bank");
    }
    let row = phoneme_count.clamp(1, rows) - 1;
    Ok(bank[row * STYLE_DIM..(row + 1) * STYLE_DIM].to_vec())
}

#[cfg(feature = "kokoro")]
fn load_bank(path: &Path) -> Result<Vec<f32>> {
    let bytes = std::fs::read(path)?;
    let (chunks, rest) = bytes.as_chunks::<4>();
    if !rest.is_empty() {
        bail!("the voice file is damaged");
    }
    let bank: Vec<f32> = chunks.iter().map(|c| f32::from_le_bytes(*c)).collect();
    if !bank.len().is_multiple_of(STYLE_DIM) {
        bail!("the voice file is damaged");
    }
    Ok(bank)
}

/// ONNX Runtime allows one environment per process, and a second `build()` fails, so it lives here
/// for good.
#[cfg(feature = "kokoro")]
fn environment() -> Result<&'static ort::environment::Environment> {
    static ENV: OnceLock<std::result::Result<ort::environment::Environment, String>> = OnceLock::new();
    ENV.get_or_init(|| ort::init().build().map_err(|err| err.to_string()))
        .as_ref()
        .map_err(|err| anyhow::anyhow!("{err}"))
}

#[cfg(feature = "kokoro")]
fn build_session(model: &Path) -> Result<ort::session::Session> {
    // Graph optimization overflows the stack on this 82M quantized graph.
    let mut builder = ort::session::Session::builder(environment()?)
        .map_err(|err| anyhow::anyhow!("{err}"))?
        .with_optimization_level(ort::session::builder::GraphOptimizationLevel::Disable)
        .map_err(|err| anyhow::anyhow!("{err}"))?
        .with_memory_pattern(false)
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    builder.commit_from_file(model).map_err(|err| anyhow::anyhow!("{err}"))
}

/// Run `f` on the one cached session for `model`. The first call loads it; a different model path
/// replaces it. Calls take turns, because one session runs one sentence at a time.
#[cfg(feature = "kokoro")]
fn with_session<T>(model: &Path, f: impl FnOnce(&mut ort::session::Session) -> Result<T>) -> Result<T> {
    struct Cached {
        model: PathBuf,
        session: ort::session::Session,
    }
    static SESSION: OnceLock<std::sync::Mutex<Option<Cached>>> = OnceLock::new();
    let mut guard = SESSION
        .get_or_init(|| std::sync::Mutex::new(None))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if guard.as_ref().is_none_or(|cached| cached.model != model) {
        *guard = Some(Cached { model: model.to_path_buf(), session: build_session(model)? });
    }
    match guard.as_mut() {
        Some(cached) => f(&mut cached.session),
        None => bail!("the Kokoro session did not load"),
    }
}

/// 24 kHz mono PCM for one sentence's phonemes, from a checksum-verified model and one voice bank.
#[cfg(feature = "kokoro")]
pub fn synthesize_phonemes(model: &Path, voice_bank: &Path, phonemes: &str) -> Result<Vec<f32>> {
    let ids = tokenize(phonemes);
    if ids.len() < 3 {
        bail!("nothing to say");
    }
    let bank = load_bank(voice_bank)?;
    let style = style_row(&bank, ids.len() - 2)?;
    let input_ids = ort::value::Tensor::from_array(([1usize, ids.len()], ids))
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let style = ort::value::Tensor::from_array(([1usize, STYLE_DIM], style))
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let speed = ort::value::Tensor::from_array(([1usize], vec![1.0f32]))
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    with_session(model, |session| {
        let outputs = session
            .run(ort::inputs!["input_ids" => input_ids, "style" => style, "speed" => speed])
            .map_err(|err| anyhow::anyhow!("{err}"))?;
        let (_, samples) = outputs["waveform"]
            .try_extract_tensor::<f32>()
            .map_err(|err| anyhow::anyhow!("{err}"))?;
        Ok(samples.to_vec())
    })
}

#[cfg(not(feature = "kokoro"))]
pub fn synthesize_phonemes(_model: &Path, _voice_bank: &Path, _phonemes: &str) -> Result<Vec<f32>> {
    bail!("the Kokoro runtime is not linked in this build")
}

/// A checked model and voice bank, ready to speak sentence by sentence.
#[derive(Debug, Clone)]
pub struct Ready {
    model: PathBuf,
    bank: PathBuf,
    voice_id: String,
    espeak: Option<PathBuf>,
}

/// Check the model in `model_dir` and the voice bank for `voice_id` against the pins and return
/// them ready to speak. A voice bank is looked for in `model_dir`, then in `downloaded_dir`. One
/// in `downloaded_dir` that fails its pin is deleted. Nothing in `model_dir` is ever deleted: that
/// is where a model bundled in the app sits, and the app is not Heron's to edit.
pub fn ready(model_dir: &Path, downloaded_dir: &Path, voice_id: &str, espeak_path: &str) -> Result<Ready> {
    ready_pinned(model_dir, downloaded_dir, voice_id, espeak_path, speech::PINNED)
}

pub fn ready_pinned(
    model_dir: &Path,
    downloaded_dir: &Path,
    voice_id: &str,
    espeak_path: &str,
    pins: Pins,
) -> Result<Ready> {
    let voice_id = crate::voices::current_kokoro_id(voice_id);
    let model = model_dir.join(KOKORO_FILE);
    if !speech::file_matches_pin(&model, pins.model) {
        bail!("the Kokoro model is missing or failed its checksum");
    }
    if voice_id.is_empty() || !voice_id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
        bail!("that Kokoro voice is missing or failed its checksum");
    }
    let mut dirs = vec![model_dir];
    if downloaded_dir != model_dir {
        dirs.push(downloaded_dir);
    }
    for dir in dirs {
        let bank = dir.join(format!("{voice_id}.bin"));
        if !bank.exists() {
            continue;
        }
        if speech::kokoro_voice_ok_with(&bank, voice_id, pins.heart) {
            return Ok(Ready { model, bank, voice_id: voice_id.into(), espeak: espeak_program(espeak_path) });
        }
        if dir == downloaded_dir {
            let _ = std::fs::remove_file(&bank);
        }
    }
    bail!("that Kokoro voice is missing or failed its checksum")
}

impl Ready {
    /// `text` split into sentences that fit the model.
    pub fn sentences(&self, text: &str) -> Vec<Sentence> {
        split_sentences(text, MAX_PHONEMES, &|s| voice_phonemes(s, &self.voice_id, self.espeak.as_deref()))
    }

    /// Audio for one sentence.
    pub fn render(&self, sentence: &Sentence) -> Result<Vec<f32>> {
        synthesize_phonemes(&self.model, &self.bank, &sentence.phonemes)
    }
}

/// Speak into an open live session. The model must be the pinned Kokoro file.
pub fn speak_kokoro(
    model_dir: &Path,
    downloaded_dir: &Path,
    voice_id: &str,
    espeak_path: &str,
    text: &str,
    session: &mut crate::voice::LiveVoice,
) -> Result<()> {
    let voice = ready(model_dir, downloaded_dir, voice_id, espeak_path)?;
    let sentences = voice.sentences(text);
    if sentences.is_empty() {
        bail!("nothing to say");
    }
    for sentence in &sentences {
        session.play(&voice.render(sentence)?);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Speaks with the real model. It needs the pinned model and `af_heart` in `/tmp/kokoro`. Run
    /// it with `--ignored`.
    #[cfg(feature = "kokoro")]
    #[test]
    #[ignore = "needs the pinned Kokoro model and af_heart.bin in /tmp/kokoro"]
    fn kokoro_speaks_in_the_live_session() {
        let model_bytes = std::fs::read("/tmp/kokoro/model_q8f16.onnx").expect("the pinned Kokoro model in /tmp/kokoro");
        let voice_bytes = std::fs::read("/tmp/kokoro/af_heart.bin").expect("af_heart.bin in /tmp/kokoro");
        let home = tempfile::tempdir().unwrap();
        crate::speech::install_kokoro(home.path(), &model_bytes).unwrap();
        crate::speech::accept_model(
            home.path(),
            "kokoro",
            "af_heart.bin",
            &voice_bytes,
            crate::speech::KOKORO_HEART_SHA256,
        )
        .unwrap();
        let mut session = crate::voice::LiveVoice::new();
        assert!(session.toggle());
        let voice = crate::voices::AgentVoice {
            engine: "kokoro".into(),
            voice_id: "af_heart".into(),
        };
        crate::speech::speak(
            home.path(),
            &voice,
            false,
            "",
            "Hello from Heron.",
            &mut session,
        )
        .unwrap();
        let pcm = session.playback();
        assert!(
            pcm.len() > SAMPLE_RATE as usize / 2,
            "audio was too short: {}",
            pcm.len()
        );
        let energy = pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len() as f32;
        assert!(energy.sqrt() > 0.01, "audio was silent: {energy}");
        assert_eq!(session.phase(), crate::voice::VoicePhase::Speaking);
    }

    #[test]
    fn tokens_wrap_phonemes_with_padding() {
        let ids = tokenize("həlˈo‍ʊ");
        assert_eq!(*ids.first().unwrap(), 0);
        assert_eq!(*ids.last().unwrap(), 0);
        assert!(ids.len() > 2);
    }

    /// A fake espeak-ng that keeps what it was given, and says one word of IPA.
    #[cfg(unix)]
    fn fake_espeak(dir: &Path, name: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let program = dir.join(name);
        let script = format!(
            "#!/bin/sh\nprintf '%s\\n' \"$@\" > '{dir}/argv'\ncat > '{dir}/stdin'\necho 'həlˈoʊ'\n",
            dir = dir.display()
        );
        std::fs::write(&program, script).unwrap();
        std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
        program
    }

    #[cfg(unix)]
    #[test]
    fn espeak_reads_text_from_stdin() {
        let dir = tempfile::tempdir().unwrap();
        let program = fake_espeak(dir.path(), "espeak-ng");
        let hostile = "--version -f /etc/passwd; $(touch pwned) and a second line\nnext";
        let ipa = phonemes(hostile, espeak_program(program.to_str().unwrap()).as_deref());
        // The text went in on stdin, whole and untouched.
        assert_eq!(std::fs::read_to_string(dir.path().join("stdin")).unwrap(), hostile);
        // It is nowhere on the command line, which is fixed and ends in --stdin.
        let argv = std::fs::read_to_string(dir.path().join("argv")).unwrap();
        assert!(argv.lines().last() == Some("--stdin"), "{argv}");
        for word in ["passwd", "pwned", "second", "--version"] {
            assert!(!argv.contains(word), "{word} reached argv: {argv}");
        }
        assert!(!dir.path().join("pwned").exists());
        // Its answer is what Kokoro reads, kept to the sounds the model knows.
        assert!(ipa.contains('ˈ') && ipa.contains('h'), "{ipa}");
    }

    /// An executable script in `dir`.
    #[cfg(unix)]
    fn script(dir: &Path, name: &str, body: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let program = dir.join(name);
        std::fs::write(&program, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
        program
    }

    #[cfg(unix)]
    #[test]
    fn an_espeak_that_hangs_or_floods_is_killed_and_the_letters_are_used() {
        let dir = tempfile::tempdir().unwrap();
        let ran = dir.path().join("still-running");
        let cases = [
            ("hangs", format!("cat > /dev/null\nsleep 30\ntouch '{}'", ran.display())),
            ("floods", "cat > /dev/null\nexec yes hhhhhhhh".to_string()),
            ("silent-and-stuck", "exec sleep 30".to_string()),
        ];
        for (name, body) in cases {
            let program = script(dir.path(), name, &body);
            let began = Instant::now();
            let ipa = espeak_ipa_within(&program, "en-us", "hello", Duration::from_millis(500), 4 * 1024);
            let took = began.elapsed();
            assert_eq!(ipa, None, "{name}");
            assert!(took < Duration::from_secs(5), "{name} held speech up for {took:?}");
            let spoken = phonemes("hello", Some(&program));
            assert_eq!(spoken, "hello", "{name}: the letters Kokoro knows stand in");
        }
        // The program that slept was killed, so it never got to its next line.
        std::thread::sleep(Duration::from_millis(200));
        assert!(!ran.exists());
        // Within its time and size, an answer is still read.
        let quick = script(dir.path(), "quick", "cat > /dev/null\necho 'həlˈoʊ'");
        assert_eq!(espeak_ipa_within(&quick, "en-us", "hello", Duration::from_secs(5), 4 * 1024).as_deref(), Some("həlˈoʊ "));
        // Exactly the cap is kept; one byte over is not.
        let exact = script(dir.path(), "exact", "cat > /dev/null\nprintf 'hhhh'");
        assert_eq!(espeak_ipa_within(&exact, "en-us", "hello", Duration::from_secs(5), 4).as_deref(), Some("hhhh"));
        assert_eq!(espeak_ipa_within(&exact, "en-us", "hello", Duration::from_secs(5), 3), None);
    }

    #[cfg(unix)]
    #[test]
    fn espeak_never_searches_path() {
        use std::os::unix::fs::PermissionsExt;
        let bin = tempfile::tempdir().unwrap();
        let ran = bin.path().join("ran");
        let decoy = bin.path().join("espeak-ng");
        std::fs::write(&decoy, format!("#!/bin/sh\ncat > /dev/null\ntouch '{}'\necho x\n", ran.display())).unwrap();
        std::fs::set_permissions(&decoy, std::fs::Permissions::from_mode(0o755)).unwrap();
        // Put the decoy first on PATH. Anything that looks the name up would run it.
        let old = std::env::var_os("PATH").unwrap_or_default();
        let mut dirs = vec![bin.path().to_path_buf()];
        dirs.extend(std::env::split_paths(&old));
        // The old entries stay in place, so a test that runs a command meanwhile still finds it.
        std::env::set_var("PATH", std::env::join_paths(dirs).unwrap());
        let guesses = ["", "espeak-ng", "./espeak-ng", "bin/espeak-ng", "~/bin/espeak-ng", "  espeak-ng  "];
        let found: Vec<_> = guesses.iter().map(|g| espeak_program(g)).collect();
        let spoken = phonemes("hello", espeak_program("espeak-ng").as_deref());
        std::env::set_var("PATH", old);
        assert!(found.iter().all(Option::is_none), "{found:?}");
        assert!(!ran.exists(), "a program found on PATH ran");
        assert_eq!(spoken, "hello", "no espeak means the letters Kokoro knows");
        // An absolute path to a real program is accepted; to nothing, or to a folder, is not.
        assert_eq!(espeak_program(decoy.to_str().unwrap()), Some(decoy.clone()));
        assert_eq!(espeak_program(bin.path().join("missing").to_str().unwrap()), None);
        assert_eq!(espeak_program(bin.path().to_str().unwrap()), None);
        // A file that is not executable is not a program.
        let plain = bin.path().join("notes.txt");
        std::fs::write(&plain, "hi").unwrap();
        assert_eq!(espeak_program(plain.to_str().unwrap()), None);
    }

    #[cfg(feature = "pronounce")]
    #[test]
    fn a_voice_reads_words_in_its_own_accent_and_stays_under_the_cap() {
        assert_eq!(voice_phonemes("My schedule.", "af_heart", None), "mˌI skˈɛʤˌul.");
        assert_eq!(voice_phonemes("My schedule.", "bm_george", None), "mˌI ʃˈɛdjuːl.");
        // Every other voice reads English as an American does.
        assert_eq!(voice_phonemes("My schedule.", "jf_alpha", None), voice_phonemes("My schedule.", "am_adam", None));
        // Measured in sounds, long text is still cut to what the model reads.
        let ready = Ready { model: PathBuf::new(), bank: PathBuf::new(), voice_id: "bf_emma".into(), espeak: None };
        let long = format!("{}. {} zorbleflux!", "twenty-five thousand quick brown foxes ".repeat(30), "x".repeat(600));
        let sentences = ready.sentences(&long);
        assert!(sentences.len() > 2);
        for s in &sentences {
            assert!(phoneme_len(&s.phonemes) <= MAX_PHONEMES && tokenize(&s.phonemes).len() == phoneme_len(&s.phonemes) + 2, "{}", s.text);
        }
        // Nothing sayable, nothing spoken, as before.
        assert!(ready.sentences("\u{1F600} \u{1F600}").is_empty());
    }

    #[cfg(not(feature = "pronounce"))]
    #[test]
    fn without_the_dictionaries_the_letters_stand_in_for_every_voice() {
        for id in ["af_heart", "bm_george"] {
            assert_eq!(voice_phonemes("a schedule.", id, None), "a schedule.");
        }
    }

    #[test]
    fn sentences_stay_under_phoneme_cap() {
        let letters = |s: &str| phonemes(s, None);
        let long_sentence = "the quick brown fox jumps over the lazy dog ".repeat(40); // ~1,700 chars, no stop
        let clauses = format!("{}.", "a short clause here, then another, and a third; ".repeat(30));
        let blob = "x".repeat(1_900); // one word, nothing to cut at
        let text = format!("Hello there. {long_sentence}\n{clauses} Is this fine? {blob} Done!");
        // Measured as the model measures, and again with a measure three times as wide.
        let wide = |s: &str| phonemes(s, None).chars().flat_map(|c| [c, c, c]).collect::<String>();
        for measure in [&letters as &dyn Fn(&str) -> String, &wide] {
            let sentences = split_sentences(&text, MAX_PHONEMES, measure);
            assert!(sentences.len() >= 6, "{}", sentences.len());
            for s in &sentences {
                let n = phoneme_len(&s.phonemes);
                assert!(n > 0 && n <= MAX_PHONEMES, "{n} phonemes in {:?}", &s.text[..s.text.len().min(40)]);
                assert_eq!(s.phonemes, measure(&s.text), "the phonemes are the sentence's own");
                // What the model reads is everything measured: nothing is cut by `tokenize`.
                assert_eq!(tokenize(&s.phonemes).len(), n + 2);
            }
            // Nothing the owner wrote is lost: every non-space character comes back, in order.
            let said: String = sentences.iter().flat_map(|s| s.text.chars()).filter(|c| !c.is_whitespace()).collect();
            let wrote: String = text.chars().filter(|c| !c.is_whitespace()).collect();
            assert_eq!(said, wrote);
        }
        // Short text stays one sentence per sentence, in order.
        let short: Vec<_> = split_sentences("One. Two! Three? Four", MAX_PHONEMES, &letters).into_iter().map(|s| s.text).collect();
        assert_eq!(short, ["One.", "Two!", "Three?", "Four"]);
        // A number is not a sentence end, and a quote after the stop belongs to it.
        let kept: Vec<_> = split_sentences("It costs 3.14 today. She said \"go.\" Then left.", MAX_PHONEMES, &letters).into_iter().map(|s| s.text).collect();
        assert_eq!(kept, ["It costs 3.14 today.", "She said \"go.\"", "Then left."]);
        // Nothing sayable, nothing spoken.
        assert!(split_sentences("  \n \t ", MAX_PHONEMES, &letters).is_empty());
        assert!(split_sentences("\u{1F600}\u{1F600}", MAX_PHONEMES, &letters).is_empty());
    }

    #[test]
    fn ready_never_deletes_a_bundled_voice() {
        use crate::speech::sha256_hex;
        let bundled = tempfile::tempdir().unwrap();
        let home = tempfile::tempdir().unwrap();
        let downloaded = home.path().join("voices/kokoro");
        std::fs::create_dir_all(&downloaded).unwrap();
        let model = b"model bytes";
        let heart = b"heart bank";
        let (model_sha, heart_sha) = (sha256_hex(model), sha256_hex(heart));
        let pins = Pins { model: &model_sha, heart: &heart_sha };
        std::fs::write(bundled.path().join(KOKORO_FILE), model).unwrap();
        // A damaged bank in the bundle, and a good one downloaded: the downloaded one is used and
        // the bundled one stays where it is.
        std::fs::write(bundled.path().join("af_heart.bin"), b"damaged").unwrap();
        std::fs::write(downloaded.join("af_heart.bin"), heart).unwrap();
        let ok = ready_pinned(bundled.path(), &downloaded, "af_heart", "", pins).unwrap();
        assert_eq!(ok.bank, downloaded.join("af_heart.bin"));
        assert!(bundled.path().join("af_heart.bin").exists());
        // Both damaged: refused, the downloaded copy is removed, the bundled one is not.
        std::fs::write(downloaded.join("af_heart.bin"), b"also damaged").unwrap();
        assert!(ready_pinned(bundled.path(), &downloaded, "af_heart", "", pins).is_err());
        assert!(bundled.path().join("af_heart.bin").exists());
        assert!(!downloaded.join("af_heart.bin").exists());
        // A voice id is a file name and nothing else.
        assert!(ready_pinned(bundled.path(), &downloaded, "../af_heart", "", pins).is_err());
    }

    #[test]
    fn a_voice_id_cannot_reach_outside_the_voice_folders() {
        use crate::speech::sha256_hex;
        let root = tempfile::tempdir().unwrap();
        let model_dir = root.path().join("model");
        let downloaded = root.path().join("downloaded");
        std::fs::create_dir_all(&model_dir).unwrap();
        std::fs::create_dir_all(&downloaded).unwrap();
        let model = b"model bytes";
        let (model_sha, heart_sha) = (sha256_hex(model), sha256_hex(b"heart"));
        let pins = Pins { model: &model_sha, heart: &heart_sha };
        std::fs::write(model_dir.join(KOKORO_FILE), model).unwrap();
        // A real, correctly checked bank that sits beside the folders, not in them.
        std::fs::write(root.path().join("elsewhere.bin"), b"bank").unwrap();
        std::fs::write(root.path().join("elsewhere.sha256"), sha256_hex(b"bank")).unwrap();
        for id in ["../elsewhere", "", "a/b", "a.b", "a b"] {
            assert!(ready_pinned(&model_dir, &downloaded, id, "", pins).is_err(), "{id:?}");
        }
        // A choice saved under the old default's name opens the voice that took its place.
        std::fs::write(model_dir.join("af_heart.bin"), b"heart").unwrap();
        assert_eq!(ready_pinned(&model_dir, &downloaded, "af", "", pins).unwrap().bank, model_dir.join("af_heart.bin"));
        // An empty id is refused even with a file that would answer to it.
        std::fs::write(model_dir.join(".bin"), b"bank").unwrap();
        std::fs::write(model_dir.join(".bin.sha256"), sha256_hex(b"bank")).unwrap();
        assert!(ready_pinned(&model_dir, &downloaded, "", "", pins).is_err());
        // Letters, digits, `_` and `-` are a file name.
        std::fs::write(downloaded.join("My-voice_2.bin"), b"bank").unwrap();
        std::fs::write(downloaded.join("My-voice_2.sha256"), sha256_hex(b"bank")).unwrap();
        let ready = ready_pinned(&model_dir, &downloaded, "My-voice_2", "", pins).unwrap();
        assert_eq!(ready.bank, downloaded.join("My-voice_2.bin"));
    }

    #[cfg(unix)]
    #[test]
    fn espeak_is_an_absolute_executable_file_and_a_relative_path_is_never_one() {
        // `/bin/sh` reached by a relative path that climbs to the root from wherever the test runs.
        let relative = format!("{}bin/sh", "../".repeat(40));
        assert!(Path::new(&relative).is_file(), "the probe path must resolve");
        assert_eq!(espeak_program(&relative), None, "an executable file, but not an absolute path");
        assert_eq!(espeak_program("/bin/sh"), Some(PathBuf::from("/bin/sh")));
        assert_eq!(espeak_program("  /bin/sh  "), Some(PathBuf::from("/bin/sh")), "padding is trimmed");
        assert_eq!(espeak_program(""), None);
        assert_eq!(espeak_program("/"), None, "a folder is not a program");
    }

    #[test]
    fn a_line_ends_its_last_sentence_and_adds_no_empty_one() {
        assert_eq!(sentence_pieces("Hello there."), ["Hello there."]);
        assert_eq!(sentence_pieces("One. Two."), ["One.", " Two."]);
        assert_eq!(sentence_pieces("no stop"), ["no stop"]);
        assert_eq!(sentence_pieces("one\ntwo!\n"), ["one", "two!"]);
        assert_eq!(sentence_pieces(""), Vec::<&str>::new());
    }

    #[test]
    fn a_long_sentence_is_cut_near_its_middle() {
        // Nearest the middle wins, whichever way the middle falls.
        assert_eq!(split_point("aaaa bbbb cccc dddd"), 9, "the space in the middle of 19 characters");
        assert_eq!(split_point("aa bbbbbbbbbbbbbbbbbbbbbb c dd"), 25, "of three spaces, the later one is nearest the middle");
        // A clause mark beats a nearer space, and the cut falls after the mark.
        assert_eq!(split_point("aa:bbbbbbbbbbbbbbbbbbbb ccc ddd"), 3);
        // Of two clause marks, the one nearer the middle.
        assert_eq!(split_point("a,bbbbbbbbbbbbbbbbbbbbbb,cccc"), 25);
        assert_eq!(split_point("aaaa,bbbbbbbbbbbbbbbbbbbb,c"), 5);
        // A mark or space at the very start or end is no place to cut.
        assert_eq!(split_point("abcdef,"), 3);
        assert_eq!(split_point(",abcdef"), 3);
        assert_eq!(split_point("abcdef "), 3);
        // No clause, no space: the middle of the word, on a character boundary.
        assert_eq!(split_point("abcdefghij"), 5);
        assert_eq!(split_point("\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}"), 4);
        assert_eq!(split_point("ab"), 1);
    }

    #[test]
    fn a_cut_piece_is_measured_again_and_a_single_character_is_kept_whole() {
        let width = |s: &str| "p".repeat(s.chars().count());
        // Two characters over a cap of one are cut in two.
        let two = split_sentences("xy", 1, &width);
        assert_eq!(two.iter().map(|s| s.text.as_str()).collect::<Vec<_>>(), ["x", "y"]);
        // One character cannot be cut, so it is kept even though it is over the cap.
        let one = split_sentences("x", 1, &|_| "pp".to_string());
        assert_eq!(one, [Sentence { text: "x".into(), phonemes: "pp".into() }]);
        // A piece exactly at the cap is not cut.
        let exact = split_sentences("abcd", 4, &width);
        assert_eq!(exact.iter().map(|s| s.text.as_str()).collect::<Vec<_>>(), ["abcd"]);
        let over = split_sentences("abcde", 4, &width);
        assert_eq!(over.iter().map(|s| s.text.as_str()).collect::<Vec<_>>(), ["ab", "cde"]);
    }

    #[test]
    fn a_ready_voice_cuts_text_and_cannot_render_without_the_runtime_or_model() {
        let ready = Ready { model: PathBuf::from("/no/such/model.onnx"), bank: PathBuf::from("/no/such/bank.bin"), voice_id: "af_heart".into(), espeak: None };
        let sentences = ready.sentences("Good morning. Hello there!");
        assert_eq!(sentences.iter().map(|s| s.text.as_str()).collect::<Vec<_>>(), ["Good morning.", "Hello there!"]);
        assert!(sentences.iter().all(|s| !s.phonemes.is_empty()));
        // No model to run: an error, never silence passed off as a sound.
        assert!(ready.render(&sentences[0]).is_err());
        // Speaking checks the files first, so nothing is played.
        let dir = tempfile::tempdir().unwrap();
        let mut session = crate::voice::LiveVoice::new();
        assert!(speak_kokoro(dir.path(), dir.path(), "af_heart", "", "Hello.", &mut session).is_err());
        assert!(session.playback().is_empty());
    }

    #[cfg(feature = "kokoro")]
    #[test]
    fn onnx_runtime_initializes_environment() {
        // Fails immediately if `ort` asks for a newer ONNX Runtime C API than the linked runtime
        // provides (e.g. when `kokoro` and `pocket` share `sherpa-onnx`'s bundled ONNX Runtime).
        environment().expect("ONNX Runtime environment must initialize");
    }
}
