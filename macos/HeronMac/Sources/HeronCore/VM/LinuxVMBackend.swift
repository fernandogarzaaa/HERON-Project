import Darwin
import Foundation
import Virtualization

@MainActor
public final class LinuxVMBackend: HeronVMBackend {
    public let kind: VMBackendKind = .linux
    private var home: URL
    private var workspace: URL
    private var slots: [String: Slot] = [:]
    private let userHome: URL

    public init(userHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.userHome = userHome
        home = userHome.appendingPathComponent(".heron", isDirectory: true)
        workspace = userHome.appendingPathComponent("Heron", isDirectory: true)
        reload()
    }

    public func setLocations(home: URL, workspace: URL) {
        self.home = home
        self.workspace = workspace
        reload()
    }

    public func machine(for id: String) -> VZVirtualMachine? { slots[id]?.machine }

    public func list() async throws -> [VMInstance] {
        reload()
        return slots.values.map(\.instance).sorted { $0.id < $1.id }
    }

    public func create(_ spec: VMCreateSpec) async throws -> VMInstance {
        try VMPathPolicy.requireVMIdentifier(spec.id)
        // Before anything is written: a second Create must not replace the settings or a machine that runs.
        let dir = try VMPathPolicy.machineDirectory(home: home, id: spec.id)
        guard slots[spec.id]?.machine == nil, !FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path) else {
            throw VMError.rejected("that Linux VM already exists")
        }
        let resources = try spec.resources.validated()
        try validateShares(spec.shares)
        let image = spec.image ?? VMPathPolicy.defaultImage(home: home)
        guard FileManager.default.fileExists(atPath: image.path) else {
            throw VMError.unavailable("Put an Ubuntu or Debian arm64 raw cloud image at \(image.path). Download it with: curl -L -o \(image.path) https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let disk = dir.appendingPathComponent("disk.img")
        if !FileManager.default.fileExists(atPath: disk.path) {
            _ = try EphemeralClone.copyOnWrite(from: image, to: disk)
            try grow(disk, gib: resources.diskGib)
        }
        try writeSeed(in: dir, instanceId: "heron-\(spec.id)")
        let instance = VMInstance(id: spec.id, kind: .linux, power: .stopped, resources: resources, shares: spec.shares, image: image.path, message: "created")
        try save(instance, in: dir)
        slots[spec.id] = Slot(instance: instance)
        return instance
    }

    public func boot(id: String) async throws -> VMInstance {
        try await bootExisting(id)
    }

    public func pause(id: String) async throws -> VMInstance { try await power(id, to: .paused) }
    public func resume(id: String) async throws -> VMInstance { try await power(id, to: .running) }
    public func stop(id: String) async throws -> VMInstance { try await power(id, to: .stopped) }

    public func reset(id: String) async throws -> VMInstance {
        if slots[id]?.machine != nil { _ = try await power(id, to: .stopped) }
        return try update(id) { instance in
            instance.power = .stopped
            instance.message = "reset"
        }
    }

    public func configure(id: String, resources: VMResources) async throws -> VMInstance {
        let resources = try resources.validated()
        return try update(id) { instance in
            guard instance.power == .stopped else { throw VMError.rejected("stop the VM before changing its size") }
            try instance.requireSameDisk(resources)
            instance.resources = resources
        }
    }

    public func setShares(id: String, grants: [VMShareGrant]) async throws -> VMInstance {
        guard grants.count <= 8 else { throw VMError.rejected("at most 8 shared folders") }
        try validateShares(grants)
        return try update(id) { instance in
            guard instance.power == .stopped else { throw VMError.rejected("stop the VM before changing shared folders") }
            instance.shares = grants
        }
    }

    public func exec(id: String, command: String, timeout: Int, taskId: String) async throws -> VMExecResult {
        let slot = try requireRunning(id: id, taskId: taskId)
        guard let session = slot.session else {
            throw VMError.unavailable("the guest agent is not connected, so Heron will not run this on the host")
        }
        let request = UUID().uuidString
        let transcript = try await session.roundTrip(VMFrames.execLine(id: request, command: command, timeout: timeout), id: request, timeout: TimeInterval(max(timeout, 1) + 5))
        let collected = try VMFrames.collect(transcript: transcript)
        return VMExecResult(stdout: collected.stdout, stderr: collected.stderr, exitCode: collected.code)
    }

    public func gui(id: String, action: GuiAction, taskId: String) async throws -> VMGuiResult {
        try action.validate()
        let slot = try requireRunning(id: id, taskId: taskId)
        guard let session = slot.session else {
            throw VMError.unavailable("the guest agent is not connected, so Heron will not run this on the host")
        }
        let request = UUID().uuidString
        let transcript = try await session.roundTrip(VMFrames.guiLine(id: request, action: action), id: request, timeout: 30)
        return try VMFrames.collectGui(transcript: transcript, action: action.action)
    }

    public func promoteGolden(id: String) async throws -> VMInstance {
        let instance = try require(id).instance
        guard instance.power == .stopped else { throw VMError.rejected("stop the VM before saving the golden image") }
        guard slots.values.allSatisfy({ !$0.instance.ephemeral }) else { throw VMError.rejected("tear down ephemeral VMs before replacing the golden image") }
        let disk = try VMPathPolicy.machineDirectory(home: home, id: id).appendingPathComponent("disk.img")
        guard FileManager.default.fileExists(atPath: disk.path) else { throw VMError.rejected("the VM has no disk to save") }
        let golden = VMPathPolicy.goldenDisk(home: home)
        try EphemeralClone.replacing(golden) { _ = try EphemeralClone.copyOnWrite(from: disk, to: $0) }
        return instance
    }

    public func spawnEphemeral(taskId: String, resources: VMResources) async throws -> VMInstance {
        let resources = try resources.validated()
        let dir = try VMPathPolicy.ephemeralDirectory(home: home, taskId: taskId)
        if FileManager.default.fileExists(atPath: dir.path) { throw VMError.rejected("that ephemeral VM already exists") }
        let golden = VMPathPolicy.goldenDisk(home: home)
        guard FileManager.default.fileExists(atPath: golden.path) else { throw VMError.rejected("there is no golden Linux disk yet") }
        let disk = dir.appendingPathComponent("disk.img")
        _ = try EphemeralClone.copyOnWrite(from: golden, to: disk)
        var instance = VMInstance(id: "eph-\(taskId)", kind: .linux, power: .stopped, resources: resources, image: golden.path, message: "ephemeral clone", ephemeral: true, taskId: taskId)
        instance.readDiskSize(disk)
        try save(instance, in: dir)
        slots[instance.id] = Slot(instance: instance)
        do {
            return try await bootExisting(instance.id)
        } catch {
            try? await teardownEphemeral(taskId: taskId)
            throw error
        }
    }

    public func teardownEphemeral(taskId: String) async throws {
        let dir = try VMPathPolicy.ephemeralDirectory(home: home, taskId: taskId)
        let resolved = dir.resolvingSymlinksInPath().standardizedFileURL.path
        let plain = dir.standardizedFileURL.path
        guard resolved == plain else { throw VMError.rejected("refusing to delete a symlinked ephemeral path") }
        try VMPathPolicy.requireOwnClone(dir, kind: kind, taskId: taskId)
        let id = "eph-\(taskId)"
        // A machine that did not stop still uses its files.
        if let machine = slots[id]?.machine, machine.state != .stopped, machine.state != .error { _ = try await power(id, to: .stopped) }
        slots[id] = nil
        if FileManager.default.fileExists(atPath: plain) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    private func bootExisting(_ id: String) async throws -> VMInstance {
        let slot = try require(id)
        if slot.instance.power == .running, slot.machine != nil { return slot.instance }
        guard slot.instance.power == .stopped else { throw VMError.rejected("cannot boot while \(slot.instance.power.rawValue)") }
        try validateShares(slot.instance.shares)
        let dir = try folder(slot.instance)
        let disk = dir.appendingPathComponent("disk.img")
        guard FileManager.default.fileExists(atPath: disk.path) else { throw VMError.unavailable("the VM disk is missing") }
        let iso = dir.appendingPathComponent("seed.iso")
        let configuration = try makeConfiguration(disk: disk, iso: FileManager.default.fileExists(atPath: iso.path) ? iso : nil, shares: slot.instance.shares, resources: slot.instance.resources, nvram: dir.appendingPathComponent("nvram.bin"))
        try configuration.validate()
        let machine = VZVirtualMachine(configuration: configuration)
        let session = VsockSession()
        if let device = machine.socketDevices.first as? VZVirtioSocketDevice {
            device.setSocketListener(session.listener, forPort: VMFrames.port)
        }
        let watcher = VMStopWatch { [weak self] in
            Task { @MainActor in self?.markStopped(id) }
        }
        machine.delegate = watcher
        slot.machine = machine
        slot.session = session
        slot.watcher = watcher
        slot.instance.power = .starting
        slot.startStopped = false
        slot.startCount += 1
        let start = slot.startCount
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                machine.start { result in
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let error): continuation.resume(throwing: VMError.unavailable(error.localizedDescription))
                    }
                }
            }
        } catch {
            if slot.startCount != start {
                return slot.instance
            }
            forget(slot)
            slot.instance.power = .stopped
            if slot.startStopped {
                slot.startStopped = false
                slot.instance.message = "stopped"
                return slot.instance
            }
            throw error
        }
        if slot.startCount != start {
            return slot.instance
        }
        if slot.startStopped {
            slot.startStopped = false
            slot.instance.power = .stopped
            slot.instance.message = "stopped"
            return slot.instance
        }
        slot.instance.power = .running
        slot.instance.message = "running"
        try save(slot.instance, in: dir)
        return slot.instance
    }

    private func power(_ id: String, to target: VMPower) async throws -> VMInstance {
        let slot = try require(id)
        if target == .stopped, slot.instance.power == .starting {
            // A start that hangs never answers, so let it go instead of waiting for it.
            slot.startStopped = true
            if let machine = slot.machine, machine.canStop {
                machine.stop { _ in }
            }
            forget(slot)
            slot.instance.power = .stopped
            slot.instance.message = "stopped"
            keep(slot.instance)
            return slot.instance
        }
        guard let machine = slot.machine else {
            guard target == .stopped else { throw VMError.unavailable("the Linux VM is not running, so Heron will not run this on the host") }
            return slot.instance
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let finish: (Result<Void, Error>) -> Void = { result in
                switch result {
                case .success: continuation.resume()
                case .failure(let error): continuation.resume(throwing: VMError.unavailable(error.localizedDescription))
                }
            }
            switch target {
            case .paused: machine.pause(completionHandler: finish)
            case .running: machine.resume(completionHandler: finish)
            case .stopped:
                // `stop` reports an optional error. pause and resume report a Result.
                machine.stop { error in
                    if let error {
                        continuation.resume(throwing: VMError.unavailable(error.localizedDescription))
                    } else {
                        continuation.resume()
                    }
                }
            default: continuation.resume(throwing: VMError.rejected("cannot move the VM to \(target.rawValue)"))
            }
        }
        slot.instance.power = target
        slot.instance.message = target.rawValue
        if target == .stopped { forget(slot) }
        keep(slot.instance)
        return slot.instance
    }

    private func makeConfiguration(disk: URL, iso: URL?, shares: [VMShareGrant], resources: VMResources, nvram: URL) throws -> VZVirtualMachineConfiguration {
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = resources.cpu
        configuration.memorySize = UInt64(resources.memoryMib) * 1024 * 1024
        configuration.platform = VZGenericPlatformConfiguration()
        let boot = VZEFIBootLoader()
        if FileManager.default.fileExists(atPath: nvram.path) {
            boot.variableStore = VZEFIVariableStore(url: nvram)
        } else {
            boot.variableStore = try VZEFIVariableStore(creatingVariableStoreAt: nvram)
        }
        configuration.bootLoader = boot
        var storage: [VZStorageDeviceConfiguration] = [VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(url: disk, readOnly: false))]
        if let iso {
            storage.append(VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(url: iso, readOnly: true)))
        }
        configuration.storageDevices = storage
        // Fail closed. `LinuxVMNetworkPlan.closed` attaches no NIC, so the guest has no NAT
        // path around the host egress allowlist. Restricted mode is the only opt-in, and the
        // guest firewall still drops private, link-local, and loopback destinations.
        let plan = LinuxVMNetworkPlan.resolve(optIn: nil)
        if plan.attachesNat {
            let network = VZVirtioNetworkDeviceConfiguration()
            network.attachment = VZNATNetworkDeviceAttachment()
            configuration.networkDevices = [network]
        } else {
            configuration.networkDevices = []
        }
        let graphics = VZVirtioGraphicsDeviceConfiguration()
        graphics.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: 1280, heightInPixels: 800)]
        configuration.graphicsDevices = [graphics]
        configuration.keyboards = [VZUSBKeyboardConfiguration()]
        configuration.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        configuration.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        var directories: [VZDirectorySharingDeviceConfiguration] = []
        for (index, grant) in shares.enumerated() {
            let shared = VZSharedDirectory(url: URL(fileURLWithPath: grant.hostPath), readOnly: grant.readOnly)
            let device = VZVirtioFileSystemDeviceConfiguration(tag: "heron-share-\(index)")
            device.share = VZSingleDirectoryShare(directory: shared)
            directories.append(device)
        }
        configuration.directorySharingDevices = directories
        return configuration
    }

    private func validateShares(_ grants: [VMShareGrant]) throws {
        for grant in grants {
            try VMPathPolicy.checkShare(path: URL(fileURLWithPath: grant.hostPath), workspace: workspace, heronHome: home, userHome: userHome)
        }
    }

    private func writeSeed(in dir: URL, instanceId: String) throws {
        let seed = dir.appendingPathComponent("cidata", isDirectory: true)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        let rendered = CloudInit.render(script: GuestAgent.source, instanceId: instanceId)
        try rendered.userData.write(to: seed.appendingPathComponent("user-data"), atomically: true, encoding: .utf8)
        try rendered.metaData.write(to: seed.appendingPathComponent("meta-data"), atomically: true, encoding: .utf8)
        let iso = dir.appendingPathComponent("seed.iso")
        if FileManager.default.fileExists(atPath: iso.path) { try FileManager.default.removeItem(at: iso) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["makehybrid", "-o", iso.path, seed.path, "-iso", "-joliet", "-default-volume-name", "cidata"]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw VMError.unavailable("cloud-init seed could not be built") }
    }

    private func grow(_ url: URL, gib: Int) throws {
        let fd = open(url.path, O_RDWR)
        guard fd >= 0 else { throw VMError.unavailable("could not open the VM disk") }
        defer { close(fd) }
        let bytes = Int64(gib) * Int64(1024) * Int64(1024) * Int64(1024)
        guard ftruncate(fd, off_t(bytes)) == 0 else { throw VMError.unavailable("could not size the VM disk") }
    }

    private func reload() {
        for root in [home.appendingPathComponent("vms/linux"), home.appendingPathComponent("vms/ephemeral")] {
            guard let names = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for dir in names where dir.lastPathComponent != "images" && dir.lastPathComponent != "golden" {
                let config = dir.appendingPathComponent("config.json")
                guard let data = try? Data(contentsOf: config),
                      let instance = try? JSONDecoder.heron.decode(VMInstance.self, from: data),
                      instance.kind == .linux else { continue }
                guard slots[instance.id] == nil else { continue }
                // No machine outlives the app, whatever the file says.
                var found = instance
                if found.power != .stopped {
                    found.power = .stopped
                    found.message = "stopped"
                }
                found.readDiskSize(dir.appendingPathComponent("disk.img"))
                slots[found.id] = Slot(instance: found)
            }
        }
    }

    private func save(_ instance: VMInstance, in dir: URL) throws {
        let data = try JSONEncoder.heron.encode(instance)
        try data.write(to: dir.appendingPathComponent("config.json"))
    }

    private func require(_ id: String) throws -> Slot {
        guard let slot = slots[id] else { throw VMError.unavailable("no such VM, so Heron will not run this on the host") }
        return slot
    }

    private func requireRunning(id: String, taskId: String) throws -> Slot {
        let key = taskId.isEmpty ? id : "eph-\(taskId)"
        let slot = try require(key)
        guard slot.instance.power == .running else {
            throw VMError.unavailable("the Linux VM is not running, so Heron will not run this on the host")
        }
        return slot
    }

    private func update(_ id: String, _ body: (inout VMInstance) throws -> Void) throws -> VMInstance {
        let slot = try require(id)
        var instance = slot.instance
        try body(&instance)
        let dir = try folder(instance)
        try save(instance, in: dir)
        slot.instance = instance
        return instance
    }

    private func markStopped(_ id: String) {
        guard let slot = slots[id] else { return }
        slot.instance.power = .stopped
        slot.instance.message = "stopped"
        forget(slot)
        keep(slot.instance)
    }

    private func forget(_ slot: Slot) {
        slot.machine = nil
        slot.session = nil
        slot.watcher = nil
    }

    private func folder(_ instance: VMInstance) throws -> URL {
        instance.ephemeral ? try VMPathPolicy.ephemeralDirectory(home: home, taskId: instance.taskId) : try VMPathPolicy.machineDirectory(home: home, id: instance.id)
    }

    /// Writes down a power change that already happened. `reload` puts a stale one right, so a failed write is not an error.
    private func keep(_ instance: VMInstance) {
        if let dir = try? folder(instance), FileManager.default.fileExists(atPath: dir.path) { try? save(instance, in: dir) }
    }
}

private final class Slot {
    var instance: VMInstance
    var machine: VZVirtualMachine?
    var session: VsockSession?
    var watcher: VMStopWatch?
    /// Stop was chosen while this VM was starting.
    var startStopped = false
    /// Counts starts, so a start that was stopped and replaced cannot change the newer one.
    var startCount = 0
    init(instance: VMInstance) { self.instance = instance }
}

private final class VMStopWatch: NSObject, VZVirtualMachineDelegate {
    let onStop: () -> Void
    init(onStop: @escaping () -> Void) { self.onStop = onStop }
    func guestDidStop(_ virtualMachine: VZVirtualMachine) { onStop() }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) { onStop() }
}

private extension JSONEncoder {
    static var heron: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var heron: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
