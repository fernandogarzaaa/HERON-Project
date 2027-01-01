#if os(iOS)
import HeronAvatar
import SwiftUI

/// Dress-Up: the same look lists as Change look, plus a PBR finish for the RealityKit figure.
struct DressUpPanel: View {
    let wardrobe: StageWardrobe
    let worn: StageWardrobe
    let retry: StageWardrobe?
    let jobs: Int
    let localOnly: Bool
    var onVisitStage = false
    var most: CGFloat = 420
    let saving: Bool
    let tryOn: (StageWardrobe) -> Void
    let keep: (StageWardrobe) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PanelHead("Dress it up", localOnly ? "The finish stays on this phone." : "The finish changes how the light hits.")
                    if let retry {
                        Text("Your computer hasn't confirmed all your changes.").font(.footnote)
                        if retry != worn { Button("Show my changes") { tryOn(retry) } }
                    }
                    title("Body")
                    chips(AgentLook.bodies, worn.look.body) { next in change { $0.look.body = next } }
                    title("Colour")
                    chips(AgentLook.colors, worn.look.color) { next in change { $0.look.color = next } }
                    title("Outfit")
                    chips(AgentLook.colors, worn.look.outfit) { next in change { $0.look.outfit = next } }
                    title("Hat")
                    PanelRow(spacing: 8) {
                        ForEach(Hats.choices(for: "heron", jobs: jobs, saved: wardrobe.look.hat), id: \.id) { hat in
                            Chip(text: [hat.id.capitalized, hat.requirement].compactMap { $0 }.joined(separator: " · "),
                                 isOn: worn.look.hat == hat.id) {
                                change { $0.look.hat = hat.id }
                            }
                            .disabled(hat.requirement != nil)
                        }
                    }
                    title("Glasses")
                    chips(AgentLook.glassesKinds, worn.look.glasses) { next in change { $0.look.glasses = next } }
                    title("Wear")
                    chips(AgentLook.wears, worn.look.wear) { next in change { $0.look.wear = next } }
                    title("Finish")
                    Text(onVisitStage ? "Applies in Mobile Office & outdoor floors" : "Applies in Mobile Office & outdoor floors. The lake keeps the painted look.")
                        .font(.footnote).foregroundStyle(Look.ink2)
                    PanelRow(spacing: 8) {
                        ForEach(PBRFinish.allCases, id: \.self) { finish in
                            Chip(text: finish.title, isOn: worn.finish == finish) { change { $0.finish = finish } }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 20, leading: 16, bottom: 8, trailing: 16))
            }
            .scrollBounceBehavior(.basedOnSize)
            SideBySide {
                Button("Put back") { tryOn(wardrobe) }.buttonStyle(WideButton(quiet: true)).disabled(worn == wardrobe)
                Button(saving ? "Saving…" : worn == retry ? "Try again" : "Keep") { keep(worn) }.buttonStyle(WideButton())
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .safeAreaPadding(.bottom)
            .background(Look.window)
        }
        .frame(maxWidth: .infinity, maxHeight: most, alignment: .top)
    }

    private func change(_ edit: (inout StageWardrobe) -> Void) {
        var next = worn
        edit(&next)
        tryOn(StageWardrobe.clean(next))
    }

    static func values(_ choices: [String], selected: String) -> [String] {
        if choices == AgentLook.colors, AgentLook.hex(selected) != nil { return choices + [selected] }
        return choices
    }

    private func chips(_ all: [String], _ on: String, pick: @escaping (String) -> Void) -> some View {
        PanelRow(spacing: 8) {
            ForEach(Self.values(all, selected: on), id: \.self) { value in
                Chip(text: value.hasPrefix("#") ? value : value.capitalized, isOn: on == value) { pick(value) }
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink2)
    }
}
#endif
