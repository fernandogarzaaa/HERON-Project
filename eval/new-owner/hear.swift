// Plays a file, listens to the default microphone meanwhile, and prints what Apple's recogniser makes of it.
import AVFoundation
import Speech

setvbuf(stdout, nil, _IONBF, 0)
AVCaptureDevice.requestAccess(for: .audio) { if !$0 { print("no microphone permission") } }
SFSpeechRecognizer.requestAuthorization { status in
    guard status == .authorized else { print("no speech permission (\(status.rawValue))"); exit(1) }
    DispatchQueue.main.async { listen() }
}

let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest()
var loudest: Float = 0, best = ""

func listen() {
    guard let recogniser = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recogniser.isAvailable else { print("no recogniser"); exit(1) }
    request.requiresOnDeviceRecognition = recogniser.supportsOnDeviceRecognition
    engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
        if let samples = buffer.floatChannelData { for i in 0..<Int(buffer.frameLength) { loudest = max(loudest, abs(samples[0][i])) } }
        request.append(buffer)
    }
    do { try engine.start() } catch { print("the microphone does not start: \(error)"); exit(1) }
    let task = recogniser.recognitionTask(with: request) { result, error in
        if let result { best = result.bestTranscription.formattedString }
        if let error { print("recogniser: \(error.localizedDescription)") }
    }
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = [CommandLine.arguments[1]]
    try? player.run()
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { _ = task; print("loudest \(loudest), words: \(best)"); exit(0) }
}
RunLoop.main.run()
