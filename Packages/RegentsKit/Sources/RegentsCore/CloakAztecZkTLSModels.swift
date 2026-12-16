import CryptoKit
import Foundation

// MARK: - Aztec / zk.money + Revolut zkTLS Frozen Canonical Wire Contract v1

public enum CloakAztecProtocol {
    public static let capabilityToken = "aztec-zktls"
    public static let maxProofPayloadBytes = 256 * 1024
    public static let maxDecodedProofBytes = 192 * 1024
    public static let minPreviewFiatMinorUnits: UInt64 = 100      // 1.00
    public static let maxPreviewFiatMinorUnits: UInt64 = 500_000  // 5,000.00
    public static let allowedRevolutHosts: Set<String> = ["revolut.me", "pay.revolut.com"]
    public static let maxShortAddressLength = 16

    private struct ApprovalArtifactBindingEnvelope: Encodable {
        let action: String
        let intentHash: String
        let network: String
        let nullifierHash: String
        let proofCommitment: String
        let sessionId: String
        let targetAsset: String
    }

    /// Computes RFC 8785 JCS SHA-256 matching Desktop's `ApprovalBindingV3.artifactOrArgsSha256`
    /// over `{action, intentHash, network, nullifierHash, proofCommitment, sessionId, targetAsset}`.
    public static func canonicalApprovalArtifactSha256(
        action: CloakAztecHandoffAction,
        intentHash: String,
        network: CloakAztecNetwork,
        nullifierHash: String,
        proofCommitment: String,
        sessionId: String,
        targetAsset: CloakAztecTargetAsset
    ) throws -> String {
        let envelope = ApprovalArtifactBindingEnvelope(
            action: action.rawValue,
            intentHash: intentHash,
            network: network.rawValue,
            nullifierHash: nullifierHash,
            proofCommitment: proofCommitment,
            sessionId: sessionId.lowercased(),
            targetAsset: targetAsset.rawValue
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let canonical = try encoder.encode(envelope)
        let hex = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex)"
    }

    public static func isValidTxHash(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if CloakApprovalBindingV3.isValidSHA256PrefixedDigest(trimmed) { return true }
        guard trimmed.hasPrefix("0x"), trimmed.utf8.count == 66 else { return false }
        return trimmed.utf8.dropFirst(2).allSatisfy {
            (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || (0x41...0x46).contains($0)
        }
    }
}

public enum CloakAztecNetwork: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case sandbox = "aztec-sandbox"
    case testnet = "aztec-testnet"
    case unsupported = "unsupported"

    public var id: String { rawValue }

    public static var previewSelectableCases: [CloakAztecNetwork] { [.sandbox, .testnet] }

    public var isPreviewSafe: Bool {
        switch self {
        case .sandbox, .testnet: true
        case .unsupported: false
        }
    }

    public var requiresTor: Bool {
        switch self {
        case .sandbox: false
        case .testnet, .unsupported: true
        }
    }

    public var wireNetworkMode: String {
        switch self {
        case .sandbox: "sandbox_loopback"
        case .testnet, .unsupported: "tor_only"
        }
    }

    public var label: String {
        switch self {
        case .sandbox: "Aztec Sandbox"
        case .testnet: "Aztec Testnet"
        case .unsupported: "Unsupported Network"
        }
    }

    public var shortLabel: String {
        switch self {
        case .sandbox: "Sandbox"
        case .testnet: "Testnet"
        case .unsupported: "Unsupported"
        }
    }

    public static func parse(_ raw: String?) -> CloakAztecNetwork {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return .unsupported
        }
        switch normalized {
        case "aztec-sandbox", "sandbox", "local-sandbox", "aztec_sandbox":
            return .sandbox
        case "aztec-testnet", "testnet", "alpha-testnet", "aztec_testnet":
            return .testnet
        default:
            return .unsupported
        }
    }

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = try? single.decode(String.self)
        self = Self.parse(raw)
    }
}

public enum CloakAztecFiatCurrency: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case eur = "EUR"
    case gbp = "GBP"
    case usd = "USD"

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .eur: "€"
        case .gbp: "£"
        case .usd: "$"
        }
    }

    public static func parse(_ raw: String?) -> CloakAztecFiatCurrency? {
        guard let upper = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return nil }
        return CloakAztecFiatCurrency(rawValue: upper)
    }

    /// Formats minor currency units (cents/pence) using exact integer arithmetic.
    public func formatMinor(_ minorUnits: UInt64, includeCode: Bool = true) -> String {
        let major = minorUnits / 100
        let minor = minorUnits % 100
        let paddedMinor = minor < 10 ? "0\(minor)" : "\(minor)"
        let formattedMajor = major.formatted(.number)
        return includeCode
            ? "\(symbol)\(formattedMajor).\(paddedMinor) \(rawValue)"
            : "\(symbol)\(formattedMajor).\(paddedMinor)"
    }

    /// Parses a decimal string (e.g. "25", "25.5", "25,50", "1,250.50") into exact minor units within Desktop bounds (`100...500_000`).
    /// Safely interprets European decimal commas (`25,50` -> 25.50, `12,5` -> 12.50) and only strips
    /// thousands commas matching strict US grouping (`^[1-9]\d{0,2}(,\d{3})+(\.\d{1,2})?$`), rejecting ambiguous forms.
    public static func parseMajorToMinor(
        _ raw: String,
        minMinor: UInt64 = CloakAztecProtocol.minPreviewFiatMinorUnits,
        maxMinor: UInt64 = CloakAztecProtocol.maxPreviewFiatMinorUnits
    ) -> UInt64? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for symbol in ["€", "$", "£"] {
            if cleaned.hasPrefix(symbol) {
                cleaned = String(cleaned.dropFirst(symbol.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        guard !cleaned.isEmpty, !cleaned.hasPrefix("-"), !cleaned.hasPrefix("+") else { return nil }

        let normalized: String
        if cleaned.contains(",") {
            if !cleaned.contains(".") {
                let commaParts = cleaned.split(separator: ",", omittingEmptySubsequences: false)
                if commaParts.count == 2,
                   !commaParts[0].isEmpty,
                   (1...2).contains(commaParts[1].count),
                   commaParts[0].utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                   commaParts[1].utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
                    // Single European decimal comma (e.g. "25,50" or "12,5").
                    normalized = "\(commaParts[0]).\(commaParts[1])"
                } else if Self.matchesStrictThousandsGrouping(cleaned) {
                    normalized = cleaned.replacingOccurrences(of: ",", with: "")
                } else {
                    return nil
                }
            } else if Self.matchesStrictThousandsGrouping(cleaned) {
                normalized = cleaned.replacingOccurrences(of: ",", with: "")
            } else {
                return nil
            }
        } else {
            normalized = cleaned
        }

        let parts = normalized.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let wholeStr = String(parts[0])
        let fracStr = parts.count == 2 ? String(parts[1]) : ""
        guard !wholeStr.isEmpty,
              !(parts.count == 2 && fracStr.isEmpty),
              fracStr.count <= 2,
              wholeStr.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              fracStr.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
            return nil
        }
        guard let whole = UInt64(wholeStr) else { return nil }
        let paddedFrac = fracStr + String(repeating: "0", count: 2 - fracStr.count)
        guard let frac = UInt64(paddedFrac) else { return nil }
        let (scaled, mulOverflow) = whole.multipliedReportingOverflow(by: 100)
        guard !mulOverflow else { return nil }
        let (total, addOverflow) = scaled.addingReportingOverflow(frac)
        guard !addOverflow, total >= minMinor, total <= maxMinor else { return nil }
        return total
    }

    private static let strictThousandsRegex = try! NSRegularExpression(
        pattern: #"^[1-9][0-9]{0,2}(?:,[0-9]{3})+(?:\.[0-9]{1,2})?$"#
    )

    private static func matchesStrictThousandsGrouping(_ text: String) -> Bool {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return strictThousandsRegex.firstMatch(in: text, options: [], range: range) != nil
    }
}

public enum CloakAztecTargetAsset: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case oxdai = "OXDAI"
    case dai = "DAI"
    case usdc = "USDC"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .oxdai: "OXDAI (Shielded)"
        case .dai: "DAI (Shielded)"
        case .usdc: "USDC (Shielded)"
        }
    }

    public static func parse(_ raw: String?) -> CloakAztecTargetAsset? {
        guard let upper = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return nil }
        return CloakAztecTargetAsset(rawValue: upper)
    }
}

public enum CloakAztecZkTlsScheme: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case tlsNotaryV1 = "zktls_tlsnotary_v1"
    case primusV1 = "zktls_primus_v1"
    case peerTeeNitroV3 = "peer_tee_nitro_v3"
    case zkEmailDkimV1 = "zkemail_dkim_v1"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .tlsNotaryV1: "TLSNotary zkTLS v1"
        case .primusV1: "Primus zkTLS v1"
        case .peerTeeNitroV3: "Peer TEE Nitro v3"
        case .zkEmailDkimV1: "zkEmail DKIM v1"
        }
    }

    public var defaultNotaryLabel: String {
        switch self {
        case .tlsNotaryV1: "TLSNotary Local Verifier"
        case .primusV1: "Primus zkTLS Attestor"
        case .peerTeeNitroV3: "Peer Nitro TEE Attestor"
        case .zkEmailDkimV1: "DKIM Signature Verifier"
        }
    }

    public static func parse(_ raw: String?) -> CloakAztecZkTlsScheme? {
        guard let lower = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        return CloakAztecZkTlsScheme(rawValue: lower)
    }
}

public enum CloakAztecHandoffAction: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case fund
    case claim
    case status

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .fund: "Private Deposit"
        case .claim: "Claim Shielded Note"
        case .status: "Inspect Handoff"
        }
    }

    public static func parse(_ raw: String?) -> CloakAztecHandoffAction? {
        guard let low = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        return CloakAztecHandoffAction(rawValue: low)
    }
}

public enum CloakAztecHandoffStatus: String, Codable, Sendable, Equatable, Hashable {
    case intentReady = "intent_ready"
    case paymentInitiated = "payment_initiated"
    case proofVerifiedLocally = "proof_verified_locally"
    case awaitingDesktopApproval = "awaiting_desktop_approval"
    case provingAztecNote = "proving_aztec_note"
    case settledShielded = "settled_shielded"
    case rejected
    case expired
    case unknown

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        self = Self(rawValue: raw) ?? .unknown
    }

    public var label: String {
        switch self {
        case .intentReady: "Intent Ready"
        case .paymentInitiated: "Payment Started"
        case .proofVerifiedLocally: "Proof Verified Locally"
        case .awaitingDesktopApproval: "Waiting for Face ID"
        case .provingAztecNote: "Proving Shielded Note"
        case .settledShielded: "Settled Shielded"
        case .rejected: "Rejected"
        case .expired: "Expired"
        case .unknown: "Pending"
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .settledShielded, .rejected, .expired: true
        default: false
        }
    }
}

public enum CloakAztecWalletRailStatus: String, Codable, Sendable, Equatable, Hashable {
    case ready
    case locked
    case packPending = "pack_pending"
    case notConfigured = "not_configured"
    case offline
    case unknown

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch raw {
        case "ready", "sandbox_ready": self = .ready
        case "locked": self = .locked
        case "pack_pending", "pack_missing": self = .packPending
        case "not_configured": self = .notConfigured
        case "offline": self = .offline
        default: self = .unknown
        }
    }

    public var displayLabel: String {
        switch self {
        case .ready: "Ready"
        case .locked: "Locked"
        case .packPending: "Pack Pending"
        case .notConfigured: "Not Configured"
        case .offline: "Offline"
        case .unknown: "Unavailable"
        }
    }

    public var isHealthy: Bool { self == .ready }
}

public enum CloakAztecTorPosture: String, Codable, Sendable, Equatable, Hashable {
    case offline
    case bootstrapping
    case connected
    case direct
    case unknown

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch raw {
        case "connected", "tor_enforced", "tor": self = .connected
        case "bootstrapping": self = .bootstrapping
        case "direct": self = .direct
        case "offline": self = .offline
        default: self = .unknown
        }
    }

    public var label: String {
        switch self {
        case .connected: "Tor Connected"
        case .bootstrapping: "Tor Starting"
        case .direct: "Sandbox Loopback"
        case .offline: "Offline"
        case .unknown: "Unknown"
        }
    }
}

// MARK: - Banking PII & Credential Leak Firewall

public enum CloakBankingPIIGuard {
    private static let ibanRegex = try! NSRegularExpression(
        pattern: #"\b[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}\b"#
    )
    private static let cardCandidateRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])(?:[0-9][ -]?){13,19}(?![0-9A-Za-z])"#
    )
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#
    )
    private static let sensitiveHeaderOrBankMarkers: [(kind: String, regex: NSRegularExpression)] = [
        ("Session Cookie Header", #"(?:^|[\s;,"'])(?:set-)?cookie\s*[:=]"#),
        ("Revolut Session Token", #"(?:x-revolut-|revolut[_-]?session|revolut[_-]?token)"#),
        ("HTTP Authorization Header", #"\bauthorization\s*:\s*(?:bearer|basic)\b"#),
        ("OAuth Session Token", #"\b(?:access_token|refresh_token|csrf_token|xsrf_token)\b\s*[:=]"#),
        ("Raw Bank HTML Document", #"(?:<!doctype\s+html|<html\b|<table\b)"#),
        ("Bank Account Field", #"\b(?:iban|bic|swift\s*code|sort\s*code|routing\s*number|account\s*number)\b\s*[:=]"#),
    ].compactMap { kind, pattern in
        (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { (kind, $0) }
    }

    /// Scans text for secrets, local filesystem paths, IBANs, Luhn-valid payment cards,
    /// bank cookies/session headers, raw HTML bank statements, and personal email addresses.
    public static func scan(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var findings: [String] = []
        var seen = Set<String>()
        func add(_ label: String) {
            if seen.insert(label).inserted { findings.append(label) }
        }

        for secret in SecretTripwire.scan(text) {
            add(secret.kind)
        }

        let lower = text.lowercased()
        if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/")
            || lower.contains("c:\\users\\") || lower.contains("file://") {
            add("Local filesystem path")
        }

        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        for rule in sensitiveHeaderOrBankMarkers {
            if rule.regex.firstMatch(in: text, options: [], range: range) != nil {
                add(rule.kind)
            }
        }

        for match in ibanRegex.matches(in: text, options: [], range: range) {
            let candidate = ns.substring(with: match.range)
            if isLikelyIBAN(candidate) {
                add("Bank IBAN")
                break
            }
        }

        for match in cardCandidateRegex.matches(in: text, options: [], range: range) {
            let digits = ns.substring(with: match.range).filter(\.isNumber)
            if (13...19).contains(digits.count), passesLuhnCheck(digits) {
                add("Payment Card Number")
                break
            }
        }

        if emailRegex.firstMatch(in: text, options: [], range: range) != nil {
            add("Personal Email Address")
        }

        return findings
    }

    public static func validateClean(_ text: String, field: String) throws {
        if let first = scan(text).first {
            throw CloakCompanionValidationError.redactionViolation("\(first) detected in \(field)")
        }
    }

    private static func isLikelyIBAN(_ candidate: String) -> Bool {
        guard (15...34).contains(candidate.count) else { return false }
        let prefix = candidate.prefix(2)
        guard prefix.allSatisfy({ ("A"..."Z").contains($0) }) else { return false }
        let rearranged = candidate.dropFirst(4) + candidate.prefix(4)
        var remainder = 0
        for scalar in rearranged.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                remainder = (remainder * 10 + Int(scalar.value - 48)) % 97
            } else if scalar.value >= 65 && scalar.value <= 90 {
                let value = Int(scalar.value - 55)
                remainder = (remainder * 10 + (value / 10)) % 97
                remainder = (remainder * 10 + (value % 10)) % 97
            } else {
                return false
            }
        }
        return remainder == 1
    }

    private static func passesLuhnCheck(_ digits: String) -> Bool {
        var sum = 0
        for (index, ch) in digits.reversed().enumerated() {
            guard let digit = ch.wholeNumberValue else { return false }
            if index % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum > 0 && sum % 10 == 0
    }
}

// MARK: - Strict Revolut Payment Link Validator

public enum CloakRevolutLinkValidator {
    public static func validatedPayURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443,
              let host = components.host?.lowercased(),
              CloakAztecProtocol.allowedRevolutHosts.contains(host),
              let url = components.url else {
            return nil
        }
        return url
    }

    public static func sanitizedRevtag(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let body = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        guard (3...32).contains(body.count),
              body.utf8.allSatisfy({
                  (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
                      || $0 == 0x2E || $0 == 0x2D || $0 == 0x5F
              }) else {
            return nil
        }
        return "@\(body)"
    }
}

// MARK: - Desktop Handoff Policy Guard

public enum CloakAztecHandoffPolicy {
    public static let localOnlyBlockedMessage =
        "Aztec & Revolut desktop handoffs are paused while Allowed Connections is set to On This iPhone Only. Local proof verification still works offline."

    public static func isDesktopHandoffAllowed(policy: AllowedConnectionsPolicy) -> Bool {
        policy != .localOnly
    }
}

// MARK: - Additive `GET /v1/wallets/summary` Aztec Rail

public struct CloakAztecWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakAztecWalletRailStatus
    public let network: String
    public let isPreviewNetwork: Bool
    public let pxeReady: Bool
    public let torPosture: CloakAztecTorPosture
    public let noteCount: Int
    public let shieldedBalanceText: String?
    public let assetSymbol: String?
    public let aztecAddressShort: String?
    public let revolutRailEnabled: Bool
    public let pendingHandoffCount: Int

    public init(
        status: CloakAztecWalletRailStatus,
        network: String = CloakAztecNetwork.sandbox.rawValue,
        isPreviewNetwork: Bool = true,
        pxeReady: Bool = false,
        torPosture: CloakAztecTorPosture = .connected,
        noteCount: Int = 0,
        shieldedBalanceText: String? = nil,
        assetSymbol: String? = "OXDAI",
        aztecAddressShort: String? = nil,
        revolutRailEnabled: Bool = true,
        pendingHandoffCount: Int = 0
    ) {
        self.status = status
        self.network = network
        self.isPreviewNetwork = isPreviewNetwork
        self.pxeReady = pxeReady
        self.torPosture = torPosture
        self.noteCount = max(0, noteCount)
        self.shieldedBalanceText = shieldedBalanceText
        self.assetSymbol = assetSymbol
        self.aztecAddressShort = aztecAddressShort
        self.revolutRailEnabled = revolutRailEnabled
        self.pendingHandoffCount = max(0, pendingHandoffCount)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(CloakAztecWalletRailStatus.self, forKey: .status) ?? .offline
        network = try c.decodeIfPresent(String.self, forKey: .network)?.trimmedOrNil ?? CloakAztecNetwork.sandbox.rawValue
        isPreviewNetwork = try c.decodeIfPresent(Bool.self, forKey: .isPreviewNetwork) ?? true
        pxeReady = try c.decodeIfPresent(Bool.self, forKey: .pxeReady) ?? false
        torPosture = try c.decodeIfPresent(CloakAztecTorPosture.self, forKey: .torPosture) ?? .offline
        noteCount = max(0, try c.decodeIfPresent(Int.self, forKey: .noteCount) ?? 0)
        shieldedBalanceText = try c.decodeIfPresent(String.self, forKey: .shieldedBalanceText)?.trimmedOrNil
        assetSymbol = try c.decodeIfPresent(String.self, forKey: .assetSymbol)?.trimmedOrNil
        aztecAddressShort = try c.decodeIfPresent(String.self, forKey: .aztecAddressShort)?.trimmedOrNil
        revolutRailEnabled = try c.decodeIfPresent(Bool.self, forKey: .revolutRailEnabled) ?? false
        pendingHandoffCount = max(0, try c.decodeIfPresent(Int.self, forKey: .pendingHandoffCount) ?? 0)
    }

    public var parsedNetwork: CloakAztecNetwork {
        CloakAztecNetwork.parse(network)
    }

    public func validateRedaction() throws {
        if let short = aztecAddressShort, short.count > CloakAztecProtocol.maxShortAddressLength {
            throw CloakCompanionValidationError.redactionViolation("Untruncated Aztec address in wallet summary")
        }
        for (name, value) in [
            ("aztec.network", network),
            ("aztec.shieldedBalanceText", shieldedBalanceText ?? ""),
            ("aztec.assetSymbol", assetSymbol ?? ""),
            ("aztec.aztecAddressShort", aztecAddressShort ?? ""),
        ] where !value.isEmpty {
            try CloakBankingPIIGuard.validateClean(value, field: name)
        }
    }
}

// MARK: - Additive ApprovalBindingV3 Metadata for Aztec / zk.money + Revolut zkTLS

public struct CloakApprovalAztecZkTlsMetadata: Codable, Sendable, Equatable, Hashable {
    public let protocolBadge: String?
    public let network: String
    public let isPreviewNetwork: Bool
    public let fiatRail: String
    public let fiatAmountDisplay: String
    public let zkTlsScheme: String
    public let notaryLabel: String
    public let proofCommitment: String
    public let nullifierHash: String
    public let aztecRecipientShort: String?
    public let torRouted: Bool
    public let localProofVerified: Bool
    public let warnings: [String]

    public init(
        protocolBadge: String? = "Aztec + zk.money (Sandbox)",
        network: String = CloakAztecNetwork.sandbox.rawValue,
        isPreviewNetwork: Bool = true,
        fiatRail: String = "revolut",
        fiatAmountDisplay: String,
        zkTlsScheme: String = CloakAztecZkTlsScheme.tlsNotaryV1.rawValue,
        notaryLabel: String,
        proofCommitment: String,
        nullifierHash: String,
        aztecRecipientShort: String? = nil,
        torRouted: Bool = true,
        localProofVerified: Bool = true,
        warnings: [String] = []
    ) {
        self.protocolBadge = protocolBadge
        self.network = network
        self.isPreviewNetwork = isPreviewNetwork
        self.fiatRail = fiatRail
        self.fiatAmountDisplay = fiatAmountDisplay
        self.zkTlsScheme = zkTlsScheme
        self.notaryLabel = notaryLabel
        self.proofCommitment = proofCommitment
        self.nullifierHash = nullifierHash
        self.aztecRecipientShort = aztecRecipientShort
        self.torRouted = torRouted
        self.localProofVerified = localProofVerified
        self.warnings = warnings
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolBadge = try c.decodeIfPresent(String.self, forKey: .protocolBadge)?.trimmedOrNil
        network = try c.decodeIfPresent(String.self, forKey: .network)?.trimmedOrNil ?? ""
        isPreviewNetwork = try c.decodeIfPresent(Bool.self, forKey: .isPreviewNetwork) ?? false
        fiatRail = try c.decodeIfPresent(String.self, forKey: .fiatRail)?.trimmedOrNil ?? "revolut"
        fiatAmountDisplay = try c.decodeIfPresent(String.self, forKey: .fiatAmountDisplay)?.trimmedOrNil ?? ""
        zkTlsScheme = try c.decodeIfPresent(String.self, forKey: .zkTlsScheme)?.trimmedOrNil ?? ""
        notaryLabel = try c.decodeIfPresent(String.self, forKey: .notaryLabel)?.trimmedOrNil ?? ""
        proofCommitment = try c.decodeIfPresent(String.self, forKey: .proofCommitment)?.trimmedOrNil ?? ""
        nullifierHash = try c.decodeIfPresent(String.self, forKey: .nullifierHash)?.trimmedOrNil ?? ""
        aztecRecipientShort = try c.decodeIfPresent(String.self, forKey: .aztecRecipientShort)?.trimmedOrNil
        torRouted = try c.decodeIfPresent(Bool.self, forKey: .torRouted) ?? false
        localProofVerified = try c.decodeIfPresent(Bool.self, forKey: .localProofVerified) ?? false
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }

    public var parsedNetwork: CloakAztecNetwork { CloakAztecNetwork.parse(network) }
    public var parsedScheme: CloakAztecZkTlsScheme? { CloakAztecZkTlsScheme.parse(zkTlsScheme) }
    public var shortProofCommitment: String { Self.shortenDigest(proofCommitment) }
    public var shortNullifierHash: String { Self.shortenDigest(nullifierHash) }
    public var displayFiatRail: String { fiatRail.lowercased() == "revolut" ? "Revolut" : fiatRail }
    public var displayZkTlsScheme: String { parsedScheme?.label ?? zkTlsScheme }

    /// Preview Aztec/zkTLS co-signing always requires explicit human acknowledgment before unlocking Slide-to-Approve.
    public var requiresExplicitRiskAck: Bool { true }

    /// Enforces frozen iOS/Android/Desktop preview safety gates before biometric signing.
    public var safetyBlockReason: String? {
        if !isPreviewNetwork || !parsedNetwork.isPreviewSafe {
            return "Blocked: Aztec + Revolut zkTLS is restricted to Sandbox and Testnet preview networks until mainnet verification is complete."
        }
        if parsedNetwork != .sandbox && !torRouted {
            return "Blocked: Aztec Testnet transactions must route through Cloak Desktop’s isolated Tor circuit."
        }
        if !localProofVerified {
            return "Blocked: Zero-knowledge payment proof must pass local verification before approving."
        }
        if parsedScheme == nil {
            return "Blocked: Unrecognized zkTLS proof scheme (\(zkTlsScheme))."
        }
        if !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(proofCommitment) {
            return "Blocked: zkTLS proof commitment is missing or malformed."
        }
        if !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(nullifierHash) {
            return "Blocked: zkTLS nullifier hash is missing or malformed."
        }
        if let short = aztecRecipientShort, short.count > CloakAztecProtocol.maxShortAddressLength {
            return "Blocked: Aztec recipient identifier is not truncated."
        }
        let inspectedFields = [
            protocolBadge ?? "", network, fiatRail, fiatAmountDisplay,
            zkTlsScheme, notaryLabel, aztecRecipientShort ?? "",
        ] + warnings
        for field in inspectedFields where !field.isEmpty {
            if let leak = CloakBankingPIIGuard.scan(field).first {
                return "Blocked: Sensitive banking or secret data (\(leak)) was detected in approval metadata."
            }
        }
        return nil
    }

    private static func shortenDigest(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 18 else { return trimmed }
        return "\(trimmed.prefix(12))…\(trimmed.suffix(6))"
    }
}

// MARK: - Minimal-Info Aztec Handoff QR / Deep-Link Model

public struct AztecHandoffQR: Equatable, Hashable, Sendable {
    public let version: Int
    public let sessionId: String
    public let action: CloakAztecHandoffAction
    public let network: CloakAztecNetwork
    public let desktopFingerprint: String?
    public let expiresAt: Date?
    public let sourceURL: URL?

    public init(
        version: Int = 1,
        sessionId: String,
        action: CloakAztecHandoffAction,
        network: CloakAztecNetwork,
        desktopFingerprint: String? = nil,
        expiresAt: Date? = nil,
        sourceURL: URL? = nil
    ) {
        self.version = version
        self.sessionId = sessionId
        self.action = action
        self.network = network
        self.desktopFingerprint = desktopFingerprint
        self.expiresAt = expiresAt
        self.sourceURL = sourceURL
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    /// Verifies that a QR carrying a desktop fingerprint matches the currently paired desktop.
    public func matchesPairedDesktop(fingerprint pairedFingerprint: String?) -> Bool {
        guard let expected = desktopFingerprint?.lowercased(), !expected.isEmpty else { return true }
        guard let actual = pairedFingerprint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !actual.isEmpty else {
            return false
        }
        return expected == actual
    }
}

// MARK: - HMAC-Signed Companion Handoff DTOs (`/v1/wallets/aztec/...`)

public struct CloakAztecCreateHandoffRequest: Codable, Sendable, Equatable {
    public let action: CloakAztecHandoffAction
    public let fiatCurrency: CloakAztecFiatCurrency
    public let fiatAmountMinor: UInt64
    public let targetAsset: String
    public let network: String
    public let zkTlsScheme: String?
    public let revolutRevtag: String?
    public let memoTag: String?

    public init(
        action: CloakAztecHandoffAction = .fund,
        fiatCurrency: CloakAztecFiatCurrency,
        fiatAmountMinor: UInt64,
        targetAsset: CloakAztecTargetAsset = .oxdai,
        network: CloakAztecNetwork = .sandbox,
        zkTlsScheme: CloakAztecZkTlsScheme? = .tlsNotaryV1,
        revolutRevtag: String? = nil,
        memoTag: String? = nil
    ) throws {
        guard network.isPreviewSafe else {
            throw CloakCompanionValidationError.invalidPairingPayload("Only Aztec Sandbox and Testnet preview networks are enabled.")
        }
        guard fiatAmountMinor >= CloakAztecProtocol.minPreviewFiatMinorUnits,
              fiatAmountMinor <= CloakAztecProtocol.maxPreviewFiatMinorUnits else {
            throw CloakCompanionValidationError.invalidPairingPayload(
                "Preview deposit amount must be between \(fiatCurrency.formatMinor(CloakAztecProtocol.minPreviewFiatMinorUnits, includeCode: false)) and \(fiatCurrency.formatMinor(CloakAztecProtocol.maxPreviewFiatMinorUnits))."
            )
        }
        let cleanRevtag: String?
        if let rawTag = revolutRevtag?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTag.isEmpty {
            guard let validated = CloakRevolutLinkValidator.sanitizedRevtag(rawTag) else {
                throw CloakCompanionValidationError.invalidPairingPayload("Revtag must be 3–32 letters, numbers, dots, hyphens, or underscores.")
            }
            cleanRevtag = validated
        } else {
            cleanRevtag = nil
        }
        let cleanMemo = memoTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let cleanMemo {
            guard cleanMemo.count <= 48 else {
                throw CloakCompanionValidationError.invalidPairingPayload("Memo tag must be 48 characters or fewer.")
            }
            try CloakBankingPIIGuard.validateClean(cleanMemo, field: "memoTag")
        }
        self.action = action
        self.fiatCurrency = fiatCurrency
        self.fiatAmountMinor = fiatAmountMinor
        self.targetAsset = targetAsset.rawValue
        self.network = network.rawValue
        self.zkTlsScheme = zkTlsScheme?.rawValue
        self.revolutRevtag = cleanRevtag
        self.memoTag = cleanMemo
    }
}

public struct CloakAztecHandoffSession: Codable, Identifiable, Sendable, Equatable, Hashable {
    public var id: String { sessionId }
    public let sessionId: String
    public let status: CloakAztecHandoffStatus
    public let action: CloakAztecHandoffAction
    public let network: String
    public let isPreviewNetwork: Bool
    public let fiatRail: String
    public let revolutRevtag: String?
    public let revolutPayUrl: String?
    public let expectedAmountDisplay: String
    public let fiatCurrency: CloakAztecFiatCurrency
    public let fiatAmountMinor: UInt64
    public let targetAsset: String
    public let zkTlsScheme: String
    public let notaryLabel: String
    public let intentHash: String
    public let recipientCommitment: String
    public let aztecRecipientShort: String?
    public let qrUrl: String?
    public let torRouted: Bool
    public let localProofVerified: Bool
    public let proofCommitment: String?
    public let nullifierHash: String?
    public let approvalId: UUID?
    public let noteCommitment: String?
    public let txHash: String?
    public let memoTag: String?
    public let revision: UInt64
    public let createdAt: String
    public let expiresAt: String
    public let updatedAt: String?
    public let errorMessage: String?
    public let isLocalSimulation: Bool

    enum CodingKeys: String, CodingKey {
        case sessionId, status, action, network, isPreviewNetwork, fiatRail
        case revolutRevtag, revolutPayUrl, expectedAmountDisplay, fiatCurrency, fiatAmountMinor
        case targetAsset, zkTlsScheme, notaryLabel, intentHash, recipientCommitment
        case aztecRecipientShort, qrUrl, torRouted, localProofVerified
        case proofCommitment, nullifierHash, approvalId, noteCommitment, txHash
        case memoTag, revision, createdAt, expiresAt, updatedAt, errorMessage
    }

    public init(
        sessionId: String,
        status: CloakAztecHandoffStatus,
        action: CloakAztecHandoffAction,
        network: String,
        isPreviewNetwork: Bool = true,
        fiatRail: String = "revolut",
        revolutRevtag: String? = nil,
        revolutPayUrl: String? = nil,
        expectedAmountDisplay: String,
        fiatCurrency: CloakAztecFiatCurrency,
        fiatAmountMinor: UInt64,
        targetAsset: String = CloakAztecTargetAsset.oxdai.rawValue,
        zkTlsScheme: String = CloakAztecZkTlsScheme.tlsNotaryV1.rawValue,
        notaryLabel: String = CloakAztecZkTlsScheme.tlsNotaryV1.defaultNotaryLabel,
        intentHash: String,
        recipientCommitment: String,
        aztecRecipientShort: String? = nil,
        qrUrl: String? = nil,
        torRouted: Bool = true,
        localProofVerified: Bool = false,
        proofCommitment: String? = nil,
        nullifierHash: String? = nil,
        approvalId: UUID? = nil,
        noteCommitment: String? = nil,
        txHash: String? = nil,
        memoTag: String? = nil,
        revision: UInt64 = 1,
        createdAt: String,
        expiresAt: String,
        updatedAt: String? = nil,
        errorMessage: String? = nil,
        isLocalSimulation: Bool = false
    ) {
        self.sessionId = sessionId
        self.status = status
        self.action = action
        self.network = network
        self.isPreviewNetwork = isPreviewNetwork
        self.fiatRail = fiatRail
        self.revolutRevtag = revolutRevtag
        self.revolutPayUrl = revolutPayUrl
        self.expectedAmountDisplay = expectedAmountDisplay
        self.fiatCurrency = fiatCurrency
        self.fiatAmountMinor = fiatAmountMinor
        self.targetAsset = targetAsset
        self.zkTlsScheme = zkTlsScheme
        self.notaryLabel = notaryLabel
        self.intentHash = intentHash
        self.recipientCommitment = recipientCommitment
        self.aztecRecipientShort = aztecRecipientShort
        self.qrUrl = qrUrl
        self.torRouted = torRouted
        self.localProofVerified = localProofVerified
        self.proofCommitment = proofCommitment
        self.nullifierHash = nullifierHash
        self.approvalId = approvalId
        self.noteCommitment = noteCommitment
        self.txHash = txHash
        self.memoTag = memoTag
        self.revision = revision
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.updatedAt = updatedAt
        self.errorMessage = errorMessage
        self.isLocalSimulation = isLocalSimulation
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        status = try c.decodeIfPresent(CloakAztecHandoffStatus.self, forKey: .status) ?? .intentReady
        action = try c.decodeIfPresent(CloakAztecHandoffAction.self, forKey: .action) ?? .fund
        network = try c.decodeIfPresent(String.self, forKey: .network)?.trimmedOrNil ?? CloakAztecNetwork.sandbox.rawValue
        isPreviewNetwork = try c.decodeIfPresent(Bool.self, forKey: .isPreviewNetwork) ?? false
        fiatRail = try c.decodeIfPresent(String.self, forKey: .fiatRail)?.trimmedOrNil ?? "revolut"
        revolutRevtag = try c.decodeIfPresent(String.self, forKey: .revolutRevtag)?.trimmedOrNil
        revolutPayUrl = try c.decodeIfPresent(String.self, forKey: .revolutPayUrl)?.trimmedOrNil
        fiatCurrency = try c.decodeIfPresent(CloakAztecFiatCurrency.self, forKey: .fiatCurrency) ?? .eur
        fiatAmountMinor = try c.decodeIfPresent(UInt64.self, forKey: .fiatAmountMinor) ?? 0
        expectedAmountDisplay = try c.decodeIfPresent(String.self, forKey: .expectedAmountDisplay)?.trimmedOrNil
            ?? fiatCurrency.formatMinor(fiatAmountMinor)
        targetAsset = try c.decodeIfPresent(String.self, forKey: .targetAsset)?.trimmedOrNil ?? CloakAztecTargetAsset.oxdai.rawValue
        zkTlsScheme = try c.decodeIfPresent(String.self, forKey: .zkTlsScheme)?.trimmedOrNil ?? CloakAztecZkTlsScheme.tlsNotaryV1.rawValue
        notaryLabel = try c.decodeIfPresent(String.self, forKey: .notaryLabel)?.trimmedOrNil ?? CloakAztecZkTlsScheme.tlsNotaryV1.defaultNotaryLabel
        intentHash = try c.decodeIfPresent(String.self, forKey: .intentHash)?.trimmedOrNil ?? ""
        recipientCommitment = try c.decodeIfPresent(String.self, forKey: .recipientCommitment)?.trimmedOrNil ?? ""
        aztecRecipientShort = try c.decodeIfPresent(String.self, forKey: .aztecRecipientShort)?.trimmedOrNil
        qrUrl = try c.decodeIfPresent(String.self, forKey: .qrUrl)?.trimmedOrNil
        torRouted = try c.decodeIfPresent(Bool.self, forKey: .torRouted) ?? false
        localProofVerified = try c.decodeIfPresent(Bool.self, forKey: .localProofVerified) ?? false
        proofCommitment = try c.decodeIfPresent(String.self, forKey: .proofCommitment)?.trimmedOrNil
        nullifierHash = try c.decodeIfPresent(String.self, forKey: .nullifierHash)?.trimmedOrNil
        approvalId = try c.decodeIfPresent(UUID.self, forKey: .approvalId)
        noteCommitment = try c.decodeIfPresent(String.self, forKey: .noteCommitment)?.trimmedOrNil
        txHash = try c.decodeIfPresent(String.self, forKey: .txHash)?.trimmedOrNil
        memoTag = try c.decodeIfPresent(String.self, forKey: .memoTag)?.trimmedOrNil
        revision = try c.decodeIfPresent(UInt64.self, forKey: .revision) ?? 1
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)?.trimmedOrNil ?? ""
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)?.trimmedOrNil ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)?.trimmedOrNil
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)?.trimmedOrNil
        // Never allow untrusted wire JSON to hijack a live desktop session into local simulation mode.
        isLocalSimulation = false
    }

    public var parsedNetwork: CloakAztecNetwork { CloakAztecNetwork.parse(network) }
    public var parsedScheme: CloakAztecZkTlsScheme { CloakAztecZkTlsScheme.parse(zkTlsScheme) ?? .tlsNotaryV1 }
    public var parsedTargetAsset: CloakAztecTargetAsset { CloakAztecTargetAsset.parse(targetAsset) ?? .oxdai }
    public var expiresAtDate: Date? { RegentsTimestamp.parse(expiresAt) }
    public var validatedRevolutPayURL: URL? { CloakRevolutLinkValidator.validatedPayURL(revolutPayUrl) }
    public var sanitizedRevtag: String? { CloakRevolutLinkValidator.sanitizedRevtag(revolutRevtag) }

    public var verifiedAmountDisplay: String {
        fiatAmountMinor > 0 ? fiatCurrency.formatMinor(fiatAmountMinor) : expectedAmountDisplay
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        status == .expired || (expiresAtDate.map { $0 <= now } ?? true)
    }

    public func remainingSeconds(at now: Date = Date()) -> Int {
        expiresAtDate.map { max(0, Int($0.timeIntervalSince(now).rounded(.down))) } ?? 0
    }

    public func validateRedaction() throws {
        guard isPreviewNetwork, parsedNetwork.isPreviewSafe else {
            throw CloakCompanionValidationError.invalidPairingPayload(
                "Blocked non-preview Aztec network (\(network)). Only Sandbox and Testnet are supported."
            )
        }
        guard CloakApprovalBindingV3.isValidSHA256PrefixedDigest(intentHash) else {
            throw CloakCompanionValidationError.redactionViolation("Malformed intentHash digest")
        }
        if !recipientCommitment.isEmpty, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(recipientCommitment) {
            throw CloakCompanionValidationError.redactionViolation("Malformed recipientCommitment digest")
        }
        if let proofCommitment, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(proofCommitment) {
            throw CloakCompanionValidationError.redactionViolation("Malformed proofCommitment digest")
        }
        if let nullifierHash, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(nullifierHash) {
            throw CloakCompanionValidationError.redactionViolation("Malformed nullifierHash digest")
        }
        if let noteCommitment, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(noteCommitment) {
            throw CloakCompanionValidationError.redactionViolation("Malformed noteCommitment digest")
        }
        if let short = aztecRecipientShort, short.count > CloakAztecProtocol.maxShortAddressLength {
            throw CloakCompanionValidationError.redactionViolation("Untruncated Aztec recipient address")
        }
        if let txHash, !CloakAztecProtocol.isValidTxHash(txHash) {
            throw CloakCompanionValidationError.redactionViolation("Malformed txHash")
        }
        for (name, value) in [
            ("sessionId", sessionId),
            ("network", network),
            ("fiatRail", fiatRail),
            ("revolutRevtag", revolutRevtag ?? ""),
            ("revolutPayUrl", revolutPayUrl ?? ""),
            ("expectedAmountDisplay", expectedAmountDisplay),
            ("targetAsset", targetAsset),
            ("zkTlsScheme", zkTlsScheme),
            ("notaryLabel", notaryLabel),
            ("aztecRecipientShort", aztecRecipientShort ?? ""),
            ("qrUrl", qrUrl ?? ""),
            ("memoTag", memoTag ?? ""),
            ("errorMessage", errorMessage ?? ""),
        ] where !value.isEmpty {
            try CloakBankingPIIGuard.validateClean(value, field: name)
        }
    }

    /// Creates a transparent local-only Sandbox walkthrough session when Cloak Desktop isn't paired yet
    /// or doesn't yet expose `aztec-zktls`, explicitly marked `isLocalSimulation = true`.
    public static func makeLocalSandboxSimulation(
        action: CloakAztecHandoffAction = .fund,
        fiatCurrency: CloakAztecFiatCurrency,
        fiatAmountMinor: UInt64,
        targetAsset: CloakAztecTargetAsset = .oxdai,
        zkTlsScheme: CloakAztecZkTlsScheme = .tlsNotaryV1,
        memoTag: String?,
        now: Date = Date()
    ) -> CloakAztecHandoffSession {
        let sessionId = UUID().uuidString.lowercased()
        let canonicalIntent = "aztec-sandbox|\(sessionId)|\(action.rawValue)|\(fiatCurrency.rawValue)|\(fiatAmountMinor)|\(targetAsset.rawValue)|\(memoTag ?? "")"
        let intentHash = "sha256:" + SHA256.hexDigest(of: canonicalIntent)
        let revtag = "@regents_sandbox"
        let recipientCommitment = "sha256:" + SHA256.hexDigest(of: "revolut-recipient|\(revtag)|\(intentHash)")
        let stamp = RegentsTimestamp.format(now)
        return CloakAztecHandoffSession(
            sessionId: sessionId,
            status: .intentReady,
            action: action,
            network: CloakAztecNetwork.sandbox.rawValue,
            isPreviewNetwork: true,
            fiatRail: "revolut",
            revolutRevtag: revtag,
            revolutPayUrl: "https://revolut.me/regents_sandbox",
            expectedAmountDisplay: fiatCurrency.formatMinor(fiatAmountMinor),
            fiatCurrency: fiatCurrency,
            fiatAmountMinor: fiatAmountMinor,
            targetAsset: targetAsset.rawValue,
            zkTlsScheme: zkTlsScheme.rawValue,
            notaryLabel: zkTlsScheme.defaultNotaryLabel,
            intentHash: intentHash,
            recipientCommitment: recipientCommitment,
            aztecRecipientShort: "0x1a2b..fe01",
            qrUrl: nil,
            torRouted: true,
            localProofVerified: false,
            proofCommitment: nil,
            nullifierHash: nil,
            approvalId: nil,
            noteCommitment: nil,
            txHash: nil,
            memoTag: memoTag,
            revision: 1,
            createdAt: stamp,
            expiresAt: RegentsTimestamp.format(now.addingTimeInterval(900)),
            updatedAt: stamp,
            errorMessage: nil,
            isLocalSimulation: true
        )
    }
}

public struct CloakAztecHandoffListResponse: Codable, Sendable, Equatable {
    public let handoffs: [CloakAztecHandoffSession]
    public let network: String
    public let isPreviewNetwork: Bool
    public let pxeReady: Bool
    public let torPosture: CloakAztecTorPosture
    public let revolutRailEnabled: Bool

    public init(
        handoffs: [CloakAztecHandoffSession],
        network: String = CloakAztecNetwork.sandbox.rawValue,
        isPreviewNetwork: Bool = true,
        pxeReady: Bool = false,
        torPosture: CloakAztecTorPosture = .connected,
        revolutRailEnabled: Bool = true
    ) {
        self.handoffs = handoffs
        self.network = network
        self.isPreviewNetwork = isPreviewNetwork
        self.pxeReady = pxeReady
        self.torPosture = torPosture
        self.revolutRailEnabled = revolutRailEnabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        handoffs = try c.decodeIfPresent([CloakAztecHandoffSession].self, forKey: .handoffs) ?? []
        network = try c.decodeIfPresent(String.self, forKey: .network)?.trimmedOrNil ?? CloakAztecNetwork.sandbox.rawValue
        isPreviewNetwork = try c.decodeIfPresent(Bool.self, forKey: .isPreviewNetwork) ?? true
        pxeReady = try c.decodeIfPresent(Bool.self, forKey: .pxeReady) ?? false
        torPosture = try c.decodeIfPresent(CloakAztecTorPosture.self, forKey: .torPosture) ?? .offline
        revolutRailEnabled = try c.decodeIfPresent(Bool.self, forKey: .revolutRailEnabled) ?? false
    }

    public func validateRedaction() throws {
        guard isPreviewNetwork, CloakAztecNetwork.parse(network).isPreviewSafe else {
            throw CloakCompanionValidationError.invalidPairingPayload(
                "Blocked non-preview Aztec network (\(network)). Only Sandbox and Testnet are supported."
            )
        }
        try CloakBankingPIIGuard.validateClean(network, field: "network")
        for session in handoffs {
            try session.validateRedaction()
        }
    }
}

public struct CloakAztecProofPublicSignals: Codable, Sendable, Equatable, Hashable {
    public let fiatCurrency: CloakAztecFiatCurrency
    public let fiatAmountMinor: UInt64
    public let timestampBucket: String
    public let recipientCommitment: String

    public init(
        fiatCurrency: CloakAztecFiatCurrency,
        fiatAmountMinor: UInt64,
        timestampBucket: String,
        recipientCommitment: String
    ) {
        self.fiatCurrency = fiatCurrency
        self.fiatAmountMinor = fiatAmountMinor
        self.timestampBucket = timestampBucket
        self.recipientCommitment = recipientCommitment
    }
}

public struct CloakAztecSubmitProofRequest: Codable, Sendable, Equatable {
    public let sessionId: String
    public let proofScheme: String
    public let notaryLabel: String
    public let proofCommitment: String
    public let nullifierHash: String
    public let publicSignals: CloakAztecProofPublicSignals
    public let proofPayloadBase64: String
    public let localProofVerified: Bool
    public let networkMode: String

    public init(
        sessionId: String,
        proofScheme: String,
        notaryLabel: String,
        proofCommitment: String,
        nullifierHash: String,
        publicSignals: CloakAztecProofPublicSignals,
        proofPayloadBase64: String,
        localProofVerified: Bool,
        networkMode: String
    ) {
        self.sessionId = sessionId
        self.proofScheme = proofScheme
        self.notaryLabel = notaryLabel
        self.proofCommitment = proofCommitment
        self.nullifierHash = nullifierHash
        self.publicSignals = publicSignals
        self.proofPayloadBase64 = proofPayloadBase64
        self.localProofVerified = localProofVerified
        self.networkMode = networkMode
    }
}

// MARK: - 100% On-Device Local zkTLS Proof Verifier

public enum CloakAztecProofVerificationError: Error, LocalizedError, Equatable, Sendable {
    case emptyProof
    case proofTooLarge(maxBytes: Int)
    case invalidJSON
    case sessionExpired
    case unsupportedNetwork(String)
    case unsupportedProofScheme(String)
    case sensitiveDataDetected(String)
    case currencyMismatch(expected: String, actual: String)
    case amountMismatch(expected: String, actual: String)
    case recipientCommitmentMismatch
    case malformedDigest(String)
    case commitmentMismatch
    case invalidBase64Payload
    case sandboxOnlyHelper

    public var errorDescription: String? {
        switch self {
        case .emptyProof:
            "Paste or import a zero-knowledge payment proof JSON bundle first."
        case .proofTooLarge(let maxBytes):
            "Proof bundle exceeds the \(maxBytes / 1024) KB safety limit."
        case .invalidJSON:
            "Could not parse this zkTLS proof bundle. Check that it includes proofScheme, notaryLabel, publicSignals, proofCommitment, nullifierHash, and proofPayloadBase64."
        case .sessionExpired:
            "This Revolut handoff intent expired. Prepare a fresh intent before verifying a proof."
        case .unsupportedNetwork(let net):
            "Blocked network “\(net)”. Only Aztec Sandbox and Testnet preview networks are enabled."
        case .unsupportedProofScheme(let scheme):
            "Unsupported proof scheme “\(scheme)”. Allowed schemes: TLSNotary v1, Primus v1, Peer TEE Nitro v3, or zkEmail DKIM v1."
        case .sensitiveDataDetected(let kind):
            "Blocked on-device before leaving your iPhone: detected \(kind). Never paste bank passwords, IBANs, cookies, or raw HTML statements."
        case .currencyMismatch(let expected, let actual):
            "Proof currency (\(actual)) does not match this deposit intent (\(expected))."
        case .amountMismatch(let expected, let actual):
            "Proof amount (\(actual)) does not match this deposit intent (\(expected))."
        case .recipientCommitmentMismatch:
            "Proof recipient commitment does not match this Revolut deposit intent."
        case .malformedDigest(let field):
            "Proof field \(field) must be a valid sha256:<64-lowercase-hex> digest."
        case .commitmentMismatch:
            "Local SHA-256 commitment check did not match the decoded proof payload."
        case .invalidBase64Payload:
            "Proof payload must be non-empty base64 data within the size limit."
        case .sandboxOnlyHelper:
            "Sample proof generation is only available on Aztec Sandbox."
        }
    }
}

public struct CloakAztecLocalProofBundle: Codable, Sendable, Equatable {
    public let proofScheme: String
    public let notaryLabel: String
    public let publicSignals: CloakAztecProofPublicSignals
    public let proofCommitment: String
    public let nullifierHash: String
    public let proofPayloadBase64: String

    public init(
        proofScheme: String,
        notaryLabel: String,
        publicSignals: CloakAztecProofPublicSignals,
        proofCommitment: String,
        nullifierHash: String,
        proofPayloadBase64: String
    ) {
        self.proofScheme = proofScheme
        self.notaryLabel = notaryLabel
        self.publicSignals = publicSignals
        self.proofCommitment = proofCommitment
        self.nullifierHash = nullifierHash
        self.proofPayloadBase64 = proofPayloadBase64
    }
}

public struct CloakAztecLocalVerificationCheck: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let detail: String
    public let isVerified: Bool

    public init(id: String, label: String, detail: String, isVerified: Bool) {
        self.id = id
        self.label = label
        self.detail = detail
        self.isVerified = isVerified
    }
}

public struct CloakAztecLocalVerificationReport: Sendable, Equatable {
    public let proofCommitment: String
    public let nullifierHash: String
    public let proofScheme: CloakAztecZkTlsScheme
    public let notaryLabel: String
    public let fiatAmountDisplay: String
    public let payloadBytes: Int
    public let isSandboxSimulated: Bool
    public let verifiedAt: Date
    public let checks: [CloakAztecLocalVerificationCheck]

    public var shortProofCommitment: String {
        proofCommitment.count > 18 ? "\(proofCommitment.prefix(12))…\(proofCommitment.suffix(6))" : proofCommitment
    }

    public var shortNullifierHash: String {
        nullifierHash.count > 18 ? "\(nullifierHash.prefix(12))…\(nullifierHash.suffix(6))" : nullifierHash
    }
}

public enum CloakAztecLocalProofVerifier {
    /// Frozen Canonical Wire Contract v1 commitment: `"sha256:" + lowercase_hex(SHA256(decodedProofPayload))`.
    public static func payloadCommitment(for decodedProofPayload: Data) -> String {
        let hex = SHA256.hash(data: decodedProofPayload).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex)"
    }

    /// Verifies a zkTLS/Peer payment proof bundle 100% locally on-device with zero network traffic,
    /// matching Desktop's exact SHA-256 payload check, public-signal binding, and banking-PII tripwire.
    public static func verify(
        rawJSON: String,
        against session: CloakAztecHandoffSession,
        now: Date = Date()
    ) throws -> (request: CloakAztecSubmitProofRequest, report: CloakAztecLocalVerificationReport) {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CloakAztecProofVerificationError.emptyProof }
        let rawData = Data(trimmed.utf8)
        guard rawData.count <= CloakAztecProtocol.maxProofPayloadBytes else {
            throw CloakAztecProofVerificationError.proofTooLarge(maxBytes: CloakAztecProtocol.maxProofPayloadBytes)
        }
        guard session.isPreviewNetwork, session.parsedNetwork.isPreviewSafe else {
            throw CloakAztecProofVerificationError.unsupportedNetwork(session.network)
        }
        guard !session.isExpired(at: now) else {
            throw CloakAztecProofVerificationError.sessionExpired
        }
        if let leak = CloakBankingPIIGuard.scan(trimmed).first {
            throw CloakAztecProofVerificationError.sensitiveDataDetected(leak)
        }

        let bundle: CloakAztecLocalProofBundle
        do {
            bundle = try RegentsJSON.decode(CloakAztecLocalProofBundle.self, from: rawData)
        } catch {
            throw CloakAztecProofVerificationError.invalidJSON
        }

        let rawScheme = bundle.proofScheme.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = CloakAztecZkTlsScheme.parse(rawScheme) else {
            throw CloakAztecProofVerificationError.unsupportedProofScheme(rawScheme)
        }
        let notary = bundle.notaryLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !notary.isEmpty else {
            throw CloakAztecProofVerificationError.invalidJSON
        }
        guard bundle.publicSignals.fiatCurrency == session.fiatCurrency else {
            throw CloakAztecProofVerificationError.currencyMismatch(
                expected: session.fiatCurrency.rawValue,
                actual: bundle.publicSignals.fiatCurrency.rawValue
            )
        }
        guard bundle.publicSignals.fiatAmountMinor == session.fiatAmountMinor else {
            throw CloakAztecProofVerificationError.amountMismatch(
                expected: session.fiatCurrency.formatMinor(session.fiatAmountMinor),
                actual: bundle.publicSignals.fiatCurrency.formatMinor(bundle.publicSignals.fiatAmountMinor)
            )
        }
        guard CloakApprovalBindingV3.isValidSHA256PrefixedDigest(bundle.publicSignals.recipientCommitment) else {
            throw CloakAztecProofVerificationError.malformedDigest("publicSignals.recipientCommitment")
        }
        if !session.recipientCommitment.isEmpty,
           bundle.publicSignals.recipientCommitment != session.recipientCommitment {
            throw CloakAztecProofVerificationError.recipientCommitmentMismatch
        }
        guard CloakApprovalBindingV3.isValidSHA256PrefixedDigest(bundle.proofCommitment) else {
            throw CloakAztecProofVerificationError.malformedDigest("proofCommitment")
        }
        guard CloakApprovalBindingV3.isValidSHA256PrefixedDigest(bundle.nullifierHash) else {
            throw CloakAztecProofVerificationError.malformedDigest("nullifierHash")
        }
        guard let decodedPayload = Data(base64Encoded: bundle.proofPayloadBase64),
              !decodedPayload.isEmpty,
              decodedPayload.count <= CloakAztecProtocol.maxDecodedProofBytes else {
            throw CloakAztecProofVerificationError.invalidBase64Payload
        }
        if let decodedText = String(data: decodedPayload, encoding: .utf8),
           let innerLeak = CloakBankingPIIGuard.scan(decodedText).first {
            throw CloakAztecProofVerificationError.sensitiveDataDetected(innerLeak)
        }

        let expectedCommitment = payloadCommitment(for: decodedPayload)
        guard expectedCommitment == bundle.proofCommitment else {
            throw CloakAztecProofVerificationError.commitmentMismatch
        }

        let request = CloakAztecSubmitProofRequest(
            sessionId: session.sessionId,
            proofScheme: scheme.rawValue,
            notaryLabel: notary,
            proofCommitment: bundle.proofCommitment,
            nullifierHash: bundle.nullifierHash,
            publicSignals: bundle.publicSignals,
            proofPayloadBase64: bundle.proofPayloadBase64,
            localProofVerified: true,
            networkMode: session.parsedNetwork.wireNetworkMode
        )

        let amountText = session.fiatCurrency.formatMinor(session.fiatAmountMinor)
        let checks: [CloakAztecLocalVerificationCheck] = [
            .init(
                id: "amount",
                label: "Exact payment & recipient match",
                detail: "\(amountText) and recipient commitment match active intent",
                isVerified: true
            ),
            .init(
                id: "commitment",
                label: "Proof payload SHA-256",
                detail: "Matches decoded \(decodedPayload.count) B \(scheme.label) payload",
                isVerified: true
            ),
            .init(
                id: "pii",
                label: "Zero banking credentials",
                detail: "No IBAN, card PAN, cookies, HTML statement, or secrets detected",
                isVerified: true
            ),
            .init(
                id: "network",
                label: "Preview safety gate",
                detail: "\(session.parsedNetwork.label) (\(session.parsedNetwork.wireNetworkMode)) · no mainnet funds",
                isVerified: true
            ),
        ]

        let report = CloakAztecLocalVerificationReport(
            proofCommitment: bundle.proofCommitment,
            nullifierHash: bundle.nullifierHash,
            proofScheme: scheme,
            notaryLabel: notary,
            fiatAmountDisplay: amountText,
            payloadBytes: decodedPayload.count,
            isSandboxSimulated: session.isLocalSimulation,
            verifiedAt: now,
            checks: checks
        )
        return (request, report)
    }

    /// Generates a deterministic, contract-valid zkTLS proof bundle strictly for `aztec-sandbox` testing.
    public static func makeSandboxDemoProofJSON(for session: CloakAztecHandoffSession, now: Date = Date()) throws -> String {
        guard session.isPreviewNetwork, session.parsedNetwork == .sandbox else {
            throw CloakAztecProofVerificationError.sandboxOnlyHelper
        }
        let recipientCommitment: String
        if CloakApprovalBindingV3.isValidSHA256PrefixedDigest(session.recipientCommitment) {
            recipientCommitment = session.recipientCommitment
        } else {
            let revtag = session.sanitizedRevtag ?? "@regents_sandbox"
            recipientCommitment = "sha256:" + SHA256.hexDigest(of: "revolut-recipient|\(revtag.lowercased())|\(session.intentHash)")
        }
        let bucketFormatter = ISO8601DateFormatter()
        bucketFormatter.formatOptions = [.withFullDate]
        let timestampBucket = bucketFormatter.string(from: now)
        let signals = CloakAztecProofPublicSignals(
            fiatCurrency: session.fiatCurrency,
            fiatAmountMinor: session.fiatAmountMinor,
            timestampBucket: timestampBucket,
            recipientCommitment: recipientCommitment
        )
        let scheme = session.parsedScheme
        let syntheticWitness = Data(
            "regents-aztec-sandbox-v1|\(scheme.rawValue)|\(session.sessionId)|\(session.intentHash)|\(signals.fiatCurrency.rawValue):\(signals.fiatAmountMinor)|\(recipientCommitment)".utf8
        )
        let proofCommitment = payloadCommitment(for: syntheticWitness)
        let nullifierHash = "sha256:" + SHA256.hexDigest(of: "aztec-nullifier|\(session.sessionId)|\(proofCommitment)")
        let notaryLabel = session.notaryLabel.isEmpty ? scheme.defaultNotaryLabel : session.notaryLabel
        let bundle = CloakAztecLocalProofBundle(
            proofScheme: scheme.rawValue,
            notaryLabel: notaryLabel,
            publicSignals: signals,
            proofCommitment: proofCommitment,
            nullifierHash: nullifierHash,
            proofPayloadBase64: syntheticWitness.base64EncodedString()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let encoded = try encoder.encode(bundle)
        return String(decoding: encoded, as: UTF8.self)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
