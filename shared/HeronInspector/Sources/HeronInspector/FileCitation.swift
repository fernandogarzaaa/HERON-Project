import Foundation

public struct FileCitation: Decodable, Equatable, Identifiable, Sendable {
    public let number: Int
    public let mark: Int
    private let name: String

    public var id: Int { number }
    public var fileName: String { name.split(separator: "/").last.map(String.init) ?? name }

    public func request(in session: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["session_id": session, "mark": mark])
    }
}

public enum CheckedCitation: Decodable, Equatable, Sendable {
    case current(place: String, quote: String)
    case moved(place: String, quote: String)
    case changed
    case missing
    case unavailable

    private enum Keys: CodingKey { case status, place, quote }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        let status = try fields.decode(String.self, forKey: .status)
        switch status {
        case "current", "moved":
            let place = try fields.decode(String.self, forKey: .place)
            let quote = try fields.decode(String.self, forKey: .quote)
            guard !quote.isEmpty else { self = .unavailable; return }
            self = status == "current" ? .current(place: place, quote: quote) : .moved(place: place, quote: quote)
        case "changed": self = .changed
        case "missing": self = .missing
        default: self = .unavailable
        }
    }

    public var quote: String? {
        switch self {
        case let .current(_, text), let .moved(_, text): text
        default: nil
        }
    }

    var message: String {
        switch self {
        case let .current(place, _): place.isEmpty ? "Passage verified" : "Passage verified · \(place)"
        case let .moved(place, _): place.isEmpty ? "Passage moved" : "Passage moved · \(place)"
        case .changed: "The passage changed or no longer has a unique match. The saved answer is unchanged."
        case .missing: "The file is missing from its folder."
        case .unavailable: "Source unavailable. Check that the computer and folder are connected."
        }
    }
}

#if os(iOS) || os(macOS)
import HeronText
import SwiftUI

@MainActor
public struct CitationReader: View {
    private let name: String
    private let check: @MainActor () async throws -> Data
    private let reveal: (@MainActor () async throws -> Void)?
    @Environment(\.scenePhase) private var phase
    @State private var revision = 0
    @State private var result: CheckedCitation?
    @State private var revealing = false

    public init(name: String, check: @escaping @MainActor () async throws -> Data,
                reveal: (@MainActor () async throws -> Void)? = nil) {
        self.name = name
        self.check = check
        self.reveal = reveal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: name).font(HeronText.headline).lineLimit(2).truncationMode(.middle).accessibilityAddTraits(.isHeader)
            if let result, phase == .active {
                Label(result.message, systemImage: result.quote == nil ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let text = result.quote {
                    ScrollView {
                        Text(verbatim: text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                            .overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 3) }
                    }
                    .frame(maxHeight: 260)
                }
                HStack {
                    Button(words: "Check again") { self.result = nil; revision += 1 }
                    if let reveal, result.quote != nil {
                        Button(words: "Show in Finder") {
                            revealing = true
                            Task {
                                defer { revealing = false }
                                do { try await reveal() } catch { self.result = .unavailable }
                            }
                        }
                    }
                }
                .disabled(revealing)
            } else {
                ProgressView("Checking the passage…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .onChange(of: phase) {
            result = nil
            revision += 1
        }
        .task(id: revision) {
            guard phase == .active else { return }
            do {
                let data = try await check()
                try Task.checkCancellation()
                result = try JSONDecoder().decode(CheckedCitation.self, from: data)
            } catch {
                if !Task.isCancelled { result = .unavailable }
            }
        }
    }
}
#endif
