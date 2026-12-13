//! Pocket TTS through sherpa-onnx. The reference clip is a checksum-verified
//! catalog voice, or the owner's own recording. Synthesis does not open a URL.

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
    synthesize(model_dir, &clip, text, session)
}

#[cfg(feature = "pocket")]
fn synthesize(model_dir: &Path, clip: &Path, text: &str, session: &mut LiveVoice) -> Result<()> {
    let config = sherpa_onnx::OfflineTtsConfig {
        model: sherpa_onnx::OfflineTtsModelConfig {
            pocket: sherpa_onnx::OfflineTtsPocketModelConfig {
                lm_flow: Some(model_dir.join("lm_flow.int8.onnx").display().to_string()),
                lm_main: Some(model_dir.join("lm_main.int8.onnx").display().to_string()),
                encoder: Some(model_dir.join("encoder.onnx").display().to_string()),
                decoder: Some(model_dir.join("decoder.int8.onnx").display().to_string()),
                text_conditioner: Some(
                    model_dir
                        .join("text_conditioner.onnx")
                        .display()
                        .to_string(),
                ),
                vocab_json: Some(model_dir.join("vocab.json").display().to_string()),
                token_scores_json: Some(model_dir.join("token_scores.json").display().to_string()),
                ..Default::default()
            },
            num_threads: 2,
            debug: false,
            ..Default::default()
        },
        ..Default::default()
    };
    let tts = sherpa_onnx::OfflineTts::create(&config)
        .ok_or_else(|| anyhow::anyhow!("Pocket could not load"))?;
    let clip = clip
        .to_str()
        .ok_or_else(|| anyhow::anyhow!("the voice path is not unicode"))?;
    let wave = sherpa_onnx::Wave::read(clip)
        .ok_or_else(|| anyhow::anyhow!("Pocket could not read the voice"))?;
    let gen = sherpa_onnx::GenerationConfig {
        speed: 1.0,
        reference_audio: Some(wave.samples().to_vec()),
        reference_sample_rate: wave.sample_rate(),
        ..Default::default()
    };
    let audio = tts
        .generate_with_config(text, &gen, None::<fn(&[f32], f32) -> bool>)
        .ok_or_else(|| anyhow::anyhow!("Pocket produced no audio"))?;
    session.play(audio.samples());
    Ok(())
}

#[cfg(not(feature = "pocket"))]
fn synthesize(
    _model_dir: &Path,
    _clip: &Path,
    _text: &str,
    _session: &mut LiveVoice,
) -> Result<()> {
    bail!("the Pocket runtime is not linked in this build")
}

#[cfg(all(test, feature = "pocket"))]
mod tests {
    use super::*;
    use crate::speech::{accept_model, POCKET_BRIA_SHA256, POCKET_FILES};
    use crate::voices::{AgentVoice, POCKET};

    #[test]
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
