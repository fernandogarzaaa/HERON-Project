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
                if !model.isPracticing, model.practice?.shown == nil {
                    PracticeDrillsButton(store: model.status == .awake && model.aiToAllow.isEmpty && !model.isDemo ? model.practice : nil,
                                         owner: model.practiceDeckOwner)
                        .padding(.vertical, 8)
                }
                if model.isDemo {
                    ContentUnavailableView("Pair a computer for live practice", systemImage: "desktopcomputer",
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
                            MeasuredStage(scene: store.isActive && !showingCast ? .practice : nil) { meter in
                                PracticePartnerStage(wardrobe: StageWardrobe(look: person.look, finish: .matte),
                                                     still: still || showingCast,
                                                     onRender: meter.map { clock in { @Sendable in clock.frame() } }) {
                                    store.mouthLevel
                                }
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
        .onChange(of: model.isPracticing) { if model.isPracticing { showingCast = false } }
        .interactiveDismissDisabled(model.isPracticing)
        .onChange(of: model.chosen) { dismiss() }
        .modifier(Around(model: model))
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            model.practice?.suspend()
        }
    }
}
#endif
