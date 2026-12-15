import CryptoKit
import Foundation
@testable import RegentsCore
import Testing

private final class MockTechtreeURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Techtree Uplift Orders & Verified .tar.gz Downloads (iOS)", .serialized)
struct TechtreeUpliftOrderTests {
    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTechtreeURLProtocol.self]
        return URLSession(configuration: config)
    }

    @Test("Lists Base x402 + Tempo MPP orders with Privy auth and downloads SHA-256 verified package")
    func listsAndDownloadsVerifiedPackage() async throws {
        let payload = Data("ios-verified-tempo-mpp-skill-package".utf8)
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let orderId = "33333333-3333-4333-8333-333333333333"

        MockTechtreeURLProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer privy-access-tok")
            #expect(req.value(forHTTPHeaderField: "Privy-Id-Token") == "privy-id-tok")
            let path = req.url?.path ?? ""
            if path == "/api/v1/account/techtree/orders" {
                let json = """
                {
                  "orders": [
                    {
                      "id": "\(orderId)",
                      "title": "Tempo MPP Skill Uplift",
                      "lane": "skills",
                      "offer": "skills-pilot-x402-v1",
                      "state": "delivered",
                      "active": false,
                      "payment_rail": "tempo_mpp",
                      "payer_wallet": "0x1111111111111111111111111111111111111111",
                      "preferred_model": "gemini-4-neon",
                      "stage": "Delivered",
                      "progress_percent": 100,
                      "verdict": "improved",
                      "package_ready": true,
                      "package_filename": "tempo-mpp-skill.tar.gz",
                      "package_sha256": "\(sha)"
                    }
                  ]
                }
                """
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(json.utf8))
            }
            if path == "/api/v1/account/techtree/orders/\(orderId)/package" {
                let resp = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "application/gzip",
                        "X-Package-SHA256": sha,
                        "Content-Disposition": "attachment; filename=\"tempo-mpp-skill.tar.gz\"",
                    ]
                )!
                return (resp, payload)
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let service = TechtreeUpliftOrders.regents(site: .production, session: makeMockSession()) {
            (access: "privy-access-tok", identity: "privy-id-tok")
        }

        let orders = try await service.list()
        #expect(orders.count == 1)
        #expect(orders[0].paymentRailLabel == "Tempo MPP")
        #expect(orders[0].packageReady == true)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ios-techtree-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let downloaded = try await service.downloadPackage(
            orderId: orders[0].id,
            expectedSha256: orders[0].packageSha256,
            preferredFilename: orders[0].packageFilename,
            destinationDirectory: tmpDir
        )
        #expect(downloaded.sha256 == sha)
        #expect(downloaded.sizeBytes == payload.count)
        #expect(try Data(contentsOf: downloaded.fileURL) == payload)
    }

    @Test("Rejects mismatched X-Package-SHA256 without writing bytes to disk")
    func rejectsTamperedPackageChecksum() async throws {
        let orderId = "44444444-4444-4444-8444-444444444444"
        MockTechtreeURLProtocol.handler = { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/gzip",
                    "X-Package-SHA256": String(repeating: "0", count: 64),
                ]
            )!
            return (resp, Data("corrupted-bytes".utf8))
        }

        let service = TechtreeUpliftOrders.regents(site: .production, session: makeMockSession()) {
            (access: "privy-access-tok", identity: "privy-id-tok")
        }
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("ios-techtree-bad-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        await #expect(throws: RegentsAPIError.self) {
            _ = try await service.downloadPackage(
                orderId: orderId,
                expectedSha256: nil,
                preferredFilename: "tampered.tar.gz",
                destinationDirectory: tmpDir
            )
        }
        #expect(!FileManager.default.fileExists(atPath: tmpDir.path))
    }
}
