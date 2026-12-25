import SwiftUI
#if os(iOS)
import LocalAuthentication
#endif

/// The phone surface. The Mac stays the brain. The token is typed here and kept in memory.
public struct PhoneScreen: View {
    @State private var host = ""
    @State private var port = ""
    @State private var token = ""
    @State private var fingerprint = ""
    @State private var allowPlainHTTP = false
    @State private var message = ""
    @State private var reply = ""
    @State private var waiting: [ParkedAction] = []
    @State private var note = "Enter the address, port, token and certificate fingerprint Heron printed. The token stays on this phone."

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                Section("This Mac") {
                    #if os(iOS)
                    TextField("Address", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    #else
                    TextField("Address", text: $host)
                        .autocorrectionDisabled()
                    #endif
                    TextField("Port", text: $port)
                    SecureField("Token", text: $token)
                    TextField("Certificate fingerprint", text: $fingerprint, axis: .vertical)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Toggle("Connect without a fingerprint", isOn: $allowPlainHTTP)
                    Text("Only for a network that encrypts by itself, such as Tailscale. On any other, people nearby could read your token.")
                        .font(.footnote)
                }
                Section("Ask") {
                    TextField("Message", text: $message, axis: .vertical)
                    Button("Send") { Task { await send() } }
                    if !reply.isEmpty {
                        Text(reply)
                    }
                }
                Section("Waiting for you") {
                    Button("Refresh") { Task { await load() } }
                    ForEach(waiting) { item in
                        VStack(alignment: .leading) {
                            Text(item.summary)
                            Text(item.tool).font(.caption)
                            HStack {
                                Button("Allow") { Task { await answer(item, allow: true) } }
                                Button("Dismiss") { Task { await answer(item, allow: false) } }
                            }
                        }
                    }
                }
                Text(note).font(.footnote)
            }
            .navigationTitle("Heron")
        }
    }

    private func link() -> MacLink? {
        MacLink(host: host, port: Int(port) ?? 0, token: token, fingerprint: fingerprint, allowPlainHTTP: allowPlainHTTP)
    }

    /// Why nothing could be sent.
    private var whatIsMissing: String {
        switch link()?.pin {
        case .invalid: return "That fingerprint isn't the one Heron printed. Check it and try again."
        case .unpinned where !allowPlainHTTP: return "Enter the address, port, token and certificate fingerprint Heron printed."
        default: return "Enter the address, port and token Heron printed."
        }
    }

    private func send() async {
        guard let request = link()?.ask(message) else {
            note = whatIsMissing
            return
        }
        guard let data = await PhoneHTTP.fetch(request, pin: link()?.pin ?? .unpinned) else {
            note = "The Mac did not answer."
            return
        }
        guard let decoded = PhoneDecode.reply(data) else {
            note = "The Mac answered in a form this phone does not understand."
            return
        }
        reply = decoded.reply
        message = ""
        note = "Sent."
    }

    private func load() async {
        guard let request = link()?.approvals() else {
            note = whatIsMissing
            return
        }
        guard let data = await PhoneHTTP.fetch(request, pin: link()?.pin ?? .unpinned), let rows = PhoneDecode.parked(data) else {
            note = "The Mac did not answer."
            return
        }
        waiting = rows
        note = rows.isEmpty ? "Nothing is waiting." : "\(rows.count) waiting."
    }

    private func answer(_ item: ParkedAction, allow: Bool) async {
        let present = await OwnerPresence.confirm()
        guard let request = link()?.answer(id: item.id, card: item.card, allow: allow, ownerIsPresent: present) else {
            note = present ? "That action cannot be sent." : "Confirm it is you before allowing or dismissing."
            return
        }
        guard await PhoneHTTP.fetch(request, pin: link()?.pin ?? .unpinned) != nil else {
            note = "The Mac did not answer."
            return
        }
        await load()
    }
}

enum PhoneHTTP {
    /// A pinned link uses a session that accepts only the pinned certificate; nothing else is trusted.
    static func fetch(_ request: URLRequest, pin: MacLink.Pin) async -> Data? {
        let session: URLSession
        switch pin {
        case .sha256(let sha):
            session = URLSession(configuration: .ephemeral, delegate: PinnedTrust(sha256: sha), delegateQueue: nil)
        case .unpinned:
            session = .shared
        case .invalid:
            return nil
        }
        defer { if pin != .unpinned { session.finishTasksAndInvalidate() } }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            return nil
        }
        return data
    }
}

enum OwnerPresence {
    static func confirm() async -> Bool {
        #if os(iOS)
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Allow this on your Mac")) ?? false
        #else
        return true
        #endif
    }
}
