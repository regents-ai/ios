import Foundation
import os
import RegentsCore
import Security

/// URLSession delegate enforcing SPKI SHA-256 leaf certificate pinning on private
/// LAN Cloak Desktop origins, system TLS trust on Tailscale `*.ts.net`, and
/// strict HTTP redirect refusal.
final class CloakCompanionSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, Sendable {
    private let pinnedSPKI = OSAllocatedUnfairLock<String?>(initialState: nil)

    func setExpectedSPKIPin(_ pin: String?) {
        let normalized = CloakSPKIPinVerifier.normalizedPin(pin)
        pinnedSPKI.withLock { $0 = normalized }
    }

    var currentExpectedSPKIPin: String? {
        pinnedSPKI.withLock { $0 }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let host = challenge.protectionSpace.host.lowercased()
        if host.hasSuffix(".ts.net") {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if CloakEndpointValidator.isPrivateOrLocalHost(host),
           let expectedPin = pinnedSPKI.withLock({ $0 })
        {
            guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
                  let leaf = chain.first
            else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let leafDER = SecCertificateCopyData(leaf) as Data
            if CloakSPKIPinVerifier.verify(certificateDER: leafDER, expectedPin: expectedPin) {
                completionHandler(.useCredential, URLCredential(trust: serverTrust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }
}
