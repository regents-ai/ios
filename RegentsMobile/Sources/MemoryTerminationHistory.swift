import Foundation
import MetricKit
import Observation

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

    init(fileURL: URL = URL.applicationSupportDirectory
        .appending(path: "MemoryDiagnostics/history.json")) {
        self.fileURL = fileURL
    }

    func hydrate() async {
        guard !hasHydrated else { return }
        hasHydrated = true
        let url = fileURL
        do {
            let loaded = try await Self.loadOffMain(from: url)
            if reports.isEmpty {
                reports = loaded
            }
            storageError = nil
        } catch {
            storageError = "Saved reports could not be read."
        }
    }

    @concurrent
    private static func loadOffMain(from url: URL) async throws -> [MemoryTermination] {
        do {
            return try JSONDecoder().decode([MemoryTermination].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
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
        do {
            let saved = try load()
            if saved.contains(entry) {
                reports = saved
                storageError = nil
                return
            }
            let recent = Array((saved + [entry]).sorted { $0.end > $1.end }.prefix(10))
            var folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(recent).write(
                to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            reports = recent
            storageError = nil
        } catch {
            storageError = "The latest report could not be saved on this device."
        }
    }

    private func load() throws -> [MemoryTermination] {
        do {
            return try JSONDecoder().decode([MemoryTermination].self, from: Data(contentsOf: fileURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }
}
