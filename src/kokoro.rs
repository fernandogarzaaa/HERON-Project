//! Kokoro-82M through ONNX Runtime. Text stays on this computer.
//! The model file must already match [`crate::speech::KOKORO_SHA256`].

use crate::speech::{self, KOKORO_FILE};
use anyhow::{bail, Result};
use std::collections::HashMap;
use std::path::Path;
#[cfg(feature = "kokoro")]
use std::process::Command;
use std::sync::OnceLock;

#[cfg(feature = "kokoro")]
pub const SAMPLE_RATE: u32 = 24_000;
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

/// IPA from espeak-ng when it is installed, otherwise the letters Kokoro already knows.
#[cfg(feature = "kokoro")]
pub fn phonemes(text: &str) -> String {
    if let Some(ipa) = espeak(text) {
        let kept: String = ipa.chars().filter(|c| vocab().contains_key(c)).collect();
        if !kept.trim().is_empty() {
            return kept;
        }
    }
    text.chars().filter(|c| vocab().contains_key(c)).collect()
}

#[cfg(feature = "kokoro")]
fn espeak(text: &str) -> Option<String> {
    let out = Command::new("espeak-ng")
        .args(["-q", "--ipa=3", "-v", "en-us", text])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let text = String::from_utf8(out.stdout).ok()?;
    Some(text.replace(['\n', '\r'], " "))
}

pub fn tokenize(phonemes: &str) -> Vec<i64> {
    let vocab = vocab();
    let mut ids = vec![0];
    for c in phonemes.chars().take(510) {
        if let Some(id) = vocab.get(&c) {
            ids.push(*id);
        }
    }
    ids.push(0);
    ids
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

/// 24 kHz mono PCM from a checksum-verified Kokoro model and one voice bank.
#[cfg(feature = "kokoro")]
pub fn synthesize(model: &Path, voice_bank: &Path, text: &str) -> Result<Vec<f32>> {
    let phonemes = phonemes(text);
    let ids = tokenize(&phonemes);
    if ids.len() < 3 {
        bail!("nothing to say");
    }
    let bank = load_bank(voice_bank)?;
    let style = style_row(&bank, ids.len() - 2)?;
    // Graph optimization overflows the stack on this 82M quantized graph.
    let env = ort::init()
        .build()
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let mut session = ort::session::Session::builder(&env)
        .map_err(|err| anyhow::anyhow!("{err}"))?
        .with_optimization_level(ort::session::builder::GraphOptimizationLevel::Disable)
        .map_err(|err| anyhow::anyhow!("{err}"))?
        .with_memory_pattern(false)
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let mut session = session
        .commit_from_file(model)
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let input_ids = ort::value::Tensor::from_array(([1usize, ids.len()], ids))
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let style = ort::value::Tensor::from_array(([1usize, STYLE_DIM], style))
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let speed = ort::value::Tensor::from_array(([1usize], vec![1.0f32]))
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let outputs = session
        .run(ort::inputs!["input_ids" => input_ids, "style" => style, "speed" => speed])
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    let (_, samples) = outputs["waveform"]
        .try_extract_tensor::<f32>()
        .map_err(|err| anyhow::anyhow!("{err}"))?;
    Ok(samples.to_vec())
}

#[cfg(not(feature = "kokoro"))]
pub fn synthesize(_model: &Path, _voice_bank: &Path, _text: &str) -> Result<Vec<f32>> {
    bail!("the Kokoro runtime is not linked in this build")
}

/// Speak into an open live session. The model path must be the pinned Kokoro file.
pub fn speak_kokoro(
    model_dir: &Path,
    voice_id: &str,
    text: &str,
    session: &mut crate::voice::LiveVoice,
) -> Result<()> {
    let model = model_dir.join(KOKORO_FILE);
    if !speech::file_is_kokoro(&model) {
        bail!("the Kokoro model is missing or failed its checksum");
    }
    let voice = model_dir.join(format!("{voice_id}.bin"));
    if !speech::kokoro_voice_ok(&voice, voice_id) {
        if voice.exists() {
            let _ = std::fs::remove_file(&voice);
        }
        bail!("that Kokoro voice is missing or failed its checksum");
    }
    let pcm = synthesize(&model, &voice, text)?;
    session.play(&pcm);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(feature = "kokoro")]
    #[test]
    fn kokoro_speaks_in_the_live_session() {
        let model_bytes =
            std::fs::read("/tmp/kokoro/model_q8f16.onnx").expect("pinned Kokoro model");
        let voice_bytes = std::fs::read("/tmp/kokoro/af_heart.bin").expect("af_heart");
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
}
