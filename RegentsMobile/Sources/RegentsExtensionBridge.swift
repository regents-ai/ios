import ActivityKit
import Foundation

// MARK: - App Group Shared Container (Host App + WidgetKit + Share Extension)

enum RegentsAppGroup {
    static let identifier = "group.com.regentslabs.mobile"
    private static let widgetSnapshotFileName = "widget-snapshot.json"
    private static let inboxDirectoryName = "SharedInbox"

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var inboxDirectoryURL: URL? {
        guard let root = containerURL else { return nil }
        let dir = root.appending(path: inboxDirectoryName, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var widgetSnapshotURL: URL? {
        containerURL?.appending(path: widgetSnapshotFileName, directoryHint: .notDirectory)
    }
}

// MARK: - Widget & Control Center Snapshot

struct RegentsWidgetSnapshot: Codable, Sendable, Equatable {
    var updatedAt: Date
    var isSignedIn: Bool
    var hideBalances: Bool
    var smartAccountUSDC: String?
    var totalEcosystemUSDC: String?
    var waitingPaymentRequestCount: Int
    var latestRequestSummary: String?
    var inklingInstalled: Bool
    var inklingStatusLabel: String

    static let placeholder = RegentsWidgetSnapshot(
        updatedAt: Date(),
        isSignedIn: true,
        hideBalances: false,
        smartAccountUSDC: "1,248.50",
        totalEcosystemUSDC: "$1,904.00",
        waitingPaymentRequestCount: 1,
        latestRequestSummary: "Treasury Sentinel · $45.00",
        inklingInstalled: true,
        inklingStatusLabel: "On-Device Ready"
    )

    static let signedOut = RegentsWidgetSnapshot(
        updatedAt: Date(),
        isSignedIn: false,
        hideBalances: false,
        smartAccountUSDC: nil,
        totalEcosystemUSDC: nil,
        waitingPaymentRequestCount: 0,
        latestRequestSummary: nil,
        inklingInstalled: false,
        inklingStatusLabel: "Inkling 2 Mini"
    )

    static func save(_ snapshot: RegentsWidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let url = RegentsAppGroup.widgetSnapshotURL {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        UserDefaults(suiteName: RegentsAppGroup.identifier)?.set(data, forKey: "regents.widget.snapshot.v1")
    }

    static func load() -> RegentsWidgetSnapshot {
        if let url = RegentsAppGroup.widgetSnapshotURL,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(RegentsWidgetSnapshot.self, from: data)
        {
            return decoded
        }
        if let data = UserDefaults(suiteName: RegentsAppGroup.identifier)?.data(forKey: "regents.widget.snapshot.v1"),
           let decoded = try? JSONDecoder().decode(RegentsWidgetSnapshot.self, from: data)
        {
            return decoded
        }
        return .signedOut
    }
}

// MARK: - Share Extension -> Host App Private Inbox Payload

struct RegentsSharedInboxItem: Codable, Sendable, Identifiable, Equatable {
    enum AttachmentKind: String, Codable, Sendable {
        case image
        case pdf
        case file
    }

    let id: UUID
    let createdAt: Date
    let promptText: String
    let sharedText: String?
    let sharedURL: String?
    let attachmentFilename: String?
    let attachmentDisplayName: String?
    let attachmentKind: AttachmentKind?

    static func metadataURL(for id: UUID) -> URL? {
        RegentsAppGroup.inboxDirectoryURL?.appending(path: "\(id.uuidString).json")
    }

    static func attachmentURL(filename: String) -> URL? {
        guard !filename.contains("/"), !filename.contains("..") else { return nil }
        return RegentsAppGroup.inboxDirectoryURL?.appending(path: filename)
    }

    static func save(_ item: RegentsSharedInboxItem) throws {
        guard let url = metadataURL(for: item.id) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let data = try JSONEncoder().encode(item)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func load(id: UUID) -> RegentsSharedInboxItem? {
        guard let url = metadataURL(for: id),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(RegentsSharedInboxItem.self, from: data)
    }

    static func pendingIDs() -> [UUID] {
        guard let dir = RegentsAppGroup.inboxDirectoryURL,
              let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return entries
            .filter { $0.pathExtension == "json" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }

    static func remove(item: RegentsSharedInboxItem) {
        if let url = metadataURL(for: item.id) {
            try? FileManager.default.removeItem(at: url)
        }
        if let filename = item.attachmentFilename, let fileURL = attachmentURL(filename: filename) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }
}

// MARK: - Dynamic Island & Lock Screen Live Activity Attributes

struct RegentsLiveActivityAttributes: ActivityAttributes, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case modelDownload
        case rampSettlement
    }

    struct ContentState: Codable, Hashable, Sendable {
        let subtitle: String
        let progress: Double
        let metricText: String
        let badgeText: String
        let isComplete: Bool
        let isFailed: Bool
    }

    let kind: Kind
    let title: String
    let deepLinkURL: String
}
