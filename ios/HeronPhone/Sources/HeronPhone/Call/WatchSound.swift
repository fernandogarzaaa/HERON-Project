import AVFoundation

/// An agent's voice, made small enough to go to the Watch.
enum WatchSound {
    static let rate = 24_000
    /// In seconds. At this length a part stays well below what one message takes.
    static let longest = 10

    /// AAC files that follow each other. A long sentence is cut where it is quietest.
    static func pack(_ samples: [Float]) async -> [Data] {
        await Task.detached(priority: .userInitiated) { parts(samples).compactMap { try? file($0) } }.value
    }

    static func parts(_ samples: [Float]) -> [ArraySlice<Float>] {
        var parts: [ArraySlice<Float>] = [], rest = samples[...]
        while rest.count > longest * rate {
            let step = rate / 20, last = rest.startIndex + longest * rate
            let cut = stride(from: last - 3 * rate, through: last - step, by: step).min { loudness(rest[$0..<$0 + step]) < loudness(rest[$1..<$1 + step]) } ?? last
            parts.append(rest[..<cut])
            rest = rest[cut...]
        }
        return rest.isEmpty ? parts : parts + [rest]
    }

    private static func loudness(_ samples: ArraySlice<Float>) -> Float { samples.reduce(0) { $0 + $1 * $1 } }

    private static func file(_ samples: ArraySlice<Float>) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try write(samples, to: url)
        return try Data(contentsOf: url)
    }

    /// In a function of its own: the file is complete once it is let go.
    private static func write(_ samples: ArraySlice<Float>, to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData?[0] else { return }
        for (i, sample) in samples.enumerated() { channel[i] = sample }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try file.write(from: buffer)
    }
}
