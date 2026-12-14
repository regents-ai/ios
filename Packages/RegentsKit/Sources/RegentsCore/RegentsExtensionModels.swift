import Foundation

// MARK: - App Group Shared Container

public enum RegentsAppGroup {
    public static let identifier = "group.com.regentslabs.mobile"
    public static var containerURL: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) }

    public static func inboxDirectoryURL(base: URL? = nil) -> URL? {
        guard let root = base ?? containerURL else { return nil }
        let dir = root.appending(path: "SharedInbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func widgetSnapshotURL(base: URL? = nil) -> URL? {
        (base ?? containerURL)?.appending(path: "widget-snapshot.json", directoryHint: .notDirectory)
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
    public var cloakPaired: Bool
    public var cloakDeviceName: String?
    public var cloakPostureLabel: String?
    public var cloakPolicyEpoch: UInt64?
    public var cloakPendingApprovalCount: Int
    public var cloakSpendSummary: String?

    public init(
        updatedAt: Date, isSignedIn: Bool, hideBalances: Bool, smartAccountUSDC: String?,
        totalEcosystemUSDC: String?, waitingPaymentRequestCount: Int, latestRequestSummary: String?,
        inklingInstalled: Bool, inklingStatusLabel: String,
        cloakPaired: Bool = false, cloakDeviceName: String? = nil, cloakPostureLabel: String? = nil,
        cloakPolicyEpoch: UInt64? = nil, cloakPendingApprovalCount: Int = 0, cloakSpendSummary: String? = nil
    ) {
        self.updatedAt = updatedAt; self.isSignedIn = isSignedIn; self.hideBalances = hideBalances
        self.smartAccountUSDC = smartAccountUSDC; self.totalEcosystemUSDC = totalEcosystemUSDC
        self.waitingPaymentRequestCount = waitingPaymentRequestCount; self.latestRequestSummary = latestRequestSummary
        self.inklingInstalled = inklingInstalled; self.inklingStatusLabel = inklingStatusLabel
        self.cloakPaired = cloakPaired; self.cloakDeviceName = cloakDeviceName; self.cloakPostureLabel = cloakPostureLabel
        self.cloakPolicyEpoch = cloakPolicyEpoch; self.cloakPendingApprovalCount = max(0, cloakPendingApprovalCount)
        self.cloakSpendSummary = cloakSpendSummary
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        isSignedIn = try c.decode(Bool.self, forKey: .isSignedIn)
        hideBalances = try c.decode(Bool.self, forKey: .hideBalances)
        smartAccountUSDC = try c.decodeIfPresent(String.self, forKey: .smartAccountUSDC)
        totalEcosystemUSDC = try c.decodeIfPresent(String.self, forKey: .totalEcosystemUSDC)
        waitingPaymentRequestCount = try c.decodeIfPresent(Int.self, forKey: .waitingPaymentRequestCount) ?? 0
        latestRequestSummary = try c.decodeIfPresent(String.self, forKey: .latestRequestSummary)
        inklingInstalled = try c.decodeIfPresent(Bool.self, forKey: .inklingInstalled) ?? false
        inklingStatusLabel = try c.decodeIfPresent(String.self, forKey: .inklingStatusLabel) ?? "On-Device AI"
        cloakPaired = try c.decodeIfPresent(Bool.self, forKey: .cloakPaired) ?? false
        cloakDeviceName = try c.decodeIfPresent(String.self, forKey: .cloakDeviceName)
        cloakPostureLabel = try c.decodeIfPresent(String.self, forKey: .cloakPostureLabel)
        cloakPolicyEpoch = try c.decodeIfPresent(UInt64.self, forKey: .cloakPolicyEpoch)
        cloakPendingApprovalCount = max(0, try c.decodeIfPresent(Int.self, forKey: .cloakPendingApprovalCount) ?? 0)
        cloakSpendSummary = try c.decodeIfPresent(String.self, forKey: .cloakSpendSummary)
    }

    public static let placeholder = RegentsWidgetSnapshot(
        updatedAt: Date(), isSignedIn: true, hideBalances: false, smartAccountUSDC: "1,248.50",
        totalEcosystemUSDC: "$1,904.00", waitingPaymentRequestCount: 1,
        latestRequestSummary: "Treasury Sentinel · $45.00", inklingInstalled: true, inklingStatusLabel: "On-Device Ready",
        cloakPaired: true, cloakDeviceName: "Mac Studio", cloakPostureLabel: "All modes",
        cloakPolicyEpoch: 7, cloakPendingApprovalCount: 1, cloakSpendSummary: "$4.25 / $25.00"
    )

    public static let signedOut = RegentsWidgetSnapshot(
        updatedAt: Date(), isSignedIn: false, hideBalances: false, smartAccountUSDC: nil,
        totalEcosystemUSDC: nil, waitingPaymentRequestCount: 0,
        latestRequestSummary: nil, inklingInstalled: false, inklingStatusLabel: "On-Device AI"
    )

    public var cloakDeepLinkURL: URL {
        URL(string: "regentsmobile://work")!
    }

    public var displayBalanceText: String {
        guard isSignedIn else { return "Sign in" }
        return hideBalances ? "••••" : (smartAccountUSDC.map { "$\($0)" } ?? "$0.00")
    }

    public var displayTotalLine: String? {
        guard isSignedIn, let totalEcosystemUSDC else { return nil }
        return hideBalances ? "Total (with Agents): ••••" : "Total (with Agents): \(totalEcosystemUSDC)"
    }

    public var primaryDeepLinkURL: URL {
        URL(string: waitingPaymentRequestCount > 0 ? "regentsmobile://requests" : "regentsmobile://wallet")!
    }

    public static func save(_ snapshot: RegentsWidgetSnapshot, in base: URL? = nil) {
        guard let data = try? RegentsJSON.encode(snapshot) else { return }
        if let url = RegentsAppGroup.widgetSnapshotURL(base: base) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        if base == nil { UserDefaults(suiteName: RegentsAppGroup.identifier)?.set(data, forKey: "regents.widget.snapshot.v1") }
    }

    public static func load(in base: URL? = nil) -> RegentsWidgetSnapshot {
        if let url = RegentsAppGroup.widgetSnapshotURL(base: base), let data = try? Data(contentsOf: url),
           let decoded = try? RegentsJSON.decode(RegentsWidgetSnapshot.self, from: data) { return decoded }
        if base == nil, let data = UserDefaults(suiteName: RegentsAppGroup.identifier)?.data(forKey: "regents.widget.snapshot.v1"),
           let decoded = try? RegentsJSON.decode(RegentsWidgetSnapshot.self, from: data) { return decoded }
        return .signedOut
    }
}

// MARK: - Share Extension -> Host App Private Inbox Payload

public struct RegentsSharedInboxItem: Codable, Sendable, Identifiable, Equatable {
    public enum AttachmentKind: String, Codable, Sendable { case image, pdf, file }
    public enum Destination: String, Codable, Sendable { case chat, cloakContextPack }

    public let id: UUID
    public let createdAt: Date
    public let promptText: String
    public let sharedText: String?
    public let sharedURL: String?
    public let attachmentFilename: String?
    public let attachmentDisplayName: String?
    public let attachmentKind: AttachmentKind?
    public let destination: Destination

    public init(
        id: UUID, createdAt: Date, promptText: String, sharedText: String?, sharedURL: String?,
        attachmentFilename: String?, attachmentDisplayName: String?, attachmentKind: AttachmentKind?,
        destination: Destination = .chat
    ) {
        self.id = id; self.createdAt = createdAt; self.promptText = promptText; self.sharedText = sharedText
        self.sharedURL = sharedURL; self.attachmentFilename = attachmentFilename
        self.attachmentDisplayName = attachmentDisplayName; self.attachmentKind = attachmentKind
        self.destination = destination
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        promptText = try c.decode(String.self, forKey: .promptText)
        sharedText = try c.decodeIfPresent(String.self, forKey: .sharedText)
        sharedURL = try c.decodeIfPresent(String.self, forKey: .sharedURL)
        attachmentFilename = try c.decodeIfPresent(String.self, forKey: .attachmentFilename)
        attachmentDisplayName = try c.decodeIfPresent(String.self, forKey: .attachmentDisplayName)
        attachmentKind = try c.decodeIfPresent(AttachmentKind.self, forKey: .attachmentKind)
        destination = try c.decodeIfPresent(Destination.self, forKey: .destination) ?? .chat
    }

    public static func metadataURL(for id: UUID, in base: URL? = nil) -> URL? {
        RegentsAppGroup.inboxDirectoryURL(base: base)?.appending(path: "\(id.uuidString).json")
    }

    public static func attachmentURL(filename: String, in base: URL? = nil) -> URL? {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("."), !trimmed.contains("/"),
              !trimmed.contains("\\"), !trimmed.contains("..") else { return nil }
        return RegentsAppGroup.inboxDirectoryURL(base: base)?.appending(path: trimmed)
    }

    public static func save(_ item: RegentsSharedInboxItem, in base: URL? = nil) throws {
        guard let url = metadataURL(for: item.id, in: base) else { throw CocoaError(.fileWriteNoPermission) }
        try RegentsJSON.encode(item).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func load(id: UUID, in base: URL? = nil) -> RegentsSharedInboxItem? {
        guard let url = metadataURL(for: id, in: base), let data = try? Data(contentsOf: url) else { return nil }
        return try? RegentsJSON.decode(RegentsSharedInboxItem.self, from: data)
    }

    public static func pendingIDs(in base: URL? = nil) -> [UUID] {
        guard let dir = RegentsAppGroup.inboxDirectoryURL(base: base),
              let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return entries.filter { $0.pathExtension == "json" }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }

    public static func remove(item: RegentsSharedInboxItem, in base: URL? = nil) {
        if let url = metadataURL(for: item.id, in: base) { try? FileManager.default.removeItem(at: url) }
        if let name = item.attachmentFilename, let fileURL = attachmentURL(filename: name, in: base) { try? FileManager.default.removeItem(at: fileURL) }
    }
}

// MARK: - Strict Deep Link & Universal Link Router

public enum RegentsDeepLinkRoute: Equatable, Sendable {
    case requests(requestID: String?)
    case agents(openScreenshots: Bool = false)
    case wallet(rampID: UUID? = nil, openSend: Bool = false)
    case cloakPair(URL)
    case chat(newThread: Bool)
    case work(action: String? = nil)
    case shareInbox(itemID: UUID?)
    case universalQR(RegentUniversalQR)

    public static func parse(_ url: URL) -> RegentsDeepLinkRoute? {
        let scheme = url.scheme?.lowercased(), urlHost = url.host?.lowercased()
        let isCleanHTTPS = scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
        let rawParts = url.pathComponents.filter { $0 != "/" }

        if isCleanHTTPS, urlHost == "regents-mobile-server.fly.dev", url.path == "/onramp-return" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let rampID = items?.first(where: { $0.name == "rampId" })?.value.flatMap(UUID.init(uuidString:))
            return .wallet(rampID: rampID, openSend: false)
        }
        if isCleanHTTPS, urlHost == "regents.sh" {
            if rawParts.first == "techtree" { return .agents(openScreenshots: false) }
            if let route = rawParts.first?.lowercased(), route == "onramp-return" || route == "offramp-return" {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                let rampID = items?.first(where: { $0.name == "rampId" })?.value.flatMap(UUID.init(uuidString:))
                return .wallet(rampID: rampID, openSend: false)
            }
            if rawParts.first == "mobile", let route = rawParts.dropFirst().first?.lowercased() {
                if let explicit = parseExplicitRoute(host: route, parts: Array(rawParts.dropFirst(2)), url: url) {
                    return explicit
                }
            }
        } else if scheme == "regentsmobile" {
            if let explicit = parseExplicitRoute(host: urlHost ?? "", parts: rawParts, url: url) {
                return explicit
            }
        }
        // Fallback to universal QR parser so Camera / Safari / Messages links for regents.sh
        // QR sign-in, EIP-681 Base payments, agent pairing, and cloak:// links all work.
        if let qr = try? RegentUniversalQR.parse(url.absoluteString) {
            return .universalQR(qr)
        }
        return nil
    }

    private static func parseExplicitRoute(host: String, parts: [String], url: URL) -> RegentsDeepLinkRoute? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func q(_ name: String) -> String? { items?.first(where: { $0.name == name })?.value }
        switch host {
        case "requests": return .requests(requestID: parts.first)
        case "agents": return .agents(openScreenshots: q("action") == "screenshots")
        case "wallet", "onramp-return", "offramp-return":
            return .wallet(rampID: q("rampId").flatMap(UUID.init(uuidString:)), openSend: q("action") == "send")
        case "cloak-pair": return .cloakPair(url)
        case "chat": return .chat(newThread: q("new") == "1")
        case "work": return .work(action: q("action"))
        case "share-inbox": return .shareInbox(itemID: parts.first.flatMap(UUID.init(uuidString:)))
        default: return nil
        }
    }
}
