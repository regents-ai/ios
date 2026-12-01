import Foundation

// MARK: - Cloak-Ported Pre-Send Privacy Shield (Secret Tripwire + Reversible Aliases)

public struct PrivacyShieldPolicy: Codable, Equatable, Sendable {
    /// Hard-block outbound cloud requests containing private keys, seed phrases, or API secrets.
    public var blockSecrets: Bool
    /// Replace sensitive entities (custom private terms, 0x EVM addresses, .eth ENS names,
    /// emails, and non-loopback IPv4 addresses) with reversible aliases before cloud sends,
    /// then restore them locally in replies.
    public var maskEntities: Bool
    /// User-configured private terms (names, projects, companies, handles).
    public var privateTerms: [String]

    public static let standard = PrivacyShieldPolicy(
        blockSecrets: true,
        maskEntities: true,
        privateTerms: []
    )

    public static let disabled = PrivacyShieldPolicy(
        blockSecrets: false,
        maskEntities: false,
        privateTerms: []
    )

    public init(
        blockSecrets: Bool = true,
        maskEntities: Bool = true,
        privateTerms: [String] = []
    ) {
        self.blockSecrets = blockSecrets
        self.maskEntities = maskEntities
        self.privateTerms = privateTerms
    }

    public var isActive: Bool { blockSecrets || maskEntities }

    public static func parsePrivateTerms(_ raw: String) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for token in raw.components(separatedBy: CharacterSet(charactersIn: ",\n\r;")) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

public struct SecretFinding: Equatable, Sendable {
    public let kind: String

    public init(kind: String) {
        self.kind = kind
    }
}

public enum PrivacyShieldError: Error, LocalizedError, Sendable, Equatable {
    case secretBlocked([SecretFinding])

    public var errorDescription: String? {
        switch self {
        case .secretBlocked(let findings):
            let labels = findings.map(\.kind).joined(separator: ", ")
            return "Blocked before leaving your iPhone — detected possible secret (\(labels)). Remove it or switch to On-Device Inkling 2 Mini."
        }
    }
}

/// Deterministic pre-send secret tripwire ported from Cloak's `PrivacyShield`.
/// Never retains or logs the raw matched secret value.
public enum SecretTripwire {
    private struct Rule: Sendable {
        let kind: String
        let pattern: String
    }

    private static let rules: [Rule] = [
        Rule(kind: "PEM Private Key", pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#),
        Rule(kind: "OpenAI / API Secret Key", pattern: #"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{20,}\b"#),
        Rule(kind: "Anthropic API Key", pattern: #"\bsk-ant-[A-Za-z0-9_-]{20,}\b"#),
        Rule(kind: "GitHub Token", pattern: #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{24,}\b"#),
        Rule(kind: "AWS Access Key", pattern: #"\bAKIA[0-9A-Z]{16}\b"#),
        Rule(kind: "Stripe Live Key", pattern: #"\bsk_live_[A-Za-z0-9]{20,}\b"#),
        Rule(kind: "64-Hex Private Key", pattern: #"(?:private[_ -]?key|secret[_ -]?key|signing[_ -]?key)\s*[:=]\s*['"]?(?:0x)?[0-9a-fA-F]{64}\b"#),
        Rule(kind: "Seed Phrase Keyword", pattern: #"(?:seed\s+phrase|mnemonic|recovery\s+phrase)\s*[:=]\s*['"]?(?:[a-z]{3,10}\s+){11,23}[a-z]{3,10}\b"#),
        Rule(kind: "JWT Bearer Token", pattern: #"\bBearer\s+eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#),
    ]

    public static func scan(_ text: String) -> [SecretFinding] {
        guard !text.isEmpty else { return [] }
        var found: [SecretFinding] = []
        var seen: Set<String> = []
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive]) else {
                continue
            }
            if regex.firstMatch(in: text, options: [], range: range) != nil, seen.insert(rule.kind).inserted {
                found.append(SecretFinding(kind: rule.kind))
            }
        }
        return found
    }
}

/// Conversation-local reversible alias map kept strictly in memory on the iPhone.
/// Replaces emails, 0x EVM addresses, .eth names, non-loopback IPv4 addresses, and
/// user-configured private terms with `[EMAIL_1]`, `[ETH_1]`, `[ENS_1]`, `[IP_1]`,
/// `[ENTITY_1]` before cloud sends and restores them in assistant replies.
public struct RedactionMap: Sendable, Equatable {
    private var forward: [String: String] = [:]
    private var reverse: [String: String] = [:]
    private var counters: [String: Int] = [:]

    public init() {}

    public var isEmpty: Bool { reverse.isEmpty }
    public var count: Int { reverse.count }
    public var aliases: [String: String] { reverse }

    private static let emailRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#
    )
    private static let ethRegex = try! NSRegularExpression(
        pattern: #"\b0[xX][0-9a-fA-F]{40}\b"#
    )
    private static let ensRegex = try! NSRegularExpression(
        pattern: #"\b[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.eth\b"#,
        options: [.caseInsensitive]
    )
    private static let ipv4Regex = try! NSRegularExpression(
        pattern: #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#
    )
    private static let aliasTokenRegex = try! NSRegularExpression(
        pattern: #"\[[A-Z]+_[0-9]+\]"#
    )

    public mutating func mask(_ text: String, privateTerms: [String] = []) -> (masked: String, replacements: Int) {
        guard !text.isEmpty else { return (text, 0) }
        var current = text
        var total = 0

        let steps: [(NSRegularExpression, String, (String) -> Bool)] = [
            (Self.emailRegex, "EMAIL", { _ in true }),
            (Self.ethRegex, "ETH", { _ in true }),
            (Self.ensRegex, "ENS", { _ in true }),
            (Self.ipv4Regex, "IP", { ip in ip != "127.0.0.1" && ip != "0.0.0.0" && !ip.hasPrefix("127.") }),
        ]

        for (regex, kind, accept) in steps {
            let (updated, count) = replaceMatches(in: current, regex: regex, kind: kind, accept: accept)
            current = updated
            total += count
        }

        let sortedTerms = privateTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
            .sorted { $0.count > $1.count }

        if !sortedTerms.isEmpty {
            let escaped = sortedTerms.map { NSRegularExpression.escapedPattern(for: $0) }
            let pattern = "(?i)(?:" + escaped.joined(separator: "|") + ")"
            if let combined = try? NSRegularExpression(pattern: pattern) {
                let (updated, count) = replaceMatches(in: current, regex: combined, kind: "ENTITY", accept: { _ in true })
                current = updated
                total += count
            }
        }

        return (current, total)
    }

    public func restore(_ text: String) -> (restored: String, restoredCount: Int) {
        guard !reverse.isEmpty, !text.isEmpty else { return (text, 0) }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = Self.aliasTokenRegex.matches(in: text, options: [], range: range)
        guard !matches.isEmpty else { return (text, 0) }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0
        var count = 0

        for match in matches {
            let r = match.range
            let token = ns.substring(with: r)
            guard let original = reverse[token] else { continue }
            if r.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
            }
            output += original
            cursor = r.location + r.length
            count += 1
        }
        guard count > 0 else { return (text, 0) }
        if cursor < ns.length {
            output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return (output, count)
    }

    private mutating func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        kind: String,
        accept: (String) -> Bool
    ) -> (String, Int) {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return (text, 0) }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = 0
        var count = 0

        for match in matches {
            let r = match.range
            guard r.location >= cursor else { continue }
            let value = ns.substring(with: r)
            guard accept(value), !isAliasToken(value) else { continue }
            if r.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
            }
            output += alias(for: value, kind: kind)
            cursor = r.location + r.length
            count += 1
        }

        guard count > 0 else { return (text, 0) }
        if cursor < ns.length {
            output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return (output, count)
    }

    private mutating func alias(for original: String, kind: String) -> String {
        let key = "\(kind):\(original.lowercased())"
        if let existing = forward[key] { return existing }
        let next = (counters[kind] ?? 0) + 1
        counters[kind] = next
        let token = "[\(kind)_\(next)]"
        forward[key] = token
        reverse[token] = original
        return token
    }

    private func isAliasToken(_ value: String) -> Bool {
        guard value.hasPrefix("["), value.hasSuffix("]") else { return false }
        let ns = value as NSString
        let full = NSRange(location: 0, length: ns.length)
        return Self.aliasTokenRegex.firstMatch(in: value, options: [], range: full)?.range == full
    }
}
