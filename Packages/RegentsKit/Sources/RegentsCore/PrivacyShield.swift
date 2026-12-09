import Foundation

// MARK: - Pre-Send Privacy Shield (Secret Tripwire + Reversible Aliases)

public struct PrivacyShieldPolicy: Codable, Equatable, Sendable {
    public var blockSecrets: Bool
    public var maskEntities: Bool
    public var privateTerms: [String]

    public static let standard = PrivacyShieldPolicy(blockSecrets: true, maskEntities: true, privateTerms: [])
    public static let disabled = PrivacyShieldPolicy(blockSecrets: false, maskEntities: false, privateTerms: [])

    public init(blockSecrets: Bool = true, maskEntities: Bool = true, privateTerms: [String] = []) {
        self.blockSecrets = blockSecrets; self.maskEntities = maskEntities; self.privateTerms = privateTerms
    }

    public var isActive: Bool { blockSecrets || maskEntities }

    public static func parsePrivateTerms(_ raw: String) -> [String] {
        var seen: Set<String> = []
        return raw.components(separatedBy: CharacterSet(charactersIn: ",\n\r;")).compactMap { token in
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, seen.insert(trimmed.lowercased()).inserted else { return nil }
            return trimmed
        }
    }
}

public struct SecretFinding: Equatable, Sendable {
    public let kind: String
    public init(kind: String) { self.kind = kind }
}

public enum PrivacyShieldError: Error, LocalizedError, Sendable, Equatable {
    case secretBlocked([SecretFinding])
    public var errorDescription: String? {
        switch self {
        case .secretBlocked(let findings):
            "Blocked before leaving your iPhone — detected possible secret (\(findings.map(\.kind).joined(separator: ", "))). Remove it or switch to On-Device Inkling 2 Mini."
        }
    }
}

public enum SecretTripwire {
    private static let rules: [(kind: String, regex: NSRegularExpression)] = [
        ("PEM Private Key", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#),
        ("OpenAI / API Secret Key", #"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{20,}\b"#),
        ("Anthropic API Key", #"\bsk-ant-[A-Za-z0-9_-]{20,}\b"#),
        ("GitHub Token", #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{24,}\b"#),
        ("AWS Access Key", #"\bAKIA[0-9A-Z]{16}\b"#),
        ("Stripe Live Key", #"\bsk_live_[A-Za-z0-9]{20,}\b"#),
        ("Extended Private Key", #"\b(?:xprv|yprv|zprv|tprv)[1-9A-HJ-NP-Za-km-z]{60,120}\b"#),
        ("Nostr Private Key", #"\bnsec1[02-9ac-hj-np-z]{58}\b"#),
        ("64-Hex Private Key", #"(?:private|secret|signing|wallet)[_ -]?key\b[^0-9a-fA-F\n]{0,24}(?:0x)?[0-9a-fA-F]{64}\b"#),
        ("Seed Phrase Keyword", #"(?:seed\s*phrase|mnemonic|recovery\s*phrase|secret\s*phrase)\b[^a-zA-Z\n]{0,24}(?:[a-z]{3,10}\s+){11,23}[a-z]{3,10}\b"#),
        ("JWT Bearer Token", #"\bBearer\s+eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#),
    ].compactMap { kind, pattern in
        (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { (kind, $0) }
    }

    private static let bareHex64Regex = try! NSRegularExpression(pattern: #"(?<![0-9a-fA-F])0x[0-9a-fA-F]{64}\b"#)
    private static let benignHashPrefixRegex = try! NSRegularExpression(
        pattern: #"(?:/tx/|/transaction/|/block/|(?:tx|txhash|tx_hash|transaction|userop|user_op|useroperation|hash|digest|sha256|sha-256|commitment|root|block)\s*[:=#]?\s*)$"#,
        options: [.caseInsensitive]
    )

    public static func scan(_ text: String) -> [SecretFinding] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var seen: Set<String> = []
        var findings = rules.compactMap { rule -> SecretFinding? in
            guard rule.regex.firstMatch(in: text, options: [], range: range) != nil, seen.insert(rule.kind).inserted else { return nil }
            return SecretFinding(kind: rule.kind)
        }
        if !seen.contains("64-Hex Private Key"), containsBarePrivateKeyHex(in: text, ns: ns) {
            seen.insert("64-Hex Private Key")
            findings.append(SecretFinding(kind: "64-Hex Private Key"))
        }
        if !seen.contains("Seed Phrase Keyword"), containsBareBIP39Phrase(in: text) {
            seen.insert("Recovery Seed Phrase")
            findings.append(SecretFinding(kind: "Recovery Seed Phrase"))
        }
        return findings
    }

    private static func containsBarePrivateKeyHex(in text: String, ns: NSString) -> Bool {
        let range = NSRange(location: 0, length: ns.length)
        for match in bareHex64Regex.matches(in: text, options: [], range: range) {
            let prefixStart = max(0, match.range.location - 32)
            let prefix = ns.substring(with: NSRange(location: prefixStart, length: match.range.location - prefixStart))
            let prefixRange = NSRange(location: 0, length: (prefix as NSString).length)
            if benignHashPrefixRegex.firstMatch(in: prefix, options: [], range: prefixRange) != nil {
                continue
            }
            return true
        }
        return false
    }

    /// Detects any contiguous run of 12, 15, 18, 21, or 24 whitespace-separated BIP-39 English words.
    private static func containsBareBIP39Phrase(in text: String) -> Bool {
        var consecutive = 0
        var token = ""
        let validCounts: Set<Int> = [12, 15, 18, 21, 24]
        func finishToken() -> Bool {
            defer { token.removeAll(keepingCapacity: true) }
            guard !token.isEmpty else { return false }
            let clean = token.lowercased()
            if clean.count >= 3, clean.count <= 8, clean.utf8.allSatisfy({ (0x61...0x7A).contains($0) }),
               BIP39EnglishWordlist.words.contains(clean) {
                consecutive += 1
                if consecutive >= 12 { return true }
            } else {
                if validCounts.contains(consecutive) { return true }
                consecutive = 0
            }
            return false
        }
        for ch in text {
            if ch.isWhitespace || ch == "," || ch == ";" {
                if finishToken() { return true }
            } else if ch == "\n" || ch == "." || ch == "!" || ch == "?" || ch == ":" {
                if finishToken() { return true }
                if validCounts.contains(consecutive) { return true }
                consecutive = 0
            } else {
                token.append(ch)
            }
        }
        return finishToken() || validCounts.contains(consecutive)
    }

    public static func scrub(_ text: String) -> (scrubbed: String, count: Int) {
        guard !text.isEmpty else { return (text, 0) }
        var current = text
        var total = 0
        for rule in rules {
            let range = NSRange(location: 0, length: (current as NSString).length)
            let matches = rule.regex.numberOfMatches(in: current, options: [], range: range)
            if matches > 0 {
                total += matches
                current = rule.regex.stringByReplacingMatches(
                    in: current,
                    options: [],
                    range: range,
                    withTemplate: "[REDACTED_\(rule.kind.uppercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "/", with: "_"))]"
                )
            }
        }
        return (current, total)
    }
}

public struct RedactionMap: Sendable, Equatable {
    private var forward: [String: String] = [:]
    private var reverse: [String: String] = [:]
    private var counters: [String: Int] = [:]

    public init() {}
    public var isEmpty: Bool { reverse.isEmpty }
    public var count: Int { reverse.count }
    public var aliases: [String: String] { reverse }

    private static let emailRegex = try! NSRegularExpression(pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#)
    private static let ethRegex = try! NSRegularExpression(pattern: #"\b0[xX][0-9a-fA-F]{40}\b"#)
    private static let ensRegex = try! NSRegularExpression(pattern: #"\b[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.eth\b"#, options: [.caseInsensitive])
    private static let ipv4Regex = try! NSRegularExpression(pattern: #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#)
    private static let ipv6Regex = try! NSRegularExpression(pattern: #"(?<![0-9a-fA-F:])[0-9a-fA-F:]{3,39}(?![0-9a-fA-F:])"#)
    private static let aliasTokenRegex = try! NSRegularExpression(pattern: #"\[[A-Z]+_[0-9]+\]"#)

    private static func isMaskworthyIPv6(_ raw: String) -> Bool {
        let low = raw.lowercased()
        guard low != "::1", low != "::", low.contains(":") else { return false }
        var addr6 = in6_addr()
        return inet_pton(AF_INET6, low, &addr6) == 1
    }

    public mutating func mask(_ text: String, privateTerms: [String] = []) -> (masked: String, replacements: Int) {
        guard !text.isEmpty else { return (text, 0) }
        var current = text, total = 0
        let steps: [(NSRegularExpression, String, (String) -> Bool)] = [
            (Self.emailRegex, "EMAIL", { _ in true }),
            (Self.ethRegex, "ETH", { _ in true }),
            (Self.ensRegex, "ENS", { _ in true }),
            (Self.ipv4Regex, "IP", { $0 != "127.0.0.1" && $0 != "0.0.0.0" && !$0.hasPrefix("127.") }),
            (Self.ipv6Regex, "IP", Self.isMaskworthyIPv6),
        ]
        for (regex, kind, accept) in steps {
            let (updated, count) = replaceMatches(in: current, regex: regex, kind: kind, accept: accept)
            current = updated; total += count
        }
        let terms = privateTerms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 }.sorted { $0.count > $1.count }
        if !terms.isEmpty {
            let patterns = terms.map { term -> String in
                let escaped = NSRegularExpression.escapedPattern(for: term)
                let startsWord = term.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
                let endsWord = term.last.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
                return "\(startsWord ? "\\b" : "")\(escaped)\(endsWord ? "\\b" : "")"
            }
            if let combined = try? NSRegularExpression(pattern: "(?i)(?:" + patterns.joined(separator: "|") + ")") {
                let (updated, count) = replaceMatches(in: current, regex: combined, kind: "ENTITY", accept: { _ in true })
                current = updated; total += count
            }
        }
        return (current, total)
    }

    public func restore(_ text: String) -> (restored: String, restoredCount: Int) {
        guard !reverse.isEmpty, !text.isEmpty else { return (text, 0) }
        let ns = text as NSString
        let matches = Self.aliasTokenRegex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, 0) }
        var output = "", cursor = 0, count = 0
        output.reserveCapacity(text.count)
        for match in matches {
            let r = match.range, token = ns.substring(with: r)
            guard let original = reverse[token] else { continue }
            if r.location > cursor { output += ns.substring(with: NSRange(location: cursor, length: r.location - cursor)) }
            output += original; cursor = r.location + r.length; count += 1
        }
        guard count > 0 else { return (text, 0) }
        if cursor < ns.length { output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor)) }
        return (output, count)
    }

    private mutating func replaceMatches(in text: String, regex: NSRegularExpression, kind: String, accept: (String) -> Bool) -> (String, Int) {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return (text, 0) }
        let protectedRanges = Self.aliasTokenRegex.matches(in: text, options: [], range: fullRange).map(\.range)
        var output = "", cursor = 0, count = 0
        output.reserveCapacity(text.count)
        for match in matches {
            let r = match.range
            guard r.location >= cursor else { continue }
            if protectedRanges.contains(where: { NSIntersectionRange($0, r).length > 0 }) { continue }
            let value = ns.substring(with: r)
            guard accept(value), !isAliasToken(value) else { continue }
            if r.location > cursor { output += ns.substring(with: NSRange(location: cursor, length: r.location - cursor)) }
            output += alias(for: value, kind: kind); cursor = r.location + r.length; count += 1
        }
        guard count > 0 else { return (text, 0) }
        if cursor < ns.length { output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor)) }
        return (output, count)
    }

    private mutating func alias(for original: String, kind: String) -> String {
        let key = "\(kind):\(original.lowercased())"
        if let existing = forward[key] { return existing }
        let next = (counters[kind] ?? 0) + 1
        counters[kind] = next
        let token = "[\(kind)_\(next)]"
        forward[key] = token; reverse[token] = original
        return token
    }

    private func isAliasToken(_ value: String) -> Bool {
        guard value.hasPrefix("["), value.hasSuffix("]") else { return false }
        let full = NSRange(location: 0, length: (value as NSString).length)
        return Self.aliasTokenRegex.firstMatch(in: value, options: [], range: full)?.range == full
    }
}
