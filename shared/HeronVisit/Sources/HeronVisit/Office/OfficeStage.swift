import SceneKit
import simd
import HeronAvatar
import HeronPlaces

/// The whole scene: the room, the agents in it and the camera. It is told what each agent is doing and never decides that
/// itself. `frame` moves everything on by a moment; nothing happens between calls.
@MainActor
public final class OfficeStage {
    public static let most = 12
    private static let size: Float = 1.22

    /// A name over a head, measured from the top left of the view.
    public struct Tag: Equatable {
        public var id: String
        public var name: String
        public var says: String
        /// What it says to another agent right now. Empty most of the time.
        public var bubble = ""
        public var state: OfficeNow.State
        public var outside: Bool
        public var chosen: Bool
        /// Above the head. nil while it is out of view.
        public var point: CGPoint?
        /// Greater is nearer.
        public var near: Float
    }

    public let scene = SCNScene()
    public let camera = SCNNode()
    public private(set) var room: OfficeRoom
    private(set) var picked: String?
    private(set) var night: Bool
    /// The room as its owner arranged it.
    public private(set) var plan: OfficePlan
    public var still: Bool { didSet { stale = true } }
    /// Something changed that has not been drawn.
    public private(set) var stale = true

    public private(set) var rows = 2
    private let marker = SCNNode()
    private var now = OfficeNow()
    private var people: [Person] = []
    private var time: Float = 0
    private var view = View(), aim = View()
    /// How fast each part of the view is moving.
    private var pace = View(yaw: 0, pitch: 0, zoom: 0, at: v3(0, 0, 0), shift: 0)
    private var size = CGSize(width: 1, height: 1)
    private var base: Float = 24
    private let sun = SCNNode()
    private let fill = SCNNode()
    private let rim = SCNNode()
    private let portrait = SCNNode()
    private var confetti: [Bit] = []
    private var chat: Chat?
    /// The owner is moving the furniture, so nobody starts to chat.
    public var isChanging = false { didSet { if isChanging { endTalk() } } }
    private var lastTalk: Int?

    /// Two free agents on their way to each other, then talking in turns.
    private struct Chat {
        var talk: OfficeNow.Talk
        var began: Float
        /// Whose line it is. -1 while they walk, and 2 for the quiet moment after both.
        var turn = -1
        var next: Float
    }

    private struct View {
        var yaw: Float = 0.5, pitch: Float = 0.62, zoom: Float = 1
        var at = v3(0, 0.55, 0)
        /// How far the middle moves left to make room for the card, as a share of the width.
        var shift: Float = 0
        /// How far it moves up to make room for what covers the bottom, as a share of the height.
        var lift: Float = 0
    }

    private struct Bit {
        var node: SCNNode
        var life: Float
        var speed: SIMD3<Float>
        var turn: SIMD3<Float>
    }

    private final class Person {
        let id: String
        var agent: OfficeNow.Agent
        var body: OfficeCharacter
        let halo: SCNNode
        var things = SCNNode()
        var lid = SCNNode()
        var desk = 0
        var dressed: AgentLook
        var spot: OfficeSpot?
        var path: [SIMD2<Float>] = []
        var at = SIMD2<Float>()
        var yaw: Float = 0
        var since: Float = 0
        var movesAt: Float = 0
        var walks = false
        /// Showing off a new look until then.
        var showsOffUntil: Float = 0

        init(agent: OfficeNow.Agent, body: OfficeCharacter, halo: SCNNode) {
            id = agent.id
            self.agent = agent
            self.body = body
            self.halo = halo
            dressed = agent.look
        }
    }

    /// What a screen asks of the office. The Mac shows all of it at once. A phone is too narrow for that, so it stands closer
    /// and its owner looks around with a finger.
    public struct Screen: Sendable {
        /// How tall a character is drawn at first, in points, and at most. nil shows the whole room.
        var person: (first: Float, most: Float)?
        var yaw: Float
        var pitch: Float
        /// The sides of the shadow picture, and how often it is read for one soft edge.
        var shadow: CGFloat
        var samples: Int

        public static let mac = Screen(person: nil, yaw: 0.5, pitch: 0.62, shadow: 4096, samples: 24)
        public static let phone = Screen(person: (64, 150), yaw: 0.42, pitch: 0.7, shadow: 2048, samples: 8)
    }

    private let screen: Screen
    /// The part of the view that bars and panels leave free, as what they take at the top and the bottom.
    private var covered: (top: CGFloat, bottom: CGFloat) = (0, 0)
    /// Where the owner went with a finger, and how near. Closing a card comes back here.
    private var looked: (at: SIMD3<Float>, zoom: Float)?
    /// The owner looked away from whoever is chosen, so the camera no longer goes after them.
    private var roams = false
    /// The view has had its real size once.
    private var opened = false
    /// The computer can't be reached. Everyone is at home at their desk then: nobody knows what they really do.
    public var isAway = false {
        didSet {
            guard isAway != oldValue else { return }
            if isAway { endTalk() }
            for p in people { place(p) }
            stale = true
        }
    }

    /// Bodies are there at once, for a still picture. Otherwise they are built away from the main thread and appear when ready.
    private let drawsAtOnce: Bool

    public init(night: Bool, still: Bool, plan: OfficePlan? = nil, drawsAtOnce: Bool = false, screen: Screen = .mac) {
        self.screen = screen
        self.night = night
        self.drawsAtOnce = drawsAtOnce
        self.still = still
        let plan = plan ?? OfficePlanner.shared.first
        self.plan = plan
        room = Self.made(plan, rows: 2, night: night, now: drawsAtOnce)
        let lens = SCNCamera()
        lens.projectionDirection = .vertical
        lens.fieldOfView = 26
        lens.zNear = 0.5
        lens.zFar = 90
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        let light = SCNLight()
        light.type = .directional
        light.castsShadow = true
        light.shadowMode = .forward
        light.shadowMapSize = CGSize(width: screen.shadow, height: screen.shadow)
        // Soft at the edge, and cool and light in the shade rather than black.
        light.shadowRadius = 8
        light.shadowSampleCount = screen.samples
        light.shadowBias = 2
        light.shadowColor = OfficePlatform.lamp(0.07, 0.1, 0.2, 0.7)
        light.automaticallyAdjustsShadowProjection = false
        light.orthographicScale = 12
        light.zNear = 1
        light.zFar = 40
        sun.light = light
        scene.rootNode.addChildNode(sun)
        fill.light = Self.softLamp()
        scene.rootNode.addChildNode(fill)
        rim.light = Self.softLamp()
        scene.rootNode.addChildNode(rim)
        AvatarCharacter.light(scene)
        // A soft lamp beside the camera, for the characters alone: at night the room may be dim, but faces and clothes stay readable.
        let lamp = Self.softLamp()
        lamp.categoryBitMask = OfficeCharacter.lampCategory
        lamp.color = OfficePlatform.lamp(1, 0.95, 0.88)
        portrait.light = lamp
        portrait.simdEulerAngles = SIMD3(-0.35, -0.4, 0)
        camera.addChildNode(portrait)
        addMarker()
        aim.yaw = screen.yaw
        aim.pitch = screen.pitch
        settle()
        view = aim
        if !still { view.zoom *= 0.72; view.yaw = screen.yaw + 0.45 }
    }

    // MARK: The room

    private static func made(_ plan: OfficePlan, rows: Int, night: Bool, now: Bool) -> OfficeRoom {
        if let built = OfficePlanner.shared.build(plan, rows: rows, night: night) {
            return OfficeRoom(built, night: night, outside: OfficeOutside.place(style: plan.style, view: plan.view), now: now)
        }
        // The first room can always be built: the script is part of the app.
        let first = OfficePlanner.shared.first
        guard let built = OfficePlanner.shared.build(first, rows: rows, night: night) else { fatalError("the office's own script does not run") }
        return OfficeRoom(built, night: night, outside: OfficeOutside.place(style: first.style, view: first.view), now: now)
    }

    private func settle() {
        scene.rootNode.addChildNode(room.node)
        room.onView = { [weak self] in self?.stale = true }
        applyAtmosphere(PlaceAtmosphere.live())
        let middle = v3(0, 0, (room.bounds.z0 + room.bounds.z1) / 2)
        // The sun stands on the viewer's side, so the shadows of the furniture fall away from the viewer. The light through
        // the windows behind is drawn on the room itself (`OfficeRoom.windowLight`): the shadow picture shows none.
        sun.simdPosition = v3(5.5, 12, room.bounds.z1 + 3)
        sun.simdLook(at: middle)
        fill.simdPosition = v3(-6.2, 5.4, room.bounds.z0 + 1.5)
        fill.simdLook(at: middle)
        rim.simdPosition = v3(-4.4, 6.2, room.bounds.z1 + 4.5)
        rim.simdLook(at: middle)
        room.show(now.board)
        fit()
    }

    private func rebuild() {
        room.node.removeFromParentNode()
        room = Self.made(plan, rows: rows, night: night, now: drawsAtOnce)
        settle()
        // The places to chat may have moved or gone.
        chat = nil
        for p in people {
            let was = p.spot
            if p.desk >= room.desks.count { p.desk = room.desks.indices.first { i in !people.contains { $0.desk == i } } ?? 0 }
            p.spot = nil
            p.path = []
            furnish(p)
            // Whoever sits or stands somewhere that is still there stays, and moves along with the furniture.
            if let was, let same = spots(for: p).first(where: { $0.key == was.key }), !people.contains(where: { $0 !== p && $0.spot == same }) {
                p.spot = same
                p.at = same.at
                p.yaw = same.yaw
            } else {
                place(p)
            }
        }
        stale = true
    }

    /// Every spot that suits what an agent does now.
    private func spots(for p: Person) -> [OfficeSpot] {
        switch p.agent.state {
        case .waiting: room.waits
        case .idle, .done, .listening: room.rests + room.seats + room.desks.map(\.spot)
        default: p.agent.team ? room.seats + [room.desks[p.desk].spot] : [room.desks[p.desk].spot]
        }
    }

    /// Shows the room as it is arranged now.
    public func arrange(_ plan: OfficePlan) {
        guard plan != self.plan else { return }
        self.plan = plan
        rebuild()
    }

    /// Live time of day and weather on the SceneKit office sun. Dark mode still decides night furniture.
    public func applyAtmosphere(_ air: PlaceAtmosphere) {
        let warmth = air.key
        sun.light?.color = night ? OfficePlatform.lamp(0.62, 0.73, 1)
            : OfficePlatform.lamp(warmth.r, warmth.g, warmth.b)
        // Gentle by day, so the patches from the windows stand out. At night the room's own lamps do the lighting.
        let sunlight: Double = night ? 140 : (air.isNight ? 0.9 : 1.1) * (air.keyIntensity / 3800) / Double.pi * 1000
        sun.light?.intensity = CGFloat(sunlight)
        portrait.light?.intensity = CGFloat(max(0, night ? (1000 - sunlight) * 0.7 : 900 - sunlight))
        fill.light?.color = OfficePlatform.lamp(air.fill.r, air.fill.g, air.fill.b)
        fill.light?.intensity = CGFloat((night ? 1 : 1.2) * (air.fillIntensity / 3800) / Double.pi * 1000)
        rim.light?.color = OfficePlatform.lamp(air.rim.r, air.rim.g, air.rim.b)
        rim.light?.intensity = CGFloat((air.rimIntensity / 3800) / Double.pi * 1000)
        scene.lightingEnvironment.intensity = CGFloat(4.34 * air.iblIntensity)
        stale = true
    }

    private static func softLamp() -> SCNLight {
        let light = SCNLight()
        light.type = .directional
        light.castsShadow = false
        return light
    }

    public func setNight(_ night: Bool) {
        guard night != self.night else { return }
        self.night = night
        rebuild()
    }

    /// How many rows of desks this many agents need.
    public static func rows(for now: OfficeNow) -> Int { max(2, (min(most, now.agents.count) + OfficeRoom.desksInARow - 1) / OfficeRoom.desksInARow) }

    // MARK: Who is here

    /// Who gets a desk when there are more agents than the room holds: first whoever waits or works, then the first ones of the list.
    public static func shown(_ agents: [OfficeNow.Agent]) -> [OfficeNow.Agent] {
        guard agents.count > most else { return agents }
        let pressing = agents.filter { $0.state == .waiting } + agents.filter { ![.waiting, .idle, .done].contains($0.state) }
        let others = agents.filter { [.idle, .done].contains($0.state) }
        // The main agent is always there, as in the list the core sends.
        let first = agents.filter { $0.id == "heron" }, rest = (pressing + others).filter { $0.id != "heron" }
        let ids = Set((first + rest).prefix(most).map(\.id))
        // In the order of the list, so nobody changes desks because another one has something to do.
        return agents.filter { ids.contains($0.id) }
    }

    /// A small party for someone, as for a treat or a finished job. One that is going on is not started again.
    public func cheer(_ id: String) {
        guard let p = people.first(where: { $0.id == id }), !(p.agent.state == .done && time - p.since < 4), time >= p.showsOffUntil else { return }
        p.showsOffUntil = time + 2.6
        celebrate(p)
        stale = true
    }

    public func update(_ next: OfficeNow) {
        now = next
        let shown = Self.shown(next.agents)
        let needed = Self.rows(for: next)
        // Whoever left goes first, so a smaller room has a desk for everyone who stays.
        for p in people where !shown.contains(where: { $0.id == p.id }) {
            for node in [p.body.root, p.halo, p.things] { node.removeFromParentNode() }
        }
        people.removeAll { p in !shown.contains { $0.id == p.id } }
        if needed != rows {
            rows = needed
            rebuild()
        }
        for agent in shown {
            let p: Person
            if let known = people.first(where: { $0.id == agent.id }) {
                p = known
                let before = p.agent.state, wasHeard = p.agent.voice != nil, knownFor = p.agent.rank
                p.agent = agent
                if before != agent.state {
                    p.since = time
                    // Going quiet after speaking is not a finished run.
                    if agent.state == .done && before != .idle && !wasHeard { celebrate(p) }
                }
                if let rank = agent.rank, knownFor.map({ $0.kind == rank.kind && $0.level < rank.level }) ?? true {
                    // A new level is a small party.
                    celebrate(p)
                    p.showsOffUntil = time + 3.2
                }
                if p.dressed != agent.look {
                    p.dressed = agent.look
                    p.body.root.removeFromParentNode()
                    p.body = makeBody(agent.look, id: agent.id)
                    furnish(p)
                    p.showsOffUntil = time + 1.4
                }
            } else {
                let halo = OfficeRoom.disc(inner: 0.36, outer: 0.43, .chosen)
                halo.isHidden = true
                scene.rootNode.addChildNode(halo)
                p = Person(agent: agent, body: makeBody(agent.look, id: agent.id), halo: halo)
                p.desk = (0..<room.desks.count).first { i in !people.contains { $0.desk == i } } ?? 0
                people.append(p)
                furnish(p)
            }
            place(p)
        }
        if let picked, !people.contains(where: { $0.id == picked }) { select(nil) }
        if screen.person != nil, picked == nil, looked == nil { aim.at = home }
        followTalk(next.talk)
        room.show(next.board)
        stale = true
    }

    private func makeBody(_ look: AgentLook, id: String) -> OfficeCharacter {
        let body = OfficeCharacter(look, now: drawsAtOnce)
        body.onReady = { [weak self] in self?.stale = true }
        body.root.name = "agent:" + id
        body.root.simdScale = SIMD3(repeating: Self.size)
        scene.rootNode.addChildNode(body.root)
        return body
    }

    /// The agent's own thing on its desk, and the light of its screen.
    private func furnish(_ p: Person) {
        p.things.removeFromParentNode()
        p.things = SCNNode()
        let desk = room.desks[p.desk], own = OfficeCharacter.trinket(p.agent.look.desk, night: night)
        own.simdPosition = desk.item
        p.lid = OfficeRoom.disc(inner: 0, outer: 0.05, OfficeColor(0x7FD6EE))
        let turn = simd_quatf(angle: desk.turn, axis: v3(0, 1, 0))
        own.simdOrientation = turn
        p.lid.simdPosition = desk.screen
        p.lid.simdOrientation = turn * simd_quatf(angle: 0.25, axis: v3(1, 0, 0))
        p.lid.isHidden = true
        p.things.addChildNode(own)
        p.things.addChildNode(p.lid)
        scene.rootNode.addChildNode(p.things)
    }

    // MARK: Where everyone goes

    private func isAtDeskWork(_ state: OfficeNow.State) -> Bool { [.working, .thinking, .talking, .error].contains(state) }

    private func free(_ spots: [OfficeSpot], for p: Person) -> [OfficeSpot] {
        spots.filter { spot in !people.contains { $0 !== p && $0.spot == spot } }
    }

    private func place(_ p: Person) {
        let state = p.agent.state, desk = room.desks[p.desk].spot
        if isAway {
            send(p, to: desk)
        } else if state == .waiting {
            if !stands(p, in: room.waits) { send(p, to: free(room.waits, for: p).first ?? desk) }
        } else if p.agent.voice != nil, p.spot != nil {
            // Speaks or listens where it already is.
        } else if p.agent.team, [.working, .thinking, .talking, .listening].contains(state) {
            if !stands(p, in: room.seats) { send(p, to: free(room.seats, for: p).first ?? desk) }
        } else if isAtDeskWork(state) {
            send(p, to: desk)
        } else if let spot = chatSpot(of: p) {
            send(p, to: spot)
        } else if state == .done, p.spot != nil {
            p.movesAt = time + 6
        } else if !stands(p, in: room.rests) {
            rest(p)
        }
    }

    private func stands(_ p: Person, in spots: [OfficeSpot]) -> Bool {
        guard let spot = p.spot else { return false }
        return spots.contains(spot)
    }

    private func rest(_ p: Person) {
        let open = free(room.rests, for: p).filter { $0 != p.spot && !crowds(p, $0) }
        p.movesAt = time + Float.random(in: 22...62)
        guard !open.isEmpty else { return send(p, to: room.desks[p.desk].spot) }
        // The first place is always the same for the same agent.
        send(p, to: p.spot == nil ? open[OfficeHash.of(p.id) % open.count] : open.randomElement() ?? open[0])
    }

    private func send(_ p: Person, to spot: OfficeSpot) {
        guard p.spot != spot else { return }
        let left = p.spot
        p.spot = spot
        if left == nil || still {
            p.at = spot.at
            p.yaw = spot.yaw
            p.path = []
            return
        }
        var path: [SIMD2<Float>] = [], start = p.at
        if let left, left.sits, p.path.isEmpty {
            start = left.from
            path.append(start)
        }
        path += room.paths.way(from: start, to: spot.from)
        if spot.sits { path.append(spot.from) }
        path.append(spot.at)
        p.path = path
    }

    // MARK: Small talk

    /// 0 for who speaks first in the talk going on, 1 for who answers, nil for everyone else.
    private func side(of p: Person) -> Int? { chat?.talk.lines.firstIndex { $0.agent == p.id } }

    /// The place a talk was given, or another when the room has none like it.
    private func pair(for talk: OfficeNow.Talk) -> [OfficeSpot]? {
        let pair = room.chats[talk.place] ?? room.chats.min { $0.key < $1.key }?.value
        return pair?.count == 2 ? pair : nil
    }

    private func chatSpot(of p: Person) -> OfficeSpot? {
        guard p.agent.state == .idle, let chat, let side = side(of: p) else { return nil }
        return pair(for: chat.talk)?[side]
    }

    /// Whether a spot is too near to two agents who chat.
    private func crowds(_ p: Person, _ spot: OfficeSpot) -> Bool {
        guard let chat, side(of: p) == nil else { return false }
        return pair(for: chat.talk)?.contains { simd_distance($0.at, spot.at) < 1.05 } ?? false
    }

    private func canChat(_ line: OfficeNow.Talk.Line) -> Bool {
        people.contains { $0.id == line.agent && $0.agent.state == .idle && $0.agent.voice == nil && $0.id != picked }
    }

    /// Starts a talk that was not shown yet. One that is going on ends when either of the two has something to do.
    private func followTalk(_ talk: OfficeNow.Talk?) {
        if let chat, !chat.talk.lines.allSatisfy(canChat) { endTalk() }
        guard let talk, chat == nil, !still, !isChanging, talk.id != lastTalk, talk.lines.count == 2, talk.lines.allSatisfy(canChat), pair(for: talk) != nil else { return }
        lastTalk = talk.id
        chat = Chat(talk: talk, began: time, next: time)
        for p in people where side(of: p) != nil { place(p) }
        for p in people where p.agent.state == .idle && side(of: p) == nil {
            if let spot = p.spot, stands(p, in: room.rests), crowds(p, spot) { rest(p) }
        }
    }

    private func endTalk() {
        guard let ended = chat else { return }
        chat = nil
        for p in people where p.agent.state == .idle && ended.talk.lines.contains(where: { $0.agent == p.id }) { place(p) }
        stale = true
    }

    /// They speak once both have arrived, or not at all when the way is too long.
    private func converse() {
        guard var c = chat, time >= c.next else { return }
        if c.turn < 0, people.contains(where: { side(of: $0) != nil && !$0.path.isEmpty }) {
            if time > c.began + 15 { endTalk() }
            return
        }
        c.turn += 1
        guard c.turn < 3 else { return endTalk() }
        c.next = time + (c.turn < 2 ? 2.6 + Float(c.talk.lines[c.turn].says.count) * 0.045 : 0.9)
        chat = c
    }

    /// What an agent says to another one right now.
    private func bubble(of p: Person) -> String {
        guard let chat, let side = side(of: p), side == chat.turn else { return "" }
        return chat.talk.lines[side].says
    }

    // MARK: Choosing, and the camera

    /// `card` is the share of the view's width the open card covers.
    public func select(_ id: String?, card: CGFloat = 0) {
        let next = people.contains { $0.id == id } ? id : nil
        if next != picked { roams = false }
        picked = next
        if picked == nil {
            aim.at = looked?.at ?? home
            aim.zoom = looked?.zoom ?? homeZoom
            aim.shift = 0
        } else {
            aim.zoom = max(aim.zoom, screen.person == nil ? min(2.1, base / 12) : zoom(for: 112))
            aim.shift = Float(card) / 2
        }
        // Whoever is chosen has the owner's attention now.
        if let chat, !chat.talk.lines.allSatisfy(canChat) { endTalk() }
        stale = true
    }

    /// The camera before it came closer for a meal, and how close it came.
    private var table: (who: String, before: Float, close: Float)?

    /// Gives an agent something to eat, and comes closer unless the owner has chosen somebody.
    public func feed(_ id: String, _ treat: AvatarTreat) {
        guard let p = people.first(where: { $0.id == id }), p.body.feed(treat) else { return }
        stale = true
        guard picked == nil else { return }
        let before = table?.before ?? aim.zoom
        aim.zoom = max(aim.zoom, min(3, base / 8.5))
        table = (id, before, aim.zoom)
    }

    /// Follows whoever eats, and goes back when the plate is empty.
    private func followMeal() {
        guard let table else { return }
        if picked == nil, let p = people.first(where: { $0.id == table.who }), p.body.isEating {
            aim.at = v3(p.at.x, 0.85, p.at.y)
            return
        }
        self.table = nil
        guard picked == nil else { return }
        aim.at = looked?.at ?? home
        // Whoever zoomed meanwhile keeps what they chose.
        if aim.zoom == table.close { aim.zoom = table.before }
    }

    private var home: SIMD3<Float> {
        let middle = (room.bounds.z0 + room.bounds.z1) / 2
        guard screen.person != nil else { return v3(0, 0.55, middle) }
        // The desks that are taken, and what lies in front of them.
        let desks = people.isEmpty ? Array(room.desks.prefix(Self.desksAtFirst)) : people.compactMap { room.desks.indices.contains($0.desk) ? room.desks[$0.desk] : nil }
        let across = desks.map { $0.spot.at.x }
        guard let left = across.min(), let right = across.max() else { return v3(0, 0.55, middle) }
        return v3((left + right) / 2, 0.55, middle)
    }
    private static let desksAtFirst = OfficeRoom.desksInARow

    private var homeZoom: Float { screen.person.map { zoom(for: $0.first) } ?? 1 }

    /// The zoom that draws a character this many points tall. 1 shows the whole room.
    private func zoom(for points: Float) -> Float {
        let tall = Self.size * 1.3, lens = tan(26 * Float.pi / 360)
        let distance = tall * Float(size.height) / (2 * lens * points)
        return max(1, base / distance)
    }

    private var closest: Float { screen.person.map { max(3.2, zoom(for: $0.most)) } ?? 3.2 }

    /// Moves the room with a finger that went this far over the view.
    public func drag(by way: CGSize) {
        let lens = Lens(aim, distance: base / aim.zoom, aspect: aspect)
        let metres: Float = 2 * lens.tall * (base / aim.zoom) / Float(max(1, size.height))
        let away = simd_normalize(v3(-lens.back.x, 0, -lens.back.z))
        // The floor is seen at a slant, so a step up the screen is a longer one over the floor.
        let side = lens.right * (-Float(way.width) * metres)
        let deep = away * (Float(way.height) * metres / max(0.3, sin(aim.pitch)))
        let b = room.bounds
        var next = aim.at + side + deep
        next = v3(min(b.x1, max(b.x0, next.x)), 0.55, min(b.z1, max(b.z0, next.z)))
        // The room stays under the finger.
        view.at += next - aim.at
        aim.at = next
        if picked == nil { looked = (next, aim.zoom) } else { roams = true }
        // The finger leads, not the meal.
        table = nil
        stale = true
    }

    /// Bars and panels over the view changed. The room is shown in what they leave free.
    public func cover(top: CGFloat, bottom: CGFloat) {
        guard abs(covered.top - top) > 0.5 || abs(covered.bottom - bottom) > 0.5 else { return }
        covered = (top, bottom)
        fit()
    }

    private var lift: Float { Float((covered.bottom - covered.top) / 2 / max(1, size.height)) }

    public func turn(yaw: Float, pitch: Float) {
        aim.yaw = min(1.35, max(-0.15, aim.yaw - yaw))
        aim.pitch = min(1.15, max(0.3, aim.pitch + pitch))
        stale = true
    }

    public func zoom(by factor: Float) {
        aim.zoom = min(closest, max(1, aim.zoom * factor))
        if screen.person != nil, picked == nil { looked = (aim.at, aim.zoom) }
        stale = true
    }

    public func resize(_ size: CGSize) {
        guard size.width > 1, size.height > 1, size != self.size else { return }
        self.size = size
        fit()
        guard screen.person != nil, !opened else { return }
        opened = true
        view = aim
        if !still { view.zoom *= 0.8 }
    }

    /// Steps back until the whole room is in view.
    private func fit() {
        var v = View()
        v.at = v3(0, 0.55, (room.bounds.z0 + room.bounds.z1) / 2)
        v.yaw = screen.yaw
        v.pitch = screen.pitch
        v.lift = lift
        var corners: [SIMD3<Float>] = []
        let b = room.bounds
        for x in [b.x0, b.x1] {
            for z in [b.z0, b.z1] {
                corners.append(v3(x, -0.3, z))
                corners.append(v3(x, x == b.x0 || z == b.z0 ? b.h : 0, z))
            }
        }
        let high = Float(1 - 2 * covered.top / max(1, size.height)) - 0.07
        let low = Float(2 * covered.bottom / max(1, size.height)) - 0.95
        let was = base
        base = 12
        while base < 110 {
            let lens = Lens(v, distance: base, aspect: aspect)
            let all = corners.allSatisfy { corner in
                let p = lens.project(corner)
                return abs(p.x) <= 0.96 && p.y <= high && p.y >= low
            }
            if all { break }
            base += 0.5
        }
        // A narrow view stands far back. The room must not end before its last corner.
        camera.camera?.zFar = Double(max(90, base + 25))
        aim.lift = lift
        if screen.person != nil {
            // `zoom` counts from `base`. The owner sees no jump when that changes.
            let change = base / was
            view.zoom *= change
            looked?.zoom *= change
            if picked != nil { aim.zoom *= change }
        }
        if picked == nil {
            aim.at = looked?.at ?? home
            aim.zoom = looked?.zoom ?? homeZoom
        }
        stale = true
    }

    private var aspect: Float { Float(size.width / max(1, size.height)) }

    /// The camera as numbers, so names can be placed without asking the renderer.
    private struct Lens {
        let eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>
        let tall: Float, aspect: Float

        init(_ v: View, distance: Float, aspect: Float) {
            back = v3(sin(v.yaw) * cos(v.pitch), sin(v.pitch), cos(v.yaw) * cos(v.pitch))
            right = simd_normalize(simd_cross(v3(0, 1, 0), back))
            up = simd_cross(back, right)
            tall = tan(26 * Float.pi / 360)
            self.aspect = aspect
            let sideways = right * (v.shift * 2 * tall * aspect * distance)
            let down = up * (v.lift * 2 * tall * distance)
            eye = v.at + sideways - down + back * distance
        }

        /// Which way something lies that is seen at x and y, from -1 to 1 inside the view.
        func ray(_ x: Float, _ y: Float) -> SIMD3<Float> {
            simd_normalize(right * (x * tall * aspect) + up * (y * tall) - back)
        }

        var transform: simd_float4x4 {
            simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(eye, 1))
        }

        /// x and y from -1 to 1 inside the view; z is the distance.
        func project(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let d = p - eye, away = max(0.01, -simd_dot(d, back))
            return v3(simd_dot(d, right) / (away * tall * aspect), simd_dot(d, up) / (away * tall), away)
        }
    }

    // MARK: Furniture

    /// A line from the eye through a point of the view, measured from its top left.
    private func ray(through point: CGPoint) -> (eye: SIMD3<Float>, way: SIMD3<Float>) {
        let lens = Lens(view, distance: base / view.zoom, aspect: aspect)
        return (lens.eye, lens.ray(Float(point.x / size.width) * 2 - 1, 1 - Float(point.y / size.height) * 2))
    }

    /// Who is under a point of the view. A sculpted body bends with its bones, and SceneKit's own hit test only knows how it
    /// stood before that, so this measures how close the line passes to where everyone is.
    public func person(at point: CGPoint) -> String? {
        let (eye, way) = ray(through: point)
        var best: (id: String, miss: Float)?
        // A finger is wider than a pointer: 22 points to each side.
        let metres: Float = 2 * tan(26 * Float.pi / 360) * (base / view.zoom) / Float(max(1, size.height))
        let reach: Float = screen.person == nil ? 0.25 * Self.size : max(0.25 * Self.size, min(0.6, 22 * metres))
        for p in people {
            let feet = p.body.root.simdWorldPosition, foot = feet + v3(0, 0.3 * Self.size, 0), tall = Self.size
            // The nearest points of the line and of an upright line through the body.
            let to = foot - eye, lean = way.y, flat = 1 - lean * lean
            let up = flat < 0.0001 ? 0 : min(tall, max(0, (simd_dot(to, way) * lean - to.y) / flat))
            let middle = foot + v3(0, up, 0), far = simd_dot(middle - eye, way)
            let miss = simd_distance(eye + way * far, middle)
            guard far > 0, miss < reach else { continue }
            if best == nil || miss < best!.miss { best = (p.id, miss) }
        }
        return best?.id
    }

    /// The piece of furniture under a point of the view.
    public func piece(at point: CGPoint) -> String? {
        let (eye, way) = ray(through: point), end = eye + way * 80
        let hits = room.node.hitTestWithSegment(from: SCNVector3(eye.x, eye.y, eye.z), to: SCNVector3(end.x, end.y, end.z),
                                                options: [SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.closest.rawValue,
                                                          // Soft shadows and the ground are no furniture.
                                                          SCNHitTestOption.categoryBitMask.rawValue: ~OfficeRoom.shadeCategory])
        var node = hits.first?.node
        while let here = node {
            if let name = here.name, name.hasPrefix("piece:") { return String(name.dropFirst(6)) }
            node = here.parent
        }
        return nil
    }

    /// Where a point of the view is in the room: on the floor, or on the wall it points at for what hangs there.
    public func ground(at point: CGPoint, hanging: Bool) -> (place: SIMD3<Float>, wall: String?)? {
        let (eye, way) = ray(through: point), b = room.bounds
        func meets(_ axis: Int, _ value: Float) -> SIMD3<Float>? {
            let far = (value - eye[axis]) / way[axis]
            return far.isFinite && far > 0 ? eye + way * far : nil
        }
        if !hanging {
            guard let floor = meets(1, 0) else { return nil }
            return (floor, nil)
        }
        let left = meets(0, b.x0)
        if let back = meets(2, b.z0), left == nil || back.x >= b.x0 { return (back, "back") }
        guard let left else { return nil }
        return (left, "left")
    }

    private func addMarker() {
        let plane = SCNPlane(width: 1, height: 1), paint = OfficeLight.flat(.chosen)
        paint.writesToDepthBuffer = false
        paint.readsFromDepthBuffer = false
        plane.materials = [paint]
        marker.geometry = plane
        marker.castsShadow = false
        marker.opacity = 0.34
        marker.renderingOrder = 5
        marker.isHidden = true
        scene.rootNode.addChildNode(marker)
    }

    /// Marks the floor or the wall a piece takes up, in red where it may not stand. nil marks nothing.
    public func mark(_ ground: [Float]?, wall: String?, refused: Bool) {
        stale = true
        marker.isHidden = ground?.count != 4
        guard let g = ground, g.count == 4 else { return }
        marker.geometry?.firstMaterial?.diffuse.contents = (refused ? OfficeColor.red : .chosen).platformColor
        marker.simdScale = v3(g[1] - g[0], g[3] - g[2], 1)
        let u = (g[0] + g[1]) / 2, v = (g[2] + g[3]) / 2, b = room.bounds
        switch wall {
        case nil:
            marker.simdOrientation = simd_quatf(angle: -.pi / 2, axis: v3(1, 0, 0))
            marker.simdPosition = v3(u, 0.06, v)
        case "back"?:
            marker.simdOrientation = simd_quatf(angle: 0, axis: v3(0, 1, 0))
            marker.simdPosition = v3(u, v, b.z0 + 0.14)
        default:
            marker.simdOrientation = simd_quatf(angle: .pi / 2, axis: v3(0, 1, 0))
            marker.simdPosition = v3(b.x0 + 0.14, v, u)
        }
    }

    public func hold(_ id: String, at place: SIMD3<Float>?, wall: String?) {
        room.hold(id, at: place, wall: wall)
        stale = true
    }

    // MARK: Time

    /// True while someone walks or the view moves, when it should be drawn as often as possible.
    public var isBusy: Bool {
        let moving = abs(view.zoom - aim.zoom) + abs(view.yaw - aim.yaw) + simd_distance(view.at, aim.at) + abs(pace.zoom) + abs(pace.yaw) + simd_length(pace.at)
        return moving > 0.01 || !confetti.isEmpty || people.contains { $0.walks || $0.body.isEating }
    }

    /// Moves `x` toward `to` like a weight on a spring, keeping its speed in `v`. Small steps, so a slow frame can't throw it off.
    private static func glide(_ x: inout Float, _ v: inout Float, to: Float, hz: Float, damp: Float, dt: Float) {
        let steps = max(1, Int((dt * 90).rounded(.up)))
        let h: Float = dt / Float(steps)
        let q: Float = 2 * Float.pi * hz
        for _ in 0..<steps {
            let pull: Float = q * q * (to - x)
            let drag: Float = 2 * damp * q * v
            v += (pull - drag) * h
            x += v * h
        }
    }

    public func frame(_ dt: Float, date: Date = Date()) {
        time += dt
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        let speaker = people.first { $0.agent.team && [.working, .thinking, .talking].contains($0.agent.state) }
        for p in people { live(p, dt, speaker) }
        converse()
        if let picked, !roams, let p = people.first(where: { $0.id == picked }) { aim.at = v3(p.at.x, 0.75, p.at.y) }
        followMeal()
        if still {
            view = aim
            pace = View(yaw: 0, pitch: 0, zoom: 0, at: v3(0, 0, 0), shift: 0)
        } else {
            // On springs, so the camera eases away, glides and settles. Where it looks swings a touch past; turning and zoom don't,
            // so a drag stays under the hand. The same numbers as `glide` in assets/office/office.js.
            Self.glide(&view.yaw, &pace.yaw, to: aim.yaw, hz: 1.6, damp: 1, dt: dt)
            Self.glide(&view.pitch, &pace.pitch, to: aim.pitch, hz: 1.6, damp: 1, dt: dt)
            Self.glide(&view.zoom, &pace.zoom, to: aim.zoom, hz: 1.6, damp: 1, dt: dt)
            Self.glide(&view.shift, &pace.shift, to: aim.shift, hz: 1.6, damp: 1, dt: dt)
            Self.glide(&view.lift, &pace.lift, to: aim.lift, hz: 1.6, damp: 1, dt: dt)
            Self.glide(&view.at.x, &pace.at.x, to: aim.at.x, hz: 1.05, damp: 0.82, dt: dt)
            Self.glide(&view.at.y, &pace.at.y, to: aim.at.y, hz: 1.05, damp: 0.82, dt: dt)
            Self.glide(&view.at.z, &pace.at.z, to: aim.at.z, hz: 1.05, damp: 0.82, dt: dt)
        }
        camera.simdTransform = Lens(view, distance: base / view.zoom, aspect: aspect).transform
        room.step(time: time, waiting: people.contains { $0.agent.state == .waiting }, still: still, date: date)
        fly(dt)
        SCNTransaction.commit()
        stale = still && people.contains { $0.body.isEating }
    }

    private func pose(_ p: Person) -> OfficePose {
        if isAway { return p.id == "heron" ? .sleep : .away }
        return switch p.agent.state {
        case .working: .type
        case .thinking: .think
        case .talking: .talk
        case .listening: .listen
        case .waiting: .wave
        case .error: .slump
        case .done: time - p.since > 4 ? .stand : .cheer
        case .idle: p.spot?.pose ?? .stand
        }
    }

    private func live(_ p: Person, _ dt: Float, _ speaker: Person?) {
        let state = p.agent.state, free = !isAway && (state == .idle || state == .done)
        let chats = side(of: p) != nil
        let eats = p.body.isEating
        if eats { p.movesAt = max(p.movesAt, time + 2) }
        if free && !still && !chats && !eats && p.path.isEmpty && time > p.movesAt && p.id != picked { rest(p) }
        guard let spot = p.spot else { return }
        var target = spot.yaw, walking = false
        // Nobody walks with a full mouth.
        var left = eats ? 0 : dt * (state == .waiting ? 2.3 : 1.55)
        while let next = p.path.first, left > 0 {
            let way = next - p.at, far = simd_length(way)
            walking = true
            if far > 0.02 { target = atan2(way.x, way.y) }
            if far <= left {
                p.at = next
                left -= far
                p.path.removeFirst()
            } else {
                p.at += way / far * left
                left = 0
            }
        }
        var pose = self.pose(p)
        if !walking {
            if state == .listening, let speaker, speaker !== p { target = atan2(speaker.at.x - p.at.x, speaker.at.y - p.at.y) }
            else if pose == .talk && p.agent.team { target = spot.yaw + sin(time * 0.6) * 0.35 }
            else if free && p.id == picked && !spot.sits { target = view.yaw }
            if pose == .type && !spot.sits { pose = .stand }
            if chats { pose = bubble(of: p).isEmpty ? .listen : .talk }
            else if time < p.showsOffUntil && free { pose = .cheer }
        } else {
            pose = .walk
        }
        // Who sits with their back to the owner gets up for a treat and turns round. What they do is still on their name.
        let sits = spot.sits && !(eats && (!p.path.isEmpty || cos(spot.yaw - view.yaw) < 0.55))
        if eats, !sits {
            target = view.yaw
            if state != .waiting { pose = .stand }
        }
        p.walks = walking
        if still {
            p.yaw = target
        } else {
            let apart = atan2(sin(target - p.yaw), cos(target - p.yaw))
            p.yaw += apart * (1 - exp(-9 * dt))
        }
        p.body.root.simdPosition = v3(p.at.x, 0.02, p.at.y)
        p.body.root.simdOrientation = simd_quatf(angle: p.yaw, axis: v3(0, 1, 0))
        p.body.step(pose, seated: !walking && sits && pose != .cheer, time: time, dt: dt, still: still)
        p.lid.isHidden = walking || state == .error || !isAtDeskWork(state) || spot != room.desks[p.desk].spot
        let ring: OfficeColor? = isAway ? nil : state == .waiting ? .gold : state == .error ? .red
            : p.agent.outside && state != .idle ? .violet : p.id == picked ? .chosen : nil
        p.halo.isHidden = ring == nil
        p.halo.simdPosition = v3(p.at.x, 0.055, p.at.y)
        if let ring { p.halo.geometry?.firstMaterial?.diffuse.contents = ring.platformColor }
    }

    // MARK: Confetti

    private func celebrate(_ p: Person) {
        guard !still else { return }
        let paint: [OfficeColor] = [.slate, .sky, .lagoon, .reed, .rose, .clay]
        for i in 0..<30 where confetti.count < 90 {
            let plane = SCNPlane(width: 0.07, height: 0.1)
            plane.materials = [OfficeLight.flat(paint[i % paint.count])]
            let node = SCNNode(geometry: plane)
            node.castsShadow = false
            node.simdPosition = v3(p.at.x, 1.25, p.at.y)
            scene.rootNode.addChildNode(node)
            let a = Float.random(in: 0...(2 * .pi)), v = Float.random(in: 0.6...1.9)
            confetti.append(Bit(node: node, life: .random(in: 1.7...2.3), speed: v3(cos(a) * v, .random(in: 2.4...4.1), sin(a) * v),
                                turn: v3(.random(in: 0...9), .random(in: 0...9), .random(in: 0...9))))
        }
    }

    private func fly(_ dt: Float) {
        for i in confetti.indices {
            confetti[i].life -= dt
            confetti[i].speed.y -= 5.2 * dt
            confetti[i].speed *= max(0, 1 - 0.9 * dt)
            let bit = confetti[i]
            var at = bit.node.simdPosition + bit.speed * dt
            if at.y < 0.06 {
                at.y = 0.06
                confetti[i].speed = SIMD3()
            }
            bit.node.simdPosition = at
            bit.node.simdOrientation = OfficeShape.rotation(bit.turn.x + bit.life * 7, bit.turn.y + bit.life * 5, bit.turn.z)
            if bit.life <= 0 { bit.node.removeFromParentNode() }
        }
        confetti.removeAll { $0.life <= 0 }
    }

    // MARK: Names

    public func tags() -> [Tag] {
        let lens = Lens(view, distance: base / view.zoom, aspect: aspect)
        return people.map { p in
            let at = lens.project(v3(p.at.x, 1.85, p.at.y))
            let point = CGPoint(x: CGFloat((at.x + 1) / 2) * size.width, y: CGFloat((1 - at.y) / 2) * size.height)
            let seen = point.x >= 0 && point.x <= size.width && point.y >= 0 && point.y <= size.height + 40
            return Tag(id: p.id, name: p.agent.name, says: OfficeWords.tag(p.agent), bubble: bubble(of: p), state: p.agent.state,
                       outside: p.agent.outside, chosen: p.id == picked, point: seen ? point : nil, near: -at.z)
        }
    }

    /// Where a head is on the view, and for whoever is out of sight, where at the edge the way to them begins.
    public struct Head: Equatable {
        public enum Side: Sendable { case left, right, above, below }
        public var id: String
        public var crown: CGPoint
        public var chin: CGPoint
        public var away: Side?
    }

    /// Who speaks to another agent right now, and the words.
    public var speech: (id: String, says: String)? {
        for p in people {
            let says = bubble(of: p)
            if !says.isEmpty { return (p.id, says) }
        }
        return nil
    }

    /// Everyone in the room. `edge` is how far from the free part's edge the ones out of sight are named.
    public func heads(edge: CGSize = CGSize(width: 60, height: 24)) -> [Head] {
        let lens = Lens(view, distance: base / view.zoom, aspect: aspect)
        func point(_ p: Person, _ up: Float) -> CGPoint {
            let at = lens.project(v3(p.at.x, up, p.at.y))
            return CGPoint(x: CGFloat((at.x + 1) / 2) * size.width, y: CGFloat((1 - at.y) / 2) * size.height)
        }
        let free = CGRect(x: 0, y: covered.top, width: size.width, height: max(1, size.height - covered.top - covered.bottom))
        return people.map { p in
            let crown = point(p, 1.72), chin = point(p, 1.0)
            let side: Head.Side? = crown.x < free.minX + 6 ? .left : crown.x > free.maxX - 6 ? .right
                : chin.y < free.minY ? .above : crown.y > free.maxY ? .below : nil
            guard let side else { return Head(id: p.id, crown: crown, chin: chin) }
            let at = CGPoint(x: min(max(crown.x, free.minX + edge.width), max(free.minX + edge.width, free.maxX - edge.width)),
                             y: min(max(crown.y, free.minY + edge.height), max(free.minY + edge.height, free.maxY - edge.height)))
            return Head(id: p.id, crown: at, chin: at, away: side)
        }
    }

    /// Tests: where someone stands, and whether they are still on their way.
    func whereabouts(of id: String) -> (at: SIMD2<Float>, spot: OfficeSpot?, walks: Bool)? {
        people.first { $0.id == id }.map { ($0.at, $0.spot, !$0.path.isEmpty) }
    }
}
