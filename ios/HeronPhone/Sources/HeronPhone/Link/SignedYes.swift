import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The public half of the key this phone signs a yes with, and the proof that it holds the other half.
public struct SigningKey: Equatable, Sendable {
    /// x9.63, 65 bytes.
    public var publicKey: Data
    /// DER signature over `message`.
    public var proof: Data

    public init(publicKey: Data, proof: Data) { (self.publicKey, self.proof) = (publicKey, proof) }

    static func message(publicKey: Data, computer: Computer) -> Data {
        Data("heron-enrol-v1\0".utf8) + Data(computer.fingerprint.utf8) + Data(computer.id.utf8) + publicKey
    }

    /// Six digits that phone and computer work out by themselves. The owner carries them over by hand, so nobody in between can.
    static func digits(publicKey: Data, computer: Computer) -> String {
        let number = SHA256.hash(data: message(publicKey: publicKey, computer: computer)).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return String(format: "%06d", Int(number % 1_000_000))
    }
}

/// One action, exactly as the computer will run it. The phone draws the question from these bytes and signs these bytes.
public struct ApprovalCard: Equatable, Sendable {
    private struct Text: Decodable {
        var v: Int, computer: String, phone: String, kind: String, id: String, nonce: String, until: Double
        var tool: String, tainted: Bool, folder: String?, target: String?, who: String, says: String?, text: String, warnings: [String]?
    }

    public let bytes: Data
    public let nonce: String
    /// By the computer's clock.
    public let until: Double
    public let tool: String
    /// Heron read something from outside before asking.
    public let tainted: Bool
    public let folder: String?
    public let target: String?
    public let who: String
    /// What Heron says this does. The rest may be only a number that stands for something.
    public let says: String?
    /// Everything that will be run or sent.
    public let text: String
    /// What is lost, sent or installed, in plain sentences.
    public let warnings: [String]

    /// Throws for a card that is not about this need, this computer and this phone.
    init(_ bytes: Data, for need: Need, computer: String, phone: String) throws {
        let card = try JSONDecoder().decode(Text.self, from: bytes)
        let (kind, id) = switch need.kind {
        case .live(let id): ("live", id)
        case .parked(let id): ("parked", "\(id)")
        case .job(let id): ("job", "\(id)")
        }
        guard card.v == 2, card.computer == computer.uppercased(), card.phone == phone, card.kind == kind, card.id == id, !card.text.isEmpty else {
            throw LinkError.refused("Your computer sent a question this app doesn't understand. Answer it at your computer.")
        }
        (self.bytes, nonce, until, tool, tainted) = (bytes, card.nonce, card.until, card.tool, card.tainted)
        (folder, target, who, says, text, warnings) = (card.folder, card.target, card.who, card.says, card.text, card.warnings ?? [])
    }

    /// What is signed.
    var message: Data { Data("heron-approve-v1\0".utf8) + bytes }

    public var title: String { Need(kind: .live(""), tool: tool, summary: "", phoneMayAllow: false).title(who: who) }

    /// Whether the other card asks for the same thing in the same words.
    func shows(_ other: ApprovalCard) -> Bool {
        (tool, who, text, tainted, warnings) == (other.tool, other.who, other.text, other.tainted, other.warnings) && (folder, target, says) == (other.folder, other.target, other.says)
    }

    /// What Face ID says it is for.
    var reason: String { title }
}

/// Holds the keys, one for each computer, so one computer can't pass on another's question.
public protocol Signer: Sendable {
    var isAvailable: Bool { get }
    /// The key in use. Nil while a newer one waits, since the computer may have either of the two.
    func publicKey(for computer: String) -> Data?
    /// A new key beside the one in use, which stays until `keep`. Nil when the owner stopped.
    func make(for computer: Computer) async throws -> SigningKey?
    /// The computer took the new key, so it replaces the old one.
    func keep(_ computer: String) throws
    /// DER signature. The key itself asks for the owner's face or finger. Nil when the owner stopped.
    func sign(_ message: Data, for computer: String, why: String) async throws -> Data?
    func forget(_ computer: String)
}

/// Keys inside the Secure Enclave. Each use needs a face or a finger, never the passcode, and a key ends when a face or a
/// finger is added to the phone.
public struct EnclaveSigner: Signer {
    public enum Problem: LocalizedError {
        case lost, noFace
        public var errorDescription: String? {
            switch self {
            case .lost: "This phone's faces or fingers have changed, so it can't allow things any more. Turn it on again under Your computer."
            case .noFace: "Set up Face ID or Touch ID on this phone to allow things from here."
            }
        }
    }

    #if targetEnvironment(simulator)
    /// A simulator has no passcode, and no key that only a face can use. There the face is asked for beside the key.
    private static let kept = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    private static let uses: SecAccessControlCreateFlags = .privateKeyUsage
    #else
    private static let kept = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    private static let uses: SecAccessControlCreateFlags = [.privateKeyUsage, .biometryCurrentSet]
    #endif

    public init() {}

    public var isAvailable: Bool { SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    /// `new` is the key the computer did not take yet.
    private func item(_ computer: String, new: Bool = false) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.heron.phone.signing" + (new ? ".new" : ""), kSecAttrAccount: computer, kSecUseDataProtectionKeychain: true]
    }

    /// The key's wrapped form. Only this phone's Secure Enclave can use it, and only for the owner.
    private func wrapped(_ computer: String, new: Bool = false) -> Data? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item(computer, new: new).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        return status == errSecSuccess ? found as? Data : nil
    }

    public func publicKey(for computer: String) -> Data? {
        guard wrapped(computer, new: true) == nil else { return nil }
        return wrapped(computer).flatMap { try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: $0) }?.publicKey.x963Representation
    }

    public func make(for computer: Computer) async throws -> SigningKey? {
        guard isAvailable else { throw Problem.noFace }
        guard let lock = SecAccessControlCreateWithFlags(nil, Self.kept, Self.uses, nil) else { throw Problem.noFace }
        let context = Self.context("Let this phone allow things on \(computer.name)")
        defer { context.invalidate() }
        #if targetEnvironment(simulator)
        guard await Self.asked(context) else { return nil }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: lock)
        #else
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: lock, authenticationContext: context)
        #endif
        let open = key.publicKey.x963Representation
        guard let proof = try Self.sign(SigningKey.message(publicKey: open, computer: computer), with: key) else { return nil }
        try save(key.dataRepresentation, item(computer.id, new: true))
        return SigningKey(publicKey: open, proof: proof)
    }

    public func keep(_ computer: String) throws {
        guard let new = wrapped(computer, new: true) else { throw Problem.lost }
        try save(new, item(computer))
        SecItemDelete(item(computer, new: true) as CFDictionary)
    }

    /// What was there stays when this fails.
    private func save(_ key: Data, _ item: [CFString: Any]) throws {
        let value: [CFString: Any] = [kSecValueData: key, kSecAttrAccessible: Self.kept]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw KeychainVault.Failed(status: status) }
    }

    public func sign(_ message: Data, for computer: String, why: String) async throws -> Data? {
        guard let kept = wrapped(computer) else { throw Problem.lost }
        // A context of its own each time, so one look at the phone never answers two questions.
        let context = Self.context(why)
        defer { context.invalidate() }
        #if targetEnvironment(simulator)
        guard await Self.asked(context) else { return nil }
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: kept)
        #else
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: kept, authenticationContext: context)
        #endif
        return try Self.sign(message, with: key)
    }

    public func forget(_ computer: String) {
        for new in [false, true] { SecItemDelete(item(computer, new: new) as CFDictionary) }
    }

    private static func context(_ why: String) -> LAContext {
        let context = LAContext()
        context.localizedReason = why
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        return context
    }

    #if targetEnvironment(simulator)
    private static func asked(_ context: LAContext) async -> Bool {
        (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: context.localizedReason)) ?? false
    }
    #endif

    /// Nil when the owner closed the question.
    private static func sign(_ message: Data, with key: SecureEnclave.P256.Signing.PrivateKey) throws -> Data? {
        do { return try key.signature(for: message).derRepresentation } catch let problem as LAError {
            switch problem.code {
            case .userCancel, .appCancel, .systemCancel, .userFallback, .authenticationFailed: return nil
            case .biometryLockout, .biometryNotEnrolled, .biometryNotAvailable, .passcodeNotSet: throw Problem.noFace
            default: throw Problem.lost
            }
        } catch let problem as NSError where problem.domain == NSOSStatusErrorDomain && problem.code == Int(errSecUserCanceled) {
            return nil
        } catch { throw Problem.lost }
    }
}
