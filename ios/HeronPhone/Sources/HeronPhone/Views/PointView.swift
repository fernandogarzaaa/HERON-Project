#if os(iOS)
import AVFoundation
import PhotosUI
import SwiftUI

/// Point and ask: a picture of a bill, a letter or an error, and what to do about it.
struct PointView: View {
    let model: PhoneModel
    let agent: String
    /// The computer has it.
    let sent: () -> Void
    @State private var things: [SharedThing] = []
    @State private var reading = false
    @State private var note = ""
    @State private var problem: String?
    @State private var picked: PhotosPickerItem?
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if things.isEmpty { camera } else { compose }
            }
            .background(Look.window)
            .foregroundStyle(Look.ink)
            .navigationTitle(things.isEmpty ? "Point at something" : "Ask \(model.name(of: agent))").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The camera brings a button of its own to close it.
                ToolbarItem(placement: .cancellationAction) { if !showsCamera { Button("Cancel") { dismiss() } } }
                // The owner picks one picture. The app sees no others, and needs no permission for it.
                ToolbarItem(placement: .primaryAction) {
                    PhotosPicker(selection: $picked, matching: .images) { Image(systemName: "photo.on.rectangle") }.accessibilityLabel("Choose a photo")
                }
            }
        }
        .modifier(Around(model: model))
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            reading = true
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    (reading, problem) = (false, "This photo could not be opened. Try another one.")
                    return
                }
                await take(data)
            }
        }
    }

    // MARK: The camera

    private var canPoint: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) && ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) }
    private var showsCamera: Bool { things.isEmpty && !reading && canPoint }

    @ViewBuilder
    private var camera: some View {
        if reading {
            ProgressView("Reading the picture").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !canPoint {
            ContentUnavailableView("The camera can't be used", systemImage: "camera", description: Text(problem ?? "Allow \(AppName.text) to use the camera in Settings, or choose a photo with the button above."))
        } else {
            Camera { image in
                guard let image else { return dismiss() }
                reading = true
                Task {
                    guard let data = image.jpegData(compressionQuality: 0.95) else {
                        (reading, problem) = (false, "The picture could not be read. Try again.")
                        return
                    }
                    await take(data)
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .top) {
                if let problem { Text(problem).font(.subheadline).padding(14).background(Look.window, in: .rect(cornerRadius: 14)).padding(14) }
            }
        }
    }

    private func take(_ data: Data) async {
        defer { reading = false }
        do {
            things = try await Task.detached {
                let picture = try ShareReader.picture(data, name: "Photo")
                // Some models can't see, and small print is read better from words.
                return [picture] + [ShareReader.words(in: picture)].compactMap { $0 }
            }.value
            problem = nil
        } catch { problem = PhoneModel.describe(error) }
    }

    // MARK: The question

    private var compose: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let data = things.first?.data, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 280)
                        .clipShape(.rect(cornerRadius: 18)).accessibilityLabel("The picture")
                }
                AwayNote(model: model)
                Button("Explain it") { ask("Explain this to me in plain words. Tell me what matters and whether I have to do something, and by when.") }.buttonStyle(WideButton()).disabled(isAway)
                Button("Deal with it") { ask("Take care of this for me. Tell me first what it is and what you will do, and ask me before you pay, send or sign anything.") }.buttonStyle(WideButton(quiet: true)).disabled(isAway)
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Or ask something else", text: $note, axis: .vertical)
                        .lineLimit(1...5).focused($typing)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .background(Look.raised, in: .rect(cornerRadius: 22))
                    Button { ask(note) } label: {
                        Image(systemName: "arrow.up").font(.body.weight(.bold)).frame(width: 46, height: 46)
                            .foregroundStyle(empty ? Look.ink2 : Look.onAccent).background(empty ? Look.raised : Look.accent, in: .circle)
                    }
                    .disabled(empty || isAway).accessibilityLabel("Send")
                }
                if model.sending != nil { ProgressView("Sending").frame(maxWidth: .infinity) }
                Button("Take another picture") { things = [] }.fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(model.sending != nil)
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var isAway: Bool { model.status != .awake }
    private var empty: Bool { note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func ask(_ words: String) {
        typing = false
        guard model.status == .awake else { return }
        Task { if await model.give(words, with: things, to: agent) { sent() } }
    }

    /// The system's own camera, with its own retake. Nil when it is closed.
    private struct Camera: UIViewControllerRepresentable {
        let taken: (UIImage?) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(taken) }

        func makeUIViewController(context: Context) -> UIImagePickerController {
            let camera = UIImagePickerController()
            camera.sourceType = .camera
            camera.delegate = context.coordinator
            return camera
        }

        func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}

        @MainActor
        final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
            private let taken: (UIImage?) -> Void
            init(_ taken: @escaping (UIImage?) -> Void) { self.taken = taken }

            func imagePickerController(_ camera: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { taken(info[.originalImage] as? UIImage) }
            func imagePickerControllerDidCancel(_ camera: UIImagePickerController) { taken(nil) }
        }
    }
}
#endif
