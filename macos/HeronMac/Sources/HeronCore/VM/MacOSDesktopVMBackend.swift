import Foundation
import Virtualization

/// Phase 2 seam. Every call fails closed. `VZMacOSVirtualMachine` is not constructed.
@MainActor
public final class MacOSDesktopVMBackend: HeronVMBackend {
    public static let phase2Message = "macOS desktop VMs (VZMacOSVirtualMachine) are Phase 2 and are not built"
    public let kind: VMBackendKind = .macOSDesktop

    public init() {}

    public func setLocations(home: URL, workspace: URL) {}

    public func list() async throws -> [VMInstance] { [] }

    public func create(_ spec: VMCreateSpec) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func boot(id: String) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func pause(id: String) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func resume(id: String) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func stop(id: String) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func reset(id: String) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func configure(id: String, resources: VMResources) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func setShares(id: String, grants: [VMShareGrant]) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func exec(id: String, command: String, timeout: Int, taskId: String) async throws -> VMExecResult { throw VMError.rejected(Self.phase2Message) }
    public func gui(id: String, action: GuiAction, taskId: String) async throws -> VMGuiResult { throw VMError.rejected(Self.phase2Message) }
    public func promoteGolden(id: String) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func spawnEphemeral(taskId: String, resources: VMResources) async throws -> VMInstance { throw VMError.rejected(Self.phase2Message) }
    public func teardownEphemeral(taskId: String) async throws { throw VMError.rejected(Self.phase2Message) }
    public func machine(for id: String) -> VZVirtualMachine? { nil }
}
