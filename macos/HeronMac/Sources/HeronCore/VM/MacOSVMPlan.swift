import Foundation

/// What a macOS desktop VM will ask Virtualization.framework to build.
/// The plan is data, so tests can check it without starting a hypervisor.
public struct MacOSVMConfigurationPlan: Equatable, Sendable {
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var memoryMib: Int
    public var bootLoader: String
    public var platform: String
    public var requirements: String
    public var graphicsDevice: String
    public var displayWidth: Int
    public var displayHeight: Int
    public var pixelsPerInch: Int
    public var keyboards: [String]
    public var pointingDevices: [String]
    public var storageDevice: String
    public var networkDevice: String
    public var network: String
    public var diskPath: String
    public var auxiliaryPath: String
    public var hardwarePath: String
    public var machinePath: String
    public var shareCount: Int
    public var shareReadOnly: [Bool]
    public var ephemeral: Bool

    public static let keyboardsBoth = ["VZMacKeyboardConfiguration", "VZUSBKeyboardConfiguration"]
    public static let pointingBoth = ["VZUSBScreenCoordinatePointingDeviceConfiguration", "VZMacTrackpadConfiguration"]
}

public enum MacOSVMPlanner {
    public static let displayWidth = 1280
    public static let displayHeight = 800
    public static let pixelsPerInch = 80

    /// `minimumCPU` and `minimumMemoryBytes` come from `VZMacOSConfigurationRequirements`.
    /// The result never exceeds Heron's 8 CPU / 8 GiB cap.
    public static func plan(resources: VMResources, directory: URL, shares: [VMShareGrant], ephemeral: Bool, minimumCPU: Int = 1, minimumMemoryBytes: UInt64 = 1024 * 1024 * 1024) throws -> MacOSVMConfigurationPlan {
        let resources = try resources.validated()
        if ephemeral && !shares.isEmpty {
            throw VMError.rejected("an ephemeral VM cannot mount a host folder")
        }
        if shares.count > 8 {
            throw VMError.rejected("at most 8 shared folders")
        }
        let cpu = max(resources.cpu, minimumCPU)
        guard (1...8).contains(cpu) else {
            throw VMError.rejected("this macOS restore image needs more CPUs than Heron allows")
        }
        let requested = UInt64(resources.memoryMib) * 1024 * 1024
        let needed = max(requested, minimumMemoryBytes)
        let step: UInt64 = 256 * 1024 * 1024
        let aligned = ((needed + step - 1) / step) * step
        let cap: UInt64 = 8192 * 1024 * 1024
        guard aligned >= step, aligned <= cap else {
            throw VMError.rejected("this macOS restore image needs more memory than Heron allows")
        }
        return MacOSVMConfigurationPlan(
            cpuCount: cpu,
            memoryBytes: aligned,
            memoryMib: Int(aligned / (1024 * 1024)),
            bootLoader: "VZMacOSBootLoader",
            platform: "VZMacPlatformConfiguration",
            requirements: "VZMacOSConfigurationRequirements",
            graphicsDevice: "VZMacGraphicsDeviceConfiguration",
            displayWidth: displayWidth,
            displayHeight: displayHeight,
            pixelsPerInch: pixelsPerInch,
            keyboards: MacOSVMConfigurationPlan.keyboardsBoth,
            pointingDevices: MacOSVMConfigurationPlan.pointingBoth,
            storageDevice: "VZVirtioBlockDeviceConfiguration",
            networkDevice: "VZVirtioNetworkDeviceConfiguration",
            network: "nat",
            diskPath: directory.appendingPathComponent(MacOSVMBundle.diskName).path,
            auxiliaryPath: directory.appendingPathComponent(MacOSVMBundle.auxiliaryName).path,
            hardwarePath: directory.appendingPathComponent(MacOSVMBundle.hardwareName).path,
            machinePath: directory.appendingPathComponent(MacOSVMBundle.machineName).path,
            shareCount: ephemeral ? 0 : shares.count,
            shareReadOnly: ephemeral ? [] : shares.map(\.readOnly),
            ephemeral: ephemeral
        )
    }
}

/// Hardware model bytes, machine identifier bytes, disk, and auxiliary storage on disk.
public enum MacOSVMBundle {
    public static let diskName = "disk.img"
    public static let auxiliaryName = "aux.img"
    public static let hardwareName = "hardware.bin"
    public static let machineName = "machine.bin"

    public static func savePlatform(hardware: Data, identifier: Data, directory: URL) throws {
        guard !hardware.isEmpty, !identifier.isEmpty else {
            throw VMError.rejected("the macOS hardware model and machine identifier are required")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try hardware.write(to: directory.appendingPathComponent(hardwareName), options: .atomic)
        try identifier.write(to: directory.appendingPathComponent(machineName), options: .atomic)
    }

    public static func loadPlatform(directory: URL) throws -> (hardware: Data, identifier: Data) {
        let hardwareURL = directory.appendingPathComponent(hardwareName)
        let identifierURL = directory.appendingPathComponent(machineName)
        guard FileManager.default.fileExists(atPath: hardwareURL.path),
              FileManager.default.fileExists(atPath: identifierURL.path) else {
            throw VMError.unavailable("the macOS desktop VM is missing its hardware model")
        }
        let hardware = try Data(contentsOf: hardwareURL)
        let identifier = try Data(contentsOf: identifierURL)
        guard !hardware.isEmpty, !identifier.isEmpty else {
            throw VMError.unavailable("the macOS desktop VM is missing its hardware model")
        }
        return (hardware, identifier)
    }
}

public struct MacOSPreparedGuest: Equatable, Sendable {
    public var hardwareModel: Data
    public var machineIdentifier: Data
    public var cpu: Int
    public var memoryMib: Int
    public var buildVersion: String
}

public struct MacOSInstallEvent: Equatable, Sendable {
    public var phase: String
    public var fraction: Double
}

public protocol MacOSGuestInstaller: AnyObject {
    func install(ipsw: URL?, machineDirectory: URL, imageDirectory: URL, resources: VMResources, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> MacOSPreparedGuest
}

public protocol MacOSMachineIdentifying: AnyObject {
    func freshIdentifier() -> Data
}

/// Bytes only. Tests use this so a clone gets a new id without starting a VM.
public final class MockMacIdentifiers: MacOSMachineIdentifying {
    public private(set) var minted: [Data] = []
    public init() {}
    public func freshIdentifier() -> Data {
        let data = Data("mint-\(minted.count)-\(UUID().uuidString)".utf8)
        minted.append(data)
        return data
    }
}

/// Writes a tiny disk, auxiliary file, and platform bytes. It does not call Virtualization.
public final class MockMacOSInstaller: MacOSGuestInstaller {
    public let hardware = Data("heron-hw-model".utf8)
    public let identifier = Data("heron-machine-id".utf8)
    public private(set) var events: [MacOSInstallEvent] = []
    public init() {}

    public func install(ipsw: URL?, machineDirectory: URL, imageDirectory: URL, resources: VMResources, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> MacOSPreparedGuest {
        _ = ipsw
        _ = imageDirectory
        let steps = [
            MacOSInstallEvent(phase: "download", fraction: 0),
            MacOSInstallEvent(phase: "download", fraction: 1),
            MacOSInstallEvent(phase: "install", fraction: 0.5),
            MacOSInstallEvent(phase: "install", fraction: 1),
        ]
        for step in steps {
            events.append(step)
            progress(step)
        }
        try FileManager.default.createDirectory(at: machineDirectory, withIntermediateDirectories: true)
        try Data("macos-disk".utf8).write(to: machineDirectory.appendingPathComponent(MacOSVMBundle.diskName))
        try Data("macos-aux".utf8).write(to: machineDirectory.appendingPathComponent(MacOSVMBundle.auxiliaryName))
        try MacOSVMBundle.savePlatform(hardware: hardware, identifier: identifier, directory: machineDirectory)
        return MacOSPreparedGuest(hardwareModel: hardware, machineIdentifier: identifier, cpu: resources.cpu, memoryMib: resources.memoryMib, buildVersion: "mock")
    }
}

public final class SiliconRequiredInstaller: MacOSGuestInstaller {
    public init() {}
    public func install(ipsw: URL?, machineDirectory: URL, imageDirectory: URL, resources: VMResources, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> MacOSPreparedGuest {
        _ = ipsw
        _ = machineDirectory
        _ = imageDirectory
        _ = resources
        _ = progress
        throw VMError.unavailable("The sandbox Mac needs a Mac with Apple silicon.")
    }
}

/// Fail-closed rules shared by the daemon and the app. A tainted run cannot mount a host folder.
/// Pixel actions stay on the guest; this VM has no shell and no browser launcher.
public enum MacOSVMPolicy {
    public static let taintedShare = "a tainted run cannot mount a host folder into the VM"
    public static let ephemeralShare = "an ephemeral VM cannot mount a host folder"
    public static let noShell = "the macOS desktop VM has no shell, so Heron will not run this on the host"
    public static let noBrowser = "the macOS desktop VM has no browser launcher, so Heron will not touch the host"
    public static let needsSilicon = "The sandbox Mac needs a Mac with Apple silicon."

    public static func refusal(op: String, kind: String, tainted: Bool, shareCount: Int, guiAction: String?) -> String? {
        if kind == VMBackendKind.macOSDesktop.rawValue && op == "exec" {
            return noShell
        }
        if kind == VMBackendKind.macOSDesktop.rawValue && op == "gui" && guiAction == "launch_browser" {
            return noBrowser
        }
        if op == "spawn_ephemeral" && shareCount > 0 {
            return ephemeralShare
        }
        if tainted && shareCount > 0 && (op == "create" || op == "shares" || op == "spawn_ephemeral") {
            return taintedShare
        }
        return nil
    }
}

/// Guest pixels are top-left. The view's coordinates are bottom-left.
public enum GuestPointer {
    public static func viewPoint(x: Int, y: Int, width: Int, height: Int) throws -> (x: Int, y: Int) {
        guard width > 0, height > 0, (0..<width).contains(x), (0..<height).contains(y) else {
            throw VMError.rejected("that point is outside the guest display")
        }
        return (x, height - 1 - y)
    }
}

public struct GuestKeystroke: Equatable, Sendable {
    public var characters: String
    public var keyCode: UInt16
    public var command: Bool
    public var option: Bool
    public var control: Bool
    public var shift: Bool
}

public enum GuestKeyParser {
    public static func parse(_ raw: String) throws -> GuestKeystroke {
        if raw == "+" || raw == "-" {
            return GuestKeystroke(characters: raw, keyCode: raw == "-" ? 27 : 24, command: false, option: false, control: false, shift: raw == "+")
        }
        let parts = raw.split { $0 == "-" || $0 == "+" }.map { $0.lowercased() }
        guard let key = parts.last, !key.isEmpty else { throw VMError.rejected("that key is not allowed") }
        var command = false
        var option = false
        var control = false
        var shift = false
        for modifier in parts.dropLast() {
            switch modifier {
            case "command", "cmd", "meta", "super": command = true
            case "option", "opt", "alt": option = true
            case "control", "ctrl": control = true
            case "shift": shift = true
            default: throw VMError.rejected("that key is not allowed")
            }
        }
        let mapped = try map(key)
        return GuestKeystroke(characters: mapped.characters, keyCode: mapped.code, command: command, option: option, control: control, shift: shift || mapped.shift)
    }

    /// Keys of a US keyboard, as typed without and with Shift.
    private static let symbols: [(plain: Character, shifted: Character, code: UInt16)] = [
        ("1", "!", 18), ("2", "@", 19), ("3", "#", 20), ("4", "$", 21), ("5", "%", 23), ("6", "^", 22), ("7", "&", 26), ("8", "*", 28),
        ("9", "(", 25), ("0", ")", 29), ("-", "_", 27), ("=", "+", 24), ("[", "{", 33), ("]", "}", 30), ("\\", "|", 42),
        (";", ":", 41), ("'", "\"", 39), (",", "<", 43), (".", ">", 47), ("/", "?", 44), ("`", "~", 50),
    ]

    /// The key that types one character on a US keyboard. A character without one is refused, not swapped for another key.
    public static func character(_ character: Character) throws -> GuestKeystroke {
        func key(_ code: UInt16, shift: Bool = false, characters: String? = nil) -> GuestKeystroke {
            GuestKeystroke(characters: characters ?? String(character), keyCode: code, command: false, option: false, control: false, shift: shift)
        }
        switch character {
        case "\n", "\r", "\r\n": return key(36, characters: "\r")
        case "\t": return key(48)
        case " ": return key(49)
        default: break
        }
        if let symbol = symbols.first(where: { $0.plain == character || $0.shifted == character }) {
            return key(symbol.code, shift: symbol.shifted == character)
        }
        guard character.isASCII, character.isLetter else {
            throw VMError.rejected("“\(character)” isn't on the VM's US keyboard, so nothing was typed")
        }
        return key(try map(character.lowercased()).code, shift: character.isUppercase)
    }

    private static func map(_ key: String) throws -> (characters: String, code: UInt16, shift: Bool) {
        let letters: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
            "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        ]
        let digits: [Character: UInt16] = [
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        ]
        if key.count == 1, let ch = key.first, let code = letters[ch] {
            return (key, code, false)
        }
        if key.count == 1, let ch = key.first, let code = digits[ch] {
            return (key, code, false)
        }
        switch key {
        case "return", "enter", "kp_enter": return ("\r", 36, false)
        case "tab": return ("\t", 48, false)
        case "space": return (" ", 49, false)
        case "delete", "backspace": return ("", 51, false)
        case "escape", "esc": return ("", 53, false)
        case "left": return ("", 123, false)
        case "right": return ("", 124, false)
        case "down": return ("", 125, false)
        case "up": return ("", 126, false)
        default: throw VMError.rejected("that key is not allowed")
        }
    }
}

@MainActor
public protocol MacOSGuestDisplay: AnyObject {
    var displayWidth: Int { get }
    var displayHeight: Int { get }
    func screenshotPNG() throws -> Data
    func click(x: Int, y: Int, count: Int) throws
    func scroll(dx: Int, dy: Int) throws
    func typeText(_ text: String) throws
    func pressKey(_ key: String) throws
}

/// Sends a `GuiAction` to a guest display. It never posts a host pointer or key event.
public enum MacOSGuestBridge {
    @MainActor
    public static func perform(_ action: GuiAction, on display: any MacOSGuestDisplay) throws -> VMGuiResult {
        try action.validate()
        switch action.action {
        case "screenshot":
            let png = try display.screenshotPNG()
            return VMGuiResult(message: "screenshot ok", pngBase64: png.base64EncodedString())
        case "click":
            try display.click(x: action.x, y: action.y, count: 1)
            return VMGuiResult(message: "click ok", pngBase64: "")
        case "double_click":
            try display.click(x: action.x, y: action.y, count: 2)
            return VMGuiResult(message: "double click ok", pngBase64: "")
        case "scroll":
            try display.scroll(dx: action.dx, dy: action.dy)
            return VMGuiResult(message: "scroll ok", pngBase64: "")
        case "type_text":
            try display.typeText(action.text)
            return VMGuiResult(message: "type ok", pngBase64: "")
        case "key_press":
            try display.pressKey(action.key)
            return VMGuiResult(message: "key ok", pngBase64: "")
        case "launch_browser":
            throw VMError.rejected(MacOSVMPolicy.noBrowser)
        default:
            throw VMError.rejected("unknown gui action")
        }
    }
}

@MainActor
public final class MockGuestDisplay: MacOSGuestDisplay {
    public let displayWidth: Int
    public let displayHeight: Int
    public private(set) var clicks: [(Int, Int, Int)] = []
    public private(set) var scrolls: [(Int, Int)] = []
    public private(set) var typed: [String] = []
    public private(set) var keys: [String] = []
    public private(set) var shots = 0
    public init(width: Int = MacOSVMPlanner.displayWidth, height: Int = MacOSVMPlanner.displayHeight) {
        displayWidth = width
        displayHeight = height
    }
    public func screenshotPNG() throws -> Data {
        shots += 1
        return Data("png".utf8)
    }
    public func click(x: Int, y: Int, count: Int) throws {
        _ = try GuestPointer.viewPoint(x: x, y: y, width: displayWidth, height: displayHeight)
        clicks.append((x, y, count))
    }
    public func scroll(dx: Int, dy: Int) throws { scrolls.append((dx, dy)) }
    public func typeText(_ text: String) throws { typed.append(text) }
    public func pressKey(_ key: String) throws {
        _ = try GuestKeyParser.parse(key)
        keys.append(key)
    }
}
