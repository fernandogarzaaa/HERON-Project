#if os(iOS)
import HeronAvatar
import SwiftUI

/// Dress-Up: the same look lists as Change look, plus a PBR finish for the RealityKit figure.
struct DressUpPanel: View {
    let wardrobe: StageWardrobe
    var onVisitStage = false
    var most: CGFloat = 420
    let tryOn: (StageWardrobe) -> Void
    let keep: (StageWardrobe) -> Void
    @State private var worn: StageWardrobe

    init(wardrobe: StageWardrobe, onVisitStage: Bool = false, most: CGFloat = 420, tryOn: @escaping (StageWardrobe) -> Void, keep: @escaping (StageWardrobe) -> Void) {
        (self.wardrobe, self.onVisitStage, self.most, self.tryOn, self.keep) = (wardrobe, onVisitStage, most, tryOn, keep)
        _worn = State(initialValue: wardrobe)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PanelHead("Dress it up", "Looks stay the same as at the Mac. The finish is how the light hits.")
                    title("Body")
                    chips(AgentLook.bodies, worn.look.body) { next in change { $0.look.body = next } }
                    title("Colour")
                    chips(AgentLook.colors, worn.look.color) { next in change { $0.look.color = next } }
                    title("Outfit")
                    chips(AgentLook.colors, worn.look.outfit) { next in change { $0.look.outfit = next } }
                    title("Hat")
                    chips(AgentLook.hats, worn.look.hat) { next in change { $0.look.hat = next } }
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
                Button("Put back") { wear(wardrobe) }.buttonStyle(WideButton(quiet: true)).disabled(worn == wardrobe)
                Button("Keep") { keep(worn) }.buttonStyle(WideButton())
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
        wear(StageWardrobe.clean(next))
    }

    private func wear(_ next: StageWardrobe) {
        worn = next
        tryOn(next)
    }

    private func chips(_ all: [String], _ on: String, pick: @escaping (String) -> Void) -> some View {
        PanelRow(spacing: 8) {
            ForEach(all, id: \.self) { value in
                Chip(text: value == "none" ? "None" : value.capitalized, isOn: on == value) { pick(value) }
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink2)
    }
}
#endif
