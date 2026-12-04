//! Live voice.
//!
//! Audio stays in the session and is never written to disk. A spoken word cannot
//! approve an action. Turn-taking is half-duplex: while Heron is speaking, what the
//! owner says is held and becomes the next turn when Heron finishes. The Talk
//! button opens and closes the session. The microphone hands samples to that
//! session and keeps only a count and a peak.

use anyhow::{bail, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoicePhase {
    Listening,
    Speaking,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Heard {
    /// The owner finished a turn while Heron was listening.
    Turn(String),
    /// Heron is speaking, so the words wait.
    Held,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LiveVoice {
    open: bool,
    phase: VoicePhase,
    transcript: Vec<String>,
    held: Option<String>,
    samples: usize,
    peak: u16,
}

impl LiveVoice {
    pub fn new() -> Self {
        LiveVoice { open: false, phase: VoicePhase::Listening, transcript: vec![], held: None, samples: 0, peak: 0 }
    }

    pub fn is_open(&self) -> bool {
        self.open
    }

    /// The Talk button. Opening starts a listening session. Closing drops held speech.
    pub fn toggle(&mut self) -> bool {
        if self.open {
            self.open = false;
            self.phase = VoicePhase::Listening;
            self.held = None;
        } else {
            self.open = true;
            self.phase = VoicePhase::Listening;
        }
        self.open
    }

    pub fn samples(&self) -> usize {
        self.samples
    }

    pub fn peak(&self) -> u16 {
        self.peak
    }

    /// Microphone samples. They stay in this session. Nothing is written.
    pub fn push_samples(&mut self, pcm: &[i16]) -> Result<()> {
        if !self.open {
            bail!("talk is off");
        }
        for sample in pcm {
            self.peak = self.peak.max(sample.unsigned_abs());
        }
        self.samples += pcm.len();
        Ok(())
    }

    pub fn phase(&self) -> VoicePhase {
        self.phase
    }

    pub fn transcript(&self) -> &[String] {
        &self.transcript
    }

    pub fn begin_speaking(&mut self, words: &str) {
        let words = words.trim();
        if !words.is_empty() {
            self.transcript.push(format!("heron: {words}"));
        }
        self.phase = VoicePhase::Speaking;
    }

    /// Heron finished speaking. The owner's held words, if any, are the next turn.
    pub fn end_speaking(&mut self) -> Option<String> {
        self.phase = VoicePhase::Listening;
        self.held.take()
    }

    /// Take one utterance. Empty words are ignored.
    pub fn hear(&mut self, words: &str) -> Option<Heard> {
        let words = words.trim();
        if words.is_empty() {
            return None;
        }
        self.transcript.push(format!("owner: {words}"));
        if self.phase == VoicePhase::Speaking {
            self.held = Some(words.to_string());
            Some(Heard::Held)
        } else {
            Some(Heard::Turn(words.to_string()))
        }
    }

    /// Audio is not a file. This always refuses, whatever the bytes are.
    pub fn persist_audio(&self, bytes: &[u8]) -> Result<()> {
        let _ = bytes;
        bail!("live voice audio stays on this computer and is not written to disk");
    }

    /// A spoken yes is not an approval. The desktop or the phone answers those.
    pub fn approval_from_speech(&self, words: &str) -> Result<()> {
        let _ = words;
        bail!("a spoken turn cannot approve an action");
    }
}

impl Default for LiveVoice {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_microphone_keeps_samples_in_memory_and_cannot_approve() {
        let mut voice = LiveVoice::new();
        assert!(voice.push_samples(&[1, -2, 3]).is_err());
        assert!(voice.toggle());
        voice.push_samples(&[1, -40, 3]).unwrap();
        assert_eq!((voice.samples(), voice.peak(), voice.is_open()), (3, 40, true));
        assert!(!voice.toggle());
        assert_eq!(voice.samples(), 3);
        let err = voice.persist_audio(&[1, 2, 3, 4]).unwrap_err();
        assert!(err.to_string().contains("not written to disk"));
        assert!(voice.approval_from_speech("yes").unwrap_err().to_string().contains("cannot approve"));
    }

    #[test]
    fn audio_is_not_written_and_speech_cannot_approve() {
        let voice = LiveVoice::new();
        let err = voice.persist_audio(b"not-a-recording").unwrap_err();
        assert!(err.to_string().contains("not written to disk"));
        let err = voice.approval_from_speech("yes").unwrap_err();
        assert!(err.to_string().contains("cannot approve"));
    }

    #[test]
    fn half_duplex_holds_the_owners_words_until_heron_finishes() {
        let mut voice = LiveVoice::new();
        assert_eq!(voice.hear("what's on tomorrow?"), Some(Heard::Turn("what's on tomorrow?".into())));
        voice.begin_speaking("You have a garden call at ten.");
        assert_eq!(voice.phase(), VoicePhase::Speaking);
        assert_eq!(voice.hear("and Friday?"), Some(Heard::Held));
        assert_eq!(voice.end_speaking().as_deref(), Some("and Friday?"));
        assert_eq!(voice.phase(), VoicePhase::Listening);
        assert_eq!(
            voice.transcript(),
            ["owner: what's on tomorrow?", "heron: You have a garden call at ten.", "owner: and Friday?"]
        );
    }
}
