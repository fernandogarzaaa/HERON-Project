#if os(iOS)
import HeronAvatar
import HeronGlance
import HeronPlaces
import SwiftUI
import VisionKit

/// The first screen: scan the code on the computer, paste it, or look around without one.
struct PairView: View {
    let model: PhoneModel
    @State private var world: LakeWorld?
    @State private var touring = false
    @State private var tall: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var still
    private let sky = LakeSky.now

    var body: some View {
        ZStack(alignment: .bottom) {
            LakeStage(world: world, sky: sky, place: HeronPlace(), still: still) { if $0 != nil { world?.greet("heron") } }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
            ViewThatFits(in: .vertical) {
                welcome.fixedSize(horizontal: false, vertical: true)
                ScrollView { welcome }
            }
            .background(Look.window, in: .rect(topLeadingRadius: 28, topTrailingRadius: 28))
            .background(alignment: .bottom) { Look.window.frame(height: 60).offset(y: 60) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { world?.look(at: "heron", free: max(160, $0)) }
        }
        .foregroundStyle(Look.ink)
        .preferredColorScheme(sky.isDark ? .dark : .light)
        .task {
            guard world == nil else { return }
            let sky = self.sky, built = await LakeScenery.made(HeronPlace(), hour: sky.rawValue)
            guard world == nil else { return }
            let made = LakeWorld(heron: AgentLook(), sky: sky, made: built, soon: true)
            made.look(at: "heron", free: max(160, tall * 0.45))
            world = made
        }
        .modifier(Around(model: model))
        .sheet(isPresented: $touring) {
            NavigationStack { PhoneFeatureTourView(model: model) { _ in EmptyView() } }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hello, I'm Heron.").font(Look.title)
            Text("I live on your computer. Pair this phone with it, and you can give me jobs, call me and answer my questions from anywhere.")
            Text("Get \(AppName.text) on your computer first. Then open Settings there, then Phone, and choose Pair a phone.").font(.subheadline).foregroundStyle(Look.ink2)
            if let problem = model.problem { Text(problem).font(.subheadline).foregroundStyle(Look.danger) }
            PairButtons(model: model)
            Button("Look around first") { model.choose(PhoneModel.demoID) }.buttonStyle(WideButton(quiet: true))
            SideBySide {
                Button("Feature tour") { touring = true }
                    .font(.footnote.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("phone.welcome.tour")
                Link("Privacy policy", destination: Web.privacy).font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(24)
    }
}

/// The phone has computers, or may have, and can't read them yet. Pairing here would be the wrong way out.
struct UnreadView: View {
    let model: PhoneModel
    let why: String

    var body: some View {
        // Scrolls, so at the largest text sizes every line stays readable instead of ending in "…".
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your computers can't be read yet").font(Look.title)
                Text("They are still saved on this phone. This can happen just after the phone starts.")
                Text(why).font(.subheadline).foregroundStyle(Look.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            Button("Try again") { model.resume() }.buttonStyle(WideButton())
                .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(Look.ink)
        .background(Look.window)
    }
}

/// Asks before this phone gives itself to a computer, whichever way the code came in. Nil when there is nothing to ask.
struct PairQuestion: ViewModifier {
    let model: PhoneModel
    @Binding var offered: PairLink?
    var done: () -> Void = {}

    func body(content: Content) -> some View {
        content.confirmationDialog("Pair with this computer?", isPresented: Binding { offered != nil } set: { if !$0 { offered = nil } }, titleVisibility: .visible, presenting: offered) { link in
            Button("Pair") {
                Task {
                    do {
                        try await model.pair(link, phoneName: UIDevice.current.name)
                        done()
                    } catch { model.problem = PhoneModel.describe(error) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(words($0)) }
    }

    private func words(_ link: PairLink) -> String {
        var out = ["Only go on if you just showed this code on your own computer."]
        let far = link.farHosts
        out.append(far.isEmpty ? "It is on your own network, at \(link.hosts[0])." : "It is outside your own network, at \(far.joined(separator: ", ")).")
        if !model.isDemo, let id = model.chosen, let now = model.computers.first(where: { $0.id == id }), now.fingerprint != link.fingerprint {
            out.append("This adds another computer and shows it. \(model.label(now)) stays paired.")
        }
        return out.joined(separator: "\n\n")
    }
}

/// Scan or paste the code from the computer.
struct PairButtons: View {
    let model: PhoneModel
    var done: () -> Void = {}
    @State private var scans = false
    @State private var offered: PairLink?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 10) {
            Button { scans = true } label: { Label("Scan the code", systemImage: "qrcode.viewfinder") }.buttonStyle(WideButton())
            // For a phone without a free camera, and for the simulator.
            PasteButton(payloadType: String.self) { if let text = $0.first { read(text) } }
                .buttonBorderShape(.roundedRectangle(radius: 14)).tint(Look.ink2)
            if let problem { Text(problem).font(.footnote).foregroundStyle(Look.danger).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .modifier(PairQuestion(model: model, offered: $offered, done: done))
        // The question can only come up once the camera is gone.
        .sheet(isPresented: $scans, onDismiss: {
            offered = scanned
            scanned = nil
        }) {
            ScanView { text in
                scanned = PairLink(text)
                scans = false
            }
        }
    }

    @State private var scanned: PairLink?

    private func read(_ text: String) {
        offered = PairLink(text)
        problem = offered == nil ? "That is not a pairing code. On your computer, open \(AppName.text), then Settings, then Phone." : nil
    }
}

/// The camera, looking for a Heron code.
struct ScanView: View {
    let found: (String) -> Void
    @State private var isClosed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable, !isClosed {
                    Scanner(found: found) { isClosed = true }.ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("The camera can't be used", systemImage: "camera", description: Text("Allow \(AppName.text) to use the camera in Settings, or copy the code on your computer and paste it here."))
                }
            }
            .navigationTitle("Scan the code").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    struct Scanner: UIViewControllerRepresentable {
        let found: (String) -> Void
        /// The owner said no to the camera, or something else has it.
        let closed: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(found, closed) }

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
            scanner.delegate = context.coordinator
            try? scanner.startScanning()
            return scanner
        }

        func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

        static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

        @MainActor
        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            private var found: ((String) -> Void)?
            private let closed: () -> Void
            init(_ found: @escaping (String) -> Void, _ closed: @escaping () -> Void) { (self.found, self.closed) = (found, closed) }

            func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { closed() }

            func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
                for case .barcode(let code) in addedItems {
                    // Another code in view is passed over, and the right one is reported once.
                    if let text = code.payloadStringValue, PairLink(text) != nil, let tell = found {
                        found = nil
                        tell(text)
                    }
                }
            }
        }
    }
}
#endif
