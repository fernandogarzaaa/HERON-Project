#if os(iOS)
import SwiftUI

/// A card, over the call or in the conversation. Everything on it is plain text. What came from the web or from mail can't make
/// it look like a question of the app's own: it has a line that says where it is from, and no button but the one for its link.
struct CallCardView: View {
    enum Place { case call, chat }

    let card: CallCard
    let look: Place
    var close: (() -> Void)?
    @State private var link: URL?
    @Environment(\.dynamicTypeSize) private var textSize

    /// The parts under the title. On a call with very large text they would fill the screen and cover the face, so the
    /// card keeps its origin, its title and its link, and the rest is said aloud anyway.
    static func showsDetails(on look: Place, largeText: Bool) -> Bool { !(look == .call && largeText) }

    private var details: Bool { Self.showsDetails(on: look, largeText: textSize.isAccessibilitySize) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Label(origin.words, systemImage: origin.symbol).font(.footnote.weight(.semibold)).foregroundStyle(card.link == nil ? Look.ink2 : Look.outside).lineLimit(1)
                Spacer(minLength: 0)
                if let close {
                    Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Look.ink2).frame(width: 44, height: 44).fixedPlace() }
                        .accessibilityLabel("Close the card").padding(-13)
                }
            }
            Text(verbatim: card.title).font(.headline).lineLimit(2)
            if details, let note = card.note { Text(verbatim: note).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(3) }
            if details, let facts = card.facts {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(facts.prefix(4).enumerated()), id: \.offset) { _, fact in Text(verbatim: fact).font(.subheadline).lineLimit(2) }
                }
            }
            if details, let file = card.file { about(file) }
            if let page = card.link, let site = card.site {
                Button("Open \(site)") { link = page }.font(.subheadline.weight(.semibold)).lineLimit(1).frame(minHeight: 44)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .foregroundStyle(Look.ink)
        .background(look == .call ? Look.window : Look.raised, in: .rect(cornerRadius: 20))
        .shadow(color: .black.opacity(look == .call ? 0.25 : 0), radius: 14, y: 5)
        .modifier(OpenQuestion(link: $link))
    }

    private var origin: (words: String, symbol: String) {
        if card.file != nil { return ("On your computer", "doc") }
        if let site = card.site { return ("From \(site)", "globe") }
        return ("Shown on a call", "rectangle.on.rectangle")
    }

    private func about(_ file: CallCard.File) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: file.folder.isEmpty ? file.name : "\(file.name), in \(file.folder)").lineLimit(2)
            HStack(spacing: 6) {
                Text(file.bytes, format: .byteCount(style: .file))
                if let at = file.modified { Text("Changed \(Date(timeIntervalSince1970: at), format: .relative(presentation: .named))") }
            }
            .foregroundStyle(Look.ink2)
        }
        .font(.subheadline)
    }
}
#endif
