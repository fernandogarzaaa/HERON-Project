import CryptoKit
import Foundation
import Security
import os

/// Accepts the computer's certificate only when its SHA-256 is the one from the scanned code. No
/// certificate authority is consulted, because Heron makes its own certificate.
public final class PinnedTrust: NSObject, URLSessionDelegate, Sendable {
    let fingerprint: String
    private let another = OSAllocatedUnfairLock(initialState: false)

    /// A certificate other than the pinned one was shown. `URLSession` only says that the request was cancelled.
    var sawAnother: Bool {
        get { another.withLock { $0 } }
        set { another.withLock { $0 = newValue } }
    }

    public init(fingerprint: String) { self.fingerprint = fingerprint }

    /// Whether a certificate (DER bytes) is the pinned one.
    public static func matches(certificateDER: Data, fingerprint: String) -> Bool {
        let digest = SHA256.hash(data: certificateDER).map { String(format: "%02X", $0) }.joined()
        return digest == fingerprint.uppercased()
    }

    /// The async form of the challenge callback, so its signature doesn't depend on the SDK's
    /// `@Sendable` annotations on the completion-handler form.
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return (.cancelAuthenticationChallenge, nil)
        }
        guard Self.matches(certificateDER: SecCertificateCopyData(leaf) as Data, fingerprint: fingerprint) else {
            sawAnother = true
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
