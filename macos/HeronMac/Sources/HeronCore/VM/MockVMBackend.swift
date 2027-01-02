import Foundation
import Virtualization

/// In-memory backend for tests and previews. It records commands and never starts a process.
@MainActor
public final class MockVMBackend: HeronVMBackend {
    public let kind: VMBackendKind = .linux
    public private(set) var commands: [String] = []
    public private(set) var guis: [String] = []
    private var home = URL(fileURLWithPath: "/tmp/heron-home")
    private var workspace = URL(fileURLWithPath: "/tmp/heron-workspace")
    private var machines: [String: VMInstance] = [:]
    private var ephemeral: [String: VMInstance] = [:]
    private var golden = false

    public init() {}

    public func setLocations(home: URL, workspace: URL) {
        self.home = home
        self.workspace = workspace
    }

    public func markGoldenForTest() { golden = true }

    public func list() async throws -> [VMInstance] {
        Array(machines.values) + Array(ephemeral.values)
    }

    public func create(_ spec: VMCreateSpec) async throws -> VMInstance {
        try VMPathPolicy.requireVMIdentifier(spec.id)
        let resources = try spec.resources.validated()
        for grant in spec.shares {
            try VMPathPolicy.checkShare(path: URL(fileURLWithPath: grant.hostPath), workspace: workspace, heronHome: home, userHome: nil)
        }
        let instance = VMInstance(id: spec.id, kind: .linux, power: .stopped, resources: resources, shares: spec.shares, image: spec.image?.path ?? "", message: "created")
        machines[spec.id] = instance
        return instance
    }

    public func boot(id: String) async throws -> VMInstance { try transition(id, from: ["stopped", "running"], to: .running) }
    public func pause(id: String) async throws -> VMInstance { try transition(id, from: ["running"], to: .paused) }
    public func resume(id: String) async throws -> VMInstance { try transition(id, from: ["paused"], to: .running) }
    public func stop(id: String) async throws -> VMInstance { try transition(id, from: ["running", "paused", "stopped", "starting"], to: .stopped) }
    public func reset(id: String) async throws -> VMInstance { try transition(id, from: ["running", "paused", "stopped", "error"], to: .stopped) }

    public func configure(id: String, resources: VMResources) async throws -> VMInstance {
        guard var machine = machines[id], machine.power == .stopped else { throw VMError.rejected("stop the VM before changing its size") }
        machine.resources = try resources.validated()
        machines[id] = machine
        return machine
    }

    public func setShares(id: String, grants: [VMShareGrant]) async throws -> VMInstance {
        guard var machine = machines[id], machine.power == .stopped else { throw VMError.rejected("stop the VM before changing shared folders") }
        for grant in grants {
            try VMPathPolicy.checkShare(path: URL(fileURLWithPath: grant.hostPath), workspace: workspace, heronHome: home, userHome: nil)
        }
        machine.shares = grants
        machines[id] = machine
        return machine
    }

    public func exec(id: String, command: String, timeout: Int, taskId: String) async throws -> VMExecResult {
        guard targetRunning(id: id, taskId: taskId) else {
            throw VMError.unavailable("the Linux VM is not running, so Heron will not run this on the host")
        }
        commands.append(command)
        return VMExecResult(stdout: "vm-ok\n", stderr: "", exitCode: 0)
    }

    public func gui(id: String, action: GuiAction, taskId: String) async throws -> VMGuiResult {
        try action.validate()
        guard targetRunning(id: id, taskId: taskId) else {
            throw VMError.unavailable("the Linux VM is not running, so Heron will not run this on the host")
        }
        guis.append(action.action)
        return VMGuiResult(message: "\(action.action) ok", pngBase64: "")
    }

    public func promoteGolden(id: String) async throws -> VMInstance {
        guard let machine = machines[id], machine.power == .stopped else { throw VMError.rejected("stop the VM before saving the golden image") }
        golden = true
        return machine
    }

    public func spawnEphemeral(taskId: String, resources: VMResources) async throws -> VMInstance {
        try VMPathPolicy.requireIdentifier(taskId, label: "task id")
        guard golden else { throw VMError.rejected("there is no golden Linux disk yet") }
        guard ephemeral[taskId] == nil else { throw VMError.rejected("that ephemeral VM already exists") }
        _ = try VMPathPolicy.ephemeralDirectory(home: home, taskId: taskId)
        let instance = VMInstance(id: "eph-\(taskId)", kind: .linux, power: .running, resources: try resources.validated(), image: "golden", message: "ephemeral clone", ephemeral: true, taskId: taskId)
        ephemeral[taskId] = instance
        return instance
    }

    public func teardownEphemeral(taskId: String) async throws {
        _ = try VMPathPolicy.ephemeralDirectory(home: home, taskId: taskId)
        ephemeral.removeValue(forKey: taskId)
    }

    public func machine(for id: String) -> VZVirtualMachine? { nil }

    private func transition(_ id: String, from allowed: [String], to power: VMPower) throws -> VMInstance {
        guard var machine = machines[id] else { throw VMError.unavailable("no such VM, so Heron will not run this on the host") }
        guard allowed.contains(machine.power.rawValue) else { throw VMError.rejected("cannot change \(id) while \(machine.power.rawValue)") }
        machine.power = power
        machine.message = power.rawValue
        machines[id] = machine
        return machine
    }

    private func targetRunning(id: String, taskId: String) -> Bool {
        if !taskId.isEmpty { return ephemeral[taskId]?.power == .running }
        return machines[id]?.power == .running
    }
}
