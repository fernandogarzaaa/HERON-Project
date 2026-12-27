import Foundation

/// Jobs, quiet hours and "ask me first" rules at the chosen computer.
extension PhoneModel {
    // MARK: Jobs

    /// A computer that is too old for this has no list, and nothing is said about it.
    func loadJobs() async {
        guard let link = line, let now = try? await link.jobs(), isCurrent(link) else { return }
        jobs = now
    }

    /// Pause a job, or go on with it.
    func turn(_ job: Jobs.Job, on: Bool) async {
        guard let link = line else { return }
        do {
            let now = try await link.turn(job: job.id, on: on)
            if isCurrent(link) { jobs = now }
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            await loadJobs()
        }
    }

    /// Run a job once now, after `confirm` had the owner say so. True when it began.
    func run(_ job: Jobs.Job, confirm: () async -> Bool) async -> Bool {
        guard let link = line, await confirm(), isCurrent(link) else { return false }
        do {
            try await link.run(job: job.id)
            if isCurrent(link) { began(job) }
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            await loadJobs()
            return false
        }
    }

    /// The computer has started it.
    func began(_ job: Jobs.Job) {
        if let i = jobs?.jobs.firstIndex(where: { $0.id == job.id }) { jobs?.jobs[i].running = true }
    }

    // MARK: Quiet hours

    func loadQuietHours() async {
        guard let link = line else { return }
        do {
            let now = try await link.quietHours()
            if isCurrent(link) { quietHours = now }
        } catch { if isCurrent(link) { problem = Self.describe(error) } }
    }

    /// Nil for none. False when the computer didn't take them.
    @discardableResult
    func setQuiet(_ day: QuietDay?) async -> Bool {
        guard let link = line else { return false }
        do {
            let now = try await link.setQuietHours(from: day?.from, to: day?.to)
            if isCurrent(link) { quietHours = now }
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    // MARK: Ask me first

    func loadRules() async {
        guard let link = line else { return }
        do {
            let now = try await link.askRules()
            if isCurrent(link) { askRules = now }
        } catch { if isCurrent(link) { problem = Self.describe(error) } }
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
        guard let link = line else { return }
        do {
            let now = try await link.computerSettings()
            if isCurrent(link) {
                computerSettings = now
                rememberMainBot(now.persona.name)
            }
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
        }
    }

    @discardableResult
    func saveComputerSettings(_ patch: ComputerSettingsPatch) async -> Bool {
        guard let link = line else { return false }
        do {
            let now = try await link.saveComputerSettings(patch)
            if isCurrent(link) {
                computerSettings = now
                rememberMainBot(now.persona.name)
            }
            return true
        } catch {
            if isCurrent(link) { problem = Self.describe(error) }
            return false
        }
    }

    static func forgetRules(_ computer: String, in settings: UserDefaults) { settings.removeObject(forKey: unwantedKey(computer)) }
}
