#if os(iOS) || os(macOS)
import HeronAvatar
import HeronText
import SwiftUI

@MainActor
public struct PracticeCastButton: View {
    @Binding private var showing: Bool

    let partner: StudioPartner

    public init(look: AgentLook? = nil, isPresented: Binding<Bool>) {
        _showing = isPresented
        partner = look.flatMap { StudioPartner($0) } ?? .maple
    }

    public var body: some View {
        Button { showing = true } label: {
            Label("Meet the cast", systemImage: "person.3").nativeWords()
        }
        .accessibilityIdentifier("practice.cast")
        .sheet(isPresented: $showing) {
            CastGallery(partner: partner)
                #if os(macOS)
                .frame(minWidth: 610, idealWidth: 780, minHeight: 560, idealHeight: 680)
                #endif
        }
    }
}

@MainActor
struct CastGallery: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: StudioPartner
    @State private var motion = CastMotion.listen
    @State private var paused = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(partner: StudioPartner) {
        _selected = State(initialValue: partner)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { portraits }.fixedSize(horizontal: true, vertical: false)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 12) {
                            portraits
                        }
                    }
                    if let member = CastMember.all.first(where: { $0.id == selected }) {
                        CastScreen(member: member, motion: $motion, paused: $paused)
                            .id(selected)
                    }
                    Text("This silent preview won’t change your partner or use your microphone. Any active call continues.")
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                }
                .padding().frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Meet the cast")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(words: "Done") { dismiss() }
                }
            }
        }
    }

    private var portraits: some View {
        ForEach(CastMember.all) { member in
            Button { selected = member.id } label: {
                VStack(spacing: 6) {
                    if let image = PracticePartnerStage.portrait(for: member.look) {
                        image.resizable().scaledToFill()
                            .frame(width: 55, height: 55).clipShape(Circle())
                            .overlay { Circle().strokeBorder(selected == member.id ? Color.accentColor : .clear, lineWidth: 3) }
                    }
                    Text(member.id.rawValue).font(HeronText.subheadline)
                        .fontWeight(selected == member.id ? .bold : .regular)
                }
                .frame(minWidth: 62, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected == member.id ? .isSelected : [])
        }
    }
}

@MainActor
private struct CastScreen: View {
    let member: CastMember
    @Binding private var motion: CastMotion
    @Binding private var paused: Bool
    @StateObject private var cast: StudioCast
    @State private var visible = false
    @State private var previewMotion = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    init(member: CastMember, motion: Binding<CastMotion>, paused: Binding<Bool>) {
        self.member = member
        _motion = motion
        _paused = paused
        _cast = StateObject(wrappedValue: StudioCast(look: member.look, size: .zero, immediate: false))
    }

    private var motionOff: Bool { reduceMotion && !previewMotion }

    private var playback: Rehearsal.Motion {
        if motionOff { return .rest }
        if paused { return .hold }
        return visible && phase == .active ? .play({ 0 }) : .rest
    }

    private var previewStatus: String {
        switch cast.presentation {
        case .loading: return "Loading…"
        case .fallback: return "Still preview"
        case .ready:
            guard cast.hasFrame else { return "Loading…" }
            if motionOff { return "Motion off" }
            if paused { return "Paused" }
            switch motion {
            case .listen: return "Listening"
            case .speak: return "Speaking"
            case .turn: return "Turning"
            }
        }
    }

    private var expression: some View {
        HPicker("Expression", selection: $motion) {
            ForEach(CastMotion.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
    }

    var body: some View {
        let stopped = paused || motionOff
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                switch cast.presentation {
                case .loading: ProgressView("Loading \(member.id.rawValue)…")
                case .ready:
                    Rehearsal(cast: cast, motion: playback)
                    if !cast.hasFrame { ProgressView() }
                case .fallback:
                    PracticeStage(wardrobe: StageWardrobe(look: member.look, finish: .matte), still: true, voice: { 0 })
                }
            }
            .frame(maxWidth: .infinity).frame(height: 214)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(member.id.rawValue), \(previewStatus)")
            .onGeometryChange(for: Bool.self) { proxy in
                guard proxy.size.width > 0, proxy.size.height > 0 else { return false }
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { visible = $0 }
            HStack {
                Text(member.id.rawValue).font(HeronText.headline)
                Spacer()
                Text(previewStatus).font(HeronText.caption).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            if case .ready = cast.presentation {
                HStack {
                    ViewThatFits(in: .horizontal) {
                        expression.pickerStyle(.segmented).fixedSize()
                        expression.pickerStyle(.menu)
                    }
                    Spacer(minLength: 0)
                    Button {
                        if stopped { paused = false; previewMotion = true } else { paused = true }
                    } label: {
                        Label(stopped ? "Play preview" : "Pause preview", systemImage: stopped ? "play.fill" : "pause.fill")
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                }
            } else if case .fallback = cast.presentation {
                Text("The animated preview couldn’t load. You can still view this partner.")
                    .font(HeronText.footnote)
            }
        }
        .onChange(of: reduceMotion) { previewMotion = false }
        .onChange(of: motion, initial: true) { before, after in
            cast.preview = CastPreview(after)
            if before != after { paused = false }
        }
    }
}
#endif
