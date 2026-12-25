import AVFoundation

/// What the demo says on a call, recorded in Heron's own Kokoro voices: there is no computer to speak for it.
enum DemoVoices {
    static let sample = "Hi, I'm one of your bots. I'll call you when something needs you."
    /// Every sentence the demo can say, and the end of the name of its recording in `Voices`.
    static let lines = [
        "Hi, it's Heron.": "heron", "Hi, it's Willow.": "willow", "Hi, it's Mango.": "mango", "Hi, it's Reed.": "reed",
        "I'm listening.": "listening",
        "I can start on a job while we talk.": "job",
        "With your own computer paired, you can ask me anything on a call.": "paired",
        "This is the demo, so I only have a few lines to say.": "demo",
        "That needs your yes on the screen.": "screen",
        sample: "sample",
    ]
    static let voices = ["af_heart", "af_bella", "am_puck", "bm_george", "bf_emma", "am_michael"]
    /// Who speaks with which voice before anything is chosen.
    static let first = ["heron": "af_heart", "willow": "af_bella", "mango": "am_puck", "reed": "bm_george"]

    /// As a computer sends it: 16-bit little-endian samples, mono, 24,000 a second. Nil for words that were not recorded.
    static func sound(_ text: String, voice: String) -> Data? {
        guard let line = lines[text], let url = Bundle.module.url(forResource: "\(voice)-\(line)", withExtension: "m4a", subdirectory: "Voices"),
              let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate == 24_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let samples = buffer.floatChannelData?[0] else { return nil }
        var data = Data(capacity: Int(buffer.frameLength) * 2)
        for i in 0..<Int(buffer.frameLength) {
            let value = UInt16(bitPattern: Int16(max(-1, min(1, samples[i])) * 32_767))
            data.append(UInt8(value & 0xff))
            data.append(UInt8(value >> 8))
        }
        return data
    }
}
