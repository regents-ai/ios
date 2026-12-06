import CryptoKit
import Foundation

// MARK: - Protocol Constants

public enum CloakCompanionProtocol {
    public static let bonjourServiceType = "_cloak-handoff._tcp"
    public static let defaultLANPort: UInt16 = 17654
    public static let signatureHeaderName = "X-Cloak-Signature"
    public static let signaturePrefix = "hmac-sha256="
    public static let signatureKeyDomain = "cloak-companion-sig-v1:"
    public static let expectedVaultFormat = "regents-cloak-wallet-vault"
    public static let minimumVaultKDFRounds = 100_000
}

// MARK: - Transport Route & Endpoint Resolution

public enum CloakTransportRoute: String, Codable, Sendable, Equatable, Hashable {
    case lan
    case tailscale
    case offline

    public var label: String {
        switch self {
        case .lan: "Local Wi-Fi"
        case .tailscale: "Tailscale"
        case .offline: "Offline"
        }
    }

    public var shortLabel: String {
        switch self {
        case .lan: "LAN"
        case .tailscale: "Tailscale"
        case .offline: "Offline"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .lan: "wifi"
        case .tailscale: "network.badge.shield.half.filled"
        case .offline: "wifi.slash"
        }
    }
}

public enum CloakCompanionValidationError: Error, LocalizedError, Sendable, Equatable {
    case invalidPairingPayload(String)
    case invalidEndpoint(String)
    case invalidSignature
    case biometricVerificationRequired
    case corruptedGuardianEnvelope(String)
    case redactionViolation(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPairingPayload(let reason):
            reason
        case .invalidEndpoint(let reason):
            reason
        case .invalidSignature:
            "Cloak Mac response signature could not be verified."
        case .biometricVerificationRequired:
            "Face ID or device passcode verification is required before approving this Cloak action."
        case .corruptedGuardianEnvelope(let reason):
            "Recovery guardian envelope failed verification: \(reason)"
        case .redactionViolation(let detail):
            "Blocked unexpected sensitive data from Cloak summary: \(detail)"
        }
    }
}

/// Parsed Bonjour `_cloak-handoff._tcp` TXT record advertised by Cloak on Mac.
public struct CloakBonjourTXTRecord: Sendable, Equatable, Hashable {
    public let version: Int
    public let protocolName: String
    public let deviceName: String
    public let fingerprint: String
    public let tailscaleOrigin: URL?
    public let capabilities: Set<String>

    public init(
        version: Int,
        protocolName: String,
        deviceName: String,
        fingerprint: String,
        tailscaleOrigin: URL? = nil,
        capabilities: Set<String> = []
    ) {
        self.version = version
        self.protocolName = protocolName
        self.deviceName = deviceName
        self.fingerprint = fingerprint
        self.tailscaleOrigin = tailscaleOrigin
        self.capabilities = capabilities
    }

    public static func parse(_ dictionary: [String: String]) -> CloakBonjourTXTRecord? {
        let proto = dictionary["proto"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard proto == "cloak-handoff" else { return nil }
        let version = dictionary["v"].flatMap(Int.init) ?? 2
        let device = dictionary["device"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fp = dictionary["fp"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !device.isEmpty, Self.isValidFingerprint(fp) else { return nil }

        let tsOrigin: URL? = dictionary["ts"]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { raw in raw.isEmpty ? nil : CloakEndpointValidator.validatedTailscaleOrigin(raw) }

        let caps = Set(
            (dictionary["caps"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )

        return CloakBonjourTXTRecord(
            version: version,
            protocolName: proto,
            deviceName: device,
            fingerprint: fp,
            tailscaleOrigin: tsOrigin,
            capabilities: caps
        )
    }

    public static func isValidFingerprint(_ raw: String) -> Bool {
        guard raw.count == 16 else { return false }
        return raw.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0)
        }
    }
}

/// Validates LAN and Tailscale companion origins so credentials never leak to arbitrary public HTTP hosts.
public enum CloakEndpointValidator {
    public static func validatedTailscaleOrigin(_ raw: String) -> URL? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host.hasSuffix(".ts.net"),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        var normalized = components
        normalized.path = ""
        return normalized.url
    }

    public static func validatedLANOrigin(_ raw: String) -> URL? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              isPrivateOrLocalHost(host),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        var normalized = components
        normalized.path = ""
        return normalized.url
    }

    public static func isPrivateOrLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".local") {
            return true
        }
        // Bracketed IPv6 link-local / ULA / loopback
        let stripped = lower.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if stripped == "::1" || stripped.hasPrefix("fe80:") || stripped.hasPrefix("fc") || stripped.hasPrefix("fd") {
            return true
        }
        // IPv4 RFC1918 + link-local + loopback + CGNAT (Tailscale direct IPv4 100.64.0.0/10)
        let octets = stripped.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        switch (octets[0], octets[1]) {
        case (10, _): return true
        case (127, _): return true
        case (169, 254): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    public static func isValidInviteToken(_ token: String) -> Bool {
        guard !token.isEmpty, token.utf8.count <= 256 else { return false }
        return token.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

/// Unified Cloak v2 (and v1-compatible) pairing invitation parsed from QR URL or JSON.
public struct CloakPairingInvite: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String {
        [fingerprint ?? "", tailscaleOrigin?.absoluteString ?? "", lanOrigin?.absoluteString ?? "", invite]
            .joined(separator: "|")
    }

    public let version: Int
    public let invite: String
    public let lanOrigin: URL?
    public let tailscaleOrigin: URL?
    public let bonjourServiceName: String?
    public let deviceName: String
    public let fingerprint: String?

    public init(
        version: Int = 2,
        invite: String,
        lanOrigin: URL?,
        tailscaleOrigin: URL?,
        bonjourServiceName: String? = nil,
        deviceName: String,
        fingerprint: String? = nil
    ) throws {
        guard CloakEndpointValidator.isValidInviteToken(invite) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak pairing token.")
        }
        guard lanOrigin != nil || tailscaleOrigin != nil else {
            throw CloakCompanionValidationError.invalidPairingPayload("Pairing invite must include a LAN or Tailscale address.")
        }
        if let fp = fingerprint, !fp.isEmpty, !CloakBonjourTXTRecord.isValidFingerprint(fp) {
            throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak device fingerprint.")
        }
        self.version = version
        self.invite = invite
        self.lanOrigin = lanOrigin
        self.tailscaleOrigin = tailscaleOrigin
        self.bonjourServiceName = bonjourServiceName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = trimmedName.isEmpty
            ? (tailscaleOrigin?.host ?? lanOrigin?.host ?? "Cloak Mac")
            : trimmedName
        self.fingerprint = fingerprint?.lowercased().nilIfEmpty
    }

    /// Parses either a `regentsmobile://cloak-pair?...` URL or a Cloak v2 JSON QR string.
    public static func parse(_ raw: String) throws -> CloakPairingInvite {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            return try parseJSON(Data(trimmed.utf8))
        }
        guard let url = URL(string: trimmed) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Use the pairing QR code shown in Cloak on your Mac.")
        }
        return try parseURL(url)
    }

    public static func parseURL(_ url: URL) throws -> CloakPairingInvite {
        let invalid = CloakCompanionValidationError.invalidPairingPayload("Use the pairing QR code shown in Cloak on your Mac.")
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "regentsmobile",
              components.host?.lowercased() == "cloak-pair",
              components.user == nil,
              components.password == nil,
              components.path.isEmpty,
              components.fragment == nil,
              let items = components.queryItems
        else { throw invalid }

        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }

        guard let invite = value("invite") else { throw invalid }
        let version = value("v").flatMap(Int.init) ?? 1

        let lan: URL?
        if let rawLAN = value("lan") {
            guard let validated = CloakEndpointValidator.validatedLANOrigin(rawLAN) else {
                throw CloakCompanionValidationError.invalidEndpoint("Cloak LAN address must be a local network host.")
            }
            lan = validated
        } else {
            lan = nil
        }

        let tailscale: URL?
        if let rawServer = value("server") {
            guard let validated = CloakEndpointValidator.validatedTailscaleOrigin(rawServer) else {
                throw CloakCompanionValidationError.invalidEndpoint("Cloak remote server must be an https://*.ts.net Tailscale address.")
            }
            tailscale = validated
        } else {
            tailscale = nil
        }

        let name = value("name") ?? tailscale?.host ?? lan?.host ?? "Cloak Mac"
        return try CloakPairingInvite(
            version: version,
            invite: invite,
            lanOrigin: lan,
            tailscaleOrigin: tailscale,
            bonjourServiceName: value("bonjour"),
            deviceName: name,
            fingerprint: value("fp")
        )
    }

    public static func parseJSON(_ data: Data) throws -> CloakPairingInvite {
        struct RawJSON: Decodable {
            let v: Int?
            let type: String?
            let invite: String
            let lan: String?
            let server: String?
            let bonjour: String?
            let name: String?
            let fp: String?
        }

        let decoded: RawJSON
        do {
            decoded = try JSONDecoder().decode(RawJSON.self, from: data)
        } catch {
            throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak pairing JSON.")
        }

        if let type = decoded.type, type != "cloak-pair" {
            throw CloakCompanionValidationError.invalidPairingPayload("Unsupported pairing QR payload type.")
        }

        let lan: URL?
        if let rawLAN = decoded.lan?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            guard let validated = CloakEndpointValidator.validatedLANOrigin(rawLAN) else {
                throw CloakCompanionValidationError.invalidEndpoint("Cloak LAN address must be a local network host.")
            }
            lan = validated
        } else {
            lan = nil
        }

        let tailscale: URL?
        if let rawServer = decoded.server?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            guard let validated = CloakEndpointValidator.validatedTailscaleOrigin(rawServer) else {
                throw CloakCompanionValidationError.invalidEndpoint("Cloak remote server must be an https://*.ts.net Tailscale address.")
            }
            tailscale = validated
        } else {
            tailscale = nil
        }

        return try CloakPairingInvite(
            version: decoded.v ?? 2,
            invite: decoded.invite,
            lanOrigin: lan,
            tailscaleOrigin: tailscale,
            bonjourServiceName: decoded.bonjour,
            deviceName: decoded.name ?? tailscale?.host ?? lan?.host ?? "Cloak Mac",
            fingerprint: decoded.fp
        )
    }
}

/// Discovered LAN Bonjour endpoint resolved by `NWBrowser`.
public struct CloakDiscoveredMac: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { txt.fingerprint }
    public let serviceName: String
    public let lanOrigin: URL
    public let txt: CloakBonjourTXTRecord
    public let discoveredAt: Date

    public init(serviceName: String, lanOrigin: URL, txt: CloakBonjourTXTRecord, discoveredAt: Date = Date()) {
        self.serviceName = serviceName
        self.lanOrigin = lanOrigin
        self.txt = txt
        self.discoveredAt = discoveredAt
    }
}

/// Persisted paired Cloak Mac companion state supporting zero-config LAN + Tailscale failover.
public struct CloakPairedMacEndpoint: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var deviceName: String
    public var fingerprint: String?
    public var bonjourServiceName: String?
    public var lanOrigin: URL?
    public var tailscaleOrigin: URL?
    public let token: String
    public var invitation: String?
    public var confirmed: Bool
    public var capabilities: [String]
    public var lastResolvedRoute: CloakTransportRoute?
    public var lastSeenAt: Date?

    public init(
        id: UUID = UUID(),
        deviceName: String,
        fingerprint: String? = nil,
        bonjourServiceName: String? = nil,
        lanOrigin: URL? = nil,
        tailscaleOrigin: URL? = nil,
        token: String,
        invitation: String? = nil,
        confirmed: Bool = false,
        capabilities: [String] = [],
        lastResolvedRoute: CloakTransportRoute? = nil,
        lastSeenAt: Date? = nil
    ) {
        self.id = id
        self.deviceName = deviceName
        self.fingerprint = fingerprint
        self.bonjourServiceName = bonjourServiceName
        self.lanOrigin = lanOrigin
        self.tailscaleOrigin = tailscaleOrigin
        self.token = token
        self.invitation = invitation
        self.confirmed = confirmed
        self.capabilities = capabilities
        self.lastResolvedRoute = lastResolvedRoute
        self.lastSeenAt = lastSeenAt
    }

    /// Preferred ordered candidate endpoints: live Bonjour LAN -> saved LAN -> Tailscale `*.ts.net`.
    public func resolvedCandidates(
        discoveredMacs: [CloakDiscoveredMac] = [],
        preferLAN: Bool = true
    ) -> [CloakResolvedEndpoint] {
        var candidates: [CloakResolvedEndpoint] = []
        var seenURLs = Set<String>()

        func appendUnique(_ origin: URL?, route: CloakTransportRoute, source: CloakResolvedEndpoint.Source) {
            guard let origin else { return }
            let key = origin.absoluteString.lowercased()
            guard seenURLs.insert(key).inserted else { return }
            candidates.append(CloakResolvedEndpoint(origin: origin, route: route, source: source))
        }

        let matchedDiscovery = discoveredMacs.first { candidate in
            if let fp = fingerprint, !fp.isEmpty {
                return candidate.txt.fingerprint.lowercased() == fp.lowercased()
            }
            if let svc = bonjourServiceName, !svc.isEmpty {
                return candidate.serviceName == svc
            }
            return candidate.txt.deviceName.caseInsensitiveCompare(deviceName) == .orderedSame
        }

        if preferLAN {
            appendUnique(matchedDiscovery?.lanOrigin, route: .lan, source: .bonjourLive)
            appendUnique(lanOrigin, route: .lan, source: .pairedLAN)
            appendUnique(matchedDiscovery?.txt.tailscaleOrigin, route: .tailscale, source: .bonjourTXT)
            appendUnique(tailscaleOrigin, route: .tailscale, source: .pairedTailscale)
        } else {
            appendUnique(tailscaleOrigin, route: .tailscale, source: .pairedTailscale)
            appendUnique(matchedDiscovery?.txt.tailscaleOrigin, route: .tailscale, source: .bonjourTXT)
            appendUnique(matchedDiscovery?.lanOrigin, route: .lan, source: .bonjourLive)
            appendUnique(lanOrigin, route: .lan, source: .pairedLAN)
        }

        return candidates
    }
}

public struct CloakResolvedEndpoint: Sendable, Equatable, Hashable {
    public enum Source: String, Sendable, Equatable, Hashable {
        case bonjourLive
        case pairedLAN
        case bonjourTXT
        case pairedTailscale
    }

    public let origin: URL
    public let route: CloakTransportRoute
    public let source: Source

    public init(origin: URL, route: CloakTransportRoute, source: Source) {
        self.origin = origin
        self.route = route
        self.source = source
    }
}

// MARK: - Response HMAC-SHA256 Verification

public enum CloakCompanionSignatureVerifier {
    /// Derives `SHA256("cloak-companion-sig-v1:" + hex(SHA256(bearerToken)))` matching Cloak Mac companion v2.
    public static func deriveSigningKey(bearerToken: String) -> SymmetricKey {
        let tokenHash = SHA256.hash(data: Data(bearerToken.utf8))
        let tokenHex = tokenHash.map { String(format: "%02x", $0) }.joined()
        let material = Data((CloakCompanionProtocol.signatureKeyDomain + tokenHex).utf8)
        let keyDigest = SHA256.hash(data: material)
        return SymmetricKey(data: Data(keyDigest))
    }

    public static func signHeaderValue(body: Data, bearerToken: String) -> String {
        let key = deriveSigningKey(bearerToken: bearerToken)
        let mac = HMAC<SHA256>.authenticationCode(for: body, using: key)
        let hex = mac.map { String(format: "%02x", $0) }.joined()
        return CloakCompanionProtocol.signaturePrefix + hex
    }

    public static func verify(headerValue: String?, body: Data, bearerToken: String) -> Bool {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix(CloakCompanionProtocol.signaturePrefix)
        else { return false }

        let providedHex = String(raw.dropFirst(CloakCompanionProtocol.signaturePrefix.count)).lowercased()
        guard let providedBytes = Data(hexString: providedHex), providedBytes.count == 32 else {
            return false
        }

        let key = deriveSigningKey(bearerToken: bearerToken)
        let expected = Data(HMAC<SHA256>.authenticationCode(for: body, using: key))
        return constantTimeEqual(providedBytes, expected)
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }
}

// MARK: - Local Wallets Summary (`GET /v1/wallets/summary`)

public enum CloakSecurityProfile: String, Codable, Sendable, Equatable, Hashable {
    case localOnly
    case anonCloud
    case privateCloud

    public var label: String {
        switch self {
        case .localOnly: "Local Only"
        case .anonCloud: "Anonymous Cloud"
        case .privateCloud: "Private Cloud"
        }
    }
}

public enum CloakBillingMode: String, Codable, Sendable, Equatable, Hashable {
    case wallet
    case apiKey = "api_key"

    public var label: String {
        switch self {
        case .wallet: "Wallet"
        case .apiKey: "API Key"
        }
    }
}

public enum CloakTorPosture: String, Codable, Sendable, Equatable, Hashable {
    case offline
    case bootstrapping
    case connected
    case direct

    public var label: String {
        switch self {
        case .offline: "Tor Offline"
        case .bootstrapping: "Tor Connecting"
        case .connected: "Tor Active"
        case .direct: "Direct"
        }
    }
}

public enum CloakWalletRailStatus: RawRepresentable, Codable, Sendable, Equatable, Hashable {
    case ready
    case low
    case notCreated
    case checking
    case error
    case disabled
    case idle
    case bridging
    case pendingAttestation
    case locked
    case notConfigured
    case unknown(String)

    public var rawValue: String {
        switch self {
        case .ready: "ready"
        case .low: "low"
        case .notCreated: "not_created"
        case .checking: "checking"
        case .error: "error"
        case .disabled: "disabled"
        case .idle: "idle"
        case .bridging: "bridging"
        case .pendingAttestation: "pending_attestation"
        case .locked: "locked"
        case .notConfigured: "not_configured"
        case .unknown(let value): value
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "ready": self = .ready
        case "low": self = .low
        case "not_created": self = .notCreated
        case "checking": self = .checking
        case "error": self = .error
        case "disabled": self = .disabled
        case "idle": self = .idle
        case "bridging": self = .bridging
        case "pending_attestation": self = .pendingAttestation
        case "locked": self = .locked
        case "not_configured": self = .notConfigured
        default: self = .unknown(rawValue)
        }
    }

    public var displayLabel: String {
        switch self {
        case .ready: "Ready"
        case .low: "Low balance"
        case .notCreated: "Not set up"
        case .checking: "Checking"
        case .error: "Needs attention"
        case .disabled: "Disabled"
        case .idle: "Ready"
        case .bridging: "Bridging"
        case .pendingAttestation: "Attesting"
        case .locked: "Locked"
        case .notConfigured: "Not configured"
        case .unknown(let raw): raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public var isHealthy: Bool {
        self == .ready || self == .idle
    }
}

public struct CloakBoundlessWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakWalletRailStatus
    public let chainID: Int
    public let network: String
    public let asset: String
    public let depositAddress: String?
    public let walletBalanceMicroUSD: UInt64
    public let activeDepositMicroUSD: UInt64
    public let totalMicroUSD: UInt64
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus,
        chainID: Int = 4217,
        network: String = "Tempo",
        asset: String = "USDC.e",
        depositAddress: String?,
        walletBalanceMicroUSD: UInt64,
        activeDepositMicroUSD: UInt64,
        totalMicroUSD: UInt64,
        canRefill: Bool
    ) {
        self.status = status
        self.chainID = chainID
        self.network = network
        self.asset = asset
        self.depositAddress = depositAddress
        self.walletBalanceMicroUSD = walletBalanceMicroUSD
        self.activeDepositMicroUSD = activeDepositMicroUSD
        self.totalMicroUSD = totalMicroUSD
        self.canRefill = canRefill
    }

    public var totalUSDC: BaseUSDC { BaseUSDC(microUnits: totalMicroUSD) }
}

public struct CloakSurplusWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakWalletRailStatus
    public let billingMode: CloakBillingMode
    public let chainID: Int
    public let network: String
    public let asset: String
    public let depositAddress: String?
    public let walletBalanceMicroUSD: UInt64
    public let apiCreditMicroUSD: UInt64
    public let totalMicroUSD: UInt64
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus,
        billingMode: CloakBillingMode = .wallet,
        chainID: Int = 8453,
        network: String = "Base",
        asset: String = "USDC",
        depositAddress: String?,
        walletBalanceMicroUSD: UInt64,
        apiCreditMicroUSD: UInt64,
        totalMicroUSD: UInt64,
        canRefill: Bool
    ) {
        self.status = status
        self.billingMode = billingMode
        self.chainID = chainID
        self.network = network
        self.asset = asset
        self.depositAddress = depositAddress
        self.walletBalanceMicroUSD = walletBalanceMicroUSD
        self.apiCreditMicroUSD = apiCreditMicroUSD
        self.totalMicroUSD = totalMicroUSD
        self.canRefill = canRefill
    }

    public var totalUSDC: BaseUSDC { BaseUSDC(microUnits: totalMicroUSD) }
}

public struct CloakVeniceWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakWalletRailStatus
    public let billingMode: CloakBillingMode
    public let chainID: Int
    public let network: String
    public let asset: String
    public let depositAddress: String?
    public let walletBalanceMicroUSD: UInt64
    public let usdCreditMicroUSD: UInt64
    public let diemCreditMicroUSD: UInt64
    public let totalMicroUSD: UInt64
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus,
        billingMode: CloakBillingMode = .wallet,
        chainID: Int = 8453,
        network: String = "Base",
        asset: String = "USDC",
        depositAddress: String?,
        walletBalanceMicroUSD: UInt64,
        usdCreditMicroUSD: UInt64,
        diemCreditMicroUSD: UInt64,
        totalMicroUSD: UInt64,
        canRefill: Bool
    ) {
        self.status = status
        self.billingMode = billingMode
        self.chainID = chainID
        self.network = network
        self.asset = asset
        self.depositAddress = depositAddress
        self.walletBalanceMicroUSD = walletBalanceMicroUSD
        self.usdCreditMicroUSD = usdCreditMicroUSD
        self.diemCreditMicroUSD = diemCreditMicroUSD
        self.totalMicroUSD = totalMicroUSD
        self.canRefill = canRefill
    }

    public var totalUSDC: BaseUSDC { BaseUSDC(microUnits: totalMicroUSD) }
}

public struct CloakArcWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakWalletRailStatus
    public let chainID: Int
    public let network: String
    public let asset: String
    public let depositAddress: String?
    public let erc20BalanceMicroUSD: UInt64
    public let gatewayBalanceMicroUSD: UInt64
    public let totalMicroUSD: UInt64
    public let pendingCCTPBurns: Int
    public let bridgeAvailable: Bool
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus,
        chainID: Int = 5042,
        network: String = "Arc",
        asset: String = "USDC",
        depositAddress: String?,
        erc20BalanceMicroUSD: UInt64,
        gatewayBalanceMicroUSD: UInt64,
        totalMicroUSD: UInt64,
        pendingCCTPBurns: Int = 0,
        bridgeAvailable: Bool = true,
        canRefill: Bool = true
    ) {
        self.status = status
        self.chainID = chainID
        self.network = network
        self.asset = asset
        self.depositAddress = depositAddress
        self.erc20BalanceMicroUSD = erc20BalanceMicroUSD
        self.gatewayBalanceMicroUSD = gatewayBalanceMicroUSD
        self.totalMicroUSD = totalMicroUSD
        self.pendingCCTPBurns = pendingCCTPBurns
        self.bridgeAvailable = bridgeAvailable
        self.canRefill = canRefill
    }

    public var totalUSDC: BaseUSDC { BaseUSDC(microUnits: totalMicroUSD) }
}

public struct CloakShieldedWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakWalletRailStatus
    public let network: String
    public let chainID: Int
    public let torPosture: CloakTorPosture
    public let noteCount: Int
    public let shieldedBalanceText: String?
    public let isAvailable: Bool

    public init(
        status: CloakWalletRailStatus,
        network: String = "Ethereum",
        chainID: Int = 1,
        torPosture: CloakTorPosture = .offline,
        noteCount: Int = 0,
        shieldedBalanceText: String? = nil,
        isAvailable: Bool = false
    ) {
        self.status = status
        self.network = network
        self.chainID = chainID
        self.torPosture = torPosture
        self.noteCount = noteCount
        self.shieldedBalanceText = shieldedBalanceText
        self.isAvailable = isAvailable
    }
}

public enum CloakRefillRail: String, Codable, Sendable, Equatable, Hashable, Identifiable {
    case surplus
    case venice
    case boundless
    case arc

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .surplus: "Surplus"
        case .venice: "Venice"
        case .boundless: "Boundless"
        case .arc: "Arc Bridge"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .surplus: "bolt.circle.fill"
        case .venice: "sparkles.rectangle.stack.fill"
        case .boundless: "network"
        case .arc: "arrow.triangle.branch"
        }
    }
}

public struct CloakRefillTarget: Identifiable, Sendable, Equatable {
    public var id: String { "\(rail.rawValue)-\(depositAddress.lowercased)" }
    public let rail: CloakRefillRail
    public let title: String
    public let network: String
    public let asset: String
    public let chainID: Int
    public let depositAddress: EVMAddress
    public let currentBalance: BaseUSDC
    public let deviceName: String

    /// Base Mainnet (chain 8453) USDC wallets can be refilled directly in 1 Slide-to-Sign from iPhone Smart Account.
    public var supportsDirectBaseUSDCRefill: Bool {
        chainID == Int(BaseChain.chainID)
    }

    public init(
        rail: CloakRefillRail,
        title: String,
        network: String,
        asset: String,
        chainID: Int,
        depositAddress: EVMAddress,
        currentBalance: BaseUSDC,
        deviceName: String
    ) {
        self.rail = rail
        self.title = title
        self.network = network
        self.asset = asset
        self.chainID = chainID
        self.depositAddress = depositAddress
        self.currentBalance = currentBalance
        self.deviceName = deviceName
    }
}

public struct CloakLocalWalletsSummary: Codable, Sendable, Equatable {
    public let version: Int
    public let generatedAt: String
    public let deviceName: String
    public let securityProfile: CloakSecurityProfile
    public let totalSpendableMicroUSD: UInt64
    public let formattedTotalUSD: String
    public let isLowBalance: Bool
    public let boundless: CloakBoundlessWalletSummary
    public let surplus: CloakSurplusWalletSummary
    public let venice: CloakVeniceWalletSummary
    public let arc: CloakArcWalletSummary
    public let shielded: CloakShieldedWalletSummary

    public init(
        version: Int = 1,
        generatedAt: String,
        deviceName: String,
        securityProfile: CloakSecurityProfile,
        totalSpendableMicroUSD: UInt64,
        formattedTotalUSD: String,
        isLowBalance: Bool,
        boundless: CloakBoundlessWalletSummary,
        surplus: CloakSurplusWalletSummary,
        venice: CloakVeniceWalletSummary,
        arc: CloakArcWalletSummary,
        shielded: CloakShieldedWalletSummary
    ) {
        self.version = version
        self.generatedAt = generatedAt
        self.deviceName = deviceName
        self.securityProfile = securityProfile
        self.totalSpendableMicroUSD = totalSpendableMicroUSD
        self.formattedTotalUSD = formattedTotalUSD
        self.isLowBalance = isLowBalance
        self.boundless = boundless
        self.surplus = surplus
        self.venice = venice
        self.arc = arc
        self.shielded = shielded
    }

    public var totalSpendableUSDC: BaseUSDC {
        BaseUSDC(microUnits: totalSpendableMicroUSD)
    }

    /// Returns all valid deposit targets eligible for refill, prioritizing direct Base USDC rails (Surplus, Venice) first.
    public var refillTargets: [CloakRefillTarget] {
        var targets: [CloakRefillTarget] = []
        if surplus.canRefill, let raw = surplus.depositAddress, let addr = EVMAddress(raw) {
            targets.append(CloakRefillTarget(
                rail: .surplus,
                title: "Cloak Surplus",
                network: surplus.network,
                asset: surplus.asset,
                chainID: surplus.chainID,
                depositAddress: addr,
                currentBalance: surplus.totalUSDC,
                deviceName: deviceName
            ))
        }
        if venice.canRefill, let raw = venice.depositAddress, let addr = EVMAddress(raw) {
            targets.append(CloakRefillTarget(
                rail: .venice,
                title: "Cloak Venice",
                network: venice.network,
                asset: venice.asset,
                chainID: venice.chainID,
                depositAddress: addr,
                currentBalance: venice.totalUSDC,
                deviceName: deviceName
            ))
        }
        if boundless.canRefill, let raw = boundless.depositAddress, let addr = EVMAddress(raw) {
            targets.append(CloakRefillTarget(
                rail: .boundless,
                title: "Cloak Boundless",
                network: boundless.network,
                asset: boundless.asset,
                chainID: boundless.chainID,
                depositAddress: addr,
                currentBalance: boundless.totalUSDC,
                deviceName: deviceName
            ))
        }
        if arc.canRefill, let raw = arc.depositAddress, let addr = EVMAddress(raw) {
            targets.append(CloakRefillTarget(
                rail: .arc,
                title: "Cloak Arc Bridge",
                network: arc.network,
                asset: arc.asset,
                chainID: arc.chainID,
                depositAddress: addr,
                currentBalance: arc.totalUSDC,
                deviceName: deviceName
            ))
        }
        return targets
    }

    /// Primary direct Base USDC refill target (Surplus or Venice on Base 8453).
    public var primaryBaseRefillTarget: CloakRefillTarget? {
        refillTargets.first(where: \.supportsDirectBaseUSDCRefill)
    }

    /// Defensive check ensuring the read-only payload contains no accidental private keys or filesystem paths.
    public func validateRedaction() throws {
        let fields = [
            deviceName,
            formattedTotalUSD,
            boundless.depositAddress ?? "",
            surplus.depositAddress ?? "",
            venice.depositAddress ?? "",
            arc.depositAddress ?? "",
            shielded.shieldedBalanceText ?? "",
        ]
        for field in fields {
            let findings = SecretTripwire.scan(field)
            if let first = findings.first {
                throw CloakCompanionValidationError.redactionViolation(first.kind)
            }
            if field.contains("/Users/") || field.contains("/var/") || field.contains("file://") {
                throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
            }
        }
    }
}

// MARK: - Remote Face ID Approvals (`GET /v1/approvals/pending`, `POST /v1/approvals/:id/decision`)

public enum CloakRemoteApprovalKind: String, Codable, Sendable, Equatable, Hashable {
    case arcBridge = "arc_bridge"
    case shieldedWithdrawal = "shielded_withdrawal"
    case spendCapOverride = "spend_cap_override"
    case walletTransfer = "wallet_transfer"

    public var label: String {
        switch self {
        case .arcBridge: "Arc Cross-Rail Bridge"
        case .shieldedWithdrawal: "Shielded Withdrawal"
        case .spendCapOverride: "Daily Cap Override"
        case .walletTransfer: "Local Wallet Transfer"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .arcBridge: "arrow.triangle.branch"
        case .shieldedWithdrawal: "shield.lefthalf.filled"
        case .spendCapOverride: "gauge.with.dots.needle.67percent"
        case .walletTransfer: "arrow.up.right.circle.fill"
        }
    }
}

public enum CloakRemoteApprovalStatus: String, Codable, Sendable, Equatable, Hashable {
    case pending
    case approved
    case rejected
    case expired
}

public struct CloakRemoteApprovalRequest: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let kind: CloakRemoteApprovalKind
    public let title: String
    public let summary: String
    public let amountMicroUSD: UInt64
    public let formattedAmount: String
    public let sourceRail: String
    public let destinationRail: String?
    public let destinationAddress: String?
    public let reason: String
    public let deviceName: String
    public let status: CloakRemoteApprovalStatus
    public let createdAt: String
    public let expiresAt: String
    public let challengeNonce: String

    public init(
        id: UUID,
        kind: CloakRemoteApprovalKind,
        title: String,
        summary: String,
        amountMicroUSD: UInt64,
        formattedAmount: String,
        sourceRail: String,
        destinationRail: String? = nil,
        destinationAddress: String? = nil,
        reason: String,
        deviceName: String,
        status: CloakRemoteApprovalStatus = .pending,
        createdAt: String,
        expiresAt: String,
        challengeNonce: String
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.summary = summary
        self.amountMicroUSD = amountMicroUSD
        self.formattedAmount = formattedAmount
        self.sourceRail = sourceRail
        self.destinationRail = destinationRail
        self.destinationAddress = destinationAddress
        self.reason = reason
        self.deviceName = deviceName
        self.status = status
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.challengeNonce = challengeNonce
    }

    public var amountUSDC: BaseUSDC {
        BaseUSDC(microUnits: amountMicroUSD)
    }

    public var expiresAtDate: Date? {
        CloakISO8601.parse(expiresAt)
    }

    public var createdAtDate: Date? {
        CloakISO8601.parse(createdAt)
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        if status == .expired { return true }
        guard let expiry = expiresAtDate else { return false }
        return expiry <= now
    }

    public var destinationShortDisplay: String? {
        guard let destinationAddress else { return nil }
        return EVMAddress(destinationAddress)?.shortDisplay ?? destinationAddress
    }
}

public struct CloakPendingApprovalsResponse: Codable, Sendable, Equatable {
    public let approvals: [CloakRemoteApprovalRequest]

    public init(approvals: [CloakRemoteApprovalRequest]) {
        self.approvals = approvals
    }
}

public enum CloakRemoteApprovalDecision: String, Codable, Sendable, Equatable {
    case approved
    case rejected
}

public struct CloakRemoteApprovalDecisionRequest: Codable, Sendable, Equatable {
    public let decision: CloakRemoteApprovalDecision
    public let challengeNonce: String
    public let biometricVerified: Bool
    public let decidedByDevice: String
    public let signature: String?
    public let note: String?

    public init(
        decision: CloakRemoteApprovalDecision,
        challengeNonce: String,
        biometricVerified: Bool,
        decidedByDevice: String,
        signature: String? = nil,
        note: String? = nil
    ) throws {
        if decision == .approved && !biometricVerified {
            throw CloakCompanionValidationError.biometricVerificationRequired
        }
        guard !challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("Missing approval challenge nonce.")
        }
        self.decision = decision
        self.challengeNonce = challengeNonce
        self.biometricVerified = biometricVerified
        self.decidedByDevice = decidedByDevice
        self.signature = signature
        self.note = note
    }
}

public struct CloakRemoteApprovalDecisionResponse: Codable, Sendable, Equatable {
    public let id: UUID
    public let status: CloakRemoteApprovalStatus
    public let decidedAt: String
    public let biometricVerified: Bool

    public init(id: UUID, status: CloakRemoteApprovalStatus, decidedAt: String, biometricVerified: Bool) {
        self.id = id
        self.status = status
        self.decidedAt = decidedAt
        self.biometricVerified = biometricVerified
    }
}

// MARK: - `.cloakvault` Recovery Guardian (`GET /v1/vault/guardian-bundle`)

public struct CloakVaultGuardianEnvelope: Codable, Sendable, Equatable {
    public let format: String
    public let version: Int
    public let kdf: String
    public let rounds: Int
    public let saltBase64: String
    public let ciphertextBase64: String

    public init(
        format: String = CloakCompanionProtocol.expectedVaultFormat,
        version: Int = 1,
        kdf: String = "pbkdf2-hmac-sha512",
        rounds: Int = 600_000,
        saltBase64: String,
        ciphertextBase64: String
    ) {
        self.format = format
        self.version = version
        self.kdf = kdf
        self.rounds = rounds
        self.saltBase64 = saltBase64
        self.ciphertextBase64 = ciphertextBase64
    }

    /// Exact canonical SHA-256 hex digest matching Cloak Mac:
    /// `SHA256("format|version|kdf|rounds|saltBase64|ciphertextBase64")`
    public func canonicalSHA256Hex() -> String {
        let canonical = "\(format)|\(version)|\(kdf)|\(rounds)|\(saltBase64)|\(ciphertextBase64)"
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func validate(expectedSHA256: String) throws {
        guard format == CloakCompanionProtocol.expectedVaultFormat else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported vault format.")
        }
        guard version >= 1 else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported vault version.")
        }
        guard !kdf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              rounds >= CloakCompanionProtocol.minimumVaultKDFRounds
        else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Weak or invalid key derivation parameters.")
        }
        guard let saltData = Data(base64Encoded: saltBase64), saltData.count >= 16 else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid KDF salt.")
        }
        guard let cipherData = Data(base64Encoded: ciphertextBase64), cipherData.count >= 28 else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid encrypted ciphertext.")
        }
        // Defense-in-depth: never accept unencrypted plaintext secret material disguised as ciphertext.
        if let utf8 = String(data: cipherData, encoding: .utf8), !SecretTripwire.scan(utf8).isEmpty {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Plaintext secret material detected.")
        }
        let actual = canonicalSHA256Hex()
        guard actual == expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("SHA-256 integrity checksum mismatch.")
        }
    }
}

public enum CloakGuardianHealth: Sendable, Equatable {
    case notBackedUp
    case healthy(ageDays: Int)
    case stale(ageDays: Int)
    case corrupted(String)

    public var label: String {
        switch self {
        case .notBackedUp: "No guardian shard saved"
        case .healthy(let days): days == 0 ? "Verified today" : "Verified · \(days)d ago"
        case .stale(let days): "Refresh recommended (\(days)d old)"
        case .corrupted: "Integrity check failed"
        }
    }

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

public struct CloakVaultGuardianBundle: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID { bundleID }
    public let schemaVersion: Int
    public let bundleID: UUID
    public let deviceName: String
    public let createdAt: String
    public let walletKinds: [String]
    public let walletAddresses: [String: String]
    public let envelopeSHA256: String
    public let envelope: CloakVaultGuardianEnvelope

    public init(
        schemaVersion: Int = 1,
        bundleID: UUID,
        deviceName: String,
        createdAt: String,
        walletKinds: [String],
        walletAddresses: [String: String],
        envelopeSHA256: String,
        envelope: CloakVaultGuardianEnvelope
    ) {
        self.schemaVersion = schemaVersion
        self.bundleID = bundleID
        self.deviceName = deviceName
        self.createdAt = createdAt
        self.walletKinds = walletKinds
        self.walletAddresses = walletAddresses
        self.envelopeSHA256 = envelopeSHA256
        self.envelope = envelope
    }

    public func verifyIntegrity() throws {
        guard schemaVersion >= 1 else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported guardian schema version.")
        }
        try envelope.validate(expectedSHA256: envelopeSHA256)
    }

    public var shortChecksum: String {
        let lower = envelopeSHA256.lowercased()
        guard lower.count >= 16 else { return lower }
        return "\(lower.prefix(8))…\(lower.suffix(8))"
    }

    public var createdAtDate: Date? {
        CloakISO8601.parse(createdAt)
    }

    public func health(now: Date = Date(), staleAfterDays: Int = 90) -> CloakGuardianHealth {
        do {
            try verifyIntegrity()
        } catch {
            return .corrupted(error.localizedDescription)
        }
        guard let created = createdAtDate else {
            return .healthy(ageDays: 0)
        }
        let days = max(0, Int(now.timeIntervalSince(created) / 86_400))
        return days > staleAfterDays ? .stale(ageDays: days) : .healthy(ageDays: days)
    }

    /// Compact JSON payload suitable for QR-based offline restore back into Cloak on Mac.
    public func qrRestorePayloadString() throws -> String {
        try verifyIntegrity()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard let string = String(data: data, encoding: .utf8) else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Could not encode QR payload.")
        }
        return string
    }
}

// MARK: - "Cloak on Mac" Chat Turn & Live Thread Continuity (`POST /v1/chat/turn`)

public struct CloakChatHistoryEntry: Codable, Sendable, Equatable {
    public let role: CloakTranscript.Role
    public let text: String

    public init(role: CloakTranscript.Role, text: String) {
        self.role = role
        self.text = text
    }
}

public struct CloakChatTurnRequest: Codable, Sendable, Equatable {
    public let turnID: UUID
    public let threadID: UUID?
    public let prompt: String
    public let history: [CloakChatHistoryEntry]
    public let model: String?
    public let sharedFolderIDs: [String]
    public let maxTokens: Int

    public init(
        turnID: UUID = UUID(),
        threadID: UUID? = nil,
        prompt: String,
        history: [CloakChatHistoryEntry] = [],
        model: String? = nil,
        sharedFolderIDs: [String] = [],
        maxTokens: Int = 1024
    ) {
        self.turnID = turnID
        self.threadID = threadID
        self.prompt = prompt
        self.history = history
        self.model = model
        self.sharedFolderIDs = sharedFolderIDs
        self.maxTokens = min(max(maxTokens, 64), 8192)
    }

    /// Builds a Cloak Mac chat turn request from a local `ChatThread`'s visible messages.
    public static func from(
        thread: ChatThread,
        prompt: String,
        model: String?,
        sharedFolderIDs: [String] = [],
        maxTokens: Int = 1024
    ) -> CloakChatTurnRequest {
        let history: [CloakChatHistoryEntry] = thread.messages.compactMap { msg in
            guard !msg.wasStopped,
                  msg.toolCalls.isEmpty,
                  msg.walletApproval == nil,
                  let role = CloakTranscript.Role(rawValue: msg.role.rawValue)
            else { return nil }
            let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return CloakChatHistoryEntry(role: role, text: trimmed)
        }
        return CloakChatTurnRequest(
            turnID: UUID(),
            threadID: thread.cloakThreadID ?? thread.id,
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            history: history,
            model: model?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            sharedFolderIDs: sharedFolderIDs,
            maxTokens: maxTokens
        )
    }
}

public struct CloakChatTurnResponse: Codable, Sendable, Equatable {
    public let turnID: UUID
    public let threadID: UUID
    public let answer: String
    public let model: String
    public let route: String
    public let securityProfile: CloakSecurityProfile
    public let groundedFolderNames: [String]
    public let latencyMs: Int
    public let completedAt: String

    public init(
        turnID: UUID,
        threadID: UUID,
        answer: String,
        model: String,
        route: String = "cloak_mac_local",
        securityProfile: CloakSecurityProfile = .localOnly,
        groundedFolderNames: [String] = [],
        latencyMs: Int = 0,
        completedAt: String
    ) {
        self.turnID = turnID
        self.threadID = threadID
        self.answer = answer
        self.model = model
        self.route = route
        self.securityProfile = securityProfile
        self.groundedFolderNames = groundedFolderNames
        self.latencyMs = latencyMs
        self.completedAt = completedAt
    }
}

/// Live continuity state summarizing 1-tap "Continue on Mac / Pull from Mac" handoff readiness.
public struct CloakThreadHandoffState: Sendable, Equatable {
    public let isPaired: Bool
    public let macName: String?
    public let activeRoute: CloakTransportRoute
    public let canPushActiveThread: Bool
    public let incomingCount: Int
    public let latestIncomingTitle: String?
    public let lastSyncedAt: Date?

    public init(
        isPaired: Bool,
        macName: String?,
        activeRoute: CloakTransportRoute,
        canPushActiveThread: Bool,
        incomingCount: Int,
        latestIncomingTitle: String? = nil,
        lastSyncedAt: Date? = nil
    ) {
        self.isPaired = isPaired
        self.macName = macName
        self.activeRoute = activeRoute
        self.canPushActiveThread = canPushActiveThread
        self.incomingCount = incomingCount
        self.latestIncomingTitle = latestIncomingTitle
        self.lastSyncedAt = lastSyncedAt
    }
}

// MARK: - Internal Helpers

enum CloakISO8601 {
    static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fractional = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed) {
            return fractional
        }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(trimmed)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension Data {
    init?(hexString: String) {
        let chars = Array(hexString.utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        for idx in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = Self.hexNibble(chars[idx]), let lo = Self.hexNibble(chars[idx + 1]) else {
                return nil
            }
            bytes.append((hi << 4) | lo)
        }
        self.init(bytes)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}
