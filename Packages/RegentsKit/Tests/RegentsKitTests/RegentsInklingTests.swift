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
}
