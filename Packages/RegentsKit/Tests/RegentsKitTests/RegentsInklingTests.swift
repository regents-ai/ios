import CryptoKit
import Foundation
import RegentsCore
import RegentsInkling
import Testing

@Suite("RegentsInkling")
struct RegentsInklingTests {
    @Test("InklingHardwareGate enforces 8 GB RAM floor and scales cache budget cleanly")
    func hardwareGateBranches() {
        let sim = InklingHardwareGate.evaluate(isSimulator: true, hasMetal: true, physicalMemoryBytes: 32_000_000_000)
        #expect(sim.isSimulatorMock)
        #expect(!sim.canRunOnDevice)

        let noMetal = InklingHardwareGate.evaluate(isSimulator: false, hasMetal: false, physicalMemoryBytes: 16_000_000_000)
        #expect(!noMetal.canRunOnDevice)

        let sixGB = InklingHardwareGate.evaluate(isSimulator: false, hasMetal: true, physicalMemoryBytes: 6_000_000_000)
        #expect(!sixGB.canRunOnDevice)

        let eightGB = InklingHardwareGate.evaluate(isSimulator: false, hasMetal: true, physicalMemoryBytes: 8_000_000_000)
        #expect(eightGB.canRunOnDevice)
        if case .supported(_, let splitBytes, let mlxLimit) = eightGB {
            #expect(splitBytes == 96 * 1024 * 1024)
            #expect(mlxLimit == 32 * 1024 * 1024)
        } else {
            Issue.record("Expected supported status for 8 GB device")
        }

        let sixteenGB = InklingHardwareGate.evaluate(isSimulator: false, hasMetal: true, physicalMemoryBytes: 16_000_000_000)
        if case .supported(_, let splitBytes, let mlxLimit) = sixteenGB {
            #expect(splitBytes == 256 * 1024 * 1024)
            #expect(mlxLimit == 64 * 1024 * 1024)
        } else {
            Issue.record("Expected supported status for 16 GB device")
        }
    }

    @Test("InklingModelStorage blocks path traversal and excludes model dir from iCloud backup")
    func storageSecurityAndBackupExclusion() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-storage-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let storage = InklingModelStorage(baseDirectory: tmp)

        try storage.ensureModelDirectoryExcludedFromBackup()
        let resourceValues = try storage.modelDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == true)

        let safe = try storage.safeDestinationURL(for: "layers/layer_00_cold.bin")
        #expect(safe.path.hasPrefix(storage.modelDirectory.standardizedFileURL.path + "/"))

        for badPath in ["../escape.bin", "/etc/passwd", "a/../b", "foo\\bar", ""] {
            #expect(throws: InklingModelError.self) {
                _ = try storage.safeDestinationURL(for: badPath)
            }
        }
    }

    @Test("InklingModelStorage computes streaming SHA-256 and detects complete checkpoints")
    func streamingSHA256AndInstallInspection() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-sha-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let storage = InklingModelStorage(baseDirectory: tmp)
        try storage.ensureModelDirectoryExcludedFromBackup()

        #expect(storage.inspectInstalledState() == .notInstalled)

        // Write a multi-chunk payload and verify streaming SHA-256 matches CryptoKit one-shot hash.
        let payload = Data(repeating: 0x5A, count: 65_537)
        let probeFile = storage.modelDirectory.appending(path: "config.json")
        try payload.write(to: probeFile)

        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let actual = try InklingModelStorage.streamingSHA256Hex(of: probeFile, chunkSize: 8_192)
        #expect(actual == expected)

        // Partial checkpoint reports paused.
        if case .paused(let downloaded, _) = storage.inspectInstalledState() {
            #expect(downloaded == Int64(payload.count))
        } else {
            Issue.record("Expected .paused state when only 1 required file exists")
        }

        // Populate all required checkpoint files -> .installed.
        for file in storage.spec.requiredFiles {
            let dst = try storage.safeDestinationURL(for: file)
            try Data("{}".utf8).write(to: dst)
        }
        #expect(storage.inspectInstalledState().isInstalled)

        try storage.deleteInstalledFiles()
        #expect(storage.inspectInstalledState() == .notInstalled)
    }

    @Test("InklingModelManager downloads multiple shards in parallel via URLSessionDownloadTask and verifies SHA-256")
    func parallelNativeDownloadAndVerification() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-dl-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let spec = InklingCheckpointSpec(
            repoID: "test/inkling-mini",
            localFolderName: "inkling-mini-test",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["config.json", "shard_0.bin"]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)

        let files: [String: Data] = [
            "config.json": Data(#"{"model_type":"inkling"}"#.utf8),
            "shard_0.bin": Data(repeating: 0xAB, count: 128 * 1024),
            "shard_1.bin": Data(repeating: 0xCD, count: 64 * 1024),
            "shard_2.bin": Data(repeating: 0xEF, count: 32 * 1024),
        ]
        let manifestEntries: [[String: Any]] = files.map { path, data in
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return [
                "type": "file",
                "path": path,
                "size": data.count,
                "lfs": ["oid": sha, "size": data.count],
            ]
        }
        let manifestData = try JSONSerialization.data(withJSONObject: manifestEntries)

        MockHFURLProtocol.register { request in
            let url = request.url!
            if url.path.contains("/tree/main") {
                return (200, manifestData)
            }
            let fileName = url.lastPathComponent
            if let body = files[fileName] {
                return (200, body)
            }
            return (404, Data())
        }
        defer { MockHFURLProtocol.clear() }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHFURLProtocol.self]
        let session = URLSession(configuration: config)
        let manager = InklingModelManager(storage: storage, session: session)

        await manager.startDownload()
        var finalState: InklingModelInstallState = .notInstalled
        for await state in await manager.stateStream() {
            if case .installed = state {
                finalState = state
                break
            }
            if case .failed(let msg) = state {
                Issue.record("Unexpected download failure: \(msg)")
                break
            }
        }

        let expectedTotal = files.values.reduce(Int64(0)) { $0 + Int64($1.count) }
        #expect(finalState == .installed(totalBytes: expectedTotal, fileCount: files.count))
        #expect(!FileManager.default.fileExists(atPath: storage.inProgressMarkerURL.path))
    }

    @Test("InklingCheckpointSpec pins immutable HF SHA, verifies non-LFS JSON files, and enforces localOnly block")
    func pinnedRevisionJSONVerificationAndLocalOnlyBlock() async throws {
        // 1. Default checkpoint spec pins a 40-char hex immutable commit SHA (never mutable "main")
        let rev = InklingCheckpointSpec.inkling2Mini.revision
        #expect(rev.count == 40)
        #expect(rev != "main")
        #expect(InklingCheckpointSpec.inkling2Mini.treeAPIURL.absoluteString.contains("/tree/\(rev)"))

        // 2. Non-LFS JSON file verification checks both Git blob SHA-1 and valid JSON
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-json-verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let jsonData = Data(#"{"hidden_size":2048}"#.utf8)
        let jsonURL = tmp.appending(path: "config.json")
        try jsonData.write(to: jsonURL)
        let blobSHA1 = try InklingModelStorage.streamingGitBlobSHA1Hex(of: jsonURL)
        let validEntry = HuggingFaceTreeEntry(type: "file", path: "config.json", oid: blobSHA1, size: Int64(jsonData.count), lfs: nil)
        try InklingModelStorage.verifyDownloadedFile(at: jsonURL, entry: validEntry)

        let wrongBlobEntry = HuggingFaceTreeEntry(type: "file", path: "config.json", oid: String(repeating: "0", count: 40), size: Int64(jsonData.count), lfs: nil)
        #expect(throws: InklingModelError.self) {
            try InklingModelStorage.verifyDownloadedFile(at: jsonURL, entry: wrongBlobEntry)
        }

        let badJSONData = Data("{not valid json".utf8)
        let badJSONURL = tmp.appending(path: "bad.json")
        try badJSONData.write(to: badJSONURL)
        let badBlobSHA1 = try InklingModelStorage.streamingGitBlobSHA1Hex(of: badJSONURL)
        let badJSONEntry = HuggingFaceTreeEntry(type: "file", path: "bad.json", oid: badBlobSHA1, size: Int64(badJSONData.count), lfs: nil)
        #expect(throws: InklingModelError.invalidJSON(file: "bad.json")) {
            try InklingModelStorage.verifyDownloadedFile(at: badJSONURL, entry: badJSONEntry)
        }

        // 3. localOnly policy blocks downloads and manifest fetches
        let storage = InklingModelStorage(baseDirectory: tmp)
        let config = URLSessionConfiguration.ephemeral
        let manager = InklingModelManager(storage: storage, session: URLSession(configuration: config))
        await manager.setAllowedConnections(.localOnly)
        await manager.startDownload()
        if case .failed(let msg) = await manager.currentState() {
            #expect(msg.contains("On this iPhone only"))
        } else {
            Issue.record("Expected .failed state when localOnly blocks download")
        }
        await #expect(throws: InklingModelError.localOnlyBlocked) {
            _ = try await manager.fetchManifest()
        }
    }
}

private final class MockHFURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, Data))?

    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        lock.lock()
        handler = block
        lock.unlock()
    }

    static func clear() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let block = Self.handler
        Self.lock.unlock()
        guard let block, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (status, body) = block(request)
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(body.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
