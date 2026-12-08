import CryptoKit
import Foundation
import os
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

    @Test("InklingParallelDownloadPlan splits files evenly across 4 segments with zero gaps and validates atomic .part.json resume state")
    func parallelRangeSegmentPlanningAndCheckpointing() throws {
        // Eligibility threshold: >= 64 MiB default
        #expect(!InklingParallelDownloadPlan.isEligibleWeightFile(path: "head_packed.safetensors", byteCount: 64 * 1024 * 1024 - 1))
        #expect(InklingParallelDownloadPlan.isEligibleWeightFile(path: "head_packed.safetensors", byteCount: 64 * 1024 * 1024))
        #expect(InklingParallelDownloadPlan.isEligibleWeightFile(path: "model.gguf", byteCount: 100 * 1024 * 1024))

        // Odd byte size splits across 4 contiguous non-overlapping segments covering [0, total-1]
        let totalBytes: Int64 = 100_003
        var plan = InklingParallelDownloadPlan.makePlan(
            filePath: "weights/shard_0.safetensors",
            totalBytes: totalBytes,
            expectedSHA256: "deadbeef",
            segmentCount: 4
        )
        #expect(plan.segments.count == 4)
        #expect(plan.segments[0].startByte == 0 && plan.segments[0].endByte == 25_000)
        #expect(plan.segments[1].startByte == 25_001 && plan.segments[1].endByte == 50_001)
        #expect(plan.segments[2].startByte == 50_002 && plan.segments[2].endByte == 75_002)
        #expect(plan.segments[3].startByte == 75_003 && plan.segments[3].endByte == 100_002)
        #expect(plan.segments.reduce(Int64(0)) { $0 + $1.totalBytes } == totalBytes)
        #expect(!plan.isComplete)

        // Atomic .part.json write & compatible reload
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-plan-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let partURL = tmp.appending(path: "shard_0.safetensors.part")
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)
        #expect(sidecarURL.lastPathComponent == "shard_0.safetensors.part.json")

        plan.segments[0].completedBytes = plan.segments[0].totalBytes
        plan.segments[1].completedBytes = 10_000
        try plan.writeAtomically(to: sidecarURL)

        let loaded = try #require(InklingParallelDownloadPlan.loadCompatible(
            from: sidecarURL,
            filePath: "weights/shard_0.safetensors",
            totalBytes: totalBytes,
            expectedSHA256: "deadbeef"
        ))
        #expect(loaded == plan)
        #expect(loaded.segments[0].isComplete)
        #expect(loaded.segments[1].nextByteOffset == 35_001)
        #expect(loaded.totalCompletedBytes == plan.segments[0].totalBytes + 10_000)

        // Mismatched SHA or total size rejects stale sidecar
        #expect(InklingParallelDownloadPlan.loadCompatible(
            from: sidecarURL,
            filePath: "weights/shard_0.safetensors",
            totalBytes: totalBytes,
            expectedSHA256: "different-sha"
        ) == nil)
        #expect(InklingParallelDownloadPlan.loadCompatible(
            from: sidecarURL,
            filePath: "weights/shard_0.safetensors",
            totalBytes: totalBytes + 1,
            expectedSHA256: "deadbeef"
        ) == nil)

        // Corrupt out-of-bounds completedBytes rejects sidecar
        var badPlan = plan
        badPlan.segments[2].completedBytes = badPlan.segments[2].totalBytes + 5
        try badPlan.writeAtomically(to: sidecarURL)
        #expect(InklingParallelDownloadPlan.loadCompatible(
            from: sidecarURL,
            filePath: "weights/shard_0.safetensors",
            totalBytes: totalBytes,
            expectedSHA256: "deadbeef"
        ) == nil)
    }

    @Test("InklingParallelRangeDownloader strictly enforces HTTP 206 Content-Range and fails closed on HTTP 200")
    func rangeResponseValidationAndFailClosed200() async throws {
        // Valid 206 Content-Range passes
        let parsed = try InklingParallelRangeDownloader.validateRangeResponse(
            statusCode: 206,
            contentRangeHeader: "bytes 100-199/400",
            expectedStart: 100,
            expectedEnd: 199,
            expectedTotal: 400,
            filePath: "model.safetensors"
        )
        #expect(parsed == InklingContentRange(start: 100, end: 199, total: 400))

        // HTTP 200 (proxy stripped Range header) MUST fail closed
        #expect(throws: InklingModelError.rangeResponseUnsupported(file: "model.safetensors", statusCode: 200)) {
            _ = try InklingParallelRangeDownloader.validateRangeResponse(
                statusCode: 200,
                contentRangeHeader: nil,
                expectedStart: 0,
                expectedEnd: 99,
                expectedTotal: 400,
                filePath: "model.safetensors"
            )
        }

        // Mismatched start/end/total or missing Content-Range MUST fail closed
        for badHeader in [nil, "", "bytes 0-98/400", "bytes 1-99/400", "bytes 0-99/401", "bytes */400", "items 0-99/400"] as [String?] {
            #expect(throws: InklingModelError.self) {
                _ = try InklingParallelRangeDownloader.validateRangeResponse(
                    statusCode: 206,
                    contentRangeHeader: badHeader,
                    expectedStart: 0,
                    expectedEnd: 99,
                    expectedTotal: 400,
                    filePath: "model.safetensors"
                )
            }
        }

        // End-to-end live download against a server returning 200 instead of 206 MUST fail closed
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-200-fail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let entry = HuggingFaceTreeEntry(type: "file", path: "badproxy.safetensors", size: Int64(payload.count), lfs: .init(oid: sha, size: Int64(payload.count)))
        let partURL = tmp.appending(path: "badproxy.safetensors.part")
        let url = URL(string: "https://mock-200.local/badproxy.safetensors")!

        Mock200StripURLProtocol.register { _ in (200, ["Content-Length": "\(payload.count)"], payload) }
        defer { Mock200StripURLProtocol.clear() }

        let factory: @Sendable () -> URLSession = {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [Mock200StripURLProtocol.self]
            return URLSession(configuration: cfg)
        }

        await #expect(throws: InklingModelError.rangeResponseUnsupported(file: "badproxy.safetensors", statusCode: 200)) {
            try await InklingParallelRangeDownloader.download(
                url: url,
                entry: entry,
                partURL: partURL,
                totalBytes: Int64(payload.count),
                segmentCount: 4,
                sessionFactory: factory
            )
        }
    }

    @Test("InklingParallelRangeDownloader assembles 4 parallel HTTP 206 segments across separate sessions and resumes from .part.json")
    func fourWayParallelDownloadAndResumeFromCheckpoint() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-4way-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let spec = InklingCheckpointSpec(
            repoID: "test/inkling-4way",
            revision: InklingCheckpointSpec.pinnedInkling2MiniRevision,
            localFolderName: "inkling-4way-test",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["weights.safetensors"]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()

        // Distinct deterministic byte pattern so any offset/overlap bug fails SHA-256 immediately
        let totalSize = 65_539
        let weightData: Data = {
            var buf = Data(count: totalSize)
            buf.withUnsafeMutableBytes { ptr in
                let bytes = ptr.bindMemory(to: UInt8.self)
                for i in 0 ..< totalSize {
                    bytes[i] = UInt8((i &* 31 &+ 17) & 0xFF)
                }
            }
            return buf
        }()
        let weightSHA = SHA256.hash(data: weightData).map { String(format: "%02x", $0) }.joined()
        let entry = HuggingFaceTreeEntry(
            type: "file",
            path: "weights.safetensors",
            size: Int64(totalSize),
            lfs: .init(oid: weightSHA, size: Int64(totalSize))
        )
        let manifestData = try RegentsJSON.encode([entry])

        let recordedRanges = OSAllocatedUnfairLock(initialState: [String]())
        let sessionCount = OSAllocatedUnfairLock(initialState: 0)

        MockRangeURLProtocol.register { request in
            let url = request.url!
            if url.path.contains("/tree/") {
                return (200, ["Content-Length": "\(manifestData.count)"], manifestData)
            }
            if request.httpMethod == "HEAD" {
                return (200, ["Accept-Ranges": "bytes", "Content-Length": "\(weightData.count)"], Data())
            }
            if let rangeHeader = request.value(forHTTPHeaderField: "Range"), rangeHeader.hasPrefix("bytes=") {
                recordedRanges.withLock { $0.append(rangeHeader) }
                let spec = rangeHeader.dropFirst(6).split(separator: "-")
                let start = Int(spec[0])!
                let end = Int(spec[1])!
                let slice = weightData.subdata(in: start ..< (end + 1))
                return (206, [
                    "Content-Range": "bytes \(start)-\(end)/\(weightData.count)",
                    "Content-Length": "\(slice.count)",
                    "Accept-Ranges": "bytes",
                ], slice)
            }
            return (200, ["Content-Length": "\(weightData.count)"], weightData)
        }
        defer { MockRangeURLProtocol.clear() }

        let baseCfg = URLSessionConfiguration.ephemeral
        baseCfg.protocolClasses = [MockRangeURLProtocol.self]
        let baseSession = URLSession(configuration: baseCfg)

        let segFactory: @Sendable () -> URLSession = {
            sessionCount.withLock { $0 += 1 }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [MockRangeURLProtocol.self]
            cfg.httpMaximumConnectionsPerHost = 1
            return URLSession(configuration: cfg)
        }

        // Pre-seed a partial .part + .part.json checkpoint where segment 0 is already complete
        // and segment 1 is half complete, verifying resume only downloads remaining byte ranges!
        let destination = try storage.safeDestinationURL(for: "weights.safetensors")
        let partURL = destination.appendingPathExtension("part")
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)

        var seededPlan = InklingParallelDownloadPlan.makePlan(
            filePath: "weights.safetensors",
            totalBytes: Int64(totalSize),
            expectedSHA256: weightSHA,
            segmentCount: 4
        )
        var partialFile = Data(repeating: 0, count: totalSize)
        let seg0End = Int(seededPlan.segments[0].endByte)
        partialFile.replaceSubrange(0 ... seg0End, with: weightData[0 ... seg0End])
        seededPlan.segments[0].completedBytes = seededPlan.segments[0].totalBytes

        let seg1Start = Int(seededPlan.segments[1].startByte)
        let seg1Half = Int(seededPlan.segments[1].totalBytes / 2)
        partialFile.replaceSubrange(seg1Start ..< (seg1Start + seg1Half), with: weightData[seg1Start ..< (seg1Start + seg1Half)])
        seededPlan.segments[1].completedBytes = Int64(seg1Half)

        try partialFile.write(to: partURL)
        try seededPlan.writeAtomically(to: sidecarURL)

        // Inspecting disk state ignores .part and .part.json
        #expect(storage.inspectInstalledState() == .notInstalled)

        let manager = InklingModelManager(
            storage: storage,
            session: baseSession,
            parallelRangeThresholdBytes: 16_384,
            parallelSegmentCount: 4,
            isParallelRangeNetworkEligible: { true },
            segmentSessionFactory: segFactory
        )

        await manager.startDownload()
        var finalState: InklingModelInstallState = .notInstalled
        for await state in await manager.stateStream() {
            if case .installed = state { finalState = state; break }
            if case .failed(let msg) = state { Issue.record("Unexpected 4-way download failure: \(msg)"); break }
        }

        #expect(finalState == .installed(totalBytes: Int64(totalSize), fileCount: 1))
        #expect(!FileManager.default.fileExists(atPath: partURL.path))
        #expect(!FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(try Data(contentsOf: destination) == weightData)

        // Segment 0 was already complete -> exactly 3 separate URLSessions & 3 Range requests (seg 1 tail, seg 2, seg 3)
        #expect(sessionCount.withLock { $0 } == 3)
        let ranges = Set(recordedRanges.withLock { $0 })
        #expect(ranges.count == 3)
        #expect(ranges.contains("bytes=\(seg1Start + seg1Half)-\(seededPlan.segments[1].endByte)"))
        #expect(ranges.contains("bytes=\(seededPlan.segments[2].startByte)-\(seededPlan.segments[2].endByte)"))
        #expect(ranges.contains("bytes=\(seededPlan.segments[3].startByte)-\(seededPlan.segments[3].endByte)"))
    }

    @Test("Wait for Wi-Fi starts zero downloads and preserves paused parallel .part and .part.json checkpoint intact")
    func waitForWiFiPreservesPausedParallelCheckpointWithZeroDownloads() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-wait-wifi-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let spec = InklingCheckpointSpec(
            repoID: "test/inkling-wait-wifi",
            revision: InklingCheckpointSpec.pinnedInkling2MiniRevision,
            localFolderName: "inkling-wait-wifi",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["tiny.safetensors"]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()

        let totalSize = 32_768
        let payload = Data((0 ..< totalSize).map { UInt8(($0 &* 13 &+ 7) & 0xFF) })
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let destination = try storage.safeDestinationURL(for: "tiny.safetensors")
        let partURL = destination.appendingPathExtension("part")
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)

        var seededPlan = InklingParallelDownloadPlan.makePlan(
            filePath: "tiny.safetensors",
            totalBytes: Int64(totalSize),
            expectedSHA256: sha,
            segmentCount: 4
        )
        var partialFile = Data(repeating: 0, count: totalSize)
        let seg0End = Int(seededPlan.segments[0].endByte)
        partialFile.replaceSubrange(0 ... seg0End, with: payload[0 ... seg0End])
        seededPlan.segments[0].completedBytes = seededPlan.segments[0].totalBytes
        try partialFile.write(to: partURL)
        try seededPlan.writeAtomically(to: sidecarURL)
        let originalPart = try Data(contentsOf: partURL)
        let originalSidecar = try Data(contentsOf: sidecarURL)

        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        MockWaitWiFiURLProtocol.register { _ in
            requestCount.withLock { $0 += 1 }
            return (200, [:], Data())
        }
        defer { MockWaitWiFiURLProtocol.clear() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockWaitWiFiURLProtocol.self]
        let session = URLSession(configuration: cfg)

        let cellularPosture = RegentNetworkPosture(isOnline: true, isExpensive: true, isConstrained: false)
        let manager = InklingModelManager(
            storage: storage,
            session: session,
            parallelRangeThresholdBytes: 16_384,
            parallelSegmentCount: 4,
            networkPostureProvider: { cellularPosture }
        )

        // 1. User chooses "Wait for Wi-Fi" -> zero network requests, checkpoint intact, paused state reflects saved bytes.
        await manager.waitForWiFi()
        #expect(requestCount.withLock { $0 } == 0)
        #expect(FileManager.default.fileExists(atPath: partURL.path))
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(try Data(contentsOf: partURL) == originalPart)
        #expect(try Data(contentsOf: sidecarURL) == originalSidecar)
        if case .paused(let savedBytes, _) = await manager.currentState() {
            #expect(savedBytes == seededPlan.totalCompletedBytes)
        } else {
            Issue.record("Expected .paused state preserving saved parallel bytes under Wait for Wi-Fi")
        }

        // 2. Calling default startDownload() (.wifiOnly) on cellular MUST still issue zero requests and keep checkpoint intact.
        await manager.startDownload()
        try await Task.sleep(for: .milliseconds(50))
        #expect(requestCount.withLock { $0 } == 0)
        #expect(FileManager.default.fileExists(atPath: partURL.path))
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(try Data(contentsOf: partURL) == originalPart)
        #expect(try Data(contentsOf: sidecarURL) == originalSidecar)
        if case .paused(let savedBytes, _) = await manager.currentState() {
            #expect(savedBytes == seededPlan.totalCompletedBytes)
        } else {
            Issue.record("Expected .paused state after default wifiOnly startDownload on cellular")
        }
    }

    @Test("Transient HEAD probe failure preserves paused parallel checkpoint without falling back to metered single-stream download")
    func transientProbeFailurePreservesParallelCheckpoint() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-probe-err-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let spec = InklingCheckpointSpec(
            repoID: "test/inkling-probe-err",
            revision: InklingCheckpointSpec.pinnedInkling2MiniRevision,
            localFolderName: "inkling-probe-err",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["tiny.safetensors"]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()

        let totalSize = 32_768
        let payload = Data((0 ..< totalSize).map { UInt8(($0 &* 29 &+ 3) & 0xFF) })
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let entry = HuggingFaceTreeEntry(
            type: "file", path: "tiny.safetensors", size: Int64(totalSize),
            lfs: .init(oid: sha, size: Int64(totalSize))
        )
        let manifestData = try RegentsJSON.encode([entry])

        let destination = try storage.safeDestinationURL(for: "tiny.safetensors")
        let partURL = destination.appendingPathExtension("part")
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)

        var seededPlan = InklingParallelDownloadPlan.makePlan(
            filePath: "tiny.safetensors",
            totalBytes: Int64(totalSize),
            expectedSHA256: sha,
            segmentCount: 4
        )
        var partialFile = Data(repeating: 0, count: totalSize)
        let seg0End = Int(seededPlan.segments[0].endByte)
        partialFile.replaceSubrange(0 ... seg0End, with: payload[0 ... seg0End])
        seededPlan.segments[0].completedBytes = seededPlan.segments[0].totalBytes
        try partialFile.write(to: partURL)
        try seededPlan.writeAtomically(to: sidecarURL)
        let originalSidecar = try Data(contentsOf: sidecarURL)

        let getDownloadRequests = OSAllocatedUnfairLock(initialState: 0)
        MockTransientProbeURLProtocol.register { request in
            let url = request.url!
            if url.path.contains("/tree/") {
                return (200, ["Content-Length": "\(manifestData.count)"], manifestData)
            }
            if request.httpMethod == "HEAD" {
                return (503, [:], Data())
            }
            getDownloadRequests.withLock { $0 += 1 }
            return (200, ["Content-Length": "\(payload.count)"], payload)
        }
        defer { MockTransientProbeURLProtocol.clear() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockTransientProbeURLProtocol.self]
        let session = URLSession(configuration: cfg)

        let manager = InklingModelManager(
            storage: storage,
            session: session,
            parallelRangeThresholdBytes: 16_384,
            parallelSegmentCount: 4,
            networkPostureProvider: { .onlineWiFi }
        )

        await manager.startDownload(networkPolicy: .wifiOnly)
        var ended = false
        for await state in await manager.stateStream() {
            if case .failed = state { ended = true; break }
            if case .installed = state { Issue.record("Should not have fallen back to full single-stream GET on transient 503 HEAD"); break }
        }
        #expect(ended)
        #expect(getDownloadRequests.withLock { $0 } == 0)
        #expect(FileManager.default.fileExists(atPath: partURL.path))
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        #expect(try Data(contentsOf: sidecarURL) == originalSidecar)
    }
}

private final class MockWaitWiFiURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) { lock.lock(); handler = block; lock.unlock() }
    static func clear() { lock.lock(); handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let (status, headers, body) = block(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class MockTransientProbeURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) { lock.lock(); handler = block; lock.unlock() }
    static func clear() { lock.lock(); handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let (status, headers, body) = block(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class Mock200StripURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) { lock.lock(); handler = block; lock.unlock() }
    static func clear() { lock.lock(); handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let (status, headers, body) = block(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class MockRangeURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) { lock.lock(); handler = block; lock.unlock() }
    static func clear() { lock.lock(); handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let (status, headers, body) = block(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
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
