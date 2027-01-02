import AppKit
import SwiftUI
import XCTest
@testable import HeronCore
@testable import HeronUI

/// Telegram, models on this Mac and the heads-up switches, against a stand-in for the core.
@MainActor
final class EasySetupTests: XCTestCase {
    private final class Core: @unchecked Sendable {
        var phones: [PhoneRequest] = []
        var telegram = TelegramLink()
        var telegramRefuses = false
        var teams: [TeamRequest] = []
        var apps = #"{"servers":[]}"#
        var startRefuses = false
        var headsUps: [HeadsUpChoices.Change] = []
        var headsUpsRefuse = false
        var settings = #"{"morning_brief":false,"morning_brief_at":"08:00","watch_next_meeting":false,"watch_calendar_conflicts":false,"watch_urgent_mail":false,"quiet_hours":""}"#

        private func json(_ link: TelegramLink) -> Data {
            let code = link.code.map { "\"\($0)\"" } ?? "null", url = link.link.map { "\"\($0)\"" } ?? "null"
            return Data(#"{"configured":\#(link.configured),"paired":\#(link.paired),"rebind_pending":\#(link.rebindPending),"code":\#(code),"link":\#(url)}"#.utf8)
        }

        func answer(_ request: PhoneRequest) throws -> Data? {
            guard request != .list else { return nil }
            phones.append(request)
            if telegramRefuses { throw CoreError.failed("Telegram does not know this token.") }
            switch request {
            case .connectTelegram: telegram = TelegramLink(configured: true, code: "ABC123", link: "https://t.me/my_bot?start=ABC123")
            case .confirmTelegram: telegram = TelegramLink(configured: true, paired: true)
            case .disconnectTelegram: telegram = TelegramLink()
            default: break
            }
            return json(telegram)
        }

        func answer(_ request: TeamRequest) throws -> Data? {
            switch request {
            case .localModels: return Data(apps.utf8)
            case let .useLocalModel(_, model):
                teams.append(request)
                if startRefuses { throw CoreError.failed("Ollama isn't running. Open it, then try again.") }
                apps = apps.replacingOccurrences(of: #""in_use":null"#, with: #""in_use":"\#(model)""#)
                return Data(#"{"account":{"id":"a1","name":"Ollama: \#(model)","provider":"http","provider_name":"Ollama","model":"heron-\#(model)","has_key":false,"cli":false},"note":null}"#.utf8)
            default: return nil
            }
        }

        func answer(_ request: IncomingCallRequest) throws -> Data? {
            switch request {
            case .settings: return Data(settings.utf8)
            case .headsUp(let change):
                if headsUpsRefuse { throw CoreError.failed("No.") }
                headsUps.append(change)
                return Data("{}".utf8)
            default: return nil
            }
        }
    }

    private static let ollama = #"{"servers":[{"id":"ollama","name":"Ollama","running":true,"models":["qwen3:14b","gpt-oss:20b"],"no_tools":false,"in_use":null},{"id":"lmstudio","name":"LM Studio","running":false,"models":[],"no_tools":false,"in_use":null}]}"#

    private func made() -> (PreviewCoreClient, Core) {
        let core = Core(), client = PreviewCoreClient()
        client.interceptPhones { try core.answer($0) }
        client.interceptTeams { try core.answer($0) }
        client.interceptIncomingCalls { try core.answer($0) }
        return (client, core)
    }

    // MARK: Telegram

    func test_telegramGoesFromTheTokenToThePhoneAndCloses() async {
        let (client, core) = made()
        let store = TelegramStore(client: client)
        await store.load()
        store.begin()
        XCTAssertEqual(store.step, .token)
        XCTAssertFalse(store.canContinue)
        store.token = "  123:abc \n"
        await store.connect()
        XCTAssertEqual(core.phones.last, .connectTelegram(token: "123:abc"))
        XCTAssertEqual(store.token, "", "the token is not kept here")
        XCTAssertEqual(store.step, .phone)
        XCTAssertEqual(store.link?.link, "https://t.me/my_bot?start=ABC123")
        XCTAssertTrue(store.isConnecting)
        core.telegram = TelegramLink(configured: true, paired: true)
        await store.waitForPhone(every: .milliseconds(1))
        XCTAssertFalse(store.isConnecting, "the phone is paired")
        XCTAssertEqual(store.link?.paired, true)
        await store.disconnect()
        XCTAssertEqual(store.link?.configured, false)
    }

    func test_aRefusedTokenCanBeCorrected() async {
        let (client, core) = made()
        let store = TelegramStore(client: client)
        store.begin()
        store.token = "wrong"
        core.telegramRefuses = true
        await store.connect()
        XCTAssertEqual(store.step, .token)
        XCTAssertEqual(store.token, "wrong")
        XCTAssertNotNil(store.error)
        store.close()
        XCTAssertEqual(store.token, "")
        XCTAssertNil(store.error)
    }

    func test_anotherPhoneIsConfirmedHere() async {
        let (client, core) = made()
        let store = TelegramStore(client: client)
        core.telegram = TelegramLink(configured: true, paired: true, rebindPending: true)
        await store.load()
        store.begin()
        XCTAssertEqual(store.step, .confirm)
        await store.confirm()
        XCTAssertEqual(core.phones.last, .confirmTelegram)
        XCTAssertFalse(store.isConnecting)
    }

    func test_telegramOnTheWire() {
        XCTAssertEqual(PhoneRequest.connectTelegram(token: "1:a").wire.body, ["token": .text("1:a")])
        XCTAssertEqual(PhoneRequest.confirmTelegram.wire.body, ["confirm": .flag(true)])
        XCTAssertEqual(PhoneRequest.disconnectTelegram.wire.method, "DELETE")
        XCTAssertEqual(PhoneRequest.telegram.wire.path, "/telegram")
    }

    // MARK: Models on this Mac

    func test_aRunningAppIsShownAndItsModelUsed() async throws {
        let (client, core) = made()
        let store = LocalModelsStore(client: client)
        await store.load()
        XCTAssertEqual(store.shown, [])
        core.apps = Self.ollama
        await store.load()
        let app = try XCTUnwrap(store.shown.first)
        XCTAssertEqual(store.shown.map(\.id), ["ollama"], "LM Studio is closed")
        XCTAssertEqual(store.choice(in: app), "qwen3:14b")
        store.pick("gpt-oss:20b", in: app)
        let worked = await store.use(app)
        XCTAssertTrue(worked)
        XCTAssertEqual(core.teams, [.useLocalModel(app: "ollama", model: "gpt-oss:20b")])
        XCTAssertEqual(store.shown.first?.inUse, "gpt-oss:20b")
        XCTAssertNil(store.error)
        let wire = TeamRequest.useLocalModel(app: "ollama", model: "m").wire
        XCTAssertEqual([wire.method, wire.path], ["POST", "/accounts/local"])
        XCTAssertEqual(TeamRequest.useLocalModel(app: "ollama", model: "m").timeout, 600)
    }

    func test_aModelThatDoesNotStartSaysWhy() async throws {
        let (client, core) = made()
        let store = LocalModelsStore(client: client)
        core.apps = Self.ollama
        core.startRefuses = true
        await store.load()
        let worked = await store.use(try XCTUnwrap(store.shown.first))
        XCTAssertFalse(worked)
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.starting)
    }

    func test_theRowSaysWhatIsMissing() {
        func app(running: Bool = true, models: [String] = [], noTools: Bool = false, inUse: String? = nil) -> LocalModelApp {
            LocalModelApp(id: "ollama", name: "Ollama", running: running, models: models, noTools: noTools, inUse: inUse)
        }
        XCTAssertTrue(LocalModelsSection.line(app(models: ["a"]), starting: false).contains("stays on this Mac"))
        XCTAssertTrue(LocalModelsSection.line(app(), starting: false).contains("no models yet"))
        XCTAssertTrue(LocalModelsSection.line(app(noTools: true), starting: false).contains("can't use tools"))
        XCTAssertTrue(LocalModelsSection.line(app(running: false, inUse: "a"), starting: false).contains("Open Ollama"))
    }

    func test_theGuideGoesOnWithAModelOnThisMac() async {
        let (client, _) = made()
        let store = FirstRunStore(client: client)
        store.selectedProviderID = "claude-cli"
        store.useModelOnThisMac()
        XCTAssertNil(store.selectedProviderID)
        XCTAssertTrue(store.canContinueFromModel)
        await store.checkAgain()
        XCTAssertNil(store.selectedProviderID, "looking again does not take the choice back")
        store.selectedProviderID = "claude-cli"
        XCTAssertFalse(store.usesModelOnThisMac)
        store.useModelOnThisMac()
        await store.continueFromModel()
        XCTAssertEqual(store.step, .job)
    }

    // MARK: Heads-ups

    func test_theSwitchesAreTheCoresSettings() async {
        let (client, core) = made()
        let store = HeadsUpsStore(client: client)
        await store.load()
        XCTAssertEqual(store.choices, HeadsUpChoices(), "all of it is off")
        XCTAssertNil(store.quiet)
        await store.change(.meetings(true))
        XCTAssertEqual(store.choices?.meetings, true)
        await store.change(.quiet(HeadsUpsStore.usualQuiet))
        XCTAssertEqual(store.quiet?.from, "22:00")
        XCTAssertEqual(store.quiet?.to, "07:00")
        XCTAssertEqual(core.headsUps, [.meetings(true), .quiet("22:00-07:00")])
        XCTAssertEqual(HeadsUpChoices.Change.meetings(false).body, ["watch_next_meeting": .flag(false), "watch_calendar_conflicts": .flag(false)])
        XCTAssertEqual(IncomingCallRequest.headsUp(.briefAt("07:30")).wire.body, ["morning_brief_at": .text("07:30")])
        core.headsUpsRefuse = true
        await store.change(.mail(true))
        XCTAssertEqual(store.choices?.mail, false, "what the core has comes back")
        XCTAssertNotNil(store.error)
    }

    /// PNGs for a reviewer, when `HERON_PROOF_DIR` names a folder.
    func test_renderTheScreens() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (client, core) = made()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        func draw(_ name: String, _ size: CGSize, dark: Bool, _ view: some View) throws {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let content = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("easy-\(name)-\(dark ? "dark" : "light").png"))
        }
        await model.settings.load()
        for dark in [false, true] {
            core.settings = #"{"morning_brief":true,"morning_brief_at":"08:00","watch_next_meeting":true,"watch_calendar_conflicts":true,"watch_urgent_mail":false,"quiet_hours":"22:00-07:00"}"#
            await model.headsUps.load()
            try draw("general", CGSize(width: 780, height: 1500), dark: dark, SettingsTabContent(model: model, tab: .general))
            for (name, apps) in [("model-none", #"{"servers":[]}"#), ("model", Self.ollama)] {
                core.apps = apps
                await model.localModels.load()
                try draw(name, CGSize(width: 780, height: 900), dark: dark, SettingsTabContent(model: model, tab: .model))
            }
            core.telegram = TelegramLink()
            await model.telegram.load()
            try draw("phone", CGSize(width: 780, height: 560), dark: dark, SettingsTabContent(model: model, tab: .phone))
            try draw("telegram-token", CGSize(width: 480, height: 420), dark: dark, TelegramSheet(store: model.telegram))
            core.telegram = TelegramLink(configured: true, code: "ABC123", link: "https://t.me/my_heron_bot?start=ABC123")
            await model.telegram.load()
            try draw("telegram-phone", CGSize(width: 480, height: 420), dark: dark, TelegramSheet(store: model.telegram))
            core.telegram = TelegramLink(configured: true, paired: true, rebindPending: true)
            await model.telegram.load()
            try draw("telegram-confirm", CGSize(width: 480, height: 260), dark: dark, TelegramSheet(store: model.telegram))
        }
    }
}
