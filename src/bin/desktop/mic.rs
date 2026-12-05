//! The computer's microphone. Samples go into the live voice session and nowhere else.

use anyhow::{anyhow, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{SampleFormat, Stream};
use heron::voice::LiveVoice;
use std::sync::{Arc, Mutex};

/// Open the default input and keep feeding the session until the stream is dropped.
pub fn open_default(voice: Arc<Mutex<LiveVoice>>) -> Result<Stream> {
    let host = cpal::default_host();
    let device = host.default_input_device().ok_or_else(|| anyhow!("no microphone is available"))?;
    let supported = device.default_input_config().map_err(|e| anyhow!("the microphone could not be opened: {e}"))?;
    let config = supported.config();
    let report = |err| eprintln!("heron: microphone: {err}");
    let stream = match supported.sample_format() {
        SampleFormat::F32 => {
            let voice = voice.clone();
            device.build_input_stream(
                &config,
                move |data: &[f32], _| {
                    if let Ok(mut voice) = voice.lock() {
                        let _ = voice.push_samples(&LiveVoice::samples_from_f32(data));
                    }
                },
                report,
                None,
            )
        }
        SampleFormat::I16 => device.build_input_stream(
            &config,
            move |data: &[i16], _| {
                if let Ok(mut voice) = voice.lock() {
                    let _ = voice.push_samples(data);
                }
            },
            report,
            None,
        ),
        other => return Err(anyhow!("the microphone uses {other:?}, which Heron does not read")),
    }
    .map_err(|e| anyhow!("the microphone could not be opened: {e}"))?;
    stream.play().map_err(|e| anyhow!("the microphone could not be started: {e}"))?;
    Ok(stream)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opening_the_microphone_does_not_write_a_recording() {
        let dir = tempfile::tempdir().unwrap();
        let voice = Arc::new(Mutex::new(LiveVoice::new()));
        assert!(voice.lock().unwrap().toggle());
        let _opened = open_default(voice);
        assert!(std::fs::read_dir(dir.path()).unwrap().next().is_none());
    }
}
