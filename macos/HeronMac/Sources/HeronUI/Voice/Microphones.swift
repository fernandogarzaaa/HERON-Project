import AVFoundation
import CoreAudio
import Foundation
import HeronCore
import IOKit

/// What the microphone is opened for.
public enum MicrophoneUse: Sendable, Equatable {
    /// Hands-free listening: it stays open for hours beside the owner's work, so it must not change anything about it.
    case desk
    /// Talk and calls, which the owner starts and ends.
    case conversation
}

/// How to open the microphone without disturbing what other apps play.
///
/// Two things on a Mac do. Apple's voice processing (the echo canceller) lowers the sound of every other app for as long as
/// it runs, even at its lowest setting. And opening the microphone of a Bluetooth headset switches the headset from music
/// quality to call quality, for every app.
public enum MicrophoneChoice: Equatable, Sendable {
    /// The Mac's chosen microphone, with voice processing.
    case echoCancelled
    /// This microphone, read on its own, with no voice processing: nothing else on the Mac changes.
    case direct(AudioDeviceID)
    /// Only a microphone that would disturb is there.
    case unavailable
    /// The chosen microphone is the Mac's own, and the shut lid turned it off: it would deliver silence.
    case lidShut
}

/// The sound devices as they are now: only what the choice needs.
public struct SoundSetup: Equatable, Sendable {
    public struct Microphone: Equatable, Sendable {
        public var id: AudioDeviceID
        /// Opening it changes something the owner notices: a Bluetooth headset drops to call quality, an iPhone wakes up.
        public var disturbs: Bool
        /// It is the Mac's own, and the lid is shut.
        public var isShut: Bool

        public init(id: AudioDeviceID, disturbs: Bool, isShut: Bool = false) {
            self.id = id
            self.disturbs = disturbs
            self.isShut = isShut
        }
    }

    /// The microphone chosen in System Settings.
    public var chosen: Microphone?
    /// The Mac's own microphone. Nil when it has none, or its lid is shut, which turns that microphone off.
    public var builtIn: AudioDeviceID?
    /// Another app is playing sound.
    public var othersPlay: Bool

    public init(chosen: Microphone?, builtIn: AudioDeviceID?, othersPlay: Bool) {
        self.chosen = chosen
        self.builtIn = builtIn
        self.othersPlay = othersPlay
    }

    /// The chosen microphone is one that opening would disturb, such as a Bluetooth headset's.
    public var chosenDisturbs: Bool { chosen?.disturbs == true }

    public func choice(for use: MicrophoneUse) -> MicrophoneChoice {
        if chosen?.isShut == true { return .lidShut }
        switch use {
        case .desk:
            if let chosen, !chosen.disturbs { return .direct(chosen.id) }
            return builtIn.map(MicrophoneChoice.direct) ?? .unavailable
        case .conversation:
            if let chosen, chosen.disturbs, othersPlay, let builtIn { return .direct(builtIn) }
            return .echoCancelled
        }
    }
}

/// Core Audio's answers. Reading them opens nothing and asks nothing.
enum SoundDevices {
    static func setup() -> SoundSetup {
        let chosen: AudioDeviceID? = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        let shut = lidIsShut
        return SoundSetup(chosen: chosen.flatMap { $0 == kAudioObjectUnknown ? nil : .init(id: $0, disturbs: disturbs($0), isShut: shut && isBuiltInMicrophone($0)) },
                          builtIn: shut ? nil : builtInMicrophone(),
                          othersPlay: OtherSound.isPlaying(CoreAudioProcessList().processes() ?? [], ownPID: ProcessInfo.processInfo.processIdentifier))
    }

    static func sampleRate(_ device: AudioDeviceID) -> Double? { value(device, kAudioDevicePropertyNominalSampleRate) }

    /// What the device's first input stream delivers.
    static func inputFormat(_ device: AudioDeviceID) -> AudioStreamBasicDescription? {
        var property = address(kAudioDevicePropertyStreamFormat, scope: kAudioObjectPropertyScopeInput)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &format) == noErr else { return nil }
        return format
    }

    private static func disturbs(_ device: AudioDeviceID) -> Bool {
        let transport: UInt32? = value(device, kAudioDevicePropertyTransportType)
        return [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless].contains(transport)
    }

    private static func builtInMicrophone() -> AudioDeviceID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr, size > 0 else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }
    }

    /// The one in the Mac itself, not a headset in its audio jack, which is built in to Core Audio as well.
    private static func isBuiltInMicrophone(_ device: AudioDeviceID) -> Bool {
        var property = address(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeInput)
        var source: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard transport(device) == kAudioDeviceTransportTypeBuiltIn,
              AudioObjectGetPropertyData(device, &property, 0, nil, &size, &source) == noErr else { return false }
        return source == internalMicrophone
    }

    /// `'imic'`, Core Audio's data source for the microphone in the Mac. A headset in the jack is `'emic'`.
    private static let internalMicrophone: UInt32 = 0x696D_6963

    private static func transport(_ device: AudioDeviceID) -> UInt32? { value(device, kAudioDevicePropertyTransportType) }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var property = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr && size > 0
    }

    /// A shut lid cuts a MacBook's own microphone off, though macOS still lists it.
    private static var lidIsShut: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return state as? Bool ?? false
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T: Numeric>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var property = address(selector)
        var value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }
}

/// Whether any other app plays sound.
public enum OtherSound {
    public static func isPlaying(_ processes: [AudioProcess], ownPID: Int32) -> Bool {
        processes.contains { $0.pid != ownPID && $0.runningOutput }
    }
}

/// One microphone read straight from Core Audio. Unlike `AVAudioEngine` with voice processing it leaves other apps' sound
/// alone, and it can read a microphone that is not the Mac's chosen one.
final class DirectMicrophone: @unchecked Sendable {
    /// Buffers go out in pieces of about this long.
    private static let pieceSeconds = 0.08

    let device: AudioDeviceID
    private let sampleRate: Double
    private let format: AVAudioFormat
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let queue = DispatchQueue(label: "app.heron.microphone", qos: .userInitiated)
    private var procedure: AudioDeviceIOProcID?
    /// Touched only on `queue`.
    private var piece: AVAudioPCMBuffer?

    /// Opens the microphone. `onBuffer` gets mono sound, on a queue of its own.
    init(device: AudioDeviceID, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try SystemSideEffects.refuse("the microphone")
        guard let stream = SoundDevices.inputFormat(device), stream.mSampleRate > 0, stream.mFormatID == kAudioFormatLinearPCM,
              stream.mFormatFlags & kAudioFormatFlagIsFloat != 0, stream.mBitsPerChannel == 32,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: stream.mSampleRate, channels: 1, interleaved: false)
        else { throw DeskCaptureError("Heron can't read this microphone's sound.") }
        self.device = device
        self.sampleRate = stream.mSampleRate
        self.format = format
        self.onBuffer = onBuffer
        var status = AudioDeviceCreateIOProcIDWithBlock(&procedure, device, queue) { [weak self] _, input, _, _, _ in
            self?.take(input)
        }
        if status == noErr { status = AudioDeviceStart(device, procedure) }
        guard status == noErr else {
            close()
            throw DeskCaptureError("The microphone would not start (\(status)).")
        }
    }

    deinit { close() }

    func close() {
        guard let procedure else { return }
        AudioDeviceStop(device, procedure)
        AudioDeviceDestroyIOProcID(device, procedure)
        self.procedure = nil
    }

    /// Its sound still comes the way it did when it was opened.
    var isUnchanged: Bool { SoundDevices.sampleRate(device) == sampleRate }

    /// On `queue`. All channels are mixed into one.
    private func take(_ input: UnsafePointer<AudioBufferList>) {
        let first = input.pointee.mBuffers
        let channels = Int(first.mNumberChannels)
        guard channels > 0, let data = first.mData else { return }
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let samples = data.assumingMemoryBound(to: Float.self)
        var done = 0
        while done < frames {
            guard let piece = roomyPiece(), let out = piece.floatChannelData?[0] else { return }
            let from = Int(piece.frameLength)
            let count = min(frames - done, Int(piece.frameCapacity) - from)
            for i in 0..<count {
                var sum: Float = 0
                for channel in 0..<channels { sum += samples[(done + i) * channels + channel] }
                out[from + i] = sum / Float(channels)
            }
            piece.frameLength = AVAudioFrameCount(from + count)
            done += count
            if piece.frameLength == piece.frameCapacity {
                self.piece = nil
                onBuffer(piece)
            }
        }
    }

    private func roomyPiece() -> AVAudioPCMBuffer? {
        if let piece { return piece }
        piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate * Self.pieceSeconds))
        return piece
    }
}
