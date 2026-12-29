#if os(iOS)
import Combine
import HeronPractice
import HeronVisit
import SwiftUI
import UIKit

struct PhonePracticeView: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var showingCast = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isDemo {
                    ContentUnavailableView("Pair a computer for Practice", systemImage: "desktopcomputer",
                                           description: Text("The demo has no AI provider or practice history. Pair your Mac in Settings."))
                } else {
                    AwayNote(model: model)
                    if model.status == .connecting, !model.isPracticing {
                        ProgressView("Connecting to your Mac…")
                    } else if let store = model.practice {
                        if store.isVoice, model.practiceUsesPhoneVoice {
                            Label("The character’s voice is unavailable on your Mac. Using this iPhone’s voice.", systemImage: "speaker.wave.2")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal)
                        }
                        PracticeRoomView(store: store, portrait: PracticePartnerStage.portrait(for:)) { person in
                            PracticePartnerStage(wardrobe: StageWardrobe(look: person.look, finish: .matte), still: still || showingCast) {
                                store.mouthLevel
                            }
                        }
                        .id(ObjectIdentifier(store))
                        .onDisappear { store.suspend() }
                    }
                }
            }
            .navigationTitle("Practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PracticeCastButton(look: model.practice?.castPreviewPerson?.look, isPresented: $showingCast)
                        .labelStyle(.iconOnly)
                        .disabled(model.isPracticing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(model.isPracticing)
                }
            }
        }
        .interactiveDismissDisabled(model.isPracticing)
        .onChange(of: model.isPracticing) { if model.isPracticing { showingCast = false } }
        .onChange(of: model.chosen) { dismiss() }
        .modifier(Around(model: model))
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            model.practice?.suspend()
        }
    }
}
#endif
