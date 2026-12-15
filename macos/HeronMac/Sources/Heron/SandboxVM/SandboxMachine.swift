import AppKit
import HeronCore
import Virtualization

#if arch(arm64)

/// One sandbox Mac (heron-copilot-display.md §5.2): a clean macOS guest on Virtualization.framework.
/// Needs the `com.apple.security.virtualization` entitlement, which lives in `packaging/macos`
/// (a follow-up); without it `start` and `install` fail with the framework's own error.
@MainActor
final class SandboxMachine: NSObject, ObservableObject, VZVirtualMachineDelegate, VZVirtioSocketListenerDelegate {
    @Published private(set) var state: VMState
    @Published private(set) var installProgress: Double = 0
    @Published private(set) var lastError: String?
    @Published private(set) var guestConnected = false

    private(set) var spec: VMSpec
    let paths: VMPaths
    private let library: VMLibrary
    private(set) var vm: VZVirtualMachine?
    private var installer: VZMacOSInstaller?
    private var progressObservation: NSKeyValueObservation?
    private let listener = VZVirtioSocketListener()
    private var guest: GuestLink?
    /// The guest helper's desktop, while it is connected.
    private(set) var guestDesktop: RemoteDesktop?

    init(spec: VMSpec, library: VMLibrary) {
        self.spec = spec
        self.library = library
        paths = library.paths(spec.name)
        let installed = FileManager.default.fileExists(atPath: library.paths(spec.name).hardwareModel.path)
        state = installed ? .stopped : .notInstalled
        super.init()
    }

    private func move(_ next: VMState) {
        guard state.canMove(to: next) else { return }
        state = next
    }

    // MARK: Configuration

    func configuration() throws -> VZVirtualMachineConfiguration {
        let platform = VZMacPlatformConfiguration()
        guard let hardware = VZMacHardwareModel(dataRepresentation: try Data(contentsOf: paths.hardwareModel)), hardware.isSupported else {
            throw VMError.notFound
        }
        guard let machine = VZMacMachineIdentifier(dataRepresentation: try Data(contentsOf: paths.machineIdentifier)) else { throw VMError.notFound }
        platform.hardwareModel = hardware
        platform.machineIdentifier = machine
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(contentsOf: paths.auxiliary)
        return try Self.configuration(spec: spec, platform: platform, disk: paths.disk)
    }

    /// Everything that opens the guest to the owner's Mac follows the spec, whose defaults are closed:
    /// no network device, no shared folder, no clipboard port.
    static func configuration(spec: VMSpec, platform: VZMacPlatformConfiguration, disk: URL) throws -> VZVirtualMachineConfiguration {
        let config = VZVirtualMachineConfiguration()
        config.platform = platform
        config.bootLoader = VZMacOSBootLoader()
        config.cpuCount = min(max(spec.cpus, VZVirtualMachineConfiguration.minimumAllowedCPUCount), VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        let memory = UInt64(spec.memoryGB) * 1_073_741_824
        config.memorySize = min(max(memory, VZVirtualMachineConfiguration.minimumAllowedMemorySize), VZVirtualMachineConfiguration.maximumAllowedMemorySize)
        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1920, heightInPixels: 1200, pixelsPerInch: 80)]
        config.graphicsDevices = [graphics]
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(url: disk, readOnly: false))]
        config.keyboards = [VZUSBKeyboardConfiguration()]
        config.pointingDevices = [VZMacTrackpadConfiguration()]
        if spec.network {
            let net = VZVirtioNetworkDeviceConfiguration()
            net.attachment = VZNATNetworkDeviceAttachment() // NAT only; no bridged mode
            config.networkDevices = [net]
        }
        if let folder = spec.sharedFolder {
            if let refusal = SharePolicy.check(URL(fileURLWithPath: folder)) { throw refusal }
            let device = VZVirtioFileSystemDeviceConfiguration(tag: "heron")
            device.share = VZSingleDirectoryShare(directory: VZSharedDirectory(url: URL(fileURLWithPath: folder), readOnly: spec.sharedReadOnly))
            config.directorySharingDevices = [device]
        }
        if spec.clipboard {
            let console = VZVirtioConsoleDeviceConfiguration()
            let port = VZVirtioConsolePortConfiguration()
            port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
            let agent = VZSpiceAgentPortAttachment()
            agent.sharesClipboard = true
            port.attachment = agent
            console.ports[0] = port
            config.consoleDevices = [console]
        }
        // The guest helper's channel (§5.3).
        config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        try config.validate()
        return config
    }

    // MARK: Install

    /// Installs macOS from a local IPSW, or downloads the latest one this Mac supports.
    func install(ipsw: URL?) async {
        guard state == .notInstalled else { return }
        move(.installing)
        do {
            let local = try await localRestoreImage(ipsw)
            let image = try await Self.loadImage(local)
            guard let requirements = image.mostFeaturefulSupportedConfiguration, requirements.hardwareModel.isSupported else {
                throw VMError.notFound
            }
            try requirements.hardwareModel.dataRepresentation.write(to: paths.hardwareModel)
            try VZMacMachineIdentifier().dataRepresentation.write(to: paths.machineIdentifier)
            _ = try VZMacAuxiliaryStorage(creatingStorageAt: paths.auxiliary, hardwareModel: requirements.hardwareModel, options: [.allowOverwrite])
            var settings = spec
            settings.cpus = max(settings.cpus, requirements.minimumSupportedCPUCount)
            settings.memoryGB = max(settings.memoryGB, Int(requirements.minimumSupportedMemorySize / 1_073_741_824))
            spec = settings
            try library.save(settings)
            let vm = VZVirtualMachine(configuration: try configuration())
            let installer = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: local)
            self.installer = installer
            progressObservation = installer.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                // KVO calls this off the main actor: take the value here, then hop over with a
                // strong reference (the machine is main-actor, so Sendable), never the weak var.
                let value = progress.fractionCompleted
                guard let self else { return }
                Task { @MainActor in self.installProgress = value }
            }
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                installer.install { result in done.resume(with: result) }
            }
            self.installer = nil
            move(.stopped)
        } catch {
            lastError = error.localizedDescription
            for url in [paths.hardwareModel, paths.machineIdentifier, paths.auxiliary] { try? FileManager.default.removeItem(at: url) }
            move(.notInstalled)
        }
    }

    private func localRestoreImage(_ ipsw: URL?) async throws -> URL {
        if let ipsw { return ipsw }
        let latest: VZMacOSRestoreImage = try await withCheckedThrowingContinuation { done in
            VZMacOSRestoreImage.fetchLatestSupported { done.resume(with: $0) }
        }
        let target = paths.folder.appendingPathComponent("restore.ipsw")
        if FileManager.default.fileExists(atPath: target.path) { return target }
        let (downloaded, _) = try await URLSession.shared.download(from: latest.url)
        try FileManager.default.moveItem(at: downloaded, to: target)
        return target
    }

    private static func loadImage(_ url: URL) async throws -> VZMacOSRestoreImage {
        try await withCheckedThrowingContinuation { done in
            VZMacOSRestoreImage.load(from: url) { done.resume(with: $0) }
        }
    }

    // MARK: Run

    func start() async {
        guard state == .stopped else { return }
        do {
            let vm = VZVirtualMachine(configuration: try configuration())
            vm.delegate = self
            self.vm = vm
            move(.starting)
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                vm.start { done.resume(with: $0) }
            }
            listener.delegate = self
            (vm.socketDevices.first as? VZVirtioSocketDevice)?.setSocketListener(listener, forPort: SandboxVM.guestHelperPort)
            move(.running)
        } catch {
            lastError = error.localizedDescription
            vm = nil
            state = .stopped
        }
    }

    /// Asks the guest to shut down, then stops it after 20 s.
    func stop() async {
        guard state == .running, let vm else { return }
        move(.stopping)
        if vm.canRequestStop { try? vm.requestStop() }
        for _ in 0..<40 where vm.state != .stopped {
            try? await Task.sleep(for: .milliseconds(500))
        }
        if vm.state != .stopped {
            try? await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                vm.stop { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
        }
        didStop()
    }

    private func didStop() {
        GuestDesktops.shared.set(spec.name, nil)
        guest = nil
        guestDesktop = nil
        guestConnected = false
        vm = nil
        state = .stopped
    }

    func update(_ spec: VMSpec) {
        do {
            try library.update(spec, state: state)
            self.spec = spec
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Delegates

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        Task { @MainActor in self.didStop() }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        Task { @MainActor in
            self.lastError = error.localizedDescription
            self.didStop()
        }
    }

    /// The guest helper connects on its port; one connection at a time.
    nonisolated func listener(_ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
                              from socketDevice: VZVirtioSocketDevice) -> Bool {
        let link = GuestLink(connection: connection)
        Task { @MainActor in
            self.guest = link
            let desktop = RemoteDesktop(exchange: { link.exchange($0) })
            self.guestDesktop = desktop
            self.guestConnected = true
            GuestDesktops.shared.set(self.spec.name, desktop)
        }
        return true
    }
}

/// One line out, one line back, over the guest helper's vsock connection.
final class GuestLink: @unchecked Sendable {
    private let connection: VZVirtioSocketConnection
    private let handle: FileHandle
    private let lock = NSLock()

    init(connection: VZVirtioSocketConnection) {
        self.connection = connection
        handle = FileHandle(fileDescriptor: connection.fileDescriptor, closeOnDealloc: false)
    }

    func exchange(_ line: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        do {
            try handle.write(contentsOf: line + Data([0x0A]))
            var reply = Data()
            while true {
                guard let byte = try handle.read(upToCount: 1), let b = byte.first else { return nil }
                if b == 0x0A { return reply }
                reply.append(b)
                if reply.count > 8_000_000 { return nil }
            }
        } catch {
            return nil
        }
    }

    deinit { connection.close() }
}

#endif
