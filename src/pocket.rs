//! Pocket TTS through sherpa-onnx. The reference clip is a checksum-verified
//! catalog voice, or a recording of a person who agreed ([`crate::voice_clones`]). Synthesis does not open a URL.

use crate::speech;
use crate::voice::LiveVoice;
use anyhow::{bail, Result};
use std::path::Path;

/// Speak with the pinned Pocket files into the live session.
pub fn speak(model_dir: &Path, voice_id: &str, text: &str, session: &mut LiveVoice) -> Result<()> {
    if !speech::pocket_files_ok(model_dir) {
        bail!("the Pocket model is missing or failed its checksum");
    }
    let clip = model_dir.join(format!("{voice_id}.wav"));
    if !speech::pocket_voice_ok(&clip, voice_id) {
        if clip.exists() {
            let _ = std::fs::remove_file(&clip);
        }
        bail!("that Pocket voice is missing or failed its checksum");
    }
    // A closer copy, when the owner downloaded what makes it.
    if let Some(samples) = crate::qwen::speak(&clip, text) {
        session.play(&samples);
        return Ok(());
    }
    synthesize(model_dir, &clip, text, session)
}

/// The model, kept between sentences: loading it takes about a second. It is let go after some minutes
/// without a word, since it holds several hundred megabytes.
#[cfg(feature = "pocket")]
struct Loaded {
    dir: std::path::PathBuf,
    tts: std::sync::Arc<sherpa_onnx::OfflineTts>,
    used: std::time::Instant,
}

#[cfg(feature = "pocket")]
static LOADED: std::sync::Mutex<Option<Loaded>> = std::sync::Mutex::new(None);
#[cfg(feature = "pocket")]
const IDLE: std::time::Duration = std::time::Duration::from_secs(300);

/// Let go of the model, and with it of the voices it remembers.
pub fn forget() {
    #[cfg(feature = "pocket")]
    LOADED.lock().unwrap_or_else(|e| e.into_inner()).take();
}

#[cfg(feature = "pocket")]
fn engine(model_dir: &Path) -> Result<std::sync::Arc<sherpa_onnx::OfflineTts>> {
    let mut slot = LOADED.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(loaded) = slot.as_mut().filter(|l| l.dir == model_dir) {
        loaded.used = std::time::Instant::now();
        return Ok(loaded.tts.clone());
    }
    let file = |name: &str| Some(model_dir.join(name).display().to_string());
    let config = sherpa_onnx::OfflineTtsConfig {
        model: sherpa_onnx::OfflineTtsModelConfig {
            pocket: sherpa_onnx::OfflineTtsPocketModelConfig {
                lm_flow: file("lm_flow.int8.onnx"),
                lm_main: file("lm_main.int8.onnx"),
                encoder: file("encoder.onnx"),
                decoder: file("decoder.int8.onnx"),
                text_conditioner: file("text_conditioner.onnx"),
                vocab_json: file("vocab.json"),
                token_scores_json: file("token_scores.json"),
                // Reading a recording again for every sentence would cost more than the sentence.
                voice_embedding_cache_capacity: 4,
            },
            num_threads: 2,
            debug: false,
            ..Default::default()
        },
        ..Default::default()
    };
    let tts = std::sync::Arc::new(sherpa_onnx::OfflineTts::create(&config).ok_or_else(|| anyhow::anyhow!("Pocket could not load"))?);
    let watched = slot.is_some();
    *slot = Some(Loaded { dir: model_dir.to_path_buf(), tts: tts.clone(), used: std::time::Instant::now() });
    if !watched {
        std::thread::spawn(|| loop {
            std::thread::sleep(IDLE / 5);
            let mut slot = LOADED.lock().unwrap_or_else(|e| e.into_inner());
            if slot.as_ref().is_none_or(|l| l.used.elapsed() > IDLE) {
                *slot = None;
                return;
            }
        });
    }
    Ok(tts)
}

#[cfg(feature = "pocket")]
fn synthesize(model_dir: &Path, clip: &Path, text: &str, session: &mut LiveVoice) -> Result<()> {
    let tts = engine(model_dir)?;
    let clip = clip.to_str().ok_or_else(|| anyhow::anyhow!("the voice path is not unicode"))?;
    let wave = sherpa_onnx::Wave::read(clip).ok_or_else(|| anyhow::anyhow!("Pocket could not read the voice"))?;
    let gen = sherpa_onnx::GenerationConfig {
        speed: 1.0,
        reference_audio: Some(wave.samples().to_vec()),
        reference_sample_rate: wave.sample_rate(),
        ..Default::default()
    };
    let audio = tts.generate_with_config(text, &gen, None::<fn(&[f32], f32) -> bool>).ok_or_else(|| anyhow::anyhow!("Pocket produced no audio"))?;
    session.play(audio.samples());
    Ok(())
}

#[cfg(not(feature = "pocket"))]
fn synthesize(_model_dir: &Path, _clip: &Path, _text: &str, _session: &mut LiveVoice) -> Result<()> {
    bail!("the Pocket runtime is not linked in this build")
}

/// The English words in 24 kHz samples. The model is loaded for each recording, which takes about a second.
#[cfg(feature = "pocket")]
pub fn words(home: &Path, samples: &[f32]) -> Result<String> {
    if !crate::voice_clones::ready(home) {
        bail!("the voice engine is not downloaded");
    }
    let file = |name: &str| Some(crate::voice_clones::words_folder(home).join(name).display().to_string());
    let mut config = sherpa_onnx::OfflineRecognizerConfig::default();
    config.model_config.nemo_ctc.model = file("model.int8.onnx");
    config.model_config.tokens = file("tokens.txt");
    config.model_config.num_threads = 2;
    let heard = sherpa_onnx::OfflineRecognizer::create(&config).and_then(|ears| {
        let stream = ears.create_stream();
        stream.accept_waveform(crate::voice_clones::RATE as i32, samples);
        ears.decode(&stream);
        stream.get_result()
    });
    Ok(heard.ok_or_else(|| anyhow::anyhow!("the recording could not be checked"))?.text)
}

#[cfg(not(feature = "pocket"))]
pub fn words(_home: &Path, _samples: &[f32]) -> Result<String> {
    bail!("the Pocket runtime is not linked in this build")
}

/// The voice in 24 kHz samples as numbers, for telling whether two recordings are of one person.
#[cfg(feature = "pocket")]
pub fn voice_print(home: &Path, samples: &[f32]) -> Result<Vec<f32>> {
    if !crate::voice_clones::ready(home) {
        bail!("the voice engine is not downloaded");
    }
    let model = home.join("voices").join(crate::voices::POCKET).join(crate::voice_clones::SPEAKER_FILE);
    let config = sherpa_onnx::SpeakerEmbeddingExtractorConfig { model: Some(model.display().to_string()), num_threads: 2, ..Default::default() };
    let print = sherpa_onnx::SpeakerEmbeddingExtractor::create(&config).and_then(|ears| {
        let stream = ears.create_stream()?;
        stream.accept_waveform(crate::voice_clones::RATE as i32, samples);
        stream.input_finished();
        ears.compute(&stream)
    });
    let print = print.ok_or_else(|| anyhow::anyhow!("the recording could not be checked"))?;
    Ok(print.iter().zip(crate::voice_clones::mean()).map(|(p, m)| p - m).collect())
}

#[cfg(not(feature = "pocket"))]
pub fn voice_print(_home: &Path, _samples: &[f32]) -> Result<Vec<f32>> {
    bail!("the Pocket runtime is not linked in this build")
}

#[cfg(all(test, feature = "pocket"))]
mod tests {
    use super::*;
    use crate::speech::{accept_model, POCKET_BRIA_SHA256, POCKET_FILES};
    use crate::voices::{AgentVoice, POCKET};

    /// Speaks with the real engine, unpacked into `/tmp/pocket`. Run it with `--ignored`.
    #[test]
    #[ignore = "needs the Pocket engine's archive unpacked in /tmp/pocket"]
    fn pocket_speaks_in_the_live_session() {
        let src = Path::new("/tmp/pocket/sherpa-onnx-pocket-tts-int8-2026-01-26");
        let home = tempfile::tempdir().unwrap();
        for (name, sha) in POCKET_FILES {
            let bytes = std::fs::read(src.join(name)).expect(name);
            accept_model(home.path(), POCKET, name, &bytes, sha).unwrap();
        }
        let wav = std::fs::read(src.join("test_wavs/bria.wav")).unwrap();
        accept_model(home.path(), POCKET, "bria.wav", &wav, POCKET_BRIA_SHA256).unwrap();
        let mut session = LiveVoice::new();
        assert!(session.toggle());
        let voice = AgentVoice {
            engine: POCKET.into(),
            voice_id: "bria".into(),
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
        assert!(pcm.len() > 8_000, "audio was too short: {}", pcm.len());
        let energy = pcm.iter().map(|s| s * s).sum::<f32>() / pcm.len() as f32;
        assert!(energy.sqrt() > 0.01, "audio was silent: {energy}");
        assert_eq!(session.phase(), crate::voice::VoicePhase::Speaking);
    }
}
