import Foundation
import Virtualization

/// The macOS desktop guest. Apple's framework spells the machine `VZVirtualMachine`
/// plus `VZMacPlatformConfiguration`. This seam calls that pair `VZMacOSVirtualMachine`.
#if arch(arm64)

public final class LiveMacIdentifiers: MacOSMachineIdentifying {
    public init() {}
    public func freshIdentifier() -> Data { VZMacMachineIdentifier().dataRepresentation }
}

enum MacOSVMAssembler {
    static func makeConfiguration(plan: MacOSVMConfigurationPlan, hardwareModel: VZMacHardwareModel, machineIdentifier: VZMacMachineIdentifier, auxiliaryStorage: VZMacAuxiliaryStorage, shares: [VMShareGrant]) throws -> VZVirtualMachineConfiguration {
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = plan.cpuCount
        configuration.memorySize = plan.memoryBytes
        let platform = VZMacPlatformConfiguration()
        platform.hardwareModel = hardwareModel
        platform.machineIdentifier = machineIdentifier
        platform.auxiliaryStorage = auxiliaryStorage
        configuration.platform = platform
        configuration.bootLoader = VZMacOSBootLoader()
        let disk = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: plan.diskPath), readOnly: false)
        configuration.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk)]
        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [
            VZMacGraphicsDisplayConfiguration(widthInPixels: plan.displayWidth, heightInPixels: plan.displayHeight, pixelsPerInch: plan.pixelsPerInch),
        ]
        configuration.graphicsDevices = [graphics]
        configuration.keyboards = [VZMacKeyboardConfiguration(), VZUSBKeyboardConfiguration()]
        configuration.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration(), VZMacTrackpadConfiguration()]
        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        configuration.networkDevices = [network]
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        configuration.directorySharingDevices = try shareDevices(shares)
        try configuration.validate()
        return configuration
    }

    static func loadPlatform(hardwareData: Data, identifierData: Data, auxiliaryURL: URL) throws -> (VZMacHardwareModel, VZMacMachineIdentifier, VZMacAuxiliaryStorage) {
        guard let hardware = VZMacHardwareModel(dataRepresentation: hardwareData), hardware.isSupported else {
            throw VMError.unavailable("this Mac cannot boot that macOS hardware model")
        }
        guard let identifier = VZMacMachineIdentifier(dataRepresentation: identifierData) else {
            throw VMError.unavailable("the macOS machine identifier could not be read")
        }
        let auxiliary = VZMacAuxiliaryStorage(contentsOf: auxiliaryURL)
        return (hardware, identifier, auxiliary)
    }

    private static func shareDevices(_ shares: [VMShareGrant]) throws -> [VZDirectorySharingDeviceConfiguration] {
        guard !shares.isEmpty else { return [] }
        let device = VZVirtioFileSystemDeviceConfiguration(tag: VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag)
        if shares.count == 1, let grant = shares.first {
            let shared = VZSharedDirectory(url: URL(fileURLWithPath: grant.hostPath), readOnly: grant.readOnly)
            device.share = VZSingleDirectoryShare(directory: shared)
        } else {
            var directories: [String: VZSharedDirectory] = [:]
            for (index, grant) in shares.enumerated() {
                directories["share\(index)"] = VZSharedDirectory(url: URL(fileURLWithPath: grant.hostPath), readOnly: grant.readOnly)
            }
            device.share = VZMultipleDirectoryShare(directories: directories)
        }
        return [device]
    }
}

/// Downloads an IPSW, builds `VZMacOSConfigurationRequirements`, and runs `VZMacOSInstaller`.
public final class MacOSLiveInstaller: NSObject, MacOSGuestInstaller, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private var destination: URL?
    private var onFraction: ((Double) -> Void)?
    private var session: URLSession?

    public func install(ipsw: URL?, machineDirectory: URL, imageDirectory: URL, resources: VMResources, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> MacOSPreparedGuest {
        let local = try await restoreImage(ipsw: ipsw, imageDirectory: imageDirectory, progress: progress)
        let requirements = try requirements(of: local.image)
        let hardware = requirements.hardwareModel
        guard hardware.isSupported else {
            throw VMError.unavailable("this Mac cannot boot that macOS hardware model")
        }
        let plan = try MacOSVMPlanner.plan(
            resources: resources,
            directory: machineDirectory,
            shares: [],
            ephemeral: false,
            minimumCPU: requirements.minimumSupportedCPUCount,
            minimumMemoryBytes: requirements.minimumSupportedMemorySize
        )
        try FileManager.default.createDirectory(at: machineDirectory, withIntermediateDirectories: true)
        try createDisk(at: URL(fileURLWithPath: plan.diskPath), bytes: UInt64(resources.diskGib) * 1024 * 1024 * 1024)
        let auxiliaryURL = URL(fileURLWithPath: plan.auxiliaryPath)
        guard let auxiliary = try? VZMacAuxiliaryStorage(creatingStorageAt: auxiliaryURL, hardwareModel: hardware, options: []) else {
            throw VMError.unavailable("could not create macOS auxiliary storage")
        }
        let identifier = VZMacMachineIdentifier()
        try MacOSVMBundle.savePlatform(hardware: hardware.dataRepresentation, identifier: identifier.dataRepresentation, directory: machineDirectory)
        let configuration = try MacOSVMAssembler.makeConfiguration(plan: plan, hardwareModel: hardware, machineIdentifier: identifier, auxiliaryStorage: auxiliary, shares: [])
        let virtualMachine = VZVirtualMachine(configuration: configuration)
        let installer = VZMacOSInstaller(virtualMachine: virtualMachine, restoringFromImageAt: local.url)
        let observation = installer.progress.observe(\.fractionCompleted, options: [.initial, .new]) { installerProgress, _ in
            DispatchQueue.main.async {
                progress(MacOSInstallEvent(phase: "install", fraction: installerProgress.fractionCompleted))
            }
        }
        defer { observation.invalidate() }
        do {
            try await installer.install()
        } catch {
            throw VMError.unavailable(error.localizedDescription)
        }
        return MacOSPreparedGuest(
            hardwareModel: hardware.dataRepresentation,
            machineIdentifier: identifier.dataRepresentation,
            cpu: plan.cpuCount,
            memoryMib: plan.memoryMib,
            buildVersion: local.image.buildVersion
        )
    }

    private struct LoadedImage {
        var image: VZMacOSRestoreImage
        var url: URL
    }

    private func restoreImage(ipsw: URL?, imageDirectory: URL, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> LoadedImage {
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        if let ipsw {
            report(progress, phase: "download", fraction: 1)
            let image = try await loadImage(from: ipsw)
            return LoadedImage(image: image, url: ipsw)
        }
        report(progress, phase: "download", fraction: 0)
        let image = try await VZMacOSRestoreImage.latestSupported
        let fileName = image.url.lastPathComponent.isEmpty ? "RestoreImage.ipsw" : image.url.lastPathComponent
        let saved = imageDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: saved.path) {
            report(progress, phase: "download", fraction: 1)
            let local = try await loadImage(from: saved)
            return LoadedImage(image: local, url: saved)
        }
        let downloaded = try await download(image.url, to: saved, progress: progress)
        let local = try await loadImage(from: downloaded)
        return LoadedImage(image: local, url: downloaded)
    }

    private func loadImage(from url: URL) async throws -> VZMacOSRestoreImage {
        try await withCheckedThrowingContinuation { continuation in
            VZMacOSRestoreImage.load(from: url) { result in
                continuation.resume(with: result)
            }
        }
    }

    private func requirements(of image: VZMacOSRestoreImage) throws -> VZMacOSConfigurationRequirements {
        guard let requirements = image.mostFeaturefulSupportedConfiguration else {
            throw VMError.unavailable("this Mac has no supported macOS restore configuration")
        }
        return requirements
    }

    private func download(_ remote: URL, to destination: URL, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            self.continuation = continuation
            self.destination = destination
            self.onFraction = { fraction in
                DispatchQueue.main.async {
                    progress(MacOSInstallEvent(phase: "download", fraction: fraction))
                }
            }
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: remote).resume()
        }
    }

    private func report(_ progress: (MacOSInstallEvent) -> Void, phase: String, fraction: Double) {
        progress(MacOSInstallEvent(phase: phase, fraction: fraction))
    }

    private func createDisk(at url: URL, bytes: UInt64) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw VMError.unavailable("could not create the macOS disk image")
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: bytes)
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onFraction?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let destination else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume(returning: destination)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, continuation != nil {
            continuation?.resume(throwing: error)
            continuation = nil
        }
        session.finishTasksAndInvalidate()
        self.session = nil
    }
}

#endif
