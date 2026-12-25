//! The trust verdict for one spoken turn. Heard speech counts as the owner's only when, for that
//! utterance, the camera saw exactly the owner's enrolled face for the whole of it, the voice
//! matched the owner's enrolled voice, Heron was not speaking, the evidence is fresh, and the owner
//! has turned the verdict on. Anything else is outside content. Swift computes the scores; this
//! decides what they mean. A pure function: the handler reads the clock once and passes `now` in.

/// Evidence older than this, measured from the end of the utterance, fails. U0's protocol may
/// change it once on-device recognition delay is measured.
pub const STALE_MS: i64 = 10_000;

/// Speech that starts this soon after Heron's playback went silent may be its own voice coming back
/// through the microphone (T1), so it is outside content.
pub const ECHO_GUARD_MS: i64 = 500;

/// Where a spoken turn came from. Siri is not one: it stays on `/api/ask` (OQ1-B).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    /// The Mac app's push-to-talk button.
    Talk,
    /// Hands-free listening at the desk.
    Desk,
}

impl Source {
    /// `talk` or `desk`; anything else, `siri` included, is refused.
    pub fn parse(text: &str) -> Option<Source> {
        match text {
            "talk" => Some(Source::Talk),
            "desk" => Some(Source::Desk),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Source::Talk => "talk",
            Source::Desk => "desk",
        }
    }
}

/// A window on the host clock, in milliseconds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub start: i64,
    pub end: i64,
}

/// What the Mac measured around one utterance. Only numbers: never a frame or audio.
#[derive(Debug, Clone, PartialEq)]
pub struct Evidence {
    /// Fewest and most faces over the frames sampled in the utterance.
    pub faces_min: u8,
    pub faces_max: u8,
    /// The longest contiguous window around the utterance in which every sampled frame had one face.
    pub face_span: Span,
    /// The lowest owner-match score over the frames in `face_span`.
    pub face_score: f32,
    /// One score over the whole utterance's audio.
    pub voice_score: f32,
    /// Frames sampled inside `face_span`.
    pub face_samples: u16,
    /// The enrollment the scores were computed against.
    pub enrollment_version: String,
}

/// One spoken turn, as `POST /api/voice/utterance` received it.
#[derive(Debug, Clone, PartialEq)]
pub struct UtteranceInput {
    pub text: String,
    pub source: Source,
    pub agent_id: Option<String>,
    /// The owner's current conversation. Used only for an `Owner` turn.
    pub session_id: Option<String>,
    pub utterance: Span,
    pub last_playback_end_ms: Option<i64>,
    /// True if any of Heron's playback overlapped `[start - 500, end]`.
    pub heron_speaking: bool,
    /// Heron's own voice was playing during the utterance itself, with no margin around it.
    pub overlaps_playback: bool,
    /// Another app was playing sound, or could have been, so the words may be a video's.
    pub others_playing: bool,
    /// Absent when Agent Link is off or before enrollment.
    pub evidence: Option<Evidence>,
    /// How it was said. It changes only how the agent is told to answer, never whose words they are.
    pub manner: Manner,
}

/// What the person on a call has in front of them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Screen {
    /// The conversation at the Mac.
    #[default]
    Mac,
    /// The call screen of a paired phone, which shows cards.
    Phone,
    /// The road.
    Car,
}

/// Part of a live call, and whether it cut the agent's last answer off. Talk only.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Manner {
    pub call: bool,
    pub interrupted: bool,
    pub screen: Screen,
}

/// The owner's enrolled face and voice, as far as the verdict needs them.
#[derive(Debug, Clone, PartialEq)]
pub struct Enrollment {
    pub version: String,
    pub face_threshold: f32,
    pub voice_threshold: f32,
    /// Enrolled under other models or thresholds: nothing matches it until the owner re-enrolls,
    /// not even evidence that names its recomputed version.
    pub stale: bool,
}

/// Why a turn is outside content: the first check it failed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    NoEvidence,
    HeronSpeaking,
    NotEnrolled,
    EnrollmentStale,
    FacesNotOne,
    FaceSpanShort,
    FaceBelowThreshold,
    VoiceBelowThreshold,
    EvidenceStale,
    /// Every check passed, and the owner has not turned on "Trust my verified voice".
    OwnerVerdictDisabled,
}

impl Reason {
    pub fn as_str(self) -> &'static str {
        match self {
            Reason::NoEvidence => "no_evidence",
            Reason::HeronSpeaking => "heron_speaking",
            Reason::NotEnrolled => "not_enrolled",
            Reason::EnrollmentStale => "enrollment_stale",
            Reason::FacesNotOne => "faces_not_one",
            Reason::FaceSpanShort => "face_span_short",
            Reason::FaceBelowThreshold => "face_below_threshold",
            Reason::VoiceBelowThreshold => "voice_below_threshold",
            Reason::EvidenceStale => "evidence_stale",
            Reason::OwnerVerdictDisabled => "owner_verdict_disabled",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Owner,
    Outside(Reason),
}

impl Verdict {
    /// `owner`, or `outside`.
    pub fn label(self) -> &'static str {
        match self {
            Verdict::Owner => "owner",
            Verdict::Outside(_) => "outside",
        }
    }

    /// The reason for an outside verdict; empty for `Owner`.
    pub fn reason(self) -> &'static str {
        match self {
            Verdict::Owner => "",
            Verdict::Outside(r) => r.as_str(),
        }
    }

    /// `owner` or `outside(<reason>)`, as the audit log writes it.
    pub fn audit_text(self) -> String {
        match self {
            Verdict::Owner => "owner".into(),
            Verdict::Outside(r) => format!("outside({})", r.as_str()),
        }
    }
}

/// The signature of [`verdict`], so routing can be handed another one (the invariant sweep passes a
/// weakened one and expects to see it caught).
pub type VerdictFn = fn(&UtteranceInput, Option<&Enrollment>, i64, bool) -> Verdict;

/// Decide one spoken turn. `owner_enabled` is the `link_owner_verdict` setting, off by default:
/// while it is off, a turn that passes every check is still outside content.
pub fn verdict(input: &UtteranceInput, enrollment: Option<&Enrollment>, now: i64, owner_enabled: bool) -> Verdict {
    let outside = Verdict::Outside;
    let Some(ev) = &input.evidence else { return outside(Reason::NoEvidence) };
    // A playback that ended after the utterance began overlapped it: outside too, whatever the flag says.
    if input.heron_speaking || input.last_playback_end_ms.is_some_and(|end| input.utterance.start.saturating_sub(end) <= ECHO_GUARD_MS) {
        return outside(Reason::HeronSpeaking);
    }
    let Some(enrollment) = enrollment else { return outside(Reason::NotEnrolled) };
    if enrollment.stale || ev.enrollment_version != enrollment.version {
        return outside(Reason::EnrollmentStale);
    }
    if ev.faces_min != 1 || ev.faces_max != 1 {
        return outside(Reason::FacesNotOne);
    }
    // The face was seen for the whole utterance: at least two samples, one at or before its start
    // and one at or after its end.
    if ev.face_samples < 2 || ev.face_span.start > input.utterance.start || ev.face_span.end < input.utterance.end {
        return outside(Reason::FaceSpanShort);
    }
    // A NaN score is not at or above anything, so it fails here too.
    if !at_least(ev.face_score, enrollment.face_threshold) {
        return outside(Reason::FaceBelowThreshold);
    }
    if !at_least(ev.voice_score, enrollment.voice_threshold) {
        return outside(Reason::VoiceBelowThreshold);
    }
    // An utterance that ends after `now` is not from this clock either.
    let age = now.saturating_sub(input.utterance.end);
    if !(0..=STALE_MS).contains(&age) {
        return outside(Reason::EvidenceStale);
    }
    if !owner_enabled {
        return outside(Reason::OwnerVerdictDisabled);
    }
    Verdict::Owner
}

fn at_least(score: f32, threshold: f32) -> bool {
    matches!(score.partial_cmp(&threshold), Some(std::cmp::Ordering::Greater | std::cmp::Ordering::Equal))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) const NOW: i64 = 1_000_000;

    pub(crate) fn enrollment() -> Enrollment {
        Enrollment { version: "v1".into(), face_threshold: 0.7, voice_threshold: 0.6, stale: false }
    }

    /// A turn that passes every check, ending 1 s before `NOW`.
    pub(crate) fn passing(source: Source) -> UtteranceInput {
        let utterance = Span { start: NOW - 3_000, end: NOW - 1_000 };
        UtteranceInput {
            text: "what's on my calendar".into(),
            source,
            agent_id: None,
            session_id: None,
            utterance,
            last_playback_end_ms: None,
            overlaps_playback: false,
            others_playing: false,
            heron_speaking: false,
            evidence: Some(Evidence {
                faces_min: 1,
                faces_max: 1,
                face_span: Span { start: utterance.start - 400, end: utterance.end + 400 },
                face_score: 0.9,
                voice_score: 0.9,
                face_samples: 4,
                enrollment_version: "v1".into(),
            }),
            manner: Manner::default(),
        }
    }

    /// [`passing`] from the desk, scored against the enrollment `version`.
    pub(crate) fn passing_with_version(version: &str) -> UtteranceInput {
        let mut input = passing(Source::Desk);
        input.evidence.as_mut().unwrap().enrollment_version = version.into();
        input
    }

    fn decide(input: &UtteranceInput) -> Verdict {
        verdict(input, Some(&enrollment()), NOW, true)
    }

    fn with(edit: impl FnOnce(&mut UtteranceInput)) -> UtteranceInput {
        let mut input = passing(Source::Desk);
        edit(&mut input);
        input
    }

    fn ev(input: &mut UtteranceInput) -> &mut Evidence {
        input.evidence.as_mut().unwrap()
    }

    /// One row per check: failing only that check gives its own reason. The rows at the boundary
    /// pass, so a check that is off by one shows here.
    #[test]
    fn verdict_requires_every_check() {
        assert_eq!(decide(&passing(Source::Talk)), Verdict::Owner);
        assert_eq!(decide(&passing(Source::Desk)), Verdict::Owner);
        let failing: Vec<(&str, UtteranceInput, Reason)> = vec![
            ("no evidence", with(|i| i.evidence = None), Reason::NoEvidence),
            ("heron speaking", with(|i| i.heron_speaking = true), Reason::HeronSpeaking),
            ("just after playback", with(|i| i.last_playback_end_ms = Some(i.utterance.start - ECHO_GUARD_MS)), Reason::HeronSpeaking),
            ("playback ending mid-utterance", with(|i| i.last_playback_end_ms = Some(i.utterance.start + 1)), Reason::HeronSpeaking),
            ("other enrollment", with(|i| ev(i).enrollment_version = "v0".into()), Reason::EnrollmentStale),
            ("nobody in frame", with(|i| ev(i).faces_min = 0), Reason::FacesNotOne),
            ("a second face", with(|i| ev(i).faces_max = 2), Reason::FacesNotOne),
            ("one sample", with(|i| ev(i).face_samples = 1), Reason::FaceSpanShort),
            ("face from after the start", with(|i| { let u = i.utterance; ev(i).face_span.start = u.start + 1 }), Reason::FaceSpanShort),
            ("face gone before the end", with(|i| { let u = i.utterance; ev(i).face_span.end = u.end - 1 }), Reason::FaceSpanShort),
            ("face below threshold", with(|i| ev(i).face_score = 0.69), Reason::FaceBelowThreshold),
            ("face score NaN", with(|i| ev(i).face_score = f32::NAN), Reason::FaceBelowThreshold),
            ("voice below threshold", with(|i| ev(i).voice_score = 0.59), Reason::VoiceBelowThreshold),
            ("voice score NaN", with(|i| ev(i).voice_score = f32::NAN), Reason::VoiceBelowThreshold),
            ("old evidence", with(|i| i.utterance.end = NOW - STALE_MS - 1), Reason::EvidenceStale),
            ("from the future", with(|i| { i.utterance.end = NOW + 1; ev(i).face_span.end = NOW + 1 }), Reason::EvidenceStale),
        ];
        for (name, input, reason) in failing {
            assert_eq!(decide(&input), Verdict::Outside(reason), "{name}");
        }
        assert_eq!(verdict(&passing(Source::Desk), None, NOW, true), Verdict::Outside(Reason::NotEnrolled));
        let at_the_edge: Vec<(&str, UtteranceInput)> = vec![
            ("scores at the thresholds", with(|i| { ev(i).face_score = 0.7; ev(i).voice_score = 0.6 })),
            ("two samples", with(|i| ev(i).face_samples = 2)),
            ("playback ended long enough before", with(|i| i.last_playback_end_ms = Some(i.utterance.start - ECHO_GUARD_MS - 1))),
            ("span equal to the utterance", with(|i| { let u = i.utterance; ev(i).face_span = u })),
            ("exactly STALE_MS old", with(|i| i.utterance.end = NOW - STALE_MS)),
            ("ending now", with(|i| { i.utterance.end = NOW; ev(i).face_span.end = NOW })),
        ];
        for (name, input) in at_the_edge {
            assert_eq!(decide(&input), Verdict::Owner, "{name}");
        }
    }

    #[test]
    fn stale_face_window_is_unverified() {
        // The face window is from an earlier moment: it ends before the utterance does.
        let earlier = with(|i| {
            let e = ev(i);
            e.face_span = Span { start: NOW - 20_000, end: NOW - 15_000 };
        });
        assert_eq!(decide(&earlier), Verdict::Outside(Reason::FaceSpanShort));
        // The whole utterance, and its evidence, are older than STALE_MS.
        let old = with(|i| {
            i.utterance = Span { start: NOW - 30_000, end: NOW - 20_000 };
            ev(i).face_span = Span { start: NOW - 31_000, end: NOW - 19_000 };
        });
        assert_eq!(decide(&old), Verdict::Outside(Reason::EvidenceStale));
    }

    #[test]
    fn face_span_needs_two_bracketing_samples() {
        let u = passing(Source::Desk).utterance;
        let cases = [
            // (span, samples, verified)
            (Span { start: u.start, end: u.end }, 2, true),
            (Span { start: u.start, end: u.end }, 1, false),
            (Span { start: u.start, end: u.end }, 0, false),
            (Span { start: u.start + 1, end: u.end }, 5, false),
            (Span { start: u.start, end: u.end - 1 }, 5, false),
            (Span { start: u.start - 1, end: u.end + 1 }, 2, true),
        ];
        for (span, samples, verified) in cases {
            let input = with(|i| {
                ev(i).face_span = span;
                ev(i).face_samples = samples;
            });
            let want = if verified { Verdict::Owner } else { Verdict::Outside(Reason::FaceSpanShort) };
            assert_eq!(decide(&input), want, "{span:?} with {samples} samples");
        }
    }

    #[test]
    fn owner_verdict_disabled_by_default() {
        assert!(!crate::config::AgentConfig::default().link_owner_verdict, "the Owner verdict starts off");
        let input = passing(Source::Talk);
        assert_eq!(verdict(&input, Some(&enrollment()), NOW, false), Verdict::Outside(Reason::OwnerVerdictDisabled));
        // A failing check is still reported as itself, not as the switch.
        let speaking = with(|i| i.heron_speaking = true);
        assert_eq!(verdict(&speaking, Some(&enrollment()), NOW, false), Verdict::Outside(Reason::HeronSpeaking));
        assert_eq!(verdict(&input, Some(&enrollment()), NOW, true), Verdict::Owner);
    }

    #[test]
    fn heron_speaking_is_outside() {
        for source in [Source::Talk, Source::Desk] {
            let mut input = passing(source);
            input.heron_speaking = true;
            assert_eq!(decide(&input), Verdict::Outside(Reason::HeronSpeaking), "{source:?}");
        }
    }

    /// T1: speech starting within 500 ms after Heron's playback went silent is Heron's own voice as
    /// far as the verdict knows, even when `heron_speaking` is false.
    #[test]
    fn speech_just_after_playback_is_outside() {
        for source in [Source::Talk, Source::Desk] {
            let start = passing(source).utterance.start;
            for (gap, want) in [(0, Verdict::Outside(Reason::HeronSpeaking)), (ECHO_GUARD_MS, Verdict::Outside(Reason::HeronSpeaking)), (-2_000, Verdict::Outside(Reason::HeronSpeaking)), (ECHO_GUARD_MS + 1, Verdict::Owner)] {
                let mut input = passing(source);
                input.last_playback_end_ms = Some(start - gap);
                assert_eq!(decide(&input), want, "{source:?} gap {gap}");
            }
        }
    }

    #[test]
    fn enrollment_version_mismatch_is_outside() {
        let mut newer = enrollment();
        newer.version = "v2".into();
        assert_eq!(verdict(&passing(Source::Desk), Some(&newer), NOW, true), Verdict::Outside(Reason::EnrollmentStale));
        let empty = with(|i| ev(i).enrollment_version = String::new());
        assert_eq!(decide(&empty), Verdict::Outside(Reason::EnrollmentStale));
    }

    #[test]
    fn reasons_and_labels_are_the_wire_strings() {
        assert_eq!(Verdict::Owner.audit_text(), "owner");
        assert_eq!((Verdict::Owner.label(), Verdict::Owner.reason()), ("owner", ""));
        let v = Verdict::Outside(Reason::VoiceBelowThreshold);
        assert_eq!((v.label(), v.reason(), v.audit_text().as_str()), ("outside", "voice_below_threshold", "outside(voice_below_threshold)"));
        assert_eq!(Source::parse("siri"), None);
        assert_eq!(Source::parse("Talk"), None);
        assert_eq!(Source::parse("desk").map(Source::as_str), Some("desk"));
        assert_eq!(Source::parse("talk").map(Source::as_str), Some("talk"));
    }
}
