import CryptoKit
import Foundation
import os
import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import Testing

@Suite("Network, Airplane Mode & Cold-Start Resilience")
struct NetworkAndOfflineResilienceTests {
    // MARK: - 1. RegentNetworkPosture & RegentNetworkState

    @Test("RegentNetworkPosture adapts concurrency, timeouts, and refresh cadence per link quality")
    func postureAdaptationMatrix() {
        let wifi = RegentNetworkPosture.onlineWiFi
        #expect(wifi.isWiFi)
        #expect(!wifi.isLowBandwidth)
        #expect(wifi.recommendedDownloadSegments == 4)
        #expect(wifi.recommendedAPIReadTimeout == 15)
        #expect(wifi.recommendedCatalogRefreshInterval == 1800)
        #expect(wifi.maxConcurrentSecondaryRequests == 5)
        #expect(wifi.constrainedBannerLabel == nil)

        let cellular = RegentNetworkPosture(isOnline: true, isExpensive: true, isConstrained: false, isWiFi: false)
        #expect(cellular.isLowBandwidth)
        #expect(cellular.recommendedDownloadSegments == 2)
        #expect(cellular.recommendedAPIReadTimeout == 20)
        #expect(cellular.recommendedCatalogRefreshInterval == 3600)
        #expect(cellular.maxConcurrentSecondaryRequests == 2)

        let lowData = RegentNetworkPosture(isOnline: true, isExpensive: true, isConstrained: true, isWiFi: false)
        #expect(lowData.isLowBandwidth)
        #expect(lowData.recommendedDownloadSegments == 1)
        #expect(lowData.recommendedAPIReadTimeout == 25)
        #expect(lowData.recommendedCatalogRefreshInterval == 7200)
        #expect(lowData.maxConcurrentSecondaryRequests == 1)
        #expect(lowData.constrainedBannerLabel == "Low Data Mode · Lean Sync")

        let offline = RegentNetworkPosture.offline
        #expect(!offline.isLowBandwidth)
        #expect(offline.recommendedDownloadSegments == 0)
        #expect(offline.maxConcurrentSecondaryRequests == 0)
        #expect(offline.offlineBannerLabel == "Offline · On-Device Ready")

        let state = RegentNetworkState(initial: .onlineWiFi)
        let first = state.update(.offline)
        #expect(first.changed)
        #expect(first.previous == .onlineWiFi)
        #expect(state.posture == .offline)
        let dup = state.update(.offline)
        #expect(!dup.changed)
    }

    // MARK: - 2. RegentDiskSnapshotStore (Backup-Excluded Offline Cache)

    @Test("RegentDiskSnapshotStore persists backup-excluded snapshots, enforces owner scoping, and wipes cleanly")
    func diskSnapshotStoreLifecycle() throws {
        struct Sample: Codable, Sendable, Equatable { let balance: String; let count: Int }

        let tempDir = FileManager.default.temporaryDirectory.appending(path: "regents-snap-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appending(path: "wallet.v1.json")
        let store = RegentDiskSnapshotStore<Sample>(fileURL: fileURL, schemaVersion: 1)

        let t0 = Date(timeIntervalSince1970: 1_765_200_000)
        let saved = try store.save(Sample(balance: "142.50", count: 3), ownerKey: "privy:user-1", savedAt: t0)
        #expect(saved.payload == Sample(balance: "142.50", count: 3))
        #expect(saved.isFresh(maxAge: 1800, now: t0.addingTimeInterval(600)))
        #expect(!saved.isFresh(maxAge: 1800, now: t0.addingTimeInterval(2000)))

        let fileValues = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let dirValues = try tempDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(fileValues.isExcludedFromBackup == true)
        #expect(dirValues.isExcludedFromBackup == true)

        let loadedMatch = store.load(expectedOwnerKey: "privy:user-1")
        #expect(loadedMatch?.payload == Sample(balance: "142.50", count: 3))
        #expect(store.load(expectedOwnerKey: "privy:other-user") == nil)

        // Schema mismatch fails closed to nil
        let v2Store = RegentDiskSnapshotStore<Sample>(fileURL: fileURL, schemaVersion: 2)
        #expect(v2Store.load(expectedOwnerKey: "privy:user-1") == nil)

        store.clear()
        #expect(store.load() == nil)
    }

    // MARK: - 3. RegentsHTTP & RegentsAPIClient (Offline Fail-Fast + Strict Idempotent-Only Retry)

    @Test("RegentsAPIClient fails fast in Airplane Mode without calling tokenProvider or network loader")
    func apiClientOfflineFailFast() async {
        let tokenCalls = OSAllocatedUnfairLock(initialState: 0)
        let loaderCalls = OSAllocatedUnfairLock(initialState: 0)

        let client = RegentsAPIClient(
            baseURL: URL(string: "https://api.example.test")!,
            tokenProvider: {
                tokenCalls.withLock { $0 += 1 }
                return "secret-token"
            },
            networkPosture: { .offline },
            dataLoader: { _ in
                loaderCalls.withLock { $0 += 1 }
                throw URLError(.notConnectedToInternet)
            }
        )

        do {
            _ = try await client.listAgents()
            Issue.record("Expected RegentsAPIError.offline")
        } catch let error {
            #expect(error == .offline)
            #expect(error.isConnectivityError)
        }
        #expect(tokenCalls.withLock { $0 } == 0)
        #expect(loaderCalls.withLock { $0 } == 0)
    }

    @Test("RegentsHTTP adds gzip Accept-Encoding, retries idempotent GET on 503/timeout, and NEVER retries POST")
    func httpIdempotentRetryAndPostSafety() async throws {
        let url = URL(string: "https://api.example.test/mobile/agents")!
        let getRequest = RegentsHTTP.makeJSONRequest(url: url, method: "GET", bearerToken: "tok")
        #expect(getRequest.value(forHTTPHeaderField: "Accept-Encoding") == "gzip, deflate")

        // 1. GET retries transient timeout -> 503 -> 200 success
        let getAttempts = OSAllocatedUnfairLock(initialState: 0)
        let getData = try await RegentsHTTP.sendRaw(
            request: getRequest,
            loader: { req in
                let n = getAttempts.withLock { count -> Int in count += 1; return count }
                if n == 1 { throw URLError(.timedOut) }
                if n == 2 {
                    let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "0.1"])!
                    return (Data(), resp)
                }
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(#"{"ok":true}"#.utf8), resp)
            },
            retryPolicy: RegentsRetryPolicy(maxIdempotentRetries: 2, baseDelaySeconds: 0.001, maxDelaySeconds: 0.005),
            sleep: { _ in }
        )
        #expect(getAttempts.withLock { $0 } == 3)
        #expect(String(decoding: getData, as: UTF8.self) == #"{"ok":true}"#)

        // 2. Non-transient 404 on GET is NOT retried
        let notFoundAttempts = OSAllocatedUnfairLock(initialState: 0)
        do {
            _ = try await RegentsHTTP.sendRaw(
                request: getRequest,
                loader: { req in
                    notFoundAttempts.withLock { $0 += 1 }
                    let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(), resp)
                },
                retryPolicy: .default,
                sleep: { _ in }
            )
            Issue.record("Expected HTTP 404 error")
        } catch let err {
            if case .http(let status, _, _) = err { #expect(status == 404) }
            else { Issue.record("Unexpected error: \(err)") }
        }
        #expect(notFoundAttempts.withLock { $0 } == 1)

        // 3. STRICT SAFETY INVARIANT: POST payment/mutation MUST NEVER retry on 503 or timeout
        for method in ["POST", "PUT", "PATCH", "DELETE"] {
            let mutAttempts = OSAllocatedUnfairLock(initialState: 0)
            let mutReq = RegentsHTTP.makeJSONRequest(url: url, method: method, bearerToken: "tok", bodyData: Data("{}".utf8))
            do {
                _ = try await RegentsHTTP.sendRaw(
                    request: mutReq,
                    loader: { req in
                        mutAttempts.withLock { $0 += 1 }
                        let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
                        return (Data(), resp)
                    },
                    retryPolicy: .default,
                    sleep: { _ in }
                )
                Issue.record("Expected HTTP 503 error for \(method)")
            } catch {
                // expected
            }
            #expect(mutAttempts.withLock { $0 } == 1, "\(method) must never be automatically retried")
        }
    }

    // MARK: - 4. DirectHTTPSTransport & Cloud Catalog Codable Round-Trip

    @Test("DirectHTTPSTransport fails fast offline and Venice/Boundless catalogs round-trip via RegentDiskSnapshotStore")
    func remoteTransportOfflineAndCatalogCache() async throws {
        let offlineTransport = DirectHTTPSTransport(networkPosture: { .offline })
        do {
            _ = try await offlineTransport.send(RemoteHTTPRequest(method: "GET", url: URL(string: "https://api.venice.ai/api/v1/models")!))
            Issue.record("Expected RemoteTransportError.offline")
        } catch let error as RemoteTransportError {
            #expect(error == .offline)
        }

        // Verify VeniceModel & BoundlessModel Codable snapshot round-trip
        struct Catalog: Codable, Sendable, Equatable {
            let venice: [VeniceModel]
            let boundless: [BoundlessModel]
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "regents-cat-\(UUID().uuidString)")
            .appending(path: "catalog.json")
        defer { try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent()) }
        let store = RegentDiskSnapshotStore<Catalog>(fileURL: tempURL)
        let original = Catalog(
            venice: [VeniceModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", tier: .tee, offline: false, remapped: false, contextTokens: 131072, inputUSDPerMillion: 0.7, outputUSDPerMillion: 2.8)],
            boundless: [BoundlessModel(id: "openai/gpt-5-mini", ownedBy: "boundless", inputUSDPerMillion: 0.5, outputUSDPerMillion: 2.0)]
        )
        try store.save(original)
        #expect(store.load()?.payload == original)
    }

    @Test("RemoteTransport.sendJSON retries GET once on 503 and never retries POST")
    func remoteTransportIdempotentGetRetry() async throws {
        final class CountingTransport: RemoteTransport, Sendable {
            let attempts = OSAllocatedUnfairLock(initialState: 0)
            let succeedOnSecond: Bool
            init(succeedOnSecond: Bool) { self.succeedOnSecond = succeedOnSecond }
            func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse {
                let n = attempts.withLock { c -> Int in c += 1; return c }
                let status = (succeedOnSecond && n >= 2) ? 200 : 503
                let payload = Data(#"{"data":[]}"#.utf8)
                let stream = AsyncThrowingStream<Data, any Error> { cont in
                    cont.yield(payload)
                    cont.finish()
                }
                return RemoteHTTPResponse(status: status, headers: [:], body: stream)
            }
        }

        let getTransport = CountingTransport(succeedOnSecond: true)
        let venice = VeniceClient(transport: getTransport)
        let models = try await venice.fetchModels()
        #expect(models.isEmpty)
        #expect(getTransport.attempts.withLock { $0 } == 2)

        let postTransport = CountingTransport(succeedOnSecond: true)
        let postVenice = VeniceClient(transport: postTransport)
        do {
            _ = try await postVenice.fetchTopUpTerms()
            Issue.record("Expected HTTP 503 on POST")
        } catch {
            // expected
        }
        #expect(postTransport.attempts.withLock { $0 } == 1)
    }

    // MARK: - 5. CloakHybridCascadePlanner in Airplane Mode & LAN-Only Wi-Fi

    @Test("CloakHybridCascadePlanner routes cleanly in Airplane Mode and LAN-only Wi-Fi")
    func hybridCascadeAirplaneModeRouting() {
        let veniceTEE = InferenceRoute.venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B TEE", tier: .tee)

        // 1. True Airplane Mode (no internet, no Wi-Fi) with Inkling installed -> goes straight to Inkling (skips Tailscale/LAN/Cloud)
        let airplaneInkling = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .cloudAllowed,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .tailscale,
            hasLANOrigin: true,
            hasTailscaleOrigin: true,
            isOnDeviceInklingInstalled: true,
            onDeviceEffort: .medium,
            fallbackCloudRoute: veniceTEE,
            isInternetOnline: false,
            isLocalWiFiAvailable: false
        ))
        #expect(airplaneInkling == .onDeviceInkling(effort: .medium))

        // 2. True Airplane Mode with Inkling NOT installed -> clear offline unavailable, NEVER attempts cloud
        let airplaneUnavailable = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .cloudAllowed,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .tailscale,
            hasLANOrigin: false,
            hasTailscaleOrigin: true,
            isOnDeviceInklingInstalled: false,
            fallbackCloudRoute: veniceTEE,
            isInternetOnline: false,
            isLocalWiFiAvailable: false
        ))
        if case .unavailable(let reason) = airplaneUnavailable {
            #expect(reason.lowercased().contains("offline"))
        } else {
            Issue.record("Expected .unavailable in Airplane Mode without Inkling, got \(airplaneUnavailable)")
        }

        // 3. No internet, but local Wi-Fi ON -> reaches paired Cloak Desktop over LAN with nil cloud fallback
        let localLANOnly = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .cloudAllowed,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .lan,
            hasLANOrigin: true,
            hasTailscaleOrigin: true,
            preferredDesktopModel: "qwen3.5-27b-q4",
            isOnDeviceInklingInstalled: true,
            onDeviceEffort: .medium,
            fallbackCloudRoute: veniceTEE,
            isInternetOnline: false,
            isLocalWiFiAvailable: true
        ))
        #expect(localLANOnly == .cloakDesktop(modelID: "qwen3.5-27b-q4", transportRoute: .lan, fallbackToLocalInkling: true, fallbackCloudRoute: nil))
    }

    // MARK: - 6. InklingModelManager Cold-Start Deferral, Offline Fail-Fast & Segment Retry Recovery

    @Test("InklingModelManager defers disk inspection on init and fails fast when offline")
    func inklingDeferredInitAndOfflineGuard() async {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "regents-inkling-defer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let storage = InklingModelStorage(baseDirectory: tempDir)

        let manager = InklingModelManager(
            storage: storage,
            networkPostureProvider: { .offline },
            deferDiskInspection: true
        )
        do {
            _ = try await manager.fetchManifest()
            Issue.record("Expected InklingModelError.offline")
        } catch let error as InklingModelError {
            #expect(error == .offline)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        await manager.startDownload()
        let state = await manager.currentState()
        if case .failed(let msg) = state {
            #expect(msg.lowercased().contains("offline"))
        } else {
            Issue.record("Expected .failed(offline), got \(state)")
        }
    }

    @Test("InklingParallelRangeDownloader retries transient mid-segment drops from exact checkpoint offset")
    func parallelRangeSegmentRetryRecovery() async throws {
        final class FlakyRangeProtocol: URLProtocol, @unchecked Sendable {
            struct Shared {
                var payload = Data()
                var failFirstAttemptOnSegment0 = true
                var requestedRanges: [String] = []
            }
            static let shared = OSAllocatedUnfairLock(initialState: Shared())

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let rangeHeader = request.value(forHTTPHeaderField: "Range") ?? ""
                let (payload, shouldTruncate) = Self.shared.withLock { s -> (Data, Bool) in
                    s.requestedRanges.append(rangeHeader)
                    if rangeHeader.hasPrefix("bytes=0-") && s.failFirstAttemptOnSegment0 {
                        s.failFirstAttemptOnSegment0 = false
                        return (s.payload, true)
                    }
                    return (s.payload, false)
                }

                let trimmed = rangeHeader.replacingOccurrences(of: "bytes=", with: "")
                let parts = trimmed.split(separator: "-")
                guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]), start <= end, end < payload.count else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                let slice = payload[start...end]
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 206,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Range": "bytes \(start)-\(end)/\(payload.count)",
                        "Content-Length": "\(slice.count)",
                    ]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if shouldTruncate {
                    // Deliver half the segment then close the stream early (simulating a mid-segment TCP drop
                    // after bytes were already buffered and flushed to disk + .part.json checkpoint).
                    let partialEnd = start + (slice.count / 2)
                    client?.urlProtocol(self, didLoad: Data(payload[start..<partialEnd]))
                    client?.urlProtocolDidFinishLoading(self)
                } else {
                    client?.urlProtocol(self, didLoad: Data(slice))
                    client?.urlProtocolDidFinishLoading(self)
                }
            }

            override func stopLoading() {}
        }

        let totalLength = 64 * 1024
        let payload = Data((0..<totalLength).map { UInt8($0 & 0xFF) })
        let expectedSHA = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        FlakyRangeProtocol.shared.withLock {
            $0.payload = payload
            $0.failFirstAttemptOnSegment0 = true
            $0.requestedRanges = []
        }

        let tempDir = FileManager.default.temporaryDirectory.appending(path: "regents-flaky-range-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let partURL = tempDir.appending(path: "weights.safetensors.part")

        let entry = HuggingFaceTreeEntry(
            type: "file",
            path: "weights.safetensors",
            lfs: .init(oid: expectedSHA, size: Int64(totalLength))
        )

        try await InklingParallelRangeDownloader.download(
            url: URL(string: "https://huggingface.co/test/weights.safetensors")!,
            entry: entry,
            partURL: partURL,
            totalBytes: Int64(totalLength),
            segmentCount: 2,
            maxSegmentRetries: 2,
            sessionFactory: {
                let cfg = URLSessionConfiguration.ephemeral
                cfg.protocolClasses = [FlakyRangeProtocol.self]
                return URLSession(configuration: cfg)
            },
            retryDelay: { _ in }
        )

        let downloaded = try Data(contentsOf: partURL)
        #expect(downloaded == payload)
        let ranges = FlakyRangeProtocol.shared.withLock { $0.requestedRanges }
        // Segment 0 dropped halfway (at byte 16384), so retry MUST resume from bytes=16384-32767 (NOT bytes=0-32767)!
        #expect(ranges.contains("bytes=16384-32767"), "Expected checkpointed resume from mid-segment offset, got \(ranges)")
    }
}
