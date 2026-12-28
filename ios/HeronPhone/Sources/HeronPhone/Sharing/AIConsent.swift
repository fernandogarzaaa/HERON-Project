import Foundation

@MainActor
enum AIConsent {
    nonisolated static func aiKey(_ computer: String) -> String { "ai-allowed-\(computer)" }
    nonisolated static let unnamedAI = "the AI your computer uses"
    static func readers(_ hello: Hello) -> [String] { hello.ai ?? [unnamedAI] }
    static func allowed(_ computer: String, _ settings: UserDefaults) -> Set<String> { Set(settings.stringArray(forKey: aiKey(computer)) ?? []) }

    static func newAI(_ hello: Hello, computer: String, _ settings: UserDefaults) -> [String] { readers(hello).filter { !allowed(computer, settings).contains($0) } }
    static func allowAI(_ names: [String], computer: String, _ settings: UserDefaults) {
        settings.set(allowed(computer, settings).union(names).sorted(), forKey: aiKey(computer))
    }
}
