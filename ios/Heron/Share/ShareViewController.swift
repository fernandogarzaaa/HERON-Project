import HeronPhone
import SwiftUI
import UIKit

/// Heron in the share sheet of other apps.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let sheet = UIHostingController(rootView: ShareView(items: items) { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) })
        addChild(sheet)
        sheet.view.frame = view.bounds
        sheet.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(sheet.view)
        sheet.didMove(toParent: self)
    }
}
