import CryptoKit
import Foundation

// MARK: - Inference Routing & Honest Privacy Boundaries

public enum ReasoningEffort: String, Codable, Sendable, CaseIterable, Identifiable {
    case none, low, medium, high
    public var id: String { rawValue }

    public var label: String {
        switch self { case .none: "Instant"; case .low: "Fast"; case .medium: "Balanced"; case .high: "Deep" }
    }

    public var templateValue: String {
        switch self { case .none: "0"; case .low: "0.2"; case .medium: "0.7"; case .high: "0.9" }
    }
}

public enum CloudPrivacyTier: String, Codable, Sendable, Equatable, CaseIterable {
    case tee, `private`, anonymous
    public var label: String {
        switch self { case .tee: "TEE"; case .private: "Private"; case .anonymous: "Anonymous" }
    }
}

public enum OnDeviceModelID: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case nanbeige43_3B = "nanbeige-4.3-3b"
    case inkling2Mini = "inkling-2-mini"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nanbeige43_3B: "Nanbeige 4.3 3B"
        case .inkling2Mini: "Inkling 2 Mini"
        }
    }

    public var sizeLabel: String {
        switch self {
        case .nanbeige43_3B: "3.20 GB"
        case .inkling2Mini: "9.45 GB"
        }
    }

    public var isRecommended: Bool { self == .nanbeige43_3B }

    public var summary: String {
        switch self {
        case .nanbeige43_3B: "Recommended · Looped 4.17B reasoning model (QAT 4-bit MLX, Apache-2.0) · 3.20 GB"
        case .inkling2Mini: "Split-quant MoE reasoning model (LookAtMyQuant MLX) · 9.45 GB"
        }
    }
}

public enum InferenceRoute: Codable, Sendable, Equatable, Hashable {
    case hybridAuto(effort: ReasoningEffort = .medium, preferredDesktopModel: String? = nil)
    case onDeviceNanbeige(effort: ReasoningEffort)
    case onDeviceInkling(effort: ReasoningEffort)
    case cloakMac(modelName: String)
    case venice(modelID: String, modelName: String, tier: CloudPrivacyTier)
    case boundless(modelID: String, modelName: String)

    public var displayTitle: String {
        switch self {
        case .hybridAuto(_, let preferred): preferred?.trimmedOrNil.map { "Auto · \($0)" } ?? "Auto (Hybrid)"
        case .onDeviceNanbeige(let effort): "Nanbeige 4.3 3B · \(effort.label)"
        case .onDeviceInkling(let effort): "Inkling 2 Mini · \(effort.label)"
        case .cloakMac(let name): name.trimmedOrNil ?? "Cloak Desktop"
        case .venice(_, let name, _), .boundless(_, let name): name
        }
    }

    public var shortProviderName: String {
        switch self {
        case .hybridAuto: "Auto Hybrid"
        case .onDeviceNanbeige, .onDeviceInkling: "On-Device"
        case .cloakMac: "Cloak Desktop"
        case .venice: "Venice"; case .boundless: "Boundless"
        }
    }

    public var isOnDevice: Bool {
        switch self {
        case .onDeviceNanbeige, .onDeviceInkling: true
        default: false
        }
    }

    public var onDeviceModelID: OnDeviceModelID? {
        switch self {
        case .onDeviceNanbeige: .nanbeige43_3B
        case .onDeviceInkling: .inkling2Mini
        default: nil
        }
    }

    public var onDeviceEffort: ReasoningEffort? {
        switch self {
        case .onDeviceNanbeige(let effort), .onDeviceInkling(let effort), .hybridAuto(let effort, _): effort
        default: nil
        }
    }

    public var isPairedMac: Bool { if case .cloakMac = self { true } else { false } }
    public var isHybridAuto: Bool { if case .hybridAuto = self { true } else { false } }

    public var privacyBoundary: PrivacyBoundary {
        switch self {
        case .hybridAuto:
            PrivacyBoundary(
                badge: "Hybrid Auto · Local-First",
                detail: "Streams from your paired Cloak Desktop when reachable, falls back automatically to On-Device MLX (Nanbeige 4.3 3B or Inkling 2 Mini), and only escalates to Privacy-Shielded Cloud when allowed and neither local option is available.",
                leavesDevice: false
            )
        case .onDeviceNanbeige:
            PrivacyBoundary(badge: "On this iPhone · 0 bytes sent", detail: "Nanbeige 4.3 3B runs locally via Apple Silicon Metal (MLX). Nothing leaves your device.", leavesDevice: false)
        case .onDeviceInkling:
            PrivacyBoundary(badge: "On this iPhone · 0 bytes sent", detail: "Inkling 2 Mini runs locally via Apple Silicon Metal (MLX). Nothing leaves your device.", leavesDevice: false)
        case .cloakMac(let modelName):
            PrivacyBoundary(badge: "Paired Desktop · LAN / Tailscale", detail: "Runs \(modelName.trimmedOrNil ?? "locally") through Cloak on your paired desktop over LAN Bonjour or private Tailscale. Prompts stay on your own hardware.", leavesDevice: false)
        case .venice(_, _, .tee):
            PrivacyBoundary(badge: "Direct HTTPS · Venice TEE", detail: "Venice runs this model in hardware TEE with zero retention. Direct HTTPS exposes your IP to Venice (use Orbot/VPN to mask IP).", leavesDevice: true)
        case .venice(_, _, .private):
            PrivacyBoundary(badge: "Direct HTTPS · Venice Private", detail: "Venice commits to zero prompt retention. Direct HTTPS exposes your IP to Venice (use Orbot/VPN to mask IP).", leavesDevice: true)
        case .venice(_, _, .anonymous):
            PrivacyBoundary(badge: "Direct HTTPS · Venice Anonymous", detail: "Venice forwards prompts to an upstream model host without your Venice account. Direct HTTPS exposes your IP.", leavesDevice: true)
        case .boundless:
            PrivacyBoundary(badge: "Direct HTTPS · Boundless MPP", detail: "Paid per request via Tempo USDC.e MPP with no account. Direct HTTPS exposes your IP to Boundless (use Orbot/VPN to mask IP).", leavesDevice: true)
        }
    }
}

public struct PrivacyBoundary: Sendable, Equatable {
    public let badge: String
    public let detail: String
    public let leavesDevice: Bool
}

// MARK: - Chat Messages, Tool Calls & Human Approvals

public enum ChatRole: String, Codable, Sendable, Equatable { case system, user, assistant, tool }

public struct ChatToolCall: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let argumentsJSON: String
    public init(id: String = UUID().uuidString, name: String, argumentsJSON: String) {
        self.id = id; self.name = name; self.argumentsJSON = argumentsJSON
    }
}

public struct PendingWalletApproval: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable, Equatable { case awaitingUser, signed, dismissed }
    public let id: String
    public let recipientName: String
    public let recipientAddress: String
    public let amountUSDC: String
    public let note: String
    public var state: State
    public var txHash: String?

    public init(
        id: String = UUID().uuidString, recipientName: String, recipientAddress: String,
        amountUSDC: String, note: String, state: State = .awaitingUser, txHash: String? = nil
    ) {
        self.id = id; self.recipientName = recipientName; self.recipientAddress = recipientAddress
        self.amountUSDC = amountUSDC; self.note = note; self.state = state; self.txHash = txHash
    }
}

public struct LocalAttachment: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case pdf, imageOCR, textFile
        public var symbol: String {
            switch self { case .pdf: "doc.richtext"; case .imageOCR: "text.viewfinder"; case .textFile: "doc.text" }
        }
    }

    public let id: UUID
    public let name: String
    public let kind: Kind
    public let extractedText: String
    public let coverageNotice: String?
    public let byteCount: Int

    public init(id: UUID = UUID(), name: String, kind: Kind, extractedText: String, byteCount: Int, coverageNotice: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.coverageNotice = coverageNotice
        self.extractedText = extractedText; self.byteCount = byteCount
    }
}

public struct GenerationMetrics: Codable, Sendable, Equatable {
    public var timeToFirstVisibleAnswerSeconds: Double?
    public let tokensPerSecond: Double?
    public let timeToFirstTokenSeconds: Double?
    public let generatedTokens: Int?
    public let reasoningTokens: Int?
    public let promptTokens: Int?
    public let cachedPrefixTokens: Int?
    public let peakMemoryGB: Double?
    public let costUSD: Decimal?

    public init(
        tokensPerSecond: Double? = nil, timeToFirstTokenSeconds: Double? = nil, generatedTokens: Int? = nil,
        reasoningTokens: Int? = nil, promptTokens: Int? = nil, cachedPrefixTokens: Int? = nil,
        peakMemoryGB: Double? = nil, costUSD: Decimal? = nil
    ) {
        self.tokensPerSecond = tokensPerSecond; self.timeToFirstTokenSeconds = timeToFirstTokenSeconds
        self.generatedTokens = generatedTokens; self.reasoningTokens = reasoningTokens
        self.promptTokens = promptTokens; self.cachedPrefixTokens = cachedPrefixTokens
        self.peakMemoryGB = peakMemoryGB; self.costUSD = costUSD
    }
}

public struct ChatMessage: Codable, Sendable, Equatable, Identifiable {
    public enum Interruption: String, Codable, Sendable { case memoryPressure, background }

    public let id: UUID
    public let role: ChatRole
    public var text: String
    public var thinking: String?
    public var wasStopped = false
    public var interruption: Interruption?
    public var answerModel: String?
    public var darkbloomYielded = false
    public var toolName: String?
    public var toolCalls: [ChatToolCall]
    public var attachments: [LocalAttachment]
    public var walletApproval: PendingWalletApproval?
    public var cloudReceipt: SentCloudReceipt?
    public var metrics: GenerationMetrics?
    public let createdAt: Date

    public init(
        id: UUID = UUID(), role: ChatRole, text: String, thinking: String? = nil, toolName: String? = nil,
        toolCalls: [ChatToolCall] = [], attachments: [LocalAttachment] = [],
        walletApproval: PendingWalletApproval? = nil, cloudReceipt: SentCloudReceipt? = nil,
        metrics: GenerationMetrics? = nil, createdAt: Date = Date()
    ) {
        self.id = id; self.role = role; self.text = text; self.thinking = thinking; self.toolName = toolName
        self.toolCalls = toolCalls; self.attachments = attachments; self.walletApproval = walletApproval
        self.cloudReceipt = cloudReceipt; self.metrics = metrics; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, role, text, thinking, wasStopped, interruption, answerModel, darkbloomYielded, toolName, toolCalls, attachments, walletApproval, cloudReceipt, metrics, createdAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(ChatRole.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        wasStopped = try c.decodeIfPresent(Bool.self, forKey: .wasStopped) ?? false
        answerModel = try c.decodeIfPresent(String.self, forKey: .answerModel)
        darkbloomYielded = try c.decodeIfPresent(Bool.self, forKey: .darkbloomYielded) ?? false
        interruption = try c.decodeIfPresent(Interruption.self, forKey: .interruption)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        toolCalls = try c.decodeIfPresent([ChatToolCall].self, forKey: .toolCalls) ?? []
        attachments = try c.decodeIfPresent([LocalAttachment].self, forKey: .attachments) ?? []
        walletApproval = try c.decodeIfPresent(PendingWalletApproval.self, forKey: .walletApproval)
        cloudReceipt = try c.decodeIfPresent(SentCloudReceipt.self, forKey: .cloudReceipt)
        metrics = try c.decodeIfPresent(GenerationMetrics.self, forKey: .metrics)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }

    public var effectivePromptText: String {
        guard !attachments.isEmpty else { return text }
        let blocks = attachments.map { item in
            let notice = item.coverageNotice.map { "\n[Document coverage: \($0)]" } ?? ""
            return "[Attachment: \(item.name)]\(notice)\n\(item.extractedText)"
        }.joined(separator: "\n\n")
        return text.isEmpty ? blocks : "\(blocks)\n\n\(text)"
    }
}

public struct ChatThread: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public var route: InferenceRoute
    public var toolsEnabled: Bool
    public var systemPrompt: String
    public var parameters: InferenceParameters
    public var isPinned: Bool
    public var cloakThreadID: UUID?
    public var cloakReceivedTransferID: UUID?
    public var cloakReceivedPeer: UUID?
    public var pendingCloakTransfer: CloakTranscript?
    public var pendingCloakPeer: UUID?
    public var draftText: String?
    public var messages: [ChatMessage]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), title: String = "New Chat", route: InferenceRoute = .onDeviceInkling(effort: .medium),
        toolsEnabled: Bool = false, systemPrompt: String = "", parameters: InferenceParameters = .balanced,
        isPinned: Bool = false, messages: [ChatMessage] = [], updatedAt: Date = Date()
    ) {
        self.id = id; self.title = title; self.route = route; self.toolsEnabled = toolsEnabled
        self.systemPrompt = systemPrompt; self.parameters = parameters; self.isPinned = isPinned
        self.messages = messages; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, route, toolsEnabled, systemPrompt, parameters, isPinned, draftText
        case cloakThreadID, cloakReceivedTransferID, cloakReceivedPeer, pendingCloakTransfer, pendingCloakPeer, messages, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        route = try c.decode(InferenceRoute.self, forKey: .route)
        toolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .toolsEnabled) ?? false
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        parameters = try c.decodeIfPresent(InferenceParameters.self, forKey: .parameters) ?? .balanced
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        cloakThreadID = try c.decodeIfPresent(UUID.self, forKey: .cloakThreadID)
        cloakReceivedPeer = try c.decodeIfPresent(UUID.self, forKey: .cloakReceivedPeer)
        cloakReceivedTransferID = try c.decodeIfPresent(UUID.self, forKey: .cloakReceivedTransferID)
        pendingCloakTransfer = try c.decodeIfPresent(CloakTranscript.self, forKey: .pendingCloakTransfer)
        pendingCloakPeer = try c.decodeIfPresent(UUID.self, forKey: .pendingCloakPeer)
        draftText = try c.decodeIfPresent(String.self, forKey: .draftText)
        messages = try c.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public func exportMarkdown() -> String {
        var lines = ["# \(title)", "", "- **Model:** \(route.displayTitle)", "- **Privacy:** \(route.privacyBoundary.badge)", ""]
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines += ["> **System Prompt:** \(systemPrompt)", ""]
        }
        for message in messages where message.role == .user || message.role == .assistant {
            lines += [message.role == .user ? "## User" : "## Assistant", ""]
            if let thinking = message.thinking, !thinking.isEmpty {
                lines += ["<details><summary>Reasoning</summary>", "", thinking, "", "</details>", ""]
            }
            lines += [message.text, ""]
        }
        return lines.joined(separator: "\n")
    }
}

public enum StreamEvent: Sendable, Equatable {
    case thinking(String), text(String), toolCall(ChatToolCall), completed(GenerationMetrics)
}

// MARK: - ChaCha20-Poly1305 Encrypted Thread Store

public struct EncryptedChatStore: Sendable {
    private static let authTag = Data("regents.chat.threads.v1".utf8)
    public let fileURL: URL
    private let key: SymmetricKey

    public init(fileURL: URL, key: SymmetricKey) { self.fileURL = fileURL; self.key = key }

    public func load(allowMissingFile: Bool = true) throws -> [ChatThread] {
        let sealed: Data
        do { sealed = try Data(contentsOf: fileURL) }
        catch CocoaError.fileReadNoSuchFile where allowMissingFile { return [] }
        let plaintext = try ChaChaPoly.open(try ChaChaPoly.SealedBox(combined: sealed), using: key, authenticating: Self.authTag)
        return try RegentsJSON.decode([ChatThread].self, from: plaintext)
    }

    public func save(_ threads: [ChatThread]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plaintext = try RegentsJSON.encode(threads)
        let sealed = try ChaChaPoly.seal(plaintext, using: key, authenticating: Self.authTag).combined
        try sealed.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
