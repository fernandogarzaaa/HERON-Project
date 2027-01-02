import Foundation
import HeronCore
import Observation

/// Settings › iPhone: Heron's bot in Telegram, from the token to the phone that is paired with it.
@MainActor
@Observable
public final class TelegramStore {
    /// What the sheet asks for next.
    public enum Step: Equatable, Sendable { case token, phone, confirm }

    public let client: any CoreClientProtocol
    /// Nil until the core has said it.
    public private(set) var link: TelegramLink?
    public private(set) var error: String?
    public private(set) var working = false
    /// The sheet is open.
    public var isConnecting = false
    /// What is pasted for the token. Gone as soon as the core has it, and when the sheet closes.
    public var token = ""

    public init(client: any CoreClientProtocol) { self.client = client }

    public var step: Step {
        guard let link, link.configured else { return .token }
        return link.rebindPending ? .confirm : .phone
    }

    public var canContinue: Bool { !working && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func load() async {
        do { link = try await client.telegram() } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    public func begin() { (error, token, isConnecting) = (nil, "", true) }

    public func close() { (error, token, isConnecting) = (nil, "", false) }

    public func connect() async {
        guard canContinue else { return }
        let given = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if await ask(.connectTelegram(token: given)) { token = "" }
    }

    public func confirm() async { await ask(.confirmTelegram) }

    public func disconnect() async { if await ask(.disconnectTelegram) { isConnecting = false } }

    /// Look for the phone while its code is on screen. The sheet closes when the phone is paired.
    public func waitForPhone(every pause: Duration = .seconds(2)) async {
        while isConnecting, link?.configured == true, !Task.isCancelled {
            try? await Task.sleep(for: pause)
            guard isConnecting, !working, !Task.isCancelled else { continue }
            if let new = try? await client.telegram(), isConnecting, !working { take(new) }
        }
    }

    private func take(_ new: TelegramLink) {
        link = new
        if new.paired, !new.rebindPending { close() }
    }

    @discardableResult
    private func ask(_ request: PhoneRequest) async -> Bool {
        guard !working else { return false }
        working = true
        defer { working = false }
        error = nil
        do {
            take(try await client.telegram(request))
            return true
        } catch {
            self.error = describe(error)
            return false
        }
    }
}

/// The models that run on this Mac, in Ollama or LM Studio. Heron finds both by itself.
@MainActor
@Observable
public final class LocalModelsStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has looked.
    public private(set) var apps: [LocalModelApp]?
    /// The model chosen in each app's menu, before Use.
    private var picked: [String: String] = [:]
    /// The app whose model is being started.
    public private(set) var starting: String?
    /// What the owner can do for better answers from the model in use.
    public private(set) var note: String?
    public private(set) var error: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    /// The apps worth a row: the ones that run, and one that Heron needs but that is closed.
    public var shown: [LocalModelApp] { (apps ?? []).filter { $0.running || $0.inUse != nil } }

    public func load() async { if let new = try? await client.localModels() { apps = new } }

    /// Keep looking while a screen shows this, so an app that was just opened appears by itself.
    public func watch(every pause: Duration = .seconds(4)) async {
        await load()
        while !Task.isCancelled {
            try? await Task.sleep(for: pause)
            if starting == nil, !Task.isCancelled { await load() }
        }
    }

    public func choice(in app: LocalModelApp) -> String {
        if let model = picked[app.id], app.models.contains(model) { return model }
        if let model = app.inUse, app.models.contains(model) { return model }
        return app.models.first ?? ""
    }

    public func pick(_ model: String, in app: LocalModelApp) { picked[app.id] = model }

    /// Heron itself uses the chosen model from now on. True once the model has answered.
    public func use(_ app: LocalModelApp) async -> Bool {
        let model = choice(in: app)
        guard starting == nil, !model.isEmpty else { return false }
        starting = app.id
        defer { starting = nil }
        (note, error) = (nil, nil)
        do {
            note = try await client.useLocalModel(app: app.id, model: model).note
        } catch {
            self.error = describe(error)
            return false
        }
        await load()
        return true
    }
}

/// Settings › General: what Heron says without being asked, and its quiet hours.
@MainActor
@Observable
public final class HeadsUpsStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has said it.
    public private(set) var choices: HeadsUpChoices?
    public private(set) var error: String?

    static let usualQuiet = "22:00-07:00"

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        do { choices = try await client.headsUpChoices() } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    /// Shown as chosen at once. If the core refuses it, what the core has comes back.
    public func change(_ change: HeadsUpChoices.Change) async {
        guard var new = choices else { return }
        switch change {
        case .brief(let on): new.brief = on
        case .briefAt(let time): new.briefAt = time
        case .meetings(let on): new.meetings = on
        case .mail(let on): new.mail = on
        case .quiet(let hours): new.quiet = hours
        }
        choices = new
        error = nil
        do { _ = try await client.incomingCalls(.headsUp(change)) } catch {
            let why = describe(error)
            await load()
            self.error = why
        }
    }

    /// The two ends of the quiet hours, `HH:MM` each. Nil while there are none.
    var quiet: (from: String, to: String)? {
        let ends = (choices?.quiet ?? "").split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        return ends.count == 2 ? (ends[0], ends[1]) : nil
    }
}
