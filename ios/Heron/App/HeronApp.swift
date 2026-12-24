import HeronPhone
import SwiftUI

@main
struct HeronApp: App {
    @State private var model = PhoneModel()

    var body: some Scene {
        WindowGroup { RootView(model: model) }
    }
}
