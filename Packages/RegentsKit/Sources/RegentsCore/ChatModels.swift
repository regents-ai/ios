import CryptoKit
import Foundation

// MARK: - Inference Routing & Honest Privacy Boundaries

public enum ReasoningEffort: String, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case low
    case medium
    case high

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: "Instant"
        case .low: "Fast"
        case .medium: "Balanced"
        case .high: "Deep"
        }
    }

    /// Exact numeric representation expected by Inkling-2-Mini's `chat_template.jinja`.
    public var templateValue: String {
        switch self {
        case .none: "0"
        case .low: "0.2"
        case .medium: "0.7"
        case .high: "0.9"
        }
    }
}

public enum CloudPrivacyTier: String, Codable, Sendable, Equatable, CaseIterable {
    case tee
    case `private`
    case anonymous

    public var label: String {
        switch self {
        case .tee: "TEE"
        case .private: "Private"
        case .anonymous: "Anonymous"
        }
    }
}

public enum InferenceRoute: Codable, Sendable, Equatable, Hashable {
    case onDeviceInkling(effort: ReasoningEffort)
    case cloakMac(modelName: String)
    case venice(modelID: String, modelName: String, tier: CloudPrivacyTier)
    case boundless(modelID: String, modelName: String)

    public var displayTitle: String {
        switch self {
        case .onDeviceInkling(let effort):
            "Inkling 2 Mini · \(effort.label)"
        case .cloakMac(let modelName):
            modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Cloak on Mac" : modelName
        case .venice(_, let name, _):
            name
        case .boundless(_, let name):
            name
        }
    }

    public var shortProviderName: String {
        switch self {
        case .onDeviceInkling: "On-Device"
        case .cloakMac: "Cloak on Mac"
        case .venice: "Venice"
        case .boundless: "Boundless"
        }
    }

    /// True when inference executes on a paired Cloak Mac companion rather than on this iPhone or a third-party cloud.
    public var isPairedMac: Bool {
        if case .cloakMac = self { return true }
        return false
    }

    public var privacyBoundary: PrivacyBoundary {
        switch self {
        case .onDeviceInkling:
            PrivacyBoundary(
                badge: "On this iPhone · 0 bytes sent",
                detail: "Inkling 2 Mini runs locally via Apple Silicon Metal (MLX). Nothing leaves your device.",
                leavesDevice: false
            )
        case .cloakMac(let modelName):
            PrivacyBoundary(
                badge: "Paired Mac · LAN / Tailscale",
                detail: "Runs \(modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "locally" : modelName) through Cloak on your paired Mac over LAN Bonjour or private Tailscale. Prompts stay on your own hardware.",
                leavesDevice: false
            )
        case .venice(_, _, .tee):
            PrivacyBoundary(
                badge: "Direct HTTPS · Venice TEE",
                detail: "Venice runs this model in hardware TEE with zero retention. Direct HTTPS exposes your IP to Venice (use Orbot/VPN to mask IP).",
                leavesDevice: true
            )
        case .venice(_, _, .private):
            PrivacyBoundary(
                badge: "Direct HTTPS · Venice Private",
                detail: "Venice commits to zero prompt retention. Direct HTTPS exposes your IP to Venice (use Orbot/VPN to mask IP).",
                leavesDevice: true
            )
        case .venice(_, _, .anonymous):
            PrivacyBoundary(
                badge: "Direct HTTPS · Venice Anonymous",
                detail: "Venice forwards prompts to an upstream model host without your Venice account. Direct HTTPS exposes your IP.",
                leavesDevice: true
            )
        case .boundless:
            PrivacyBoundary(
                badge: "Direct HTTPS · Boundless MPP",
                detail: "Paid per request via Tempo USDC.e MPP with no account. Direct HTTPS exposes your IP to Boundless (use Orbot/VPN to mask IP).",
                leavesDevice: true
            )
        }
    }
}

public struct PrivacyBoundary: Sendable, Equatable {
    public let badge: String
    public let detail: String
    public let leavesDevice: Bool
}

// MARK: - Chat Messages, Tool Calls & Human Approvals

public enum ChatRole: String, Codable, Sendable, Equatable {
    case system
    case user
    case assistant
    case tool
}

public struct ChatToolCall: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String = UUID().uuidString, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

/// Proposed financial action produced by a tool call. Never auto-signed;
/// rendered as an explicit confirmation card for human wallet signing.
public struct PendingWalletApproval: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable, Equatable {
        case awaitingUser
        case signed
        case dismissed
    }

    public let id: String
    public let recipientName: String
    public let recipientAddress: String
    public let amountUSDC: String
    public let note: String
    public var state: State
    public var txHash: String?

    public init(
        id: String = UUID().uuidString,
        recipientName: String,
        recipientAddress: String,
        amountUSDC: String,
        note: String,
        state: State = .awaitingUser,
        txHash: String? = nil
    ) {
        self.id = id
        self.recipientName = recipientName
        self.recipientAddress = recipientAddress
        self.amountUSDC = amountUSDC
        self.note = note
        self.state = state
        self.txHash = txHash
    }
}

public struct LocalAttachment: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case pdf
        case imageOCR
        case textFile

        public var symbol: String {
            switch self {
            case .pdf: "doc.richtext"
            case .imageOCR: "text.viewfinder"
            case .textFile: "doc.text"
            }
        }
    }

    public let id: UUID
    public let name: String
    public let kind: Kind
    public let extractedText: String
    public let coverageNotice: String?
    public let byteCount: Int

    public init(
        id: UUID = UUID(),
        name: String,
        kind: Kind,
        extractedText: String,
        byteCount: Int,
        coverageNotice: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.coverageNotice = coverageNotice
        self.extractedText = extractedText
        self.byteCount = byteCount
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
        tokensPerSecond: Double? = nil,
        timeToFirstTokenSeconds: Double? = nil,
        generatedTokens: Int? = nil,
        reasoningTokens: Int? = nil,
        promptTokens: Int? = nil,
        cachedPrefixTokens: Int? = nil,
        peakMemoryGB: Double? = nil,
        costUSD: Decimal? = nil
    ) {
        self.tokensPerSecond = tokensPerSecond
        self.timeToFirstTokenSeconds = timeToFirstTokenSeconds
        self.generatedTokens = generatedTokens
        self.reasoningTokens = reasoningTokens
        self.promptTokens = promptTokens
        self.cachedPrefixTokens = cachedPrefixTokens
        self.peakMemoryGB = peakMemoryGB
        self.costUSD = costUSD
    }
}

public struct ChatMessage: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let role: ChatRole
    public var text: String
    public var thinking: String?
    public var wasStopped = false
    public enum Interruption: String, Codable, Sendable {
        case memoryPressure, background
    }
    public var interruption: Interruption?
    public var answerModel: String?
    public var toolName: String?
    public var toolCalls: [ChatToolCall]
    public var attachments: [LocalAttachment]
    public var walletApproval: PendingWalletApproval?
    public var cloudReceipt: SentCloudReceipt?
    public var metrics: GenerationMetrics?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        thinking: String? = nil,
        toolName: String? = nil,
        toolCalls: [ChatToolCall] = [],
        attachments: [LocalAttachment] = [],
        walletApproval: PendingWalletApproval? = nil,
        cloudReceipt: SentCloudReceipt? = nil,
        metrics: GenerationMetrics? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinking = thinking
        self.toolName = toolName
        self.toolCalls = toolCalls
        self.attachments = attachments
        self.walletApproval = walletApproval
        self.cloudReceipt = cloudReceipt
        self.metrics = metrics
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, role, text, thinking, wasStopped, interruption, answerModel, toolName, toolCalls, attachments, walletApproval, cloudReceipt, metrics, createdAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(ChatRole.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        wasStopped = try c.decodeIfPresent(Bool.self, forKey: .wasStopped) ?? false
        answerModel = try c.decodeIfPresent(String.self, forKey: .answerModel)
        interruption = try c.decodeIfPresent(Interruption.self, forKey: .interruption)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        toolCalls = try c.decodeIfPresent([ChatToolCall].self, forKey: .toolCalls) ?? []
        attachments = try c.decodeIfPresent([LocalAttachment].self, forKey: .attachments) ?? []
        walletApproval = try c.decodeIfPresent(PendingWalletApproval.self, forKey: .walletApproval)
        cloudReceipt = try c.decodeIfPresent(SentCloudReceipt.self, forKey: .cloudReceipt)
        metrics = try c.decodeIfPresent(GenerationMetrics.self, forKey: .metrics)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }

    /// Combines user message text with any local attachment excerpts for prompt construction.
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
    /// When enabled, the thread exposes Regents assistant tools (`list_agents`,
    /// `get_wallet_balance`, `list_payment_requests`, `draft_agent_payment`).
    public var toolsEnabled: Bool
    public var systemPrompt: String
    public var parameters: InferenceParameters
    public var isPinned: Bool
    public var cloakThreadID: UUID?
    public var cloakReceivedTransferID: UUID?
    public var cloakReceivedPeer: UUID?
    public var pendingCloakTransfer: CloakTranscript?
    public var pendingCloakPeer: UUID?
    /// Unsent composer text stays inside the encrypted history.
    public var draftText: String?
    public var messages: [ChatMessage]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "New Chat",
        route: InferenceRoute = .onDeviceInkling(effort: .medium),
        toolsEnabled: Bool = false,
        systemPrompt: String = "",
        parameters: InferenceParameters = .balanced,
        isPinned: Bool = false,
        messages: [ChatMessage] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.route = route
        self.toolsEnabled = toolsEnabled
        self.systemPrompt = systemPrompt
        self.parameters = parameters
        self.isPinned = isPinned
        self.messages = messages
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, route, toolsEnabled, systemPrompt, parameters, isPinned, draftText, cloakThreadID, cloakReceivedTransferID, cloakReceivedPeer, pendingCloakTransfer, pendingCloakPeer, messages, updatedAt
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

    /// Exports the thread as clean standalone Markdown for sharing or archiving.
    public func exportMarkdown() -> String {
        var lines: [String] = [
            "# \(title)",
            "",
            "- **Model:** \(route.displayTitle)",
            "- **Privacy:** \(route.privacyBoundary.badge)",
            "",
        ]
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("> **System Prompt:** \(systemPrompt)")
            lines.append("")
        }
        for message in messages where message.role == .user || message.role == .assistant {
            let speaker = message.role == .user ? "## User" : "## Assistant"
            lines.append(speaker)
            lines.append("")
            if let thinking = message.thinking, !thinking.isEmpty {
                lines.append("<details><summary>Reasoning</summary>")
                lines.append("")
                lines.append(thinking)
                lines.append("")
                lines.append("</details>")
                lines.append("")
            }
            lines.append(message.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

public enum StreamEvent: Sendable, Equatable {
    case thinking(String)
    case text(String)
    case toolCall(ChatToolCall)
    case completed(GenerationMetrics)
}

// MARK: - ChaCha20-Poly1305 Encrypted Thread Store

/// Persists chat threads sealed with ChaCha20-Poly1305 so private conversations
/// never sit on disk in plaintext.
public struct EncryptedChatStore: Sendable {
    private static let authTag = Data("regents.chat.threads.v1".utf8)
    public let fileURL: URL
    private let key: SymmetricKey

    public init(fileURL: URL, key: SymmetricKey) {
        self.fileURL = fileURL
        self.key = key
    }

    public func load(allowMissingFile: Bool = true) throws -> [ChatThread] {
        let sealed: Data
        do {
            sealed = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile where allowMissingFile {
            return []
        }
        let box = try ChaChaPoly.SealedBox(combined: sealed)
        let plaintext = try ChaChaPoly.open(box, using: key, authenticating: Self.authTag)
        return try JSONDecoder().decode([ChatThread].self, from: plaintext)
    }

    public func save(_ threads: [ChatThread]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plaintext = try JSONEncoder().encode(threads)
        let sealed = try ChaChaPoly.seal(plaintext, using: key, authenticating: Self.authTag).combined
        try sealed.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
