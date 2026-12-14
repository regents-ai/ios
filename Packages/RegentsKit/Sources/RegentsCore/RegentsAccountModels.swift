import Foundation

// MARK: - Unified Regents Account Summary (GET /mobile/account)

public struct KeyfleetKeyBadge: Codable, Sendable, Equatable, Identifiable {
    public let id, label: String
    public let verified: Bool
    public let fingerprint: String?

    public init(id: String, label: String, verified: Bool, fingerprint: String? = nil) {
        self.id = id; self.label = label; self.verified = verified; self.fingerprint = fingerprint
    }

    public var shortFingerprint: String? {
        guard let fingerprint, !fingerprint.isEmpty else { return nil }
        return fingerprint.count <= 14 ? fingerprint : "\(fingerprint.prefix(6))…\(fingerprint.suffix(6))"
    }
}

public struct RegentsLinkedWallet: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable, FallbackRawDecodable {
        case smartAccount = "smart_account", embedded, external, agent, hardware
        public static let fallbackCase: Self = .external
        private var meta: (label: String, symbol: String) {
            switch self {
            case .smartAccount: ("Smart Account", "wallet.bifold.fill")
            case .embedded: ("Embedded Wallet", "iphone")
            case .external: ("External Wallet", "link")
            case .agent: ("Agent Wallet", "cpu")
            case .hardware: ("Hardware Key", "key.horizontal.fill")
            }
        }
        public var displayLabel: String { meta.label }
        public var systemSymbol: String { meta.symbol }
    }

    public var id: String { "\(address.lowercased()):\(kind.rawValue)" }
    public let address, label: String
    public let kind: Kind
    public let chainId: Int?
    public let isPrimary: Bool

    public init(address: String, label: String, kind: Kind, chainId: Int? = Int(BaseChain.chainID), isPrimary: Bool = false) {
        self.address = address; self.label = label; self.kind = kind; self.chainId = chainId; self.isPrimary = isPrimary
    }
    public var shortAddress: String { EVMAddress(address)?.shortDisplay ?? address }
}

public struct RegentsPairedDevice: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable, FallbackRawDecodable {
        case iphone, cloakMac = "cloak_mac", agent, web
        public static let fallbackCase: Self = .web
        private var meta: (label: String, symbol: String) {
            switch self {
            case .iphone: ("iPhone", "iphone"); case .cloakMac: ("Cloak Desktop", "desktopcomputer")
            case .agent: ("Regent Agent", "cpu"); case .web: ("regents.sh Web", "globe")
            }
        }
        public var displayLabel: String { meta.label }
        public var systemSymbol: String { meta.symbol }
    }

    public let id, name, pairedAt: String
    public let kind: Kind
    public let lastSeenAt: String?
    public let platform: String?
    public let tailscaleOrigin: String?
    public let fingerprint: String?
    public let boxPubKeyB64Url: String?
    public let activeAtKeyboard: Bool?

    public init(
        id: String, name: String, kind: Kind, lastSeenAt: String? = nil, pairedAt: String,
        platform: String? = nil, tailscaleOrigin: String? = nil, fingerprint: String? = nil,
        boxPubKeyB64Url: String? = nil, activeAtKeyboard: Bool? = nil
    ) {
        self.id = id; self.name = name; self.kind = kind; self.lastSeenAt = lastSeenAt; self.pairedAt = pairedAt
        self.platform = platform; self.tailscaleOrigin = tailscaleOrigin; self.fingerprint = fingerprint
        self.boxPubKeyB64Url = boxPubKeyB64Url; self.activeAtKeyboard = activeAtKeyboard
    }

    public var lastSeenDate: Date? { RegentsTimestamp.parse(lastSeenAt) }
    public var pairedDate: Date? { RegentsTimestamp.parse(pairedAt) }
}

public struct RegentsAccountSummary: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable, Equatable, FallbackRawDecodable {
        case regentsBridge = "regents_bridge", localFallback = "local_fallback"
        public static let fallbackCase: Self = .localFallback
    }

    public let handle, privyUserId: String
    public let displayName, primarySmartAccount, activeSignerAddress: String?
    public let keyfleetKey: KeyfleetKeyBadge?
    public let linkedWallets: [RegentsLinkedWallet]
    public let pairedDevices: [RegentsPairedDevice]
    public let source: Source

    public init(
        handle: String, displayName: String? = nil, privyUserId: String, keyfleetKey: KeyfleetKeyBadge? = nil,
        primarySmartAccount: String? = nil, activeSignerAddress: String? = nil,
        linkedWallets: [RegentsLinkedWallet] = [], pairedDevices: [RegentsPairedDevice] = [],
        source: Source = .regentsBridge
    ) {
        self.handle = handle; self.displayName = displayName; self.privyUserId = privyUserId; self.keyfleetKey = keyfleetKey
        self.primarySmartAccount = primarySmartAccount; self.activeSignerAddress = activeSignerAddress
        self.linkedWallets = linkedWallets; self.pairedDevices = pairedDevices; self.source = source
    }

    /// Reconciles the server summary with the local iOS Coinbase CDP Smart Account signer so
    /// cross-surface wallets (Android Embedded EOA, Web Wallet) display side-by-side without
    /// clobbering the active iOS CDP signer.
    public func reconcilingLocalSigner(smartAccount: EVMAddress?, ownerEOA: EVMAddress? = nil) -> Self {
        var seen = Set<String>()
        var merged: [RegentsLinkedWallet] = []
        let canonicalPrimary = primarySmartAccount ?? smartAccount?.rawValue

        func appendUnique(_ wallet: RegentsLinkedWallet) {
            let key = wallet.address.lowercased()
            guard seen.insert(key).inserted else { return }
            merged.append(wallet)
        }

        if let smartAccount {
            let existing = linkedWallets.first { $0.address.lowercased() == smartAccount.lowercased }
            let label = existing?.label.trimmedOrNil ?? "iOS Smart Account (CDP)"
            appendUnique(RegentsLinkedWallet(
                address: smartAccount.rawValue,
                label: label,
                kind: .smartAccount,
                chainId: existing?.chainId ?? Int(BaseChain.chainID),
                isPrimary: canonicalPrimary?.lowercased() == smartAccount.lowercased
            ))
        }

        for wallet in linkedWallets {
            let normalizedLabel: String = {
                let trimmed = wallet.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                if wallet.kind == .smartAccount && (lower.isEmpty || lower == "primary smart account" || lower == "smart account") {
                    return "iOS Smart Account (CDP)"
                }
                if wallet.kind == .embedded && (lower.isEmpty || lower == "embedded wallet") {
                    return "Android Embedded Wallet"
                }
                if wallet.kind == .external && (lower.isEmpty || lower == "external wallet" || lower == "primary wallet") {
                    return "Web Wallet"
                }
                return trimmed
            }()
            appendUnique(RegentsLinkedWallet(
                address: wallet.address,
                label: normalizedLabel,
                kind: wallet.kind,
                chainId: wallet.chainId,
                isPrimary: canonicalPrimary.map { $0.lowercased() == wallet.address.lowercased() } ?? wallet.isPrimary
            ))
        }

        if let ownerEOA {
            appendUnique(RegentsLinkedWallet(
                address: ownerEOA.rawValue,
                label: "iOS Signer Owner (CDP)",
                kind: .embedded,
                chainId: Int(BaseChain.chainID),
                isPrimary: false
            ))
        }

        return Self(
            handle: handle,
            displayName: displayName,
            privyUserId: privyUserId,
            keyfleetKey: keyfleetKey,
            primarySmartAccount: canonicalPrimary,
            activeSignerAddress: smartAccount?.rawValue ?? activeSignerAddress,
            linkedWallets: merged,
            pairedDevices: pairedDevices,
            source: source
        )
    }

    public var formattedHandle: String {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        return bare.isEmpty ? "@regent" : "@\(bare)"
    }
    public var resolvedTitle: String { displayName?.trimmedOrNil ?? formattedHandle }
    public var hasVerifiedKeyfleetKey: Bool { keyfleetKey?.verified == true }
    public var shortPrimarySmartAccount: String? { primarySmartAccount.map { EVMAddress($0)?.shortDisplay ?? $0 } }
    public var linkedWalletsCount: Int { linkedWallets.count }
    public var pairedDevicesCount: Int { pairedDevices.count }
}

public struct RegentsAccountResponse: Decodable, Sendable, Equatable { public let account: RegentsAccountSummary }

// MARK: - Spend Guardrails Policy & Fail-Closed Evaluator

public enum SpendPolicyDecision: Equatable, Sendable {
    public enum WireCode: String, Codable, Sendable, Equatable { case autoApprove = "auto_approve", requireFaceID = "require_face_id", deny }
    public enum FaceIDReason: String, Codable, Sendable, Equatable {
        case missingPolicy = "missing_policy", autoApproveDisabled = "auto_approve_disabled"
        case exceedsFaceIDThreshold = "exceeds_face_id_threshold", exceedsDailyAutoApproveLimit = "exceeds_daily_auto_approve_limit"
    }
    public enum DenialReason: String, Codable, Sendable, Equatable {
        case policyPaused = "policy_paused", invalidAmount = "invalid_amount", dailyOverflow = "daily_overflow"
    }

    case autoApprove(remainingDailyUSDC: BaseUSDC), requireFaceID(reason: FaceIDReason), deny(reason: DenialReason)

    public var wireCode: WireCode { switch self { case .autoApprove: .autoApprove; case .requireFaceID: .requireFaceID; case .deny: .deny } }
    public var allowsAutoApprove: Bool { if case .autoApprove = self { true } else { false } }
    public var requiresFaceID: Bool { if case .requireFaceID = self { true } else { false } }
    public var isDenied: Bool { if case .deny = self { true } else { false } }
}

public struct RegentSpendPolicy: Codable, Sendable, Equatable, Identifiable {
    public enum SubjectKind: String, Codable, Sendable, Equatable, FallbackRawDecodable {
        case agent, cloakMac = "cloak_mac"
        public static let fallbackCase: Self = .agent
        public var displayLabel: String { self == .agent ? "Paired Agent" : "Cloak Desktop" }
        public var systemSymbol: String { self == .agent ? "cpu" : "laptopcomputer" }
    }

    public struct Preset: Identifiable, Equatable, Sendable {
        public let id, title, subtitle: String
        public let dailyAutoApproveLimitUSDC, faceIDThresholdUSDC: BaseUSDC

        public init(id: String, title: String, subtitle: String, dailyAutoApproveLimitUSDC: BaseUSDC, faceIDThresholdUSDC: BaseUSDC) {
            self.id = id; self.title = title; self.subtitle = subtitle
            self.dailyAutoApproveLimitUSDC = dailyAutoApproveLimitUSDC; self.faceIDThresholdUSDC = faceIDThresholdUSDC
        }

        public static let alwaysAsk = Preset(id: "always-ask", title: "Always Face ID", subtitle: "$0 auto-approve", dailyAutoApproveLimitUSDC: .zero, faceIDThresholdUSDC: .zero)
        public static let cautious = Preset(id: "cautious-5", title: "$5 / day", subtitle: "Face ID above $5", dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 5_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 5_000_000))
        public static let everyday = Preset(id: "everyday-25", title: "$25 / day", subtitle: "Face ID above $10", dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 25_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 10_000_000))
        public static let active = Preset(id: "active-100", title: "$100 / day", subtitle: "Face ID above $25", dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: 100_000_000), faceIDThresholdUSDC: BaseUSDC(microUnits: 25_000_000))
        public static let allPresets: [Preset] = [.alwaysAsk, .cautious, .everyday, .active]
    }

    public var id: String { subjectId }
    public let subjectId, subjectName, updatedAt: String
    public let subjectKind: SubjectKind
    public var dailyAutoApproveLimitUSDC, faceIDThresholdUSDC, spentTodayUSDC: BaseUSDC
    public var isPaused: Bool
    public let resetAt: String?

    enum CodingKeys: String, CodingKey {
        case subjectId, subjectName, subjectKind, isPaused, updatedAt, resetAt
        case dailyAutoApproveLimitMicroUSDC, faceIdThresholdMicroUSDC, spentTodayMicroUSDC
    }

    public init(
        subjectId: String, subjectName: String, subjectKind: SubjectKind = .agent,
        dailyAutoApproveLimitUSDC: BaseUSDC, faceIDThresholdUSDC: BaseUSDC,
        spentTodayUSDC: BaseUSDC = .zero, isPaused: Bool = false,
        updatedAt: String = RegentsTimestamp.format(Date()), resetAt: String? = nil
    ) {
        self.subjectId = subjectId; self.subjectName = subjectName; self.subjectKind = subjectKind
        self.dailyAutoApproveLimitUSDC = dailyAutoApproveLimitUSDC; self.faceIDThresholdUSDC = faceIDThresholdUSDC
        self.spentTodayUSDC = spentTodayUSDC; self.isPaused = isPaused; self.updatedAt = updatedAt; self.resetAt = resetAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subjectId = try c.decode(String.self, forKey: .subjectId); subjectName = try c.decode(String.self, forKey: .subjectName)
        subjectKind = try c.decodeIfPresent(SubjectKind.self, forKey: .subjectKind) ?? .agent
        dailyAutoApproveLimitUSDC = try Self.decodeMicroUSDC(from: c, forKey: .dailyAutoApproveLimitMicroUSDC)
        faceIDThresholdUSDC = try Self.decodeMicroUSDC(from: c, forKey: .faceIdThresholdMicroUSDC)
        spentTodayUSDC = try Self.decodeMicroUSDC(from: c, forKey: .spentTodayMicroUSDC, defaultIfMissing: .zero)
        isPaused = try c.decode(Bool.self, forKey: .isPaused); updatedAt = try c.decode(String.self, forKey: .updatedAt)
        resetAt = try c.decodeIfPresent(String.self, forKey: .resetAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(subjectId, forKey: .subjectId); try c.encode(subjectName, forKey: .subjectName); try c.encode(subjectKind, forKey: .subjectKind)
        try c.encode(dailyAutoApproveLimitUSDC.microUnits, forKey: .dailyAutoApproveLimitMicroUSDC)
        try c.encode(faceIDThresholdUSDC.microUnits, forKey: .faceIdThresholdMicroUSDC)
        try c.encode(spentTodayUSDC.microUnits, forKey: .spentTodayMicroUSDC)
        try c.encode(isPaused, forKey: .isPaused); try c.encode(updatedAt, forKey: .updatedAt); try c.encodeIfPresent(resetAt, forKey: .resetAt)
    }

    private static func decodeMicroUSDC(from c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys, defaultIfMissing: BaseUSDC? = nil) throws -> BaseUSDC {
        if let value = try? c.decode(UInt64.self, forKey: key) { return BaseUSDC(microUnits: value) }
        if let signed = try? c.decode(Int64.self, forKey: key) {
            guard signed >= 0 else { throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Micro-USDC value must be non-negative") }
            return BaseUSDC(microUnits: UInt64(signed))
        }
        if let raw = try? c.decode(String.self, forKey: key), let parsed = UInt64(raw) { return BaseUSDC(microUnits: parsed) }
        if let defaultIfMissing, !c.contains(key) { return defaultIfMissing }
        throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Expected non-negative micro-USDC integer for \(key.stringValue)")
    }

    public static func evaluate(_ policy: RegentSpendPolicy?, amountUSDC: BaseUSDC) -> SpendPolicyDecision {
        guard amountUSDC.microUnits > 0 else { return .deny(reason: .invalidAmount) }
        return policy?.evaluate(amountUSDC: amountUSDC) ?? .requireFaceID(reason: .missingPolicy)
    }

    public func evaluate(amountUSDC: BaseUSDC) -> SpendPolicyDecision {
        guard !isPaused else { return .deny(reason: .policyPaused) }
        guard amountUSDC.microUnits > 0 else { return .deny(reason: .invalidAmount) }
        guard dailyAutoApproveLimitUSDC.microUnits > 0, faceIDThresholdUSDC.microUnits > 0 else { return .requireFaceID(reason: .autoApproveDisabled) }
        if amountUSDC > faceIDThresholdUSDC { return .requireFaceID(reason: .exceedsFaceIDThreshold) }
        let (projected, overflow) = spentTodayUSDC.microUnits.addingReportingOverflow(amountUSDC.microUnits)
        if overflow { return .deny(reason: .dailyOverflow) }
        if projected > dailyAutoApproveLimitUSDC.microUnits { return .requireFaceID(reason: .exceedsDailyAutoApproveLimit) }
        return .autoApprove(remainingDailyUSDC: BaseUSDC(microUnits: dailyAutoApproveLimitUSDC.microUnits - projected))
    }

    public func evaluate(amountString: String) -> SpendPolicyDecision {
        guard !isPaused else { return .deny(reason: .policyPaused) }
        return BaseUSDC.parse(amountString).map { evaluate(amountUSDC: $0) } ?? .deny(reason: .invalidAmount)
    }

    public var remainingDailyAutoApproveUSDC: BaseUSDC { dailyAutoApproveLimitUSDC.subtractingClamped(spentTodayUSDC) }
    public var effectiveFaceIDThresholdUSDC: BaseUSDC { min(faceIDThresholdUSDC, dailyAutoApproveLimitUSDC) }
    public var dailyUtilizationFraction: Double {
        dailyAutoApproveLimitUSDC.microUnits > 0
            ? min(max(Double(spentTodayUSDC.microUnits) / Double(dailyAutoApproveLimitUSDC.microUnits), 0.0), 1.0)
            : (spentTodayUSDC.microUnits > 0 ? 1.0 : 0.0)
    }
    public var resetDate: Date? { RegentsTimestamp.parse(resetAt) }

    public var humanRuleSummary: String {
        if isPaused { return "Paused · All payments blocked until resumed" }
        if dailyAutoApproveLimitUSDC == .zero || faceIDThresholdUSDC == .zero { return "Face ID required on every payment · Pause anytime" }
        return "Auto-approve up to \(Self.compactDollar(dailyAutoApproveLimitUSDC))/day · Face ID above \(Self.compactDollar(effectiveFaceIDThresholdUSDC)) · Pause anytime"
    }

    private static func compactDollar(_ amount: BaseUSDC) -> String {
        amount.microUnits.isMultiple(of: 1_000_000) ? "$\(amount.microUnits / 1_000_000)" : amount.formattedUSD
    }
}

public struct SpendPoliciesListResponse: Decodable, Sendable, Equatable { public let policies: [RegentSpendPolicy] }
public struct SpendPolicySingleResponse: Decodable, Sendable, Equatable { public let policy: RegentSpendPolicy }

public struct UpdateSpendPolicyRequest: Encodable, Sendable, Equatable {
    public let subjectId, subjectName: String
    public let subjectKind: RegentSpendPolicy.SubjectKind
    public let dailyAutoApproveLimitMicroUSDC, faceIdThresholdMicroUSDC: UInt64
    public let isPaused: Bool

    public init(from policy: RegentSpendPolicy) {
        subjectId = policy.subjectId; subjectName = policy.subjectName; subjectKind = policy.subjectKind
        dailyAutoApproveLimitMicroUSDC = policy.dailyAutoApproveLimitUSDC.microUnits
        faceIdThresholdMicroUSDC = policy.faceIDThresholdUSDC.microUnits; isPaused = policy.isPaused
    }
}

// MARK: - Unified Activity Ledger & Safe CSV/JSON Export

public struct UnifiedActivityItem: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        case onramp, offramp, paymentRequest = "payment_request", refill

        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self).lowercased() {
            case "onramp", "coinbase_deposit", "deposit": self = .onramp
            case "offramp", "coinbase_cash_out", "cash_out": self = .offramp
            case "refill", "venice_refill", "boundless_refill", "cloak_refill": self = .refill
            default: self = .paymentRequest
            }
        }

        private var meta: (label: String, filter: String, symbol: String) {
            switch self {
            case .onramp: ("Coinbase Deposit", "Deposits", "plus.circle.fill")
            case .offramp: ("Cash Out", "Cash Outs", "arrow.down.left.circle.fill")
            case .paymentRequest: ("Agent Approval", "Agents", "checkmark.shield.fill")
            case .refill: ("Refill", "Refills", "sparkles")
            }
        }
        public var label: String { meta.label }
        public var filterTitle: String { meta.filter }
        public var systemSymbol: String { meta.symbol }
    }

    public enum Status: String, Codable, Sendable, Equatable {
        case pending, complete, failed, declined, expired
        public init(from decoder: any Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self).lowercased() {
            case "complete", "completed", "paid", "settled": self = .complete
            case "failed": self = .failed; case "declined": self = .declined; case "expired": self = .expired
            default: self = .pending
            }
        }
        public var label: String { rawValue.capitalized }
    }

    public enum Direction: String, Codable, Sendable, Equatable {
        case `in`, out
        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self).lowercased()
            self = (raw == "in" || raw == "inbound") ? .in : .out
        }
        public var signPrefix: String { self == .in ? "+" : "−" }
    }

    public let id, title, amountUSDC, timestamp: String
    public let kind: Kind
    public let subtitle, counterparty, txHash, baseScanUrl: String?
    public let status: Status
    public let direction: Direction
    public let amountMicroUSDC: UInt64?

    public init(
        id: String, kind: Kind, title: String, subtitle: String? = nil, status: Status, direction: Direction,
        amountUSDC: String, amountMicroUSDC: UInt64? = nil, counterparty: String? = nil, txHash: String? = nil,
        baseScanUrl: String? = nil, timestamp: String
    ) {
        self.id = id; self.kind = kind; self.title = title; self.subtitle = subtitle; self.status = status
        self.direction = direction; self.amountUSDC = amountUSDC
        self.amountMicroUSDC = amountMicroUSDC ?? BaseUSDC.parse(amountUSDC, allowZero: true)?.microUnits
        self.counterparty = counterparty; self.txHash = txHash; self.baseScanUrl = baseScanUrl; self.timestamp = timestamp
    }

    public var parsedDate: Date? {
        guard let date = RegentsTimestamp.parse(timestamp), date.timeIntervalSince1970 > 86_400 else { return nil }
        return date
    }
    public var parsedAmount: BaseUSDC? { amountMicroUSDC.map(BaseUSDC.init(microUnits:)) ?? BaseUSDC.parse(amountUSDC, allowZero: true) }
    public var formattedSignedAmount: String { "\(direction.signPrefix)\(parsedAmount?.formattedUSD ?? "$\(amountUSDC)")" }

    public var baseScanURL: URL? {
        if let baseScanUrl, let validated = Self.validatedBaseScanURL(baseScanUrl) { return validated }
        if let txHash, Self.isValidTxHash(txHash) { return URL(string: "https://basescan.org/tx/\(txHash)") }
        return nil
    }

    public static func isValidTxHash(_ hash: String) -> Bool { hash.isValidTxHashHex }

    public static func validatedBaseScanURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host == "basescan.org" || host == "www.basescan.org",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, parts[0] == "tx", isValidTxHash(parts[1]) else { return nil }
        return url
    }

    public static func mergeLocal(ramps: [RampTransaction], requests: [MobilePaymentRequest]) -> [UnifiedActivityItem] {
        var items = ramps.map { ramp in
            let status: Status = switch ramp.status {
            case .complete: .complete; case .failed: .failed; case .expired: .expired
            case .awaitingCheckout, .pending, .transferRequired, .submitted: .pending
            }
            let title = ramp.direction == .buy ? (ramp.method == .applePay ? "Apple Pay Deposit" : "Coinbase Deposit") : "Coinbase Cash Out"
            return UnifiedActivityItem(
                id: "ramp:\(ramp.id.uuidString.lowercased())", kind: ramp.direction == .buy ? .onramp : .offramp,
                title: title, subtitle: ramp.method == .applePay ? "Guest Apple Pay · Base" : "Coinbase · Base",
                status: status, direction: ramp.direction == .buy ? .in : .out,
                amountUSDC: ramp.settlement?.cryptoAmount ?? ramp.quote?.cryptoAmount ?? ramp.amount,
                counterparty: ramp.walletAddress.shortDisplay, txHash: ramp.transactionHash,
                baseScanUrl: ramp.explorerURL?.absoluteString, timestamp: ramp.createdAt
            )
        }
        items += requests.map { req in
            let status: Status = switch req.status { case .paid: .complete; case .declined: .declined; case .waiting: .pending }
            return UnifiedActivityItem(
                id: "req:\(req.id)", kind: .paymentRequest, title: req.agentName,
                subtitle: req.note.isEmpty ? "Agent Base USDC request" : req.note,
                status: status, direction: .out, amountUSDC: req.amount, amountMicroUSDC: UInt64(req.amountRaw),
                counterparty: EVMAddress(req.to)?.shortDisplay ?? req.to, txHash: req.txHash,
                baseScanUrl: req.txHash.flatMap { isValidTxHash($0) ? "https://basescan.org/tx/\($0)" : nil }, timestamp: req.createdAt
            )
        }
        return items.sorted {
            let l = $0.parsedDate ?? .distantPast, r = $1.parsedDate ?? .distantPast
            return l != r ? l > r : $0.id < $1.id
        }
    }
}

public struct UnifiedActivityPage: Decodable, Sendable, Equatable {
    public let items: [UnifiedActivityItem]
    public let nextCursor: String?
    public init(items: [UnifiedActivityItem], nextCursor: String? = nil) { self.items = items; self.nextCursor = nextCursor }
}

public enum UnifiedActivityExporter {
    public static let csvColumns: [String] = [
        "id", "timestamp", "kind", "direction", "status", "title", "subtitle",
        "amountUSDC", "amountMicroUSDC", "counterparty", "txHash", "baseScanUrl",
    ]

    public static func exportCSV(_ items: [UnifiedActivityItem]) -> String {
        var rows = [csvColumns.joined(separator: ",")]
        rows.reserveCapacity(items.count + 1)
        for item in items {
            let values = [
                item.id, item.timestamp, item.kind.rawValue, item.direction.rawValue, item.status.rawValue,
                item.title, item.subtitle ?? "", item.amountUSDC, item.amountMicroUSDC.map(String.init) ?? "",
                item.counterparty ?? "", item.txHash ?? "", item.baseScanURL?.absoluteString ?? "",
            ]
            rows.append(values.map(sanitizeCSVField).joined(separator: ","))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    public static func sanitizeCSVField(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var safe = normalized
        if needsFormulaNeutralization(safe) { safe = "'" + safe }
        let needsQuotes = safe.contains(",") || safe.contains("\"") || safe.contains("\n") || safe.contains("\r")
            || normalized.hasPrefix(" ") || normalized.hasSuffix(" ")
        return needsQuotes ? "\"\(safe.replacingOccurrences(of: "\"", with: "\"\""))\"" : safe
    }

    private static func needsFormulaNeutralization(_ value: String) -> Bool {
        let triggers: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]
        if let first = value.first, triggers.contains(first) { return true }
        return value.drop(while: { $0 == " " || $0 == "\n" }).first.map(triggers.contains) ?? false
    }

    public static func exportJSON(_ items: [UnifiedActivityItem]) throws -> String {
        struct ExportEnvelope: Encodable { let exportedAt: String; let count: Int; let items: [UnifiedActivityItem] }
        let data = try RegentsJSON.encodePrettySortedKeys(ExportEnvelope(exportedAt: RegentsTimestamp.format(Date()), count: items.count, items: items))
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - QR Sign-In & Device-Link Approval

public struct RegentQRSignInChallenge: Codable, Sendable, Equatable, Identifiable {
    public enum Target: String, Codable, Sendable, Equatable, FallbackRawDecodable {
        case regentsWeb = "regents_web", cloakMac = "cloak_mac"
        public static let fallbackCase: Self = .regentsWeb
        public var displayTitle: String { self == .regentsWeb ? "regents.sh Web Sign-In" : "Cloak Desktop Sign-In" }
        public var systemSymbol: String { self == .regentsWeb ? "globe" : "laptopcomputer" }
    }

    public enum Status: String, Codable, Sendable, Equatable, FallbackRawDecodable {
        case pending, approved, denied, expired
        public static let fallbackCase: Self = .expired
    }

    public enum Decision: String, Codable, Sendable, Equatable { case approve, deny }

    public var id: String { challengeId }
    public let challengeId, origin, expiresAt: String
    public let target: Target
    public let deviceName, locationHint, approvedAt: String?
    public let status: Status

    public init(
        challengeId: String, target: Target, origin: String, deviceName: String? = nil,
        locationHint: String? = nil, expiresAt: String, status: Status = .pending, approvedAt: String? = nil
    ) {
        self.challengeId = challengeId; self.target = target; self.origin = origin; self.deviceName = deviceName
        self.locationHint = locationHint; self.expiresAt = expiresAt; self.status = status; self.approvedAt = approvedAt
    }

    public var expirationDate: Date? { RegentsTimestamp.parse(expiresAt) }
    public func isExpired(at now: Date = Date()) -> Bool { status == .expired || (expirationDate.map { now >= $0 } ?? true) }
    public func canRespond(at now: Date = Date()) -> Bool { status == .pending && !isExpired(at: now) }
    public func remainingSeconds(at now: Date = Date()) -> Int { expirationDate.map { max(0, Int($0.timeIntervalSince(now).rounded(.down))) } ?? 0 }
}

public struct QRAuthChallengeResponse: Decodable, Sendable, Equatable { public let challenge: RegentQRSignInChallenge }

public struct QRAuthApproveRequest: Encodable, Sendable, Equatable {
    public let challengeId: String
    public let decision: RegentQRSignInChallenge.Decision
    public let deviceName: String?
    public let biometricVerified: Bool

    public init(challengeId: String, decision: RegentQRSignInChallenge.Decision, deviceName: String? = nil, biometricVerified: Bool) {
        self.challengeId = challengeId; self.decision = decision; self.deviceName = deviceName; self.biometricVerified = biometricVerified
    }
}

public struct QRAuthApproveResponse: Decodable, Sendable, Equatable {
    public let challenge: RegentQRSignInChallenge
    public let linkedDevice: RegentsPairedDevice?
}

// MARK: - Universal Privacy Mode State Machine

public enum RegentPrivacySubsystem: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case balanceShield, appSwitcherCurtain, widgetMasking, cloakLocalOnly
    public var id: String { rawValue }

    private var meta: (title: String, subtitle: String, symbol: String) {
        switch self {
        case .balanceShield: ("Balance Privacy Shield", "Hide Base USDC, agent balances, and Venice credits on screen.", "eye.slash")
        case .appSwitcherCurtain: ("App Switcher Curtain", "Blur screens in App Switcher and require Face ID lock.", "lock.app.dashed")
        case .widgetMasking: ("Mask Home & Lock Widgets", "Replace widget figures with •••• on Home & Lock Screen.", "rectangle.grid.2x2")
        case .cloakLocalOnly: ("Cloak Local-Only Routing", "Keep chats on-device; block remote cloud AI.", "lock.iphone")
        }
    }
    public var title: String { meta.title }
    public var subtitle: String { meta.subtitle }
    public var systemSymbol: String { meta.symbol }
}

public struct RegentUniversalPrivacyState: Codable, Equatable, Sendable {
    public struct Baseline: Codable, Equatable, Sendable {
        public var hideBalances, appSwitcherCurtain, maskWidgets, cloakLocalOnly: Bool
        public init(hideBalances: Bool, appSwitcherCurtain: Bool, maskWidgets: Bool, cloakLocalOnly: Bool) {
            self.hideBalances = hideBalances; self.appSwitcherCurtain = appSwitcherCurtain
            self.maskWidgets = maskWidgets; self.cloakLocalOnly = cloakLocalOnly
        }
    }

    public var isMasterEnabled, hideBalances, appSwitcherCurtain, maskWidgets, cloakLocalOnly: Bool
    public var savedBaseline: Baseline?
    public var overriddenSubsystems: Set<RegentPrivacySubsystem>

    public init(
        isMasterEnabled: Bool = false, hideBalances: Bool = false, appSwitcherCurtain: Bool = false,
        maskWidgets: Bool = false, cloakLocalOnly: Bool = false, savedBaseline: Baseline? = nil,
        overriddenSubsystems: Set<RegentPrivacySubsystem> = []
    ) {
        self.isMasterEnabled = isMasterEnabled; self.hideBalances = hideBalances; self.appSwitcherCurtain = appSwitcherCurtain
        self.maskWidgets = maskWidgets; self.cloakLocalOnly = cloakLocalOnly
        self.savedBaseline = savedBaseline; self.overriddenSubsystems = overriddenSubsystems
    }

    public func isEnabled(_ subsystem: RegentPrivacySubsystem) -> Bool {
        switch subsystem { case .balanceShield: hideBalances; case .appSwitcherCurtain: appSwitcherCurtain; case .widgetMasking: maskWidgets; case .cloakLocalOnly: cloakLocalOnly }
    }

    public var activeCount: Int { RegentPrivacySubsystem.allCases.count { isEnabled($0) } }
    public var hasCustomOverrides: Bool { isMasterEnabled && !overriddenSubsystems.isEmpty }
    public var allowedConnectionsPolicy: AllowedConnectionsPolicy { cloakLocalOnly ? .localOnly : .cloudAllowed }

    public var statusSummary: String {
        if isMasterEnabled {
            return overriddenSubsystems.isEmpty && activeCount == RegentPrivacySubsystem.allCases.count
                ? "All 4 shields active" : "\(activeCount) of 4 shields active · Custom override"
        }
        return activeCount == 0 ? "Standard posture" : "\(activeCount) of 4 shields active"
    }

    public mutating func setMasterEnabled(_ enabled: Bool) {
        guard enabled != isMasterEnabled else { return }
        if enabled {
            savedBaseline = Baseline(hideBalances: hideBalances, appSwitcherCurtain: appSwitcherCurtain, maskWidgets: maskWidgets, cloakLocalOnly: cloakLocalOnly)
            isMasterEnabled = true
            (hideBalances, appSwitcherCurtain, maskWidgets, cloakLocalOnly) = (true, true, true, true)
        } else {
            isMasterEnabled = false
            if let b = savedBaseline {
                hideBalances = overriddenSubsystems.contains(.balanceShield) ? hideBalances : b.hideBalances
                appSwitcherCurtain = overriddenSubsystems.contains(.appSwitcherCurtain) ? appSwitcherCurtain : b.appSwitcherCurtain
                maskWidgets = overriddenSubsystems.contains(.widgetMasking) ? maskWidgets : b.maskWidgets
                cloakLocalOnly = overriddenSubsystems.contains(.cloakLocalOnly) ? cloakLocalOnly : b.cloakLocalOnly
            } else {
                (hideBalances, appSwitcherCurtain, maskWidgets, cloakLocalOnly) = (false, false, false, false)
            }
            savedBaseline = nil
        }
        overriddenSubsystems.removeAll()
    }

    public mutating func setSubsystem(_ subsystem: RegentPrivacySubsystem, enabled: Bool) {
        switch subsystem {
        case .balanceShield: hideBalances = enabled; case .appSwitcherCurtain: appSwitcherCurtain = enabled
        case .widgetMasking: maskWidgets = enabled; case .cloakLocalOnly: cloakLocalOnly = enabled
        }
        if isMasterEnabled {
            if enabled { overriddenSubsystems.remove(subsystem) } else { overriddenSubsystems.insert(subsystem) }
            if activeCount == 0 { isMasterEnabled = false; savedBaseline = nil; overriddenSubsystems.removeAll() }
        } else if activeCount == RegentPrivacySubsystem.allCases.count {
            isMasterEnabled = true; overriddenSubsystems.removeAll()
        }
    }
}
