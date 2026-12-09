import Foundation
import MetricKit
import Observation
import RegentsCore

/// The small, user-visible portion of an iOS memory diagnostic retained on this device.
struct MemoryTermination: Codable, Hashable {
    let start: Date
    let end: Date
    let appVersion: String
    let appBuild: String
    let systemVersion: String
    let deviceModel: String
    let bundleIdentifier: String

    var shareText: String {
        """
        iOS memory-limit termination
        Report interval: \(start.ISO8601Format()) – \(end.ISO8601Format())
        App: \(bundleIdentifier) \(appVersion) (\(appBuild))
        Device: \(deviceModel), iOS \(systemVersion)
        """
    }
}

@MainActor
@Observable
final class MemoryTerminationHistory {
    private let fileURL: URL
    private(set) var reports: [MemoryTermination] = []
    private(set) var storageError: String?
    @ObservationIgnored private var hasHydrated = false
    @ObservationIgnored private var pendingIO: Task<Void, Never>?

    init(fileURL: URL = URL.applicationSupportDirectory
        .appending(path: "MemoryDiagnostics/history.json")) {
        self.fileURL = fileURL
    }

    func hydrate() async {
        guard !hasHydrated else { return }
        hasHydrated = true
        let previous = pendingIO
        let url = fileURL
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                let loaded = try await Self.loadOffMain(from: url)
                self.reports = Self.mergedRecent(existing: self.reports, incoming: loaded)
                self.storageError = nil
            } catch {
                self.storageError = "Saved reports could not be read."
            }
        }
        pendingIO = task
        await task.value
    }

    private static func mergedRecent(existing: [MemoryTermination], incoming: [MemoryTermination]) -> [MemoryTermination] {
        var unique = Set(existing)
        for item in incoming {
            unique.insert(item)
        }
        return Array(unique.sorted { $0.end > $1.end }.prefix(10))
    }

    @concurrent
    private static func loadOffMain(from url: URL) async throws -> [MemoryTermination] {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.readToEnd() ?? Data()
            guard !data.isEmpty else { return [] }
            return try RegentsJSON.decode([MemoryTermination].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileReadNoSuchFile.rawValue {
            return []
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return []
        }
    }

    @concurrent
    private static func saveOffMain(_ recent: [MemoryTermination], to fileURL: URL) async throws {
        var folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try RegentsJSON.encode(recent).write(
            to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    @available(iOS 27, *)
    func collect() async {
        let manager = MetricManager()
        defer { withExtendedLifetime(manager) {} }
        for await report in manager.diagnosticReports {
            receive(report)
        }
    }

    @available(iOS 27, *)
    func receive(_ report: DiagnosticReport) {
        guard case .memoryException = report.result else { return }
        let details = report.environment
        let entry = MemoryTermination(
            start: report.timeRange.start, end: report.timeRange.end,
            appVersion: details.applicationVersion, appBuild: details.applicationBuildVersion,
            systemVersion: details.osVersion.number, deviceModel: details.deviceType,
            bundleIdentifier: details.bundleIdentifier
        )
        let url = fileURL
        let previous = pendingIO
        pendingIO = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                let saved = try await Self.loadOffMain(from: url)
                let recent = Self.mergedRecent(existing: saved, incoming: self.reports + [entry])
                if saved != recent {
                    try await Self.saveOffMain(recent, to: url)
                }
                self.reports = recent
                self.storageError = nil
            } catch {
                self.storageError = "The latest report could not be saved on this device."
            }
        }
    }
}
