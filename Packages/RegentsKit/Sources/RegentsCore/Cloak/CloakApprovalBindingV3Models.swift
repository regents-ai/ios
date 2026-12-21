import CryptoKit
import Foundation

// MARK: - Remote Face ID Approvals

public enum CloakRemoteApprovalKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case arcBridge = "arc_bridge", shieldedWithdrawal = "shielded_withdrawal", spendCapOverride = "spend_cap_override", walletTransfer = "wallet_transfer"
    case railgunShielded = "railgun_shielded", privacyPoolsV2 = "privacy_pools_v2", zkapiCredential = "zkapi_credential", pqFrameTx = "pq_frame_tx"
    case taskmarketAction = "taskmarket_action"
    case agentHomeProposal = "agent_home_proposal", erc7730ClearSign = "erc7730_clear_sign", safeExecTx = "safe_exec_tx"
    case allowanceRevoke = "allowance_revoke", arkhaiDeal = "arkhai_deal", secretsBrokerLease = "secrets_broker_lease", secretTripwire = "secret_tripwire"
    case aztecZkTlsFund = "aztec_zktls_fund", aztecZkTlsClaim = "aztec_zktls_claim"
    case unknown = "unknown"

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self = CloakRemoteApprovalKind(rawValue: raw) ?? .unknown
    }

    public var label: String {
        switch self {
        case .arcBridge: "Arc Cross-Rail Bridge"
        case .shieldedWithdrawal: "Shielded Withdrawal"
        case .spendCapOverride: "Daily Cap Override"
        case .walletTransfer: "Local Wallet Transfer"
        case .railgunShielded: "RAILGUN Shielded"
        case .privacyPoolsV2: "Privacy Pools v2"
        case .zkapiCredential: "zkAPI Anon Credential"
        case .pqFrameTx: "Post-Quantum Frame"
        case .taskmarketAction: "Taskmarket Action"
        case .agentHomeProposal: "Agent Home Proposal"
        case .erc7730ClearSign: "ERC-7730 Clear-Sign"
        case .safeExecTx: "Safe v1.4.1 Execution"
        case .allowanceRevoke: "ERC-20 Allowance Revoke"
        case .arkhaiDeal: "Arkhai GPU Deal"
        case .secretsBrokerLease: "Secrets & SSH Lease"
        case .secretTripwire: "Privacy Shield Tripwire"
        case .aztecZkTlsFund: "Aztec · Revolut Deposit"
        case .aztecZkTlsClaim: "Aztec · Shielded Claim"
        case .unknown: "Desktop Approval"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .arcBridge: "arrow.triangle.branch"
        case .shieldedWithdrawal: "shield.lefthalf.filled"
        case .spendCapOverride: "gauge.with.dots.needle.67percent"
        case .walletTransfer: "arrow.up.right.circle.fill"
        case .railgunShielded: "shield.checkered"
        case .privacyPoolsV2: "drop.halffull"
        case .zkapiCredential: "key.viewfinder"
        case .pqFrameTx: "atom"
        case .taskmarketAction: "briefcase.fill"
        case .agentHomeProposal: "doc.badge.gearshape"
        case .erc7730ClearSign: "checkmark.shield.fill"
        case .safeExecTx: "lock.square.stack.fill"
        case .allowanceRevoke: "hand.raised.slash.fill"
        case .arkhaiDeal: "server.rack"
        case .secretsBrokerLease: "key.horizontal.fill"
        case .secretTripwire: "exclamationmark.shield.fill"
        case .aztecZkTlsFund: "lock.shield.fill"
        case .aztecZkTlsClaim: "checkmark.shield.fill"
        case .unknown: "checkmark.seal"
        }
    }

    public var isPrivateMoneyRail: Bool {
        switch self {
        case .shieldedWithdrawal, .railgunShielded, .privacyPoolsV2, .zkapiCredential, .pqFrameTx,
             .aztecZkTlsFund, .aztecZkTlsClaim: true
        case .arcBridge, .spendCapOverride, .walletTransfer, .taskmarketAction,
             .agentHomeProposal, .erc7730ClearSign, .safeExecTx, .allowanceRevoke,
             .arkhaiDeal, .secretsBrokerLease, .secretTripwire, .unknown: false
        }
    }

    public var isAztecZkTlsAction: Bool {
        self == .aztecZkTlsFund || self == .aztecZkTlsClaim
    }

    public var isClearSignWalletAction: Bool {
        switch self {
        case .erc7730ClearSign, .safeExecTx, .allowanceRevoke: true
        default: false
        }
    }
}

public struct CloakApprovalClearSignField: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let label: String
    public let value: String
    public var id: String { "\(label):\(value)" }
    public init(label: String, value: String) { self.label = label; self.value = value }
}

public struct CloakApprovalClearSignMetadata: Codable, Sendable, Equatable, Hashable {
    public let intentLabel: String
    public let protocolName: String?
    public let contractAddress: String?
    public let chainId: UInt64?
    public let isUnlimitedApproval: Bool
    public let isUpgradeableProxy: Bool
    public let zodiacDailyCapSummary: String?
    public let clearSignGuardHash: String?
    public let warnings: [String]
    public let fields: [CloakApprovalClearSignField]

    public init(
        intentLabel: String,
        protocolName: String? = nil,
        contractAddress: String? = nil,
        chainId: UInt64? = nil,
        isUnlimitedApproval: Bool = false,
        isUpgradeableProxy: Bool = false,
        zodiacDailyCapSummary: String? = nil,
        clearSignGuardHash: String? = nil,
        warnings: [String] = [],
        fields: [CloakApprovalClearSignField] = []
    ) {
        self.intentLabel = intentLabel; self.protocolName = protocolName; self.contractAddress = contractAddress
        self.chainId = chainId; self.isUnlimitedApproval = isUnlimitedApproval; self.isUpgradeableProxy = isUpgradeableProxy
        self.zodiacDailyCapSummary = zodiacDailyCapSummary; self.clearSignGuardHash = clearSignGuardHash
        self.warnings = warnings; self.fields = fields
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        intentLabel = try c.decodeIfPresent(String.self, forKey: .intentLabel) ?? ""
        protocolName = try c.decodeIfPresent(String.self, forKey: .protocolName)?.trimmedOrNil
        contractAddress = try c.decodeIfPresent(String.self, forKey: .contractAddress)?.trimmedOrNil
        chainId = try c.decodeIfPresent(UInt64.self, forKey: .chainId)
        isUnlimitedApproval = try c.decodeIfPresent(Bool.self, forKey: .isUnlimitedApproval) ?? false
        isUpgradeableProxy = try c.decodeIfPresent(Bool.self, forKey: .isUpgradeableProxy) ?? false
        zodiacDailyCapSummary = try c.decodeIfPresent(String.self, forKey: .zodiacDailyCapSummary)?.trimmedOrNil
        clearSignGuardHash = try c.decodeIfPresent(String.self, forKey: .clearSignGuardHash)?.trimmedOrNil
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
        fields = try c.decodeIfPresent([CloakApprovalClearSignField].self, forKey: .fields) ?? []
    }

    public var requiresExplicitRiskAck: Bool {
        isUnlimitedApproval || isUpgradeableProxy || !warnings.isEmpty
    }
}

public struct CloakApprovalAgentHomeMetadata: Codable, Sendable, Equatable, Hashable {
    public let packName: String?
    public let proposingAgent: String?
    public let targetAgent: String?
    public let proposalHash: String?
    public let fileCount: Int?
    public let excerpt: String?

    public init(
        packName: String? = nil, proposingAgent: String? = nil, targetAgent: String? = nil,
        proposalHash: String? = nil, fileCount: Int? = nil, excerpt: String? = nil
    ) {
        self.packName = packName; self.proposingAgent = proposingAgent; self.targetAgent = targetAgent
        self.proposalHash = proposalHash; self.fileCount = fileCount; self.excerpt = excerpt
    }
}

public struct CloakApprovalSecretsBrokerMetadata: Codable, Sendable, Equatable, Hashable {
    public let handleName: String
    public let operationType: String
    public let requestingAgent: String?
    public let hostOrRepo: String?
    public let commandSummary: String?
    public let sshKeyFingerprint: String?
    public let ttlSeconds: Int?

    public init(
        handleName: String, operationType: String, requestingAgent: String? = nil,
        hostOrRepo: String? = nil, commandSummary: String? = nil,
        sshKeyFingerprint: String? = nil, ttlSeconds: Int? = nil
    ) {
        self.handleName = handleName; self.operationType = operationType; self.requestingAgent = requestingAgent
        self.hostOrRepo = hostOrRepo; self.commandSummary = commandSummary
        self.sshKeyFingerprint = sshKeyFingerprint; self.ttlSeconds = ttlSeconds
    }

    public var operationLabel: String {
        switch operationType.lowercased() {
        case "op-remote", "op_remote": "1Password JIT Lookup"
        case "git-ssh-sign", "git_ssh_sign": "Git SSH Commit Sign"
        case "ssh-lease", "ssh_lease": "Host-Bound SSH Lease"
        default: operationType.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
        }
    }
}

public struct CloakApprovalTripwireMetadata: Codable, Sendable, Equatable, Hashable {
    public let secretKind: String
    public let redactedPreview: String?
    public let sourceApp: String
    public let targetEndpoint: String?
    public let ruleId: String?
    public let recommendedAction: String?

    public init(
        secretKind: String, redactedPreview: String? = nil, sourceApp: String,
        targetEndpoint: String? = nil, ruleId: String? = nil, recommendedAction: String? = "block"
    ) {
        self.secretKind = secretKind; self.redactedPreview = redactedPreview; self.sourceApp = sourceApp
        self.targetEndpoint = targetEndpoint; self.ruleId = ruleId; self.recommendedAction = recommendedAction
    }

    /// Allowing a tripped secret past Privacy Shield ALWAYS requires explicit risk acknowledgement.
    public var requiresExplicitRiskAck: Bool { true }
}

public enum CloakRemoteApprovalStatus: String, Codable, Sendable, Equatable, Hashable { case pending, approved, rejected, expired, cancelled }

public struct CloakApprovalPrivacyMetadata: Codable, Sendable, Equatable, Hashable {
    public let protocolBadge: String?
    public let aspStatus: String?
    public let aspRoot: String?
    public let proofCommitment: String?
    public let relayerFeeFormatted: String?
    public let pqScheme: String?
    public let frameNonce: UInt64?
    public let torRouted: Bool?
    public let spendGuardrailCap: String?
    public let formalModelRef: String?

    public init(
        protocolBadge: String? = nil, aspStatus: String? = nil, aspRoot: String? = nil,
        proofCommitment: String? = nil, relayerFeeFormatted: String? = nil, pqScheme: String? = nil,
        frameNonce: UInt64? = nil, torRouted: Bool? = nil, spendGuardrailCap: String? = nil,
        formalModelRef: String? = nil
    ) {
        self.protocolBadge = protocolBadge; self.aspStatus = aspStatus; self.aspRoot = aspRoot
        self.proofCommitment = proofCommitment; self.relayerFeeFormatted = relayerFeeFormatted
        self.pqScheme = pqScheme; self.frameNonce = frameNonce; self.torRouted = torRouted
        self.spendGuardrailCap = spendGuardrailCap; self.formalModelRef = formalModelRef
    }

    public var isASPPending: Bool { aspStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "pending" }
    public var isASPVerified: Bool { aspStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "verified" }
    public var shortASPRoot: String? { Self.shortenHex(aspRoot) }
    public var shortProofCommitment: String? { Self.shortenHex(proofCommitment) }

    private static func shortenHex(_ raw: String?) -> String? {
        guard let v = raw?.trimmedOrNil else { return nil }
        guard v.count > 16 else { return v }
        return "\(v.prefix(10))…\(v.suffix(6))"
    }
}

public enum CloakApprovalStage: String, CaseIterable, Codable, Sendable, Equatable {
    case claimOrFund, finalPublish, execute, configure
}

public enum CloakDeviceGrantScope: String, CaseIterable, Codable, Sendable, Equatable {
    case approvalsSign = "approvals:sign"
    case controlLockdown = "control:lockdown"
    case workMonitor = "work:monitor"
    case chatMesh = "chat:mesh"
    case guardianBackup = "guardian:backup"
}

public enum CloakRemoteCommandDeliveryState: String, CaseIterable, Codable, Sendable, Equatable {
    case queuedLocally = "queued_locally"
    case sent
    case delivered
    case acknowledged
    case executed
    case unreachablePendingConnectivity = "unreachable_pending_connectivity"
    case expired
    case rejectedEpochDrift = "rejected_epoch_drift"
}

/// Minimal-info wakeup payload carried over APNs/FCM. Structurally excludes amounts,
/// destinations, titles, prompts, and provider names; mobile pulls full details directly from Desktop.
public struct CloakMinimalPushWakeupPayload: Codable, Sendable, Equatable {
    public let type: String
    public let deviceFingerprint: String
    public let proposalId: UUID
    public let urgency: String

    public init(type: String = "cloak_proposal_pending", deviceFingerprint: String, proposalId: UUID, urgency: String = "normal") {
        self.type = type
        self.deviceFingerprint = deviceFingerprint
        self.proposalId = proposalId
        self.urgency = urgency
    }
}

/// Exact-effect RFC 8785 JCS approval binding shared 1:1 with Rust `approval_contract::ApprovalBindingV3`,
/// Go `handoff/companion.go`, and Android `CloakApprovalBindingV3`.
public struct CloakApprovalBindingV3: Codable, Sendable, Equatable {
    public let schemaVersion: UInt32
    public let approvalId: String
    public let operationKind: String
    public let stage: CloakApprovalStage
    public let destination: String
    public let artifactOrArgsSha256: String
    public let maxCostMicroUsd: UInt64
    public let currency: String
    public let expiresAtRfc3339: String
    public let policyEpoch: UInt64
    public let postureHash: String
    public let challengeNonce: String
    public let approvingPrincipalId: String
    public let approvingDeviceId: String

    public init(
        schemaVersion: UInt32 = 3,
        approvalId: String,
        operationKind: String,
        stage: CloakApprovalStage,
        destination: String,
        artifactOrArgsSha256: String,
        maxCostMicroUsd: UInt64,
        currency: String,
        expiresAtRfc3339: String,
        policyEpoch: UInt64,
        postureHash: String,
        challengeNonce: String,
        approvingPrincipalId: String,
        approvingDeviceId: String
    ) {
        self.schemaVersion = schemaVersion
        self.approvalId = approvalId.lowercased()
        self.operationKind = operationKind
        self.stage = stage
        self.destination = destination
        self.artifactOrArgsSha256 = artifactOrArgsSha256
        self.maxCostMicroUsd = maxCostMicroUsd
        self.currency = currency
        self.expiresAtRfc3339 = expiresAtRfc3339
        self.policyEpoch = policyEpoch
        self.postureHash = postureHash
        self.challengeNonce = challengeNonce
        self.approvingPrincipalId = approvingPrincipalId
        self.approvingDeviceId = approvingDeviceId
    }

    public static func isValidSHA256PrefixedDigest(_ value: String) -> Bool {
        guard value.hasPrefix("sha256:"), value.utf8.count == 71 else { return false }
        return value.utf8.dropFirst(7).allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    public func validate() throws {
        guard schemaVersion == 3 else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires schemaVersion 3.")
        }
        guard !approvalId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing approvalId.")
        }
        let opKind = operationKind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !opKind.isEmpty, opKind != CloakRemoteApprovalKind.unknown.rawValue else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a recognized operationKind.")
        }
        guard Self.isValidSHA256PrefixedDigest(artifactOrArgsSha256) else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256:<64-lowercase-hex> artifactOrArgsSha256 digest.")
        }
        guard Self.isValidSHA256PrefixedDigest(postureHash) else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256:<64-lowercase-hex> postureHash digest.")
        }
        guard !currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing currency.")
        }
        let exp = expiresAtRfc3339.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exp.isEmpty, RegentsTimestamp.parse(exp) != nil else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid RFC 3339 expiresAt timestamp.")
        }
        guard !challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing challengeNonce.")
        }
        guard !approvingDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing approvingDeviceId.")
        }
    }

    public func canonicalJCSData() throws -> Data {
        try validate()
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public func canonicalSHA256() throws -> String {
        let bytes = try canonicalJCSData()
        let hex = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex)"
    }
}

public struct CloakRemoteApprovalRequest: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let kind: CloakRemoteApprovalKind
    public let title, summary, formattedAmount, sourceRail, reason, deviceName, createdAt, expiresAt, challengeNonce: String
    public let amountMicroUSD: UInt64
    public let destinationRail, destinationAddress: String?
    public let status: CloakRemoteApprovalStatus
    public let privacyMetadata: CloakApprovalPrivacyMetadata?
    public let clearSignMetadata: CloakApprovalClearSignMetadata?
    public let agentHomeMetadata: CloakApprovalAgentHomeMetadata?
    public let secretsBrokerMetadata: CloakApprovalSecretsBrokerMetadata?
    public let tripwireMetadata: CloakApprovalTripwireMetadata?
    public let aztecZkTlsMetadata: CloakApprovalAztecZkTlsMetadata?
    public let schemaVersion: UInt32?
    public let stage: CloakApprovalStage?
    public let artifactOrArgsSha256: String?
    public let currency: String?
    public let policyEpoch: UInt64?
    public let postureHash: String?
    public let approvingPrincipalId: String?

    public init(
        id: UUID, kind: CloakRemoteApprovalKind, title: String, summary: String, amountMicroUSD: UInt64,
        formattedAmount: String, sourceRail: String, destinationRail: String? = nil, destinationAddress: String? = nil,
        reason: String, deviceName: String, status: CloakRemoteApprovalStatus = .pending,
        createdAt: String, expiresAt: String, challengeNonce: String,
        privacyMetadata: CloakApprovalPrivacyMetadata? = nil,
        clearSignMetadata: CloakApprovalClearSignMetadata? = nil,
        agentHomeMetadata: CloakApprovalAgentHomeMetadata? = nil,
        secretsBrokerMetadata: CloakApprovalSecretsBrokerMetadata? = nil,
        tripwireMetadata: CloakApprovalTripwireMetadata? = nil,
        aztecZkTlsMetadata: CloakApprovalAztecZkTlsMetadata? = nil,
        schemaVersion: UInt32? = nil, stage: CloakApprovalStage? = nil,
        artifactOrArgsSha256: String? = nil, currency: String? = nil,
        policyEpoch: UInt64? = nil, postureHash: String? = nil,
        approvingPrincipalId: String? = nil
    ) {
        self.id = id; self.kind = kind; self.title = title; self.summary = summary; self.amountMicroUSD = amountMicroUSD
        self.formattedAmount = formattedAmount; self.sourceRail = sourceRail; self.destinationRail = destinationRail
        self.destinationAddress = destinationAddress; self.reason = reason; self.deviceName = deviceName
        self.status = status; self.createdAt = createdAt; self.expiresAt = expiresAt; self.challengeNonce = challengeNonce
        self.privacyMetadata = privacyMetadata
        self.clearSignMetadata = clearSignMetadata
        self.agentHomeMetadata = agentHomeMetadata
        self.secretsBrokerMetadata = secretsBrokerMetadata
        self.tripwireMetadata = tripwireMetadata
        self.aztecZkTlsMetadata = aztecZkTlsMetadata
        self.schemaVersion = schemaVersion; self.stage = stage
        self.artifactOrArgsSha256 = artifactOrArgsSha256; self.currency = currency
        self.policyEpoch = policyEpoch; self.postureHash = postureHash
        self.approvingPrincipalId = approvingPrincipalId
    }

    public var amountUSDC: BaseUSDC { BaseUSDC(microUnits: amountMicroUSD) }
    public var expiresAtDate: Date? { RegentsTimestamp.parse(expiresAt) }
    public var createdAtDate: Date? { RegentsTimestamp.parse(createdAt) }
    public func isExpired(at now: Date = Date()) -> Bool { status == .expired || (expiresAtDate.map { $0 <= now } ?? true) }
    public var destinationShortDisplay: String? { destinationAddress.map { EVMAddress($0)?.shortDisplay ?? $0 } }

    private var normalizedCurrencyCode: String {
        currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? "USD"
    }

    /// Canonical display amount derived from `amountMicroUSD` when non-zero, preventing
    /// spoofed `formattedAmount` labels from contradicting the numeric amount.
    public var verifiedDisplayAmount: String {
        let code = normalizedCurrencyCode
        if amountMicroUSD > 0 {
            let numericPart = amountUSDC.formattedUSD.hasPrefix("$")
                ? String(amountUSDC.formattedUSD.dropFirst())
                : amountUSDC.formattedUSD
            if code == "EUR" {
                return "€\(numericPart) EUR"
            }
            if code == "GBP" {
                return "£\(numericPart) GBP"
            }
            let trimmed = formattedAmount.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.localizedCaseInsensitiveContains("OUSD") {
                return "\(amountUSDC.formattedUSD) OUSD"
            }
            if trimmed.localizedCaseInsensitiveContains("USDC") {
                return "\(amountUSDC.formattedUSD) USDC"
            }
            return amountUSDC.formattedUSD
        }
        let trimmed = formattedAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch code {
        case "EUR": return "€0.00 EUR"
        case "GBP": return "£0.00 GBP"
        default: return "$0.00"
        }
    }

    /// Non-nil when the server-formatted label contradicts `amountMicroUSD` or uses a mismatched/unparseable currency format.
    public var amountMismatchWarning: String? {
        guard amountMicroUSD > 0 else { return nil }
        let code = normalizedCurrencyCode
        let trimmed = formattedAmount.trimmingCharacters(in: .whitespacesAndNewlines)

        if code == "EUR" || code == "GBP" {
            let disallowedTokens: [String] = code == "EUR"
                ? ["$", "£", "USD", "USDC", "OUSD", "GBP"]
                : ["$", "€", "USD", "USDC", "OUSD", "EUR"]
            if disallowedTokens.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
                return "Reported display label (\(formattedAmount)) did not match the currency (\(code))."
            }
            let symbol = code == "EUR" ? "€" : "£"
            let rawNum = trimmed
                .replacingOccurrences(of: symbol, with: "")
                .replacingOccurrences(of: code, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalized = Self.normalizeDisplayDecimal(rawNum),
                  let parsed = BaseUSDC.parse(normalized, allowZero: true) else {
                return "Reported display label (\(formattedAmount)) could not be verified against the numeric amount (\(verifiedDisplayAmount))."
            }
            guard parsed == amountUSDC else {
                return "Reported display label (\(formattedAmount)) did not match the numeric amount (\(verifiedDisplayAmount))."
            }
            return nil
        }

        if kind.isAztecZkTlsAction,
           ["€", "£", "EUR", "GBP"].contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
            return "Reported display label (\(formattedAmount)) did not match the currency (\(code))."
        }

        let stripped = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "USDC", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "OUSD", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "USD", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized = Self.normalizeDisplayDecimal(stripped) else {
            if kind.isAztecZkTlsAction {
                return "Reported display label (\(formattedAmount)) could not be verified against the numeric amount (\(verifiedDisplayAmount))."
            }
            return nil
        }
        guard let parsed = BaseUSDC.parse(normalized, allowZero: true) else {
            if kind.isAztecZkTlsAction {
                return "Reported display label (\(formattedAmount)) could not be verified against the numeric amount (\(verifiedDisplayAmount))."
            }
            return nil
        }
        guard parsed != amountUSDC else { return nil }
        return "Reported display label (\(formattedAmount)) did not match the numeric amount (\(verifiedDisplayAmount))."
    }

    private static let strictDisplayThousandsRegex = try! NSRegularExpression(
        pattern: #"^[1-9][0-9]{0,2}(?:,[0-9]{3})+(?:\.[0-9]{1,6})?$"#
    )

    private static func normalizeDisplayDecimal(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains(",") {
            return trimmed
        }
        if !trimmed.contains(".") {
            let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2,
               !parts[0].isEmpty,
               (1...2).contains(parts[1].count),
               parts[0].utf8.allSatisfy({ (0x30...0x39).contains($0) }),
               parts[1].utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
                return "\(parts[0]).\(parts[1])"
            }
        }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard strictDisplayThousandsRegex.firstMatch(in: trimmed, options: [], range: range) != nil else {
            return nil
        }
        return trimmed.replacingOccurrences(of: ",", with: "")
    }

    /// Fail-closed mobile guardrails: blocks approving unrecognized kinds, mismatched display amounts,
    /// incomplete/malformed v3 bindings, a Privacy Pools v2 request with a pending ASP root, or a
    /// Post-Quantum Frame request flagged as non-Tor clearnet.
    public var safetyBlockReason: String? {
        if kind == .unknown {
            return "Blocked: Unrecognized desktop approval type. Update Regents Mobile before approving."
        }
        if let mismatch = amountMismatchWarning {
            return "Blocked: \(mismatch)"
        }
        if schemaVersion == 3 {
            if stage == nil {
                return "Blocked: ApprovalBindingV3 is missing a required execution stage."
            }
            if policyEpoch == nil {
                return "Blocked: ApprovalBindingV3 is missing a required PolicyEpoch."
            }
            if let digest = artifactOrArgsSha256, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(digest) {
                return "Blocked: ApprovalBindingV3 has a malformed artifactOrArgsSha256 digest."
            } else if artifactOrArgsSha256 == nil {
                return "Blocked: ApprovalBindingV3 is missing artifactOrArgsSha256."
            }
            if let posture = postureHash, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(posture) {
                return "Blocked: ApprovalBindingV3 has a malformed postureHash digest."
            } else if postureHash == nil {
                return "Blocked: ApprovalBindingV3 is missing postureHash."
            }
        }
        if kind == .privacyPoolsV2, privacyMetadata?.isASPPending == true {
            return "Blocked: Privacy Pools v2 Association Set (ASP) root is still pending verification."
        }
        if kind == .pqFrameTx, privacyMetadata?.torRouted == false {
            return "Blocked: Post-quantum Frame transactions cannot bypass Cloak's Tor circuit."
        }
        if kind.isAztecZkTlsAction {
            guard let aztecMeta = aztecZkTlsMetadata else {
                return "Blocked: Aztec + Revolut zkTLS metadata is missing from this approval request."
            }
            if let aztecBlock = aztecMeta.safetyBlockReason {
                return aztecBlock
            }
        } else if let aztecBlock = aztecZkTlsMetadata?.safetyBlockReason {
            return aztecBlock
        }
        return nil
    }

    /// Validates and constructs an exact-effect `CloakApprovalBindingV3` fail-closed without silent defaults.
    /// Must be called BEFORE prompting biometrics or signing with the hardware P-256 key.
    public func validatedApprovalBindingV3(
        approvingDeviceId: String,
        requireSafetyClear: Bool = true
    ) throws -> CloakApprovalBindingV3 {
        if requireSafetyClear, let block = safetyBlockReason {
            throw CloakCompanionValidationError.invalidPairingPayload(block)
        }
        guard schemaVersion == 3 else {
            throw CloakCompanionValidationError.invalidPairingPayload("Approval request is not schemaVersion 3.")
        }
        guard kind != .unknown else {
            throw CloakCompanionValidationError.invalidPairingPayload("Unrecognized approval kind cannot be signed under ApprovalBindingV3.")
        }
        guard let stage else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing a required stage.")
        }
        guard let policyEpoch else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing a required PolicyEpoch.")
        }
        guard let artifactDigest = artifactOrArgsSha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              CloakApprovalBindingV3.isValidSHA256PrefixedDigest(artifactDigest)
        else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256 artifactOrArgsSha256 digest.")
        }
        guard let posture = postureHash?.trimmingCharacters(in: .whitespacesAndNewlines),
              CloakApprovalBindingV3.isValidSHA256PrefixedDigest(posture)
        else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256 postureHash digest.")
        }
        let cleanExpiresAt = expiresAt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanExpiresAt.isEmpty, RegentsTimestamp.parse(cleanExpiresAt) != nil else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid RFC 3339 expiresAt timestamp.")
        }
        let cleanNonce = challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNonce.isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing challengeNonce.")
        }
        let cleanDeviceId = approvingDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDeviceId.isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing approvingDeviceId.")
        }
        var dest = destinationRail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let addr = destinationAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !addr.isEmpty {
            dest = dest + ":" + addr
        }
        let cleanCurrency = currency?.trimmedOrNil ?? "USD"
        let binding = CloakApprovalBindingV3(
            schemaVersion: 3,
            approvalId: id.uuidString.lowercased(),
            operationKind: kind.rawValue,
            stage: stage,
            destination: dest,
            artifactOrArgsSha256: artifactDigest,
            maxCostMicroUsd: amountMicroUSD,
            currency: cleanCurrency,
            expiresAtRfc3339: cleanExpiresAt,
            policyEpoch: policyEpoch,
            postureHash: posture,
            challengeNonce: cleanNonce,
            approvingPrincipalId: approvingPrincipalId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            approvingDeviceId: cleanDeviceId
        )
        try binding.validate()
        return binding
    }
}

public struct CloakPendingApprovalsResponse: Codable, Sendable, Equatable {
    public let approvals: [CloakRemoteApprovalRequest]
    public init(approvals: [CloakRemoteApprovalRequest]) { self.approvals = approvals }
}

public enum CloakRemoteApprovalDecision: String, Codable, Sendable, Equatable { case approved, rejected }

public struct CloakRemoteApprovalDecisionRequest: Codable, Sendable, Equatable {
    public let decision: CloakRemoteApprovalDecision
    public let challengeNonce, decidedByDevice: String
    public let biometricVerified: Bool
    public let signature, note: String?
    public let signaturePayloadVersion: Int?
    public let approvingDeviceId: String?
    public let expectedPolicyEpoch: UInt64?

    public init(
        decision: CloakRemoteApprovalDecision,
        challengeNonce: String,
        biometricVerified: Bool,
        decidedByDevice: String,
        signature: String? = nil,
        note: String? = nil,
        signaturePayloadVersion: Int? = nil,
        approvingDeviceId: String? = nil,
        expectedPolicyEpoch: UInt64? = nil
    ) throws {
        if decision == .approved && !biometricVerified { throw CloakCompanionValidationError.biometricVerificationRequired }
        guard !challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("Missing approval challenge nonce.")
        }
        self.decision = decision; self.challengeNonce = challengeNonce; self.biometricVerified = biometricVerified
        self.decidedByDevice = decidedByDevice; self.signature = signature; self.note = note
        self.signaturePayloadVersion = signaturePayloadVersion
        self.approvingDeviceId = approvingDeviceId
        self.expectedPolicyEpoch = expectedPolicyEpoch
    }

    public static func canonicalSigningPayloadV3(binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision) throws -> Data {
        var payload = Data("v3|\(decision.rawValue)|".utf8)
        payload.append(try binding.canonicalJCSData())
        return payload
    }

    public static func signV3(binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision, using key: P256.Signing.PrivateKey) throws -> String {
        let sig = try key.signature(for: try canonicalSigningPayloadV3(binding: binding, decision: decision))
        return CloakCompanionProtocol.approvalSignaturePrefix + sig.derRepresentation.base64EncodedString()
    }

    public static func verifyV3Signature(_ signature: String?, binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision, publicKey: P256.Signing.PublicKey) -> Bool {
        guard var raw = signature?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        for prefix in [CloakCompanionProtocol.approvalSignaturePrefix, CloakCompanionProtocol.legacyApprovalSignaturePrefix] where raw.hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count))
            break
        }
        guard let der = Data(base64Encoded: raw),
              let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: der),
              let payload = try? canonicalSigningPayloadV3(binding: binding, decision: decision) else { return false }
        return publicKey.isValidSignature(ecdsa, for: payload)
    }

    public static func canonicalSigningPayload(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision) -> Data {
        Data("\(approvalID.uuidString.lowercased())|\(challengeNonce)|\(decision.rawValue)".utf8)
    }

    public static func sign(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision, using key: P256.Signing.PrivateKey) throws -> String {
        let sig = try key.signature(for: canonicalSigningPayload(approvalID: approvalID, challengeNonce: challengeNonce, decision: decision))
        return CloakCompanionProtocol.approvalSignaturePrefix + sig.derRepresentation.base64EncodedString()
    }

    public static func verifySignature(_ signature: String?, approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision, publicKey: P256.Signing.PublicKey) -> Bool {
        guard var raw = signature?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        for prefix in [CloakCompanionProtocol.approvalSignaturePrefix, CloakCompanionProtocol.legacyApprovalSignaturePrefix] where raw.hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count))
            break
        }
        guard let der = Data(base64Encoded: raw),
              let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: der) else { return false }
        return publicKey.isValidSignature(ecdsa, for: canonicalSigningPayload(approvalID: approvalID, challengeNonce: challengeNonce, decision: decision))
    }
}

public struct CloakRemoteApprovalDecisionResponse: Codable, Sendable, Equatable {
    public let id: UUID
    public let status: CloakRemoteApprovalStatus
    public let decidedAt: String
    public let biometricVerified: Bool
    public let deliveryState: CloakRemoteCommandDeliveryState?
    public let policyEpoch: UInt64?

    public init(
        id: UUID,
        status: CloakRemoteApprovalStatus,
        decidedAt: String,
        biometricVerified: Bool,
        deliveryState: CloakRemoteCommandDeliveryState? = nil,
        policyEpoch: UInt64? = nil
    ) {
        self.id = id; self.status = status; self.decidedAt = decidedAt; self.biometricVerified = biometricVerified
        self.deliveryState = deliveryState; self.policyEpoch = policyEpoch
    }
}

// MARK: - `.cloakvault` Recovery Guardian

public struct CloakVaultGuardianEnvelope: Codable, Sendable, Equatable {
    public let format, kdf, saltBase64, ciphertextBase64: String
    public let version, rounds: Int

    public init(format: String = CloakCompanionProtocol.expectedVaultFormat, version: Int = 1, kdf: String = "pbkdf2-hmac-sha512", rounds: Int = 600_000, saltBase64: String, ciphertextBase64: String) {
        self.format = format; self.version = version; self.kdf = kdf; self.rounds = rounds; self.saltBase64 = saltBase64; self.ciphertextBase64 = ciphertextBase64
    }

    public func canonicalSHA256Hex() -> String { SHA256.hexDigest(of: "\(format)|\(version)|\(kdf)|\(rounds)|\(saltBase64)|\(ciphertextBase64)") }

    public func validate(expectedSHA256: String) throws {
        guard format == CloakCompanionProtocol.expectedVaultFormat else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported vault format.") }
        guard version >= 1 else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported vault version.") }
        guard kdf == CloakCompanionProtocol.expectedVaultKDF,
              rounds >= CloakCompanionProtocol.minimumVaultKDFRounds,
              rounds <= CloakCompanionProtocol.maximumVaultKDFRounds else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Weak or invalid key derivation parameters.")
        }
        guard let saltData = Data(base64Encoded: saltBase64), saltData.count == CloakCompanionProtocol.requiredVaultSaltBytes else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid KDF salt.") }
        guard let cipherData = Data(base64Encoded: ciphertextBase64), cipherData.count >= 28 else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid encrypted ciphertext.") }
        if let utf8 = String(data: cipherData, encoding: .utf8), !SecretTripwire.scan(utf8).isEmpty {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Plaintext secret material detected.")
        }
        guard canonicalSHA256Hex() == expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("SHA-256 integrity checksum mismatch.")
        }
    }
}

public enum CloakGuardianHealth: Sendable, Equatable {
    case notBackedUp, healthy(ageDays: Int), stale(ageDays: Int), corrupted(String)
    public var label: String {
        switch self {
        case .notBackedUp: "No guardian shard saved"
        case .healthy(let days): days == 0 ? "Verified today" : "Verified · \(days)d ago"
        case .stale(let days): "Refresh recommended (\(days)d old)"
        case .corrupted: "Integrity check failed"
        }
    }
    public var isHealthy: Bool { if case .healthy = self { true } else { false } }
}

public struct CloakVaultGuardianBundle: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID { bundleID }
    public let schemaVersion: Int
    public let bundleID: UUID
    public let deviceName, createdAt, envelopeSHA256: String
    public let walletKinds: [String]
    public let walletAddresses: [String: String]
    public let envelope: CloakVaultGuardianEnvelope

    public init(schemaVersion: Int = 1, bundleID: UUID, deviceName: String, createdAt: String, walletKinds: [String], walletAddresses: [String: String], envelopeSHA256: String, envelope: CloakVaultGuardianEnvelope) {
        self.schemaVersion = schemaVersion; self.bundleID = bundleID; self.deviceName = deviceName; self.createdAt = createdAt
        self.walletKinds = walletKinds; self.walletAddresses = walletAddresses; self.envelopeSHA256 = envelopeSHA256; self.envelope = envelope
    }

    public func verifyIntegrity() throws {
        guard schemaVersion >= 1 else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported guardian schema version.") }
        for (kind, address) in walletAddresses {
            guard !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, EVMAddress(address) != nil else {
                throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid wallet address metadata.")
            }
        }
        try envelope.validate(expectedSHA256: envelopeSHA256)
    }

    public var shortChecksum: String { let l = envelopeSHA256.lowercased(); return l.count >= 16 ? "\(l.prefix(8))…\(l.suffix(8))" : l }
    public var createdAtDate: Date? { RegentsTimestamp.parse(createdAt) }

    public func health(now: Date = Date(), staleAfterDays: Int = 90) -> CloakGuardianHealth {
        do { try verifyIntegrity() } catch { return .corrupted(error.localizedDescription) }
        guard let created = createdAtDate else { return .healthy(ageDays: 0) }
        let days = max(0, Int(now.timeIntervalSince(created) / 86_400))
        return days > staleAfterDays ? .stale(ageDays: days) : .healthy(ageDays: days)
    }

    public func qrRestorePayloadString() throws -> String {
        try verifyIntegrity()
        guard let string = String(data: try RegentsJSON.encodeSortedKeys(self), encoding: .utf8) else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Could not encode QR payload.")
        }
        return string
    }
}

// MARK: - "Cloak on Mac" Chat Turn & Live Thread Continuity

public struct CloakChatHistoryEntry: Codable, Sendable, Equatable {
    public let role: CloakTranscript.Role
    public let text: String
    public init(role: CloakTranscript.Role, text: String) { self.role = role; self.text = text }
}

public struct CloakChatTurnRequest: Codable, Sendable, Equatable {
    public static let maxHistoryMessages = 64
    public static let maxHistoryUTF8Bytes = 16_384

    public let turnID: UUID
    public let threadID: UUID?
    public let prompt: String
    public let history: [CloakChatHistoryEntry]
    public let model: String?
    public let sharedFolderIDs: [String]
    public let maxTokens: Int

    public init(turnID: UUID = UUID(), threadID: UUID? = nil, prompt: String, history: [CloakChatHistoryEntry] = [], model: String? = nil, sharedFolderIDs: [String] = [], maxTokens: Int = 1024) {
        self.turnID = turnID; self.threadID = threadID; self.prompt = prompt; self.history = Self.truncatedHistory(history)
        self.model = model; self.sharedFolderIDs = sharedFolderIDs; self.maxTokens = min(max(maxTokens, 64), 8192)
    }

    public static func truncatedHistory(_ entries: [CloakChatHistoryEntry]) -> [CloakChatHistoryEntry] {
        guard !entries.isEmpty else { return [] }
        let tail = entries.suffix(maxHistoryMessages)
        var keptReversed: [CloakChatHistoryEntry] = []
        var usedBytes = 0
        for entry in tail.reversed() {
            let entryBytes = entry.text.utf8.count
            if usedBytes + entryBytes <= maxHistoryUTF8Bytes {
                keptReversed.append(entry)
                usedBytes += entryBytes
            } else {
                break
            }
        }
        return keptReversed.reversed()
    }

    public static func from(thread: ChatThread, prompt: String, model: String?, sharedFolderIDs: [String] = [], maxTokens: Int = 1024) -> CloakChatTurnRequest {
        let history: [CloakChatHistoryEntry] = thread.messages.compactMap { msg in
            guard !msg.wasStopped, msg.toolCalls.isEmpty, msg.walletApproval == nil,
                  let role = CloakTranscript.Role(rawValue: msg.role.rawValue), let trimmed = msg.text.trimmedOrNil else { return nil }
            return CloakChatHistoryEntry(role: role, text: trimmed)
        }
        return CloakChatTurnRequest(turnID: UUID(), threadID: thread.cloakThreadID ?? thread.id, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), history: history, model: model?.trimmedOrNil, sharedFolderIDs: sharedFolderIDs, maxTokens: maxTokens)
    }
}

public struct CloakChatTurnResponse: Codable, Sendable, Equatable {
    public let turnID, threadID: UUID
    public let answer, model, route, completedAt: String
    public let securityProfile: CloakSecurityProfile
    public let groundedFolderNames: [String]
    public let latencyMs: Int

    public init(turnID: UUID, threadID: UUID, answer: String, model: String, route: String = "cloak_mac_local", securityProfile: CloakSecurityProfile = .localOnly, groundedFolderNames: [String] = [], latencyMs: Int = 0, completedAt: String) {
        self.turnID = turnID; self.threadID = threadID; self.answer = answer; self.model = model; self.route = route
        self.securityProfile = securityProfile; self.groundedFolderNames = groundedFolderNames; self.latencyMs = latencyMs; self.completedAt = completedAt
    }
}

public struct CloakThreadHandoffState: Sendable, Equatable {
    public let isPaired, canPushActiveThread: Bool
    public let macName, latestIncomingTitle: String?
    public let activeRoute: CloakTransportRoute
    public let incomingCount: Int
    public let lastSyncedAt: Date?

    public init(isPaired: Bool, macName: String?, activeRoute: CloakTransportRoute, canPushActiveThread: Bool, incomingCount: Int, latestIncomingTitle: String? = nil, lastSyncedAt: Date? = nil) {
        self.isPaired = isPaired; self.macName = macName; self.activeRoute = activeRoute; self.canPushActiveThread = canPushActiveThread
        self.incomingCount = incomingCount; self.latestIncomingTitle = latestIncomingTitle; self.lastSyncedAt = lastSyncedAt
    }
}

