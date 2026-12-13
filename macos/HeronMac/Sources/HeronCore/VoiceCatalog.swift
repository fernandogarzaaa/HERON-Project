import Foundation

/// Kokoro and Pocket voices the core accepts (`src/voices.rs`), and the Mac's own voice. Kokoro `af_heart` is the
/// default. Pocket is optional. `owner` is not listed: a spoken clone stays off until the owner has recorded.
/// This list is the fallback for the picker until `GET /api/voices` has answered.
public enum VoiceEngine: String, CaseIterable, Sendable, Equatable {
    case system
    case kokoro
    case pocket

    public var title: String {
        switch self {
        case .system: "The Mac's voice"
        case .kokoro: "Kokoro"
        case .pocket: "Pocket (optional)"
        }
    }
}


public enum VoiceCatalog {
    public static let kokoroVoices: [String] = [
        "af", "af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore", "af_nicole", "af_nova", "af_river", "af_sarah", "af_sky",
        "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_michael", "am_onyx", "am_puck", "am_santa",
        "bf_alice", "bf_emma", "bf_isabella", "bf_lily", "bm_daniel", "bm_fable", "bm_george", "bm_lewis",
        "ef_dora", "em_alex", "em_santa", "ff_siwis", "hf_alpha", "hf_beta", "hm_omega", "hm_psi", "if_sara", "im_nicola",
        "jf_alpha", "jf_gongitsune", "jf_nezumi", "jf_tebukuro", "jm_kumo", "pf_dora", "pm_alex", "pm_santa",
        "zf_xiaobei", "zf_xiaoni", "zf_xiaoxiao", "zf_xiaoyi", "zm_yunjian", "zm_yunxi", "zm_yunxia", "zm_yunyang",
    ]

    public static let pocketVoices: [String] = [
        "alba", "anna", "azelma", "bill_boerst", "caro_davy", "charles", "cosette", "eponine", "eve", "fantine", "george", "jane", "jean", "javert",
        "marius", "mary", "michael", "paul", "peter_yearsley", "stuart_bell", "vera", "estelle", "giovanni", "juergen", "lola", "rafael", "bria", "loona",
    ]

    public static func voices(for engine: VoiceEngine) -> [String] {
        switch engine {
        case .system: [AgentVoice.system]
        case .kokoro: kokoroVoices
        case .pocket: pocketVoices
        }
    }

    /// Whether the core will accept this choice. `owner` is refused here, the same as a core with no recording.
    public static func isAllowed(_ voice: AgentVoice) -> Bool {
        guard let engine = VoiceEngine(rawValue: voice.engine) else { return false }
        return voices(for: engine).contains(voice.voiceID)
    }

    /// A voice the picker can show. An unknown id falls back to Kokoro `af_heart`.
    public static func normalized(_ voice: AgentVoice) -> AgentVoice {
        isAllowed(voice) ? voice : .kokoroDefault
    }
}
