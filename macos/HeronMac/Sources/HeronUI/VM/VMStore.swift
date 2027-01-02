import Foundation
import Observation
import Virtualization
import HeronCore

@MainActor
@Observable
public final class VMStore {
    public private(set) var instances: [VMInstance] = []
    public private(set) var error: String?
    public var cpu = 4
    public var memoryGiB = 4
    public var diskGiB = 32
    public var sharePath = ""
    public var taskId = ""
    public var selectedId = "linux"
    public private(set) var installPhase = ""
    public private(set) var installFraction: Double?
    public let workspace: String
    private var shown: VMInstance?
    private let backend: any HeronVMBackend
    private let heronHome: String

    public init(backend: any HeronVMBackend, workspace: String, heronHome: String = "") {
        self.backend = backend
        self.workspace = workspace
        self.heronHome = heronHome
        selectedId = backend.kind == .macOSDesktop ? "desktop" : "linux"
        if let mac = backend as? MacOSDesktopVMBackend {
            mac.onProgress = { [weak self] event in
                self?.installPhase = event.phase
                self?.installFraction = event.fraction
            }
        }
    }

    private var persistentId: String { backend.kind == .macOSDesktop ? "desktop" : "linux" }

    /// There is one lasting VM of each kind.
    public var canCreate: Bool { !instances.contains { $0.id == persistentId } }
    /// A disk is made once. Its size is a choice only before that.
    public var diskIsFixed: Bool { selected != nil }

    public var selected: VMInstance? { instances.first { $0.id == selectedId } }

    public func refresh() async {
        do {
            instances = try await backend.list()
            if selected == nil { selectedId = instances.first?.id ?? persistentId }
            showResources()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Sets the controls to what the VM has, once for each change of it, so a choice that was not applied yet stays.
    private func showResources() {
        guard let selected, shown?.id != selected.id || shown?.resources != selected.resources else { return }
        shown = selected
        cpu = selected.resources.cpu
        memoryGiB = selected.resources.memoryMib / 1024
        diskGiB = selected.resources.diskGib
    }

    public func create() async {
        await run {
            let resources = VMResources(cpu: cpu, memoryMib: memoryGiB * 1024, diskGib: diskGiB)
            let instance = try await backend.create(VMCreateSpec(id: persistentId, resources: resources))
            selectedId = instance.id
        }
    }

    /// True from Boot until the VM answers, so Stop can be offered while a start hangs.
    public private(set) var booting = false

    public func boot() async {
        booting = true
        defer { booting = false }
        await act { try await backend.boot(id: selectedId) }
    }
    public func pause() async { await act { try await backend.pause(id: selectedId) } }
    public func resume() async { await act { try await backend.resume(id: selectedId) } }
    public func stop() async { await act { try await backend.stop(id: selectedId) } }
    public func reset() async { await act { try await backend.reset(id: selectedId) } }

    public func applyResources() async {
        var resources = VMResources(cpu: cpu, memoryMib: memoryGiB * 1024, diskGib: diskGiB)
        if let has = selected?.resources {
            resources.diskGib = has.diskGib
            // The control has whole gigabytes, the VM may not.
            if has.memoryMib / 1024 == memoryGiB { resources.memoryMib = has.memoryMib }
        }
        await act { try await backend.configure(id: selectedId, resources: resources) }
    }

    public func shareWorkspace() async {
        sharePath = workspace
        await addShare()
    }

    public func addShare() async {
        let path = sharePath.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return }
        var grants = selected?.shares ?? []
        grants.append(VMShareGrant(hostPath: path))
        await act { try await backend.setShares(id: selectedId, grants: grants) }
    }

    public func removeShare(_ path: String) async {
        let grants = (selected?.shares ?? []).filter { $0.hostPath != path }
        await act { try await backend.setShares(id: selectedId, grants: grants) }
    }

    public func saveGolden() async { await act { try await backend.promoteGolden(id: persistentId) } }

    public func attachConsole(_ view: VZVirtualMachineView) {
        (backend as? MacOSDesktopVMBackend)?.attachConsole(view)
    }

    public func spawnTask() async {
        await run {
            let instance = try await backend.spawnEphemeral(taskId: taskId, resources: .ephemeralDefault)
            selectedId = instance.id
        }
    }

    public func teardownTask() async {
        let id = taskId
        await run { try await backend.teardownEphemeral(taskId: id) }
    }

    public func machine() -> VZVirtualMachine? { backend.machine(for: selectedId) }

    private func act(_ body: () async throws -> VMInstance) async {
        await run { _ = try await body() }
    }

    private func run(_ body: () async throws -> Void) async {
        do {
            try await body()
            error = nil
            installFraction = nil
            await refresh()
        } catch {
            installFraction = nil
            self.error = error.localizedDescription
        }
    }
}
