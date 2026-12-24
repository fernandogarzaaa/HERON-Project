#if os(iOS)
import SwiftUI
import VisionKit

/// The first screen: scan the code on the computer, paste it, or look around without one.
struct PairView: View {
    let model: PhoneModel
    @State private var scans = false

    var body: some View {
        VStack(spacing: 0) {
            LakeView(waiting: false).frame(height: 300).ignoresSafeArea(edges: .top)
            VStack(alignment: .leading, spacing: 14) {
                Text("Hello, I'm Heron.").font(Look.title)
                Text("I work on your computer. Pair this phone with it, and you can talk to me and give me things to do from anywhere.")
                Text("On your computer, open Heron, then Settings, then Phone, and choose Pair a phone.").foregroundStyle(Look.ink2)
                Spacer(minLength: 0)
                PairButtons(model: model, scans: $scans)
                Button("Look around first") { model.choose(PhoneModel.demoID) }.buttonStyle(WideButton(quiet: true))
            }
            .padding(24)
        }
        .foregroundStyle(Look.ink)
        .background(Look.window)
    }
}

/// Scan or paste the code from the computer.
struct PairButtons: View {
    let model: PhoneModel
    @Binding var scans: Bool
    @State private var pairing = false
    @State private var problem: String?
    var done: () -> Void = {}

    var body: some View {
        VStack(spacing: 10) {
            Button { scans = true } label: { Label(pairing ? "Pairing" : "Scan the code", systemImage: "qrcode.viewfinder") }
                .buttonStyle(WideButton())
            // For a phone without a free camera, and for the simulator.
            PasteButton(payloadType: String.self) { if let text = $0.first { pair(text) } }
                .buttonBorderShape(.roundedRectangle(radius: 14)).tint(Look.ink2)
            if let problem { Text(problem).font(.footnote).foregroundStyle(Look.danger).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .disabled(pairing)
        .sheet(isPresented: $scans) {
            ScanView { text in
                scans = false
                pair(text)
            }
        }
    }

    private func pair(_ text: String) {
        guard let link = PairLink(text) else {
            problem = "That is not a pairing code from Heron. On your computer, open Heron, then Settings, then Phone."
            return
        }
        (pairing, problem) = (true, nil)
        Task {
            do {
                try await model.pair(link, phoneName: UIDevice.current.name)
                done()
            } catch { problem = PhoneModel.describe(error) }
            pairing = false
        }
    }
}

/// The camera, looking for a Heron code.
struct ScanView: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Scanner(found: found).ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("The camera can't be used", systemImage: "camera", description: Text("Allow Heron to use the camera in Settings, or copy the code on your computer and paste it here."))
                }
            }
            .navigationTitle("Scan the code").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    struct Scanner: UIViewControllerRepresentable {
        let found: (String) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(found) }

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
            init(_ found: @escaping (String) -> Void) { self.found = found }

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

/// The paired computers: switch, add and forget.
struct ComputersView: View {
    let model: PhoneModel
    @State private var scans = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.computers) { computer in
                        row(computer.id, computer.name, computer.hosts.first ?? "")
                            .swipeActions { Button("Forget", role: .destructive) { model.forget(computer.id) } }
                    }
                    row(PhoneModel.demoID, "Demo computer", "Made up, to look around")
                } footer: {
                    Text("Forgetting a computer removes its key from this phone. If you lose this phone, remove it on the computer: Settings, then Phone.")
                }
                Section("Another computer") {
                    PairButtons(model: model, scans: $scans) { dismiss() }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle("Computers").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func row(_ id: String, _ name: String, _ more: String) -> some View {
        Button {
            if model.chosen != id { model.choose(id) }
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(name).foregroundStyle(Look.ink)
                    Text(more).font(.footnote).foregroundStyle(Look.ink2)
                }
                Spacer()
                if model.chosen == id { Image(systemName: "checkmark").foregroundStyle(Look.accent) }
            }
        }
        .accessibilityAddTraits(model.chosen == id ? .isSelected : [])
    }
}
#endif
