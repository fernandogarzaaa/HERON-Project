import XCTest
import SwiftUI
import SceneKit
import simd
import HeronAvatar
import HeronCore
@testable import HeronVisit
@testable import HeronUI

/// The Office page: what it reads from the core, where it puts each agent, and saving a look.
@MainActor
final class OfficeTests: XCTestCase {
    private nonisolated static let answer = Data(#"""
    {"agents":[
      {"id":"heron","name":"Heron","look":{"body":"heron","color":"slate","outfit":"clay","skin":"s2","hat":"none","glasses":"none","desk":"plant"},"saved":true,"state":"talking","session_id":"t1","tool":null,"detail":null,"team":true,"outside":false},
      {"id":"mango","name":"Mango","look":{"body":"robot","color":"reed","outfit":"sky","skin":"s2","hat":"headphones","glasses":"none","desk":"lamp"},"saved":true,"state":"waiting","session_id":"t1","tool":"write_file","detail":"src/switch.css","team":true,"outside":false},
      {"id":"ada","name":"Ada","look":{"body":"person","color":"night","outfit":"rose","skin":"s3","hat":"none","glasses":"round","desk":"books"},"saved":true,"state":"working","session_id":"s2","tool":"edit_file","detail":"notes/plan.md","team":false,"outside":true},
      {"id":"juno","name":"Juno","look":{"body":"cat","color":"rose","outfit":"lagoon","skin":"s2","hat":"party","glasses":"shades","desk":"duck"},"saved":true,"state":"idle","session_id":null,"tool":null,"detail":null,"team":false,"outside":false},
      {"id":"account:x","name":"Gemini","look":{"body":"robot","color":"cream","outfit":"clay"},"saved":false,"state":"dancing","session_id":"t1","tool":null,"detail":null,"team":true,"outside":false}],
     "board":{"session_id":"t1","title":"Add a dark mode switch","busy":true,"tasks":[
      {"title":"Build the switch","owner":"Mango","state":"doing"},{"title":"Check the colours","owner":"Heron","state":"done"}]}}
    """#.utf8)

    private func makeModel() async throws -> (PreviewCoreClient, AppModel) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptOffice { request in request == .now ? Self.answer : Data("{}".utf8) }
        return (client, AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam"))
    }

    private func settle(_ stage: OfficeStage, seconds: Float) {
        for _ in 0..<Int(seconds * 30) { stage.frame(1 / 30) }
    }

    func test_officeIsItsOwnPageRightAfterAgentsAndTakesNoShortcut() async throws {
        let pages = Destination.allCases
        XCTAssertEqual(pages.firstIndex(of: .office), pages.firstIndex(of: .agents).map { $0 + 1 })
        XCTAssertEqual(Destination.office.title, "Office")
        XCTAssertNil(Destination.office.shortcutDigit)
        XCTAssertEqual(Destination.runs.shortcutDigit, 9)
    }

    func test_theCoresAnswerIsReadAndAnUnknownStateIsFree() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        XCTAssertEqual(model.office.loadState, .loaded)
        XCTAssertEqual(model.office.now.agents.map(\.state), [.talking, .waiting, .working, .idle, .idle])
        XCTAssertEqual(model.office.now.agents[4].look.desk, "plant", "a missing choice is the plain one")
        XCTAssertEqual(model.office.now.board?.tasks.count, 2)
        XCTAssertEqual(OfficeWords.tag(model.office.now.agents[1]), "Wants to write a file")
        XCTAssertEqual(OfficeWords.tag(model.office.now.agents[2]), "Editing plan.md")
        XCTAssertTrue(OfficeWords.sentence(model.office.now.agents[2]).contains("outside"))
    }

    func test_aLookIsWornAtOnceAndSavedOnTheAgent() async throws {
        let (client, model) = try await makeModel()
        let sent = Sent()
        client.interceptOffice { request in
            if case .replaceLook = request { await sent.add(request); throw CoreError.failed("disk full") }
            if request == .looks { return Data(#"{"looks":[{"id":"juno","name":"Juno","look":{"body":"cat","color":"rose","outfit":"lagoon","skin":"s2","hat":"party","glasses":"shades","desk":"duck"}}]}"#.utf8) }
            return Self.answer
        }
        await model.office.load()
        model.office.pickedID = "juno"
        var look = try XCTUnwrap(model.office.picked?.look)
        let shown = look
        look.hat = "cap"
        await model.office.wear(look)
        let asked = await sent.all
        XCTAssertEqual(asked, [.replaceLook(agent: "juno", expected: shown, next: look)])
        XCTAssertNotNil(model.looks.failure(for: "juno"), "a look that was not saved says so")
        XCTAssertEqual(model.office.picked?.look.hat, "party", "and the saved one is back")
        model.office.pickedID = "account:x"
        await model.office.wear(look)
        let after = await sent.all
        XCTAssertEqual(after.count, 1, "a model that is not a saved agent can't be dressed")
    }

    func test_agentsGoWhereTheirWorkIs() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        let stage = OfficeStage(night: false, still: false)
        var now = model.office.now
        stage.update(now)
        settle(stage, seconds: 1)
        XCTAssertTrue(stage.room.waits.contains(try XCTUnwrap(stage.whereabouts(of: "mango")?.spot)), "who needs you is on the mat")
        XCTAssertTrue(stage.room.seats.contains(try XCTUnwrap(stage.whereabouts(of: "heron")?.spot)), "a team is at its table")
        XCTAssertTrue(stage.room.desks.map(\.spot).contains(try XCTUnwrap(stage.whereabouts(of: "ada")?.spot)), "work is done at a desk")
        XCTAssertTrue(stage.room.rests.contains(try XCTUnwrap(stage.whereabouts(of: "juno")?.spot)), "the free ones rest")

        now.agents[1].state = .working
        now.agents[2].state = .waiting
        stage.update(now)
        XCTAssertTrue(try XCTUnwrap(stage.whereabouts(of: "ada")?.walks), "she walks there")
        settle(stage, seconds: 14)
        let ada = try XCTUnwrap(stage.whereabouts(of: "ada"))
        XCTAssertFalse(ada.walks)
        XCTAssertEqual(simd_distance(ada.at, try XCTUnwrap(ada.spot?.at)), 0, accuracy: 0.01)
        XCTAssertTrue(stage.room.waits.contains(try XCTUnwrap(ada.spot)))
        XCTAssertTrue(stage.room.seats.contains(try XCTUnwrap(stage.whereabouts(of: "mango")?.spot)))
    }

    func test_aClickOnSomeoneFindsThemWhereTheyStandNow() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        let stage = OfficeStage(night: false, still: false)
        stage.resize(CGSize(width: 1200, height: 760))
        stage.update(model.office.now)
        settle(stage, seconds: 14)
        for id in ["mango", "ada"] {
            let at = try XCTUnwrap(stage.tags().first { $0.id == id }?.point)
            // Just under the name is the head.
            XCTAssertEqual(stage.person(at: CGPoint(x: at.x, y: at.y + 4)), id)
        }
        XCTAssertNil(stage.person(at: CGPoint(x: 1, y: 1)), "nobody stands outside the room")
    }

    func test_whoSpeaksShowsItWhereTheyAreAndWaitingComesFirst() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        let stage = OfficeStage(night: false, still: false)
        stage.update(model.office.now)
        settle(stage, seconds: 1)
        let couch = try XCTUnwrap(stage.whereabouts(of: "juno")?.spot)

        model.route(CoreEvent(seq: 1, sessionID: "", kind: .agentVoice(agentID: "juno", state: .speaking)))
        model.route(CoreEvent(seq: 2, sessionID: "", kind: .agentVoice(agentID: "ada", state: .listening)))
        model.route(CoreEvent(seq: 3, sessionID: "", kind: .agentVoice(agentID: "mango", state: .speaking)))
        let heard = model.office.now.hearing(model.agents.voices)
        XCTAssertEqual(heard.agents.map(\.state), [.talking, .waiting, .listening, .talking, .idle])
        XCTAssertEqual(heard.agents.map(OfficeWords.tag), ["Writing a reply", "Wants to write a file", "Listening to you", "Speaking", ""])
        stage.update(heard)
        settle(stage, seconds: 3)
        XCTAssertEqual(try XCTUnwrap(stage.whereabouts(of: "juno")?.spot), couch, "nobody walks off to speak")

        model.route(CoreEvent(seq: 4, sessionID: "", kind: .agentVoice(agentID: "juno", state: .idle)))
        XCTAssertEqual(model.office.now.hearing(model.agents.voices).agents[3].state, .idle)
    }

    /// Three free agents and a talk between two of them.
    private func chatting(id: Int = 1) -> OfficeNow {
        OfficeNow(agents: ["juno", "ada", "mango"].map { OfficeNow.Agent(id: $0, name: $0.capitalized) },
                  talk: .init(id: id, place: "pond", lines: [.init(agent: "juno", says: "The fish waved at me."), .init(agent: "ada", says: "Wave back!")]))
    }

    func test_twoFreeAgentsMeetSayOneLineEachAndPart() throws {
        let stage = OfficeStage(night: false, still: false)
        let pond = try XCTUnwrap(stage.room.chats["pond"]), now = chatting()
        stage.update(now)
        XCTAssertEqual(stage.whereabouts(of: "juno")?.spot, pond[0])
        XCTAssertEqual(stage.whereabouts(of: "ada")?.spot, pond[1])
        var said: [String] = []
        for _ in 0..<(30 * 30) {
            stage.frame(1 / 30)
            let bubbles = stage.tags().filter { !$0.bubble.isEmpty }
            XCTAssertLessThanOrEqual(bubbles.count, 1, "one speaks at a time")
            if let line = bubbles.first?.bubble, said.last != line {
                XCTAssertEqual(stage.whereabouts(of: "juno")?.walks, false, "nobody speaks on the way")
                said.append(line)
            }
        }
        XCTAssertEqual(said, ["The fish waved at me.", "Wave back!"])
        XCTAssertFalse(pond.contains(try XCTUnwrap(stage.whereabouts(of: "juno")?.spot)), "they go on resting")
        stage.update(now)
        XCTAssertNotEqual(stage.whereabouts(of: "juno")?.spot, pond[0], "a talk is shown once")
    }

    func test_workAndTheOwnerComeBeforeSmallTalk() throws {
        let stage = OfficeStage(night: false, still: false)
        let pond = try XCTUnwrap(stage.room.chats["pond"])
        var now = chatting()
        stage.update(now)
        now.agents[0].state = .waiting
        stage.update(now)
        XCTAssertTrue(stage.room.waits.contains(try XCTUnwrap(stage.whereabouts(of: "juno")?.spot)))
        XCTAssertFalse(pond.contains(try XCTUnwrap(stage.whereabouts(of: "ada")?.spot)), "the other one does not wait")

        stage.update(chatting(id: 2))
        XCTAssertEqual(stage.whereabouts(of: "ada")?.spot, pond[1])
        stage.select("ada")
        XCTAssertNotEqual(stage.whereabouts(of: "ada")?.spot, pond[1], "who is chosen turns to the owner")

        let calm = OfficeStage(night: false, still: true)
        calm.update(chatting())
        XCTAssertFalse(pond.contains(try XCTUnwrap(calm.whereabouts(of: "juno")?.spot)), "Reduce Motion: nobody walks over")
    }

    func test_nobodyChatsWhileTheRoomIsChanged() throws {
        let stage = OfficeStage(night: false, still: false)
        let pond = try XCTUnwrap(stage.room.chats["pond"])
        stage.update(chatting())
        XCTAssertEqual(stage.whereabouts(of: "juno")?.spot, pond[0])
        stage.isChanging = true
        XCTAssertFalse(pond.contains(try XCTUnwrap(stage.whereabouts(of: "juno")?.spot)), "the talk ends")
        stage.update(chatting(id: 2))
        XCTAssertFalse(pond.contains(try XCTUnwrap(stage.whereabouts(of: "juno")?.spot)), "and no other one starts")
        stage.isChanging = false
        stage.update(chatting(id: 3))
        XCTAssertEqual(stage.whereabouts(of: "juno")?.spot, pond[0])
    }

    func test_theChatPlacesAreFreeAndCanBeReached() throws {
        let planner = OfficePlanner.shared
        let room = OfficeRoom(try XCTUnwrap(planner.build(planner.first, rows: 3, night: false)), night: false)
        XCTAssertEqual(Set(room.chats.keys), ["coffee", "pond", "lounge"])
        for (place, pair) in room.chats {
            XCTAssertEqual(pair.count, 2)
            XCTAssertEqual(simd_distance(pair[0].at, pair[1].at), 1.04, accuracy: 0.1, place)
            for spot in pair {
                XCTAssertTrue(room.paths.isOpen(spot.at), "\(place) is inside the furniture")
                XCTAssertFalse(room.paths.way(from: room.waits[0].from, to: spot.from).isEmpty, place)
            }
        }
    }

    func test_ranksAndMannersAreReadAndAMannerIsSaved() async throws {
        let (client, model) = try await makeModel()
        let sent = Sent()
        client.interceptOffice { request in
            if case .manner = request { await sent.add(request); throw CoreError.failed("disk full") }
            return Data(#"""
            {"agents":[{"id":"juno","name":"Juno","look":{},"saved":true,"state":"idle","team":false,"outside":false,"manner":"dry",
              "rank":{"kind":"email","kind_name":"Email","level":2,"title":"Letter opener","jobs":4,"next":6}}],
             "board":null,"talk":{"id":7,"place":"coffee","lines":[{"agent":"juno","says":"Hi."},{"agent":"heron","says":"Hello."}]}}
            """#.utf8)
        }
        await model.office.load()
        let juno = try XCTUnwrap(model.office.now.agents.first)
        XCTAssertEqual(OfficeWords.tag(juno), "Letter opener")
        XCTAssertEqual(OfficeWords.known(juno.rank), "Letter opener. Level 2 at email, with 4 finished. 2 more to level 3.")
        XCTAssertEqual(OfficeWords.known(nil), "New here. The first finished job brings a first level.")
        XCTAssertEqual(model.office.now.talk?.lines.count, 2)
        model.office.pickedID = "juno"
        await model.office.setManner("calm")
        let asked = await sent.all
        XCTAssertEqual(asked, [.manner(agent: "juno", "calm")])
        XCTAssertEqual(model.office.now.agents.first?.manner, "dry", "what was not saved is put back")
        XCTAssertEqual(model.office.mannerFailure?.agent, "juno")
    }

    func test_reducedMotionPutsEveryoneInPlaceAndThenStaysStill() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        let stage = OfficeStage(night: false, still: true)
        stage.update(model.office.now)
        stage.frame(1 / 60)
        XCTAssertFalse(stage.stale, "nothing is left to draw")
        XCTAssertFalse(stage.isBusy)
        let juno = try XCTUnwrap(stage.whereabouts(of: "juno"))
        settle(stage, seconds: 90)
        XCTAssertEqual(stage.whereabouts(of: "juno")?.at, juno.at, "no one wanders")
    }

    func test_thereIsAWayBetweenAllPlacesInEveryStyle() throws {
        let planner = OfficePlanner.shared
        for style in planner.choices.styles {
            let plan = planner.style(planner.first, style.key, furniture: true)
            checkWays(OfficeRoom(try XCTUnwrap(planner.build(plan, rows: 3, night: false), style.key), night: false), style.key)
        }
    }

    private func checkWays(_ room: OfficeRoom, _ style: String) {
        XCTAssertEqual(room.desks.count, 12, style)
        let spots = room.desks.map(\.spot) + room.seats + room.rests + room.waits
        let start = room.waits[0].from
        for spot in spots {
            let way = room.paths.way(from: start, to: spot.from)
            if simd_distance(start, spot.from) > 0.5 { XCTAssertFalse(way.isEmpty, "\(style): no way to \(spot.from)") }
            var from = way.first ?? start
            for to in way.dropFirst() {
                for step in 0...20 { XCTAssertTrue(room.paths.isOpen(from + (to - from) * (Float(step) / 20)), "\(style): through the furniture near \(to)") }
                from = to
            }
        }
    }

    func test_aDescribedLookIsATryOnUntilItIsKept() async throws {
        let (client, model) = try await makeModel()
        let sent = Sent()
        client.interceptOffice { request in
            switch request {
            case .now: return Self.answer
            case .looks: return Data(#"{"looks":[{"id":"heron","name":"Heron","look":{}},{"id":"juno","name":"Juno","look":{"body":"cat","color":"rose","outfit":"lagoon","skin":"s2","hat":"party","glasses":"shades","desk":"duck"}}]}"#.utf8)
            case .describe:
                await sent.add(request)
                return Data(##"{"look":{"body":"fox","color":"#b5452c","wear":"cape"},"note":"Gold is kept for what waits for you."}"##.utf8)
            case .replaceLook:
                await sent.add(request)
                return Data(##"{"id":"juno","name":"Juno","look":{"body":"fox","build":"regular","color":"#b5452c","outfit":"clay","skin":"s2","hair":"short","face":"none","wear":"cape","hat":"none","glasses":"none","mark":"none","desk":"plant"}}"##.utf8)
            default:
                await sent.add(request)
                return Data("{}".utf8)
            }
        }
        await model.office.load()
        await model.looks.load()
        model.office.pickedID = "juno"
        await model.looks.describe("  a red fox with a cape ", for: "juno")
        let asked = await sent.all
        XCTAssertEqual(asked, [.describe(agent: "juno", words: "a red fox with a cape")], "nothing is saved yet")
        let fox = try XCTUnwrap(model.looks.preview)
        XCTAssertEqual(fox.look.body, "fox")
        XCTAssertEqual(fox.note, "Gold is kept for what waits for you.")
        XCTAssertEqual(model.office.shown.agents[3].look, fox.look, "the character tries it on")
        XCTAssertEqual(model.office.now.agents[3].look.body, "cat")
        XCTAssertEqual(model.looks.look(of: "juno")?.body, "cat", "other pages show the saved one")

        await model.looks.describe("bluer", for: "juno")
        let again = await sent.all.last
        XCTAssertEqual(again, .describe(agent: "juno", words: "bluer", from: fox.look), "it goes on from the try-on")

        model.looks.undo()
        XCTAssertEqual(model.office.shown, model.office.now)

        await model.looks.describe("a red fox with a cape", for: "juno")
        let cat = model.office.now.agents[3].look
        await model.office.wear(fox.look)
        XCTAssertNil(model.looks.preview)
        XCTAssertEqual(model.looks.look(of: "juno"), fox.look)
        let last = await sent.all.last
        XCTAssertEqual(last, .replaceLook(agent: "juno", expected: cat, next: fox.look))
    }

    func test_aDescriptionThatFailsSaysSoAndChangesNothing() async throws {
        let (client, model) = try await makeModel()
        client.interceptOffice { request in
            if case .describe = request { throw CoreError.failed("The model did not answer.") }
            return Self.answer
        }
        await model.looks.describe("a frog", for: "heron")
        XCTAssertNil(model.looks.preview)
        XCTAssertNil(model.looks.asking)
        XCTAssertTrue(try XCTUnwrap(model.looks.failure(for: "heron")).contains("The model did not answer."))
        XCTAssertNil(model.looks.failure(for: "juno"), "it belongs to Heron")
        await model.looks.describe("   ", for: "heron")
        XCTAssertNotNil(model.looks.failure(for: "heron"), "empty words ask nothing")
    }

    func test_resyncWhileOpenReloadsVisitFinish() async throws {
        let (client, _) = try await makeModel()
        let sent = Sent()
        client.interceptOffice { request in
            if request == .now { return Self.answer }
            if request == .visit { await sent.add(request) }
            return nil
        }
        let office = OfficeStore(client: client)
        let watch = Task { await office.watch() }
        defer { watch.cancel() }
        for _ in 0..<300 {
            let seen = await sent.all
            if !seen.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(office.visit.record.finish, .satin)
        _ = try await client.office(.replaceFinish(expected: .satin, next: .wood))
        office.handle(CoreEvent(kind: .resync(oldest: 1)))
        for _ in 0..<300 where office.visit.record.finish != .wood {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(office.visit.record.finish, .wood)
    }

    func test_heronsLookReachesEveryAvatarAndAnAgentIsFoundByName() async throws {
        let (client, model) = try await makeModel()
        XCTAssertEqual(model.looks.shown.heron, AgentLook(), "the first Heron, until the core answers")
        client.interceptOffice { _ in
            Data(#"{"looks":[{"id":"heron","name":"Heron","look":{"hat":"crown"}},{"id":"a1","name":"Ada","look":{"body":"owl"}}]}"#.utf8)
        }
        await model.looks.load()
        XCTAssertEqual(model.looks.shown.heron.hat, "crown")
        XCTAssertEqual(model.looks.shown.look(id: "a1")?.body, "owl")
        XCTAssertEqual(model.looks.shown.look(named: "Ada")?.body, "owl")
        XCTAssertNil(model.looks.shown.look(named: "Gemini"))
    }

    func test_anAvatarMovesOnlyWhileHeronDoesSomething() {
        for state in AvatarState.allCases {
            let busy = state == .thinking || state == .speaking || state == .awaitingApproval
            XCTAssertEqual(AvatarView.moves(state, size: 36, still: false), busy)
            XCTAssertFalse(AvatarView.moves(state, size: 28, still: false), "a small one is a picture")
            XCTAssertFalse(AvatarView.moves(state, size: 64, still: true), "Reduce Motion is respected")
        }
    }

    // MARK: The owner's own room

    func test_theRoomIsLoadedChangedUndoneAndSavedWithOnlyWhatDiffers() async throws {
        let (client, model) = try await makeModel()
        let sent = Sent()
        client.interceptOffice { request in
            if request == .room { return Data(#"{"plan":{"style":"seaside"}}"#.utf8) }
            await sent.add(request)
            return Data("{}".utf8)
        }
        let room = model.office.room
        room.edit()
        XCTAssertFalse(room.isEditing, "a room that was not read yet can't be changed, so it is never written over")
        await room.load()
        XCTAssertEqual(room.plan?.style, "seaside")
        room.edit()
        XCTAssertFalse(room.canUndo)
        XCTAssertFalse(room.isArranged)

        room.style("cabin")
        XCTAssertEqual(room.plan?.style, "cabin")
        room.undo()
        XCTAssertEqual(room.plan?.style, "seaside")
        room.redo()
        XCTAssertEqual(room.plan?.style, "cabin")
        await room.settle()
        let saved = await sent.all
        XCTAssertEqual(saved.count, 1, "the changes in between are not sent")
        guard case .arrange(let plan)? = saved.first else { return XCTFail("nothing was saved") }
        XCTAssertEqual(try JSONSerialization.jsonObject(with: plan) as? [String: String], ["style": "cabin"])
        room.finish()
        XCTAssertFalse(room.isEditing)
        XCTAssertFalse(room.canUndo)
    }

    func test_furnitureIsAddedMovedAndTakenOutButDesksStay() async throws {
        let (client, model) = try await makeModel()
        client.interceptOffice { $0 == .room ? Data(#"{"plan":{"style":"lakeside"}}"#.utf8) : Data("{}".utf8) }
        let room = model.office.room
        await room.load()
        room.edit()
        let before = room.standing.count
        room.add("beanbag")
        let bag = try XCTUnwrap(room.pickedPiece, "a new piece is chosen, ready to be moved")
        XCTAssertEqual(bag.kind, "beanbag")
        XCTAssertEqual(room.standing.count, before + 1)
        XCTAssertTrue(room.isArranged)

        let desk = try XCTUnwrap(room.standing.first { $0.kind == "desk" })
        let here = room.plan
        XCTAssertFalse(room.move(bag.id, x: desk.x, z: desk.z), "not on top of a desk")
        XCTAssertFalse(room.note.isEmpty, "and it says why")
        XCTAssertEqual(room.plan, here)

        room.paint("#ffd700")
        XCTAssertNotEqual(room.pickedPiece?.color, "#ffd700", "gold is kept for who waits")
        room.remove()
        XCTAssertNil(room.picked)
        XCTAssertEqual(room.standing.count, before)
        room.pick(desk.id)
        room.remove()
        XCTAssertTrue(room.standing.contains { $0.id == desk.id }, "agents need their desks")
    }

    func test_wordsChangeTheRoomAndAFailureChangesNothing() async throws {
        let (client, model) = try await makeModel()
        let room = model.office.room
        client.interceptOffice { request in
            switch request {
            case .room: return Data(#"{"plan":{"style":"lakeside"}}"#.utf8)
            case .redecorate(let words, _):
                if words == "fail" { throw CoreError.failed("The model did not answer.") }
                return words == "nothing" ? Data(#"{"change":null,"note":"Heron can't change the weather."}"#.utf8) : Data(#"{"change":{"style":"loft","add":[{"kind":"pingpong"}]},"note":""}"#.utf8)
            default: return Data("{}".utf8)
            }
        }
        await room.load()
        room.edit()
        let first = room.plan
        let failed = await room.ask("fail")
        XCTAssertFalse(failed)
        XCTAssertTrue(try XCTUnwrap(room.failure).contains("The model did not answer."))
        let same = await room.ask("nothing")
        XCTAssertFalse(same)
        XCTAssertEqual(room.note, "Heron can't change the weather.")
        XCTAssertEqual(room.plan, first)
        let changed = await room.ask("a loft with a ping-pong table")
        XCTAssertTrue(changed)
        XCTAssertEqual(room.plan?.style, "loft")
        XCTAssertTrue(room.standing.contains { $0.kind == "pingpong" })
        XCTAssertFalse(room.isAsking)
        room.undo()
        XCTAssertEqual(room.plan, first, "one Undo takes it all back")
    }

    func test_aRoomThatWasNotSavedSaysSoAndIsTriedAgain() async throws {
        let (client, model) = try await makeModel()
        let room = model.office.room
        client.interceptOffice { request in
            if request == .room { return Data(#"{"plan":{"style":"lakeside"}}"#.utf8) }
            throw CoreError.failed("disk full")
        }
        await room.load()
        room.edit()
        room.style("garden")
        await room.settle()
        XCTAssertNotNil(room.failure)
        let sent = Sent()
        client.interceptOffice { request in
            await sent.add(request)
            return Data("{}".utf8)
        }
        await room.load()
        XCTAssertEqual(room.plan?.style, "garden", "what is on screen is newer than what the core has")
        await room.settle()
        let again = await sent.all
        XCTAssertEqual(again.count, 1)
        XCTAssertNil(room.failure)
    }

    func test_agentsKeepTheirPlacesWhenTheRoomChanges() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        let stage = OfficeStage(night: false, still: false)
        stage.update(model.office.now)
        settle(stage, seconds: 1)
        let desk = try XCTUnwrap(stage.whereabouts(of: "ada")?.spot)
        var plan = stage.plan
        plan.wallColor = "mint"
        stage.arrange(plan)
        XCTAssertEqual(stage.whereabouts(of: "ada")?.spot, desk)
        stage.arrange(OfficePlanner.shared.style(plan, "space", furniture: true))
        settle(stage, seconds: 1)
        XCTAssertTrue(stage.room.waits.contains(try XCTUnwrap(stage.whereabouts(of: "mango")?.spot)))
        XCTAssertTrue(stage.room.desks.map(\.spot).contains(try XCTUnwrap(stage.whereabouts(of: "ada")?.spot)))
    }

    func test_aSmallerTeamStillHasADeskEach() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        var now = model.office.now
        let one = try XCTUnwrap(now.agents.first { $0.id == "ada" })
        now.agents = (0..<12).map { i in
            var agent = one
            agent.id = "a\(i)"
            return agent
        }
        let stage = OfficeStage(night: false, still: true)
        stage.update(now)
        XCTAssertEqual(stage.room.desks.count, 12)
        // The ones at the front leave, so everyone who stays had a desk further back or beyond the smaller room.
        now.agents.removeFirst(6)
        stage.update(now)
        stage.frame(1 / 60)
        XCTAssertEqual(stage.room.desks.count, 8)
        let keys = try now.agents.map { try XCTUnwrap(stage.whereabouts(of: $0.id)?.spot).key }
        XCTAssertEqual(Set(keys).count, 6, "nobody shares a desk")
        now.agents = []
        stage.update(now)
        stage.frame(1 / 60)
    }

    func test_aPieceIsFoundUnderThePointerAndTheFloorBehindIt() async throws {
        let stage = OfficeStage(night: false, still: true)
        stage.resize(CGSize(width: 1200, height: 760))
        stage.frame(1 / 60)
        let bounds = stage.room.bounds
        var found: Set<String> = []
        for x in stride(from: 20, to: 1200, by: 20) {
            for y in stride(from: 20, to: 760, by: 20) {
                if let id = stage.piece(at: CGPoint(x: x, y: y)) { found.insert(id) }
            }
        }
        XCTAssertGreaterThan(found.count, stage.room.standing.count / 2)
        XCTAssertTrue(found.isSubset(of: Set(stage.room.standing.map(\.id))))
        let floor = try XCTUnwrap(stage.ground(at: CGPoint(x: 600, y: 420), hanging: false))
        XCTAssertNil(floor.wall)
        XCTAssertEqual(floor.place.y, 0, accuracy: 0.001)
        XCTAssertTrue((bounds.x0...bounds.x1).contains(floor.place.x) && (bounds.z0...bounds.z1).contains(floor.place.z), "the middle of the view is the room")
        XCTAssertNotNil(try XCTUnwrap(stage.ground(at: CGPoint(x: 700, y: 120), hanging: true)).wall)
    }

    func test_theSunComesInThroughTheWindowsAndTheRoomStandsOnGround() throws {
        let stage = OfficeStage(night: false, still: true)
        // The windows are in the back wall, towards -z.
        XCTAssertLessThan(OfficeRoom.windowSun.z, 0, "the light through the windows comes from behind them")
        XCTAssertGreaterThan(OfficeRoom.windowSun.y, 0, "and from above")
        let shell = try XCTUnwrap(stage.room.node.childNodes.first?.childNodes.first?.geometry?.firstMaterial)
        XCTAssertTrue(shell.shaderModifiers?[.fragment]?.contains("officeWindowSun") ?? false, "the floor shows the windows' light")
        let ground = try XCTUnwrap(stage.room.node.childNode(withName: "ground", recursively: false))
        XCTAssertEqual(ground.geometry?.firstMaterial?.lightingModel, .constant, "a painted shadow only: no shadow of the whole room")
    }

    private func everyNode(_ node: SCNNode) -> [SCNNode] { [node] + node.childNodes(passingTest: { _, _ in true }) }

    func test_theModelledFurnitureKeepsEveryPieceAndStaysLight() throws {
        let planner = OfficePlanner.shared
        let built = try XCTUnwrap(planner.build(planner.first, rows: 2, night: false))
        let was = OfficeModels.isOn
        defer { OfficeModels.isOn = was }

        OfficeModels.isOn = true
        let room = OfficeRoom(built, night: false)
        for piece in built.pieces {
            XCTAssertNotNil(room.node.childNode(withName: "piece:" + piece.id, recursively: false), piece.kind)
        }
        XCTAssertNotNil(room.node.childNode(withName: "model.desk", recursively: true))
        var triangles = 0
        for node in everyNode(room.node) {
            for element in node.geometry?.elements ?? [] where element.primitiveType == .triangles { triangles += element.primitiveCount }
        }
        XCTAssertLessThan(triangles, 160_000)

        OfficeModels.isOn = false
        let plain = OfficeRoom(built, night: false)
        XCTAssertFalse(everyNode(plain.node).contains { $0.name?.hasPrefix("model.") == true }, "switched off, the room is as it was")
    }

    func test_heronEatsATreatInTheTeamsOffice() async throws {
        let (_, model) = try await makeModel()
        await model.office.load()
        for still in [false, true] {
            let stage = OfficeStage(night: false, still: still, drawsAtOnce: true)
            stage.resize(CGSize(width: 1200, height: 760))
            stage.update(model.office.now)
            settle(stage, seconds: 8)
            stage.feed("nobody", .berryTart)
            XCTAssertNil(stage.scene.rootNode.childNode(withName: "treat:berry-tart", recursively: true))
            stage.feed("heron", .berryTart)
            XCTAssertNotNil(stage.scene.rootNode.childNode(withName: "treat:berry-tart", recursively: true))
            settle(stage, seconds: 1)
            XCTAssertTrue(stage.isBusy)
            XCTAssertEqual(stage.stale, still, "with Reduce Motion it is drawn only when something changed")
            settle(stage, seconds: 10)
            XCTAssertNil(stage.scene.rootNode.childNode(withName: "treat:berry-tart", recursively: true))
            XCTAssertFalse(stage.stale)
        }
    }

    // MARK: Pictures for a reviewer, when `HERON_PROOF_DIR` names a folder

    private func proofDir() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func test_renderTheRoom() async throws {
        let dir = try proofDir()
        let (_, model) = try await makeModel()
        await model.office.load()
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            for picked in [nil, "mango", "ada", "juno"] as [String?] {
                let canvas = OfficeCanvas(night: dark, still: false, drawsAtOnce: true)
                canvas.frame = CGRect(x: 0, y: 0, width: 1200, height: 760)
                let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = canvas
                canvas.layoutSubtreeIfNeeded()
                canvas.show(model.office.now, picked: picked, cardWidth: picked == nil ? 0 : 346, theme: theme, still: false)
                let image = canvas.photograph(settled: 3)
                let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("room-\(dark ? "night" : "day")-\(picked ?? "all").png"))
                canvas.stop()
            }
        }
    }

    func test_renderHeronEatingInTheOffice() async throws {
        let dir = try proofDir()
        let (_, model) = try await makeModel()
        await model.office.load()
        let canvas = OfficeCanvas(night: false, still: false, drawsAtOnce: true)
        canvas.frame = CGRect(x: 0, y: 0, width: 1200, height: 760)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.show(model.office.now, picked: nil, cardWidth: 0, theme: HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false), still: false)
        _ = canvas.photograph(settled: 8)
        canvas.stop()
        canvas.serve(.warmCroissant, tick: 1)
        for frame in 0..<60 {
            let rep = try XCTUnwrap(canvas.photograph(settled: 0.1).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(String(format: "eat-office-%02d.png", frame)))
        }
    }

    func test_renderEveryStyleOfTheRoom() async throws {
        let dir = try proofDir()
        let (_, model) = try await makeModel()
        await model.office.load()
        let planner = OfficePlanner.shared
        for dark in [false, true] {
            for style in planner.choices.styles {
                let canvas = OfficeCanvas(night: dark, still: false, plan: planner.style(planner.first, style.key, furniture: true), drawsAtOnce: true)
                canvas.frame = CGRect(x: 0, y: 0, width: 1200, height: 760)
                let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = canvas
                canvas.layoutSubtreeIfNeeded()
                canvas.show(model.office.now, picked: nil, cardWidth: 0, theme: HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark), still: false)
                let rep = try XCTUnwrap(canvas.photograph(settled: 3).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("style-\(style.key)-\(dark ? "night" : "day").png"))
                canvas.stop()
            }
        }
    }

    /// The panel's words, styles and colours, and the bar for a chosen piece.
    func test_renderThePanelForTheRoom() async throws {
        let dir = try proofDir()
        let (client, model) = try await makeModel()
        client.interceptOffice { $0 == .room ? Data(#"{"plan":{"style":"seaside"}}"#.utf8) : Data("{}".utf8) }
        let room = model.office.room
        await room.load()
        room.edit()
        room.add("sofa")
        let piece = try XCTUnwrap(room.pickedPiece)
        for dark in [false, true] {
            try draw(VStack(spacing: 16) { OfficeDecorator(room: room).frame(width: 330); OfficePieceBar(room: room, piece: piece).frame(width: 460) }.padding(16),
                     "room-panel", CGSize(width: 520, height: 900), dark, dir)
        }
    }

    /// The app's sidebar with the Office page beside it. Drawn off screen: no window opens and the screen is not read.
    func test_renderTheOfficePageBesideTheSidebar() async throws {
        let dir = try proofDir()
        let (client, model) = try await makeModel()
        try await client.acceptRiskNotice(version: 3)
        try await client.setOnboarded()
        await model.refreshState()
        model.selection = .office
        await model.office.load()
        let size = CGSize(width: 1240, height: 780)
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            for picked in [nil, "mango"] as [String?] {
                model.office.pickedID = picked
                let page = HStack(spacing: 0) {
                    SidebarView(model: model).frame(width: 240)
                    DestinationView(model: model).background(theme.surface)
                }
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height)
                .background(theme.window)
                let hosted = Snapshot.makeHosted(page, size: size, dark: dark)
                Snapshot.settle(hosted.view)
                let canvas = try XCTUnwrap(find(OfficeCanvas.self, in: hosted.view), "the Office page has no room")
                canvas.holdStill(settled: 3)
                Snapshot.settle(hosted.view)
                let rep = try XCTUnwrap(hosted.view.bitmapImageRepForCachingDisplay(in: hosted.view.bounds))
                hosted.view.cacheDisplay(in: hosted.view.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("page-\(dark ? "night" : "day")-\(picked ?? "all").png"))
                canvas.stop()
                withExtendedLifetime(hosted) {}
            }
        }
    }

    /// Heron's avatar in every state and size the app uses, and Settings › Appearance with the look editor.
    func test_renderTheAvatars() async throws {
        let dir = try proofDir()
        let (_, model) = try await makeModel()
        await model.looks.load()
        // The look editor draws its small pictures in the background. Have them ready, as they are a moment after the page opens.
        let worn = model.looks.look(of: NamedAgent.defaultID) ?? model.looks.shown.heron
        for body in AgentLook.bodies {
            var tried = worn
            tried.body = body
            _ = await AvatarPicture.load(look: tried, pixels: 144)
        }
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let sizes: [CGFloat] = [28, 36, 44, 64]
            let grid = VStack(spacing: 16) {
                ForEach(sizes, id: \.self) { size in
                    HStack(spacing: 16) { ForEach(AvatarState.allCases, id: \.self) { AvatarView(style: .figure, state: $0, size: size) } }
                }
            }
            .padding(24)
            try draw(grid.background(theme.surface), "avatars", CGSize(width: 480, height: 300), dark, dir)
            try draw(SettingsTabContent(model: model, tab: .appearance), "settings-appearance", CGSize(width: 720, height: 1500), dark, dir)
        }
    }

    private func draw<V: View>(_ view: V, _ name: String, _ size: CGSize, _ dark: Bool, _ dir: URL) throws {
        let page = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark))
            .environment(\.heronSnapshotMode, true)
            .frame(width: size.width, height: size.height)
        let hosted = Snapshot.makeHosted(page, size: size, dark: dark)
        Snapshot.settle(hosted.view)
        let rep = try XCTUnwrap(hosted.view.bitmapImageRepForCachingDisplay(in: hosted.view.bounds))
        hosted.view.cacheDisplay(in: hosted.view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name)-\(dark ? "night" : "day").png"))
        withExtendedLifetime(hosted) {}
    }

    private func find<V: NSView>(_ kind: V.Type, in view: NSView) -> V? {
        if let hit = view as? V { return hit }
        for child in view.subviews { if let hit = find(kind, in: child) { return hit } }
        return nil
    }

    func test_aRoomThatWasNotSavedSaysSoAfterDone() async throws {
        let (client, model) = try await makeModel()
        let room = model.office.room
        client.interceptOffice { request in
            if request == .room { return Data(#"{"plan":{"style":"lakeside"}}"#.utf8) }
            throw CoreError.failed("disk full")
        }
        await room.load()
        room.edit()
        room.style("garden")
        room.finish()
        await room.settle()
        XCTAssertFalse(room.isEditing)
        XCTAssertEqual(room.saveFailure?.contains("disk full"), true)
        room.edit()
        XCTAssertNotNil(room.saveFailure, "opening the editor again does not save it")
        room.finish()
        client.interceptOffice { _ in Data("{}".utf8) }
        await room.settle()
        XCTAssertNil(room.saveFailure)
    }

    func test_theFirstFrameAfterTheWindowComesBackIsDrawn() {
        // The first tick has no frame before it to measure from.
        XCTAssertTrue(OfficeCanvas.draws(first: true, still: false, stale: false, moving: false, passed: 1.0 / 60))
        XCTAssertFalse(OfficeCanvas.draws(first: false, still: false, stale: false, moving: false, passed: 1.0 / 60))
        XCTAssertTrue(OfficeCanvas.draws(first: false, still: false, stale: false, moving: false, passed: 0.04))
        XCTAssertTrue(OfficeCanvas.draws(first: false, still: false, stale: false, moving: true, passed: 1.0 / 60))
        XCTAssertFalse(OfficeCanvas.draws(first: true, still: true, stale: false, moving: true, passed: 1), "a still office draws only what changed")
        XCTAssertTrue(OfficeCanvas.draws(first: false, still: true, stale: true, moving: false, passed: 0))
    }

    func test_theRoomOpensBeforeItsViewHasBeenPhotographed() async throws {
        let planner = OfficePlanner.shared
        let built = try XCTUnwrap(planner.build(planner.first, rows: 2, night: false))
        guard OfficeOutside.picture("lake", night: false) != nil else { throw XCTSkip("no graphics chip to draw with") }
        OfficeOutside.forget()
        let room = OfficeRoom(built, night: false, now: false)
        XCTAssertNil(OfficeOutside.known("lake", night: false), "the room did not wait for the picture")
        let came = expectation(description: "the view has come")
        room.onView = { came.fulfill() }
        await fulfillment(of: [came], timeout: 60)
        XCTAssertNotNil(OfficeOutside.known("lake", night: false), "and it is kept for the next room")
    }
}

private actor Sent {
    private(set) var all: [OfficeRequest] = []
    func add(_ request: OfficeRequest) { all.append(request) }
}
