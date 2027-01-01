import Foundation

public enum ModelTrialRequest: Equatable, Sendable {
    case options
    case revoke
    case estimate(candidate: String)
    case confirm(quote: String, shareResults: Bool)

    var wire: (method: String, path: String, body: [String: Any]?) {
        switch self {
        case .revoke: ("POST", "/evals/model-trial/revoke", [:])
        case .options: ("GET", "/evals/model-trial/options", nil)
        case .estimate(let id): ("POST", "/evals/model-trial/quote", ["candidate": id])
        case .confirm(let quote, let share):
            ("POST", "/evals/model-trial/run", ["quote": quote, "consent": true, "share_results": share])
        }
    }
}
