import CryptoKit
import Foundation

// MARK: - Remote Desktop Control & Idle Earn (Cloak Incognito Pause, Darkbloom/Antseed, Emergency Lock)

public struct CloakEarnProviderStatus: Codable, Identifiable, Sendable, Equatable {
    public let id, name, status: String
    public let canControl: Bool
    public let activeModel: String?
    public let pausedByQoS: Bool
    public let requestsServed: Int
    public let earnedMicroUSD: UInt64?
    public let formattedEarnedUSD: String?
    public let settlement, detail: String

    public init(
        id: String, name: String, status: String, canControl: Bool, activeModel: String? = nil,
        pausedByQoS: Bool = false, requestsServed: Int = 0, earnedMicroUSD: UInt64? = nil,
        formattedEarnedUSD: String? = nil, settlement: String, detail: String
    ) {
        self.id = id; self.name = name; self.status = status; self.canControl = canControl
        self.activeModel = activeModel; self.pausedByQoS = pausedByQoS; self.requestsServed = requestsServed
        self.earnedMicroUSD = earnedMicroUSD; self.formattedEarnedUSD = formattedEarnedUSD
        self.settlement = settlement; self.detail = detail
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decode(String.self, forKey: .status)
        canControl = try c.decodeIfPresent(Bool.self, forKey: .canControl) ?? false
        activeModel = try c.decodeIfPresent(String.self, forKey: .activeModel)
        pausedByQoS = try c.decodeIfPresent(Bool.self, forKey: .pausedByQoS) ?? false
        requestsServed = try c.decodeIfPresent(Int.self, forKey: .requestsServed) ?? 0
        earnedMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .earnedMicroUSD)
        formattedEarnedUSD = try c.decodeIfPresent(String.self, forKey: .formattedEarnedUSD)
        settlement = try c.decodeIfPresent(String.self, forKey: .settlement) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }

    public var isServing: Bool { status == "serving" || status == "starting" }
    public var resolvedEarnedUSDC: BaseUSDC? {
        if let earnedMicroUSD { return BaseUSDC(microUnits: earnedMicroUSD) }
        guard let formattedEarnedUSD else { return nil }
        return BaseUSDC.parse(formattedEarnedUSD, allowZero: true)
    }
    public var displayEarnedUSD: String? {
        resolvedEarnedUSDC?.formattedUSD ?? formattedEarnedUSD
    }
    public var statusLabel: String {
        switch status {
        case "serving": "Serving"; case "starting": "Starting"; case "stopping": "Stopping"
        case "stopped": "Stopped"; case "paused_qos": "QoS Paused"; case "not_set_up": "Setup Needed"
        case "coming_soon": "Coming Soon"; case "unavailable": "Unavailable"; case "error": "Attention"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

public struct CloakEarnStatus: Codable, Sendable, Equatable {
    public let providers: [CloakEarnProviderStatus]
    public init(providers: [CloakEarnProviderStatus]) { self.providers = providers }
}

public struct CloakDarkbloomModelStatus: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let quantization: String?
    public let memoryGB: Double?
    public let sizeGB: Double?
    public let downloaded: Bool
    public let serving: Bool
    public let loaded: Bool
    public let registration: String?
    public let compactRate: String?

    public init(
        id: String, displayName: String, quantization: String? = nil,
        memoryGB: Double? = nil, sizeGB: Double? = nil,
        downloaded: Bool = false, serving: Bool = false, loaded: Bool = false,
        registration: String? = nil, compactRate: String? = nil
    ) {
        self.id = id; self.displayName = displayName; self.quantization = quantization
        self.memoryGB = memoryGB; self.sizeGB = sizeGB
        self.downloaded = downloaded; self.serving = serving; self.loaded = loaded
        self.registration = registration; self.compactRate = compactRate
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? id
        quantization = try c.decodeIfPresent(String.self, forKey: .quantization)
        memoryGB = try c.decodeIfPresent(Double.self, forKey: .memoryGB).flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        sizeGB = try c.decodeIfPresent(Double.self, forKey: .sizeGB).flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        downloaded = try c.decodeIfPresent(Bool.self, forKey: .downloaded) ?? false
        serving = try c.decodeIfPresent(Bool.self, forKey: .serving) ?? false
        loaded = try c.decodeIfPresent(Bool.self, forKey: .loaded) ?? false
        registration = try c.decodeIfPresent(String.self, forKey: .registration)
        compactRate = try c.decodeIfPresent(String.self, forKey: .compactRate)
    }

    public var isRoutable: Bool { registration?.lowercased() == "routable" }
}

public struct CloakDarkbloomOperationStatus: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let action: String
    public let state: String
    public let model: String?
    public let message: String
    public let progress: Double?

    public init(id: String, action: String, state: String, model: String? = nil, message: String = "", progress: Double? = nil) {
        self.id = id; self.action = action; self.state = state; self.model = model; self.message = message; self.progress = progress
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        action = try c.decode(String.self, forKey: .action)
        state = try c.decode(String.self, forKey: .state)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        progress = try c.decodeIfPresent(Double.self, forKey: .progress).flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    public var clampedProgress: Double? {
        guard let progress, progress.isFinite else { return nil }
        return min(1, max(0, progress))
    }

    public var isRunning: Bool { state.lowercased() == "running" }
}

public struct CloakDarkbloomMonitor: Codable, Sendable, Equatable {
    public enum HealthSeverity: String, Sendable, Equatable {
        case live, working, attention, offline
    }

    public let state: String
    public let servingMode: String
    public let providerStatus: String?
    public let routableModelCount: Int
    public let linked: Bool
    public let providerName: String?
    public let version: String?

    public let memoryUsedGB: Double?
    public let memoryBudgetGB: Double?
    public let cloakMemoryGB: Double?
    public let totalRAMGB: Double?
    public let idleMaxRAMGB: Int?
    public let localBurstYielded: Bool
    public let handoffNote: String?

    public let tokensPerSecond: Double?
    public let activeRequests: Int
    public let requestsServed: Int
    public let outputTokens: Int?
    public let uptimeSeconds: Double?
    public let sessionStartedAt: String?
    public let lastHeartbeatAt: String?

    public let sessionEarnedMicroUSD: UInt64?
    public let todayEarnedMicroUSD: UInt64?
    public let weekEarnedMicroUSD: UInt64?
    public let lifetimeEarnedMicroUSD: UInt64?
    public let payoutBalanceMicroUSD: UInt64?
    public let settledRecords: Int?

    public let pausedByQoS: Bool
    public let qosReason: String?
    public let pauseOnBattery: Bool
    public let pauseOnHighThermal: Bool
    public let quietHoursEnabled: Bool

    public let models: [CloakDarkbloomModelStatus]
    public let activeOperation: CloakDarkbloomOperationStatus?

    public init(
        state: String, servingMode: String = "network", providerStatus: String? = nil,
        routableModelCount: Int = 0, linked: Bool = false, providerName: String? = nil, version: String? = nil,
        memoryUsedGB: Double? = nil, memoryBudgetGB: Double? = nil, cloakMemoryGB: Double? = nil,
        totalRAMGB: Double? = nil, idleMaxRAMGB: Int? = nil, localBurstYielded: Bool = false, handoffNote: String? = nil,
        tokensPerSecond: Double? = nil, activeRequests: Int = 0, requestsServed: Int = 0, outputTokens: Int? = nil,
        uptimeSeconds: Double? = nil, sessionStartedAt: String? = nil, lastHeartbeatAt: String? = nil,
        sessionEarnedMicroUSD: UInt64? = nil, todayEarnedMicroUSD: UInt64? = nil, weekEarnedMicroUSD: UInt64? = nil,
        lifetimeEarnedMicroUSD: UInt64? = nil, payoutBalanceMicroUSD: UInt64? = nil, settledRecords: Int? = nil,
        pausedByQoS: Bool = false, qosReason: String? = nil, pauseOnBattery: Bool = false,
        pauseOnHighThermal: Bool = false, quietHoursEnabled: Bool = false,
        models: [CloakDarkbloomModelStatus] = [], activeOperation: CloakDarkbloomOperationStatus? = nil
    ) {
        self.state = state; self.servingMode = servingMode; self.providerStatus = providerStatus
        self.routableModelCount = max(0, routableModelCount); self.linked = linked
        self.providerName = providerName; self.version = version
        self.memoryUsedGB = memoryUsedGB; self.memoryBudgetGB = memoryBudgetGB
        self.cloakMemoryGB = cloakMemoryGB; self.totalRAMGB = totalRAMGB; self.idleMaxRAMGB = idleMaxRAMGB
        self.localBurstYielded = localBurstYielded; self.handoffNote = handoffNote
        self.tokensPerSecond = tokensPerSecond; self.activeRequests = max(0, activeRequests)
        self.requestsServed = max(0, requestsServed); self.outputTokens = outputTokens.map { max(0, $0) }
        self.uptimeSeconds = uptimeSeconds; self.sessionStartedAt = sessionStartedAt; self.lastHeartbeatAt = lastHeartbeatAt
        self.sessionEarnedMicroUSD = sessionEarnedMicroUSD; self.todayEarnedMicroUSD = todayEarnedMicroUSD
        self.weekEarnedMicroUSD = weekEarnedMicroUSD; self.lifetimeEarnedMicroUSD = lifetimeEarnedMicroUSD
        self.payoutBalanceMicroUSD = payoutBalanceMicroUSD; self.settledRecords = settledRecords.map { max(0, $0) }
        self.pausedByQoS = pausedByQoS; self.qosReason = qosReason
        self.pauseOnBattery = pauseOnBattery; self.pauseOnHighThermal = pauseOnHighThermal
        self.quietHoursEnabled = quietHoursEnabled
        self.models = models; self.activeOperation = activeOperation
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func nonNegDouble(_ key: CodingKeys) -> Double? {
            guard let v = try? c.decodeIfPresent(Double.self, forKey: key), v.isFinite, v >= 0 else { return nil }
            return v
        }
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "stopped"
        servingMode = try c.decodeIfPresent(String.self, forKey: .servingMode) ?? "off"
        providerStatus = try c.decodeIfPresent(String.self, forKey: .providerStatus)
        routableModelCount = max(0, try c.decodeIfPresent(Int.self, forKey: .routableModelCount) ?? 0)
        linked = try c.decodeIfPresent(Bool.self, forKey: .linked) ?? false
        providerName = try c.decodeIfPresent(String.self, forKey: .providerName)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        memoryUsedGB = nonNegDouble(.memoryUsedGB)
        memoryBudgetGB = nonNegDouble(.memoryBudgetGB)
        cloakMemoryGB = nonNegDouble(.cloakMemoryGB)
        totalRAMGB = nonNegDouble(.totalRAMGB)
        idleMaxRAMGB = (try? c.decodeIfPresent(Int.self, forKey: .idleMaxRAMGB)).flatMap { $0 > 0 ? $0 : nil }
        localBurstYielded = try c.decodeIfPresent(Bool.self, forKey: .localBurstYielded) ?? false
        handoffNote = try c.decodeIfPresent(String.self, forKey: .handoffNote)
        tokensPerSecond = nonNegDouble(.tokensPerSecond)
        activeRequests = max(0, try c.decodeIfPresent(Int.self, forKey: .activeRequests) ?? 0)
        requestsServed = max(0, try c.decodeIfPresent(Int.self, forKey: .requestsServed) ?? 0)
        outputTokens = (try? c.decodeIfPresent(Int.self, forKey: .outputTokens)).map { max(0, $0) }
        uptimeSeconds = nonNegDouble(.uptimeSeconds)
        sessionStartedAt = try c.decodeIfPresent(String.self, forKey: .sessionStartedAt)
        lastHeartbeatAt = try c.decodeIfPresent(String.self, forKey: .lastHeartbeatAt)
        sessionEarnedMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .sessionEarnedMicroUSD)
        todayEarnedMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .todayEarnedMicroUSD)
        weekEarnedMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .weekEarnedMicroUSD)
        lifetimeEarnedMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .lifetimeEarnedMicroUSD)
        payoutBalanceMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .payoutBalanceMicroUSD)
        settledRecords = (try? c.decodeIfPresent(Int.self, forKey: .settledRecords)).map { max(0, $0) }
        pausedByQoS = try c.decodeIfPresent(Bool.self, forKey: .pausedByQoS) ?? false
        qosReason = try c.decodeIfPresent(String.self, forKey: .qosReason)
        pauseOnBattery = try c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery) ?? false
        pauseOnHighThermal = try c.decodeIfPresent(Bool.self, forKey: .pauseOnHighThermal) ?? false
        quietHoursEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietHoursEnabled) ?? false
        models = try c.decodeIfPresent([CloakDarkbloomModelStatus].self, forKey: .models) ?? []
        activeOperation = try c.decodeIfPresent(CloakDarkbloomOperationStatus.self, forKey: .activeOperation)
    }

    public var resolvedRoutableCount: Int {
        max(routableModelCount, models.filter(\.isRoutable).count)
    }

    public var resolvedMemoryUsedGB: Double {
        if let memoryUsedGB, memoryUsedGB.isFinite, memoryUsedGB >= 0 { return memoryUsedGB }
        return models.filter(\.loaded).compactMap(\.memoryGB).reduce(0, +)
    }

    public var effectiveMemoryBudgetGB: Double? {
        guard let budget = memoryBudgetGB, budget.isFinite, budget > 0 else { return nil }
        if let cap = idleMaxRAMGB, cap > 0 { return min(budget, Double(cap)) }
        return budget
    }

    public var combinedRAMUsedGB: Double {
        max(0, (cloakMemoryGB ?? 0) + resolvedMemoryUsedGB)
    }

    public var ramUtilizationFraction: Double? {
        guard let total = totalRAMGB, total.isFinite, total > 0 else { return nil }
        return min(1.0, max(0.0, combinedRAMUsedGB / total))
    }

    public var isLoadsOnDemand: Bool {
        state.lowercased() == "running" && resolvedMemoryUsedGB == 0
    }

    public var healthSummary: (label: String, severity: HealthSeverity) {
        if localBurstYielded { return ("Yielded", .working) }
        if pausedByQoS { return ("QoS Paused", .attention) }
        switch state.lowercased() {
        case "running":
            if servingMode.lowercased() == "local_only" || servingMode.lowercased() == "localonly" || servingMode.lowercased() == "only_me" {
                return ("Healthy · Local", .live)
            }
            if resolvedRoutableCount > 0 {
                let unit = resolvedRoutableCount == 1 ? "model" : "models"
                return ("Live · \(resolvedRoutableCount) \(unit)", .live)
            }
            if let ps = providerStatus?.lowercased() {
                if ps == "untrusted" { return ("Not Verified", .attention) }
                if ps == "offline" { return ("Connecting", .working) }
                if ps == "online" || ps == "trusted" { return ("Live", .live) }
                if !ps.isEmpty { return (ps.replacingOccurrences(of: "_", with: " ").capitalized, .attention) }
            }
            return ("Joining", .working)
        case "starting": return ("Starting", .working)
        case "draining", "stopping": return ("Draining", .working)
        case "stale": return ("Stale Report", .attention)
        default: return ("Stopped", .offline)
        }
    }

    public var servingModeLabel: String {
        switch servingMode.lowercased() {
        case "network", "both": "Earn (Network + Local)"
        case "local_only", "localonly", "only_me": "My Apps Only"
        case "off": "Off"
        default: servingMode.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public var parsedSessionStartedAt: Date? {
        guard let raw = sessionStartedAt?.trimmedOrNil else { return nil }
        return RegentsTimestamp.parse(raw)
    }

    public var parsedLastHeartbeatAt: Date? {
        guard let raw = lastHeartbeatAt?.trimmedOrNil else { return nil }
        return RegentsTimestamp.parse(raw)
    }

    public var formattedPayoutBalanceUSD: String? { payoutBalanceMicroUSD.map { BaseUSDC(microUnits: $0).formattedUSD } }
    public var formattedSessionEarnedUSD: String? { sessionEarnedMicroUSD.map { BaseUSDC(microUnits: $0).formattedUSD } }
    public var formattedTodayEarnedUSD: String? { todayEarnedMicroUSD.map { BaseUSDC(microUnits: $0).formattedUSD } }
    public var formattedWeekEarnedUSD: String? { weekEarnedMicroUSD.map { BaseUSDC(microUnits: $0).formattedUSD } }
    public var formattedLifetimeEarnedUSD: String? { lifetimeEarnedMicroUSD.map { BaseUSDC(microUnits: $0).formattedUSD } }

    public func validateRedaction() throws {
        var fields: [String] = [
            state, servingMode, providerStatus ?? "", providerName ?? "", version ?? "",
            handoffNote ?? "", qosReason ?? "",
            activeOperation?.action ?? "", activeOperation?.model ?? "", activeOperation?.message ?? "",
        ]
        for model in models {
            fields.append(contentsOf: [model.id, model.displayName, model.quantization ?? "", model.registration ?? "", model.compactRate ?? ""])
        }
        for field in fields where !field.isEmpty {
            if let first = SecretTripwire.scan(field).first {
                throw CloakCompanionValidationError.redactionViolation(first.kind)
            }
            let lower = field.lowercased()
            if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
            }
        }
    }
}

public struct CloakTaskmarketTask: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id, title, requester, status: String
    public let rewardMicroUSD: UInt64?
    public let formattedRewardUSD: String?
    public let progress: Double?
    public let canCancel, canAccept: Bool
    public let createdAt: String
    public let expiresAt, txHash, detail, pendingApprovalId, opKind: String?

    public init(
        id: String, title: String, requester: String, status: String,
        rewardMicroUSD: UInt64? = nil, formattedRewardUSD: String? = nil,
        progress: Double? = nil, canCancel: Bool = false, canAccept: Bool = false,
        createdAt: String, expiresAt: String? = nil, txHash: String? = nil, detail: String? = nil,
        pendingApprovalId: String? = nil, opKind: String? = nil
    ) {
        self.id = id; self.title = title; self.requester = requester; self.status = status
        self.rewardMicroUSD = rewardMicroUSD; self.formattedRewardUSD = formattedRewardUSD
        self.progress = progress; self.canCancel = canCancel; self.canAccept = canAccept
        self.createdAt = createdAt; self.expiresAt = expiresAt; self.txHash = txHash; self.detail = detail
        self.pendingApprovalId = pendingApprovalId; self.opKind = opKind
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        requester = try c.decodeIfPresent(String.self, forKey: .requester) ?? ""
        status = try c.decode(String.self, forKey: .status)
        rewardMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .rewardMicroUSD)
        formattedRewardUSD = try c.decodeIfPresent(String.self, forKey: .formattedRewardUSD)
        progress = try c.decodeIfPresent(Double.self, forKey: .progress)
        canCancel = try c.decodeIfPresent(Bool.self, forKey: .canCancel) ?? false
        canAccept = try c.decodeIfPresent(Bool.self, forKey: .canAccept) ?? false
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        txHash = try c.decodeIfPresent(String.self, forKey: .txHash)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        pendingApprovalId = try c.decodeIfPresent(String.self, forKey: .pendingApprovalId)
        opKind = try c.decodeIfPresent(String.self, forKey: .opKind)
    }

    public var pendingApprovalUUID: UUID? {
        guard let raw = pendingApprovalId?.trimmedOrNil else { return nil }
        return UUID(uuidString: raw)
    }

    public var displayOpKindLabel: String? {
        guard let raw = opKind?.trimmedOrNil else { return nil }
        switch raw {
        case "claimTask": return "Claim Task"
        case "submitWork": return "Submit Work"
        case "forfeitClaim": return "Forfeit Claim"
        case "releaseTask": return "Release Task"
        case "declineHire": return "Decline Hire"
        case "createTask": return "Create Task"
        case "acceptSubmission": return "Accept Submission"
        case "acceptSubmissions": return "Accept Submissions"
        case "requestRevision": return "Request Revision"
        case "rejectDelivery": return "Reject Delivery"
        case "rejectSubmission": return "Reject Submission"
        case "settleTask": return "Settle Task"
        case "refundExpired": return "Refund Expired"
        case "requesterTimeout": return "Requester Timeout"
        case "cancelTask": return "Cancel Task"
        case "rateTask": return "Rate Task"
        case "setWithdrawalAddress": return "Withdrawal Address"
        case "withdraw": return "Withdraw"
        default:
            var out = ""
            for ch in raw {
                if ch == "_" { out.append(" ") }
                else if ch.isUppercase, !out.isEmpty, out.last != " " { out.append(" "); out.append(ch) }
                else { out.append(ch) }
            }
            return out.capitalized
        }
    }

    public var clampedProgress: Double? {
        guard let progress, progress.isFinite else { return nil }
        return min(max(progress, 0), 1)
    }

    public var displayRewardUSD: String {
        if let rewardMicroUSD { return BaseUSDC(microUnits: rewardMicroUSD).formattedUSD }
        if let formattedRewardUSD { return BaseUSDC.formatUSD(formattedRewardUSD) }
        return "$0.00"
    }

    public var parsedCreatedDate: Date? {
        guard let d = RegentsTimestamp.parse(createdAt), d.timeIntervalSince1970 > 86_400 else { return nil }
        return d
    }

    public var parsedExpiresDate: Date? {
        guard let expiresAt, let d = RegentsTimestamp.parse(expiresAt), d.timeIntervalSince1970 > 86_400 else { return nil }
        return d
    }

    public var statusLabel: String {
        switch status {
        case "offered": "Offered"; case "queued": "Queued"; case "running": "Running"
        case "verifying": "Verifying"; case "completed": "Completed"; case "paid": "Paid"
        case "failed": "Failed"; case "cancelled": "Cancelled"; case "expired": "Expired"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

public struct CloakTaskmarketStatus: Codable, Sendable, Equatable {
    public let status: String
    public let canControl, workerEnabled, autoAccept, pausedByQoS: Bool
    public let activeTaskCount, queuedTaskCount, completedTaskCount: Int
    public let totalEarnedMicroUSD: UInt64?
    public let formattedEarnedUSD: String?
    public let pendingEscrowMicroUSD: UInt64?
    public let formattedPendingUSD: String?
    public let settlement: String
    public let activeModel: String?
    public let detail: String
    public let activeTasks: [CloakTaskmarketTask]

    public init(
        status: String, canControl: Bool = false, workerEnabled: Bool = false,
        autoAccept: Bool = false, pausedByQoS: Bool = false,
        activeTaskCount: Int = 0, queuedTaskCount: Int = 0, completedTaskCount: Int = 0,
        totalEarnedMicroUSD: UInt64? = nil, formattedEarnedUSD: String? = nil,
        pendingEscrowMicroUSD: UInt64? = nil, formattedPendingUSD: String? = nil,
        settlement: String = "Base USDC · x402", activeModel: String? = nil,
        detail: String = "", activeTasks: [CloakTaskmarketTask] = []
    ) {
        self.status = status; self.canControl = canControl; self.workerEnabled = workerEnabled
        self.autoAccept = autoAccept; self.pausedByQoS = pausedByQoS
        self.activeTaskCount = activeTaskCount; self.queuedTaskCount = queuedTaskCount
        self.completedTaskCount = completedTaskCount
        self.totalEarnedMicroUSD = totalEarnedMicroUSD; self.formattedEarnedUSD = formattedEarnedUSD
        self.pendingEscrowMicroUSD = pendingEscrowMicroUSD; self.formattedPendingUSD = formattedPendingUSD
        self.settlement = settlement; self.activeModel = activeModel; self.detail = detail
        self.activeTasks = activeTasks
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        canControl = try c.decodeIfPresent(Bool.self, forKey: .canControl) ?? false
        workerEnabled = try c.decodeIfPresent(Bool.self, forKey: .workerEnabled) ?? false
        autoAccept = try c.decodeIfPresent(Bool.self, forKey: .autoAccept) ?? false
        pausedByQoS = try c.decodeIfPresent(Bool.self, forKey: .pausedByQoS) ?? false
        activeTaskCount = try c.decodeIfPresent(Int.self, forKey: .activeTaskCount) ?? 0
        queuedTaskCount = try c.decodeIfPresent(Int.self, forKey: .queuedTaskCount) ?? 0
        completedTaskCount = try c.decodeIfPresent(Int.self, forKey: .completedTaskCount) ?? 0
        totalEarnedMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .totalEarnedMicroUSD)
        formattedEarnedUSD = try c.decodeIfPresent(String.self, forKey: .formattedEarnedUSD)
        pendingEscrowMicroUSD = try c.decodeIfPresent(UInt64.self, forKey: .pendingEscrowMicroUSD)
        formattedPendingUSD = try c.decodeIfPresent(String.self, forKey: .formattedPendingUSD)
        settlement = try c.decodeIfPresent(String.self, forKey: .settlement) ?? "Base USDC · x402"
        activeModel = try c.decodeIfPresent(String.self, forKey: .activeModel)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        activeTasks = try c.decodeIfPresent([CloakTaskmarketTask].self, forKey: .activeTasks) ?? []
    }

    public var isRunning: Bool { status == "running" || status == "starting" }
    public var isComingSoon: Bool { status == "coming_soon" }

    public var resolvedEarnedUSDC: BaseUSDC? {
        if let totalEarnedMicroUSD { return BaseUSDC(microUnits: totalEarnedMicroUSD) }
        guard let formattedEarnedUSD else { return nil }
        return BaseUSDC.parse(formattedEarnedUSD, allowZero: true)
    }

    public var displayEarnedUSD: String {
        resolvedEarnedUSDC?.formattedUSD ?? formattedEarnedUSD ?? "$0.00"
    }

    public var displayPendingUSD: String {
        if let pendingEscrowMicroUSD { return BaseUSDC(microUnits: pendingEscrowMicroUSD).formattedUSD }
        if let formattedPendingUSD { return BaseUSDC.formatUSD(formattedPendingUSD) }
        return "$0.00"
    }

    public var offeredTaskCount: Int {
        activeTasks.filter { $0.status == "offered" || $0.canAccept }.count
    }

    public var settlementAssetSymbol: String {
        if settlement.localizedCaseInsensitiveContains("OUSD") { return "OUSD" }
        if settlement.localizedCaseInsensitiveContains("USDC") { return "USDC" }
        return ""
    }

    public var statusLabel: String {
        switch status {
        case "running": "Running"; case "starting": "Starting"; case "stopping": "Stopping"
        case "stopped": "Stopped"; case "paused_qos": "QoS Paused"; case "not_set_up": "Setup Needed"
        case "coming_soon": "Coming Soon"; case "unavailable": "Unavailable"; case "error": "Attention"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

public struct CloakSpendGuardrailsStatus: Codable, Sendable, Equatable, Hashable {
    public let enabled: Bool
    public let dailySpentMicroUSD: UInt64
    public let dailyLimitMicroUSD: UInt64
    public let formattedDailySpent: String
    public let formattedDailyLimit: String
    public let quarantined: Bool
    public let quarantineReason: String?

    public init(
        enabled: Bool,
        dailySpentMicroUSD: UInt64 = 0,
        dailyLimitMicroUSD: UInt64 = 0,
        formattedDailySpent: String = "$0.00",
        formattedDailyLimit: String = "$0.00",
        quarantined: Bool = false,
        quarantineReason: String? = nil
    ) {
        self.enabled = enabled; self.dailySpentMicroUSD = dailySpentMicroUSD; self.dailyLimitMicroUSD = dailyLimitMicroUSD
        self.formattedDailySpent = formattedDailySpent; self.formattedDailyLimit = formattedDailyLimit
        self.quarantined = quarantined; self.quarantineReason = quarantineReason?.trimmedOrNil
    }

    public var burnRatio: Double {
        guard dailyLimitMicroUSD > 0 else { return 0 }
        return min(max(Double(dailySpentMicroUSD) / Double(dailyLimitMicroUSD), 0), 1)
    }
}

public struct CloakMemoryGovernorStatus: Codable, Sendable, Equatable, Hashable {
    public let activeEngine: String?
    public let activeModel: String?
    public let usedRAMGB: Double
    public let budgetRAMGB: Double
    public let totalRAMGB: Double
    public let canPreemptForChat: Bool

    public init(
        activeEngine: String? = nil, activeModel: String? = nil,
        usedRAMGB: Double = 0, budgetRAMGB: Double = 0, totalRAMGB: Double = 0,
        canPreemptForChat: Bool = false
    ) {
        self.activeEngine = activeEngine?.trimmedOrNil; self.activeModel = activeModel?.trimmedOrNil
        self.usedRAMGB = usedRAMGB.isFinite ? max(0, usedRAMGB) : 0
        self.budgetRAMGB = budgetRAMGB.isFinite ? max(0, budgetRAMGB) : 0
        self.totalRAMGB = totalRAMGB.isFinite ? max(0, totalRAMGB) : 0
        self.canPreemptForChat = canPreemptForChat
    }

    public var usageFraction: Double {
        guard totalRAMGB > 0 else { return 0 }
        return min(max(usedRAMGB / totalRAMGB, 0), 1)
    }
}

public struct CloakActiveEngineSummary: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let kind: String
    public let name: String
    public let status: String
    public let primaryMetricLabel: String?
    public let primaryMetricValue: String?
    public let secondaryDetail: String?
    public let activeRunCount: Int
    public let canStop: Bool
    public let hardwareBadge: String?
    public let pendingApprovalId: String?

    public init(
        id: String, kind: String, name: String, status: String,
        primaryMetricLabel: String? = nil, primaryMetricValue: String? = nil,
        secondaryDetail: String? = nil, activeRunCount: Int = 0,
        canStop: Bool = false, hardwareBadge: String? = nil, pendingApprovalId: String? = nil
    ) {
        self.id = id; self.kind = kind; self.name = name; self.status = status
        self.primaryMetricLabel = primaryMetricLabel?.trimmedOrNil
        self.primaryMetricValue = primaryMetricValue?.trimmedOrNil
        self.secondaryDetail = secondaryDetail?.trimmedOrNil
        self.activeRunCount = max(0, activeRunCount)
        self.canStop = canStop
        self.hardwareBadge = hardwareBadge?.trimmedOrNil
        self.pendingApprovalId = pendingApprovalId?.trimmedOrNil
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? id
        name = try c.decode(String.self, forKey: .name)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "idle"
        primaryMetricLabel = try c.decodeIfPresent(String.self, forKey: .primaryMetricLabel)?.trimmedOrNil
        primaryMetricValue = try c.decodeIfPresent(String.self, forKey: .primaryMetricValue)?.trimmedOrNil
        secondaryDetail = try c.decodeIfPresent(String.self, forKey: .secondaryDetail)?.trimmedOrNil
        activeRunCount = max(0, try c.decodeIfPresent(Int.self, forKey: .activeRunCount) ?? 0)
        canStop = try c.decodeIfPresent(Bool.self, forKey: .canStop) ?? false
        hardwareBadge = try c.decodeIfPresent(String.self, forKey: .hardwareBadge)?.trimmedOrNil
        pendingApprovalId = try c.decodeIfPresent(String.self, forKey: .pendingApprovalId)?.trimmedOrNil
    }

    public var isRunning: Bool {
        let lower = status.lowercased()
        return lower == "running" || lower == "active" || lower == "serving" || lower == "sampling"
    }

    public var statusLabel: String {
        switch status.lowercased() {
        case "running", "active": "Running"
        case "sampling": "Sampling"
        case "serving": "Serving"
        case "paused", "paused_qos": "Paused"
        case "idle": "Idle"
        case "error", "attention": "Attention"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public var systemSymbol: String {
        switch kind.lowercased() {
        case "yukon": "chart.line.uptrend.xyaxis"
        case "bioemu", "bio", "molecule": "atom"
        case "marimo": "book.pages.fill"
        case "antseed": "antenna.radiowaves.left.and.right"
        case "arkhai": "cpu.fill"
        case "poidh": "camera.viewfinder"
        case "sealed_vm", "vm": "shippingbox.fill"
        case "pearl": "sparkles"
        default: "gearshape.2.fill"
        }
    }
}

public struct CloakRemoteControlStatus: Codable, Sendable, Equatable {
    public let version: Int
    public let platform: CloakDesktopPlatform
    public let deviceName: String
    public let securityProfile: CloakSecurityProfile
    public let appsPaused: Bool
    public let connectedAppCount: Int
    public let earn: CloakEarnStatus
    public let taskmarket: CloakTaskmarketStatus?
    public let darkbloom: CloakDarkbloomMonitor?
    public let capabilities: [String]
    public let policyEpoch: UInt64?
    public let postureHash: String?
    public let strictOfflineSession: Bool?
    public let spendGuardrails: CloakSpendGuardrailsStatus?
    public let memoryGovernor: CloakMemoryGovernorStatus?
    public let pendingAgentHomeProposalCount: Int
    public let activeEngines: [CloakActiveEngineSummary]
    public let updatedAt: String

    public init(
        version: Int = 1, platform: CloakDesktopPlatform = .macos, deviceName: String,
        securityProfile: CloakSecurityProfile, appsPaused: Bool, connectedAppCount: Int,
        earn: CloakEarnStatus, taskmarket: CloakTaskmarketStatus? = nil,
        darkbloom: CloakDarkbloomMonitor? = nil,
        capabilities: [String] = [],
        policyEpoch: UInt64? = nil,
        postureHash: String? = nil,
        strictOfflineSession: Bool? = nil,
        spendGuardrails: CloakSpendGuardrailsStatus? = nil,
        memoryGovernor: CloakMemoryGovernorStatus? = nil,
        pendingAgentHomeProposalCount: Int = 0,
        activeEngines: [CloakActiveEngineSummary] = [],
        updatedAt: String
    ) {
        self.version = version; self.platform = platform; self.deviceName = deviceName
        self.securityProfile = securityProfile; self.appsPaused = appsPaused
        self.connectedAppCount = connectedAppCount; self.earn = earn
        self.taskmarket = taskmarket; self.darkbloom = darkbloom
        self.capabilities = capabilities
        self.policyEpoch = policyEpoch
        self.postureHash = postureHash?.trimmedOrNil
        self.strictOfflineSession = strictOfflineSession
        self.spendGuardrails = spendGuardrails
        self.memoryGovernor = memoryGovernor
        self.pendingAgentHomeProposalCount = max(0, pendingAgentHomeProposalCount)
        self.activeEngines = activeEngines
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        platform = try c.decodeIfPresent(CloakDesktopPlatform.self, forKey: .platform) ?? .unknown
        deviceName = try c.decode(String.self, forKey: .deviceName)
        securityProfile = try c.decode(CloakSecurityProfile.self, forKey: .securityProfile)
        appsPaused = try c.decodeIfPresent(Bool.self, forKey: .appsPaused) ?? false
        connectedAppCount = try c.decodeIfPresent(Int.self, forKey: .connectedAppCount) ?? 0
        earn = try c.decode(CloakEarnStatus.self, forKey: .earn)
        taskmarket = try c.decodeIfPresent(CloakTaskmarketStatus.self, forKey: .taskmarket)
        darkbloom = try c.decodeIfPresent(CloakDarkbloomMonitor.self, forKey: .darkbloom)
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        policyEpoch = try c.decodeIfPresent(UInt64.self, forKey: .policyEpoch)
        postureHash = try c.decodeIfPresent(String.self, forKey: .postureHash)?.trimmedOrNil
        strictOfflineSession = try c.decodeIfPresent(Bool.self, forKey: .strictOfflineSession)
        spendGuardrails = try c.decodeIfPresent(CloakSpendGuardrailsStatus.self, forKey: .spendGuardrails)
        memoryGovernor = try c.decodeIfPresent(CloakMemoryGovernorStatus.self, forKey: .memoryGovernor)
        pendingAgentHomeProposalCount = max(0, try c.decodeIfPresent(Int.self, forKey: .pendingAgentHomeProposalCount) ?? 0)
        activeEngines = try c.decodeIfPresent([CloakActiveEngineSummary].self, forKey: .activeEngines) ?? []
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }

    public var humanFirstPostureLabel: String {
        if strictOfflineSession == true { return "Strict Offline Session" }
        switch securityProfile {
        case .localOnly: return "Local only"
        case .anonCloud: return "Anon only"
        case .privateCloud: return "All modes"
        }
    }

    public var parsedUpdatedAt: Date? {
        guard let raw = updatedAt.trimmedOrNil else { return nil }
        return RegentsTimestamp.parse(raw)
    }

    public var combinedEarnedUSDC: BaseUSDC {
        var amounts = earn.providers.compactMap(\.resolvedEarnedUSDC)
        if amounts.isEmpty, let dbSession = darkbloom?.sessionEarnedMicroUSD {
            amounts.append(BaseUSDC(microUnits: dbSession))
        }
        if let tm = taskmarket?.resolvedEarnedUSDC { amounts.append(tm) }
        return BaseUSDC.sum(amounts)
    }

    public func validateRedaction() throws {
        var fields = [deviceName] + capabilities
        if let postureHash {
            if let first = SecretTripwire.scan(postureHash).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
            guard postureHash.hasPrefix("sha256:"), postureHash.count == 71,
                  postureHash.dropFirst(7).allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
                throw CloakCompanionValidationError.redactionViolation("Malformed postureHash")
            }
        }
        if let sg = spendGuardrails {
            fields.append(contentsOf: [sg.formattedDailySpent, sg.formattedDailyLimit, sg.quarantineReason ?? ""])
        }
        if let mg = memoryGovernor {
            fields.append(contentsOf: [mg.activeEngine ?? "", mg.activeModel ?? ""])
        }
        for engine in activeEngines {
            fields.append(contentsOf: [
                engine.id, engine.kind, engine.name, engine.status,
                engine.primaryMetricLabel ?? "", engine.primaryMetricValue ?? "",
                engine.secondaryDetail ?? "", engine.hardwareBadge ?? "", engine.pendingApprovalId ?? "",
            ])
        }
        for p in earn.providers { fields.append(contentsOf: [p.name, p.activeModel ?? "", p.formattedEarnedUSD ?? "", p.settlement, p.detail]) }
        if let tm = taskmarket {
            fields.append(contentsOf: [tm.formattedEarnedUSD ?? "", tm.formattedPendingUSD ?? "", tm.settlement, tm.activeModel ?? "", tm.detail])
            for t in tm.activeTasks {
                if let txHash = t.txHash?.trimmedOrNil, !Self.isValidTransactionHash(txHash) {
                    throw CloakCompanionValidationError.redactionViolation("Malformed transaction hash")
                }
                fields.append(contentsOf: [t.title, t.requester, t.formattedRewardUSD ?? "", t.detail ?? "", t.pendingApprovalId ?? "", t.opKind ?? ""])
            }
        }
        try darkbloom?.validateRedaction()
        for field in fields {
            if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
            let lower = field.lowercased()
            if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
            }
        }
    }

    static func isValidTransactionHash(_ raw: String) -> Bool {
        guard raw.count == 66, raw.hasPrefix("0x") || raw.hasPrefix("0X") else { return false }
        return raw.dropFirst(2).allSatisfy(\.isHexDigit)
    }
}

// MARK: - Personal Agent Home, OpenFace Phase 2C, Wallet Allowances & LAN Intelligence DTOs

public struct CloakAgentHomePackSummary: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let packVersion: UInt64
    public let handoffCount: Int
    public let hasLocalNotes: Bool
    public let updatedAt: String

    public init(id: String, name: String, packVersion: UInt64 = 1, handoffCount: Int = 0, hasLocalNotes: Bool = false, updatedAt: String = "") {
        self.id = id; self.name = name; self.packVersion = packVersion
        self.handoffCount = max(0, handoffCount); self.hasLocalNotes = hasLocalNotes; self.updatedAt = updatedAt
    }
}

public struct CloakAgentHomePendingProposal: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let opId: String
    public let summary: String
    public let exactEffect: String
    public let proposalHash: String
    public let policyEpoch: UInt64
    public let postureHash: String
    public let destinationLabel: String
    public let costCeilingMicroUsd: UInt64
    public let expiresAt: String

    public init(
        id: String, opId: String, summary: String, exactEffect: String, proposalHash: String,
        policyEpoch: UInt64, postureHash: String, destinationLabel: String,
        costCeilingMicroUsd: UInt64 = 0, expiresAt: String
    ) {
        self.id = id; self.opId = opId; self.summary = summary; self.exactEffect = exactEffect
        self.proposalHash = proposalHash; self.policyEpoch = policyEpoch; self.postureHash = postureHash
        self.destinationLabel = destinationLabel; self.costCeilingMicroUsd = costCeilingMicroUsd; self.expiresAt = expiresAt
    }
}

public struct CloakAgentHomeReceiptSummary: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let opId: String
    public let outcome: String
    public let verified: Bool
    public let completedAt: String

    public init(id: String, opId: String, outcome: String, verified: Bool, completedAt: String) {
        self.id = id; self.opId = opId; self.outcome = outcome; self.verified = verified; self.completedAt = completedAt
    }
}

public struct CloakAgentHomeSnapshot: Codable, Sendable, Equatable, Hashable {
    public let policyEpoch: UInt64?
    public let postureHash: String?
    public let packs: [CloakAgentHomePackSummary]
    public let pendingProposals: [CloakAgentHomePendingProposal]
    public let recentReceipts: [CloakAgentHomeReceiptSummary]

    public init(
        policyEpoch: UInt64? = nil, postureHash: String? = nil,
        packs: [CloakAgentHomePackSummary] = [],
        pendingProposals: [CloakAgentHomePendingProposal] = [],
        recentReceipts: [CloakAgentHomeReceiptSummary] = []
    ) {
        self.policyEpoch = policyEpoch; self.postureHash = postureHash?.trimmedOrNil
        self.packs = packs; self.pendingProposals = pendingProposals; self.recentReceipts = recentReceipts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policyEpoch = try c.decodeIfPresent(UInt64.self, forKey: .policyEpoch)
        postureHash = try c.decodeIfPresent(String.self, forKey: .postureHash)?.trimmedOrNil
        packs = try c.decodeIfPresent([CloakAgentHomePackSummary].self, forKey: .packs) ?? []
        pendingProposals = try c.decodeIfPresent([CloakAgentHomePendingProposal].self, forKey: .pendingProposals) ?? []
        recentReceipts = try c.decodeIfPresent([CloakAgentHomeReceiptSummary].self, forKey: .recentReceipts) ?? []
    }

    public func validateRedaction() throws {
        var fields: [String] = []
        for p in packs { fields.append(contentsOf: [p.id, p.name]) }
        for pr in pendingProposals { fields.append(contentsOf: [pr.id, pr.opId, pr.summary, pr.exactEffect, pr.destinationLabel]) }
        for r in recentReceipts { fields.append(contentsOf: [r.id, r.opId, r.outcome]) }
        for field in fields {
            if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
            let lower = field.lowercased()
            if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
            }
        }
    }
}

public struct CloakAgentHomeCaptureRequest: Codable, Sendable, Equatable {
    public let title: String
    public let content: String
    public let source: String
    public init(title: String, content: String, source: String = "iphone") {
        self.title = title; self.content = content; self.source = source
    }
}

public struct CloakAgentHomeCaptureResponse: Codable, Sendable, Equatable {
    public let captured: Bool
    public let packId: String?
    public let packVersion: UInt64?
}

public struct OpenFaceDiscoverQuantOption: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let quant: String
    public let includePattern: String?
    public let sizeBytes: Int64
    public let hardwareFit: CloakDesktopHardwareFit?
    public var id: String { "\(quant):\(includePattern ?? "")" }

    public init(quant: String, includePattern: String? = nil, sizeBytes: Int64 = 0, hardwareFit: CloakDesktopHardwareFit? = nil) {
        self.quant = quant; self.includePattern = includePattern?.trimmedOrNil
        self.sizeBytes = max(0, sizeBytes); self.hardwareFit = hardwareFit
    }
}

public struct OpenFaceDiscoverModel: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let repoId: String
    public let revision: String
    public let manifestDigest: String?
    public let installedOnDesktop: Bool
    public let recommendedQuant: String?
    public let availableQuants: [OpenFaceDiscoverQuantOption]
    public let openface: CloakOpenFaceProvenance

    public init(
        id: String, name: String, repoId: String, revision: String, manifestDigest: String? = nil,
        installedOnDesktop: Bool = false, recommendedQuant: String? = nil,
        availableQuants: [OpenFaceDiscoverQuantOption] = [], openface: CloakOpenFaceProvenance
    ) {
        self.id = id; self.name = name; self.repoId = repoId; self.revision = revision
        self.manifestDigest = manifestDigest?.trimmedOrNil; self.installedOnDesktop = installedOnDesktop
        self.recommendedQuant = recommendedQuant?.trimmedOrNil; self.availableQuants = availableQuants; self.openface = openface
    }

    public func validateRedaction() throws {
        try CloakMeshRedactionGuard.validateSafeText(id)
        try CloakMeshRedactionGuard.validateSafeText(name)
        try CloakMeshRedactionGuard.validateRelativePath(repoId, fieldName: "Invalid repository identifier")
        try CloakMeshRedactionGuard.validateRevisionHex(revision, fieldName: "Invalid revision SHA")
        if let manifestDigest {
            if let first = SecretTripwire.scan(manifestDigest).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
            guard CloakMeshRedactionGuard.isLowerHex(manifestDigest, expectedCount: 64) else {
                throw CloakCompanionValidationError.redactionViolation("Invalid manifestDigest")
            }
        }
        for q in availableQuants {
            try CloakMeshRedactionGuard.validateSafeText(q.quant)
            if let inc = q.includePattern { try CloakMeshRedactionGuard.validateRelativePath(inc, fieldName: "Invalid includePattern") }
            try q.hardwareFit?.validateRedaction()
        }
        try openface.validateRedaction()
    }
}

public struct OpenFaceDiscoverResponse: Codable, Sendable, Equatable {
    public let mirrorHost: String
    public let verifiedOnly: Bool
    public let desktopHardwareLabel: String?
    public let desktopTorActive: Bool
    public let models: [OpenFaceDiscoverModel]

    public init(mirrorHost: String = "openface.co", verifiedOnly: Bool = true, desktopHardwareLabel: String? = nil, desktopTorActive: Bool = false, models: [OpenFaceDiscoverModel] = []) {
        self.mirrorHost = mirrorHost; self.verifiedOnly = verifiedOnly
        self.desktopHardwareLabel = desktopHardwareLabel?.trimmedOrNil; self.desktopTorActive = desktopTorActive; self.models = models
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mirrorHost = try c.decodeIfPresent(String.self, forKey: .mirrorHost) ?? "openface.co"
        verifiedOnly = try c.decodeIfPresent(Bool.self, forKey: .verifiedOnly) ?? true
        desktopHardwareLabel = try c.decodeIfPresent(String.self, forKey: .desktopHardwareLabel)?.trimmedOrNil
        desktopTorActive = try c.decodeIfPresent(Bool.self, forKey: .desktopTorActive) ?? false
        models = try c.decodeIfPresent([OpenFaceDiscoverModel].self, forKey: .models) ?? []
    }

    public func validateRedaction() throws {
        try CloakMeshRedactionGuard.validateMirrorHost(mirrorHost)
        if let hw = desktopHardwareLabel { try CloakMeshRedactionGuard.validateSafeText(hw) }
        for m in models { try m.validateRedaction() }
    }
}

public struct OpenFaceStageRequest: Codable, Sendable, Equatable {
    public let sourceHost: String
    public let repoId: String
    public let revision: String
    public let manifestDigest: String?
    public let quant: String?
    public let includePattern: String?
    public let preferTransport: String?

    public init(sourceHost: String, repoId: String, revision: String, manifestDigest: String? = nil, quant: String? = nil, includePattern: String? = nil, preferTransport: String? = nil) {
        self.sourceHost = sourceHost; self.repoId = repoId; self.revision = revision
        self.manifestDigest = manifestDigest; self.quant = quant; self.includePattern = includePattern; self.preferTransport = preferTransport
    }
}

public struct OpenFaceStageResponse: Codable, Sendable, Equatable {
    public let status: String
    public let message: String?
    public init(status: String, message: String? = nil) { self.status = status; self.message = message }
}

public struct CloakDesktopAllowanceEntry: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let chainId: UInt64
    public let token: String
    public let tokenSymbol: String
    public let spender: String
    public let spenderLabel: String
    public let allowanceFormatted: String
    public let isUnlimited: Bool
    public var id: String { "\(chainId):\(token.lowercased()):\(spender.lowercased())" }

    public init(chainId: UInt64, token: String, tokenSymbol: String, spender: String, spenderLabel: String, allowanceFormatted: String, isUnlimited: Bool) {
        self.chainId = chainId; self.token = token; self.tokenSymbol = tokenSymbol
        self.spender = spender; self.spenderLabel = spenderLabel
        self.allowanceFormatted = allowanceFormatted; self.isUnlimited = isUnlimited
    }
}

public enum CloakDesktopAllowancePolicy {
    public static let localOnlyBlockedMessage = "ERC-20 allowance scans are blocked while iPhone is in Local-Only mode. Switch Allowed Connections in Settings or Control Deck to scan via Tor."

    public static func isAllowanceScanAllowed(policy: AllowedConnectionsPolicy) -> Bool {
        policy != .localOnly
    }
}

