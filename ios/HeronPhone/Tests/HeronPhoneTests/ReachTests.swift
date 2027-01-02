import XCTest
@testable import HeronPhone

/// A phone with a little of everything, that counts how often it is read.
@MainActor
private final class MadeUpPhone: PhoneData {
    var allowed = true
    var reads = 0
    var added: [Addition] = []
    var spots = [Spot(name: "Mill Street Market", address: "Mill Street 4, Porto", latitude: 41.1496, longitude: -8.6109)]
    var person: Person? = Person(name: "Anna Berg", numbers: ["555 0100"], emails: [])

    func access(_ kind: ReachKind) -> Access { allowed ? .yes : .no }
    func allow(_ kind: ReachKind) async -> Bool { allowed }
    func events(from: Date, to: Date) async throws -> [Entry] { reads += 1; return [Entry(title: "Dentist", start: from.addingTimeInterval(36_000), end: from.addingTimeInterval(39_600))] }
    func reminders() async throws -> [Entry] { reads += 1; return [] }
    func here() async throws -> Spot { reads += 1; return Spot(name: "Ribeira", address: "Porto", latitude: 41.14063, longitude: -8.61118) }
    func find(_ place: String) async throws -> [Spot] { spots }
    func add(event: Addition) throws -> String { added.append(event); return "Added" }
    func add(reminder: Addition) throws -> String { added.append(reminder); return "Added" }
    func pick() async -> Person? { person }
}

@MainActor
private final class Watcher: PlaceWatching {
    var allowed = true
    var watched: [PlaceJob] = []
    func allow() async -> Bool { allowed }
    func watch(_ jobs: [PlaceJob]) { watched = jobs }
}

@MainActor
final class ReachTests: XCTestCase {
    private lazy var phone = MadeUpPhone()
    private lazy var watcher = Watcher()
    private let settings = UserDefaults(suiteName: "heron-tests-\(UUID().uuidString)")!
    private var answers: [PhoneAnswer] = []

    private func made() -> PhoneReach {
        let places = PlaceJobs()
        places.watcher = watcher
        return PhoneReach(data: phone, places: places, settings: settings)
    }

    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), what)
    }

    /// Asks, answers what comes up on screen with `replies`, and gives the last answer that went out.
    private func ask(_ reach: PhoneReach, _ ask: PhoneAsk, mayTalk: Bool = true, _ replies: PhoneReach.Reply...) async -> PhoneAnswer? {
        reach.take(ask, from: "one", readers: ["Acme"], mayTalk: mayTalk) { self.answers.append($0) }
        for reply in replies {
            await until("a question") { reach.question != nil }
            reach.answer(reply)
        }
        await until("an answer to \(ask.what)") { self.answers.contains { $0.id == ask.id && $0.state != "asking" } }
        return answers.last
    }

    func testNothingIsReadBeforeTheOwnerSaysYesAndANoIsNotAskedAgain() async {
        let reach = made()
        XCTAssertTrue(ReachKind.allCases.allSatisfy { !reach.isOn($0, for: "one") })
        let no = await ask(reach, PhoneAsk(id: "1", what: "calendar"), .no)
        XCTAssertEqual(no, .no("1", .off))
        let again = await ask(reach, PhoneAsk(id: "2", what: "calendar"))
        XCTAssertEqual(again, .no("2", .off), "no second question")
        XCTAssertEqual(phone.reads, 0)

        await flip(reach, .calendar)
        let yes = await ask(reach, PhoneAsk(id: "3", what: "calendar", from: "2027-01-07"))
        XCTAssertTrue(yes?.text?.contains("2027-01-07 10:00 to 11:00: Dentist") == true, "\(String(describing: yes))")
        XCTAssertFalse(reach.isOn(.calendar, for: "two"), "a switch is for one computer")

        reach.turnOff(.calendar, for: "one")
        let off = await ask(reach, PhoneAsk(id: "4", what: "calendar"))
        XCTAssertEqual(off, .no("4", .off))
        XCTAssertEqual(phone.reads, 1)
    }

    private func flip(_ reach: PhoneReach, _ kind: ReachKind) async {
        let turning = Task { await reach.turnOn(kind, for: "one", readers: ["Acme"]) }
        await until("a question") { reach.question != nil }
        XCTAssertEqual(reach.question, .use(kind, readers: "Acme"))
        reach.answer(.yes)
        _ = await turning.value
    }

    func testNothingGoesOutBeforeTheOwnerAgreedToTheAI() async {
        let reach = made()
        await flip(reach, .here)
        let said = await ask(reach, PhoneAsk(id: "1", what: "place"), mayTalk: false)
        XCTAssertEqual(said, .no("1", .off))
        XCTAssertEqual(phone.reads, 0)
    }

    func testAnAppThatGoesOutOfSightIsNoAnswerOfTheOwners() async {
        let reach = made()
        reach.take(PhoneAsk(id: "1", what: "reminders"), from: "one", readers: ["Acme"], mayTalk: true) { self.answers.append($0) }
        await until("a question") { reach.question != nil }
        reach.hangUp()
        await until("an answer") { self.answers.last?.state == "no" }
        XCTAssertNil(reach.question)
        let later = await ask(reach, PhoneAsk(id: "2", what: "reminders"), .yes)
        XCTAssertEqual(later, .done("2", "There are no open reminders."), "it is offered again")
    }

    func testAQuestionThatIsTakenBackAddsNothing() async {
        let reach = made()
        await flip(reach, .reminders)
        await flip(reach, .people)
        // The first one holds the screen while the second one waits behind it.
        reach.take(PhoneAsk(id: "1", what: "person", name: "Anna"), from: "one", readers: ["Acme"], mayTalk: true) { self.answers.append($0) }
        reach.take(PhoneAsk(id: "2", what: "add_reminder", title: "Buy oat milk"), from: "one", readers: ["Acme"], mayTalk: true) { self.answers.append($0) }
        await until("a question") { reach.question != nil }
        reach.takeBack("2")
        reach.takeBack("1")
        XCTAssertNil(reach.question)
        let next = await ask(reach, PhoneAsk(id: "3", what: "add_reminder", title: "Buy tea"))
        XCTAssertEqual(next?.state, "done")
        XCTAssertEqual(phone.added.map(\.title), ["Buy tea"])
    }

    func testOnlyThePartOfTownLeavesThePhone() async {
        let reach = made()
        let said = await ask(reach, PhoneAsk(id: "1", what: "place"), .yes)
        XCTAssertEqual(said?.text, "The owner is around Ribeira, Porto (near 41.14, -8.61, to about a kilometre).")
    }

    func testAPersonIsPickedEachTime() async {
        let reach = made()
        let anna = await ask(reach, PhoneAsk(id: "1", what: "person", name: "Anna"), .yes, .yes)
        XCTAssertEqual(anna?.text, "Anna Berg\nPhone: 555 0100")
        let nobody = await ask(reach, PhoneAsk(id: "2", what: "person", name: "Bo"), .no)
        XCTAssertEqual(nobody, .no("2", .off))
        XCTAssertTrue(reach.isOn(.people, for: "one"), "picking nobody switches nothing off")
    }

    func testAReminderRingsAtThePlaceThatWasFound() async {
        let reach = made()
        var milk = PhoneAsk(id: "1", what: "add_reminder", title: "Buy oat milk", place: "the market on Mill Street", when: "arriving")
        _ = await ask(reach, milk, .yes)
        XCTAssertEqual(phone.added.first?.ring, Addition.Ring(spot: phone.spots[0], leaving: false))
        phone.spots = []
        milk.id = "2"
        let lost = await ask(reach, milk)
        XCTAssertEqual(lost, .no("2", .unknown))
        XCTAssertEqual(phone.added.count, 1)
    }

    func testWhatIOSRefusesIsSaid() async {
        let reach = made()
        phone.allowed = false
        let said = await ask(reach, PhoneAsk(id: "1", what: "calendar"), .yes)
        XCTAssertEqual(said, .no("1", .blocked))
        XCTAssertTrue(reach.isBlocked(.calendar, for: "one"))
        XCTAssertEqual(phone.reads, 0)
    }

    private func draft(_ reach: PhoneReach) async -> PlaceJob? {
        await until("the job") { if case .job = reach.question { true } else { false } }
        if case .job(let job) = reach.question { return job }
        return nil
    }

    func testAJobAtAPlaceIsTheOwnersToSave() async throws {
        let reach = made()
        var office = PhoneAsk(id: "1", what: "place_job", title: "Tell me what is open", place: "Office", when: "leaving", outside: true)
        reach.take(office, from: "one", readers: ["Acme"], mayTalk: true) { self.answers.append($0) }
        await until("a question") { reach.question != nil }
        reach.answer(.yes)
        let proposed = await draft(reach)
        var job = try XCTUnwrap(proposed)
        XCTAssertTrue(reach.places.all.isEmpty, "nothing before it is saved")
        job.spot.name = "Office"
        reach.answer(.save(job))
        await until("saved") { self.answers.last?.state == "done" }
        XCTAssertEqual(watcher.watched, [job])
        XCTAssertTrue(reach.places.all[0].outside, "the mark is kept with the job")

        office.id = "2"
        let no = await ask(reach, office, .no)
        XCTAssertTrue(no?.text?.contains("did not save") == true)
        XCTAssertEqual(reach.places.all.count, 1)
        reach.turnOff(.places, for: "one")
        XCTAssertTrue(watcher.watched.isEmpty && reach.places.all.isEmpty, "off forgets the places")
    }

    func testAPlaceStartsItsJobOnceForEachCrossing() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "places-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let places = PlaceJobs(file: file)
        places.watcher = watcher
        let job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        watcher.allowed = false
        let waits = await places.save(job)
        XCTAssertEqual(waits, .notYet)
        XCTAssertEqual(places.all, [job], "what the owner saved is kept while iOS is still asking")
        watcher.allowed = true
        let saved = await places.save(job)
        XCTAssertEqual(saved, .yes)
        XCTAssertEqual(places.all.count, 1)
        let empty = await places.save(PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: " "))
        XCTAssertEqual(empty, .no)
        let now = Date.now
        XCTAssertNil(places.crossed(job.id, leaving: false, now: now), "arriving is not leaving")
        let started = try XCTUnwrap(places.crossed(job.id, leaving: true, now: now))
        XCTAssertNil(places.crossed(job.id, leaving: true, now: now + 60))
        XCTAssertNotNil(places.crossed(job.id, leaving: true, now: now + 700))
        places.miss(started)
        places.miss(started)
        XCTAssertEqual(PlaceJobs(file: file).missed(for: "one").count, 1, "kept, and once")
        places.remove(job.id)
        places.miss(started)
        XCTAssertTrue(places.missed(for: "one").isEmpty, "a removed job stays removed")
    }

    /// A folder that takes nothing new, as on a full phone.
    private func full(_ folder: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: folder.path)
    }

    func testPlacesSwitchedOffStayOffWhenTheFileCannotBeWritten() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "places-\(UUID().uuidString)")
        let file = folder.appending(path: "places.json")
        defer {
            try? full(folder, false)
            try? FileManager.default.removeItem(at: folder)
        }
        let places = PlaceJobs(file: file, settings: settings)
        places.watcher = watcher
        let reach = PhoneReach(data: phone, places: places, settings: settings)
        await flip(reach, .places)
        let job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        _ = await places.save(job)
        try full(folder, true)
        reach.turnOff(.places, for: "one")
        try full(folder, false)

        let next = PlaceJobs(file: file, settings: settings)
        next.watcher = watcher
        next.sync()
        XCTAssertTrue(watcher.watched.isEmpty)
        XCTAssertNil(next.crossed(job.id, leaving: true))
    }

    func testARemovedPlaceJobStaysRemovedWhenTheFileCannotBeWritten() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "places-\(UUID().uuidString)")
        let file = folder.appending(path: "places.json")
        defer {
            try? full(folder, false)
            try? FileManager.default.removeItem(at: folder)
        }
        let places = PlaceJobs(file: file, settings: settings)
        places.watcher = watcher
        let reach = PhoneReach(data: phone, places: places, settings: settings)
        await flip(reach, .places)
        let job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        _ = await places.save(job)
        try full(folder, true)
        places.remove(job.id)
        try full(folder, false)
        XCTAssertTrue(PlaceJobs(file: file, settings: settings).all.isEmpty)
        XCTAssertTrue(PlaceJobs(file: file).all.isEmpty, "and the file says so by now")
    }

    func testAPlaceJobThatCannotBeWrittenIsNotCalledSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "places-\(UUID().uuidString)")
        defer {
            try? full(folder, false)
            try? FileManager.default.removeItem(at: folder)
        }
        let places = PlaceJobs(file: folder.appending(path: "places.json"))
        places.watcher = watcher
        var job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        _ = await places.save(job)
        try full(folder, true)
        job.words = "Tell me what is closed"
        let saved = await places.save(job)
        XCTAssertEqual(saved, .notKept)
        XCTAssertEqual(places.all.map(\.words), ["Tell me what is open"], "it is still the job that starts")
    }

    func testADamagedFileOfPlacesIsNotWrittenOver() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "places-\(UUID().uuidString).json"), old = PlaceJobs.aside(file)
        defer { for one in [file, old] { try? FileManager.default.removeItem(at: one) } }
        let job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        let good = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
        let half = Data("{\"jobs\":[\(good),{\"id\":\"new\"}]}".utf8)
        try half.write(to: file)
        XCTAssertEqual(PlaceJobs(file: file).all.map(\.id), [job.id], "what can be read stays")
        XCTAssertEqual(try Data(contentsOf: old), half)
        XCTAssertEqual(PlaceJobs(file: file).all.map(\.id), [job.id], "and outlives the app")
        try Data("{".utf8).write(to: file)
        let places = PlaceJobs(file: file)
        XCTAssertTrue(places.all.isEmpty)
        XCTAssertEqual(try Data(contentsOf: old), Data("{".utf8))
        places.forget(computer: "one")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "forgotten is forgotten")
    }

    func testAJobAtAPlaceStartsOnlyForAnAITheOwnerAgreedTo() async {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let link = PlaceLink(), vault = MemoryVault([one])
        let job = PlaceJob(computer: "one", agent: "willow", spot: phone.spots[0], leaving: true, words: "Tell me what is open", outside: true)
        let early = await PlaceStart.start(job, vault: vault, settings: settings) { _ in link }
        XCTAssertEqual(early, .no)
        settings.set(["Acme"], forKey: "ai-allowed-one")
        let taken = await PlaceStart.start(job, vault: vault, settings: settings) { _ in link }
        XCTAssertEqual(taken, .yes)
        let sent = await link.sent
        XCTAssertEqual(sent, ["willow: Tell me what is open (outside)"])
        let gone = await PlaceStart.start(job, vault: MemoryVault(), settings: settings) { _ in link }
        XCTAssertEqual(gone, .no)
    }

    func testAJobWithoutAnAnswerIsUnconfirmedAndIsTriedUnderTheSameName() async throws {
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let link = PlaceLink(), vault = MemoryVault([one]), places = PlaceJobs()
        places.watcher = watcher
        settings.set(["Acme"], forKey: "ai-allowed-one")
        let job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        _ = await places.save(job)
        let first = try XCTUnwrap(places.crossed(job.id, leaving: true))
        XCTAssertNotNil(first.run)
        await link.fail(.unreachable)
        let lost = await PlaceStart.start(first, vault: vault, settings: settings) { _ in link }
        XCTAssertEqual(lost, .unconfirmed)
        await link.fail(.refused("No"))
        let refused = await PlaceStart.start(first, vault: vault, settings: settings) { _ in link }
        XCTAssertEqual(refused, .no)
        await link.fail(nil, slow: true)
        let slow = await PlaceStart.start(first, vault: vault, settings: settings, patience: .milliseconds(50)) { _ in link }
        XCTAssertEqual(slow, .unconfirmed)

        places.miss(first, unconfirmed: true)
        let missed = try XCTUnwrap(places.missed(for: "one").first)
        XCTAssertEqual(missed.unconfirmed, true)
        XCTAssertEqual(missed.run, first.run, "the computer knows it by this name")
        let later = try XCTUnwrap(places.crossed(job.id, leaving: true, now: .now + 700))
        XCTAssertNotEqual(later.run, first.run, "another crossing is another start")
        XCTAssertNil(later.unconfirmed)
    }

    func testPairingAgainKeepsTheSwitchesAndPlaceJobsAndDropsThoseOfNoComputer() async throws {
        let reach = made(), suite = "heron-tests-\(UUID().uuidString)"
        let one = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), pushKeys: OfficeKeys(), signer: OpenSigner(), settings: settings,
                               outbox: Outbox(folder: FileManager.default.temporaryDirectory.appending(path: suite)),
                               reach: reach, connect: { _ in DemoLink() })
        defer { model.pause() }
        await flip(reach, .calendar)
        await flip(reach, .places)
        let job = PlaceJob(computer: "one", spot: phone.spots[0], leaving: true, words: "Tell me what is open")
        _ = await reach.places.save(job)
        reach.places.miss(job)
        _ = await reach.places.save(PlaceJob(computer: "gone", spot: phone.spots[0], leaving: true, words: "Nobody can do this"))

        model.resume()
        XCTAssertEqual(reach.places.all.map(\.computer), ["one"])
        XCTAssertEqual(watcher.watched.map(\.computer), ["one"], "iOS no longer watches for it")

        try model.keep(Computer(id: "two", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k2"))
        XCTAssertEqual(reach.places.jobs(for: "two").map(\.id), [job.id])
        XCTAssertEqual(reach.places.missed(for: "two").map(\.id), [job.id])
        XCTAssertEqual(watcher.watched.map(\.computer), ["two"])
        XCTAssertTrue(reach.isOn(.calendar, for: "two") && reach.isOn(.places, for: "two"))
        XCTAssertFalse(reach.isOn(.calendar, for: "one"))
    }

    func testTheWordsForACalendar() throws {
        var day = Calendar(identifier: .gregorian)
        day.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))
        let start = try XCTUnwrap(PhoneTime("2027-01-07 10:00", calendar: day)).date
        XCTAssertNil(PhoneTime("tomorrow"))
        XCTAssertEqual(PhoneTime("2027-01-07", calendar: day)?.wholeDay, true)
        XCTAssertEqual(ReachWords.line(Entry(title: "Design\nreview", start: start, end: start + 3600, place: "Room 2", list: "Work"), calendar: day), "Thu 2027-01-07 10:00 to 11:00: Design review, at Room 2 (Work)")
        XCTAssertEqual(ReachWords.line(Entry(title: "Trip", start: start, end: start + 2 * 86_400, allDay: true), calendar: day), "Thu 2027-01-07 to Sat 2027-01-09, all day: Trip")
        let many = ReachWords.list(Array(repeating: Entry(title: "x"), count: 160), none: "", calendar: day)
        XCTAssertTrue(many.hasSuffix("There are 10 more."))
    }

    func testAQuestionFromTheComputerIsRead() throws {
        let line = #"{"type":"phone_ask","ask":{"id":"a","what":"calendar","from":null,"to":null,"name":""}}"#
        XCTAssertEqual(try Wire.decode(HeronEvent.self, Data(line.utf8)).ask, PhoneAsk(id: "a", what: "calendar", name: ""))
        let said = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PhoneAnswer.no("a", .off))) as? [String: String]
        XCTAssertEqual(said, ["id": "a", "state": "no", "why": "off"])
    }

    func testAPlaceThatIOSStoppedWatchingIsSaid() async throws {
        let reach = made()
        await flip(reach, .places)
        phone.allowed = false
        XCTAssertTrue(reach.isBlocked(.places, for: "one"))
    }

    func testAJobAtAPlaceInTheDemoAsksForTheJobAlone() async throws {
        let model = PhoneModel(vault: MemoryVault(), settings: settings, reach: made())
        model.choose(PhoneModel.demoID)
        model.resume()
        await until("connected") { model.status == .awake }
        await model.send("When I arrive at the office, tell me what is open")
        await until("a question") { model.reach.question != nil }
        model.reach.answer(.yes)
        let proposed = await draft(model.reach)
        let job = try XCTUnwrap(proposed)
        XCTAssertEqual(job.words, "tell me what is open")
        model.reach.answer(.no)
    }

    func testTheDemoShowsWhatACalendarQuestionIsLike() async {
        let model = PhoneModel(vault: MemoryVault(), settings: settings, reach: made())
        model.choose(PhoneModel.demoID)
        model.resume()
        await until("connected") { model.status == .awake }
        await model.send("What is on my calendar?")
        await until("a question") { model.reach.question != nil }
        XCTAssertEqual(model.reach.question, .use(.calendar, readers: ""), "in the demo it goes to nobody")
        model.reach.answer(.yes)
        await until("the answer") { model.transcript?.lines.last?.text.contains("Dentist") == true }
    }
}

/// Takes jobs, and says whose AI reads them.
private actor PlaceLink: HeronLink {
    var sent: [String] = []
    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true, ai: ["Acme"]) }
    func today() throws -> Today { throw LinkError.unreachable }
    func workers() throws -> [Worker] { throw LinkError.unreachable }
    func conversations() throws -> [Conversation] { throw LinkError.unreachable }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() throws -> [Need] { throw LinkError.unreachable }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) -> String { sent.append("\(message.agent ?? "heron"): \(message.text)"); return "s" }
    private var failure: LinkError?, slow = false
    func fail(_ error: LinkError?, slow: Bool = false) { (failure, self.slow) = (error, slow) }
    func start(_ job: PlaceJob) async throws {
        if slow { try await Task.sleep(for: .seconds(30)) }
        if let failure { throw failure }
        sent.append("\(job.agent): \(job.words)\(job.outside ? " (outside)" : "")")
    }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}
