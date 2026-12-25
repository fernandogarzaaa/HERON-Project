#if os(iOS)
import UIKit

extension UIApplication {
    /// The running app, or nil in the share sheet. That links this code too, has no app of its own, and iOS doesn't let
    /// its code name `shared`. So nothing in this package names it but this.
    @MainActor
    static var running: UIApplication? {
        guard Bundle.main.bundleURL.pathExtension != "appex" else { return nil }
        return UIApplication.value(forKeyPath: "sharedApplication") as? UIApplication
    }
}
#endif
