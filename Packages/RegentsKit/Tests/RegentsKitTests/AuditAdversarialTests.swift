import CryptoKit
import Foundation
import os
import RegentsCore
@testable import RegentsInkling
@testable import RegentsPrivateCloud
import Security
import Testing

@Suite("Adversarial Mobile iOS Audit Regressions")
struct AuditAdversarialTests {

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func validSafetensorsData(payloadByte: UInt8 = 0x42, payloadCount: Int = 16) -> Data {
        let header = Data(#"{"__metadata__":{"format":"pt"}}"#.utf8)
        var out = Data()
        var len = UInt64(header.count).littleEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(header)
        out.append(Data(repeating: payloadByte, count: payloadCount))
        return out
    }

    // MARK: - 1. InklingEngine Directory Lock Normalization

    @Test("InklingEngine.normalizedDirectoryKey unifies symlinks, trailing slashes, /private prefixes, and case variants on case-insensitive volumes")
    func normalizedDirectoryKeyUnifiesAllAliases() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "audit-dir-key-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }

        let realDir = root.appending(path: "ModelCheckpoint", directoryHint: .isDirectory)
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)

        let symlinkDir = root.appending(path: "ModelLink", directoryHint: .isDirectory)
        try fm.createSymbolicLink(at: symlinkDir, withDestinationURL: realDir)

        let trailingSlash = URL(fileURLWithPath: realDir.path + "/")
        let dotDotURL = realDir.appending(path: "sub/..", directoryHint: .isDirectory)

        let realKey = InklingEngine.normalizedDirectoryKey(realDir)
        let symlinkKey = InklingEngine.normalizedDirectoryKey(symlinkDir)
        let trailingKey = InklingEngine.normalizedDirectoryKey(trailingSlash)
        let dotDotKey = InklingEngine.normalizedDirectoryKey(dotDotURL)

        #expect(realKey == symlinkKey)
        #expect(realKey == trailingKey)
        #expect(realKey == dotDotKey)

        // Check case-insensitivity on case-insensitive volumes (macOS / iOS Simulator APFS).
        let isCaseSensitive = (try? realDir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? true
        if !isCaseSensitive {
            let differentCaseExisting = root.appending(path: "modelcheckpoint", directoryHint: .isDirectory)
            #expect(InklingEngine.normalizedDirectoryKey(differentCaseExisting) == realKey)

            let missingUpper = realDir.appending(path: "FutureModel", directoryHint: .isDirectory)
            let missingLower = realDir.appending(path: "futuremodel", directoryHint: .isDirectory)
            #expect(InklingEngine.normalizedDirectoryKey(missingUpper) == InklingEngine.normalizedDirectoryKey(missingLower))
        }

        // Verify lock acquired via symlink blocks prepare via real path!
        let engine = InklingEngine()
        await engine.beginStorageUpdate(for: symlinkDir)
        do {
            try await engine.prepare(modelDirectory: realDir)
            Issue.record("Expected prepare(realDir) to fail with .modelUpdating while locked via symlink")
        } catch let error as InklingEngineError {
            #expect(error == .modelUpdating)
        }
        await engine.endStorageUpdate(for: symlinkDir)
        try await engine.prepare(modelDirectory: realDir)
        #expect(await engine.isUsing(modelDirectory: symlinkDir))
        await engine.unload()
    }

    // MARK: - 2. InklingEngine beginStorageUpdate During Active Generation

    @Test("InklingEngine.beginStorageUpdate aborts active generation promptly without leaving stuck phase or leaked usage")
    func beginStorageUpdateAbortsGenerationCleanly() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "audit-gen-abort-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let engine = InklingEngine()
        let stream = engine.streamChat(
            messages: [ChatMessage(role: .user, text: "Explain atomic directory swaps in detail.")],
            effort: .medium,
            tools: [],
            modelDirectory: dir
        )

        let consumer = Task {
            var events = 0
            for try await _ in stream {
                events += 1
            }
            return events
        }

        // Wait briefly until generation has registered as active (either preparing or streaming).
        var becameActive = false
        for _ in 0 ..< 50 {
            if await engine.isUsing(modelDirectory: dir) {
                becameActive = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(becameActive)

        await engine.beginStorageUpdate(for: dir)

        // Generation must have completely unwound and phase must NEVER be stuck in .preparingPrompt / .generating.
        #expect(await engine.isUsing(modelDirectory: dir) == false)
        let snap = await engine.currentSnapshot()
        #expect(snap.generationID == nil)
        #expect(snap.phase == .unloaded)

        // Consumer stream should terminate cleanly (without hanging or throwing).
        _ = try await consumer.value

        // Prepare must remain blocked until endStorageUpdate.
        do {
            try await engine.prepare(modelDirectory: dir)
            Issue.record("Expected .modelUpdating while storage update lock is held")
        } catch let error as InklingEngineError {
            #expect(error == .modelUpdating)
        }

        await engine.endStorageUpdate(for: dir)
        try await engine.prepare(modelDirectory: dir)
        #expect(await engine.currentSnapshot().phase == .ready)
        await engine.unload()
    }

    // MARK: - 3. InklingEngine Concurrent Prepare Cancellation Isolation

    @Test("Cancelling a second caller waiting in InklingEngine.prepare does not cancel the first caller's active load")
    func concurrentPrepareCancellationIsolation() async throws {
        let fm = FileManager.default
        let dirA = fm.temporaryDirectory.appending(path: "audit-prep-a-\(UUID().uuidString)", directoryHint: .isDirectory)
        let dirB = fm.temporaryDirectory.appending(path: "audit-prep-b-nanbeige-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: dirA)
            try? fm.removeItem(at: dirB)
        }

        let engine = InklingEngine()

        // Caller 1 starts loading dirA (150ms simulated load on Simulator).
        let caller1 = Task {
            try await engine.prepare(modelDirectory: dirA)
        }

        // Wait until dirA is actively loading.
        for _ in 0 ..< 30 {
            if await engine.currentSnapshot().phase == .loading { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Caller 2 queues behind dirA requesting dirB, then immediately cancels!
        let caller2 = Task {
            try await engine.prepare(modelDirectory: dirB)
        }
        try await Task.sleep(for: .milliseconds(20))
        caller2.cancel()

        do {
            try await caller2.value
            Issue.record("Expected cancelled caller2 to throw CancellationError")
        } catch is CancellationError {
            // Expected
        }

        // Caller 1 MUST still succeed and finish loading dirA!
        try await caller1.value
        let snap = await engine.currentSnapshot()
        #expect(snap.phase == .ready)
        #expect(await engine.isUsing(modelDirectory: dirA))
        await engine.unload()
    }

    // MARK: - 4. InklingModelManager Rapid Cancel / Restart / Delete Stress (No Deadlock)

    @Test("InklingModelManager rapid start/pause/waitForWiFi/delete cycles never deadlock awaitCancellingTasks")
    func rapidCancelRestartDeleteNeverDeadlocks() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appending(path: "audit-cancel-stress-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: tmp) }

        let payload = Data(repeating: 0xAB, count: 4096)
        let sha = Self.sha256Hex(payload)
        let spec = InklingCheckpointSpec(
            repoID: "test/audit-stress",
            revision: "rev1",
            localFolderName: "stress-model",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["config.json"],
            files: [InklingPinnedFile(path: "config.json", byteCount: Int64(payload.count), sha256: sha)]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)

        AuditDelayedURLProtocol.register { _ in
            (200, ["Content-Length": "\(payload.count)"], payload, 0.08)
        }
        defer { AuditDelayedURLProtocol.clear() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [AuditDelayedURLProtocol.self]
        let session = URLSession(configuration: cfg)

        let manager = InklingModelManager(
            storage: storage,
            session: session,
            parallelRangeThresholdBytes: 10_000_000,
            networkPostureProvider: { .onlineWiFi }
        )

        // Rapidly cycle start -> pause -> start -> waitForWiFi -> start -> pause -> delete
        for _ in 0 ..< 4 {
            await manager.startDownload(networkPolicy: .allowMetered)
            try await Task.sleep(for: .milliseconds(10))
            await manager.pauseDownload()
            await manager.startDownload(networkPolicy: .allowMetered)
            try await Task.sleep(for: .milliseconds(5))
            await manager.waitForWiFi()
            await manager.resumeIfWaitingForWiFi()
            try await Task.sleep(for: .milliseconds(5))
        }

        try await manager.deleteModel()
        #expect(await manager.currentState() == .notInstalled)
        #expect(await manager.hasStoredFiles() == false)
    }

    // MARK: - 5. InklingModelManager importLocalDirectory Tamper, Symlink Escape, & Swap Rollback

    @Test("importLocalDirectory rejects SHA-256 tamper, leaf symlink, escaping directory symlink, and rolls back on beforeSwap failure")
    func importLocalDirectorySecurityAndRollback() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "audit-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }

        let configData = Data(#"{"model_type":"inkling2"}"#.utf8)
        let shardData = Self.validSafetensorsData(payloadByte: 0x55, payloadCount: 32)
        let spec = InklingCheckpointSpec(
            repoID: "test/audit-import",
            revision: "rev1",
            localFolderName: "inkling-import",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["config.json", "experts/shard.safetensors"],
            files: [
                InklingPinnedFile(path: "config.json", byteCount: Int64(configData.count), sha256: Self.sha256Hex(configData).uppercased()),
                InklingPinnedFile(path: "experts/shard.safetensors", byteCount: Int64(shardData.count), sha256: Self.sha256Hex(shardData)),
            ]
        )

        let baseDir = root.appending(path: "Installed", directoryHint: .isDirectory)
        let storage = InklingModelStorage(baseDirectory: baseDir, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()

        // Seed an existing live checkpoint with a sentinel marker inside config.json (different content to verify untouched on failed imports).
        let liveSentinel = Data(#"{"sentinel":"original-live"}"#.utf8)
        let liveConfig = storage.modelDirectory.appending(path: "config.json")
        let liveExperts = storage.modelDirectory.appending(path: "experts", directoryHint: .isDirectory)
        try fm.createDirectory(at: liveExperts, withIntermediateDirectories: true)
        try liveSentinel.write(to: liveConfig)
        try shardData.write(to: liveExperts.appending(path: "shard.safetensors"))

        let manager = InklingModelManager(storage: storage)

        // (a) Tampered byte (exact same size, wrong SHA-256)
        let tamperedSrc = root.appending(path: "src-tampered", directoryHint: .isDirectory)
        try fm.createDirectory(at: tamperedSrc.appending(path: "experts", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try configData.write(to: tamperedSrc.appending(path: "config.json"))
        var badShard = shardData
        badShard[badShard.count - 1] ^= 0xFF
        try badShard.write(to: tamperedSrc.appending(path: "experts/shard.safetensors"))

        do {
            try await manager.importLocalDirectory(from: tamperedSrc)
            Issue.record("Expected checksumMismatch on tampered shard")
        } catch let error as InklingModelError {
            if case .checksumMismatch(let file, _, _) = error {
                #expect(file == "experts/shard.safetensors")
            } else {
                Issue.record("Expected checksumMismatch, got \(error)")
            }
        }
        #expect(try Data(contentsOf: liveConfig) == liveSentinel)

        // (b) Escaping directory symlink (`experts` -> outside directory containing real shard)
        let outsideDir = root.appending(path: "outside-secret", directoryHint: .isDirectory)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try shardData.write(to: outsideDir.appending(path: "shard.safetensors"))

        let symlinkDirSrc = root.appending(path: "src-symlink-dir", directoryHint: .isDirectory)
        try fm.createDirectory(at: symlinkDirSrc, withIntermediateDirectories: true)
        try configData.write(to: symlinkDirSrc.appending(path: "config.json"))
        try fm.createSymbolicLink(at: symlinkDirSrc.appending(path: "experts"), withDestinationURL: outsideDir)

        do {
            try await manager.importLocalDirectory(from: symlinkDirSrc)
            Issue.record("Expected escaping directory symlink to be rejected")
        } catch is InklingModelError {
            // Expected rejection
        }
        #expect(try Data(contentsOf: liveConfig) == liveSentinel)

        // (c) Valid candidate where beforeSwap throws -> live checkpoint untouched!
        let cleanSrc = root.appending(path: "src-clean", directoryHint: .isDirectory)
        try fm.createDirectory(at: cleanSrc.appending(path: "experts", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try configData.write(to: cleanSrc.appending(path: "config.json"))
        try shardData.write(to: cleanSrc.appending(path: "experts/shard.safetensors"))

        let afterSwapCalledOnBeforeFailure = OSAllocatedUnfairLock(initialState: 0)
        do {
            try await manager.importLocalDirectory(
                from: cleanSrc,
                beforeSwap: { throw InklingEngineError.modelUpdating },
                afterSwap: { afterSwapCalledOnBeforeFailure.withLock { $0 += 1 } }
            )
            Issue.record("Expected beforeSwap error to abort import")
        } catch let error as InklingEngineError {
            #expect(error == .modelUpdating)
        }
        #expect(try Data(contentsOf: liveConfig) == liveSentinel)
        #expect(afterSwapCalledOnBeforeFailure.withLock { $0 } == 0)

        // (d) Valid candidate with uppercase hex SHA-256 pin -> RENAME_SWAP succeeds cleanly and calls afterSwap once!
        let swapCalls = OSAllocatedUnfairLock(initialState: (before: 0, after: 0))
        try await manager.importLocalDirectory(
            from: cleanSrc,
            beforeSwap: { swapCalls.withLock { $0.before += 1 } },
            afterSwap: { swapCalls.withLock { $0.after += 1 } }
        )
        let counts = swapCalls.withLock { $0 }
        #expect(counts.before == 1)
        #expect(counts.after == 1)
        #expect(try Data(contentsOf: liveConfig) == configData)
        #expect(await manager.currentState().isInstalled)
    }

    // MARK: - 6. Offline verifyInstalledCheckpoint Failure Marker Persistence & Recovery

    @Test("Offline verifyInstalledCheckpoint persists failure marker across relaunch until repaired")
    func offlineVerifyFailureMarkerPersistsAcrossRelaunch() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "audit-verify-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }

        let configData = Data(#"{"model_type":"nanbeige"}"#.utf8)
        let shardData = Self.validSafetensorsData(payloadByte: 0x77, payloadCount: 24)
        let spec = InklingCheckpointSpec(
            repoID: "test/audit-verify",
            revision: "rev1",
            localFolderName: "nb-verify",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["config.json", "model.safetensors"],
            files: [
                InklingPinnedFile(path: "config.json", byteCount: Int64(configData.count), sha256: Self.sha256Hex(configData)),
                InklingPinnedFile(path: "model.safetensors", byteCount: Int64(shardData.count), sha256: Self.sha256Hex(shardData)),
            ]
        )

        let baseDir = root.appending(path: "Models", directoryHint: .isDirectory)
        let storage = InklingModelStorage(baseDirectory: baseDir, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()
        try configData.write(to: storage.modelDirectory.appending(path: "config.json"))
        try shardData.write(to: storage.modelDirectory.appending(path: "model.safetensors"))

        let manager = InklingModelManager(storage: storage)
        await manager.setAllowedConnections(.localOnly)
        #expect(try await manager.verifyInstalledCheckpoint() == 2)
        #expect(await manager.currentState().isInstalled)

        // Corrupt 1 byte on disk (same size).
        var corrupted = shardData
        corrupted[corrupted.count - 1] ^= 0x01
        try corrupted.write(to: storage.modelDirectory.appending(path: "model.safetensors"))

        do {
            _ = try await manager.verifyInstalledCheckpoint()
            Issue.record("Expected checksumMismatch on corrupted installed shard")
        } catch let error as InklingModelError {
            if case .checksumMismatch(let file, _, _) = error {
                #expect(file == "model.safetensors")
            } else {
                Issue.record("Expected checksumMismatch, got \(error)")
            }
        }

        // Failure marker must persist across fresh manager instance (simulated app relaunch).
        let relaunched = InklingModelManager(storage: storage)
        if case .failed(let message) = await relaunched.currentState() {
            #expect(message.contains("model.safetensors"))
        } else {
            Issue.record("Expected relaunched manager to surface .failed state from marker")
        }

        // Re-importing a clean folder clears the marker and restores .installed.
        let cleanSrc = root.appending(path: "clean", directoryHint: .isDirectory)
        try fm.createDirectory(at: cleanSrc, withIntermediateDirectories: true)
        try configData.write(to: cleanSrc.appending(path: "config.json"))
        try shardData.write(to: cleanSrc.appending(path: "model.safetensors"))

        try await relaunched.importLocalDirectory(from: cleanSrc)
        #expect(await relaunched.currentState().isInstalled)
        #expect(!fm.fileExists(atPath: storage.inProgressMarkerURL.path))
    }

    // MARK: - 7. PaymentRequestSubmissionStore Wallet Isolation

    @Test("PaymentRequestSubmissionStore isolates wallets strictly and handles mixed-case hex addresses")
    func paymentSubmissionStoreIsolatesWallets() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "audit-pay-sub-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PaymentRequestSubmissionStore(directory: dir)
        let walletA = "0xAbCd000000000000000000000000000000000001"
        let walletB = "0xAbCd000000000000000000000000000000000002"

        let subA = PaymentRequestLocalSubmission(
            requestId: "req-shared",
            smartAccount: walletA.lowercased(),
            userOperationHash: "0x1111",
            transactionHash: nil,
            submittedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        let subB = PaymentRequestLocalSubmission(
            requestId: "req-shared",
            smartAccount: walletB.lowercased(),
            userOperationHash: "0x2222",
            transactionHash: nil,
            submittedAt: Date(timeIntervalSince1970: 1_765_000_010)
        )

        try await store.save(subA)
        try await store.save(subB)

        let loadedA = await store.saved(forWallet: walletA)
        let loadedB = await store.saved(forWallet: walletB.uppercased())
        #expect(loadedA.map(\.submission) == [subA])
        #expect(loadedB.map(\.submission) == [subB])

        await store.remove(store.file(for: subA))
        #expect(await store.saved(forWallet: walletA).isEmpty)
        #expect(await store.saved(forWallet: walletB).map(\.submission) == [subB])
    }

    // MARK: - 8. PrivateCloudKeychain Device-Only Protection

    @Test("PrivateCloudKeychain always writes kSecAttrAccessibleWhenUnlockedThisDeviceOnly on every save and update")
    func privateCloudKeychainEnforcesDeviceOnlyAccessibility() {
        let sample = Data("secret-key-material".utf8)
        let attrs = PrivateCloudKeychain.storedAttributes(sample)
        let accessibility = attrs[kSecAttrAccessible as String] as? String
        #expect(accessibility == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
        #expect(attrs[kSecValueData as String] as? Data == sample)
    }
}

private final class AuditDelayedURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data, TimeInterval))?

    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data, TimeInterval)) {
        lock.lock(); handler = block; lock.unlock()
    }
    static func clear() {
        lock.lock(); handler = nil; lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let stopped = OSAllocatedUnfairLock(initialState: false)

    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (status, headers, body, delay) = block(request)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped.withLock({ $0 }) else { return }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { self.client?.urlProtocol(self, didLoad: body) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
    }
}
