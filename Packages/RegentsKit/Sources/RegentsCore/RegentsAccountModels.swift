import Foundation

// MARK: - ISO-8601 Timestamp Utility (Thread-Safe, Zero Formatter Allocation)

public enum RegentsTimestamp {
    public static func parse(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }

    public static func format(_ date: Date) -> String {
        date.formatted(
            .iso8601
                .year()
                .month()
                .day()
                .time(includingFractionalSeconds: true)
                .timeZone(separator: .omitted)
        )
    }
}

// MARK: - Unified Regents Account Summary (GET /mobile/account)

public struct KeyfleetKeyBadge: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let verified: Bool
    public let fingerprint: String?

    public init(id: String, label: String, verified: Bool, fingerprint: String? = nil) {
        self.id = id
        self.label = label
        self.verified = verified
        self.fingerprint = fingerprint
    }

    public var shortFingerprint: String? {
        guard let fingerprint, !fingerprint.isEmpty else { return nil }
        if fingerprint.count <= 14 { return fingerprint }
        return "\(fingerprint.prefix(6))…\(fingerprint.suffix(6))"
    }
}

public struct RegentsLinkedWallet: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case smartAccount = "smart_account"
        case embedded
        case external
        case agent
        case hardware

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Kind(rawValue: raw) ?? .external
        }

        public var displayLabel: String {
            switch self {
            case .smartAccount: "Smart Account"
            case .embedded: "Embedded Wallet"
            case .external: "External Wallet"
            case .agent: "Agent Wallet"
            case .hardware: "Hardware Key"
            }
        }

        public var systemSymbol: String {
            switch self {
            case .smartAccount: "wallet.bifold.fill"
            case .embedded: "iphone"
            case .external: "link"
            case .agent: "cpu"
            case .hardware: "key.horizontal.fill"
            }
        }
    }

    public var id: String { "\(address.lowercased()):\(kind.rawValue)" }
    public let address: String
    public let label: String
    public let kind: Kind
    public let chainId: Int?
    public let isPrimary: Bool

    public init(
        address: String,
        label: String,
        kind: Kind,
        chainId: Int? = Int(BaseChain.chainID),
        isPrimary: Bool = false
    ) {
        self.address = address
        self.label = label
        self.kind = kind
        self.chainId = chainId
        self.isPrimary = isPrimary
    }

    public var shortAddress: String {
        EVMAddress(address)?.shortDisplay ?? address
    }
}

public struct RegentsPairedDevice: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case iphone
        case cloakMac = "cloak_mac"
        case agent
        case web

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Kind(rawValue: raw) ?? .web
        }

        public var displayLabel: String {
            switch self {
            case .iphone: "iPhone"
            case .cloakMac: "Cloak on Mac"
            case .agent: "Regent Agent"
            case .web: "regents.sh Web"
            }
        }

        public var systemSymbol: String {
            switch self {
            case .iphone: "iphone"
            case .cloakMac: "laptopcomputer"
            case .agent: "cpu"
            case .web: "globe"
            }
        }
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let lastSeenAt: String?
    public let pairedAt: String

    public init(
        id: String,
        name: String,
        kind: Kind,
        lastSeenAt: String? = nil,
        pairedAt: String
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.lastSeenAt = lastSeenAt
        self.pairedAt = pairedAt
    }

    public var lastSeenDate: Date? { RegentsTimestamp.parse(lastSeenAt) }
    public var pairedDate: Date? { RegentsTimestamp.parse(pairedAt) }
}

public struct RegentsAccountSummary: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable, Equatable {
        case regentsBridge = "regents_bridge"
        case localFallback = "local_fallback"

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Source(rawValue: raw) ?? .localFallback
        }
    }

    public let handle: String
    public let displayName: String?
    public let privyUserId: String
    public let keyfleetKey: KeyfleetKeyBadge?
    public let primarySmartAccount: String?
    public let linkedWallets: [RegentsLinkedWallet]
    public let pairedDevices: [RegentsPairedDevice]
    public let source: Source

    public init(
        handle: String,
        displayName: String? = nil,
        privyUserId: String,
        keyfleetKey: KeyfleetKeyBadge? = nil,
        primarySmartAccount: String? = nil,
        linkedWallets: [RegentsLinkedWallet] = [],
        pairedDevices: [RegentsPairedDevice] = [],
        source: Source = .regentsBridge
    ) {
        self.handle = handle
        self.displayName = displayName
        self.privyUserId = privyUserId
        self.keyfleetKey = keyfleetKey
        self.primarySmartAccount = primarySmartAccount
        self.linkedWallets = linkedWallets
        self.pairedDevices = pairedDevices
        self.source = source
    }

    /// Always renders with a single leading `@`, falling back cleanly when empty.
    public var formattedHandle: String {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        return bare.isEmpty ? "@regent" : "@\(bare)"
    }

    public var resolvedTitle: String {
        let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? formattedHandle : trimmed
    }

    public var hasVerifiedKeyfleetKey: Bool {
        keyfleetKey?.verified == true
    }

    public var shortPrimarySmartAccount: String? {
        guard let primarySmartAccount else { return nil }
        return EVMAddress(primarySmartAccount)?.shortDisplay ?? primarySmartAccount
    }

    public var linkedWalletsCount: Int { linkedWallets.count }
    public var pairedDevicesCount: Int { pairedDevices.count }
}

public struct RegentsAccountResponse: Decodable, Sendable, Equatable {
    public let account: RegentsAccountSummary
}

// MARK: - Spend Guardrails Policy & Fail-Closed Evaluator (/mobile/spend-policies)

public enum SpendPolicyDecision: Equatable, Sendable {
    public enum WireCode: String, Codable, Sendable, Equatable {
        case autoApprove = "auto_approve"
        case requireFaceID = "require_face_id"
        case deny
    }

    public enum FaceIDReason: String, Codable, Sendable, Equatable {
        case missingPolicy = "missing_policy"
        case autoApproveDisabled = "auto_approve_disabled"
        case exceedsFaceIDThreshold = "exceeds_face_id_threshold"
        case exceedsDailyAutoApproveLimit = "exceeds_daily_auto_approve_limit"
    }

    public enum DenialReason: String, Codable, Sendable, Equatable {
        case policyPaused = "policy_paused"
        case invalidAmount = "invalid_amount"
        case dailyOverflow = "daily_overflow"
    }

    case autoApprove(remainingDailyUSDC: BaseUSDC)
    case requireFaceID(reason: FaceIDReason)
    case deny(reason: DenialReason)

    public var wireCode: WireCode {
        switch self {
        case .autoApprove: .autoApprove
        case .requireFaceID: .requireFaceID
        case .deny: .deny
        }
    }

    public var allowsAutoApprove: Bool {
        if case .autoApprove = self { return true }
        return false
    }

    public var requiresFaceID: Bool {
        if case .requireFaceID = self { return true }
        return false
    }

    public var isDenied: Bool {
        if case .deny = self { return true }
        return false
    }
}

public struct RegentSpendPolicy: Codable, Sendable, Equatable, Identifiable {
    public enum SubjectKind: String, Codable, Sendable, Equatable {
        case agent
        case cloakMac = "cloak_mac"

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = SubjectKind(rawValue: raw) ?? .agent
        }

        public var displayLabel: String {
            switch self {
            case .agent: "Paired Agent"
            case .cloakMac: "Cloak on Mac"
            }
        }

        public var systemSymbol: String {
            switch self {
            case .agent: "cpu"
            case .cloakMac: "laptopcomputer"
            }
        }
    }

    public struct Preset: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let subtitle: String
        public let dailyAutoApproveLimitUSDC: BaseUSDC
        public let faceIDThresholdUSDC: BaseUSDC

        public init(
            id: String,
            title: String,
            subtitle: String,
            dailyAutoApproveLimitUSDC: BaseUSDC,
            faceIDThresholdUSDC: BaseUSDC
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.dailyAutoApproveLimitUSDC = dailyAutoApproveLimitUSDC
            self.faceIDThresholdUSDC = faceIDThresholdUSDC
        }

        public static let alwaysAsk = Preset(
            id: "always-ask",
            title: "Always Face ID",
            subtitle: "$0 auto-approve",
            dailyAutoApproveLimitUSDC: .zero,
            faceIDThresholdUSDC: .zero
        )

        public static let cautious = Preset(
            id: "cautious-5",
            title: "$5 / day",
            subtitle: "Face ID above $5",
            dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 5_000_000),
            faceIDThresholdUSDC: BaseUSDC(microUnits: 5_000_000)
        )

        public static let everyday = Preset(
            id: "everyday-25",
            title: "$25 / day",
            subtitle: "Face ID above $10",
            dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 25_000_000),
            faceIDThresholdUSDC: BaseUSDC(microUnits: 10_000_000)
        )

        public static let active = Preset(
            id: "active-100",
            title: "$100 / day",
            subtitle: "Face ID above $25",
            dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 100_000_000),
            faceIDThresholdUSDC: BaseUSDC(microUnits: 25_000_000)
        )

        public static let allPresets: [Preset] = [.alwaysAsk, .cautious, .everyday, .active]
    }

    public var id: String { subjectId }
    public let subjectId: String
    public let subjectName: String
    public let subjectKind: SubjectKind
    public var dailyAutoApproveLimitUSDC: BaseUSDC
    public var faceIDThresholdUSDC: BaseUSDC
    public var spentTodayUSDC: BaseUSDC
    public var isPaused: Bool
    public let updatedAt: String
    public let resetAt: String?

    enum CodingKeys: String, CodingKey {
        case subjectId
        case subjectName
        case subjectKind
        case dailyAutoApproveLimitMicroUSDC
        case faceIdThresholdMicroUSDC
        case spentTodayMicroUSDC
        case isPaused
        case updatedAt
        case resetAt
    }

    public init(
        subjectId: String,
        subjectName: String,
        subjectKind: SubjectKind = .agent,
        dailyAutoApproveLimitUSDC: BaseUSDC,
        faceIDThresholdUSDC: BaseUSDC,
        spentTodayUSDC: BaseUSDC = .zero,
        isPaused: Bool = false,
        updatedAt: String = RegentsTimestamp.format(Date()),
        resetAt: String? = nil
    ) {
        self.subjectId = subjectId
        self.subjectName = subjectName
        self.subjectKind = subjectKind
        self.dailyAutoApproveLimitUSDC = dailyAutoApproveLimitUSDC
        self.faceIDThresholdUSDC = faceIDThresholdUSDC
        self.spentTodayUSDC = spentTodayUSDC
        self.isPaused = isPaused
        self.updatedAt = updatedAt
        self.resetAt = resetAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subjectId = try c.decode(String.self, forKey: .subjectId)
        subjectName = try c.decode(String.self, forKey: .subjectName)
        subjectKind = try c.decodeIfPresent(SubjectKind.self, forKey: .subjectKind) ?? .agent
        dailyAutoApproveLimitUSDC = try Self.decodeMicroUSDC(from: c, forKey: .dailyAutoApproveLimitMicroUSDC)
        faceIDThresholdUSDC = try Self.decodeMicroUSDC(from: c, forKey: .faceIdThresholdMicroUSDC)
        spentTodayUSDC = try Self.decodeMicroUSDC(from: c, forKey: .spentTodayMicroUSDC, defaultIfMissing: .zero)
        isPaused = try c.decode(Bool.self, forKey: .isPaused)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        resetAt = try c.decodeIfPresent(String.self, forKey: .resetAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(subjectId, forKey: .subjectId)
        try c.encode(subjectName, forKey: .subjectName)
        try c.encode(subjectKind, forKey: .subjectKind)
        try c.encode(dailyAutoApproveLimitUSDC.microUnits, forKey: .dailyAutoApproveLimitMicroUSDC)
        try c.encode(faceIDThresholdUSDC.microUnits, forKey: .faceIdThresholdMicroUSDC)
        try c.encode(spentTodayUSDC.microUnits, forKey: .spentTodayMicroUSDC)
        try c.encode(isPaused, forKey: .isPaused)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(resetAt, forKey: .resetAt)
    }

    private static func decodeMicroUSDC(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
        defaultIfMissing: BaseUSDC? = nil
    ) throws -> BaseUSDC {
        if let value = try? container.decode(UInt64.self, forKey: key) {
            return BaseUSDC(microUnits: value)
        }
        if let signed = try? container.decode(Int64.self, forKey: key) {
            guard signed >= 0 else {
                throw DecodingError.dataCorruptedError(
                    forKey: key,
                    in: container,
                    debugDescription: "Micro-USDC value must be non-negative"
                )
            }
            return BaseUSDC(microUnits: UInt64(signed))
        }
        if let raw = try? container.decode(String.self, forKey: key), let parsed = UInt64(raw) {
            return BaseUSDC(microUnits: parsed)
        }
        if let defaultIfMissing, !container.contains(key) {
            return defaultIfMissing
        }
        throw DecodingError.dataCorruptedError(
            forKey: key,
            in: container,
            debugDescription: "Expected non-negative micro-USDC integer for \(key.stringValue)"
        )
    }

    /// Fail-closed evaluator for an optional policy (missing policy always requires Face ID).
    public static func evaluate(_ policy: RegentSpendPolicy?, amountUSDC: BaseUSDC) -> SpendPolicyDecision {
        guard amountUSDC.microUnits > 0 else {
            return .deny(reason: .invalidAmount)
        }
        guard let policy else {
            return .requireFaceID(reason: .missingPolicy)
        }
        return policy.evaluate(amountUSDC: amountUSDC)
    }

    /// Fail-closed policy decision for a Base USDC spend attempt.
    /// - Paused policies ALWAYS deny.
    /// - Zero amounts ALWAYS deny.
    /// - Zero auto-approve limit or zero Face ID threshold ALWAYS require Face ID.
    /// - Amounts above `faceIDThresholdUSDC` ALWAYS require Face ID.
    /// - Amounts causing `spentTodayUSDC + amountUSDC` to overflow ALWAYS deny.
    /// - Amounts exceeding remaining daily auto-approve headroom ALWAYS require Face ID.
    public func evaluate(amountUSDC: BaseUSDC) -> SpendPolicyDecision {
        guard !isPaused else {
            return .deny(reason: .policyPaused)
        }
        guard amountUSDC.microUnits > 0 else {
            return .deny(reason: .invalidAmount)
        }
        guard dailyAutoApproveLimitUSDC.microUnits > 0, faceIDThresholdUSDC.microUnits > 0 else {
            return .requireFaceID(reason: .autoApproveDisabled)
        }
        if amountUSDC > faceIDThresholdUSDC {
            return .requireFaceID(reason: .exceedsFaceIDThreshold)
        }
        let (projectedDaily, overflow) = spentTodayUSDC.microUnits.addingReportingOverflow(amountUSDC.microUnits)
        if overflow {
            return .deny(reason: .dailyOverflow)
        }
        if projectedDaily > dailyAutoApproveLimitUSDC.microUnits {
            return .requireFaceID(reason: .exceedsDailyAutoApproveLimit)
        }
        let remaining = BaseUSDC(microUnits: dailyAutoApproveLimitUSDC.microUnits - projectedDaily)
        return .autoApprove(remainingDailyUSDC: remaining)
    }

    /// Fail-closed string parser wrapper: malformed, negative, or zero strings always deny.
    public func evaluate(amountString: String) -> SpendPolicyDecision {
        guard !isPaused else {
            return .deny(reason: .policyPaused)
        }
        guard let amount = BaseUSDC.parse(amountString) else {
            return .deny(reason: .invalidAmount)
        }
        return evaluate(amountUSDC: amount)
    }

    public var remainingDailyAutoApproveUSDC: BaseUSDC {
        dailyAutoApproveLimitUSDC.subtractingClamped(spentTodayUSDC)
    }

    public var effectiveFaceIDThresholdUSDC: BaseUSDC {
        min(faceIDThresholdUSDC, dailyAutoApproveLimitUSDC)
    }

    public var dailyUtilizationFraction: Double {
        guard dailyAutoApproveLimitUSDC.microUnits > 0 else {
            return spentTodayUSDC.microUnits > 0 ? 1.0 : 0.0
        }
        let ratio = Double(spentTodayUSDC.microUnits) / Double(dailyAutoApproveLimitUSDC.microUnits)
        return min(max(ratio, 0.0), 1.0)
    }

    public var resetDate: Date? { RegentsTimestamp.parse(resetAt) }

    public var humanRuleSummary: String {
        if isPaused {
            return "Paused · All payments blocked until resumed"
        }
        if dailyAutoApproveLimitUSDC == .zero || faceIDThresholdUSDC == .zero {
            return "Face ID required on every payment · Pause anytime"
        }
        return "Auto-approve up to \(Self.compactDollar(dailyAutoApproveLimitUSDC))/day · Face ID above \(Self.compactDollar(effectiveFaceIDThresholdUSDC)) · Pause anytime"
    }

    private static func compactDollar(_ amount: BaseUSDC) -> String {
        if amount.microUnits.isMultiple(of: 1_000_000) {
            return "$\(amount.microUnits / 1_000_000)"
        }
        return amount.formattedUSD
    }
}

public struct SpendPoliciesListResponse: Decodable, Sendable, Equatable {
    public let policies: [RegentSpendPolicy]
}

public struct SpendPolicySingleResponse: Decodable, Sendable, Equatable {
    public let policy: RegentSpendPolicy
}

public struct UpdateSpendPolicyRequest: Encodable, Sendable, Equatable {
    public let subjectId: String
    public let subjectName: String
    public let subjectKind: RegentSpendPolicy.SubjectKind
    public let dailyAutoApproveLimitMicroUSDC: UInt64
    public let faceIdThresholdMicroUSDC: UInt64
    public let isPaused: Bool

    public init(from policy: RegentSpendPolicy) {
        self.subjectId = policy.subjectId
        self.subjectName = policy.subjectName
        self.subjectKind = policy.subjectKind
        self.dailyAutoApproveLimitMicroUSDC = policy.dailyAutoApproveLimitUSDC.microUnits
        self.faceIdThresholdMicroUSDC = policy.faceIDThresholdUSDC.microUnits
        self.isPaused = policy.isPaused
    }
}

// MARK: - Unified Activity Ledger (/mobile/activity) & Safe CSV/JSON Export

public struct UnifiedActivityItem: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        case onramp
        case offramp
        case paymentRequest = "payment_request"
        case refill

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self).lowercased()
            switch raw {
            case "onramp", "coinbase_deposit", "deposit":
                self = .onramp
            case "offramp", "coinbase_cash_out", "cash_out":
                self = .offramp
            case "payment_request", "agent_approval", "agent_payment":
                self = .paymentRequest
            case "refill", "venice_refill", "boundless_refill", "cloak_refill":
                self = .refill
            default:
                self = .paymentRequest
            }
        }

        public var label: String {
            switch self {
            case .onramp: "Coinbase Deposit"
            case .offramp: "Cash Out"
            case .paymentRequest: "Agent Approval"
            case .refill: "Refill"
            }
        }

        public var filterTitle: String {
            switch self {
            case .onramp: "Deposits"
            case .offramp: "Cash Outs"
            case .paymentRequest: "Agents"
            case .refill: "Refills"
            }
        }

        public var systemSymbol: String {
            switch self {
            case .onramp: "plus.circle.fill"
            case .offramp: "arrow.down.left.circle.fill"
            case .paymentRequest: "checkmark.shield.fill"
            case .refill: "sparkles"
            }
        }
    }

    public enum Status: String, Codable, Sendable, Equatable {
        case pending
        case complete
        case failed
        case declined
        case expired

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self).lowercased()
            switch raw {
            case "pending", "submitted", "awaiting_checkout", "waiting":
                self = .pending
            case "complete", "completed", "paid", "settled":
                self = .complete
            case "failed":
                self = .failed
            case "declined":
                self = .declined
            case "expired":
                self = .expired
            default:
                self = .pending
            }
        }

        public var label: String {
            switch self {
            case .pending: "Pending"
            case .complete: "Complete"
            case .failed: "Failed"
            case .declined: "Declined"
            case .expired: "Expired"
            }
        }
    }

    public enum Direction: String, Codable, Sendable, Equatable {
        case `in`
        case out

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self).lowercased()
            self = (raw == "in" || raw == "inbound") ? .in : .out
        }

        public var signPrefix: String {
            switch self {
            case .in: "+"
            case .out: "−"
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String?
    public let status: Status
    public let direction: Direction
    public let amountUSDC: String
    public let amountMicroUSDC: UInt64?
    public let counterparty: String?
    public let txHash: String?
    public let baseScanUrl: String?
    public let timestamp: String

    public init(
        id: String,
        kind: Kind,
        title: String,
        subtitle: String? = nil,
        status: Status,
        direction: Direction,
        amountUSDC: String,
        amountMicroUSDC: UInt64? = nil,
        counterparty: String? = nil,
        txHash: String? = nil,
        baseScanUrl: String? = nil,
        timestamp: String
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.direction = direction
        self.amountUSDC = amountUSDC
        self.amountMicroUSDC = amountMicroUSDC ?? BaseUSDC.parse(amountUSDC, allowZero: true)?.microUnits
        self.counterparty = counterparty
        self.txHash = txHash
        self.baseScanUrl = baseScanUrl
        self.timestamp = timestamp
    }

    public var parsedDate: Date? {
        RegentsTimestamp.parse(timestamp)
    }

    public var parsedAmount: BaseUSDC? {
        if let amountMicroUSDC {
            return BaseUSDC(microUnits: amountMicroUSDC)
        }
        return BaseUSDC.parse(amountUSDC, allowZero: true)
    }

    public var formattedSignedAmount: String {
        let formatted = parsedAmount?.formattedUSD ?? "$\(amountUSDC)"
        return "\(direction.signPrefix)\(formatted)"
    }

    /// Strictly validated BaseScan transaction URL (`https://basescan.org/tx/0x<64 hex>`).
    /// Rejects non-HTTPS, unexpected hosts, or malformed transaction hashes.
    public var baseScanURL: URL? {
        if let raw = baseScanUrl, let validated = Self.validatedBaseScanURL(raw) {
            return validated
        }
        if let hash = txHash, Self.isValidTxHash(hash) {
            return URL(string: "https://basescan.org/tx/\(hash)")
        }
        return nil
    }

    public static func isValidTxHash(_ hash: String) -> Bool {
        guard hash.count == 66, hash.hasPrefix("0x") || hash.hasPrefix("0X") else { return false }
        return hash.utf8.dropFirst(2).allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0)
        }
    }

    public static func validatedBaseScanURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "basescan.org" || host == "www.basescan.org",
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, parts[0] == "tx", isValidTxHash(parts[1]) else { return nil }
        return url
    }

    /// Synthesizes local activity entries from existing RampTransaction and MobilePaymentRequest lists
    /// for offline resilience or immediate preview before the server ledger returns.
    public static func mergeLocal(
        ramps: [RampTransaction],
        requests: [MobilePaymentRequest]
    ) -> [UnifiedActivityItem] {
        var items: [UnifiedActivityItem] = []

        for ramp in ramps {
            let status: Status = switch ramp.status {
            case .complete: .complete
            case .failed: .failed
            case .expired: .expired
            case .awaitingCheckout, .pending, .transferRequired, .submitted: .pending
            }
            let kind: Kind = ramp.direction == .buy ? .onramp : .offramp
            let direction: Direction = ramp.direction == .buy ? .in : .out
            let amountText = ramp.settlement?.cryptoAmount ?? ramp.quote?.cryptoAmount ?? ramp.amount
            let title = ramp.direction == .buy
                ? (ramp.method == .applePay ? "Apple Pay Deposit" : "Coinbase Deposit")
                : "Coinbase Cash Out"
            items.append(UnifiedActivityItem(
                id: "ramp:\(ramp.id.uuidString.lowercased())",
                kind: kind,
                title: title,
                subtitle: ramp.method == .applePay ? "Guest Apple Pay · Base" : "Coinbase · Base",
                status: status,
                direction: direction,
                amountUSDC: amountText,
                counterparty: ramp.walletAddress.shortDisplay,
                txHash: ramp.transactionHash,
                baseScanUrl: ramp.explorerURL?.absoluteString,
                timestamp: ramp.createdAt
            ))
        }

        for req in requests {
            let status: Status = switch req.status {
            case .paid: .complete
            case .declined: .declined
            case .waiting: .pending
            }
            items.append(UnifiedActivityItem(
                id: "req:\(req.id)",
                kind: .paymentRequest,
                title: req.agentName,
                subtitle: req.note.isEmpty ? "Agent Base USDC request" : req.note,
                status: status,
                direction: .out,
                amountUSDC: req.amount,
                amountMicroUSDC: UInt64(req.amountRaw),
                counterparty: EVMAddress(req.to)?.shortDisplay ?? req.to,
                txHash: req.txHash,
                baseScanUrl: req.txHash.flatMap { Self.isValidTxHash($0) ? "https://basescan.org/tx/\($0)" : nil },
                timestamp: req.createdAt
            ))
        }

        return items.sorted { lhs, rhs in
            let lDate = lhs.parsedDate ?? .distantPast
            let rDate = rhs.parsedDate ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.id < rhs.id
        }
    }
}

public struct UnifiedActivityPage: Decodable, Sendable, Equatable {
    public let items: [UnifiedActivityItem]
    public let nextCursor: String?

    public init(items: [UnifiedActivityItem], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

public enum UnifiedActivityExporter {
    public static let csvColumns: [String] = [
        "id",
        "timestamp",
        "kind",
        "direction",
        "status",
        "title",
        "subtitle",
        "amountUSDC",
        "amountMicroUSDC",
        "counterparty",
        "txHash",
        "baseScanUrl",
    ]

    /// RFC 4180 CRLF CSV export with OWASP spreadsheet formula-injection neutralization.
    /// Matches `/mobile/activity?format=csv` column order exactly.
    public static func exportCSV(_ items: [UnifiedActivityItem]) -> String {
        var rows: [String] = [csvColumns.joined(separator: ",")]
        rows.reserveCapacity(items.count + 1)

        for item in items {
            let values: [String] = [
                item.id,
                item.timestamp,
                item.kind.rawValue,
                item.direction.rawValue,
                item.status.rawValue,
                item.title,
                item.subtitle ?? "",
                item.amountUSDC,
                item.amountMicroUSDC.map(String.init) ?? "",
                item.counterparty ?? "",
                item.txHash ?? "",
                item.baseScanURL?.absoluteString ?? "",
            ]
            rows.append(values.map(sanitizeCSVField).joined(separator: ","))
        }

        return rows.joined(separator: "\r\n") + "\r\n"
    }

    /// Escapes a single CSV cell per RFC 4180 and neutralizes formula injection (`=`, `+`, `-`, `@`, tab, CR),
    /// including payloads preceded by leading spaces or control characters.
    public static func sanitizeCSVField(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var safe = normalized

        if needsFormulaNeutralization(safe) {
            safe = "'" + safe
        }

        let needsQuotes = safe.contains(",")
            || safe.contains("\"")
            || safe.contains("\n")
            || safe.contains("\r")
            || normalized.hasPrefix(" ")
            || normalized.hasSuffix(" ")

        if needsQuotes {
            let escaped = safe.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return safe
    }

    private static func needsFormulaNeutralization(_ value: String) -> Bool {
        guard let first = value.first else { return false }
        let triggers: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]
        if triggers.contains(first) {
            return true
        }
        let trimmedLeading = value.drop(while: { $0 == " " || $0 == "\n" })
        if let firstNonSpace = trimmedLeading.first, triggers.contains(firstNonSpace) {
            return true
        }
        return false
    }

    /// Pretty-printed deterministic JSON export of activity items.
    public static func exportJSON(_ items: [UnifiedActivityItem]) throws -> String {
        struct ExportEnvelope: Encodable {
            let exportedAt: String
            let count: Int
            let items: [UnifiedActivityItem]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let payload = ExportEnvelope(
            exportedAt: RegentsTimestamp.format(Date()),
            count: items.count,
            items: items
        )
        let data = try encoder.encode(payload)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - QR Sign-In & Device-Link Approval (/mobile/qr-auth/*)

public struct RegentQRSignInChallenge: Codable, Sendable, Equatable, Identifiable {
    public enum Target: String, Codable, Sendable, Equatable {
        case regentsWeb = "regents_web"
        case cloakMac = "cloak_mac"

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Target(rawValue: raw) ?? .regentsWeb
        }

        public var displayTitle: String {
            switch self {
            case .regentsWeb: "regents.sh Web Sign-In"
            case .cloakMac: "Cloak on Mac Sign-In"
            }
        }

        public var systemSymbol: String {
            switch self {
            case .regentsWeb: "globe"
            case .cloakMac: "laptopcomputer"
            }
        }
    }

    public enum Status: String, Codable, Sendable, Equatable {
        case pending
        case approved
        case denied
        case expired

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Status(rawValue: raw) ?? .expired
        }
    }

    public enum Decision: String, Codable, Sendable, Equatable {
        case approve
        case deny
    }

    public var id: String { challengeId }
    public let challengeId: String
    public let target: Target
    public let origin: String
    public let deviceName: String?
    public let locationHint: String?
    public let expiresAt: String
    public let status: Status
    public let approvedAt: String?

    public init(
        challengeId: String,
        target: Target,
        origin: String,
        deviceName: String? = nil,
        locationHint: String? = nil,
        expiresAt: String,
        status: Status = .pending,
        approvedAt: String? = nil
    ) {
        self.challengeId = challengeId
        self.target = target
        self.origin = origin
        self.deviceName = deviceName
        self.locationHint = locationHint
        self.expiresAt = expiresAt
        self.status = status
        self.approvedAt = approvedAt
    }

    public var expirationDate: Date? {
        RegentsTimestamp.parse(expiresAt)
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        if status == .expired { return true }
        guard let exp = expirationDate else { return true }
        return now >= exp
    }

    public func canRespond(at now: Date = Date()) -> Bool {
        status == .pending && !isExpired(at: now)
    }

    public func remainingSeconds(at now: Date = Date()) -> Int {
        guard let exp = expirationDate else { return 0 }
        return max(0, Int(exp.timeIntervalSince(now).rounded(.down)))
    }
}

public struct QRAuthChallengeResponse: Decodable, Sendable, Equatable {
    public let challenge: RegentQRSignInChallenge
}

public struct QRAuthApproveRequest: Encodable, Sendable, Equatable {
    public let challengeId: String
    public let decision: RegentQRSignInChallenge.Decision
    public let deviceName: String?
    public let biometricVerified: Bool

    public init(
        challengeId: String,
        decision: RegentQRSignInChallenge.Decision,
        deviceName: String? = nil,
        biometricVerified: Bool
    ) {
        self.challengeId = challengeId
        self.decision = decision
        self.deviceName = deviceName
        self.biometricVerified = biometricVerified
    }
}

public struct QRAuthApproveResponse: Decodable, Sendable, Equatable {
    public let challenge: RegentQRSignInChallenge
    public let linkedDevice: RegentsPairedDevice?
}

// MARK: - Universal Privacy Mode State Machine (Preserves Individual Overrides)

public enum RegentPrivacySubsystem: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case balanceShield
    case appSwitcherCurtain
    case widgetMasking
    case cloakLocalOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .balanceShield: "Balance Privacy Shield"
        case .appSwitcherCurtain: "App Switcher Curtain"
        case .widgetMasking: "Mask Home & Lock Widgets"
        case .cloakLocalOnly: "Cloak Local-Only Routing"
        }
    }

    public var subtitle: String {
        switch self {
        case .balanceShield: "Hide Base USDC, agent balances, and Venice credits on screen."
        case .appSwitcherCurtain: "Blur screens in App Switcher and require Face ID lock."
        case .widgetMasking: "Replace widget figures with •••• on Home & Lock Screen."
        case .cloakLocalOnly: "Keep chats on-device with Inkling; block remote cloud AI."
        }
    }

    public var systemSymbol: String {
        switch self {
        case .balanceShield: "eye.slash"
        case .appSwitcherCurtain: "lock.app.dashed"
        case .widgetMasking: "rectangle.grid.2x2"
        case .cloakLocalOnly: "lock.iphone"
        }
    }
}

/// Pure, Codable state machine synchronizing Regents Mobile's 4 privacy shields under one
/// master "Privacy Mode" switch while preserving individual subsystem overrides.
public struct RegentUniversalPrivacyState: Codable, Equatable, Sendable {
    public struct Baseline: Codable, Equatable, Sendable {
        public var hideBalances: Bool
        public var appSwitcherCurtain: Bool
        public var maskWidgets: Bool
        public var cloakLocalOnly: Bool

        public init(
            hideBalances: Bool,
            appSwitcherCurtain: Bool,
            maskWidgets: Bool,
            cloakLocalOnly: Bool
        ) {
            self.hideBalances = hideBalances
            self.appSwitcherCurtain = appSwitcherCurtain
            self.maskWidgets = maskWidgets
            self.cloakLocalOnly = cloakLocalOnly
        }
    }

    public var isMasterEnabled: Bool
    public var hideBalances: Bool
    public var appSwitcherCurtain: Bool
    public var maskWidgets: Bool
    public var cloakLocalOnly: Bool
    public var savedBaseline: Baseline?
    public var overriddenSubsystems: Set<RegentPrivacySubsystem>

    public init(
        isMasterEnabled: Bool = false,
        hideBalances: Bool = false,
        appSwitcherCurtain: Bool = false,
        maskWidgets: Bool = false,
        cloakLocalOnly: Bool = false,
        savedBaseline: Baseline? = nil,
        overriddenSubsystems: Set<RegentPrivacySubsystem> = []
    ) {
        self.isMasterEnabled = isMasterEnabled
        self.hideBalances = hideBalances
        self.appSwitcherCurtain = appSwitcherCurtain
        self.maskWidgets = maskWidgets
        self.cloakLocalOnly = cloakLocalOnly
        self.savedBaseline = savedBaseline
        self.overriddenSubsystems = overriddenSubsystems
    }

    public func isEnabled(_ subsystem: RegentPrivacySubsystem) -> Bool {
        switch subsystem {
        case .balanceShield: hideBalances
        case .appSwitcherCurtain: appSwitcherCurtain
        case .widgetMasking: maskWidgets
        case .cloakLocalOnly: cloakLocalOnly
        }
    }

    public var activeCount: Int {
        RegentPrivacySubsystem.allCases.reduce(into: 0) { count, item in
            if isEnabled(item) { count += 1 }
        }
    }

    public var hasCustomOverrides: Bool {
        isMasterEnabled && !overriddenSubsystems.isEmpty
    }

    public var allowedConnectionsPolicy: AllowedConnectionsPolicy {
        cloakLocalOnly ? .localOnly : .cloudAllowed
    }

    public var statusSummary: String {
        if isMasterEnabled {
            if overriddenSubsystems.isEmpty && activeCount == RegentPrivacySubsystem.allCases.count {
                return "All 4 shields active"
            }
            return "\(activeCount) of 4 shields active · Custom override"
        }
        if activeCount == 0 {
            return "Standard posture"
        }
        return "\(activeCount) of 4 shields active"
    }

    /// Engages or disengages the master Privacy Mode switch.
    /// Turning ON snapshots current individual preferences and engages all 4 shields (unless previously overridden? Engaging master always activates all 4 and clears overrides).
    /// Turning OFF restores the saved pre-Privacy-Mode baseline while preserving any subsystem the user turned off manually.
    public mutating func setMasterEnabled(_ enabled: Bool) {
        guard enabled != isMasterEnabled else { return }
        if enabled {
            savedBaseline = Baseline(
                hideBalances: hideBalances,
                appSwitcherCurtain: appSwitcherCurtain,
                maskWidgets: maskWidgets,
                cloakLocalOnly: cloakLocalOnly
            )
            isMasterEnabled = true
            hideBalances = true
            appSwitcherCurtain = true
            maskWidgets = true
            cloakLocalOnly = true
            overriddenSubsystems.removeAll()
        } else {
            isMasterEnabled = false
            if let baseline = savedBaseline {
                hideBalances = overriddenSubsystems.contains(.balanceShield) ? hideBalances : baseline.hideBalances
                appSwitcherCurtain = overriddenSubsystems.contains(.appSwitcherCurtain) ? appSwitcherCurtain : baseline.appSwitcherCurtain
                maskWidgets = overriddenSubsystems.contains(.widgetMasking) ? maskWidgets : baseline.maskWidgets
                cloakLocalOnly = overriddenSubsystems.contains(.cloakLocalOnly) ? cloakLocalOnly : baseline.cloakLocalOnly
            } else {
                hideBalances = false
                appSwitcherCurtain = false
                maskWidgets = false
                cloakLocalOnly = false
            }
            savedBaseline = nil
            overriddenSubsystems.removeAll()
        }
    }

    /// Updates an individual subsystem without breaking synchronization or clobbering other overrides.
    public mutating func setSubsystem(_ subsystem: RegentPrivacySubsystem, enabled: Bool) {
        switch subsystem {
        case .balanceShield: hideBalances = enabled
        case .appSwitcherCurtain: appSwitcherCurtain = enabled
        case .widgetMasking: maskWidgets = enabled
        case .cloakLocalOnly: cloakLocalOnly = enabled
        }

        if isMasterEnabled {
            if !enabled {
                overriddenSubsystems.insert(subsystem)
            } else {
                overriddenSubsystems.remove(subsystem)
            }
            // If every single shield was individually turned off, step master switch down cleanly.
            if activeCount == 0 {
                isMasterEnabled = false
                savedBaseline = nil
                overriddenSubsystems.removeAll()
            }
        } else if activeCount == RegentPrivacySubsystem.allCases.count {
            // All 4 shields manually turned on: reflect synchronized Privacy Mode without losing individual intent.
            isMasterEnabled = true
            overriddenSubsystems.removeAll()
        }
    }
}
