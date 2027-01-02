import CoreFoundation
import Foundation
import HeronInspector

/// Decoding of the core's wire formats (heron-v1.md §3 and §4, `src/server.rs`, `src/store.rs`,
/// `src/events.rs`) into the plain models the views read.
///
/// The wire types are private `Decodable` DTOs; the app's models stay plain structs so previews and
/// snapshots keep building them directly. Required fields throw `DecodingError`: a field the core stops
/// sending fails loudly instead of turning into a default. Only fields the core omits by design are optional.
public enum CoreWire {
    // MARK: Decoder

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try decoder().decode(type, from: data)
    }

    /// `GET /api/recipes`, `POST /api/recipes/preview`, `POST /api/recipes/dry-run`.
    public static func recipes(_ data: Data) throws -> [RecipeSummary] { try decode([RecipeSummary].self, data) }
    public static func recipePreview(_ data: Data) throws -> RecipePreview { try decode(RecipePreview.self, data) }
    public static func recipeDryRun(_ data: Data) throws -> RecipeDryRun { try decode(RecipeDryRun.self, data) }

    static func date(_ unix: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(unix)) }

    // MARK: Endpoint line

    /// `{"port":…,"token":"…","background_owner":true,"version":"0.3.1"}`, the one line `serve --print-endpoint` prints.
    public static func endpoint(line: String) throws -> CoreEndpoint {
        struct DTO: Decodable { var port: Int; var token: String; var backgroundOwner: Bool; var version: String }
        let dto = try decode(DTO.self, Data(line.utf8))
        return CoreEndpoint(port: dto.port, token: dto.token, backgroundOwner: dto.backgroundOwner, version: dto.version)
    }

    // MARK: State

    private static func status(_ mode: UnrestrictedMode?, legacy: Bool?, until: Double?) -> UnrestrictedMode? {
        guard mode != nil || until != nil else { return nil }
        let active = (mode?.active ?? legacy ?? false) && mode?.expired != true
        var end = mode?.expiresAt
        if end ?? 0 <= 0 {
            if let remaining = mode?.remainingSecs, remaining > 0 {
                end = Int64(exactly: (Date().timeIntervalSince1970 + Double(remaining)).rounded(.down))
            } else {
                end = until.flatMap { Int64(exactly: $0.rounded(.down)) }
            }
        }
        return UnrestrictedMode(active: active, expiresAt: end, remainingSecs: mode?.remainingSecs, expired: mode?.expired)
    }

    public static func state(_ data: Data) throws -> CoreState {
        struct DTO: Decodable {
            var name: String; var version: String; var model: String; var modelLabel: String?; var mode: String; var workspace: String
            var paused: Bool; var waiting: Int; var unread: Int; var memories: Int; var onboarded: Bool
            var riskNoticeAccepted: Bool; var sandbox: String; var hasKey: Bool; var modelReady: Bool?; var unrestricted: Bool?
            var unrestrictedMode: UnrestrictedMode?; var unrestrictedUntil: Double?
        }
        let d = try decode(DTO.self, data)
        var state = CoreState(name: d.name, version: d.version, model: d.model, modelLabel: d.modelLabel, mode: try mode(d.mode), workspace: d.workspace,
                         paused: d.paused, waiting: d.waiting, unread: d.unread, memories: d.memories, onboarded: d.onboarded,
                         riskNoticeAccepted: d.riskNoticeAccepted, sandbox: d.sandbox, hasKey: d.hasKey)
        state.modelReady = d.modelReady
        state.unrestrictedMode = status(d.unrestrictedMode, legacy: d.unrestricted, until: d.unrestrictedUntil)
        state.unrestricted = state.unrestrictedMode?.active ?? d.unrestricted ?? false
        return state
    }

    static func mode(_ name: String) throws -> PermissionMode {
        guard let m = PermissionMode(rawValue: name) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown permission mode \(name)"))
        }
        return m
    }

    // MARK: Spoken turns

    /// The body of `POST /api/voice/utterance`. No `evidence` yet: without an enrollment the core takes
    /// every spoken turn as outside content, and a key that is not there cannot be forged.
    public static func utteranceBody(_ u: SpokenUtterance, sessionID: String?, agent: String?) -> [String: Any] {
        var body: [String: Any] = [
            "text": u.text,
            "source": u.source.rawValue,
            "utterance": ["start_ms": u.startMs, "end_ms": u.endMs],
            "heron_speaking": u.heronSpeaking,
        ]
        if let sessionID { body["session_id"] = sessionID }
        if let agent = agent?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty { body["agent_id"] = agent }
        if let last = u.lastPlaybackEndMs { body["last_playback_end_ms"] = last }
        if u.overlapsPlayback { body["overlaps_playback"] = true }
        if u.othersPlaying { body["others_playing"] = true }
        if let evidence = u.evidence { body["evidence"] = evidence.wire }
        if !u.attachments.isEmpty { body["attachments"] = u.attachments.map(\.wire) }
        if u.isCall { body["call"] = true }
        if u.interrupted { body["interrupted"] = true }
        return body
    }

    /// `POST /api/link/enrollment`.
    public static func enrollmentBody(face: [Float], voice: [Float], pins: IdentityModelPins) -> [String: Any] {
        var models: [String: Any] = ["face": IdentityModelID.face, "voice": IdentityModelID.voice,
                                     "face_sha256": pins.faceSHA256, "voice_sha256": pins.voiceSHA256]
        if let mean = pins.voiceMeanSHA256 { models["voice_mean_sha256"] = mean }
        return ["face": face.map { Double($0) }, "voice": voice.map { Double($0) }, "models": models]
    }

    /// `GET /api/link/enrollment`: `{enrolled: false, owner_verdict}` or the stored enrollment.
    public static func enrollment(_ data: Data) throws -> (enrollment: LinkEnrollment?, trustVerifiedVoice: Bool) {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "expected a JSON object"))
        }
        let trust = o["owner_verdict"] as? Bool ?? false
        guard o["enrolled"] as? Bool == true else { return (nil, trust) }
        let floats = { (key: String) -> [Float] in (o[key] as? [NSNumber])?.map(\.floatValue) ?? [] }
        let models = o["models"] as? [String: Any] ?? [:]
        let pins = IdentityModelPins(faceSHA256: models["face_sha256"] as? String ?? "", voiceSHA256: models["voice_sha256"] as? String ?? "",
                                     voiceMeanSHA256: models["voice_mean_sha256"] as? String)
        let enrollment = LinkEnrollment(version: o["enrollment_version"] as? String ?? "", stale: o["stale"] as? Bool ?? true,
                                        faceThreshold: (o["face_threshold"] as? NSNumber)?.doubleValue ?? 1,
                                        voiceThreshold: (o["voice_threshold"] as? NSNumber)?.doubleValue ?? 1,
                                        face: floats("face"), voice: floats("voice"), pins: pins)
        return (enrollment, trust)
    }

    /// The answer of a phrase that did not start a run: a JSON object with `dropped` or `stop` set.
    public static func utteranceAnswer(_ data: Data) throws -> UtteranceOutcome {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "expected a JSON object"))
        }
        if let draft = o["draft"] as? String { return .draft(draft) }
        if o["dropped"] as? Bool == true { return .dropped }
        if o["stop"] as? Bool == true { return .stop(mutedUntilMs: (o["muted_until_ms"] as? NSNumber)?.int64Value) }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "an utterance answer is a stream, a draft, dropped or stop"))
    }

    // MARK: Sessions

    public static func sessions(_ data: Data) throws -> [SessionSummary] {
        // `pinned` and `archived` are missing from a core older than the sidebar's menu.
        // `origin` is missing from a core older than Agent Link: every conversation on it was typed.
        struct DTO: Decodable { var id: String; var title: String; var updatedAt: Int; var messages: Int; var pinned: Bool?; var archived: Bool?; var origin: String? }
        return try decode([DTO].self, data).map {
            SessionSummary(id: $0.id, title: $0.title, updatedAt: date($0.updatedAt), messages: $0.messages,
                           pinned: $0.pinned ?? false, archived: $0.archived ?? false, origin: $0.origin ?? SessionSummary.typedOrigin)
        }
    }

    /// `GET /api/sessions/{id}`. The core serves the model's raw transcript (user, assistant with `tool_calls`,
    /// `tool` results); this folds it into what the chat shows: tool results become the steps of the assistant
    /// message that called them, and an assistant turn split by tool calls reads as one message.
    public static func session(_ data: Data) throws -> SessionDetail {
        struct Call: Decodable { struct Fn: Decodable { var name: String; var arguments: String? }; var id: String; var function: Fn }
        struct Raw: Decodable { var role: String; var content: String?; var toolCalls: [Call]?; var toolCallId: String?; var sources: [FileSource]? }
        struct DTO: Decodable { var id: String; var title: String; var messages: [Raw]; var busy: Bool; var interrupted: Bool; var tainted: Bool?; var origin: String?; var team: Bool?; var waiting: [WaitingMessage]?; var borrowed: Bool?; var agent: String? }
        let d = try decode(DTO.self, data)
        let isTeam = d.team ?? false

        var out: [SessionMessage] = []
        // Where each call's step lives, to attach its result: (message index in `out`, step index).
        var stepOf: [String: (Int, Int)] = [:]
        var lastWasAssistant = false
        for (index, raw) in d.messages.enumerated() {
            switch raw.role {
            case "user":
                out.append(SessionMessage(id: index, role: "user", content: raw.content ?? "", toolCalls: []))
                lastWasAssistant = false
            case "assistant":
                let steps = (raw.toolCalls ?? []).map {
                    ToolCallInfo(id: $0.id, name: $0.function.name, summary: stepSentence(name: $0.function.name, arguments: $0.function.arguments),
                                 ok: nil, durationMs: nil, untrusted: false)
                }
                var text = raw.content ?? ""
                var sources = raw.sources ?? []
                // In a team chat each message is another bot's.
                if lastWasAssistant, !isTeam, var previous = out.popLast() {
                    (text, sources) = FileSource.shifted(text, sources, by: previous.sources.count)
                    previous.sources += sources
                    if !text.isEmpty { previous.content += previous.content.isEmpty ? text : "\n\n" + text }
                    previous.toolCalls += steps
                    out.append(previous)
                } else {
                    out.append(SessionMessage(id: index, role: "assistant", content: text, toolCalls: steps, sources: sources))
                }
                let at = out.count - 1
                for (n, step) in out[at].toolCalls.enumerated() { stepOf[step.id] = (at, n) }
                lastWasAssistant = true
            case "tool":
                if let id = raw.toolCallId, let (m, s) = stepOf[id] {
                    out[m].toolCalls[s].ok = !(raw.content ?? "").hasPrefix("Error")
                }
            default:
                break
            }
        }
        return SessionDetail(id: d.id, title: d.title, messages: out, busy: d.busy, interrupted: d.interrupted, tainted: d.tainted ?? false, origin: d.origin ?? SessionSummary.typedOrigin, isTeam: isTeam, waiting: d.waiting ?? [], borrowed: d.borrowed ?? false, agent: d.agent)
    }

    /// "write file · plan.md": the tool's name in words and its first argument, since the transcript has no summary.
    static func stepSentence(name: String, arguments: String?) -> String {
        let words = name.replacingOccurrences(of: "_", with: " ")
        guard let arguments, let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any] else { return words }
        for key in ["path", "command", "query", "url", "title", "to", "name"] {
            if let value = object[key] as? String, !value.isEmpty {
                let one = value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
                return "\(words) · \(one.count > 60 ? String(one.prefix(60)) + "…" : one)"
            }
        }
        return words
    }

    // MARK: Approvals

    /// `GET /api/approvals/live`: each item is an `approval` event with its `session_id`, decoded the same way.
    public static func liveApprovals(_ data: Data) throws -> [ApprovalRequest] {
        guard let items = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "live approvals are a JSON array"))
        }
        return try items.map { item in
            let one = try JSONSerialization.data(withJSONObject: item)
            guard case .approval(let request)? = try envelope(one).event?.kind else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "a live approval is an approval event"))
            }
            return request
        }
    }

    public static func parkedApprovals(_ data: Data) throws -> [ParkedApproval] {
        struct DTO: Decodable {
            var id: Int; var ts: Int; var sessionId: String; var tool: String; var summary: String; var detail: String
            var risk: String; var tainted: Bool; var origin: String; var status: String; var card: String; var alwaysText: String?
            var alwaysSite: String?; var alwaysSiteText: String?; var chat: String?
        }
        return try decode([DTO].self, data).map {
            ParkedApproval(id: $0.id, timestamp: date($0.ts), sessionID: $0.sessionId, tool: $0.tool, summary: $0.summary, detail: $0.detail,
                           risk: $0.risk, tainted: $0.tainted, origin: $0.origin, status: $0.status, card: $0.card, alwaysText: $0.alwaysText,
                           alwaysSite: $0.alwaysSite, alwaysSiteText: $0.alwaysSiteText, chat: $0.chat)
        }
    }

    // MARK: Today, inbox, suggestions

    public static func today(_ data: Data) throws -> TodaySummary {
        struct Due: Decodable { var id: Int; var title: String; var due: String?; var overdue: Bool }
        struct DTO: Decodable {
            var calendarChanges: [String]?
            var mailProgress: [String]?
            var events: [String]; var dueTasks: [Due]; var openTasks: Int; var heronTasks: Int; var waiting: Int
            var unconfirmed: Int; var newMail: Int; var unread: Int; var paused: Bool
        }
        let d = try decode(DTO.self, data)
        return TodaySummary(events: d.events.enumerated().map { calendarEvent(line: $0.element, index: $0.offset) },
                            dueTasks: d.dueTasks.map { DueTask(id: $0.id, title: $0.title, due: $0.due, overdue: $0.overdue) },
                            openTasks: d.openTasks, heronTasks: d.heronTasks, waiting: d.waiting, unconfirmed: d.unconfirmed,
                            newMail: d.newMail, unread: d.unread, paused: d.paused, calendarChanges: d.calendarChanges ?? [], mailProgress: d.mailProgress ?? [])
    }

    /// The core serves a calendar line as text, `"Title — When: tomorrow 10:00"` (`sources::upcoming`), not as
    /// fields. The title is everything before the last " — "; the rest is shown as served, and becomes a date
    /// only when it is an ISO 8601 time (Google and Microsoft calendars).
    static func calendarEvent(line: String, index: Int) -> CalendarEvent {
        var text = line
        for prefix in ["[Google Calendar] ", "[Microsoft Calendar] "] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        let title: String
        let when: String
        if let range = text.range(of: " — ", options: .backwards) {
            title = String(text[..<range.lowerBound])
            when = String(text[range.upperBound...])
        } else {
            title = text
            when = ""
        }
        return CalendarEvent(id: "event-\(index)", title: title, start: parseISO8601(when), place: nil, whenText: when)
    }

    static func parseISO8601(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: text) ?? fractional.date(from: text)
    }

    public static func inbox(_ data: Data) throws -> [InboxItem] {
        struct DTO: Decodable { var id: Int; var ts: Int; var title: String; var body: String; var read: Bool }
        return try decode([DTO].self, data).map { InboxItem(id: $0.id, timestamp: date($0.ts), title: $0.title, body: $0.body, read: $0.read) }
    }

    public static func suggestions(_ data: Data) throws -> [Suggestion] {
        // A card has no `prompt`: the core keeps its brief and runs it itself on approval.
        struct DTO: Decodable {
            var id: Int; var ts: Int; var title: String; var why: String; var prompt: String?; var status: String
            var `class`: String?
            var evidence: [Evidence]?; var params: Params?; var sessionId: String?
        }
        // The label is only for show: an entry in another shape has none, and never takes the whole list down.
        struct Evidence: Decodable {
            var label: String?
            enum CodingKeys: String, CodingKey { case label }
            init(from decoder: Decoder) throws { label = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .label) }
        }
        struct Params: Decodable { var brief: String? }
        return try decode([DTO].self, data).map {
            Suggestion(id: $0.id, timestamp: date($0.ts), title: $0.title, why: $0.why, prompt: $0.prompt ?? "", status: $0.status, cardClass: $0.`class`,
                       evidence: ($0.evidence ?? []).compactMap(\.label), brief: $0.params?.brief, sessionID: $0.sessionId)
        }
    }

    // MARK: Memory, tasks, schedules, audit

    /// `GET /api/memories/{id}/history`.
    public static func memoryHistory(_ data: Data) throws -> [String] {
        struct DTO: Decodable { var history: [String] }
        return try decode(DTO.self, data).history
    }

    public static func memories(_ data: Data) throws -> [Memory] {
        struct DTO: Decodable { var id: Int; var kind: String; var content: String; var source: String; var confirmed: Bool; var uses: Int; var createdAt: Int; var outside: Bool?; var corrects: String?; var validUntil: Int? }
        return try decode([DTO].self, data).map {
            Memory(id: $0.id, kind: $0.kind, content: $0.content, source: $0.source, confirmed: $0.confirmed, uses: $0.uses, createdAt: date($0.createdAt), outside: $0.outside ?? false, corrects: $0.corrects, validUntil: $0.validUntil.map(date))
        }
    }

    /// The core serves neither progress nor a completion time for tasks, so both stay nil (DESIGN-CHOICES.md).
    public static func runs(_ data: Data) throws -> [RunSummary] {
        struct Change: Decodable { var tool: String; var summary: String }
        struct DTO: Decodable {
            var id: String; var sessionId: String; var title: String; var origin: String; var status: String
            var started: Int; var ended: Int?
            var files: [Change]; var memories: [Change]; var schedules: [Change]; var shell: [Change]
        }
        struct Body: Decodable { var runs: [DTO] }
        let map: (Change) -> RunChange = { RunChange(tool: $0.tool, summary: $0.summary) }
        return try decode(Body.self, data).runs.map {
            RunSummary(id: $0.id, sessionID: $0.sessionId, title: $0.title, origin: $0.origin, status: $0.status,
                       started: date($0.started), ended: $0.ended.map(date),
                       files: $0.files.map(map), memories: $0.memories.map(map), schedules: $0.schedules.map(map), shell: $0.shell.map(map))
        }
    }

    public static func runUndo(_ data: Data) throws -> RunUndoResult {
        struct Conflict: Decodable { var why: String; var confirm: String }
        struct DTO: Decodable { var undone: [String]; var conflict: Conflict? }
        let dto = try decode(DTO.self, data)
        return RunUndoResult(undone: dto.undone, conflict: dto.conflict?.why, confirm: dto.conflict?.confirm)
    }

    /// `GET /api/runs/{id}/diff`.
    public static func runDiff(_ data: Data) throws -> [RunFileDiff] {
        struct File: Decodable { var path: String; var status: String; var lines: [String]; var added: Int; var removed: Int; var truncated: Bool; var note: String? }
        struct Body: Decodable { var files: [File] }
        return try decode(Body.self, data).files.map {
            RunFileDiff(path: $0.path, status: $0.status, lines: $0.lines, added: $0.added, removed: $0.removed, truncated: $0.truncated, note: $0.note)
        }
    }

    static func slackTaskLink(_ data: Data) throws -> URL {
        struct Reply: Decodable { let permalink: String }
        let raw = try decode(Reply.self, data).permalink
        let pattern = #"\Ahttps://[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.slack\.com/archives/([CGD][A-Z0-9]{1,63})/p[0-9]{16}(?:\?thread_ts=[0-9]{10}\.[0-9]{6}&cid=\1)?\z"#
        guard raw.utf8.count <= 512, raw.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: raw) else { throw CoreError.failed("Slack message unavailable.") }
        return url
    }

    public static func tasks(_ data: Data) throws -> [TaskItem] {
        struct DTO: Decodable { var id: Int; var title: String; var notes: String; var status: String; var due: String?; var owner: String; var doneAt: Int?; var slackSource: Bool? }
        return try decode([DTO].self, data).map {
            TaskItem(id: $0.id, title: $0.title, notes: $0.notes, status: $0.status, due: $0.due, owner: $0.owner, progress: nil,
                     completedAt: $0.status == "done" ? $0.doneAt.map(date) : nil, slackSource: $0.slackSource ?? false)
        }
    }

    public static func schedules(_ data: Data) throws -> [ScheduleItem] {
        struct DTO: Decodable {
            var id: Int; var name: String; var cron: String; var prompt: String; var enabled: Bool
            var nextRun: Int?; var lastRun: Int?; var lastResult: String?; var allow: String; var lastTokens: Int; var trigger: String?; var outline: String?
            var page: PageWatchDTO?
            var modelPolicy: JobModelPolicy?
        }
        return try decode([DTO].self, data).map {
            ScheduleItem(id: $0.id, name: $0.name, prompt: $0.prompt, trigger: triggerText(trigger: $0.trigger, cron: $0.cron, nextRun: $0.nextRun),
                         enabled: $0.enabled, nextRun: $0.nextRun.map(date), lastRun: $0.lastRun.map(date), lastResult: $0.lastResult,
                         tokens: $0.lastTokens, heldReason: nil, permissionsNote: permissionsNote(allow: $0.allow), page: $0.page?.watch, hasSteps: $0.outline != nil, modelPolicy: $0.modelPolicy)
        }
    }

    /// `GET /api/schedules/{id}/dry-run`.
    public static func scheduleDryRun(_ data: Data) throws -> ScheduleDryRun {
        struct Check: Decodable { var decision: ScheduleDryRunStep.Decision }
        struct Step: Decodable { var id: String; var depth: Int; var what: String; var input: String?; var check: Check?; var onlyIf: String?; var reached: Bool }
        struct DTO: Decodable { var steps: [Step]; var endsAt: String?; var ends: String?; var wouldAsk: Int; var wouldRefuse: Int; var usesModel: Bool }
        let r = try decode(DTO.self, data)
        let steps = r.steps.enumerated().map { i, s in
            ScheduleDryRunStep(id: i, stepID: s.id, depth: s.depth, what: s.what, input: s.input, decision: s.check?.decision, onlyIf: s.onlyIf, reached: s.reached)
        }
        return ScheduleDryRun(steps: steps, endsAt: r.endsAt, ends: r.ends, wouldAsk: r.wouldAsk, wouldRefuse: r.wouldRefuse, usesModel: r.usesModel)
    }

    /// `GET /api/schedules/{id}/runs`. `finished_at` and `session_id` are null (or missing) for a run still going and for a
    /// transcript that was deleted.
    public static func scheduleRuns(_ data: Data) throws -> [ScheduleRun] {
        struct DTO: Decodable { var source: String; var ts: Int; var finishedAt: Int?; var status: String; var note: String?; var tokens: Int?; var sessionId: String? }
        return try decode([DTO].self, data).map {
            ScheduleRun(source: ScheduleRun.Source(rawValue: $0.source) ?? .job, startedAt: date($0.ts), finishedAt: $0.finishedAt.map(date),
                        status: $0.status, note: $0.note ?? "", tokens: $0.tokens ?? 0, sessionID: filled($0.sessionId))
        }
    }

    /// `describe_trigger` text for `@…` triggers; otherwise the cron expression in words; a one-shot job has neither.
    static func triggerText(trigger: String?, cron: String, nextRun: Int?) -> String {
        if let trigger, !trigger.isEmpty { return trigger }
        if !cron.isEmpty { return CronWords.describe(cron) }
        return nextRun == nil ? "Once" : "Once, at its start time"
    }

    /// What a job may do while nobody watches, from the rules the user granted it (`grants_for` in the core).
    static func permissionsNote(allow: String) -> String {
        let rules = allow.split(whereSeparator: \.isNewline).map(String.init)
        if rules.contains(where: { $0.hasPrefix("shell:") }) { return "May edit files and run commands" }
        if rules.contains(where: { $0.hasPrefix("write_file:") || $0.hasPrefix("edit_file:") }) { return "May edit files" }
        return "May only read and look things up"
    }

    public static func audit(_ data: Data) throws -> AuditLog {
        struct Entry: Decodable {
            var ts: Int; var sessionId: String; var tool: String; var args: String; var decision: String
            var result: String; var provider: String; var cliVersion: String
            /// Absent on a core from before the activity row named its agent. Those rows are Heron's.
            var agentId: String?
            var agentName: String?
            /// Absent on a core from before activity rows carried the outside-content mark. Those read clean.
            var tainted: Bool?
        }
        struct DTO: Decodable { var entries: [Entry]; var intact: Bool }
        let d = try decode(DTO.self, data)
        // The core serves no row id; the entry's position stands in (newest first, as served).
        let entries = d.entries.enumerated().map { n, e in
            AuditEntry(id: n, timestamp: date(e.ts), sessionID: e.sessionId, tool: e.tool, args: e.args, decision: e.decision,
                       result: e.result, provider: e.provider, cliVersion: e.cliVersion,
                       agentID: filled(e.agentId) ?? NamedAgent.defaultID,
                       agentName: filled(e.agentName) ?? "Heron", tainted: e.tainted ?? false)
        }
        return AuditLog(entries: entries, intact: d.intact)
    }

    /// `{"entries":[{"id":…,"ts":…,"host":…,"surface":…,"agent":…,"session_id":…,"bytes":…,"decision":…}]}`, newest first.
    public static func egress(_ data: Data) throws -> [EgressEntry] {
        struct Entry: Decodable {
            var id: Int; var ts: Int; var host: String
            var surface: String?; var agent: String?; var sessionId: String?; var bytes: Int?; var decision: String?
        }
        struct DTO: Decodable { var entries: [Entry] }
        return try decode(DTO.self, data).entries.map { e in
            EgressEntry(id: e.id, timestamp: date(e.ts), host: e.host, surface: e.surface ?? "", agent: e.agent ?? "",
                        sessionID: e.sessionId ?? "", bytes: e.bytes ?? 0, decision: e.decision ?? "allowed")
        }
    }

    public static func agents(_ data: Data) throws -> [NamedAgent] {
        try decode([AgentDTO].self, data).map { try $0.agent() }
    }

    public static func agent(_ data: Data) throws -> NamedAgent {
        try decode(AgentDTO.self, data).agent()
    }

    private struct AgentVoiceDTO: Decodable {
        var engine: String?
        var voiceId: String?
    }

    private struct AgentDTO: Decodable {
        var id: String
        var name: String
        var callNames: [String]?
        var instructions: String?
        var modeCeiling: String
        var voice: AgentVoiceDTO?
        var model: String?
        var account: String?
        var identity: AgentIdentity?
        var senses: SensesDTO?
        var borrowed: Bool?

        struct SensesDTO: Decodable { var see: String; var hear: String }

        func agent() throws -> NamedAgent {
            let voice = AgentVoice(engine: filled(voice?.engine) ?? AgentVoice.kokoro,
                                   voiceID: filled(voice?.voiceId) ?? AgentVoice.defaultVoiceID)
            return NamedAgent(id: id, name: name, callNames: callNames ?? [], instructions: instructions ?? "",
                              modeCeiling: try CoreWire.mode(modeCeiling), voice: voice, model: filled(model), account: filled(account),
                              identity: identity ?? AgentIdentity(),
                              senses: senses.map { AgentSenses(see: Sense(rawValue: $0.see) ?? .maybe, hear: Sense(rawValue: $0.hear) ?? .maybe) }, borrowed: borrowed ?? false)
        }
    }

    private static func filled(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    // MARK: Persona, risk notice

    public static func persona(_ data: Data) throws -> Persona {
        struct DTO: Decodable { var name: String; var text: String; var isDefault: Bool; var max: Int }
        let d = try decode(DTO.self, data)
        return Persona(name: d.name, text: d.text, isDefault: d.isDefault, maxCharacters: d.max)
    }

    public static func riskNotice(_ data: Data) throws -> RiskNotice {
        struct DTO: Decodable { var version: Int; var text: String; var acceptedVersion: Int? }
        let d = try decode(DTO.self, data)
        return RiskNotice(version: d.version, text: d.text, acceptedVersion: d.acceptedVersion)
    }

    // MARK: Providers, grants, settings

    struct ProviderInfo {
        var id: String; var name: String; var auth: String; var login: String
    }

    /// `GET /api/providers` joined with `GET /api/settings`: the first has the installed state and versions, the
    /// second the login command, the auth kind and which provider is in use. `settings` may be nil.
    public static func providers(_ data: Data, settings: Data?) throws -> [ProviderStatus] {
        struct DTO: Decodable {
            var id: String; var displayName: String; var installed: Bool; var version: String?; var supported: String?
            var inRange: Bool?; var loggedIn: Bool?; var experimental: Bool; var versionAccepted: Bool
            var install: InstallDTO?
        }
        struct InstallDTO: Decodable { var kind: String; var command: String?; var url: String?; var scripts: Bool? }
        struct Info: Decodable { var id: String; var auth: String; var login: String }
        struct Settings: Decodable { var provider: String; var providers: [Info] }
        let rows = try decode([DTO].self, data)
        let s = try settings.map { try decode(Settings.self, $0) }
        return rows.map { r in
            let info = s?.providers.first { $0.id == r.id }
            // A CLI whose login can't be checked (`logged_in` null) is treated as signed in: the core reports the
            // sign-in problem itself when a run starts. `in_range` null means no tested range, so not in range.
            return ProviderStatus(id: r.id, displayName: r.displayName, installed: r.installed, version: r.version,
                                  testedRange: r.supported.flatMap(testedRange), inRange: r.inRange ?? false, loggedIn: r.loggedIn ?? true,
                                  experimental: r.experimental, versionAccepted: r.versionAccepted, loginCommand: info?.login ?? "",
                                  authKind: info?.auth ?? "", isActive: s?.provider == r.id, install: installOffer(r.install.map { ($0.kind, $0.command, $0.url, $0.scripts) }))
        }
    }

    /// The core's `install` object. A page must be an https URL: anything else is not offered.
    static func installOffer(_ raw: (kind: String, command: String?, url: String?, scripts: Bool?)?) -> InstallOffer {
        guard let raw else { return .none }
        switch raw.kind {
        case "npm", "brew":
            guard let command = raw.command, !command.isEmpty else { return .none }
            return .command(command, viaHomebrew: raw.kind == "brew", runsInstallScripts: raw.scripts ?? false)
        case "page":
            guard let text = raw.url, let url = URL(string: text), url.scheme == "https" else { return .none }
            return .page(url)
        default:
            return .none
        }
    }

    public static func installStatus(_ data: Data) throws -> InstallJobStatus {
        struct DTO: Decodable {
            var lines: [String]; var next: Int; var dropped: Bool; var done: Bool
            var exitCode: Int?; var error: String?; var installed: Bool?
        }
        let r = try decode(DTO.self, data)
        return InstallJobStatus(lines: r.lines, next: r.next, dropped: r.dropped, done: r.done, exitCode: r.exitCode, error: r.error, installed: r.installed)
    }

    /// ">=2.0.0 <3.0.0" → "2.0.0 to below 3.0.0".
    static func testedRange(_ supported: String) -> String? {
        let parts = supported.split(separator: " ")
        guard parts.count == 2, parts[0].hasPrefix(">="), parts[1].hasPrefix("<") else { return supported.isEmpty ? nil : supported }
        return "\(parts[0].dropFirst(2)) to below \(parts[1].dropFirst())"
    }

    public static func grants(_ data: Data) throws -> [Grant] {
        struct DTO: Decodable { var kind: String; var rule: String; var text: String?; var given: String?; var lastUsed: String? }
        return try decode([DTO].self, data).map {
            Grant(rule: $0.rule, kind: $0.kind, text: $0.text ?? "", given: $0.given.flatMap(parseISO8601), lastUsed: $0.lastUsed.flatMap(parseISO8601))
        }
    }

    /// `GET /api/browser/waiting`: `{"owner", "waiting": {session_id, reason, site, since} | null}`.
    public static func browserWaiting(_ data: Data) throws -> BrowserWaiting? {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "browser waiting needs a JSON object"))
        }
        return browserWaiting(object: o["waiting"] as? [String: Any])
    }

    /// One `waiting` object. An unknown reason is shown as a sign-in, so a newer core's reason still gets a card.
    static func browserWaiting(object o: [String: Any]?) -> BrowserWaiting? {
        guard let o, let session = o["session_id"] as? String else { return nil }
        let reason = (o["reason"] as? String).flatMap(BrowserWaitReason.init(rawValue:)) ?? .signIn
        return BrowserWaiting(sessionID: session, reason: reason, site: o["site"] as? String ?? "", since: o["since"] as? Int ?? 0)
    }

    /// `GET /api/logins` and the answers to adding or removing one: `{"logins": [{id, label, site: {origin}, vault: {kind, ...}}]}`.
    /// An entry whose vault kind this app doesn't know is left out rather than shown wrongly.
    public static func savedLogins(_ data: Data) throws -> [SavedLogin] {
        struct Site: Decodable { var origin: String }
        struct Vault: Decodable { var kind: String; var service: String?; var account: String?; var item: String?; var vault: String? }
        struct Entry: Decodable { var id: String; var label: String; var site: Site; var vault: Vault }
        struct DTO: Decodable { var logins: [Entry] }
        return try decode(DTO.self, data).logins.compactMap { e in
            let vault: SavedLoginVault
            switch e.vault.kind {
            case "keychain":
                guard let service = e.vault.service else { return nil }
                vault = .keychain(service: service, account: e.vault.account)
            case "1password":
                guard let item = e.vault.item else { return nil }
                vault = .onePassword(item: item, vault: e.vault.vault)
            default:
                return nil
            }
            return SavedLogin(id: e.id, label: e.label, site: e.site.origin, vault: vault)
        }
    }

    /// The body `POST /api/logins` takes for `login`.
    public static func savedLoginBody(_ login: SavedLogin) -> [String: Any] {
        var vault: [String: Any]
        switch login.vault {
        case .keychain(let service, let account):
            vault = ["kind": "keychain", "service": service]
            if let account, !account.isEmpty { vault["account"] = account }
        case .onePassword(let item, let name):
            vault = ["kind": "1password", "item": item]
            if let name, !name.isEmpty { vault["vault"] = name }
        }
        return ["id": login.id, "label": login.label, "site": ["origin": login.site], "vault": vault]
    }

    /// `GET /api/nevers`: `[{"rule", "tool", "in_file"}]`.
    public static func nevers(_ data: Data) throws -> [NeverRule] {
        struct DTO: Decodable { var rule: String; var tool: String; var inFile: Bool }
        return try decode([DTO].self, data).map { NeverRule(rule: $0.rule, tool: $0.tool, inFile: $0.inFile) }
    }

    /// `GET /api/ask-rules`, and the list `POST`/`DELETE /api/ask-rules` answer with.
    public static func askRules(_ data: Data) throws -> [AskRule] {
        struct DTO: Decodable { var rule: String; var tool: String; var inFile: Bool }
        return try decode([DTO].self, data).map { AskRule(rule: $0.rule, tool: $0.tool, inFile: $0.inFile) }
    }

    /// `GET /api/settings`, plus the three routes the Connections tab needs (`/api/sources`, `/api/awareness`,
    /// `/api/telegram`). Those are optional: when one is unavailable its part stays at the empty default.
    public static func settings(_ data: Data, sources: Data? = nil, awareness: Data? = nil, telegram: Data? = nil) throws -> CoreSettings {
        struct Notice: Decodable { var rule: String; var notice: String }
        struct DTO: Decodable {
            var workspace: String; var mode: String; var ruleNotices: [Notice]; var allowUnattendedSubscription: Bool
            var cliModel: String?
            var egress: String?; var egressAllow: [String]?; var denyLocalPorts: [Int]?; var maxRepeats: Int?
            var voiceEngine: String?; var voiceId: String?; var espeakPath: String?; var readRepliesAloud: Bool?
            var agentLink: Bool?; var urgentSenders: [String]?
            var provider: String?; var baseUrl: String?; var model: String?; var keySource: String?
            var conversationsExpireAfterDays: Int?
            var autoMemory: Bool?
            var keepWorking: Bool?
            var modelContextLimit: Int?
            var handoffThreshold: Double?
            var organismMaxIterations: Int?
            var modelTrouble: String?; var switchAccounts: Bool?
            var workFolders: [String]?; var askOutsideSandbox: Bool?; var unrestricted: Bool?
            var unrestrictedMode: UnrestrictedMode?; var unrestrictedUntil: Double?
        }
        let d = try decode(DTO.self, data)
        struct Awareness: Decodable { var enabled: Bool }
        struct Telegram: Decodable { var paired: Bool }
        let awarenessEnabled = awareness.flatMap { try? decode(Awareness.self, $0).enabled }
        var settings = CoreSettings(workspace: d.workspace, mode: try mode(d.mode), ruleNotices: d.ruleNotices.map { RuleNotice(rule: $0.rule, notice: $0.notice) },
                            allowSubscriptionUnattended: d.allowUnattendedSubscription,
                            connections: sources.map(connections) ?? [],
                            awareness: awarenessEnabled ?? false,
                            phoneConnected: (try? telegram.map { try decode(Telegram.self, $0).paired }) ?? false,
                            cliModel: d.cliModel ?? "",
                            egress: d.egress ?? "allowlist", egressAllow: d.egressAllow ?? [], denyLocalPorts: d.denyLocalPorts ?? [],
                            maxRepeats: d.maxRepeats ?? 4,
                            voiceEngine: filled(d.voiceEngine) ?? AgentVoice.kokoro, voiceID: filled(d.voiceId) ?? AgentVoice.defaultVoiceID,
                            espeakPath: d.espeakPath ?? "", readRepliesAloud: d.readRepliesAloud ?? false,
                            agentLink: d.agentLink ?? false, urgentSenders: d.urgentSenders ?? [],
                            provider: d.provider ?? "", baseURL: d.baseUrl ?? "", model: d.model ?? "", keySource: filled(d.keySource) ?? "none",
                            conversationsExpireAfterDays: d.conversationsExpireAfterDays ?? 0, keepWorking: d.keepWorking ?? false,
                            modelContextLimit: d.modelContextLimit ?? 0, handoffThreshold: d.handoffThreshold ?? 0.82,
                            organismMaxIterations: d.organismMaxIterations ?? 8)
        settings.modelTrouble = d.modelTrouble
        settings.autoMemory = d.autoMemory
        settings.switchAccounts = d.switchAccounts
        settings.workFolders = d.workFolders ?? []
        settings.askOutsideSandbox = d.askOutsideSandbox ?? false
        settings.unrestrictedMode = status(d.unrestrictedMode, legacy: d.unrestricted, until: d.unrestrictedUntil)
        settings.unrestricted = settings.unrestrictedMode?.active ?? d.unrestricted ?? false
        if awarenessEnabled == nil { settings.unreported.insert(.awareness) }
        if d.keepWorking == nil { settings.unreported.insert(.keepWorking) }
        if d.readRepliesAloud == nil { settings.unreported.insert(.readRepliesAloud) }
        if d.agentLink == nil { settings.unreported.insert(.agentLink) }
        if d.unrestricted == nil && d.unrestrictedMode == nil { settings.unreported.insert(.unrestricted) }
        return settings
    }

    // MARK: Agent Link

    /// The body of `POST /api/presence`: how many faces the camera saw, and nothing else. The score and the enrollment
    /// version are null until the Mac can tell whose face it is, and the core decides who is present from them.
    public static func presenceBody(faces: Int, faceScore: Double?, enrollmentVersion: String?) -> [String: Any] {
        [
            "faces": max(0, min(faces, 255)),
            "face_score": faceScore.map { $0 as Any } ?? NSNull(),
            "enrollment_version": enrollmentVersion.map { $0 as Any } ?? NSNull(),
        ]
    }

    /// The answer of `POST /api/link/mute`: `{"muted_until_ms"}` on the wall clock, null once the mute is cleared.
    public static func muteAnswer(_ data: Data) throws -> Int64? {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "expected a JSON object"))
        }
        return (o["muted_until_ms"] as? NSNumber)?.int64Value
    }

    /// `GET /api/voices`: `{"engines":[{"id","available","reason"}],"voices":[{"engine","id","name"}]}`.
    public static func voices(_ data: Data) throws -> VoiceListing {
        struct Engine: Decodable { var id: String; var available: Bool; var reason: String? }
        struct Voice: Decodable { var engine: String; var id: String; var name: String; var installed: Bool? }
        struct DTO: Decodable { var engines: [Engine]; var voices: [Voice] }
        let d = try decode(DTO.self, data)
        return VoiceListing(engines: d.engines.map { VoiceEngineStatus(id: $0.id, available: $0.available, reason: filled($0.reason)) },
                            voices: d.voices.map { VoiceChoice(engine: $0.engine, id: $0.id, name: $0.name, installed: $0.installed ?? true) })
    }

    /// The `503 {"reason"}` of `GET /api/voice/speak`: why the agent's engine can't speak.
    public static func speechReason(_ data: Data) -> String? {
        struct DTO: Decodable { var reason: String? }
        return filled((try? decode(DTO.self, data))?.reason)
    }

    /// `GET /api/toolchain`: `{"state"}`, plus `toolchains`, `files`, `since` and `during` when it changed.
    public static func toolchain(_ data: Data) throws -> ToolchainStatus {
        struct DTO: Decodable {
            var state: String; var toolchains: [String]?; var files: [String]?; var since: Int?; var during: String?
        }
        let d = try decode(DTO.self, data)
        guard let state = ToolchainStatus.State(rawValue: d.state) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown toolchain state \(d.state)"))
        }
        return ToolchainStatus(state: state, toolchains: d.toolchains ?? [], files: d.files ?? [], since: d.since, during: d.during)
    }

    /// `GET /api/sources` as rows: one per place Heron can learn from.
    static func connections(_ data: Data) -> [ConnectionInfo] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        /// `own` names the keys of the source's own state. The core's `connected` and `indexed` for Email and Calendar also
        /// count signed-in Google and Microsoft accounts, which are rows of their own, so these rows read the independent
        /// keys when the core serves them (an older core doesn't, and its combined values are used).
        func row(_ key: String, _ name: String, own: (connected: String, indexed: String)? = nil,
                 detail: (([String: Any]) -> String)? = nil) -> ConnectionInfo? {
            guard let entry = object[key] as? [String: Any] else { return nil }
            let reported = own.flatMap { entry[$0.connected] as? Bool } ?? entry["connected"] as? Bool
            let connected = reported ?? false
            let indexed = own.flatMap { entry[$0.indexed] as? Int } ?? entry["indexed"] as? Int ?? 0
            let text = connected ? (detail?(entry) ?? "\(countPhrase(indexed, "item")) indexed") : "Not connected"
            var row = ConnectionInfo(id: key, name: name, connected: connected, detail: text)
            row.connectionReported = own.map { entry[$0.connected] is Bool } ?? (reported != nil)
            if connected && (key == "calendar_local" || key == "mail_local") {
                if let raw = entry["refresh_revision"] {
                    guard let revision = raw as? String, !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        row.connectionReported = false
                        return row
                    }
                    row.localRefreshRevision = revision
                } else {
                    row.localRefreshRevision = ""
                }
            }
            if own != nil, let listed = object["oauth_accounts_listed"] as? NSNumber,
               CFGetTypeID(listed) == CFBooleanGetTypeID() {
                row.oauthAccountsListed = listed.boolValue
            }
            return row
        }
        return [
            row("calendar", "Calendar link", own: ("ics_connected", "ics_indexed")),
            row("email", "iCloud Mail", own: ("imap_connected", "imap_indexed")) { entry in
                (entry["address"] as? String) ?? "\(countPhrase(entry["imap_indexed"] as? Int ?? entry["indexed"] as? Int ?? 0, "message")) indexed"
            }.map { mail in
                // The name follows the server: iCloud's, or whatever IMAP server the user set up under "Other ways to connect".
                guard let host = (object["email"] as? [String: Any])?["imap_host"] as? String, mail.connected,
                      host != SourceConnection.iCloudMailHost else { return mail }
                var other = mail
                other.name = "Mailbox (\(host))"
                return other
            },
            row("documents", "Your files") { entry in
                let folders = countPhrase((entry["folders"] as? [String])?.count ?? 0, "folder")
                guard let files = entry["indexed"] as? Int else {
                    return "\(folders). File count unavailable. Check Folders and files."
                }
                let left = entry["left_out"] as? Int ?? 0
                let counts = "\(folders), \(countPhrase(files, "file")) indexed" + (left > 0 ? ", \(left) left out" : "")
                switch entry["scan"] as? String {
                case "reading": return "\(counts). Scan in progress at last check. Open Folders and files for live progress."
                case "incomplete": return "\(counts). Incomplete scan. Open Folders and files to retry."
                default: return counts
                }
            },
            row("computer", "This Mac") { entry in
                guard let count = entry["indexed"] as? Int, count > 0 else { return "Profile count unavailable" }
                return "\(countPhrase(count, "system profile")) saved"
            },
            row("calendar_local", "Mac Calendar") { "\(countPhrase($0["indexed"] as? Int ?? 0, "event")) indexed" },
            row("mail_local", "Mac Mail") { "\(countPhrase($0["indexed"] as? Int ?? 0, "message")) indexed" },
        ].compactMap { $0 }
    }

    /// `GET /api/oauth`: `{"providers": [one entry per provider]}`. An unknown provider is skipped.
    /// Every key of an entry is present (an empty optional is `null`); a missing one fails loudly.
    public static func oauthProviders(_ data: Data) throws -> [OAuthProviderStatus] {
        struct Account: Decodable { var id: String; var label: String?; var connected: Bool; var needsSignIn: Bool; var signInReason: String?; var mailProgress: String? }
        struct Entry: Decodable {
            var provider: String; var clientConfigured: Bool; var readOnly: Bool; var connected: Bool
            var maxAccounts: Int; var upgradePending: Bool; var accounts: [Account]
            // Absent from a core older than these fields.
            var clientReady: Bool?; var ownClientId: String?
        }
        struct DTO: Decodable { var providers: [Entry] }
        return try decode(DTO.self, data).providers.compactMap { e in
            guard let provider = OAuthProviderID(rawValue: e.provider) else { return nil }
            return OAuthProviderStatus(provider: provider, clientConfigured: e.clientReady ?? e.clientConfigured, readOnly: e.readOnly, connected: e.connected,
                                       maxAccounts: e.maxAccounts, upgradePending: e.upgradePending,
                                       accounts: e.accounts.map { OAuthAccount(id: $0.id, label: $0.label, connected: $0.connected, needsSignIn: $0.needsSignIn, signInReason: $0.signInReason, mailProgress: $0.mailProgress) },
                                       ownClientID: e.ownClientId)
        }
    }

    /// `POST /api/oauth/{provider}/start`: the consent page to open in the system browser, and the `attempt` handle to poll.
    /// Only https is accepted.
    public static func oauthStart(_ data: Data) throws -> SignInStart {
        struct DTO: Decodable { var authorizationUrl: String; var attempt: String }
        let d = try decode(DTO.self, data)
        guard let url = URL(string: d.authorizationUrl), url.scheme == "https", url.host != nil else {
            throw CoreError.failed("The core sent a sign-in address Heron won't open.")
        }
        return SignInStart(url: url, attempt: d.attempt)
    }

    /// `GET /api/oauth/sign-ins/{attempt}`. An unknown or expired handle is `{"status": "expired"}` alone, so only
    /// `status` is required. The core's `account_id` is mapped by hand: `convertFromSnakeCase` calls it `accountId`.
    public static func signInStatus(_ data: Data) throws -> SignInStatus {
        struct DTO: Decodable {
            var status: String; var provider: String?; var accountId: String?; var label: String?; var message: String?
            var firstSync: String?; var firstSyncMessage: String?
        }
        let d = try decode(DTO.self, data)
        guard let state = SignInStatus.State(rawValue: d.status) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown sign-in status \(d.status)"))
        }
        var firstSync: SignInStatus.FirstSync?
        if let raw = d.firstSync {
            guard let parsed = SignInStatus.FirstSync(rawValue: raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown first sync state \(raw)"))
            }
            firstSync = parsed
        }
        return SignInStatus(status: state, provider: d.provider.flatMap { OAuthProviderID(rawValue: $0) }, accountID: d.accountId, label: d.label,
                            message: d.message, firstSync: firstSync, firstSyncMessage: d.firstSyncMessage)
    }

    /// `DELETE /api/oauth/{provider}/accounts/{id}`: `{provider, account_id, removed_items, removed_memories}`.
    public static func disconnectResult(_ data: Data) throws -> DisconnectResult {
        struct DTO: Decodable { var removedItems: Int; var removedMemories: Int }
        let d = try decode(DTO.self, data)
        return DisconnectResult(removedItems: d.removedItems, removedMemories: d.removedMemories)
    }


    // MARK: Usage

    /// `GET /api/usage`. The report serves per-day totals and per-model month totals, but the Usage tab shows
    /// one row per (day, model) with tokens in and out; the model rows carry both, so they become the rows.
    public static func usage(_ data: Data) throws -> UsageReport {
        struct Window: Decodable { var used: Int }
        struct Budget: Decodable { var month: Window }
        struct DTO: Decodable { var budget: Budget; var models: [[JSONScalar]]; var axiom: TokenSaver?; var spending: Spending? }
        let d = try decode(DTO.self, data)
        let rows = d.models.compactMap { m -> UsageDay? in
            guard m.count >= 3, case .string(let name) = m[0], case .int(let input) = m[1], case .int(let output) = m[2] else { return nil }
            return UsageDay(day: "This month", model: name, promptTokens: input, completionTokens: output)
        }
        return UsageReport(days: rows, monthTokens: d.budget.month.used, axiom: d.axiom, spending: d.spending)
    }

    /// A JSON string or integer, for the core's tuples (`["model", 10, 20, 3]`).
    enum JSONScalar: Decodable {
        case string(String), int(Int), other
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let i = try? c.decode(Int.self) { self = .int(i) } else if let s = try? c.decode(String.self) { self = .string(s) } else { self = .other }
        }
    }

    // MARK: Events

    /// One decoded SSE payload. `event` is nil for a type this client doesn't know: it still advances `seq`,
    /// so a newer core's extra event types never stall a resume.
    public struct Envelope: Sendable, Equatable {
        public var seq: Int?
        public var event: CoreEvent?
        public var isResync: Bool { if case .resync = event?.kind { return true } else { return false } }
    }

    /// Decodes one event envelope: `{seq, session_id, run_id, type, ...}` (or `{type: "resync", oldest}`).
    public static func envelope(_ data: Data) throws -> Envelope {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let type = o["type"] as? String else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "an event needs a JSON object with a type"))
        }
        func str(_ k: String) throws -> String {
            guard let v = o[k] as? String else { throw DecodingError.keyNotFound(AnyKey(k), .init(codingPath: [], debugDescription: "\(type) event has no \(k)")) }
            return v
        }
        func int(_ k: String) throws -> Int {
            guard let v = o[k] as? Int else { throw DecodingError.keyNotFound(AnyKey(k), .init(codingPath: [], debugDescription: "\(type) event has no \(k)")) }
            return v
        }
        func optionalInt(_ k: String) -> Int? { o[k] as? Int ?? (o[k] as? NSNumber)?.intValue }
        func number(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? (o[k] as? Double) ?? Double(o[k] as? Int ?? 0) }
        let seq = o["seq"] as? Int
        let sessionID = o["session_id"] as? String
        let runID = o["run_id"] as? String
        func make(_ kind: CoreEvent.Kind) -> Envelope {
            Envelope(seq: seq, event: CoreEvent(seq: seq ?? 0, sessionID: sessionID, runID: runID, kind: kind))
        }
        switch type {
        case "session": return make(.session(id: try str("id"), runID: try str("run_id")))
        case "text": return make(.text(try str("text")))
        case "tool_start": return make(.toolStart(id: try str("id"), name: try str("name"), summary: try str("summary"), risk: try str("risk")))
        case "tool_end": return make(.toolEnd(id: try str("id"), name: try str("name"), ok: o["ok"] as? Bool ?? false, preview: o["preview"] as? String ?? ""))
        case "approval":
            let request = ApprovalRequest(id: try str("id"), tool: try str("tool"), summary: try str("summary"), risk: try str("risk"),
                                          detail: o["detail"] as? String ?? "", alwaysRule: o["always_rule"] as? String,
                                          canAlways: o["can_always"] as? Bool ?? false, canSession: o["can_session"] as? Bool ?? false,
                                          tainted: o["tainted"] as? Bool ?? false, outsideSource: o["outside_source"] as? String,
                                          reason: o["reason"] as? String ?? (o["bot"] as? String).map { "\($0) is asking." }, sessionID: sessionID,
                                          alwaysText: o["always_text"] as? String, alwaysSerious: o["always_serious"] as? Bool ?? false,
                                          alwaysSite: o["always_site"] as? String, alwaysSiteText: o["always_site_text"] as? String,
                                          asker: filled(o["asker"] as? String), quiet: o["quiet"] as? Bool ?? false)
            return make(.approval(request))
        case "approval_resolved": return make(.approvalResolved(id: try str("id"), decision: try str("decision")))
        case "approval_parked": return make(.approvalParked(id: try str("id"), parkedID: try int("parked_id")))
        case "usage": return make(.usage(prompt: o["prompt"] as? Int ?? 0, completion: o["completion"] as? Int ?? 0))
        case "model": return make(.model(name: try str("name"), why: o["why"] as? String ?? ""))
        case "notice":
            switch o["about"] as? String {
            case "allowed": return make(.allowed(text: try str("text"), kept: true))
            case "not_kept": return make(.allowed(text: try str("text"), kept: false))
            default: return make(.notice(try str("text")))
            }
        case "notification":
            return make(.notification(title: try str("title"), body: o["body"] as? String ?? "",
                                      kind: o["kind"] as? String ?? "other", priority: o["priority"] as? String ?? "normal", suggestion: o["suggestion_id"] as? Int,
                                      quiet: o["quiet"] as? Bool ?? false, parked: o["parked_id"] as? Int))
        case "presence": return make(.presence(faces: try int("faces"), owner: o["owner"] as? Bool ?? false))
        case "look_request": return make(.lookRequest(id: try str("id")))
        case "speak": return make(.speak(kind: o["kind"] as? String ?? "other", key: o["key"] as? String ?? "", text: try str("text"), line: filled(o["line"] as? String)))
        case "ring_ask": return make(.ringAsk(id: try str("id")))
        case "ring":
            return make(.ring(IncomingCall(id: try str("id"), kind: o["kind"] as? String ?? "", agentID: filled(o["agent_id"] as? String) ?? NamedAgent.defaultID,
                                           name: try str("name"), why: o["why"] as? String ?? "", secs: optionalInt("secs") ?? IncomingCall.usualSecs)))
        case "ring_end":
            guard let how = IncomingCall.End(rawValue: try str("how")) else { return Envelope(seq: seq, event: nil) }
            return make(.ringEnd(id: try str("id"), how: how))
        case "learned": return make(.learned(o["items"] as? [String] ?? []))
        case "verdict": return make(.verdict(isOwner: try str("verdict") == "owner", reason: o["reason"] as? String ?? "", agentID: o["agent_id"] as? String))
        case "agent_voice":
            guard let state = AgentVoiceState(rawValue: try str("state")) else { return Envelope(seq: seq, event: nil) }
            return make(.agentVoice(agentID: try str("agent_id"), state: state))
        case "done": return make(.done(text: o["text"] as? String ?? "", title: o["title"] as? String, sources: FileSource.list(o["sources"])))
        case "cancelled": return make(.cancelled)
        case "error":
            return make(.error(message: o["message"] as? String ?? "", code: o["code"] as? String, provider: o["provider"] as? String, version: o["version"] as? String, login: o["login"] as? String, hint: o["hint"] as? String))
        case "run_end": return make(.runEnd)
        case "waiting": return make(.waiting(try decode([WaitingMessage].self, try JSONSerialization.data(withJSONObject: o["waiting"] as? [Any] ?? []))))
        case "message_taken": return make(.messageTaken(id: try str("id"), text: try str("text")))
        case "team_turn": return make(.teamTurn(bot: try str("bot")))
        case "team_message": return make(.teamMessage(try str("text")))
        case "team_said": return make(.teamSaid(bot: try str("bot"), speaker: try str("speaker"), text: try str("text")))
        case "team_tasks": return make(.teamTasks)
        case "artifact_changed": return make(.artifactChanged)
        case "office_changed": return make(.officeChanged)
        case "focus_changed": return make(.focusChanged)
        case "memory_changed": return make(.memoryChanged)
        case "unrestricted_changed": return make(.unrestrictedChanged)
        case "visit_changed": return make(.visitChanged)
        case "feedback_tick":
            return make(.feedbackTick(iteration: optionalInt("iteration") ?? 0, verdict: o["verdict"] as? String ?? "", status: o["status"] as? String ?? ""))
        case "context_pressure":
            return make(.contextPressure(utilization: number("utilization"), threshold: number("threshold"),
                                         estimatedTokens: optionalInt("estimated_tokens") ?? 0, contextLimit: optionalInt("context_limit") ?? 0))
        case "session_handoff":
            return make(.sessionHandoff(fromSession: o["from_session_id"] as? String ?? "", toSession: o["to_session_id"] as? String ?? "",
                                        generation: optionalInt("generation") ?? 0, reason: o["reason"] as? String ?? "", tainted: o["tainted"] as? Bool ?? false))
        case "browser_waiting":
            return make(.browserWaiting(browserWaiting(object: o["waiting"] as? [String: Any])))
        case "resync": return Envelope(seq: nil, event: CoreEvent(seq: 0, kind: .resync(oldest: try int("oldest"))))
        default: return Envelope(seq: seq, event: nil)
        }
    }

    /// Decodes a recording in the `events-*.jsonl` format: one envelope per line. Unknown types are skipped.
    public static func events(jsonLines text: String) throws -> [CoreEvent] {
        try text.split(whereSeparator: \.isNewline).compactMap { line in
            try envelope(Data(line.utf8)).event
        }
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}
