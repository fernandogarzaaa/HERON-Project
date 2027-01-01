import Foundation
import HeronCore

/// Settings › Voice: Heron's own voice, which lives in the core's settings, Read replies aloud, and the espeak-ng
/// that sharpens Kokoro's pronunciation.
extension SettingsStore {
    /// The engines and voices the core offers, and the speech keys of its settings.
    public func loadVoice() async {
        if let listing = try? await client.voices() { voiceListing = listing }
        await voicePacks.load()
        let speechRead = beginSpeechRead()
        guard let core = try? await client.settings() else { return }
        voice = AgentVoice(engine: core.voiceEngine, // "af" was the default of an older Kokoro; the core speaks with Heart for it.
                           voiceID: core.voiceEngine == AgentVoice.kokoro && core.voiceID == "af" ? AgentVoice.defaultVoiceID : core.voiceID)
        applySpeechRead(core, at: speechRead)
        espeakPath = core.espeakPath
    }

    /// Heron's voice. Shown as chosen at once; if the core refuses it, the old voice comes back with the core's reason.
    public func setVoice(_ next: AgentVoice) async {
        let before = voice
        voice = next
        do {
            try await client.setVoice(next)
            voiceError = nil
        } catch {
            voice = before
            voiceError = describe(error)
        }
    }

    public func setReadRepliesAloud(_ on: Bool) async {
        let before = readRepliesAloud
        speechRevision += 1
        let revision = speechRevision
        savingSpeechPreference = true
        updateSpeechPreference(on)
        do {
            try await client.setReadRepliesAloud(on)
            guard revision == speechRevision else { return }
            voiceError = nil
        } catch {
            guard revision == speechRevision else { return }
            updateSpeechPreference(before)
            voiceError = describe(error)
        }
        savingSpeechPreference = false
    }

    // MARK: espeak-ng

    /// Looks for espeak-ng in the usual install places. A hit is only offered: the owner confirms it with `useEspeak`.
    public func findEspeak() {
        if let found = espeakLocations.first(where: { isExecutableFile($0) }) {
            espeakCandidate = found
            espeakNote = "Found espeak-ng at \(found)."
        } else {
            espeakCandidate = nil
            espeakNote = "espeak-ng isn't in the usual places. Install it (for example with Homebrew) and look again. Heron never searches your PATH."
        }
    }

    /// The owner confirmed this espeak-ng. An empty path turns it off.
    public func useEspeak(_ path: String) async {
        let before = espeakPath
        do {
            try await client.setEspeakPath(path)
            espeakPath = path
            espeakCandidate = nil
            espeakNote = path.isEmpty ? "Pronunciation help is off." : "Heron will use espeak-ng at \(path)."
            voiceError = nil
        } catch {
            espeakPath = before
            voiceError = describe(error)
        }
    }
}
