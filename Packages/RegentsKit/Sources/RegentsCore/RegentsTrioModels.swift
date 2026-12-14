import Foundation

// MARK: - Unified Privy Machine & Agent Directory (`GET /mobile/directory`, `POST /mobile/directory/machines/:id/pass`)

private func decodeFlexibleID<K: CodingKey>(from container: KeyedDecodingContainer<K>, forKey key: K) throws -> String {
    if let stringValue = try? container.decode(String.self, forKey: key) {
        return stringValue
    }
    if let intValue = try? container.decode(Int64.self, forKey: key) {
        return String(intValue)
    }
    return try container.decode(String.self, forKey: key)
}

public struct CloakDirectoryDesktop: Codable, Identifiable, Sendable, Equatable, Hashable {
    public var id: String { deviceId }
    public let deviceId: String
    public let platform: String
    public let label: String
    public let boxPubKeyB64Url: String?
    public let tailscaleOrigin: String?
    public let fingerprint: String?
    public let lastSeenAtUnix: Int64
    public let activeAtKeyboard: Bool

    public init(
        deviceId: String,
        platform: String = "unknown",
        label: String = "Cloak Desktop",
        boxPubKeyB64Url: String? = nil,
        tailscaleOrigin: String? = nil,
        fingerprint: String? = nil,
        lastSeenAtUnix: Int64 = 0,
        activeAtKeyboard: Bool = false
    ) {
        self.deviceId = deviceId
        self.platform = platform
        self.label = label
        self.boxPubKeyB64Url = boxPubKeyB64Url
        self.tailscaleOrigin = tailscaleOrigin
        self.fingerprint = fingerprint
        self.lastSeenAtUnix = lastSeenAtUnix
        self.activeAtKeyboard = activeAtKeyboard
    }

    enum CodingKeys: String, CodingKey {
        case deviceId, platform, label, boxPubKeyB64Url, tailscaleOrigin, fingerprint, lastSeenAtUnix, activeAtKeyboard
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try decodeFlexibleID(from: c, forKey: .deviceId)
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? "unknown"
        label = try c.decodeIfPresent(String.self, forKey: .label)?.trimmedOrNil ?? "Cloak Desktop"
        boxPubKeyB64Url = try c.decodeIfPresent(String.self, forKey: .boxPubKeyB64Url)
        tailscaleOrigin = try c.decodeIfPresent(String.self, forKey: .tailscaleOrigin)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        lastSeenAtUnix = try c.decodeIfPresent(Int64.self, forKey: .lastSeenAtUnix) ?? 0
        activeAtKeyboard = try c.decodeIfPresent(Bool.self, forKey: .activeAtKeyboard) ?? false
    }

    public var resolvedPlatform: CloakDesktopPlatform {
        CloakDesktopPlatform.parse(platform) ?? .unknown
    }

    public var validatedTailscaleURL: URL? {
        tailscaleOrigin.flatMap(CloakEndpointValidator.validatedTailscaleOrigin)
    }
}

public struct CloudSpriteMachine: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let spriteName: String
    public let url: String?
    public let status: String
    public let observedAt: String?
    public let wakeOnOpenOnly: Bool

    public init(
        id: String,
        spriteName: String = "",
        url: String? = nil,
        status: String = "sleeping",
        observedAt: String? = nil,
        wakeOnOpenOnly: Bool = true
    ) {
        self.id = id
        self.spriteName = spriteName
        self.url = url
        self.status = status
        self.observedAt = observedAt
        self.wakeOnOpenOnly = wakeOnOpenOnly
    }

    enum CodingKeys: String, CodingKey {
        case id, spriteName, url, status, observedAt, wakeOnOpenOnly
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try decodeFlexibleID(from: c, forKey: .id)
        spriteName = try c.decodeIfPresent(String.self, forKey: .spriteName) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "stopped"
        observedAt = try c.decodeIfPresent(String.self, forKey: .observedAt)
        wakeOnOpenOnly = try c.decodeIfPresent(Bool.self, forKey: .wakeOnOpenOnly) ?? true
    }

    public var displayName: String {
        spriteName.trimmedOrNil ?? "Cloud Sprite \(id)"
    }

    public var isAwake: Bool {
        Self.isAwakeStatus(status)
    }

    public var statusLabel: String {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "running", "started": "Running"
        case "starting", "waking": "Waking"
        case "stopped", "suspended", "sleeping": "Asleep"
        default:
            status.replacingOccurrences(of: "_", with: " ").capitalized.trimmedOrNil ?? "Asleep"
        }
    }

    public static func isAwakeStatus(_ raw: String?) -> Bool {
        guard let norm = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return norm == "running" || norm == "started"
    }
}

public struct DirectorySiwaAgent: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let harness: String
    public let wallet: String
    public let lastContactAt: String?

    public init(id: String, name: String = "Agent", harness: String = "other", wallet: String, lastContactAt: String? = nil) {
        self.id = id
        self.name = name
        self.harness = harness
        self.wallet = wallet
        self.lastContactAt = lastContactAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, harness, wallet, lastContactAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try decodeFlexibleID(from: c, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)?.trimmedOrNil ?? "Agent"
        harness = try c.decodeIfPresent(String.self, forKey: .harness)?.trimmedOrNil ?? "other"
        wallet = try c.decodeIfPresent(String.self, forKey: .wallet) ?? ""
        lastContactAt = try c.decodeIfPresent(String.self, forKey: .lastContactAt)
    }

    public var shortWallet: String {
        EVMAddress(wallet)?.shortDisplay ?? wallet
    }
}

public struct RegentsMachineDirectory: Codable, Sendable, Equatable {
    public let privyUserId: String
    public let desktopActiveAtKeyboard: Bool
    public let cloakDesktops: [CloakDirectoryDesktop]
    public let cloudSprites: [CloudSpriteMachine]
    public let siwaAgents: [DirectorySiwaAgent]

    public init(
        privyUserId: String = "",
        desktopActiveAtKeyboard: Bool = false,
        cloakDesktops: [CloakDirectoryDesktop] = [],
        cloudSprites: [CloudSpriteMachine] = [],
        siwaAgents: [DirectorySiwaAgent] = []
    ) {
        self.privyUserId = privyUserId
        self.desktopActiveAtKeyboard = desktopActiveAtKeyboard
        self.cloakDesktops = cloakDesktops
        self.cloudSprites = cloudSprites
        self.siwaAgents = siwaAgents
    }

    enum CodingKeys: String, CodingKey {
        case privyUserId, desktopActiveAtKeyboard, cloakDesktops, cloudSprites, siwaAgents
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        privyUserId = try c.decodeIfPresent(String.self, forKey: .privyUserId) ?? ""
        desktopActiveAtKeyboard = try c.decodeIfPresent(Bool.self, forKey: .desktopActiveAtKeyboard) ?? false
        cloakDesktops = try c.decodeIfPresent([CloakDirectoryDesktop].self, forKey: .cloakDesktops) ?? []
        cloudSprites = try c.decodeIfPresent([CloudSpriteMachine].self, forKey: .cloudSprites) ?? []
        siwaAgents = try c.decodeIfPresent([DirectorySiwaAgent].self, forKey: .siwaAgents) ?? []
    }
}

public enum MachinePassTargetKind: String, Codable, Sendable, Equatable, Hashable {
    case cloakDesktop = "cloak_desktop"
    case cloudSprite = "cloud_sprite"
}

public struct MachinePassRequest: Encodable, Sendable, Equatable {
    public let targetKind: MachinePassTargetKind
    public let backgroundPoll: Bool

    public init(targetKind: MachinePassTargetKind, backgroundPoll: Bool = false) {
        self.targetKind = targetKind
        self.backgroundPoll = backgroundPoll
    }
}

public struct MachinePassResponse: Codable, Sendable, Equatable {
    public let passToken: String
    public let machineId: String
    public let targetKind: MachinePassTargetKind
    public let endpointUrl: String?
    public let status: String
    public let expiresAtUnix: Int64
    public let ttlSeconds: Int

    public init(
        passToken: String,
        machineId: String,
        targetKind: MachinePassTargetKind,
        endpointUrl: String? = nil,
        status: String = "running",
        expiresAtUnix: Int64 = 0,
        ttlSeconds: Int = 300
    ) {
        self.passToken = passToken
        self.machineId = machineId
        self.targetKind = targetKind
        self.endpointUrl = endpointUrl
        self.status = status
        self.expiresAtUnix = expiresAtUnix
        self.ttlSeconds = ttlSeconds
    }

    enum CodingKeys: String, CodingKey {
        case passToken, machineId, targetKind, endpointUrl, status, expiresAtUnix, ttlSeconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        passToken = try c.decode(String.self, forKey: .passToken)
        machineId = try decodeFlexibleID(from: c, forKey: .machineId)
        targetKind = try c.decode(MachinePassTargetKind.self, forKey: .targetKind)
        endpointUrl = try c.decodeIfPresent(String.self, forKey: .endpointUrl)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "running"
        expiresAtUnix = try c.decodeIfPresent(Int64.self, forKey: .expiresAtUnix) ?? 0
        ttlSeconds = try c.decodeIfPresent(Int.self, forKey: .ttlSeconds) ?? 300
    }
}

/// Fail-closed never-wake policy: background polling MUST NEVER mint a pass for a sleeping Cloud Sprite.
public enum MachineDirectoryPolicy {
    public static func canRequestPass(
        targetKind: MachinePassTargetKind,
        currentStatus: String?,
        backgroundPoll: Bool
    ) -> Bool {
        if !backgroundPoll { return true }
        switch targetKind {
        case .cloudSprite:
            return CloudSpriteMachine.isAwakeStatus(currentStatus)
        case .cloakDesktop:
            return true
        }
    }
}

// MARK: - Unified Trio Inbox (`GET /mobile/inbox`, `POST /mobile/inbox/:id/ack`)

public struct UnifiedInboxItem: Codable, Identifiable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, Equatable, Hashable, FallbackRawDecodable {
        case cloakApproval = "cloak_approval"
        case siwaPaymentRequest = "siwa_payment_request"
        case keyfleetRoutine = "keyfleet_routine"
        case techtreeRoutine = "techtree_routine"
        case unknown = "unknown"

        public static let fallbackCase: Self = .unknown
    }

    public enum Status: String, Codable, Sendable, Equatable, Hashable, FallbackRawDecodable {
        case pending, approved, rejected, acknowledged, expired
        public static let fallbackCase: Self = .pending

        public var label: String {
            switch self {
            case .pending: "Pending"
            case .approved: "Approved"
            case .rejected: "Rejected"
            case .acknowledged: "Acknowledged"
            case .expired: "Expired"
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let approvalKind: String?
    public let externalId: String?
    public let machineId: String?
    public let machineName: String?
    public let title: String
    public let summary: String
    public let status: Status
    public let pushSuppressedReason: String?
    public let expiresAt: String?
    public let createdAt: String
    public let updatedAt: String?

    public init(
        id: String,
        kind: Kind,
        approvalKind: String? = nil,
        externalId: String? = nil,
        machineId: String? = nil,
        machineName: String? = nil,
        title: String,
        summary: String = "",
        status: Status = .pending,
        pushSuppressedReason: String? = nil,
        expiresAt: String? = nil,
        createdAt: String = "",
        updatedAt: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.approvalKind = approvalKind
        self.externalId = externalId
        self.machineId = machineId
        self.machineName = machineName
        self.title = title
        self.summary = summary
        self.status = status
        self.pushSuppressedReason = pushSuppressedReason
        self.expiresAt = expiresAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, approvalKind, externalId, machineId, machineName, title, summary
        case status, pushSuppressedReason, expiresAt, createdAt, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try decodeFlexibleID(from: c, forKey: .id)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .unknown
        approvalKind = try c.decodeIfPresent(String.self, forKey: .approvalKind)
        externalId = try c.decodeIfPresent(String.self, forKey: .externalId)
        machineId = try c.decodeIfPresent(String.self, forKey: .machineId)
        machineName = try c.decodeIfPresent(String.self, forKey: .machineName)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .pending
        pushSuppressedReason = try c.decodeIfPresent(String.self, forKey: .pushSuppressedReason)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public var isCloakApproval: Bool { kind == .cloakApproval }
    public var isSiwaPaymentRequest: Bool { kind == .siwaPaymentRequest }
    public var isRoutine: Bool { kind == .keyfleetRoutine || kind == .techtreeRoutine }

    public var resolvedApprovalKind: CloakRemoteApprovalKind? {
        approvalKind?.trimmedOrNil.flatMap(CloakRemoteApprovalKind.init(rawValue:))
    }

    public var kindLabel: String {
        switch kind {
        case .cloakApproval: resolvedApprovalKind?.label ?? "Cloak Approval"
        case .siwaPaymentRequest: "SIWA Payment"
        case .keyfleetRoutine: "Keyfleet Routine"
        case .techtreeRoutine: "Techtree Routine"
        case .unknown: "Update"
        }
    }

    public var systemSymbol: String {
        switch kind {
        case .cloakApproval: resolvedApprovalKind?.systemSymbol ?? "checkmark.shield.fill"
        case .siwaPaymentRequest: "dollarsign.circle.fill"
        case .keyfleetRoutine: "sparkles.rectangle.stack"
        case .techtreeRoutine: "cpu"
        case .unknown: "bell.fill"
        }
    }

    public var expiresAtDate: Date? { RegentsTimestamp.parse(expiresAt) }
    public var createdAtDate: Date? { RegentsTimestamp.parse(createdAt) }

    public func isExpired(at now: Date = Date()) -> Bool {
        status == .expired || (expiresAtDate.map { $0 <= now } ?? false)
    }

    public func isPending(at now: Date = Date()) -> Bool {
        status == .pending && !isExpired(at: now)
    }
}

public struct UnifiedInboxResponse: Codable, Sendable, Equatable {
    public let items: [UnifiedInboxItem]
    public let unreadCount: Int
    public let desktopActiveAtKeyboard: Bool

    public init(items: [UnifiedInboxItem] = [], unreadCount: Int? = nil, desktopActiveAtKeyboard: Bool = false) {
        self.items = items
        self.unreadCount = unreadCount ?? items.count(where: { $0.status == .pending })
        self.desktopActiveAtKeyboard = desktopActiveAtKeyboard
    }

    enum CodingKeys: String, CodingKey {
        case items, unreadCount, desktopActiveAtKeyboard
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedItems = try c.decodeIfPresent([UnifiedInboxItem].self, forKey: .items) ?? []
        items = decodedItems
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? decodedItems.count(where: { $0.status == .pending })
        desktopActiveAtKeyboard = try c.decodeIfPresent(Bool.self, forKey: .desktopActiveAtKeyboard) ?? false
    }
}

public enum UnifiedInboxAckStatus: String, Codable, Sendable, Equatable {
    case approved, rejected, acknowledged
}

public struct UnifiedInboxAckRequest: Encodable, Sendable, Equatable {
    public let status: UnifiedInboxAckStatus
    public init(status: UnifiedInboxAckStatus) { self.status = status }
}

public struct UnifiedInboxAckResponse: Decodable, Sendable, Equatable {
    public let item: UnifiedInboxItem
}

// MARK: - Unified Privy Mobile Wallet Registration (`POST /mobile/account/wallet`)

public struct RegisterMobileWalletRequest: Encodable, Sendable, Equatable {
    public let address: String
    public let kind: String
    public let label: String
    public let platform: String
    public let chainId: Int

    public init(
        address: String,
        kind: RegentsLinkedWallet.Kind = .smartAccount,
        label: String = "iOS Smart Account (CDP)",
        platform: String = "ios",
        chainId: Int = Int(BaseChain.chainID)
    ) {
        self.address = address
        self.kind = kind.rawValue
        self.label = label
        self.platform = platform
        self.chainId = chainId
    }
}

public struct RegisterMobileWalletResponse: Decodable, Sendable, Equatable {
    public let wallet: RegentsLinkedWallet
    public let linkedWallets: [RegentsLinkedWallet]
}
