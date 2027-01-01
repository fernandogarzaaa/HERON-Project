import Foundation
import Observation

/// The picture the owner asks about. Only the one chosen last counts, however long an earlier one takes to read.
@MainActor
@Observable
final class PointPicture {
    private(set) var things: [SharedThing] = []
    /// One is being read. Until then nothing is sent, because what is shown is not what was chosen.
    private(set) var reading = false
    private(set) var problem: String?
    @ObservationIgnored private var turn = 0

    /// `load` gives the picture's bytes, or nil when it could not be opened.
    func take(failed: String, _ load: () async -> Data?, read: @escaping @Sendable (Data) async throws -> [SharedThing] = PointPicture.read) async {
        turn += 1
        let mine = turn
        (reading, problem) = (true, nil)
        var found: [SharedThing]?, why = failed
        if let data = await load(), mine == turn {
            do { found = try await read(data) } catch { why = PhoneModel.describe(error) }
        }
        guard mine == turn else { return }
        reading = false
        if let found { things = found } else { problem = things.isEmpty ? why : "\(why) You still see the picture from before." }
    }

    func clear() {
        turn += 1
        (things, reading, problem) = ([], false, nil)
    }

    nonisolated static let read: @Sendable (Data) async throws -> [SharedThing] = { data in
        try await Task.detached {
            let picture = try ShareReader.picture(data, name: "Photo")
            // Some models can't see, and small print is read better from words.
            return [picture] + [ShareReader.words(in: picture)].compactMap { $0 }
        }.value
    }
}
