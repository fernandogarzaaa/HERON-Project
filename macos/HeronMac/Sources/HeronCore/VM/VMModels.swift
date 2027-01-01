import Foundation

public enum VMBackendKind: String, Codable, Sendable, CaseIterable {
    case linux
    case macOSDesktop = "macos_desktop"

    public var title: String {
        switch self {
        case .linux: "Linux workspace"
        case .macOSDesktop: "macOS desktop"
        }
    }

    /// Virtualization types the macOS desktop guest is built from. `VZMacOSVirtualMachine` is the
    /// seam's name for a `VZVirtualMachine` configured with `VZMacPlatformConfiguration`.
    public var phase2Symbols: [String] {
        [
            "VZMacOSVirtualMachine", "VZMacPlatformConfiguration", "VZMacOSBootLoader",
            "VZMacOSConfigurationRequirements", "VZMacHardwareModel", "VZMacMachineIdentifier",
            "VZMacAuxiliaryStorage", "VZMacOSRestoreImage", "VZMacOSInstaller", "VZMacGraphicsDeviceConfiguration",
        ]
    }
}

public enum VMPower: String, Codable, Sendable {
    case stopped, starting, running, paused, stopping, error
}

public struct VMResources: Codable, Sendable, Equatable {
    public var cpu: Int
    public var memoryMib: Int
    public var diskGib: Int

    public static let persistentDefault = VMResources(cpu: 4, memoryMib: 4096, diskGib: 32)
    public static let ephemeralDefault = VMResources(cpu: 2, memoryMib: 2048, diskGib: 32)

    public init(cpu: Int, memoryMib: Int, diskGib: Int) {
        self.cpu = cpu
        self.memoryMib = memoryMib
        self.diskGib = diskGib
    }

    public func validated() throws -> VMResources {
        guard (1...8).contains(cpu) else { throw VMError.rejected("CPU count must be from 1 to 8") }
        guard (1024...8192).contains(memoryMib), memoryMib.isMultiple(of: 256) else {
            throw VMError.rejected("memory must be a multiple of 256 MiB, from 1024 to 8192")
        }
        guard (8...128).contains(diskGib) else { throw VMError.rejected("disk size must be from 8 to 128 GiB") }
        return self
    }
}

public struct VMShareGrant: Codable, Sendable, Equatable, Identifiable {
    public var hostPath: String
    public var readOnly: Bool
    public var id: String { hostPath }
    public init(hostPath: String, readOnly: Bool = false) {
        self.hostPath = hostPath
        self.readOnly = readOnly
    }
}

public struct VMInstance: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: VMBackendKind
    public var power: VMPower
    public var resources: VMResources
    public var shares: [VMShareGrant]
    public var image: String
    public var message: String
    public var ephemeral: Bool
    public var taskId: String

    public init(id: String, kind: VMBackendKind, power: VMPower, resources: VMResources, shares: [VMShareGrant] = [], image: String = "", message: String = "", ephemeral: Bool = false, taskId: String = "") {
        self.id = id
        self.kind = kind
        self.power = power
        self.resources = resources
        self.shares = shares
        self.image = image
        self.message = message
        self.ephemeral = ephemeral
        self.taskId = taskId
    }

    /// Takes the size the disk really has. Older settings may name another, and a clone has the size of what it was cloned from.
    mutating func readDiskSize(_ disk: URL) {
        let gib = 1 << 30
        guard let bytes = try? disk.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes.isMultiple(of: gib), (8...128).contains(bytes / gib) else { return }
        resources.diskGib = bytes / gib
    }

    /// A disk is made once, so its size can't change with the other settings.
    func requireSameDisk(_ wanted: VMResources) throws {
        guard wanted.diskGib == resources.diskGib else {
            throw VMError.rejected("the disk keeps the size it was made with, \(resources.diskGib) GB")
        }
    }
}

public struct VMExecResult: Sendable, Equatable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int
    public init(stdout: String, stderr: String, exitCode: Int) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

public struct GuiAction: Codable, Sendable, Equatable {
    public var action: String
    public var x: Int
    public var y: Int
    public var dx: Int
    public var dy: Int
    public var text: String
    public var key: String
    public var url: String
    public var browserId: String

    public init(action: String, x: Int = 0, y: Int = 0, dx: Int = 0, dy: Int = 0, text: String = "", key: String = "", url: String = "", browserId: String = "") {
        self.action = action
        self.x = x
        self.y = y
        self.dx = dx
        self.dy = dy
        self.text = text
        self.key = key
        self.url = url
        self.browserId = browserId
    }

    public func validate() throws {
        switch action {
        case "screenshot":
            return
        case "click", "double_click":
            try VMPathPolicy.requirePoint(x, y)
        case "scroll":
            guard dx != 0 || dy != 0 else { throw VMError.rejected("scroll needs a distance") }
            guard (-100...100).contains(dx), (-100...100).contains(dy) else { throw VMError.rejected("scroll distance is out of range") }
        case "type_text":
            guard !text.isEmpty, text.count <= 4000 else { throw VMError.rejected("typed text must be 1 to 4000 characters") }
        case "key_press":
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_+-")
            guard !key.isEmpty, key.count <= 32, key.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                throw VMError.rejected("that key is not allowed")
            }
        case "launch_browser":
            try VMPathPolicy.requireURL(url)
            let id = browserId.isEmpty ? "default" : browserId
            try VMPathPolicy.requireIdentifier(id, label: "browser id")
        default:
            throw VMError.rejected("unknown gui action")
        }
    }
}

public struct VMHostRequest: Codable, Sendable {
    public var id: String
    public var op: String
    public var vmId: String
    public var kind: String
    public var taskId: String
    public var resources: VMResources
    public var image: String
    public var shares: [VMShareGrant]
    public var command: String
    public var timeoutSecs: Int
    public var gui: GuiAction?
    public var home: String
    public var workspace: String

    public var tainted: Bool

    public init(id: String = "", op: String, vmId: String = "linux", kind: String = "linux", taskId: String = "", resources: VMResources = .persistentDefault, image: String = "", shares: [VMShareGrant] = [], command: String = "", timeoutSecs: Int = 30, gui: GuiAction? = nil, home: String = "", workspace: String = "", tainted: Bool = false) {
        self.id = id
        self.op = op
        self.vmId = vmId
        self.kind = kind
        self.taskId = taskId
        self.resources = resources
        self.image = image
        self.shares = shares
        self.command = command
        self.timeoutSecs = timeoutSecs
        self.gui = gui
        self.home = home
        self.workspace = workspace
        self.tainted = tainted
    }
}

public struct VMHostResult: Codable, Sendable {
    public var id: String
    public var ok: Bool
    public var error: String
    public var status: VMInstance?
    public var stdout: String
    public var stderr: String
    public var exitCode: Int
    public var pngBase64: String
    public var statuses: [VMInstance]

    public init(id: String, ok: Bool, error: String = "", status: VMInstance? = nil, stdout: String = "", stderr: String = "", exitCode: Int = 0, pngBase64: String = "", statuses: [VMInstance] = []) {
        self.id = id
        self.ok = ok
        self.error = error
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.pngBase64 = pngBase64
        self.statuses = statuses
    }
}

public enum VMError: Error, Equatable, LocalizedError {
    case unavailable(String)
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .rejected(let message): message
        }
    }
}

public enum VMFrames {
    public static let port: UInt32 = 5022

    public static func execLine(id: String, command: String, timeout: Int) throws -> Data {
        try line(["v": 1, "id": id, "op": "exec", "command": command, "timeout_secs": timeout])
    }

    public static func guiLine(id: String, action: GuiAction) throws -> Data {
        try line([
            "v": 1, "id": id, "op": "gui", "action": action.action, "x": action.x, "y": action.y,
            "dx": action.dx, "dy": action.dy, "text": action.text, "key": action.key, "url": action.url, "browser_id": action.browserId,
        ])
    }

    public static func collect(transcript: String) throws -> (stdout: String, stderr: String, code: Int) {
        var stdout = ""
        var stderr = ""
        var code: Int?
        for raw in transcript.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let data = line.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw VMError.rejected("guest frame is not JSON")
            }
            guard (object["v"] as? Int) == 1, let id = object["id"] as? String, !id.isEmpty else {
                throw VMError.rejected("guest frame is missing its version or id")
            }
            switch object["stream"] as? String ?? "" {
            case "stdout": stdout += object["data"] as? String ?? ""
            case "stderr": stderr += object["data"] as? String ?? ""
            case "exit": code = object["code"] as? Int
            default: break
            }
        }
        guard let code else { throw VMError.unavailable("guest exec did not finish") }
        return (stdout, stderr, code)
    }

    /// What the guest agent answered to a screen action. An action the guest could not do is an error here, never a success.
    static func collectGui(transcript: String, action: String) throws -> VMGuiResult {
        let code = try collect(transcript: transcript).code
        let answer = transcript.split(separator: "\n").lazy
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .first { $0["stream"] as? String == "gui" }
        guard code == 0, answer?["ok"] as? Bool == true else {
            let why = answer?["error"] as? String ?? ""
            throw VMError.unavailable("\(action) failed in the VM" + (why.isEmpty ? "" : ": \(why)"))
        }
        let png = answer?["png_base64"] as? String ?? ""
        if action == "screenshot", png.isEmpty { throw VMError.unavailable("the VM sent no picture") }
        return VMGuiResult(message: "\(action) ok", pngBase64: png)
    }

    private static func line(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        return data
    }
}
