import Foundation

// MARK: - LM Studio-Style Sampling & Generation Controls

public struct InferenceParameters: Codable, Sendable, Equatable, Hashable {
    /// `0.0` runs exact greedy argmax (fastest MLX path on iPhone). `> 0` runs
    /// temperature + top-k + top-p sampling over full logits.
    public var temperature: Double
    public var topP: Double
    public var topK: Int
    public var repetitionPenalty: Double
    public var maxTokens: Int
    public var stopSequences: [String]

    public static let balanced = InferenceParameters(
        temperature: 0.0,
        topP: 0.95,
        topK: 40,
        repetitionPenalty: 1.05,
        maxTokens: 1024,
        stopSequences: []
    )

    public static let creative = InferenceParameters(
        temperature: 0.75,
        topP: 0.92,
        topK: 50,
        repetitionPenalty: 1.08,
        maxTokens: 1536,
        stopSequences: []
    )

    public static let deterministicCode = InferenceParameters(
        temperature: 0.0,
        topP: 1.0,
        topK: 0,
        repetitionPenalty: 1.0,
        maxTokens: 2048,
        stopSequences: []
    )

    public init(
        temperature: Double = 0.0,
        topP: Double = 0.95,
        topK: Int = 40,
        repetitionPenalty: Double = 1.05,
        maxTokens: Int = 1024,
        stopSequences: [String] = []
    ) {
        self.temperature = min(max(temperature, 0.0), 2.0)
        self.topP = min(max(topP, 0.05), 1.0)
        self.topK = max(topK, 0)
        self.repetitionPenalty = min(max(repetitionPenalty, 1.0), 2.0)
        self.maxTokens = min(max(maxTokens, 64), 8192)
        self.stopSequences = stopSequences
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// True when exact greedy argmax can be used with zero extra logit-allocation overhead.
    public var usesGreedyFastPath: Bool {
        temperature <= 0.0001 && repetitionPenalty <= 1.0001
    }
}

// MARK: - System Prompt Presets

public struct SystemPromptPreset: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let symbol: String
    public let prompt: String

    public init(id: String, name: String, symbol: String, prompt: String) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.prompt = prompt
    }

    public static let catalog: [SystemPromptPreset] = [
        SystemPromptPreset(
            id: "default",
            name: "Default",
            symbol: "sparkles",
            prompt: ""
        ),
        SystemPromptPreset(
            id: "concise",
            name: "Concise",
            symbol: "bolt",
            prompt: "Answer clearly and concisely. Lead with the direct answer, avoid filler, and use short bullet points when listing steps."
        ),
        SystemPromptPreset(
            id: "engineer",
            name: "Code & Systems",
            symbol: "chevron.left.forwardslash.chevron.right",
            prompt: "You are a senior systems and Swift/TypeScript engineer. Give exact, compilable code, call out edge cases and security pitfalls, and keep prose tight."
        ),
        SystemPromptPreset(
            id: "security",
            name: "Security Auditor",
            symbol: "shield.lefthalf.filled",
            prompt: "Review prompts, smart contracts, and architectures adversarially. Separate confirmed vulnerabilities from assumptions and prioritize concrete fixes."
        ),
        SystemPromptPreset(
            id: "writer",
            name: "Clear Writer",
            symbol: "pencil.line",
            prompt: "Write natural, direct, human prose without marketing hype, clichés, or unnecessary hedging. Preserve the user's voice."
        ),
        SystemPromptPreset(
            id: "tutor",
            name: "First-Principles Tutor",
            symbol: "book",
            prompt: "Explain concepts from first principles using intuition first, then concrete examples and clean notation."
        ),
    ]
}

// MARK: - Cloak-Style Allowed Connections Security Profile

public enum AllowedConnectionsPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Zero cloud AI traffic: only on-device Inkling 2 Mini (+ explicit model downloads
    /// and local attachments/memory). Hard-blocks Venice & Boundless AI calls.
    case localOnly
    /// Allows on-device Inkling 2 Mini plus private remote models (Venice Private/TEE
    /// and Boundless MPP), enforced with Privacy Shield, per-thread provider locks,
    /// and immutable "What Regents Sent" receipts.
    case cloudAllowed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .localOnly: "On this iPhone only"
        case .cloudAllowed: "Cloud allowed"
        }
    }

    public var shortTitle: String {
        switch self {
        case .localOnly: "iPhone only"
        case .cloudAllowed: "Cloud allowed"
        }
    }

    public var symbol: String {
        switch self {
        case .localOnly: "lock.iphone"
        case .cloudAllowed: "network"
        }
    }

    public var summary: String {
        switch self {
        case .localOnly:
            "Inkling answers on this iPhone. Venice and Boundless requests are blocked. You can download models and choose specific chat text to send to your paired Cloak desktop."
        case .cloudAllowed:
            "Allows on-device Inkling 2 Mini plus Venice (Private/TEE) and Boundless (MPP), with pre-send Secret Tripwire, reversible alias redaction, and request receipts."
        }
    }

    public var allowsRemoteAI: Bool {
        self == .cloudAllowed
    }

    public func refusalMessage(for provider: String) -> String {
        "\(provider) is blocked by your 'On this iPhone only' policy. Switch Allowed Connections to 'Cloud allowed' in the Control Deck or Settings to send remote AI requests."
    }
}

// MARK: - Cloak-Style Active Guarantees Rail

public struct ActiveGuarantee: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let detail: String
    public let symbol: String
    public let isStrong: Bool

    public init(id: String, title: String, detail: String, symbol: String, isStrong: Bool) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.isStrong = isStrong
    }

    public static func evaluate(
        route: InferenceRoute,
        policy: AllowedConnectionsPolicy,
        shieldEnabled: Bool,
        reviewBeforeCloudSend: Bool,
        hasLocalMemory: Bool,
        toolsEnabled: Bool
    ) -> [ActiveGuarantee] {
        var items: [ActiveGuarantee] = []

        switch route {
        case .onDeviceInkling:
            items.append(ActiveGuarantee(
                id: "local-exec",
                title: "On-device Apple Silicon MLX",
                detail: "Prompts and replies stay strictly inside this iPhone (0 bytes sent).",
                symbol: "cpu",
                isStrong: true
            ))
            if hasLocalMemory {
                items.append(ActiveGuarantee(
                    id: "local-mem",
                    title: "Local USER.md / MEMORY.md active",
                    detail: "Injected strictly in local mode — never included in cloud requests.",
                    symbol: "memorychip",
                    isStrong: true
                ))
            }
        case .cloakMac(let modelName):
            let resolvedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(ActiveGuarantee(
                id: "cloak-mac-exec",
                title: resolvedModel.isEmpty ? "Cloak on Mac · Local Model" : "Cloak on Mac · \(resolvedModel)",
                detail: "Routed directly to your paired Mac over LAN Bonjour or private Tailscale, honoring Cloak’s security profile and approved folders.",
                symbol: "laptopcomputer.and.iphone",
                isStrong: true
            ))
        case .venice(_, _, let tier):
            items.append(ActiveGuarantee(
                id: "venice-tier",
                title: "Venice \(tier.label) · Zero retention",
                detail: tier == .tee
                    ? "Hardware TEE enclave execution with zero prompt logging."
                    : "Venice commits to zero prompt retention. Direct HTTPS exposes your IP (use Orbot/VPN to mask IP).",
                symbol: "lock.shield",
                isStrong: tier == .tee
            ))
        case .boundless:
            items.append(ActiveGuarantee(
                id: "boundless-mpp",
                title: "Boundless · Accountless MPP",
                detail: "Per-request settlement with no Boundless user account. Direct HTTPS exposes your IP (use Orbot/VPN to mask IP).",
                symbol: "network.badge.shield.half.filled",
                isStrong: false
            ))
        }

        if route.privacyBoundary.leavesDevice {
            items.append(ActiveGuarantee(
                id: "privacy-shield",
                title: shieldEnabled ? "Privacy Shield & Secret Tripwire ON" : "Privacy Shield OFF",
                detail: shieldEnabled
                    ? "Blocks private keys & seed phrases; aliases emails, 0x addresses, .eth names, IPs, and custom private terms before sending."
                    : "Raw prompt text is sent directly without local secret scanning or alias redaction.",
                symbol: shieldEnabled ? "checkmark.shield.fill" : "exclamationmark.shield",
                isStrong: shieldEnabled
            ))
            if reviewBeforeCloudSend {
                items.append(ActiveGuarantee(
                    id: "review-cloud",
                    title: "Review cloud request ON",
                    detail: "Inspect exact destination, wire payload, and alias map before every remote send.",
                    symbol: "eye.circle",
                    isStrong: true
                ))
            }
        }

        items.append(ActiveGuarantee(
            id: "encrypted-store",
            title: "ChaCha20-Poly1305 encrypted history",
            detail: "Sealed on disk using a device-only Keychain key (never synced to iCloud).",
            symbol: "key.fill",
            isStrong: true
        ))

        if toolsEnabled {
            items.append(ActiveGuarantee(
                id: "human-signed",
                title: "Human-signed Base wallet guard",
                detail: "AI tools can inspect balances and draft transfers, never sign or move USDC automatically.",
                symbol: "signature",
                isStrong: true
            ))
        }

        if policy == .localOnly {
            items.append(ActiveGuarantee(
                id: "policy-local",
                title: "Policy: On this iPhone only",
                detail: "Remote AI providers are hard-blocked across the app.",
                symbol: "lock.iphone",
                isStrong: true
            ))
        }

        return items
    }
}
