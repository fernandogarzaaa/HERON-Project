import CoreGraphics
import Foundation

/// A desktop made of recorded trees, for tests. It records every call, so a test can prove what
/// the driver did and, as importantly, what it never did (no posted click, no activation).
public final class FakeDesktop: Desktop, @unchecked Sendable {
    public enum Call: Equatable, Sendable {
        case perform(AXAction, Int, String)
        case insertText(String, Int, String)
        case scroll(Int, String, ScrollDirection, Int)
        case open(String, activate: Bool)
        case postClick(CGPoint, right: Bool)
        case postKey(String, String)
        case moveWindow(String, CGRect)
    }

    public var trees: [String: ElementTree]
    public var apps: [String: AppInfo]
    public var running: Set<String>
    public var front: String?
    public var secureInput = false
    /// What `secondsSinceUserInput` answers; a large number means the owner hasn't touched anything.
    public var idleSeconds: TimeInterval = 10_000
    public var hit: DesktopHit?
    /// What `processID` answers, per bundle ID.
    public var pids: [String: Int32] = [:]
    /// Two side-by-side displays, as in the dedicated-display tests.
    public var displays: [CGRect] = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
    public var pasteboard: String?
    /// Runs after each recorded call, so a test can change the window in reply.
    public var afterCall: ((Call) -> Void)?
    public private(set) var calls: [Call] = []

    public init(trees: [String: ElementTree] = [:], apps: [String: AppInfo] = [:], front: String? = nil) {
        self.trees = trees
        self.apps = apps
        self.front = front
        running = Set(trees.keys)
    }

    /// A desktop holding one recorded tree.
    public convenience init(_ tree: ElementTree, category: String? = nil) {
        self.init(trees: [tree.bundleID: tree], apps: [tree.bundleID: AppInfo(name: tree.app, category: category)], front: tree.bundleID)
    }

    /// Loads a fixture file of `ElementTree` JSON.
    public static func tree(json: Data) throws -> ElementTree {
        try JSONDecoder().decode(ElementTree.self, from: json)
    }

    private func record(_ call: Call) {
        calls.append(call)
        afterCall?(call)
    }

    /// Whether the driver did anything that moves the owner's pointer or uses the keyboard.
    public var postedInput: Bool {
        calls.contains { if case .postClick = $0 { return true }; if case .postKey = $0 { return true }; return false }
    }

    public func frontmostBundleID() -> String? { front }
    public func appInfo(bundleID: String) -> AppInfo? { apps[bundleID] }
    public func isRunning(bundleID: String) -> Bool { running.contains(bundleID) }
    public func observe(bundleID: String) -> ElementTree? { trees[bundleID] }

    public func perform(_ action: AXAction, element: Int, bundleID: String) -> Bool {
        record(.perform(action, element, bundleID))
        return trees[bundleID]?.element(element)?.actions.contains(action.rawValue) ?? false
    }

    public func insertText(_ text: String, element: Int, bundleID: String) -> Bool {
        record(.insertText(text, element, bundleID))
        guard let i = trees[bundleID]?.elements.firstIndex(where: { $0.n == element }) else { return false }
        trees[bundleID]?.elements[i].value += text
        return true
    }

    public func scroll(element: Int, bundleID: String, direction: ScrollDirection, amount: Int) -> Bool {
        record(.scroll(element, bundleID, direction, amount))
        return true
    }

    public func open(bundleID: String, activate: Bool) -> Bool {
        record(.open(bundleID, activate: activate))
        running.insert(bundleID)
        if activate { front = bundleID }
        return trees[bundleID] != nil
    }

    public func hitTest(_ point: CGPoint) -> DesktopHit? { hit }
    public func processID(bundleID: String) -> Int32? { pids[bundleID] }
    public func displayBounds() -> [CGRect] { displays }
    public func pasteboardText() -> String? { pasteboard }

    public func postClick(at point: CGPoint, right: Bool) -> Bool {
        record(.postClick(point, right: right))
        return true
    }

    public func postKey(_ chord: KeyChord, bundleID: String) -> Bool {
        record(.postKey(chord.description, bundleID))
        return true
    }

    public func secureInputOn() -> Bool { secureInput }
    public func secondsSinceUserInput() -> TimeInterval { idleSeconds }

    public func moveWindow(bundleID: String, to frame: CGRect) -> Bool {
        record(.moveWindow(bundleID, frame))
        guard var tree = trees[bundleID] else { return false }
        let dx = frame.minX - tree.windowFrame.minX
        let dy = frame.minY - tree.windowFrame.minY
        tree.windowFrame = frame
        // The window's elements move with it.
        for i in tree.elements.indices {
            tree.elements[i].frame.origin.x += dx
            tree.elements[i].frame.origin.y += dy
        }
        trees[bundleID] = tree
        return true
    }
}
