import CryptoKit
import Foundation
import Security

/// Accepts the computer's certificate only when its SHA-256 is the one from the scanned code. No
/// certificate authority is consulted, because Heron makes its own certificate.
public final class PinnedTrust: NSObject, URLSessionDelegate, Sendable {
    let fingerprint: String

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
              let leaf = chain.first,
              Self.matches(certificateDER: SecCertificateCopyData(leaf) as Data, fingerprint: fingerprint) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
