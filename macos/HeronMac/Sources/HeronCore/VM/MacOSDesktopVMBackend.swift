import Foundation
import Virtualization

/// Native macOS desktop guest on Apple silicon (`VZMacOSVirtualMachine`: a `VZVirtualMachine`
/// with `VZMacPlatformConfiguration`). Pixel actions go to the guest console only.
@MainActor
public final class MacOSDesktopVMBackend: HeronVMBackend {
    public let kind: VMBackendKind = .macOSDesktop
    public var onProgress: ((MacOSInstallEvent) -> Void)?
    private var home: URL
    private var workspace: URL
    private var slots: [String: MacSlot] = [:]
    private let userHome: URL
    private let installer: any MacOSGuestInstaller
    private let identifiers: any MacOSMachineIdentifying
    private let injectedDisplay: (any MacOSGuestDisplay)?
    private var console: VZVirtualMachineView?
    /// VMs being installed now.
    private var installing: Set<String> = []

    public init(userHome: URL = FileManager.default.homeDirectoryForCurrentUser, installer: (any MacOSGuestInstaller)? = nil, identifiers: (any MacOSMachineIdentifying)? = nil, display: (any MacOSGuestDisplay)? = nil) {
        self.userHome = userHome
        home = userHome.appendingPathComponent(".heron", isDirectory: true)
        workspace = userHome.appendingPathComponent("Heron", isDirectory: true)
        #if arch(arm64)
        self.installer = installer ?? MacOSLiveInstaller()
        self.identifiers = identifiers ?? LiveMacIdentifiers()
        #else
        self.installer = installer ?? SiliconRequiredInstaller()
        self.identifiers = identifiers ?? MockMacIdentifiers()
        #endif
        injectedDisplay = display
        reload()
    }

    public func setLocations(home: URL, workspace: URL) {
        self.home = home
        self.workspace = workspace
        reload()
    }

    public func attachConsole(_ view: VZVirtualMachineView) {
        view.capturesSystemKeys = false
        view.automaticallyReconfiguresDisplay = false
        console = view
    }

    public func machine(for id: String) -> VZVirtualMachine? { slots[id]?.machine }

    public func perform(_ request: VMHostRequest) async -> VMHostResult {
        if let message = MacOSVMPolicy.refusal(op: request.op, kind: request.kind, tainted: request.tainted, shareCount: request.shares.count, guiAction: request.gui?.action) {
            return VMHostResult(id: request.id, ok: false, error: message)
        }
        return await dispatchVM(request)
    }

    public func list() async throws -> [VMInstance] {
        reload()
        return slots.values.map(\.instance).sorted { $0.id < $1.id }
    }

    public func create(_ spec: VMCreateSpec) async throws -> VMInstance {
        #if !arch(arm64)
        if installer is SiliconRequiredInstaller { throw VMError.unavailable(MacOSVMPolicy.needsSilicon) }
        #endif
        try VMPathPolicy.requireVMIdentifier(spec.id)
        let resources = try spec.resources.validated()
        try validateShares(spec.shares)
        let directory = try VMPathPolicy.macosMachineDirectory(home: home, id: spec.id)
        // Their folders sit beside the VMs' and have no config.
        guard spec.id != "golden", spec.id != "images" else { throw VMError.rejected("that name is taken by Heron's own files") }
        guard !installing.contains(spec.id) else { throw VMError.rejected("that macOS desktop VM is still being installed") }
        // The config is written last, so a folder without one is left from an install that didn't finish.
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.json").path) {
            throw VMError.rejected("that macOS desktop VM already exists")
        }
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        installing.insert(spec.id)
        defer { installing.remove(spec.id) }
        do {
            return try await install(spec, resources: resources, into: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func install(_ spec: VMCreateSpec, resources: VMResources, into directory: URL) async throws -> VMInstance {
        let ipsw = spec.image
        let prepared = try await installer.install(ipsw: ipsw, machineDirectory: directory, imageDirectory: VMPathPolicy.macosImageDirectory(home: home), resources: resources, progress: { [weak self] event in
            self?.report(event)
        })
        let applied = VMResources(cpu: prepared.cpu, memoryMib: prepared.memoryMib, diskGib: resources.diskGib)
        let instance = VMInstance(id: spec.id, kind: .macOSDesktop, power: .stopped, resources: applied, shares: spec.shares, image: ipsw?.path ?? prepared.buildVersion, message: "installed \(prepared.buildVersion)", ephemeral: false, taskId: "")
        try save(instance, in: directory)
        slots[spec.id] = MacSlot(instance: instance)
        return instance
    }

    public func boot(id: String) async throws -> VMInstance { try await bootExisting(id) }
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
            if instance.ephemeral { throw VMError.rejected(MacOSVMPolicy.ephemeralShare) }
            guard instance.power == .stopped else { throw VMError.rejected("stop the VM before changing shared folders") }
            instance.shares = grants
        }
    }

    public func exec(id: String, command: String, timeout: Int, taskId: String) async throws -> VMExecResult {
        _ = id
        _ = command
        _ = timeout
        _ = taskId
        throw VMError.rejected(MacOSVMPolicy.noShell)
    }

    public func gui(id: String, action: GuiAction, taskId: String) async throws -> VMGuiResult {
        _ = try requireRunning(id: id, taskId: taskId)
        guard let display = display(for: taskId.isEmpty ? id : "eph-\(taskId)") else {
            throw VMError.unavailable("the macOS desktop console is not open, so Heron will not touch the host")
        }
        return try MacOSGuestBridge.perform(action, on: display)
    }

    public func promoteGolden(id: String) async throws -> VMInstance {
        let instance = try require(id).instance
        guard instance.power == .stopped else { throw VMError.rejected("stop the VM before saving the golden image") }
        guard !instance.ephemeral else { throw VMError.rejected("an ephemeral VM cannot become the golden image") }
        guard slots.values.allSatisfy({ !$0.instance.ephemeral || $0.instance.power == .stopped }) else {
            throw VMError.rejected("tear down ephemeral VMs before replacing the golden image")
        }
        let source = try VMPathPolicy.macosMachineDirectory(home: home, id: id)
        try EphemeralClone.replacing(VMPathPolicy.macosGoldenDirectory(home: home)) {
            try copyBundle(from: source, to: $0, freshIdentifier: false)
        }
        return instance
    }

    /// Clones the golden disk and auxiliary storage. Does not boot. The clone gets a new machine identifier.
    public func cloneEphemeral(taskId: String, resources: VMResources) throws -> VMInstance {
        let resources = try resources.validated()
        let directory = try VMPathPolicy.ephemeralDirectory(home: home, taskId: taskId)
        if FileManager.default.fileExists(atPath: directory.path) {
            throw VMError.rejected("that ephemeral VM already exists")
        }
        let golden = VMPathPolicy.macosGoldenDirectory(home: home)
        guard FileManager.default.fileExists(atPath: golden.appendingPathComponent(MacOSVMBundle.diskName).path) else {
            throw VMError.rejected("there is no golden macOS disk yet")
        }
        try copyBundle(from: golden, to: directory, freshIdentifier: true)
        var instance = VMInstance(id: "eph-\(taskId)", kind: .macOSDesktop, power: .stopped, resources: resources, shares: [], image: golden.path, message: "ephemeral clone", ephemeral: true, taskId: taskId)
        instance.readDiskSize(directory.appendingPathComponent(MacOSVMBundle.diskName))
        try save(instance, in: directory)
        slots[instance.id] = MacSlot(instance: instance)
        return instance
    }

    public func spawnEphemeral(taskId: String, resources: VMResources) async throws -> VMInstance {
        let instance = try cloneEphemeral(taskId: taskId, resources: resources)
        do {
            return try await bootExisting(instance.id)
        } catch {
            try? await teardownEphemeral(taskId: taskId)
            throw error
        }
    }

    public func teardownEphemeral(taskId: String) async throws {
        let directory = try VMPathPolicy.ephemeralDirectory(home: home, taskId: taskId)
        let resolved = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let plain = directory.standardizedFileURL.path
        guard resolved == plain else { throw VMError.rejected("refusing to delete a symlinked ephemeral path") }
        try VMPathPolicy.requireOwnClone(directory, kind: kind, taskId: taskId)
        let id = "eph-\(taskId)"
        // A machine that did not stop still uses its files.
        if let machine = slots[id]?.machine, machine.state != .stopped, machine.state != .error { _ = try await power(id, to: .stopped) }
        slots[id] = nil
        if FileManager.default.fileExists(atPath: plain) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func bootExisting(_ id: String) async throws -> VMInstance {
        #if arch(arm64)
        let slot = try require(id)
        if slot.instance.power == .running, slot.machine != nil { return slot.instance }
        guard slot.instance.power == .stopped else { throw VMError.rejected("cannot boot while \(slot.instance.power.rawValue)") }
        let shares = slot.instance.ephemeral ? [] : slot.instance.shares
        try validateShares(shares)
        let directory = try folder(slot.instance)
        let disk = directory.appendingPathComponent(MacOSVMBundle.diskName)
        guard FileManager.default.fileExists(atPath: disk.path) else {
            throw VMError.unavailable("there is no macOS desktop disk yet, so Heron will not run this on the host")
        }
        let platformBytes = try MacOSVMBundle.loadPlatform(directory: directory)
        let loaded = try MacOSVMAssembler.loadPlatform(hardwareData: platformBytes.hardware, identifierData: platformBytes.identifier, auxiliaryURL: directory.appendingPathComponent(MacOSVMBundle.auxiliaryName))
        let plan = try MacOSVMPlanner.plan(resources: slot.instance.resources, directory: directory, shares: shares, ephemeral: slot.instance.ephemeral)
        let configuration = try MacOSVMAssembler.makeConfiguration(plan: plan, hardwareModel: loaded.0, machineIdentifier: loaded.1, auxiliaryStorage: loaded.2, shares: shares)
        let machine = VZVirtualMachine(configuration: configuration)
        let watcher = MacStopWatch { [weak self] in
            Task { @MainActor in self?.markStopped(id) }
        }
        machine.delegate = watcher
        slot.machine = machine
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
        try save(slot.instance, in: directory)
        return slot.instance
        #else
        _ = id
        throw VMError.unavailable(MacOSVMPolicy.needsSilicon)
        #endif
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
            guard target == .stopped else { throw VMError.unavailable("the macOS desktop VM is not running, so Heron will not run this on the host") }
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
                machine.stop { error in
                    if let error {
                        continuation.resume(throwing: VMError.unavailable(error.localizedDescription))
                    } else {
                        continuation.resume()
                    }
                }
            case .starting, .stopping, .error:
                continuation.resume(throwing: VMError.rejected("cannot move the VM to \(target.rawValue)"))
            }
        }
        slot.instance.power = target
        slot.instance.message = target.rawValue
        if target == .stopped { forget(slot) }
        keep(slot.instance)
        return slot.instance
    }

    private func copyBundle(from source: URL, to destination: URL, freshIdentifier: Bool) throws {
        let disk = source.appendingPathComponent(MacOSVMBundle.diskName)
        let auxiliary = source.appendingPathComponent(MacOSVMBundle.auxiliaryName)
        guard FileManager.default.fileExists(atPath: disk.path), FileManager.default.fileExists(atPath: auxiliary.path) else {
            throw VMError.rejected("the macOS bundle is missing its disk or auxiliary storage")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        _ = try EphemeralClone.copyOnWrite(from: disk, to: destination.appendingPathComponent(MacOSVMBundle.diskName))
        _ = try EphemeralClone.copyOnWrite(from: auxiliary, to: destination.appendingPathComponent(MacOSVMBundle.auxiliaryName))
        let platform = try MacOSVMBundle.loadPlatform(directory: source)
        let identifier = freshIdentifier ? identifiers.freshIdentifier() : platform.identifier
        guard identifier != platform.identifier || !freshIdentifier else {
            throw VMError.rejected("the clone needs a new machine identifier")
        }
        try MacOSVMBundle.savePlatform(hardware: platform.hardware, identifier: identifier, directory: destination)
    }

    private func display(for id: String) -> (any MacOSGuestDisplay)? {
        if let injectedDisplay { return injectedDisplay }
        guard let console, let machine = slots[id]?.machine, console.virtualMachine === machine else { return nil }
        return MacOSViewDisplay(view: console)
    }

    private func validateShares(_ grants: [VMShareGrant]) throws {
        for grant in grants {
            try VMPathPolicy.checkShare(path: URL(fileURLWithPath: grant.hostPath), workspace: workspace, heronHome: home, userHome: userHome)
        }
    }

    private func report(_ event: MacOSInstallEvent) {
        if Thread.isMainThread {
            onProgress?(event)
        } else {
            DispatchQueue.main.async { [weak self] in self?.onProgress?(event) }
        }
    }

    private func reload() {
        for root in [home.appendingPathComponent("vms/macos"), home.appendingPathComponent("vms/ephemeral")] {
            guard let names = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for directory in names where directory.lastPathComponent != "images" && directory.lastPathComponent != "golden" {
                let config = directory.appendingPathComponent("config.json")
                guard let data = try? Data(contentsOf: config),
                      let instance = try? JSONDecoder.heronMac.decode(VMInstance.self, from: data),
                      instance.kind == .macOSDesktop else { continue }
                guard slots[instance.id] == nil else { continue }
                // No machine outlives the app, whatever the file says.
                var found = instance
                if found.power != .stopped {
                    found.power = .stopped
                    found.message = "stopped"
                }
                found.readDiskSize(directory.appendingPathComponent(MacOSVMBundle.diskName))
                slots[found.id] = MacSlot(instance: found)
            }
        }
    }

    private func save(_ instance: VMInstance, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder.heronMac.encode(instance).write(to: directory.appendingPathComponent("config.json"))
    }

    private func require(_ id: String) throws -> MacSlot {
        guard let slot = slots[id] else { throw VMError.unavailable("no such VM, so Heron will not run this on the host") }
        return slot
    }

    private func requireRunning(id: String, taskId: String) throws -> MacSlot {
        let key = taskId.isEmpty ? id : "eph-\(taskId)"
        let slot = try require(key)
        guard slot.instance.power == .running else {
            throw VMError.unavailable("the macOS desktop VM is not running, so Heron will not run this on the host")
        }
        return slot
    }

    private func update(_ id: String, _ body: (inout VMInstance) throws -> Void) throws -> VMInstance {
        let slot = try require(id)
        var instance = slot.instance
        try body(&instance)
        let directory = try folder(instance)
        try save(instance, in: directory)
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

    private func forget(_ slot: MacSlot) {
        slot.machine = nil
        slot.watcher = nil
    }

    private func folder(_ instance: VMInstance) throws -> URL {
        instance.ephemeral ? try VMPathPolicy.ephemeralDirectory(home: home, taskId: instance.taskId) : try VMPathPolicy.macosMachineDirectory(home: home, id: instance.id)
    }

    /// Writes down a power change that already happened. `reload` puts a stale one right, so a failed write is not an error.
    private func keep(_ instance: VMInstance) {
        if let directory = try? folder(instance), FileManager.default.fileExists(atPath: directory.path) { try? save(instance, in: directory) }
    }
}

private final class MacSlot {
    var instance: VMInstance
    var machine: VZVirtualMachine?
    var watcher: MacStopWatch?
    /// Stop was chosen while this VM was starting.
    var startStopped = false
    /// Counts starts, so a start that was stopped and replaced cannot change the newer one.
    var startCount = 0
    init(instance: VMInstance) { self.instance = instance }
}

private final class MacStopWatch: NSObject, VZVirtualMachineDelegate {
    let onStop: () -> Void
    init(onStop: @escaping () -> Void) { self.onStop = onStop }
    func guestDidStop(_ virtualMachine: VZVirtualMachine) { onStop() }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) { onStop() }
}

private extension JSONEncoder {
    static var heronMac: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var heronMac: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
