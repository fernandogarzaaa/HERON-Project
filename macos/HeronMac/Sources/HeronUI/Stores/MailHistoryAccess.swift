import AppKit
import Foundation

extension SystemMailAccess: MailHistoryReading {
    func searchHistory(_ query: MailHistoryQuery) async throws -> MailHistoryResults {
        guard runner == nil, NSClassFromString("XCTestCase") == nil,
              ProcessInfo.processInfo.environment["HERON_TEST_ISOLATION"] != "1" else {
            throw MailHistoryIssue.unreadable
        }
        guard let mail = NSRunningApplication.runningApplications(withBundleIdentifier: Self.mailBundleID)
            .first(where: { !$0.isTerminated && $0.processIdentifier > 0 }) else { throw MailHistoryIssue.notRunning }
        return try await MailHistoryBridge.search(query, pid: mail.processIdentifier)
    }
}

enum MailHistoryBridge {
    private struct Request: Encodable {
        let pid: pid_t
        let query: String
        let limit = MailHistoryQuery.maxMatches
        let seconds = MailHistoryQuery.seconds
    }

    static func input(_ query: MailHistoryQuery, pid: pid_t) throws -> Data {
        try JSONEncoder().encode(Request(pid: pid, query: query.text))
    }

    fileprivate static func search(_ query: MailHistoryQuery, pid: pid_t) async throws -> MailHistoryResults {
        let data = try input(query, pid: pid)
        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: SystemMailAccess.osascriptPath)
        process.arguments = ["-l", "JavaScript", "-e", script]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        let output: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Data, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(MailHistoryQuery.seconds + 15), execute: deadline)
                    defer { deadline.cancel() }
                    try? stdin.fileHandleForWriting.write(contentsOf: data)
                    try? stdin.fileHandleForWriting.close()
                    let bytes = try? stdout.fileHandleForReading.readToEnd()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0, let bytes else {
                        let issue: MailHistoryIssue = process.terminationReason == .uncaughtSignal ? .timeout : .unreadable
                        reply.resume(throwing: issue)
                        return
                    }
                    reply.resume(returning: bytes)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        return try parse(output)
    }

    static func parse(_ data: Data) throws -> MailHistoryResults {
        let decoder = JSONDecoder()
        if let code = try? decoder.decode(String.self, from: data), let issue = MailHistoryIssue(rawValue: code) {
            throw issue
        }
        guard let page = try? decoder.decode(MailHistoryResults.self, from: data),
              page.mailboxes > 0, page.skipped >= 0,
              page.matches.count <= MailHistoryQuery.maxMatches,
              page.matches.allSatisfy({ !$0.account.isEmpty && !$0.mailbox.isEmpty }) else {
            throw MailHistoryIssue.unreadable
        }
        return page
    }

    static let script = #"""
    function problem(error) {
        switch (error.errorNumber || error.number) {
            case -1743: case -1744: case -10004: return "denied"
            case -600: case -609: return "notRunning"
            case -1712: return "timeout"
            default: return "unreadable"
        }
    }

    function searchMail(accounts, request) {
        const deadline = Date.now() + request.seconds * 1000
        const result = {matches: [], mailboxes: 0, skipped: 0, stop: "finished"}
        const boxes = []
        const searched = new Set()
        let enabled = 0

        function stopped() {
            if (result.matches.length >= request.limit) result.stop = "limit"
            else if (Date.now() >= deadline) result.stop = "timeout"
            return result.stop !== "finished"
        }

        function read(action) {
            try { return action() }
            catch (error) {
                const code = problem(error)
                if (code === "denied" || code === "notRunning") throw error
                if (code === "timeout") result.stop = "timeout"
                result.skipped++
                return null
            }
        }

        function enqueue(account, parent, path) {
            for (const box of parent.mailboxes()) {
                boxes.push({account, box, path})
            }
        }

        for (const account of accounts) {
            if (stopped()) break
            read(() => {
                if (account.enabled() !== true) return
                enabled++
                enqueue(account, account, "")
            })
        }

        for (let i = 0; i < boxes.length && !stopped(); i++) {
            const {account, box, path} = boxes[i]
            if (account.enabled() !== true) return "disconnected"
            const name = read(() => account.name())
            const label = read(() => box.name())
            if (!name || !label) {
                result.skipped++
                continue
            }
            const mailbox = path + label
            read(() => enqueue(account, box, mailbox + " / "))
            if (stopped()) break
            const messages = read(() => box.messages.whose({
                _or: [{subject: {_contains: request.query}}, {sender: {_contains: request.query}}]
            }, {ignoring: "case", timeout: 10})())
            if (!messages) continue
            searched.add(account)
            result.mailboxes++
            for (const message of messages) {
                if (stopped()) break
                read(() => {
                    const subject = message.subject() || ""
                    const sender = message.sender() || ""
                    const date = message.dateReceived()
                    result.matches.push({
                        account: name, mailbox, sender, subject,
                        received: date instanceof Date ? Math.floor(date.getTime() / 1000) : null
                    })
                })
            }
        }
        for (const account of searched) {
            if (account.enabled() !== true) return "disconnected"
        }
        if (result.mailboxes > 0) return result
        if (result.stop === "timeout") return "timeout"
        return enabled === 0 && result.skipped === 0 ? "noAccounts" : "unreadable"
    }

    function run() {
        ObjC.import("Foundation")
        const bytes = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile
        const request = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(bytes, $.NSUTF8StringEncoding)))
        try {
            const mail = Application(request.pid)
            return JSON.stringify(searchMail(mail.accounts(), request))
        } catch (error) {
            return JSON.stringify(problem(error))
        }
    }
    """#
}
