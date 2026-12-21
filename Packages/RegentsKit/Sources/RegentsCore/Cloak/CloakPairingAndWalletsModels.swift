import CryptoKit
import Foundation

// MARK: - Protocol Constants & Route

public enum CloakCompanionProtocol {
    public static let bonjourServiceType = "_cloak-handoff._tcp"
    public static let defaultLANPort: UInt16 = 17654
    public static let signatureHeaderName = "X-Cloak-Signature"
    public static let signaturePrefix = "hmac-sha256="
    public static let signatureKeyDomain = "cloak-companion-sig-v1:"
    public static let expectedVaultFormat = "regents-cloak-wallet-vault"
    public static let expectedVaultKDF = "pbkdf2-hmac-sha512"
    public static let minimumVaultKDFRounds = 100_000
    public static let maximumVaultKDFRounds = 5_000_000
    public static let requiredVaultSaltBytes = 32
    /// Canonical P-256 ASN.1 DER base64 prefix matching Go `handoff/companion.go` (`decodeKeyOrSigBytes`) and Rust `agent_home.rs`.
    public static let approvalSignaturePrefix = "p256-der-base64:"
    public static let legacyApprovalSignaturePrefix = "ecdsa-p256-sha256="
}

public enum CloakTransportRoute: String, Codable, Sendable, Equatable, Hashable {
    case lan, tailscale, offline
    public var label: String { switch self { case .lan: "Local Wi-Fi"; case .tailscale: "Tailscale"; case .offline: "Offline" } }
    public var shortLabel: String { switch self { case .lan: "LAN"; case .tailscale: "Tailscale"; case .offline: "Offline" } }
    public var systemSymbol: String { switch self { case .lan: "wifi"; case .tailscale: "network.badge.shield.half.filled"; case .offline: "wifi.slash" } }
}

public enum CloakDesktopPlatform: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case macos, windows, linux, unknown

    public var label: String {
        switch self { case .macos: "macOS"; case .windows: "Windows"; case .linux: "Linux"; case .unknown: "Desktop" }
    }
    public var shortLabel: String {
        switch self { case .macos: "Mac"; case .windows: "Win"; case .linux: "Linux"; case .unknown: "Desktop" }
    }
    public var systemSymbol: String {
        switch self { case .macos: "laptopcomputer"; case .windows: "pc"; case .linux: "desktopcomputer"; case .unknown: "desktopcomputer" }
    }
    public static func parse(_ raw: String?) -> Self? {
        guard let v = raw?.trimmedOrNil?.lowercased() else { return nil }
        switch v {
        case "macos", "darwin", "mac": return .macos
        case "windows", "win", "win32": return .windows
        case "linux": return .linux
        case "unknown": return .unknown
        default: return nil
        }
    }
}

public enum CloakCompanionValidationError: Error, LocalizedError, Sendable, Equatable {
    case invalidPairingPayload(String), invalidEndpoint(String), invalidSignature
    case biometricVerificationRequired, corruptedGuardianEnvelope(String), redactionViolation(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPairingPayload(let reason), .invalidEndpoint(let reason): reason
        case .invalidSignature: "Cloak Desktop response signature could not be verified."
        case .biometricVerificationRequired: "Face ID or device passcode verification is required before approving this Cloak action."
        case .corruptedGuardianEnvelope(let reason): "Recovery guardian envelope failed verification: \(reason)"
        case .redactionViolation(let detail): "Blocked unexpected sensitive data from Cloak summary: \(detail)"
        }
    }
}

public struct CloakBonjourTXTRecord: Sendable, Equatable, Hashable {
    public let version: Int
    public let protocolName, deviceName, fingerprint: String
    public let tailscaleOrigin: URL?
    public let capabilities: Set<String>
    public let platform: CloakDesktopPlatform?

    public init(version: Int, protocolName: String, deviceName: String, fingerprint: String, tailscaleOrigin: URL? = nil, capabilities: Set<String> = [], platform: CloakDesktopPlatform? = nil) {
        self.version = version; self.protocolName = protocolName; self.deviceName = deviceName
        self.fingerprint = fingerprint; self.tailscaleOrigin = tailscaleOrigin; self.capabilities = capabilities; self.platform = platform
    }

    public static func parse(_ dictionary: [String: String]) -> CloakBonjourTXTRecord? {
        let proto = dictionary["proto"]?.trimmedOrNil ?? ""
        let device = dictionary["device"]?.trimmedOrNil ?? ""
        let fp = dictionary["fp"]?.trimmedOrNil?.lowercased() ?? ""
        guard proto == "cloak-handoff", !device.isEmpty, isValidFingerprint(fp) else { return nil }
        return CloakBonjourTXTRecord(
            version: dictionary["v"].flatMap(Int.init) ?? 2, protocolName: proto, deviceName: device, fingerprint: fp,
            tailscaleOrigin: dictionary["ts"]?.trimmedOrNil.flatMap(CloakEndpointValidator.validatedTailscaleOrigin),
            capabilities: Set((dictionary["caps"] ?? "").split(separator: ",").compactMap { String($0).trimmedOrNil }),
            platform: CloakDesktopPlatform.parse(dictionary["os"] ?? dictionary["platform"])
        )
    }

    public static func isValidFingerprint(_ raw: String) -> Bool { raw.count == 16 && raw.isASCIIHex }
}

public enum CloakEndpointValidator {
    public static func validatedTailscaleOrigin(_ raw: String) -> URL? {
        validatedOrigin(raw, allowHTTP: false) { $0.hasSuffix(".ts.net") && $0.count > ".ts.net".count }
    }

    public static func validatedLANOrigin(_ raw: String) -> URL? {
        validatedOrigin(raw, allowHTTP: true, hostPredicate: isPrivateOrLocalHost)
    }

    private static func validatedOrigin(_ raw: String, allowHTTP: Bool, hostPredicate: (String) -> Bool) -> URL? {
        guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || (allowHTTP && scheme == "http"),
              let host = components.host?.lowercased(), hostPredicate(host),
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/" else { return nil }
        components.path = ""
        return components.url
    }

    public static func isPrivateOrLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || (lower.hasSuffix(".local") && lower.count > ".local".count && !lower.hasPrefix(".")) { return true }
        let stripped = lower.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var addr6 = in6_addr()
        if stripped.contains(":"), inet_pton(AF_INET6, stripped, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: addr6) { Array($0) }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes[15] == 1
            let isLinkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
            let isULA = (bytes[0] & 0xfe) == 0xfc
            return isLoopback || isLinkLocal || isULA
        }
        let parts = stripped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }) else { return false }
        let octets = parts.compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (169, 254), (172, 16...31), (192, 168): return true
        default: return false
        }
    }

    public static func isValidInviteToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 256 && token.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

public struct CloakPairingInvite: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { [fingerprint ?? "", tailscaleOrigin?.absoluteString ?? "", lanOrigin?.absoluteString ?? "", invite].joined(separator: "|") }
    public let version: Int
    public let invite, deviceName: String
    public let lanOrigin, tailscaleOrigin: URL?
    public let bonjourServiceName, fingerprint, spkiPin: String?
    public let platform: CloakDesktopPlatform?

    public init(
        version: Int = 2, invite: String, lanOrigin: URL?, tailscaleOrigin: URL?,
        bonjourServiceName: String? = nil, deviceName: String, fingerprint: String? = nil,
        platform: CloakDesktopPlatform? = nil, spkiPin: String? = nil
    ) throws {
        guard CloakEndpointValidator.isValidInviteToken(invite) else { throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak pairing token.") }
        guard lanOrigin != nil || tailscaleOrigin != nil else { throw CloakCompanionValidationError.invalidPairingPayload("Pairing invite must include a LAN or Tailscale address.") }
        if let fp = fingerprint, !fp.isEmpty, !CloakBonjourTXTRecord.isValidFingerprint(fp) {
            throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak device fingerprint.")
        }
        let validatedPin: String?
        if let rawPin = spkiPin?.trimmedOrNil {
            guard let normalized = CloakSPKIPinVerifier.normalizedPin(rawPin) else {
                throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak TLS SPKI pin.")
            }
            validatedPin = normalized
        } else {
            validatedPin = nil
        }
        self.version = version; self.invite = invite; self.lanOrigin = lanOrigin; self.tailscaleOrigin = tailscaleOrigin
        self.bonjourServiceName = bonjourServiceName?.trimmedOrNil
        self.deviceName = deviceName.trimmedOrNil ?? tailscaleOrigin?.host ?? lanOrigin?.host ?? "Cloak Desktop"
        self.fingerprint = fingerprint?.lowercased().trimmedOrNil
        self.platform = platform
        self.spkiPin = validatedPin
    }

    public static func parse(_ raw: String) throws -> CloakPairingInvite {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return try parseJSON(Data(trimmed.utf8)) }
        guard let url = URL(string: trimmed) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Use the pairing QR code shown in Cloak Desktop.")
        }
        return try parseURL(url)
    }

    public static func parseURL(_ url: URL) throws -> CloakPairingInvite {
        let invalid = CloakCompanionValidationError.invalidPairingPayload("Use the pairing QR code shown in Cloak Desktop.")
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "regentsmobile", c.host?.lowercased() == "cloak-pair",
              c.user == nil, c.password == nil, c.path.isEmpty, c.fragment == nil, let items = c.queryItems else { throw invalid }
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value?.trimmedOrNil }
        guard let invite = value("invite") else { throw invalid }
        return try buildValidated(
            version: value("v").flatMap(Int.init) ?? 1, invite: invite, rawLAN: value("lan"), rawServer: value("server"),
            bonjour: value("bonjour"), name: value("name"), fp: value("fp"),
            platform: CloakDesktopPlatform.parse(value("platform") ?? value("os")),
            spkiPin: value("spki") ?? value("spkiPin") ?? value("spki_pin")
        )
    }

    public static func parseJSON(_ data: Data) throws -> CloakPairingInvite {
        struct RawJSON: Decodable { let v: Int?; let type: String?; let invite: String; let lan, server, bonjour, name, fp, platform, os, spki, spkiPin, spki_pin: String? }
        let decoded: RawJSON
        do { decoded = try RegentsJSON.decode(RawJSON.self, from: data) } catch {
            throw CloakCompanionValidationError.invalidPairingPayload("Invalid Cloak pairing JSON.")
        }
        if let type = decoded.type, type != "cloak-pair" { throw CloakCompanionValidationError.invalidPairingPayload("Unsupported pairing QR payload type.") }
        return try buildValidated(
            version: decoded.v ?? 2, invite: decoded.invite, rawLAN: decoded.lan?.trimmedOrNil, rawServer: decoded.server?.trimmedOrNil,
            bonjour: decoded.bonjour, name: decoded.name, fp: decoded.fp,
            platform: CloakDesktopPlatform.parse(decoded.platform ?? decoded.os),
            spkiPin: decoded.spkiPin ?? decoded.spki ?? decoded.spki_pin
        )
    }

    private static func buildValidated(
        version: Int, invite: String, rawLAN: String?, rawServer: String?, bonjour: String?,
        name: String?, fp: String?, platform: CloakDesktopPlatform? = nil, spkiPin: String? = nil
    ) throws -> CloakPairingInvite {
        let lan = try rawLAN.map { raw -> URL in
            guard let url = CloakEndpointValidator.validatedLANOrigin(raw) else { throw CloakCompanionValidationError.invalidEndpoint("Cloak LAN address must be a local network host.") }
            return url
        }
        let tailscale = try rawServer.map { raw -> URL in
            guard let url = CloakEndpointValidator.validatedTailscaleOrigin(raw) else { throw CloakCompanionValidationError.invalidEndpoint("Cloak remote server must be an https://*.ts.net Tailscale address.") }
            return url
        }
        return try CloakPairingInvite(
            version: version, invite: invite, lanOrigin: lan, tailscaleOrigin: tailscale,
            bonjourServiceName: bonjour, deviceName: name ?? tailscale?.host ?? lan?.host ?? "Cloak Desktop",
            fingerprint: fp, platform: platform, spkiPin: spkiPin
        )
    }
}

public struct CloakDiscoveredMac: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { txt.fingerprint }
    public let serviceName: String
    public let lanOrigin: URL
    public let txt: CloakBonjourTXTRecord
    public let discoveredAt: Date

    public init(serviceName: String, lanOrigin: URL, txt: CloakBonjourTXTRecord, discoveredAt: Date = Date()) {
        self.serviceName = serviceName; self.lanOrigin = lanOrigin; self.txt = txt; self.discoveredAt = discoveredAt
    }
}

public struct CloakPairedMacEndpoint: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var deviceName: String
    public var fingerprint, bonjourServiceName, invitation: String?
    public var lanOrigin, tailscaleOrigin: URL?
    public let token: String
    public var confirmed: Bool
    public var capabilities: [String]
    public var lastResolvedRoute: CloakTransportRoute?
    public var lastSeenAt: Date?
    public var platform: CloakDesktopPlatform?
    public var spkiPin: String?

    public init(
        id: UUID = UUID(), deviceName: String, fingerprint: String? = nil, bonjourServiceName: String? = nil,
        lanOrigin: URL? = nil, tailscaleOrigin: URL? = nil, token: String, invitation: String? = nil,
        confirmed: Bool = false, capabilities: [String] = [], lastResolvedRoute: CloakTransportRoute? = nil, lastSeenAt: Date? = nil,
        platform: CloakDesktopPlatform? = nil, spkiPin: String? = nil
    ) {
        self.id = id; self.deviceName = deviceName; self.fingerprint = fingerprint; self.bonjourServiceName = bonjourServiceName
        self.lanOrigin = lanOrigin; self.tailscaleOrigin = tailscaleOrigin; self.token = token; self.invitation = invitation
        self.confirmed = confirmed; self.capabilities = capabilities; self.lastResolvedRoute = lastResolvedRoute; self.lastSeenAt = lastSeenAt
        self.platform = platform; self.spkiPin = CloakSPKIPinVerifier.normalizedPin(spkiPin)
    }

    public func resolvedCandidates(discoveredMacs: [CloakDiscoveredMac] = [], preferLAN: Bool = true, allowTailscale: Bool = true) -> [CloakResolvedEndpoint] {
        var candidates: [CloakResolvedEndpoint] = [], seen = Set<String>()
        func append(_ origin: URL?, _ route: CloakTransportRoute, _ source: CloakResolvedEndpoint.Source) {
            guard let origin, seen.insert(origin.absoluteString.lowercased()).inserted else { return }
            candidates.append(CloakResolvedEndpoint(origin: origin, route: route, source: source))
        }
        let match = discoveredMacs.first {
            if let fp = fingerprint, !fp.isEmpty { return $0.txt.fingerprint.lowercased() == fp.lowercased() }
            if let svc = bonjourServiceName, !svc.isEmpty { return $0.serviceName == svc }
            return $0.txt.deviceName.caseInsensitiveCompare(deviceName) == .orderedSame
        }
        let lan: [(URL?, CloakTransportRoute, CloakResolvedEndpoint.Source)] = [(match?.lanOrigin, .lan, .bonjourLive), (lanOrigin, .lan, .pairedLAN)]
        let ts: [(URL?, CloakTransportRoute, CloakResolvedEndpoint.Source)] = allowTailscale ? [
            (preferLAN ? match?.txt.tailscaleOrigin : tailscaleOrigin, .tailscale, preferLAN ? .bonjourTXT : .pairedTailscale),
            (preferLAN ? tailscaleOrigin : match?.txt.tailscaleOrigin, .tailscale, preferLAN ? .pairedTailscale : .bonjourTXT),
        ] : []
        for (o, r, s) in (preferLAN ? lan + ts : ts + lan) { append(o, r, s) }
        return candidates
    }
}

public struct CloakResolvedEndpoint: Sendable, Equatable, Hashable {
    public enum Source: String, Sendable, Equatable, Hashable { case bonjourLive, pairedLAN, bonjourTXT, pairedTailscale }
    public let origin: URL
    public let route: CloakTransportRoute
    public let source: Source
    public init(origin: URL, route: CloakTransportRoute, source: Source) { self.origin = origin; self.route = route; self.source = source }
}

// MARK: - Response HMAC-SHA256 Verification

public enum CloakCompanionSignatureVerifier {
    public static func deriveSigningKey(bearerToken: String) -> SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data((CloakCompanionProtocol.signatureKeyDomain + SHA256.hexDigest(of: bearerToken)).utf8))))
    }

    public static func signHeaderValue(body: Data, bearerToken: String) -> String {
        CloakCompanionProtocol.signaturePrefix + Data(HMAC<SHA256>.authenticationCode(for: body, using: deriveSigningKey(bearerToken: bearerToken))).hexString
    }

    public static func verify(headerValue: String?, body: Data, bearerToken: String) -> Bool {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix(CloakCompanionProtocol.signaturePrefix),
              let provided = Data(hexString: String(raw.dropFirst(CloakCompanionProtocol.signaturePrefix.count)).lowercased()),
              provided.count == 32 else { return false }
        let expected = Data(HMAC<SHA256>.authenticationCode(for: body, using: deriveSigningKey(bearerToken: bearerToken)))
        return zip(provided, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

// MARK: - Local Wallets Summary (`GET /v1/wallets/summary`)

public enum CloakSecurityProfile: String, Codable, Sendable, Equatable, Hashable {
    case localOnly, anonCloud, privateCloud
    public var label: String { switch self { case .localOnly: "Local Only"; case .anonCloud: "Anonymous Cloud"; case .privateCloud: "Private Cloud" } }
}

public enum CloakBillingMode: String, Codable, Sendable, Equatable, Hashable {
    case wallet, apiKey = "api_key"
    public var label: String { self == .wallet ? "Wallet" : "API Key" }
}

public enum CloakTorPosture: String, Codable, Sendable, Equatable, Hashable {
    case offline, bootstrapping, connected, direct
    public var label: String { switch self { case .offline: "Tor Offline"; case .bootstrapping: "Tor Connecting"; case .connected: "Tor Active"; case .direct: "Direct" } }
}

public enum CloakWalletRailStatus: RawRepresentable, Codable, Sendable, Equatable, Hashable {
    case ready, low, notCreated, checking, error, disabled, idle, bridging, pendingAttestation, locked, notConfigured
    case unknown(String)

    private var meta: (wire: String, label: String) {
        switch self {
        case .ready: ("ready", "Ready"); case .low: ("low", "Low balance")
        case .notCreated: ("not_created", "Not set up"); case .checking: ("checking", "Checking")
        case .error: ("error", "Needs attention"); case .disabled: ("disabled", "Disabled")
        case .idle: ("idle", "Ready"); case .bridging: ("bridging", "Bridging")
        case .pendingAttestation: ("pending_attestation", "Attesting"); case .locked: ("locked", "Locked")
        case .notConfigured: ("not_configured", "Not configured")
        case .unknown(let v): (v, v.replacingOccurrences(of: "_", with: " ").capitalized)
        }
    }

    private static let byWire: [String: Self] = [
        "ready": .ready, "low": .low, "not_created": .notCreated, "checking": .checking,
        "error": .error, "disabled": .disabled, "idle": .idle, "bridging": .bridging,
        "pending_attestation": .pendingAttestation, "locked": .locked, "not_configured": .notConfigured,
    ]

    public var rawValue: String { meta.wire }
    public init(rawValue: String) { self = Self.byWire[rawValue] ?? .unknown(rawValue) }
    public var displayLabel: String { meta.label }
    public var isHealthy: Bool { self == .ready || self == .idle }
}

public protocol CloakMicroUSDRail { var totalMicroUSD: UInt64 { get } }
public extension CloakMicroUSDRail { var totalUSDC: BaseUSDC { BaseUSDC(microUnits: totalMicroUSD) } }

public struct CloakBoundlessWalletSummary: Codable, Sendable, Equatable, CloakMicroUSDRail {
    public let status: CloakWalletRailStatus
    public let chainID: Int
    public let network, asset: String
    public let depositAddress: String?
    public let walletBalanceMicroUSD, activeDepositMicroUSD, totalMicroUSD: UInt64
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus, chainID: Int = 4217, network: String = "Tempo", asset: String = "USDC.e",
        depositAddress: String?, walletBalanceMicroUSD: UInt64, activeDepositMicroUSD: UInt64, totalMicroUSD: UInt64, canRefill: Bool
    ) {
        self.status = status; self.chainID = chainID; self.network = network; self.asset = asset; self.depositAddress = depositAddress
        self.walletBalanceMicroUSD = walletBalanceMicroUSD; self.activeDepositMicroUSD = activeDepositMicroUSD
        self.totalMicroUSD = totalMicroUSD; self.canRefill = canRefill
    }
}

public struct CloakSurplusWalletSummary: Codable, Sendable, Equatable, CloakMicroUSDRail {
    public let status: CloakWalletRailStatus
    public let billingMode: CloakBillingMode
    public let chainID: Int
    public let network, asset: String
    public let depositAddress: String?
    public let walletBalanceMicroUSD, apiCreditMicroUSD, totalMicroUSD: UInt64
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus, billingMode: CloakBillingMode = .wallet, chainID: Int = 8453,
        network: String = "Base", asset: String = "USDC", depositAddress: String?,
        walletBalanceMicroUSD: UInt64, apiCreditMicroUSD: UInt64, totalMicroUSD: UInt64, canRefill: Bool
    ) {
        self.status = status; self.billingMode = billingMode; self.chainID = chainID; self.network = network; self.asset = asset
        self.depositAddress = depositAddress; self.walletBalanceMicroUSD = walletBalanceMicroUSD
        self.apiCreditMicroUSD = apiCreditMicroUSD; self.totalMicroUSD = totalMicroUSD; self.canRefill = canRefill
    }
}

public struct CloakVeniceWalletSummary: Codable, Sendable, Equatable, CloakMicroUSDRail {
    public let status: CloakWalletRailStatus
    public let billingMode: CloakBillingMode
    public let chainID: Int
    public let network, asset: String
    public let depositAddress: String?
    public let walletBalanceMicroUSD, usdCreditMicroUSD, diemCreditMicroUSD, totalMicroUSD: UInt64
    public let canRefill: Bool

    public init(
        status: CloakWalletRailStatus, billingMode: CloakBillingMode = .wallet, chainID: Int = 8453,
        network: String = "Base", asset: String = "USDC", depositAddress: String?,
        walletBalanceMicroUSD: UInt64, usdCreditMicroUSD: UInt64, diemCreditMicroUSD: UInt64, totalMicroUSD: UInt64, canRefill: Bool
    ) {
        self.status = status; self.billingMode = billingMode; self.chainID = chainID; self.network = network; self.asset = asset
        self.depositAddress = depositAddress; self.walletBalanceMicroUSD = walletBalanceMicroUSD; self.usdCreditMicroUSD = usdCreditMicroUSD
        self.diemCreditMicroUSD = diemCreditMicroUSD; self.totalMicroUSD = totalMicroUSD; self.canRefill = canRefill
    }
}

public struct CloakArcWalletSummary: Codable, Sendable, Equatable, CloakMicroUSDRail {
    public let status: CloakWalletRailStatus
    public let chainID: Int
    public let network, asset: String
    public let depositAddress: String?
    public let erc20BalanceMicroUSD, gatewayBalanceMicroUSD, totalMicroUSD: UInt64
    public let pendingCCTPBurns: Int
    public let bridgeAvailable, canRefill: Bool

    public init(
        status: CloakWalletRailStatus, chainID: Int = 5042, network: String = "Arc", asset: String = "USDC",
        depositAddress: String?, erc20BalanceMicroUSD: UInt64, gatewayBalanceMicroUSD: UInt64,
        totalMicroUSD: UInt64, pendingCCTPBurns: Int = 0, bridgeAvailable: Bool = true, canRefill: Bool = true
    ) {
        self.status = status; self.chainID = chainID; self.network = network; self.asset = asset; self.depositAddress = depositAddress
        self.erc20BalanceMicroUSD = erc20BalanceMicroUSD; self.gatewayBalanceMicroUSD = gatewayBalanceMicroUSD
        self.totalMicroUSD = totalMicroUSD; self.pendingCCTPBurns = pendingCCTPBurns
        self.bridgeAvailable = bridgeAvailable; self.canRefill = canRefill
    }
}

public struct CloakShieldedWalletSummary: Codable, Sendable, Equatable {
    public let status: CloakWalletRailStatus
    public let network: String
    public let chainID, noteCount: Int
    public let torPosture: CloakTorPosture
    public let shieldedBalanceText: String?
    public let isAvailable: Bool

    public init(
        status: CloakWalletRailStatus, network: String = "Ethereum", chainID: Int = 1,
        torPosture: CloakTorPosture = .offline, noteCount: Int = 0, shieldedBalanceText: String? = nil, isAvailable: Bool = false
    ) {
        self.status = status; self.network = network; self.chainID = chainID; self.torPosture = torPosture
        self.noteCount = noteCount; self.shieldedBalanceText = shieldedBalanceText; self.isAvailable = isAvailable
    }
}

public enum CloakRefillRail: String, Codable, Sendable, Equatable, Hashable, Identifiable {
    case surplus, venice, boundless, arc
    public var id: String { rawValue }
    public var title: String { switch self { case .surplus: "Surplus"; case .venice: "Venice"; case .boundless: "Boundless"; case .arc: "Arc Bridge" } }
    public var systemSymbol: String { switch self { case .surplus: "bolt.circle.fill"; case .venice: "sparkles.rectangle.stack.fill"; case .boundless: "network"; case .arc: "arrow.triangle.branch" } }
}

public struct CloakRefillTarget: Identifiable, Sendable, Equatable {
    public var id: String { "\(rail.rawValue)-\(depositAddress.lowercased)" }
    public let rail: CloakRefillRail
    public let title, network, asset, deviceName: String
    public let chainID: Int
    public let depositAddress: EVMAddress
    public let currentBalance: BaseUSDC
    public var supportsDirectBaseUSDCRefill: Bool { chainID == Int(BaseChain.chainID) }

    public init(rail: CloakRefillRail, title: String, network: String, asset: String, chainID: Int, depositAddress: EVMAddress, currentBalance: BaseUSDC, deviceName: String) {
        self.rail = rail; self.title = title; self.network = network; self.asset = asset; self.chainID = chainID
        self.depositAddress = depositAddress; self.currentBalance = currentBalance; self.deviceName = deviceName
    }
}

public struct CloakLocalWalletsSummary: Codable, Sendable, Equatable {
    public let version: Int
    public let generatedAt, deviceName, formattedTotalUSD: String
    public let securityProfile: CloakSecurityProfile
    public let totalSpendableMicroUSD: UInt64
    public let isLowBalance: Bool
    public let boundless: CloakBoundlessWalletSummary
    public let surplus: CloakSurplusWalletSummary
    public let venice: CloakVeniceWalletSummary
    public let arc: CloakArcWalletSummary
    public let shielded: CloakShieldedWalletSummary
    public let aztec: CloakAztecWalletSummary?

    public init(
        version: Int = 1, generatedAt: String, deviceName: String, securityProfile: CloakSecurityProfile,
        totalSpendableMicroUSD: UInt64, formattedTotalUSD: String, isLowBalance: Bool,
        boundless: CloakBoundlessWalletSummary, surplus: CloakSurplusWalletSummary,
        venice: CloakVeniceWalletSummary, arc: CloakArcWalletSummary, shielded: CloakShieldedWalletSummary,
        aztec: CloakAztecWalletSummary? = nil
    ) {
        self.version = version; self.generatedAt = generatedAt; self.deviceName = deviceName
        self.securityProfile = securityProfile; self.totalSpendableMicroUSD = totalSpendableMicroUSD
        self.formattedTotalUSD = formattedTotalUSD; self.isLowBalance = isLowBalance
        self.boundless = boundless; self.surplus = surplus; self.venice = venice; self.arc = arc
        self.shielded = shielded; self.aztec = aztec
    }

    public var totalSpendableUSDC: BaseUSDC { BaseUSDC(microUnits: totalSpendableMicroUSD) }

    public var refillTargets: [CloakRefillTarget] {
        let specs: [(CloakRefillRail, String, String, String, Int, String?, BaseUSDC, Bool)] = [
            (.surplus, "Cloak Surplus", surplus.network, surplus.asset, surplus.chainID, surplus.depositAddress, surplus.totalUSDC, surplus.canRefill),
            (.venice, "Cloak Venice", venice.network, venice.asset, venice.chainID, venice.depositAddress, venice.totalUSDC, venice.canRefill),
            (.boundless, "Cloak Boundless", boundless.network, boundless.asset, boundless.chainID, boundless.depositAddress, boundless.totalUSDC, boundless.canRefill),
            (.arc, "Cloak Arc Bridge", arc.network, arc.asset, arc.chainID, arc.depositAddress, arc.totalUSDC, arc.canRefill),
        ]
        return specs.compactMap { rail, title, net, asset, chain, raw, bal, canRefill in
            guard canRefill, let raw, let addr = EVMAddress(raw) else { return nil }
            return CloakRefillTarget(rail: rail, title: title, network: net, asset: asset, chainID: chain, depositAddress: addr, currentBalance: bal, deviceName: deviceName)
        }
    }

    public var primaryBaseRefillTarget: CloakRefillTarget? { refillTargets.first(where: \.supportsDirectBaseUSDCRefill) }

    public func validateRedaction() throws {
        let fields = [deviceName, formattedTotalUSD, boundless.depositAddress ?? "", surplus.depositAddress ?? "", venice.depositAddress ?? "", arc.depositAddress ?? "", shielded.shieldedBalanceText ?? ""]
        for field in fields {
            if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
            let lower = field.lowercased()
            if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
            }
        }
        try aztec?.validateRedaction()
    }
}

