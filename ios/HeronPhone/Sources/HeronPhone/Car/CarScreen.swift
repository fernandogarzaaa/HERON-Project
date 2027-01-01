#if os(iOS)
import CarPlay
import HeronAvatar
import Observation

/// What the car shows: whom to call, and during a call Apple's voice screen, which says only whether the agent listens, thinks
/// or speaks. Nothing that was said appears there, no card and no question: those wait on the iPhone.
@MainActor
final class CarScreen: NSObject, CPInterfaceControllerDelegate {
    /// What stands over the list.
    private enum Over: Equatable { case voice, note(String) }

    private let controller: CPInterfaceController
    private let stage: Stage
    private let list = CPListTemplate(title: AppName.text, sections: [])
    private var voice: CPVoiceControlTemplate?
    private var voiceLooks: [String: AgentLook] = [:]
    private var wanted: Over?
    private var shown: Over?
    /// The car is changing screens. It takes one change at a time.
    private var isMoving = false
    private var calling: Task<Void, Never>?
    private var hadCall = false
    /// Who is on the voice screen's picture.
    private var whom = "heron"
    private var isHere = false
    /// Counts how often the app came up, so that following from an earlier time ends.
    private var visit = 0
    private var listed: [PhoneModel.Callable] = []
    private var faces: [String: (look: AgentLook, picture: UIImage?)] = [:]
    private var drawing: Task<Void, Never>?

    private var call: PhoneCall { stage.call }
    private var model: PhoneModel { stage.model }

    init(_ controller: CPInterfaceController, stage: Stage) {
        (self.controller, self.stage) = (controller, stage)
        super.init()
        controller.delegate = self
    }

    /// The driver opened the app. It is for talking, so it calls Heron at once.
    func open() {
        // Nothing can stand over the list before it is there.
        isMoving = true
        enter()
        Task {
            _ = try? await controller.setRootTemplate(list, animated: false)
            isMoving = false
            settle()
        }
        if !call.isOn, !call.isConnecting { ring("heron") }
    }

    func enter() {
        guard !isHere else { return }
        isHere = true
        stage.show(.car)
        visit += 1
        update()
        follow(visit)
    }

    func leave() {
        guard isHere else { return }
        isHere = false
        stopCalling()
        drawing?.cancel()
        // Ends the call too.
        stage.hide(.car)
        hadCall = false
        put(nil)
    }

    // MARK: Calling

    private func ring(_ agent: String) {
        guard calling == nil, !call.isOn, !call.isConnecting else { return }
        if let why = CarRules.State.now(model).refusal { return put(.note(why)) }
        whom = agent
        put(.voice)
        calling = Task { [weak self] in
            let why = await self?.connect(agent)
            guard !Task.isCancelled, let self else { return }
            calling = nil
            if call.isOn { update() } else { put(why.map(Over.note)) }
        }
        tellState()
    }

    /// Why the call didn't start, if it didn't.
    private func connect(_ agent: String) async -> String? {
        guard await model.wakes(within: 15) else { return CarRules.noAnswer }
        guard model.aiToAllow.isEmpty else { return CarRules.needsYes }
        // The microphone opens only behind the voice screen.
        for _ in 0..<50 where shown != .voice || isMoving {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return nil }
        }
        guard shown == .voice, !Task.isCancelled else { return nil }
        await call.start(agent)
        return call.isOn ? nil : call.note
    }

    private func stopCalling() {
        calling?.cancel()
        calling = nil
    }

    private func hangUp() {
        stopCalling()
        call.hangUp()
        put(nil)
    }

    // MARK: Following the call

    /// Calls `update` after each change of what it reads.
    private func follow(_ visit: Int) {
        withObservationTracking {
            _ = (model.callable, model.looks, call.isOn, call.isConnecting, call.phase, call.agent, call.isMuted, call.note)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isHere, self.visit == visit else { return }
                self.update()
                self.follow(visit)
            }
        }
    }

    private func update() {
        fill()
        if call.isOn || call.isConnecting {
            (hadCall, whom) = (true, call.agent)
            put(.voice)
        } else if hadCall, calling == nil {
            hadCall = false
            put(call.note.map(Over.note))
        }
        tellState()
    }

    private func fill() {
        drawFaces()
        guard listed != model.callable || list.sections.isEmpty else { return }
        listed = model.callable
        list.updateSections([CPListSection(items: listed.prefix(CPListTemplate.maximumItemCount).map { one in
            let item = CPListItem(text: "Talk to \(one.name)", detailText: nil, image: faces[one.id]?.picture)
            item.handler = { [weak self] _, done in
                self?.ring(one.id)
                done()
            }
            return item
        })])
    }

    private func drawFaces() {
        let missing = model.callable.filter { faces[$0.id]?.look != model.look(of: $0.id) }
        guard !missing.isEmpty, drawing == nil else { return }
        drawing = Task { [weak self] in
            for one in missing {
                guard let self, !Task.isCancelled else { break }
                let look = model.look(of: one.id)
                let drawn = await AvatarPicture.load(look: look, pixels: 270)
                guard !Task.isCancelled else { break }
                // Also kept when it can't be drawn, so it isn't tried forever.
                faces[one.id] = (look, drawn.map { UIImage(cgImage: $0, scale: 3, orientation: .up) })
            }
            guard let self else { return }
            drawing = nil
            // Made again with the pictures.
            listed = []
            if isHere, !Task.isCancelled { fill() }
        }
    }

    // MARK: The voice screen

    private static let titles = ["calling": "Calling", "listening": "Listening", "thinking": "Thinking", "speaking": "Speaking", "muted": "Microphone off"]

    private var state: String {
        guard call.isOn else { return "calling" }
        return switch call.phase {
        case .connecting: "calling"
        case .listening, .hearing: "listening"
        case .thinking: "thinking"
        case .speaking: "speaking"
        case .muted: "muted"
        }
    }

    static func voiceIdentifier(_ phase: String, speaker: String, look: AgentLook, prepared: [String: AgentLook]) -> String {
        prepared[speaker] == look ? "\(phase).\(speaker)" : phase
    }

    private func tellState() {
        guard shown == .voice, !isMoving, let voice else { return }
        let selection = Self.voiceIdentifier(state, speaker: whom, look: model.look(of: whom), prepared: voiceLooks)
        if voice.activeStateIdentifier != selection { voice.activateVoiceControlState(withIdentifier: selection) }
    }

    private func voiceScreen() -> CPVoiceControlTemplate {
        voiceLooks.removeAll()
        var states = voiceStates(image: UIImage(systemName: "waveform"), speaker: nil)
        for one in model.callable.prefix(CPListTemplate.maximumItemCount) {
            guard voiceLooks[one.id] == nil, let face = faces[one.id],
                  face.look == model.look(of: one.id), let image = face.picture else { continue }
            voiceLooks[one.id] = face.look
            states += voiceStates(image: image, speaker: one.id)
        }
        return CPVoiceControlTemplate(voiceControlStates: states)
    }

    private func voiceStates(image: UIImage?, speaker: String?) -> [CPVoiceControlState] {
        Self.titles.sorted { $0.key < $1.key }.map { id, title in
            let key = speaker.map { Self.voiceIdentifier(id, speaker: $0, look: model.look(of: $0), prepared: voiceLooks) } ?? id
            let state = CPVoiceControlState(identifier: key, titleVariants: [title], image: image, repeats: false)
            // Buttons on this screen came with iOS 26.4, as did the kind of app that Heron is in a car.
            #if compiler(>=6.3)
            if #available(iOS 26.4, *) {
                let isOff = id == "muted"
                let mute = CPButton(image: UIImage(systemName: isOff ? "mic.slash.fill" : "mic.fill") ?? UIImage()) { [weak self] _ in self?.call.setMuted(!isOff) }
                let end = CPButton(image: UIImage(systemName: "phone.down.fill") ?? UIImage()) { [weak self] _ in self?.hangUp() }
                (mute.title, end.title) = (isOff ? "Unmute" : "Mute", "End")
                state.actionButtons = [mute, end]
            }
            #endif
            return state
        }
    }

    // MARK: Changing screens

    private func put(_ next: Over?) {
        wanted = next
        settle()
    }

    private func settle() {
        guard !isMoving, shown != wanted else { return }
        isMoving = true
        let next = wanted
        Task {
            if shown != nil {
                _ = try? await controller.dismissTemplate(animated: true)
                (shown, voice) = (nil, nil)
            }
            if let next, await present(next) { shown = next } else if next == wanted, next != nil {
                // The car would not show it. No call goes on without its screen.
                wanted = nil
                if next == .voice { hangUp() }
            }
            isMoving = false
            tellState()
            settle()
        }
    }

    private func present(_ next: Over) async -> Bool {
        let template: CPTemplate
        switch next {
        case .voice:
            let made = voiceScreen()
            (voice, template) = (made, made)
        case .note(let why):
            template = CPAlertTemplate(titleVariants: [why], actions: [CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.put(nil) }])
        }
        return (try? await controller.presentTemplate(template, animated: true)) ?? false
    }

    /// The driver closed it with the car's own button.
    func templateDidDisappear(_ template: CPTemplate, animated: Bool) {
        guard !isMoving, shown != nil, template !== list else { return }
        let was = shown
        (shown, voice, wanted) = (nil, nil, nil)
        if was == .voice { hangUp() }
    }
}
#endif
