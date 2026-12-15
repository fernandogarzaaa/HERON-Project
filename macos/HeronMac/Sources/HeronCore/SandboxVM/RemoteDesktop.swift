import CoreGraphics
import Foundation

/// Driving the sandbox Mac (heron-copilot-display.md §5.3). The host can't read a guest's
/// Accessibility tree, so a guest helper runs a `RemoteDesktopServer` over the guest's own
/// `SystemDesktop`, and the host's driver talks to it through this `RemoteDesktop`. Every check
/// in `DriverBridge` (permit, deny list, classes, step cards, typing rules) runs on the host,
/// against what the guest reports; the guest only executes.
///
/// One JSON object per call, one per answer. `exchange` sends a line and returns the reply line
/// (nil when the guest is gone, which every call treats as failure).
public final class RemoteDesktop: Desktop, @unchecked Sendable {
    /// Called from the driver actor's executor.
    public typealias Exchange = @Sendable (Data) -> Data?
    private let exchange: Exchange

    public init(exchange: @escaping Exchange) {
        self.exchange = exchange
    }

    private func call(_ name: String, _ args: [String: Any] = [:]) -> [String: Any]? {
        var obj = args
        obj["call"] = name
        guard let line = try? JSONSerialization.data(withJSONObject: obj), let reply = exchange(line),
              let answer = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else { return nil }
        return answer
    }

    private func ok(_ name: String, _ args: [String: Any] = [:]) -> Bool { call(name, args)?["ok"] as? Bool ?? false }

    static func rect(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height] }

    public func frontmostBundleID() -> String? { call("frontmost")?["bundle_id"] as? String }

    public func appInfo(bundleID: String) -> AppInfo? {
        guard let a = call("app_info", ["bundle_id": bundleID]), let name = a["name"] as? String else { return nil }
        return AppInfo(name: name, category: a["category"] as? String)
    }

    public func isRunning(bundleID: String) -> Bool { ok("is_running", ["bundle_id": bundleID]) }

    public func observe(bundleID: String) -> ElementTree? {
        guard let a = call("observe", ["bundle_id": bundleID]), let tree = a["tree"],
              let data = try? JSONSerialization.data(withJSONObject: tree) else { return nil }
        return try? JSONDecoder().decode(ElementTree.self, from: data)
    }

    public func perform(_ action: AXAction, element: Int, bundleID: String) -> Bool {
        ok("perform", ["action": action.rawValue, "element": element, "bundle_id": bundleID])
    }

    public func insertText(_ text: String, element: Int, bundleID: String) -> Bool {
        ok("insert_text", ["text": text, "element": element, "bundle_id": bundleID])
    }

    public func scroll(element: Int, bundleID: String, direction: ScrollDirection, amount: Int) -> Bool {
        ok("scroll", ["element": element, "bundle_id": bundleID, "direction": direction.rawValue, "amount": amount])
    }

    public func open(bundleID: String, activate: Bool) -> Bool { ok("open", ["bundle_id": bundleID, "activate": activate]) }

    public func hitTest(_ point: CGPoint) -> ElementInfo? {
        guard let a = call("hit_test", ["x": point.x, "y": point.y]), let e = a["element"],
              let data = try? JSONSerialization.data(withJSONObject: e) else { return nil }
        return try? JSONDecoder().decode(ElementInfo.self, from: data)
    }

    public func postClick(at point: CGPoint, right: Bool) -> Bool { ok("post_click", ["x": point.x, "y": point.y, "right": right]) }

    public func postKey(_ chord: KeyChord, bundleID: String) -> Bool { ok("post_key", ["keys": chord.description, "bundle_id": bundleID]) }

    /// A guest that doesn't answer counts as Secure Input on, so nothing is typed blind.
    public func secureInputOn() -> Bool { call("secure_input")?["on"] as? Bool ?? true }

    /// A guest that doesn't answer counts as the owner having just touched it, so the run pauses.
    public func secondsSinceUserInput() -> TimeInterval { call("idle")?["seconds"] as? Double ?? 0 }

    public func moveWindow(bundleID: String, to frame: CGRect) -> Bool {
        ok("move_window", ["bundle_id": bundleID, "frame": Self.rect(frame)])
    }
}

/// The guest helper's side: answers each line by calling the guest's own desktop.
public final class RemoteDesktopServer: @unchecked Sendable {
    private let desktop: Desktop

    public init(desktop: Desktop) {
        self.desktop = desktop
    }

    private static func json<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    public func handle(_ line: Data) -> Data {
        let a = ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any]) ?? [:]
        let bundle = a["bundle_id"] as? String ?? ""
        let element = a["element"] as? Int ?? -1
        let point = CGPoint(x: a["x"] as? Double ?? 0, y: a["y"] as? Double ?? 0)
        var out: [String: Any] = [:]
        func put(_ key: String, _ value: Any?) { out[key] = value ?? NSNull() }
        switch a["call"] as? String {
        case "frontmost": put("bundle_id", desktop.frontmostBundleID())
        case "app_info":
            if let info = desktop.appInfo(bundleID: bundle) {
                put("name", info.name)
                put("category", info.category)
            }
        case "is_running": put("ok", desktop.isRunning(bundleID: bundle))
        case "observe": put("tree", desktop.observe(bundleID: bundle).flatMap { Self.json($0) })
        case "perform":
            let action = (a["action"] as? String).flatMap(AXAction.init(rawValue:))
            put("ok", action.map { desktop.perform($0, element: element, bundleID: bundle) } ?? false)
        case "insert_text": put("ok", desktop.insertText(a["text"] as? String ?? "", element: element, bundleID: bundle))
        case "scroll":
            let direction = (a["direction"] as? String).flatMap(ScrollDirection.init(rawValue:)) ?? .down
            put("ok", desktop.scroll(element: element, bundleID: bundle, direction: direction, amount: a["amount"] as? Int ?? 1))
        case "open": put("ok", desktop.open(bundleID: bundle, activate: a["activate"] as? Bool ?? false))
        case "hit_test": put("element", desktop.hitTest(point).flatMap { Self.json($0) })
        case "post_click": put("ok", desktop.postClick(at: point, right: a["right"] as? Bool ?? false))
        case "post_key":
            // The guest checks the chord list again; it never trusts the line alone.
            if let chord = KeyChord.parse(a["keys"] as? String ?? ""), KeyChords.allowed(chord) {
                put("ok", desktop.postKey(chord, bundleID: bundle))
            } else {
                put("ok", false)
            }
        case "secure_input": put("on", desktop.secureInputOn())
        case "idle": put("seconds", min(desktop.secondsSinceUserInput(), 1e9)) // JSON has no infinity
        case "move_window":
            let f = a["frame"] as? [Double] ?? []
            put("ok", f.count == 4 ? desktop.moveWindow(bundleID: bundle, to: CGRect(x: f[0], y: f[1], width: f[2], height: f[3])) : false)
        default: put("error", "unknown call")
        }
        return (try? JSONSerialization.data(withJSONObject: out)) ?? Data("{}".utf8)
    }
}
