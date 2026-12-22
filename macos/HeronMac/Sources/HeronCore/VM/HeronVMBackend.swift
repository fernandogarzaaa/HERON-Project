import Foundation
import Virtualization

public struct VMCreateSpec: Sendable {
    public var id: String
    public var resources: VMResources
    public var image: URL?
    public var shares: [VMShareGrant]
    public init(id: String = "linux", resources: VMResources = .persistentDefault, image: URL? = nil, shares: [VMShareGrant] = []) {
        self.id = id
        self.resources = resources
        self.image = image
        self.shares = shares
    }
}

public struct VMGuiResult: Sendable, Equatable {
    public var message: String
    public var pngBase64: String
}

/// The seam both backends implement. Linux uses a generic `VZVirtualMachine`.
/// The macOS desktop backend is the `VZMacOSVirtualMachine` guest: a `VZVirtualMachine`
/// with a Mac platform, boot loader, and installer.
@MainActor
public protocol HeronVMBackend: AnyObject {
    var kind: VMBackendKind { get }
    func setLocations(home: URL, workspace: URL)
    func list() async throws -> [VMInstance]
    func create(_ spec: VMCreateSpec) async throws -> VMInstance
    func boot(id: String) async throws -> VMInstance
    func pause(id: String) async throws -> VMInstance
    func resume(id: String) async throws -> VMInstance
    func stop(id: String) async throws -> VMInstance
    func reset(id: String) async throws -> VMInstance
    func configure(id: String, resources: VMResources) async throws -> VMInstance
    func setShares(id: String, grants: [VMShareGrant]) async throws -> VMInstance
    func exec(id: String, command: String, timeout: Int, taskId: String) async throws -> VMExecResult
    func gui(id: String, action: GuiAction, taskId: String) async throws -> VMGuiResult
    func promoteGolden(id: String) async throws -> VMInstance
    func spawnEphemeral(taskId: String, resources: VMResources) async throws -> VMInstance
    func teardownEphemeral(taskId: String) async throws
    func perform(_ request: VMHostRequest) async -> VMHostResult
    func machine(for id: String) -> VZVirtualMachine?
}

public extension HeronVMBackend {
    func perform(_ request: VMHostRequest) async -> VMHostResult {
        await dispatchVM(request)
    }

    func dispatchVM(_ request: VMHostRequest) async -> VMHostResult {
        do {
            var status: VMInstance? = nil
            var stdout = ""
            var stderr = ""
            var code = 0
            var png = ""
            switch request.op {
            case "list":
                let machines = try await list()
                return VMHostResult(id: request.id, ok: true, statuses: machines)
            case "create":
                let image = request.image.isEmpty ? nil : URL(fileURLWithPath: request.image)
                status = try await create(VMCreateSpec(id: request.vmId, resources: request.resources, image: image, shares: request.shares))
            case "boot": status = try await boot(id: request.vmId)
            case "pause": status = try await pause(id: request.vmId)
            case "resume": status = try await resume(id: request.vmId)
            case "stop": status = try await stop(id: request.vmId)
            case "reset": status = try await reset(id: request.vmId)
            case "configure": status = try await configure(id: request.vmId, resources: request.resources)
            case "shares": status = try await setShares(id: request.vmId, grants: request.shares)
            case "golden": status = try await promoteGolden(id: request.vmId)
            case "spawn_ephemeral": status = try await spawnEphemeral(taskId: request.taskId, resources: request.resources)
            case "teardown_ephemeral":
                try await teardownEphemeral(taskId: request.taskId)
                status = nil
            case "exec":
                let result = try await exec(id: request.vmId, command: request.command, timeout: request.timeoutSecs, taskId: request.taskId)
                stdout = result.stdout
                stderr = result.stderr
                code = result.exitCode
                status = nil
            case "gui":
                let action = request.gui ?? GuiAction(action: "")
                let result = try await gui(id: request.vmId, action: action, taskId: request.taskId)
                png = result.pngBase64
                status = nil
            default:
                throw VMError.rejected("unknown vm op \(request.op)")
            }
            return VMHostResult(id: request.id, ok: true, status: status, stdout: stdout, stderr: stderr, exitCode: code, pngBase64: png)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return VMHostResult(id: request.id, ok: false, error: message)
        }
    }
}
