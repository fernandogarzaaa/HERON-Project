import CoreGraphics
import Foundation

/// The desktop seam (heron-computer-use.md §4.1, heron-copilot-display.md §2).
///
/// `SystemDesktop` (the Heron app target) is the real one: Accessibility reads and actions,
/// `NSWorkspace` for apps. `FakeDesktop` plays back recorded trees for tests. The test targets
/// link only HeronCore and HeronUI, so no test can create a `SystemDesktop` and CI never posts
/// real input or reads the real screen.
///
/// Co-pilot rule: the default actions (`perform`, `insertText`, `scroll`) never move the
/// owner's pointer and never take keyboard focus. The `post…` calls do, and the driver only
/// reaches them after a step card.
///
/// Sendable: the driver actor holds it and calls it from its own executor. Implementations
/// guard their own state (a lock, or none to guard).
public protocol Desktop: AnyObject, Sendable {
    /// The bundle ID of the app the owner has in front.
    func frontmostBundleID() -> String?
    /// The app's display name and `LSApplicationCategoryType`, when it is installed.
    func appInfo(bundleID: String) -> AppInfo?
    /// Whether the app is running.
    func isRunning(bundleID: String) -> Bool
    /// Reads the app's front window. Element numbers stay valid until the next `observe` of that app.
    func observe(bundleID: String) -> ElementTree?
    /// An Accessibility action on an element of the app's last observation.
    func perform(_ action: AXAction, element: Int, bundleID: String) -> Bool
    /// Types without taking focus: `AXSelectedText` at the caret, else appends through `AXValue`.
    /// The desktop reads the value back and answers false when the text didn't take.
    func insertText(_ text: String, element: Int, bundleID: String) -> Bool
    /// Scrolls the element's scroll area through its scroll bar's `AXIncrement`/`AXDecrement`.
    func scroll(element: Int, bundleID: String, direction: ScrollDirection, amount: Int) -> Bool
    /// Opens the app. `activate: false` launches or reveals it without bringing it to the front.
    func open(bundleID: String, activate: Bool) -> Bool
    /// The element at a global point (top-left origin) and the app that owns it, for the hit
    /// test before a posted click.
    func hitTest(_ point: CGPoint) -> DesktopHit?
    /// The pid of the running app with this bundle ID, nil when unknown or not running.
    func processID(bundleID: String) -> Int32?
    /// The active displays' bounds, global with a top-left origin.
    func displayBounds() -> [CGRect]
    /// The clipboard's text, for the typing rules before a paste. It never leaves the driver.
    func pasteboardText() -> String?
    /// Posted input. It moves the system pointer or goes through the keyboard: fallback only.
    func postClick(at point: CGPoint, right: Bool) -> Bool
    func postKey(_ chord: KeyChord, bundleID: String) -> Bool
    /// macOS Secure Input (a password field somewhere has focus).
    func secureInputOn() -> Bool
    /// Seconds since the owner's last physical mouse or keyboard input.
    func secondsSinceUserInput() -> TimeInterval
    /// Moves and sizes the app's front window through `AXPosition`/`AXSize` (global, top-left
    /// origin). It does not raise or focus the window.
    func moveWindow(bundleID: String, to frame: CGRect) -> Bool
}

/// The Accessibility actions the driver uses.
public enum AXAction: String, Sendable, Equatable {
    case press = "AXPress"
    case showMenu = "AXShowMenu"
    case confirm = "AXConfirm"
    case cancel = "AXCancel"
    case raise = "AXRaise"
}

public enum ScrollDirection: String, Sendable, Equatable, Codable {
    case up, down, left, right
}

public struct AppInfo: Sendable, Equatable {
    public var name: String
    public var category: String?

    public init(name: String, category: String? = nil) {
        self.name = name
        self.category = category
    }
}

/// One element as Accessibility reports it.
public struct ElementInfo: Sendable, Equatable, Codable {
    public var n: Int
    public var role: String
    public var subrole: String
    public var label: String
    public var identifier: String
    public var description: String
    public var value: String
    /// Global, top-left origin, in points.
    public var frame: CGRect
    public var actions: [String]
    public var focused: Bool
    public var onScreen: Bool
    /// Inside an open or save panel.
    public var inFilePanel: Bool
    /// Inside a sheet or a dialog.
    public var inDialog: Bool
    /// An item of the Services submenu.
    public var inServicesMenu: Bool
    /// Indexes of ancestors (for keeping the focused element's parents in a capped list).
    public var parent: Int?

    public init(n: Int, role: String, subrole: String = "", label: String = "", identifier: String = "", description: String = "",
                value: String = "", frame: CGRect = .zero, actions: [String] = [], focused: Bool = false, onScreen: Bool = true,
                inFilePanel: Bool = false, inDialog: Bool = false, inServicesMenu: Bool = false, parent: Int? = nil) {
        self.n = n
        self.role = role
        self.subrole = subrole
        self.label = label
        self.identifier = identifier
        self.description = description
        self.value = value
        self.frame = frame
        self.actions = actions
        self.focused = focused
        self.onScreen = onScreen
        self.inFilePanel = inFilePanel
        self.inDialog = inDialog
        self.inServicesMenu = inServicesMenu
        self.parent = parent
    }

    enum CodingKeys: String, CodingKey {
        case n, role, subrole, label, identifier, description, value, frame, actions, focused
        case onScreen = "on_screen", inFilePanel = "in_file_panel", inDialog = "in_dialog", inServicesMenu = "in_services_menu", parent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = try c.decode(Int.self, forKey: .n)
        role = try c.decode(String.self, forKey: .role)
        subrole = try c.decodeIfPresent(String.self, forKey: .subrole) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        let f = try c.decodeIfPresent([Double].self, forKey: .frame) ?? [0, 0, 0, 0]
        frame = f.count == 4 ? CGRect(x: f[0], y: f[1], width: f[2], height: f[3]) : .zero
        actions = try c.decodeIfPresent([String].self, forKey: .actions) ?? []
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        onScreen = try c.decodeIfPresent(Bool.self, forKey: .onScreen) ?? true
        inFilePanel = try c.decodeIfPresent(Bool.self, forKey: .inFilePanel) ?? false
        inDialog = try c.decodeIfPresent(Bool.self, forKey: .inDialog) ?? false
        inServicesMenu = try c.decodeIfPresent(Bool.self, forKey: .inServicesMenu) ?? false
        parent = try c.decodeIfPresent(Int.self, forKey: .parent)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(n, forKey: .n)
        try c.encode(role, forKey: .role)
        try c.encode(subrole, forKey: .subrole)
        try c.encode(label, forKey: .label)
        try c.encode(identifier, forKey: .identifier)
        try c.encode(description, forKey: .description)
        try c.encode(value, forKey: .value)
        try c.encode([frame.minX, frame.minY, frame.width, frame.height], forKey: .frame)
        try c.encode(actions, forKey: .actions)
        try c.encode(focused, forKey: .focused)
        try c.encode(onScreen, forKey: .onScreen)
        try c.encode(inFilePanel, forKey: .inFilePanel)
        try c.encode(inDialog, forKey: .inDialog)
        try c.encode(inServicesMenu, forKey: .inServicesMenu)
        try c.encodeIfPresent(parent, forKey: .parent)
    }

    /// Centre of the element, global top-left coordinates.
    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    /// Every name the element goes by, for the word lists.
    public var names: String { [label, description, identifier].filter { !$0.isEmpty }.joined(separator: " ") }
}

/// What a hit test found: the element and the bundle ID of the process that owns it.
public struct DesktopHit: Sendable, Equatable {
    public var element: ElementInfo
    /// Nil when the owner can't be told; the driver then refuses to click.
    public var bundleID: String?
    /// The owner's process; nil when it can't be told. Two processes can share a bundle ID.
    public var pid: Int32?

    public init(element: ElementInfo, bundleID: String?, pid: Int32? = nil) {
        self.element = element
        self.bundleID = bundleID
        self.pid = pid
    }
}

/// The front window of one app, as read.
public struct ElementTree: Sendable, Equatable, Codable {
    public var app: String
    public var bundleID: String
    public var window: String
    public var windowCount: Int
    /// The window's frame, global top-left origin.
    public var windowFrame: CGRect
    public var elements: [ElementInfo]

    public init(app: String, bundleID: String, window: String, windowCount: Int = 1, windowFrame: CGRect = .zero, elements: [ElementInfo]) {
        self.app = app
        self.bundleID = bundleID
        self.window = window
        self.windowCount = windowCount
        self.windowFrame = windowFrame
        self.elements = elements
    }

    enum CodingKeys: String, CodingKey {
        case app, bundleID = "bundle_id", window, windowCount = "window_count", windowFrame = "window_frame", elements
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decode(String.self, forKey: .app)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        window = try c.decodeIfPresent(String.self, forKey: .window) ?? ""
        windowCount = try c.decodeIfPresent(Int.self, forKey: .windowCount) ?? 1
        let f = try c.decodeIfPresent([Double].self, forKey: .windowFrame) ?? [0, 0, 0, 0]
        windowFrame = f.count == 4 ? CGRect(x: f[0], y: f[1], width: f[2], height: f[3]) : .zero
        elements = try c.decodeIfPresent([ElementInfo].self, forKey: .elements) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(app, forKey: .app)
        try c.encode(bundleID, forKey: .bundleID)
        try c.encode(window, forKey: .window)
        try c.encode(windowCount, forKey: .windowCount)
        try c.encode([windowFrame.minX, windowFrame.minY, windowFrame.width, windowFrame.height], forKey: .windowFrame)
        try c.encode(elements, forKey: .elements)
    }

    public func element(_ n: Int) -> ElementInfo? { elements.first { $0.n == n } }
    public var focused: ElementInfo? { elements.first { $0.focused } }
}

public extension Desktop {
    func processID(bundleID: String) -> Int32? { nil }
}
