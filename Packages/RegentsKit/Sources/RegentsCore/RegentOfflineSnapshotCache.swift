import Foundation

/// Envelope persisted by `RegentDiskSnapshotStore` for instant cold-start hydration
/// and read-only Airplane Mode continuity. Never store credentials, tokens, or keys here.
public struct RegentCachedSnapshot<Payload: Codable & Sendable>: Codable, Sendable {
    public let schemaVersion: Int
    public let savedAt: Date
    public let ownerKey: String?
    public let payload: Payload

    public init(schemaVersion: Int = 1, savedAt: Date = Date(), ownerKey: String? = nil, payload: Payload) {
        self.schemaVersion = schemaVersion
        self.savedAt = savedAt
        self.ownerKey = ownerKey
        self.payload = payload
    }

    public func isFresh(maxAge: TimeInterval, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(savedAt)
        return age >= -60 && age < maxAge
    }
}

/// Thread-safe, atomic, backup-excluded disk cache with iOS `completeFileProtection`
/// for non-secret stale-while-revalidate UI snapshots.
public struct RegentDiskSnapshotStore<Payload: Codable & Sendable>: Sendable {
    public let fileURL: URL
    public let schemaVersion: Int

    public init(fileURL: URL, schemaVersion: Int = 1) {
        self.fileURL = fileURL
        self.schemaVersion = schemaVersion
    }

    public static func defaultCacheURL(filename: String) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "RegentsOfflineCache", directoryHint: .isDirectory)
            .appending(path: filename)
    }

    public func load(expectedOwnerKey: String? = nil) -> RegentCachedSnapshot<Payload>? {
        guard let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let envelope = try? RegentsJSON.decode(RegentCachedSnapshot<Payload>.self, from: data),
              envelope.schemaVersion == schemaVersion else {
            return nil
        }
        if let expectedOwnerKey, envelope.ownerKey != expectedOwnerKey {
            return nil
        }
        return envelope
    }

    @discardableResult
    public func save(_ payload: Payload, ownerKey: String? = nil, savedAt: Date = Date()) throws -> RegentCachedSnapshot<Payload> {
        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try markExcludedFromBackup(directory)

        let envelope = RegentCachedSnapshot(
            schemaVersion: schemaVersion,
            savedAt: savedAt,
            ownerKey: ownerKey,
            payload: payload
        )
        let data = try RegentsJSON.encode(envelope)
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: fileURL, options: [.atomic])
        #endif
        try markExcludedFromBackup(fileURL)
        return envelope
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func markExcludedFromBackup(_ url: URL) throws {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }
}
