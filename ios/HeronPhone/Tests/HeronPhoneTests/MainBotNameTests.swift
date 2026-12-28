import XCTest
@testable import HeronPhone

/// A computer whose main bot has a name the owner chose.
private actor NamedLink: HeronLink {
    let bot: String
    init(_ bot: String) { self.bot = bot }

    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [Worker(id: "heron", name: bot, state: .working, saved: true, sessionId: "s", tool: nil, detail: "Working")] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) -> Transcript { Transcript(id: id, title: "", messages: [], busy: false, team: false) }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) -> String { "s" }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
    func computerSettings() -> ComputerSettings {
        ComputerSettings(
            persona: .init(name: bot, text: "", isDefault: false, max: 2000),
            general: .init(conversationsExpireAfterDays: 30, readRepliesAloud: true, autoMemory: true),
            usage: .init(todayTokens: 0, monthTokens: 0, dailyLimit: 0, monthlyLimit: 0, level: "Normal", days: [], models: [],
                         spending: .init(today: 0, month: 0, dayLimit: nil, monthLimit: nil))
        )
    }
}

@MainActor
final class MainBotNameTests: XCTestCase {
    func testTheLakeAndTheCallableListUseTheChosenMainBotName() async throws {
        XCTAssertEqual(PhoneModel.onIt("Pip"), "Pip is on it")
        XCTAssertEqual(PhoneModel.defaultCallable(named: "Pip").map(\.name), ["Pip"])
        XCTAssertEqual(PhoneModel.defaultCallable().map(\.name), ["Heron"])

        let link = NamedLink("Pip")
        let computer = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([computer]), settings: UserDefaults(suiteName: "heron-bot-\(UUID().uuidString)")!, connect: { _ in link })
        model.resume()
        for _ in 0..<500 where model.callable.first?.name != "Pip" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.callable.map(\.name), ["Pip"])
        XCTAssertEqual(model.name(of: "heron"), "Pip")
        XCTAssertEqual(PhoneModel.onIt(model.name(of: "heron")), "Pip is on it")
        XCTAssertEqual(PhoneModel.pageChanging(model.name(of: "heron")), "Pip is on it. The page changes here when it's done.")
        XCTAssertEqual("\(model.name(of: "heron")) needs your answer", "Pip needs your answer")
        XCTAssertNotEqual(model.name(of: "heron"), "Heron")
    }

    func testPageNoticesFollowARenameAndKeepTheApprovalReminder() {
        let model = PhoneModel(vault: MemoryVault(), settings: UserDefaults(suiteName: "heron-pages-\(UUID().uuidString)")!)
        model.rememberMainBot("Pip")
        XCTAssertEqual(model.pageNotice(.change), "Pip is on it. The page changes here when it's done.")
        model.rememberMainBot("Mochi")
        XCTAssertEqual(model.pageNotice(.change), "Mochi is on it. The page changes here when it's done.")
        XCTAssertEqual(model.pageNotice(.schedule), "Mochi is setting it up. It asks you before it starts.")
    }

    func testSettingsKeepTheChosenNameBeforeTheOfficeListArrives() async throws {
        let model = PhoneModel(vault: MemoryVault(), settings: UserDefaults(suiteName: "heron-bot-\(UUID().uuidString)")!)
        model.choose(PhoneModel.demoID)
        await model.loadComputerSettings()
        // The demo computer still starts as Heron; a saved custom name is what rememberMainBot writes.
        model.rememberMainBot("Mochi")
        XCTAssertEqual(model.callable.first { $0.id == "heron" }?.name, "Mochi")
        XCTAssertEqual(PhoneModel.onIt(model.name(of: "heron")), "Mochi is on it")
    }
}
