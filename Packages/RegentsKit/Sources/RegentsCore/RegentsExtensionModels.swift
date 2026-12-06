import Foundation

// MARK: - App Group Shared Container (Host App + WidgetKit + Share Extension)

public enum RegentsAppGroup {
    public static let identifier = "group.com.regentslabs.mobile"
    private static let widgetSnapshotFileName = "widget-snapshot.json"
    private static let inboxDirectoryName = "SharedInbox"

    public static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    public static func inboxDirectoryURL(base: URL? = nil) -> URL? {
        guard let root = base ?? containerURL else { return nil }
        let dir = root.appending(path: inboxDirectoryName, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func widgetSnapshotURL(base: URL? = nil) -> URL? {
        (base ?? containerURL)?.appending(path: widgetSnapshotFileName, directoryHint: .notDirectory)
    }
}

// MARK: - Widget & Control Center Snapshot

public struct RegentsWidgetSnapshot: Codable, Sendable, Equatable {
    public var updatedAt: Date
    public var isSignedIn: Bool
    public var hideBalances: Bool
    public var smartAccountUSDC: String?
    public var totalEcosystemUSDC: String?
    public var waitingPaymentRequestCount: Int
    public var latestRequestSummary: String?
    public var inklingInstalled: Bool
    public var inklingStatusLabel: String

    public init(
        updatedAt: Date,
        isSignedIn: Bool,
        hideBalances: Bool,
        smartAccountUSDC: String?,
        totalEcosystemUSDC: String?,
        waitingPaymentRequestCount: Int,
        latestRequestSummary: String?,
        inklingInstalled: Bool,
        inklingStatusLabel: String
    ) {
        self.updatedAt = updatedAt
        self.isSignedIn = isSignedIn
        self.hideBalances = hideBalances
        self.smartAccountUSDC = smartAccountUSDC
        self.totalEcosystemUSDC = totalEcosystemUSDC
        self.waitingPaymentRequestCount = waitingPaymentRequestCount
        self.latestRequestSummary = latestRequestSummary
        self.inklingInstalled = inklingInstalled
        self.inklingStatusLabel = inklingStatusLabel
    }

    public static let placeholder = RegentsWidgetSnapshot(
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

    public static let signedOut = RegentsWidgetSnapshot(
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

    public var displayBalanceText: String {
        guard isSignedIn else { return "Sign in" }
        if hideBalances { return "••••" }
        return smartAccountUSDC.map { "$\($0)" } ?? "$0.00"
    }

    public var displayTotalLine: String? {
        guard isSignedIn, let totalEcosystemUSDC else { return nil }
        return hideBalances ? "Total (with Agents): ••••" : "Total (with Agents): \(totalEcosystemUSDC)"
    }

    public var primaryDeepLinkURL: URL {
        URL(string: waitingPaymentRequestCount > 0 ? "regentsmobile://requests" : "regentsmobile://wallet")!
    }

    public static func save(_ snapshot: RegentsWidgetSnapshot, in base: URL? = nil) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let url = RegentsAppGroup.widgetSnapshotURL(base: base) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        if base == nil {
            UserDefaults(suiteName: RegentsAppGroup.identifier)?.set(data, forKey: "regents.widget.snapshot.v1")
        }
    }

    public static func load(in base: URL? = nil) -> RegentsWidgetSnapshot {
        if let url = RegentsAppGroup.widgetSnapshotURL(base: base),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(RegentsWidgetSnapshot.self, from: data)
        {
            return decoded
        }
        if base == nil,
           let data = UserDefaults(suiteName: RegentsAppGroup.identifier)?.data(forKey: "regents.widget.snapshot.v1"),
           let decoded = try? JSONDecoder().decode(RegentsWidgetSnapshot.self, from: data)
        {
            return decoded
        }
        return .signedOut
    }
}

// MARK: - Share Extension -> Host App Private Inbox Payload

public struct RegentsSharedInboxItem: Codable, Sendable, Identifiable, Equatable {
    public enum AttachmentKind: String, Codable, Sendable {
        case image
        case pdf
        case file
    }

    public let id: UUID
    public let createdAt: Date
    public let promptText: String
    public let sharedText: String?
    public let sharedURL: String?
    public let attachmentFilename: String?
    public let attachmentDisplayName: String?
    public let attachmentKind: AttachmentKind?

    public init(
        id: UUID,
        createdAt: Date,
        promptText: String,
        sharedText: String?,
        sharedURL: String?,
        attachmentFilename: String?,
        attachmentDisplayName: String?,
        attachmentKind: AttachmentKind?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.promptText = promptText
        self.sharedText = sharedText
        self.sharedURL = sharedURL
        self.attachmentFilename = attachmentFilename
        self.attachmentDisplayName = attachmentDisplayName
        self.attachmentKind = attachmentKind
    }

    public static func metadataURL(for id: UUID, in base: URL? = nil) -> URL? {
        RegentsAppGroup.inboxDirectoryURL(base: base)?.appending(path: "\(id.uuidString).json")
    }

    /// Resolves a single-segment filename strictly inside `SharedInbox/`, rejecting any path traversal or hidden file.
    public static func attachmentURL(filename: String, in base: URL? = nil) -> URL? {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("."),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..")
        else { return nil }
        return RegentsAppGroup.inboxDirectoryURL(base: base)?.appending(path: trimmed)
    }

    public static func save(_ item: RegentsSharedInboxItem, in base: URL? = nil) throws {
        guard let url = metadataURL(for: item.id, in: base) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let data = try JSONEncoder().encode(item)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func load(id: UUID, in base: URL? = nil) -> RegentsSharedInboxItem? {
        guard let url = metadataURL(for: id, in: base),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(RegentsSharedInboxItem.self, from: data)
    }

    public static func pendingIDs(in base: URL? = nil) -> [UUID] {
        guard let dir = RegentsAppGroup.inboxDirectoryURL(base: base),
              let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return entries
            .filter { $0.pathExtension == "json" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }

    public static func remove(item: RegentsSharedInboxItem, in base: URL? = nil) {
        if let url = metadataURL(for: item.id, in: base) {
            try? FileManager.default.removeItem(at: url)
        }
        if let filename = item.attachmentFilename, let fileURL = attachmentURL(filename: filename, in: base) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }
}

// MARK: - Strict Deep Link & Universal Link Router

public enum RegentsDeepLinkRoute: Equatable, Sendable {
    case requests(requestID: String?)
    case agents(openScreenshots: Bool = false)
    case wallet(rampID: UUID? = nil, openSend: Bool = false)
    case cloakPair(URL)
    case chat(newThread: Bool)
    case shareInbox(itemID: UUID?)

    public static func parse(_ url: URL) -> RegentsDeepLinkRoute? {
        let host: String
        let parts: [String]
        let scheme = url.scheme?.lowercased()
        let urlHost = url.host?.lowercased()
        let isCleanHTTPS = scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
        let rawParts = url.pathComponents.filter { $0 != "/" }

        if isCleanHTTPS, urlHost == "regents-mobile-server.fly.dev", url.path == "/onramp-return" {
            host = "onramp-return"
            parts = []
        } else if isCleanHTTPS, urlHost == "regents.sh" {
            if rawParts.first == "techtree" {
                host = "agents"
                parts = Array(rawParts.dropFirst())
            } else if rawParts.first == "mobile", let route = rawParts.dropFirst().first {
                host = route.lowercased()
                parts = Array(rawParts.dropFirst(2))
            } else if let route = rawParts.first?.lowercased(),
                      route == "onramp-return" || route == "offramp-return" {
                host = route
                parts = Array(rawParts.dropFirst())
            } else {
                return nil
            }
        } else if scheme == "regentsmobile" {
            host = urlHost ?? ""
            parts = rawParts
        } else {
            return nil
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        switch host {
        case "requests":
            return .requests(requestID: parts.first)
        case "agents":
            let openScreenshots = components?.queryItems?.first(where: { $0.name == "action" })?.value == "screenshots"
            return .agents(openScreenshots: openScreenshots)
        case "wallet", "onramp-return", "offramp-return":
            let rampID = components?.queryItems?
                .first(where: { $0.name == "rampId" })?
                .value
                .flatMap(UUID.init(uuidString:))
            let openSend = components?.queryItems?.first(where: { $0.name == "action" })?.value == "send"
            return .wallet(rampID: rampID, openSend: openSend)
        case "cloak-pair":
            return .cloakPair(url)
        case "chat":
            let isNew = components?.queryItems?.first(where: { $0.name == "new" })?.value == "1"
            return .chat(newThread: isNew)
        case "share-inbox":
            return .shareInbox(itemID: parts.first.flatMap(UUID.init(uuidString:)))
        default:
            return nil
        }
    }
}
