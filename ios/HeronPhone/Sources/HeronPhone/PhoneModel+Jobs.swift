import Foundation

/// Jobs, quiet hours and "ask me first" rules at the chosen computer.
extension PhoneModel {
    struct JobQuestion: Equatable {
        let computerSession: UUID
        let agent: String
        let need: Need
    }

    func jobQuestion(_ need: Need) -> JobQuestion {
        JobQuestion(computerSession: visitSelection, agent: asker(need)?.id ?? "heron", need: need)
    }

    func checkJobQuestion(_ question: JobQuestion) async -> Bool {
        guard question.computerSession == visitSelection, !Task.isCancelled else { return false }
        let loaded = await loadNeeds()
        guard question.computerSession == visitSelection, !Task.isCancelled else { return false }
        guard loaded, status == .awake else {
            problem = "Couldn’t check this question. Try again."
            return false
        }
        guard questions(of: question.agent, first: question.need) != nil else {
            problem = "That question changed or was answered. Check the current list."
            return false
        }
        return true
    }

    func questions(of agent: String, first selected: Need?) -> [Need]? {
        var items = needs(of: agent)
        guard let selected else { return items }
        guard let index = items.firstIndex(of: selected) else { return nil }
        let current = items.remove(at: index)
        items.insert(current, at: 0)
        return items
    }
    // MARK: Jobs

    /// A computer that is too old for this has no list, and nothing is said about it.
    func loadJobs() async {
        guard let link = line, !Task.isCancelled else { return }
        if case .notPaired = status { return }
        jobsRequest += 1
        let request = jobsRequest
        guard let now = try? await link.jobs(), isCurrent(link), request == jobsRequest, !Task.isCancelled else { return }
        jobs = now
    }

    private func canChangeJob(_ job: Jobs.Job) -> Bool {
        guard let jobs, jobs.readOnly != true, !Task.isCancelled else { return false }
        return jobs.jobs.contains { $0.id == job.id }
    }

    /// Pause a job, or go on with it.
    func turn(_ job: Jobs.Job, on: Bool) async {
        guard canChangeJob(job), let link = line else { return }
        jobsRequest += 1
        let request = jobsRequest
        do {
            let now = try await link.turn(job: job.id, on: on)
            guard isCurrent(link), request == jobsRequest, !Task.isCancelled else { return }
            jobs = now
        } catch {
            guard isCurrent(link), request == jobsRequest, !Task.isCancelled else { return }
            problem = Self.describe(error)
            await loadJobs()
        }
    }

    /// Run a job once now, after `confirm` had the owner say so. True when it began.
    func run(_ job: Jobs.Job, confirm: () async -> Bool) async -> Bool {
        let selection = linkSelection
        guard canChangeJob(job), let link = line, await confirm(),
              selection == linkSelection, isCurrent(link), canChangeJob(job) else { return false }
        do {
            try await link.run(job: job.id)
            guard selection == linkSelection, isCurrent(link) else { return false }
            began(job)
            return true
        } catch {
            guard selection == linkSelection, isCurrent(link), !Task.isCancelled else { return false }
            problem = Self.describe(error)
            await loadJobs()
            return false
        }
    }

    /// The computer has started it.
    func began(_ job: Jobs.Job) {
        if let i = jobs?.jobs.firstIndex(where: { $0.id == job.id }) { jobs?.jobs[i].running = true }
    }

    // MARK: Quiet hours

    enum QuietPhase: Equatable {
        case idle, checking(UUID), ready, saving, failed(String)
    }

    var canEditQuietHours: Bool {
        guard quietPhase == .ready, let quietHours else { return false }
        return quietHours.readOnly != true
    }

    func loadQuietHours() async {
        guard let link = line, quietPhase != .saving, !Task.isCancelled else { return }
        let request = QuietPhase.checking(UUID())
        quietPhase = request
        do {
            let hours = try await link.quietHours()
            guard quietPhase == request else { return }
            try Task.checkCancellation()
            quietHours = hours
            quietPhase = .ready
        } catch {
            guard quietPhase == request else { return }
            quietPhase = Task.isCancelled ? .idle : .failed("Couldn’t refresh quiet hours. \(Self.describe(error))")
        }
    }

    /// Nil for none. False when the computer didn't take them.
    @discardableResult
    func setQuiet(_ day: QuietDay?) async -> Bool {
        guard canEditQuietHours, let link = line, !Task.isCancelled else { return false }
        let selection = linkSelection
        quietPhase = .saving
        do {
            let now = try await link.setQuietHours(from: day?.from, to: day?.to)
            guard selection == linkSelection else { return false }
            quietHours = now
            guard now.from == day?.from, now.to == day?.to else {
                quietPhase = .failed("The Mac returned different quiet hours. Check the schedule before trying again.")
                return false
            }
            quietPhase = .ready
            return true
        } catch {
            if selection == linkSelection {
                quietPhase = .failed("Couldn’t confirm this change. Refresh before trying again. \(Self.describe(error))")
            }
            return false
        }
    }

    // MARK: Ask me first

    func loadRules() async {
        guard let link = line else { return }
        rulesProblem = nil
        do {
            let now = try await link.askRules()
            if isCurrent(link) { (askRules, rulesProblem) = (now, nil) }
        } catch {
            guard isCurrent(link), !Task.isCancelled else { return }
            if askRules == nil { rulesProblem = Self.describe(error) } else { problem = Self.describe(error) }
        }
    }

    /// True when the computer has it.
    @discardableResult
    func add(_ rule: NewRule) async -> Bool {
        guard let link = line else { return false }
        do {
            let now = try await link.add(rule)
            guard isCurrent(link) else { return true }
            askRules = now
            if case .offer(let id) = rule, ruleOffer?.id == id { ruleOffer = nil }
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    private static func unwantedKey(_ computer: String) -> String { "rules-not-wanted-\(computer)" }

    /// After a no: the rule that would have Heron ask about this each time. One the owner didn't want is not offered again.
    func offerRule(after need: Need) {
        guard let offer = need.askRule, let chosen, !(settings.stringArray(forKey: Self.unwantedKey(chosen)) ?? []).contains(offer.id) else { return }
        ruleOffer = offer
    }

    func declineRule() {
        guard let offer = ruleOffer, let chosen else { return }
        ruleOffer = nil
        settings.set((settings.stringArray(forKey: Self.unwantedKey(chosen)) ?? []) + [offer.id], forKey: Self.unwantedKey(chosen))
    }

    // MARK: Safe Mac settings mirror

    func loadComputerSettings() async {
        _ = await updateComputerSettings(nil)
    }

    @discardableResult
    func saveComputerSettings(_ patch: ComputerSettingsPatch) async -> Bool {
        await updateComputerSettings(patch)
    }

    private func updateComputerSettings(_ patch: ComputerSettingsPatch?) async -> Bool {
        settingsRequest += 1
        let request = settingsRequest
        computerSettingsProblem = nil
        guard let link = line else {
            computerSettingsProblem = "Pair this phone with a computer first."
            return false
        }
        let previousName = mainName
        do {
            var now: ComputerSettings
            if let patch { now = try await link.saveComputerSettings(patch) }
            else { now = try await link.computerSettings() }
            guard isCurrent(link), request == settingsRequest, !Task.isCancelled else { return false }
            if patch?.name == nil, previousName != mainName { now.persona.name = mainName }
            computerSettings = now
            rememberMainBot(now.persona.name)
            return true
        } catch {
            if isCurrent(link), request == settingsRequest, !Task.isCancelled { computerSettingsProblem = Self.describe(error) }
            return false
        }
    }

    static func forgetRules(_ computer: String, in settings: UserDefaults) { settings.removeObject(forKey: unwantedKey(computer)) }
}
