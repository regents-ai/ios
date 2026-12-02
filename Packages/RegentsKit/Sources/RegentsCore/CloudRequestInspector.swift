import CryptoKit
import Foundation

// MARK: - Cloak-Ported Cloud Request Inspector & Immutable Receipts

public struct CloudWireMessage: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let role: String
    public let content: String

    public init(index: Int, role: String, content: String) {
        self.id = "\(index)-\(role)"
        self.role = role
        self.content = content
    }
}

public struct CloudRequestReplacement: Codable, Identifiable, Sendable, Equatable {
    public var id: String { alias }
    public let alias: String
    public let original: String
    public let kind: String

    public init(alias: String, original: String, kind: String) {
        self.alias = alias
        self.original = original
        self.kind = kind
    }

    public static func extract(
        from aliasMap: [String: String],
        in messages: [CloudWireMessage]
    ) -> [CloudRequestReplacement] {
        guard !aliasMap.isEmpty, !messages.isEmpty else { return [] }
        let combined = messages.map(\.content).joined(separator: "\n")
        return aliasMap.compactMap { alias, original in
            guard combined.contains(alias) else { return nil }
            let trimmed = alias.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let kind = trimmed.lastIndex(of: "_").map { String(trimmed[..<$0]) } ?? trimmed
            return CloudRequestReplacement(alias: alias, original: original, kind: kind)
        }
        .sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
    }
}

/// Prepared outbound cloud request reviewed by the user before sending (optional
/// "Review cloud request" mode) and frozen into a `SentCloudReceipt` after transmission is confirmed.
public struct PreparedCloudRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let fingerprint: String
    public let threadID: UUID
    public let route: InferenceRoute
    public let providerName: String
    public let modelName: String
    public let transport: String
    public let outgoingText: String
    public let wireMessages: [CloudWireMessage]
    public let replacements: [CloudRequestReplacement]
    public let replacementCount: Int
    public let priorTurnCount: Int
    public let localContextExcludedNote: String
    public let redactionMap: RedactionMap
    public let preparedAt: Date

    public init(
        id: UUID = UUID(),
        threadID: UUID,
        route: InferenceRoute,
        wireMessages: [CloudWireMessage],
        outgoingText: String,
        redactionMap: RedactionMap,
        replacementCount: Int,
        priorTurnCount: Int,
        localContextExcludedNote: String = "Local USER.md, MEMORY.md, and local-only attachments are excluded from cloud requests.",
        preparedAt: Date = Date()
    ) {
        self.id = id
        self.threadID = threadID
        self.route = route
        self.providerName = route.shortProviderName
        self.modelName = route.displayTitle
        self.transport = "Direct HTTPS (ephemeral · inherits iOS VPN/Orbot)"
        self.outgoingText = outgoingText
        self.wireMessages = wireMessages
        self.redactionMap = redactionMap
        self.replacements = CloudRequestReplacement.extract(from: redactionMap.aliases, in: wireMessages)
        self.replacementCount = replacementCount
        self.priorTurnCount = priorTurnCount
        self.localContextExcludedNote = localContextExcludedNote
        self.preparedAt = preparedAt

        var hasher = SHA256()
        hasher.update(data: Data(threadID.uuidString.utf8))
        hasher.update(data: Data(route.displayTitle.utf8))
        for msg in wireMessages {
            hasher.update(data: Data(msg.role.utf8))
            hasher.update(data: Data(msg.content.utf8))
        }
        self.fingerprint = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// A cloud request record. Older builds saved these before transmission could be confirmed.
public struct SentCloudReceipt: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let providerName: String
    public let modelName: String
    public let transport: String
    public let outgoingText: String
    public let wireMessages: [CloudWireMessage]
    public let replacements: [CloudRequestReplacement]
    public let replacementCount: Int
    public let priorTurnCount: Int
    public let localContextExcludedNote: String
    public let sentAt: Date
    // An absent confirmation identifies a request saved by an older app version.
    private let transportConfirmed: Bool?
    public var hasConfirmedTransmission: Bool { transportConfirmed == true }
    public var restoredPlaceholderCount: Int

    /// Create this receipt after the transport confirms the approved request body was sent.
    public init(from prepared: PreparedCloudRequest, sentAt: Date = Date(), restoredPlaceholderCount: Int = 0) {
        self.id = prepared.id
        self.providerName = prepared.providerName
        self.modelName = prepared.modelName
        self.transport = prepared.transport
        self.outgoingText = prepared.outgoingText
        self.wireMessages = prepared.wireMessages
        self.replacements = prepared.replacements
        self.replacementCount = prepared.replacementCount
        self.priorTurnCount = prepared.priorTurnCount
        self.localContextExcludedNote = prepared.localContextExcludedNote
        self.sentAt = sentAt
        self.transportConfirmed = true
        self.restoredPlaceholderCount = restoredPlaceholderCount
    }

    public var pillLabel: String {
        if !hasConfirmedTransmission { return "Earlier request · View" }
        if replacementCount == 0 {
            return "What Regents sent · View"
        }
        return replacementCount == 1
            ? "1 detail shielded · View"
            : "\(replacementCount) details shielded · View"
    }
}
