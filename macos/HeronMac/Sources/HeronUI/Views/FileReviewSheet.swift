import CryptoKit
import HeronCore
import SwiftUI
import HeronText

struct FileReview {
    let snapshot: PullEvidence
    private let key: String
    private let defaults: UserDefaults
    private var marks: Set<String>

    init(snapshot: PullEvidence, defaults: UserDefaults = .standard) {
        self.snapshot = snapshot
        self.defaults = defaults
        key = "pull.read.v1." + Self.digest([snapshot.url])
        marks = Set(defaults.stringArray(forKey: key) ?? [])
        if snapshot.hasFullFileList {
            marks = marks.intersection(snapshot.files.map(identity))
            defaults.set(Array(marks), forKey: key)
        }
    }

    private static func digest(_ fields: [String]) -> String {
        let framed = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return Data(SHA256.hash(data: Data(framed.utf8))).base64EncodedString()
    }

    private func identity(_ file: PullEvidence.File) -> String {
        var fields = [snapshot.base, file.path, file.status, file.previousPath ?? "", file.sha]
        if let patch = file.patchHash { fields.append(patch) }
        return Self.digest(fields)
    }

    func isRead(_ file: PullEvidence.File) -> Bool {
        marks.contains(identity(file))
    }

    var unread: [PullEvidence.File] { snapshot.files.filter { !isRead($0) } }
    var complete: Bool { snapshot.hasFullFileList && unread.isEmpty }

    mutating func mark(_ file: PullEvidence.File, read: Bool) {
        guard snapshot.hasFullFileList, snapshot.files.contains(file) else { return }
        marks = Set(defaults.stringArray(forKey: key) ?? [])
        let id = identity(file)
        if read { marks.insert(id) } else { marks.remove(id) }
        defaults.set(Array(marks), forKey: key)
    }
}

struct FileReviewSheet: View {
    let copy: ProjectCopy
    let client: any CoreClientProtocol
    @Environment(\.dismiss) private var dismiss
    @State private var review: FileReview?
    @State private var failed = false
    @State private var refreshing = false
    @State private var request = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("File review").font(HeronFont.title2.bold())
                Spacer()
                Button(words: "Refresh") { request = UUID() }.disabled(refreshing)
                Button(words: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Marks stay on this Mac. Refresh after a push. A new base commit reopens every file.")
                .foregroundStyle(.secondary)
            if let review {
                let snapshot = review.snapshot
                Text(verbatim: snapshot.url).textSelection(.enabled)
                Text("Head \(snapshot.head)").font(HeronFont.caption.monospaced()).textSelection(.enabled)
                Text("Base \(snapshot.base)").font(HeronFont.caption.monospaced()).textSelection(.enabled)
                if snapshot.hasFullFileList {
                    Text(review.complete ? "All \(snapshot.files.count) files marked read" :
                            "\(review.unread.count) of \(snapshot.files.count) files still to read")
                        .font(HeronFont.headline)
                } else {
                    Label("File list empty or incomplete. Refresh before marking files.", systemImage: "exclamationmark.triangle")
                }
                List {
                    if snapshot.hasFullFileList {
                        Section("Unread") { fileRows(review.unread, read: false) }
                        Section("Marked read") { fileRows(snapshot.files.filter(review.isRead), read: true) }
                    } else {
                        Section("Files returned") {
                            ForEach(Array(snapshot.files.enumerated()), id: \.offset) { _, file in
                                Text(verbatim: file.path).nativeWords()
                            }
                        }
                    }
                    Section("Checks on this commit") {
                        if !snapshot.hasFullChecks { Text("Check evidence is missing or incomplete. Passes are withheld.").nativeWords() }
                        ForEach(Array(snapshot.currentChecks.enumerated()), id: \.offset) { _, check in
                            LabeledContent { Text(check.state.rawValue.capitalized).nativeWords() } label: { Text(verbatim: check.name).nativeWords() }
                        }
                    }
                }
            } else if failed {
                Text("Could not confirm the current pull request. Check repository access and refresh.")
            } else {
                ProgressView("Reading the pull request…")
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(minWidth: 580, minHeight: 460)
        .task(id: request) { await refresh() }
    }

    private func fileRows(_ files: [PullEvidence.File], read: Bool) -> some View {
        ForEach(files, id: \.path) { file in
            Toggle(isOn: Binding(get: { read }, set: { review?.mark(file, read: $0) })) {
                VStack(alignment: .leading) {
                    Text(verbatim: file.path).font(HeronFont.body.monospaced()).textSelection(.enabled)
                    Text(verbatim: file.status + (file.previousPath.map { " from \($0)" } ?? ""))
                        .font(HeronFont.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
        }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        failed = false
        review = nil
        guard let snapshot = try? await client.repositoryEvidence(session: copy.sessionId).pull,
              snapshot.url == copy.pullRequest?.url else {
            failed = true
            return
        }
        if !Task.isCancelled { review = FileReview(snapshot: snapshot) }
    }
}
