import AVFoundation
import CoreMediaIO
import Foundation
import HeronCore

/// What the owner's other apps are doing with this Mac's speakers and camera, so Heron can keep out of their way.
public protocol MacInUse: Sendable {
    /// Whether another app is playing sound. Nil when macOS can't say.
    func soundIsPlaying() -> Bool?
    /// Another app uses the camera Heron would watch with. `heronHasIt`: Heron has it open now, so its own use is not
    /// mistaken for theirs.
    func cameraIsTaken(heronHasIt: Bool) -> Bool
}

/// Nothing else uses the Mac.
public struct IdleMac: MacInUse {
    public init() {}
    public func soundIsPlaying() -> Bool? { false }
    public func cameraIsTaken(heronHasIt: Bool) -> Bool { false }
}

/// The real Mac. Looking opens neither device.
public struct SystemMacInUse: MacInUse {
    private let list: any AudioProcessListing

    public init(list: any AudioProcessListing = CoreAudioProcessList()) { self.list = list }

    public func soundIsPlaying() -> Bool? {
        list.processes().map { OtherSound.isPlaying($0, ownPID: ProcessInfo.processInfo.processIdentifier) }
    }

    public func cameraIsTaken(heronHasIt: Bool) -> Bool {
        guard let camera = AVCaptureDevice.default(for: .video) else { return false }
        if camera.isInUseByAnotherApplication { return true }
        // macOS says whether a camera runs, not for whom, so this counts only while Heron has it closed.
        return !heronHasIt && isRunning(uniqueID: camera.uniqueID)
    }

    private func isRunning(uniqueID: String) -> Bool {
        cameras().contains { camera in
            guard uid(camera) == uniqueID else { return false }
            var property = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
            var running: UInt32 = 0
            var used: UInt32 = 0
            let size = UInt32(MemoryLayout<UInt32>.size)
            return CMIOObjectGetPropertyData(camera, &property, 0, nil, size, &used, &running) == noErr && running != 0
        }
    }

    private func cameras() -> [CMIOObjectID] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var property = address(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &property, 0, nil, size, &used, &devices) == noErr else { return [] }
        return devices
    }

    private func uid(_ camera: CMIOObjectID) -> String? {
        var property = address(kCMIODevicePropertyDeviceUID)
        var name: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(camera, &property, 0, nil, size, &used, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
}
