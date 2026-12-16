import CryptoKit
import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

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

// MARK: - Remote Face ID Approvals

public enum CloakRemoteApprovalKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case arcBridge = "arc_bridge", shieldedWithdrawal = "shielded_withdrawal", spendCapOverride = "spend_cap_override", walletTransfer = "wallet_transfer"
    case railgunShielded = "railgun_shielded", privacyPoolsV2 = "privacy_pools_v2", zkapiCredential = "zkapi_credential", pqFrameTx = "pq_frame_tx"
    case taskmarketAction = "taskmarket_action"
    case agentHomeProposal = "agent_home_proposal", erc7730ClearSign = "erc7730_clear_sign", safeExecTx = "safe_exec_tx"
    case allowanceRevoke = "allowance_revoke", arkhaiDeal = "arkhai_deal", secretsBrokerLease = "secrets_broker_lease", secretTripwire = "secret_tripwire"
    case aztecZkTlsFund = "aztec_zktls_fund", aztecZkTlsClaim = "aztec_zktls_claim"
    case unknown = "unknown"

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self = CloakRemoteApprovalKind(rawValue: raw) ?? .unknown
    }

    public var label: String {
        switch self {
        case .arcBridge: "Arc Cross-Rail Bridge"
        case .shieldedWithdrawal: "Shielded Withdrawal"
        case .spendCapOverride: "Daily Cap Override"
        case .walletTransfer: "Local Wallet Transfer"
        case .railgunShielded: "RAILGUN Shielded"
        case .privacyPoolsV2: "Privacy Pools v2"
        case .zkapiCredential: "zkAPI Anon Credential"
        case .pqFrameTx: "Post-Quantum Frame"
        case .taskmarketAction: "Taskmarket Action"
        case .agentHomeProposal: "Agent Home Proposal"
        case .erc7730ClearSign: "ERC-7730 Clear-Sign"
        case .safeExecTx: "Safe v1.4.1 Execution"
        case .allowanceRevoke: "ERC-20 Allowance Revoke"
        case .arkhaiDeal: "Arkhai GPU Deal"
        case .secretsBrokerLease: "Secrets & SSH Lease"
        case .secretTripwire: "Privacy Shield Tripwire"
        case .aztecZkTlsFund: "Aztec · Revolut Deposit"
        case .aztecZkTlsClaim: "Aztec · Shielded Claim"
        case .unknown: "Desktop Approval"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .arcBridge: "arrow.triangle.branch"
        case .shieldedWithdrawal: "shield.lefthalf.filled"
        case .spendCapOverride: "gauge.with.dots.needle.67percent"
        case .walletTransfer: "arrow.up.right.circle.fill"
        case .railgunShielded: "shield.checkered"
        case .privacyPoolsV2: "drop.halffull"
        case .zkapiCredential: "key.viewfinder"
        case .pqFrameTx: "atom"
        case .taskmarketAction: "briefcase.fill"
        case .agentHomeProposal: "doc.badge.gearshape"
        case .erc7730ClearSign: "checkmark.shield.fill"
        case .safeExecTx: "lock.square.stack.fill"
        case .allowanceRevoke: "hand.raised.slash.fill"
        case .arkhaiDeal: "server.rack"
        case .secretsBrokerLease: "key.horizontal.fill"
        case .secretTripwire: "exclamationmark.shield.fill"
        case .aztecZkTlsFund: "lock.shield.fill"
        case .aztecZkTlsClaim: "checkmark.shield.fill"
        case .unknown: "checkmark.seal"
        }
    }

    public var isPrivateMoneyRail: Bool {
        switch self {
        case .shieldedWithdrawal, .railgunShielded, .privacyPoolsV2, .zkapiCredential, .pqFrameTx,
             .aztecZkTlsFund, .aztecZkTlsClaim: true
        case .arcBridge, .spendCapOverride, .walletTransfer, .taskmarketAction,
             .agentHomeProposal, .erc7730ClearSign, .safeExecTx, .allowanceRevoke,
             .arkhaiDeal, .secretsBrokerLease, .secretTripwire, .unknown: false
        }
    }

    public var isAztecZkTlsAction: Bool {
        self == .aztecZkTlsFund || self == .aztecZkTlsClaim
    }

    public var isClearSignWalletAction: Bool {
        switch self {
        case .erc7730ClearSign, .safeExecTx, .allowanceRevoke: true
        default: false
        }
    }
}

public struct CloakApprovalClearSignField: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let label: String
    public let value: String
    public var id: String { "\(label):\(value)" }
    public init(label: String, value: String) { self.label = label; self.value = value }
}

public struct CloakApprovalClearSignMetadata: Codable, Sendable, Equatable, Hashable {
    public let intentLabel: String
    public let protocolName: String?
    public let contractAddress: String?
    public let chainId: UInt64?
    public let isUnlimitedApproval: Bool
    public let isUpgradeableProxy: Bool
    public let zodiacDailyCapSummary: String?
    public let clearSignGuardHash: String?
    public let warnings: [String]
    public let fields: [CloakApprovalClearSignField]

    public init(
        intentLabel: String,
        protocolName: String? = nil,
        contractAddress: String? = nil,
        chainId: UInt64? = nil,
        isUnlimitedApproval: Bool = false,
        isUpgradeableProxy: Bool = false,
        zodiacDailyCapSummary: String? = nil,
        clearSignGuardHash: String? = nil,
        warnings: [String] = [],
        fields: [CloakApprovalClearSignField] = []
    ) {
        self.intentLabel = intentLabel; self.protocolName = protocolName; self.contractAddress = contractAddress
        self.chainId = chainId; self.isUnlimitedApproval = isUnlimitedApproval; self.isUpgradeableProxy = isUpgradeableProxy
        self.zodiacDailyCapSummary = zodiacDailyCapSummary; self.clearSignGuardHash = clearSignGuardHash
        self.warnings = warnings; self.fields = fields
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        intentLabel = try c.decodeIfPresent(String.self, forKey: .intentLabel) ?? ""
        protocolName = try c.decodeIfPresent(String.self, forKey: .protocolName)?.trimmedOrNil
        contractAddress = try c.decodeIfPresent(String.self, forKey: .contractAddress)?.trimmedOrNil
        chainId = try c.decodeIfPresent(UInt64.self, forKey: .chainId)
        isUnlimitedApproval = try c.decodeIfPresent(Bool.self, forKey: .isUnlimitedApproval) ?? false
        isUpgradeableProxy = try c.decodeIfPresent(Bool.self, forKey: .isUpgradeableProxy) ?? false
        zodiacDailyCapSummary = try c.decodeIfPresent(String.self, forKey: .zodiacDailyCapSummary)?.trimmedOrNil
        clearSignGuardHash = try c.decodeIfPresent(String.self, forKey: .clearSignGuardHash)?.trimmedOrNil
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
        fields = try c.decodeIfPresent([CloakApprovalClearSignField].self, forKey: .fields) ?? []
    }

    public var requiresExplicitRiskAck: Bool {
        isUnlimitedApproval || isUpgradeableProxy || !warnings.isEmpty
    }
}

public struct CloakApprovalAgentHomeMetadata: Codable, Sendable, Equatable, Hashable {
    public let packName: String?
    public let proposingAgent: String?
    public let targetAgent: String?
    public let proposalHash: String?
    public let fileCount: Int?
    public let excerpt: String?

    public init(
        packName: String? = nil, proposingAgent: String? = nil, targetAgent: String? = nil,
        proposalHash: String? = nil, fileCount: Int? = nil, excerpt: String? = nil
    ) {
        self.packName = packName; self.proposingAgent = proposingAgent; self.targetAgent = targetAgent
        self.proposalHash = proposalHash; self.fileCount = fileCount; self.excerpt = excerpt
    }
}

public struct CloakApprovalSecretsBrokerMetadata: Codable, Sendable, Equatable, Hashable {
    public let handleName: String
    public let operationType: String
    public let requestingAgent: String?
    public let hostOrRepo: String?
    public let commandSummary: String?
    public let sshKeyFingerprint: String?
    public let ttlSeconds: Int?

    public init(
        handleName: String, operationType: String, requestingAgent: String? = nil,
        hostOrRepo: String? = nil, commandSummary: String? = nil,
        sshKeyFingerprint: String? = nil, ttlSeconds: Int? = nil
    ) {
        self.handleName = handleName; self.operationType = operationType; self.requestingAgent = requestingAgent
        self.hostOrRepo = hostOrRepo; self.commandSummary = commandSummary
        self.sshKeyFingerprint = sshKeyFingerprint; self.ttlSeconds = ttlSeconds
    }

    public var operationLabel: String {
        switch operationType.lowercased() {
        case "op-remote", "op_remote": "1Password JIT Lookup"
        case "git-ssh-sign", "git_ssh_sign": "Git SSH Commit Sign"
        case "ssh-lease", "ssh_lease": "Host-Bound SSH Lease"
        default: operationType.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
        }
    }
}

public struct CloakApprovalTripwireMetadata: Codable, Sendable, Equatable, Hashable {
    public let secretKind: String
    public let redactedPreview: String?
    public let sourceApp: String
    public let targetEndpoint: String?
    public let ruleId: String?
    public let recommendedAction: String?

    public init(
        secretKind: String, redactedPreview: String? = nil, sourceApp: String,
        targetEndpoint: String? = nil, ruleId: String? = nil, recommendedAction: String? = "block"
    ) {
        self.secretKind = secretKind; self.redactedPreview = redactedPreview; self.sourceApp = sourceApp
        self.targetEndpoint = targetEndpoint; self.ruleId = ruleId; self.recommendedAction = recommendedAction
    }

    /// Allowing a tripped secret past Privacy Shield ALWAYS requires explicit risk acknowledgement.
    public var requiresExplicitRiskAck: Bool { true }
}

public enum CloakRemoteApprovalStatus: String, Codable, Sendable, Equatable, Hashable { case pending, approved, rejected, expired, cancelled }

public struct CloakApprovalPrivacyMetadata: Codable, Sendable, Equatable, Hashable {
    public let protocolBadge: String?
    public let aspStatus: String?
    public let aspRoot: String?
    public let proofCommitment: String?
    public let relayerFeeFormatted: String?
    public let pqScheme: String?
    public let frameNonce: UInt64?
    public let torRouted: Bool?
    public let spendGuardrailCap: String?
    public let formalModelRef: String?

    public init(
        protocolBadge: String? = nil, aspStatus: String? = nil, aspRoot: String? = nil,
        proofCommitment: String? = nil, relayerFeeFormatted: String? = nil, pqScheme: String? = nil,
        frameNonce: UInt64? = nil, torRouted: Bool? = nil, spendGuardrailCap: String? = nil,
        formalModelRef: String? = nil
    ) {
        self.protocolBadge = protocolBadge; self.aspStatus = aspStatus; self.aspRoot = aspRoot
        self.proofCommitment = proofCommitment; self.relayerFeeFormatted = relayerFeeFormatted
        self.pqScheme = pqScheme; self.frameNonce = frameNonce; self.torRouted = torRouted
        self.spendGuardrailCap = spendGuardrailCap; self.formalModelRef = formalModelRef
    }

    public var isASPPending: Bool { aspStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "pending" }
    public var isASPVerified: Bool { aspStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "verified" }
    public var shortASPRoot: String? { Self.shortenHex(aspRoot) }
    public var shortProofCommitment: String? { Self.shortenHex(proofCommitment) }

    private static func shortenHex(_ raw: String?) -> String? {
        guard let v = raw?.trimmedOrNil else { return nil }
        guard v.count > 16 else { return v }
        return "\(v.prefix(10))…\(v.suffix(6))"
    }
}

public enum CloakApprovalStage: String, CaseIterable, Codable, Sendable, Equatable {
    case claimOrFund, finalPublish, execute, configure
}

public enum CloakDeviceGrantScope: String, CaseIterable, Codable, Sendable, Equatable {
    case approvalsSign = "approvals:sign"
    case controlLockdown = "control:lockdown"
    case workMonitor = "work:monitor"
    case chatMesh = "chat:mesh"
    case guardianBackup = "guardian:backup"
}

public enum CloakRemoteCommandDeliveryState: String, CaseIterable, Codable, Sendable, Equatable {
    case queuedLocally = "queued_locally"
    case sent
    case delivered
    case acknowledged
    case executed
    case unreachablePendingConnectivity = "unreachable_pending_connectivity"
    case expired
    case rejectedEpochDrift = "rejected_epoch_drift"
}

/// Minimal-info wakeup payload carried over APNs/FCM. Structurally excludes amounts,
/// destinations, titles, prompts, and provider names; mobile pulls full details directly from Desktop.
public struct CloakMinimalPushWakeupPayload: Codable, Sendable, Equatable {
    public let type: String
    public let deviceFingerprint: String
    public let proposalId: UUID
    public let urgency: String

    public init(type: String = "cloak_proposal_pending", deviceFingerprint: String, proposalId: UUID, urgency: String = "normal") {
        self.type = type
        self.deviceFingerprint = deviceFingerprint
        self.proposalId = proposalId
        self.urgency = urgency
    }
}

/// Exact-effect RFC 8785 JCS approval binding shared 1:1 with Rust `approval_contract::ApprovalBindingV3`,
/// Go `handoff/companion.go`, and Android `CloakApprovalBindingV3`.
public struct CloakApprovalBindingV3: Codable, Sendable, Equatable {
    public let schemaVersion: UInt32
    public let approvalId: String
    public let operationKind: String
    public let stage: CloakApprovalStage
    public let destination: String
    public let artifactOrArgsSha256: String
    public let maxCostMicroUsd: UInt64
    public let currency: String
    public let expiresAtRfc3339: String
    public let policyEpoch: UInt64
    public let postureHash: String
    public let challengeNonce: String
    public let approvingPrincipalId: String
    public let approvingDeviceId: String

    public init(
        schemaVersion: UInt32 = 3,
        approvalId: String,
        operationKind: String,
        stage: CloakApprovalStage,
        destination: String,
        artifactOrArgsSha256: String,
        maxCostMicroUsd: UInt64,
        currency: String,
        expiresAtRfc3339: String,
        policyEpoch: UInt64,
        postureHash: String,
        challengeNonce: String,
        approvingPrincipalId: String,
        approvingDeviceId: String
    ) {
        self.schemaVersion = schemaVersion
        self.approvalId = approvalId.lowercased()
        self.operationKind = operationKind
        self.stage = stage
        self.destination = destination
        self.artifactOrArgsSha256 = artifactOrArgsSha256
        self.maxCostMicroUsd = maxCostMicroUsd
        self.currency = currency
        self.expiresAtRfc3339 = expiresAtRfc3339
        self.policyEpoch = policyEpoch
        self.postureHash = postureHash
        self.challengeNonce = challengeNonce
        self.approvingPrincipalId = approvingPrincipalId
        self.approvingDeviceId = approvingDeviceId
    }

    public static func isValidSHA256PrefixedDigest(_ value: String) -> Bool {
        guard value.hasPrefix("sha256:"), value.utf8.count == 71 else { return false }
        return value.utf8.dropFirst(7).allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    public func validate() throws {
        guard schemaVersion == 3 else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires schemaVersion 3.")
        }
        guard !approvalId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing approvalId.")
        }
        let opKind = operationKind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !opKind.isEmpty, opKind != CloakRemoteApprovalKind.unknown.rawValue else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a recognized operationKind.")
        }
        guard Self.isValidSHA256PrefixedDigest(artifactOrArgsSha256) else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256:<64-lowercase-hex> artifactOrArgsSha256 digest.")
        }
        guard Self.isValidSHA256PrefixedDigest(postureHash) else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256:<64-lowercase-hex> postureHash digest.")
        }
        guard !currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing currency.")
        }
        let exp = expiresAtRfc3339.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exp.isEmpty, RegentsTimestamp.parse(exp) != nil else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid RFC 3339 expiresAt timestamp.")
        }
        guard !challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing challengeNonce.")
        }
        guard !approvingDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 missing approvingDeviceId.")
        }
    }

    public func canonicalJCSData() throws -> Data {
        try validate()
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public func canonicalSHA256() throws -> String {
        let bytes = try canonicalJCSData()
        let hex = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex)"
    }
}

public struct CloakRemoteApprovalRequest: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let kind: CloakRemoteApprovalKind
    public let title, summary, formattedAmount, sourceRail, reason, deviceName, createdAt, expiresAt, challengeNonce: String
    public let amountMicroUSD: UInt64
    public let destinationRail, destinationAddress: String?
    public let status: CloakRemoteApprovalStatus
    public let privacyMetadata: CloakApprovalPrivacyMetadata?
    public let clearSignMetadata: CloakApprovalClearSignMetadata?
    public let agentHomeMetadata: CloakApprovalAgentHomeMetadata?
    public let secretsBrokerMetadata: CloakApprovalSecretsBrokerMetadata?
    public let tripwireMetadata: CloakApprovalTripwireMetadata?
    public let aztecZkTlsMetadata: CloakApprovalAztecZkTlsMetadata?
    public let schemaVersion: UInt32?
    public let stage: CloakApprovalStage?
    public let artifactOrArgsSha256: String?
    public let currency: String?
    public let policyEpoch: UInt64?
    public let postureHash: String?
    public let approvingPrincipalId: String?

    public init(
        id: UUID, kind: CloakRemoteApprovalKind, title: String, summary: String, amountMicroUSD: UInt64,
        formattedAmount: String, sourceRail: String, destinationRail: String? = nil, destinationAddress: String? = nil,
        reason: String, deviceName: String, status: CloakRemoteApprovalStatus = .pending,
        createdAt: String, expiresAt: String, challengeNonce: String,
        privacyMetadata: CloakApprovalPrivacyMetadata? = nil,
        clearSignMetadata: CloakApprovalClearSignMetadata? = nil,
        agentHomeMetadata: CloakApprovalAgentHomeMetadata? = nil,
        secretsBrokerMetadata: CloakApprovalSecretsBrokerMetadata? = nil,
        tripwireMetadata: CloakApprovalTripwireMetadata? = nil,
        aztecZkTlsMetadata: CloakApprovalAztecZkTlsMetadata? = nil,
        schemaVersion: UInt32? = nil, stage: CloakApprovalStage? = nil,
        artifactOrArgsSha256: String? = nil, currency: String? = nil,
        policyEpoch: UInt64? = nil, postureHash: String? = nil,
        approvingPrincipalId: String? = nil
    ) {
        self.id = id; self.kind = kind; self.title = title; self.summary = summary; self.amountMicroUSD = amountMicroUSD
        self.formattedAmount = formattedAmount; self.sourceRail = sourceRail; self.destinationRail = destinationRail
        self.destinationAddress = destinationAddress; self.reason = reason; self.deviceName = deviceName
        self.status = status; self.createdAt = createdAt; self.expiresAt = expiresAt; self.challengeNonce = challengeNonce
        self.privacyMetadata = privacyMetadata
        self.clearSignMetadata = clearSignMetadata
        self.agentHomeMetadata = agentHomeMetadata
        self.secretsBrokerMetadata = secretsBrokerMetadata
        self.tripwireMetadata = tripwireMetadata
        self.aztecZkTlsMetadata = aztecZkTlsMetadata
        self.schemaVersion = schemaVersion; self.stage = stage
        self.artifactOrArgsSha256 = artifactOrArgsSha256; self.currency = currency
        self.policyEpoch = policyEpoch; self.postureHash = postureHash
        self.approvingPrincipalId = approvingPrincipalId
    }

    public var amountUSDC: BaseUSDC { BaseUSDC(microUnits: amountMicroUSD) }
    public var expiresAtDate: Date? { RegentsTimestamp.parse(expiresAt) }
    public var createdAtDate: Date? { RegentsTimestamp.parse(createdAt) }
    public func isExpired(at now: Date = Date()) -> Bool { status == .expired || (expiresAtDate.map { $0 <= now } ?? true) }
    public var destinationShortDisplay: String? { destinationAddress.map { EVMAddress($0)?.shortDisplay ?? $0 } }

    private var normalizedCurrencyCode: String {
        currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? "USD"
    }

    /// Canonical display amount derived from `amountMicroUSD` when non-zero, preventing
    /// spoofed `formattedAmount` labels from contradicting the numeric amount.
    public var verifiedDisplayAmount: String {
        let code = normalizedCurrencyCode
        if amountMicroUSD > 0 {
            let numericPart = amountUSDC.formattedUSD.hasPrefix("$")
                ? String(amountUSDC.formattedUSD.dropFirst())
                : amountUSDC.formattedUSD
            if code == "EUR" {
                return "€\(numericPart) EUR"
            }
            if code == "GBP" {
                return "£\(numericPart) GBP"
            }
            let trimmed = formattedAmount.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.localizedCaseInsensitiveContains("OUSD") {
                return "\(amountUSDC.formattedUSD) OUSD"
            }
            if trimmed.localizedCaseInsensitiveContains("USDC") {
                return "\(amountUSDC.formattedUSD) USDC"
            }
            return amountUSDC.formattedUSD
        }
        let trimmed = formattedAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch code {
        case "EUR": return "€0.00 EUR"
        case "GBP": return "£0.00 GBP"
        default: return "$0.00"
        }
    }

    /// Non-nil when the server-formatted label contradicts `amountMicroUSD` or uses a mismatched/unparseable currency format.
    public var amountMismatchWarning: String? {
        guard amountMicroUSD > 0 else { return nil }
        let code = normalizedCurrencyCode
        let trimmed = formattedAmount.trimmingCharacters(in: .whitespacesAndNewlines)

        if code == "EUR" || code == "GBP" {
            let disallowedTokens: [String] = code == "EUR"
                ? ["$", "£", "USD", "USDC", "OUSD", "GBP"]
                : ["$", "€", "USD", "USDC", "OUSD", "EUR"]
            if disallowedTokens.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
                return "Reported display label (\(formattedAmount)) did not match the currency (\(code))."
            }
            let symbol = code == "EUR" ? "€" : "£"
            let rawNum = trimmed
                .replacingOccurrences(of: symbol, with: "")
                .replacingOccurrences(of: code, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalized = Self.normalizeDisplayDecimal(rawNum),
                  let parsed = BaseUSDC.parse(normalized, allowZero: true) else {
                return "Reported display label (\(formattedAmount)) could not be verified against the numeric amount (\(verifiedDisplayAmount))."
            }
            guard parsed == amountUSDC else {
                return "Reported display label (\(formattedAmount)) did not match the numeric amount (\(verifiedDisplayAmount))."
            }
            return nil
        }

        if kind.isAztecZkTlsAction,
           ["€", "£", "EUR", "GBP"].contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
            return "Reported display label (\(formattedAmount)) did not match the currency (\(code))."
        }

        let stripped = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "USDC", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "OUSD", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "USD", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized = Self.normalizeDisplayDecimal(stripped) else {
            if kind.isAztecZkTlsAction {
                return "Reported display label (\(formattedAmount)) could not be verified against the numeric amount (\(verifiedDisplayAmount))."
            }
            return nil
        }
        guard let parsed = BaseUSDC.parse(normalized, allowZero: true) else {
            if kind.isAztecZkTlsAction {
                return "Reported display label (\(formattedAmount)) could not be verified against the numeric amount (\(verifiedDisplayAmount))."
            }
            return nil
        }
        guard parsed != amountUSDC else { return nil }
        return "Reported display label (\(formattedAmount)) did not match the numeric amount (\(verifiedDisplayAmount))."
    }

    private static let strictDisplayThousandsRegex = try! NSRegularExpression(
        pattern: #"^[1-9][0-9]{0,2}(?:,[0-9]{3})+(?:\.[0-9]{1,6})?$"#
    )

    private static func normalizeDisplayDecimal(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains(",") {
            return trimmed
        }
        if !trimmed.contains(".") {
            let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2,
               !parts[0].isEmpty,
               (1...2).contains(parts[1].count),
               parts[0].utf8.allSatisfy({ (0x30...0x39).contains($0) }),
               parts[1].utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
                return "\(parts[0]).\(parts[1])"
            }
        }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard strictDisplayThousandsRegex.firstMatch(in: trimmed, options: [], range: range) != nil else {
            return nil
        }
        return trimmed.replacingOccurrences(of: ",", with: "")
    }

    /// Fail-closed mobile guardrails: blocks approving unrecognized kinds, mismatched display amounts,
    /// incomplete/malformed v3 bindings, a Privacy Pools v2 request with a pending ASP root, or a
    /// Post-Quantum Frame request flagged as non-Tor clearnet.
    public var safetyBlockReason: String? {
        if kind == .unknown {
            return "Blocked: Unrecognized desktop approval type. Update Regents Mobile before approving."
        }
        if let mismatch = amountMismatchWarning {
            return "Blocked: \(mismatch)"
        }
        if schemaVersion == 3 {
            if stage == nil {
                return "Blocked: ApprovalBindingV3 is missing a required execution stage."
            }
            if policyEpoch == nil {
                return "Blocked: ApprovalBindingV3 is missing a required PolicyEpoch."
            }
            if let digest = artifactOrArgsSha256, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(digest) {
                return "Blocked: ApprovalBindingV3 has a malformed artifactOrArgsSha256 digest."
            } else if artifactOrArgsSha256 == nil {
                return "Blocked: ApprovalBindingV3 is missing artifactOrArgsSha256."
            }
            if let posture = postureHash, !CloakApprovalBindingV3.isValidSHA256PrefixedDigest(posture) {
                return "Blocked: ApprovalBindingV3 has a malformed postureHash digest."
            } else if postureHash == nil {
                return "Blocked: ApprovalBindingV3 is missing postureHash."
            }
        }
        if kind == .privacyPoolsV2, privacyMetadata?.isASPPending == true {
            return "Blocked: Privacy Pools v2 Association Set (ASP) root is still pending verification."
        }
        if kind == .pqFrameTx, privacyMetadata?.torRouted == false {
            return "Blocked: Post-quantum Frame transactions cannot bypass Cloak's Tor circuit."
        }
        if kind.isAztecZkTlsAction {
            guard let aztecMeta = aztecZkTlsMetadata else {
                return "Blocked: Aztec + Revolut zkTLS metadata is missing from this approval request."
            }
            if let aztecBlock = aztecMeta.safetyBlockReason {
                return aztecBlock
            }
        } else if let aztecBlock = aztecZkTlsMetadata?.safetyBlockReason {
            return aztecBlock
        }
        return nil
    }

    /// Validates and constructs an exact-effect `CloakApprovalBindingV3` fail-closed without silent defaults.
    /// Must be called BEFORE prompting biometrics or signing with the hardware P-256 key.
    public func validatedApprovalBindingV3(
        approvingDeviceId: String,
        requireSafetyClear: Bool = true
    ) throws -> CloakApprovalBindingV3 {
        if requireSafetyClear, let block = safetyBlockReason {
            throw CloakCompanionValidationError.invalidPairingPayload(block)
        }
        guard schemaVersion == 3 else {
            throw CloakCompanionValidationError.invalidPairingPayload("Approval request is not schemaVersion 3.")
        }
        guard kind != .unknown else {
            throw CloakCompanionValidationError.invalidPairingPayload("Unrecognized approval kind cannot be signed under ApprovalBindingV3.")
        }
        guard let stage else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing a required stage.")
        }
        guard let policyEpoch else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing a required PolicyEpoch.")
        }
        guard let artifactDigest = artifactOrArgsSha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              CloakApprovalBindingV3.isValidSHA256PrefixedDigest(artifactDigest)
        else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256 artifactOrArgsSha256 digest.")
        }
        guard let posture = postureHash?.trimmingCharacters(in: .whitespacesAndNewlines),
              CloakApprovalBindingV3.isValidSHA256PrefixedDigest(posture)
        else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid sha256 postureHash digest.")
        }
        let cleanExpiresAt = expiresAt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanExpiresAt.isEmpty, RegentsTimestamp.parse(cleanExpiresAt) != nil else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 requires a valid RFC 3339 expiresAt timestamp.")
        }
        let cleanNonce = challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNonce.isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing challengeNonce.")
        }
        let cleanDeviceId = approvingDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDeviceId.isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("ApprovalBindingV3 is missing approvingDeviceId.")
        }
        var dest = destinationRail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let addr = destinationAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !addr.isEmpty {
            dest = dest + ":" + addr
        }
        let cleanCurrency = currency?.trimmedOrNil ?? "USD"
        let binding = CloakApprovalBindingV3(
            schemaVersion: 3,
            approvalId: id.uuidString.lowercased(),
            operationKind: kind.rawValue,
            stage: stage,
            destination: dest,
            artifactOrArgsSha256: artifactDigest,
            maxCostMicroUsd: amountMicroUSD,
            currency: cleanCurrency,
            expiresAtRfc3339: cleanExpiresAt,
            policyEpoch: policyEpoch,
            postureHash: posture,
            challengeNonce: cleanNonce,
            approvingPrincipalId: approvingPrincipalId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            approvingDeviceId: cleanDeviceId
        )
        try binding.validate()
        return binding
    }
}

public struct CloakPendingApprovalsResponse: Codable, Sendable, Equatable {
    public let approvals: [CloakRemoteApprovalRequest]
    public init(approvals: [CloakRemoteApprovalRequest]) { self.approvals = approvals }
}

public enum CloakRemoteApprovalDecision: String, Codable, Sendable, Equatable { case approved, rejected }

public struct CloakRemoteApprovalDecisionRequest: Codable, Sendable, Equatable {
    public let decision: CloakRemoteApprovalDecision
    public let challengeNonce, decidedByDevice: String
    public let biometricVerified: Bool
    public let signature, note: String?
    public let signaturePayloadVersion: Int?
    public let approvingDeviceId: String?
    public let expectedPolicyEpoch: UInt64?

    public init(
        decision: CloakRemoteApprovalDecision,
        challengeNonce: String,
        biometricVerified: Bool,
        decidedByDevice: String,
        signature: String? = nil,
        note: String? = nil,
        signaturePayloadVersion: Int? = nil,
        approvingDeviceId: String? = nil,
        expectedPolicyEpoch: UInt64? = nil
    ) throws {
        if decision == .approved && !biometricVerified { throw CloakCompanionValidationError.biometricVerificationRequired }
        guard !challengeNonce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("Missing approval challenge nonce.")
        }
        self.decision = decision; self.challengeNonce = challengeNonce; self.biometricVerified = biometricVerified
        self.decidedByDevice = decidedByDevice; self.signature = signature; self.note = note
        self.signaturePayloadVersion = signaturePayloadVersion
        self.approvingDeviceId = approvingDeviceId
        self.expectedPolicyEpoch = expectedPolicyEpoch
    }

    public static func canonicalSigningPayloadV3(binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision) throws -> Data {
        var payload = Data("v3|\(decision.rawValue)|".utf8)
        payload.append(try binding.canonicalJCSData())
        return payload
    }

    public static func signV3(binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision, using key: P256.Signing.PrivateKey) throws -> String {
        let sig = try key.signature(for: try canonicalSigningPayloadV3(binding: binding, decision: decision))
        return CloakCompanionProtocol.approvalSignaturePrefix + sig.derRepresentation.base64EncodedString()
    }

    public static func verifyV3Signature(_ signature: String?, binding: CloakApprovalBindingV3, decision: CloakRemoteApprovalDecision, publicKey: P256.Signing.PublicKey) -> Bool {
        guard var raw = signature?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        for prefix in [CloakCompanionProtocol.approvalSignaturePrefix, CloakCompanionProtocol.legacyApprovalSignaturePrefix] where raw.hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count))
            break
        }
        guard let der = Data(base64Encoded: raw),
              let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: der),
              let payload = try? canonicalSigningPayloadV3(binding: binding, decision: decision) else { return false }
        return publicKey.isValidSignature(ecdsa, for: payload)
    }

    public static func canonicalSigningPayload(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision) -> Data {
        Data("\(approvalID.uuidString.lowercased())|\(challengeNonce)|\(decision.rawValue)".utf8)
    }

    public static func sign(approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision, using key: P256.Signing.PrivateKey) throws -> String {
        let sig = try key.signature(for: canonicalSigningPayload(approvalID: approvalID, challengeNonce: challengeNonce, decision: decision))
        return CloakCompanionProtocol.approvalSignaturePrefix + sig.derRepresentation.base64EncodedString()
    }

    public static func verifySignature(_ signature: String?, approvalID: UUID, challengeNonce: String, decision: CloakRemoteApprovalDecision, publicKey: P256.Signing.PublicKey) -> Bool {
        guard var raw = signature?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        for prefix in [CloakCompanionProtocol.approvalSignaturePrefix, CloakCompanionProtocol.legacyApprovalSignaturePrefix] where raw.hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count))
            break
        }
        guard let der = Data(base64Encoded: raw),
              let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: der) else { return false }
        return publicKey.isValidSignature(ecdsa, for: canonicalSigningPayload(approvalID: approvalID, challengeNonce: challengeNonce, decision: decision))
    }
}

public struct CloakRemoteApprovalDecisionResponse: Codable, Sendable, Equatable {
    public let id: UUID
    public let status: CloakRemoteApprovalStatus
    public let decidedAt: String
    public let biometricVerified: Bool
    public let deliveryState: CloakRemoteCommandDeliveryState?
    public let policyEpoch: UInt64?

    public init(
        id: UUID,
        status: CloakRemoteApprovalStatus,
        decidedAt: String,
        biometricVerified: Bool,
        deliveryState: CloakRemoteCommandDeliveryState? = nil,
        policyEpoch: UInt64? = nil
    ) {
        self.id = id; self.status = status; self.decidedAt = decidedAt; self.biometricVerified = biometricVerified
        self.deliveryState = deliveryState; self.policyEpoch = policyEpoch
    }
}

// MARK: - `.cloakvault` Recovery Guardian

public struct CloakVaultGuardianEnvelope: Codable, Sendable, Equatable {
    public let format, kdf, saltBase64, ciphertextBase64: String
    public let version, rounds: Int

    public init(format: String = CloakCompanionProtocol.expectedVaultFormat, version: Int = 1, kdf: String = "pbkdf2-hmac-sha512", rounds: Int = 600_000, saltBase64: String, ciphertextBase64: String) {
        self.format = format; self.version = version; self.kdf = kdf; self.rounds = rounds; self.saltBase64 = saltBase64; self.ciphertextBase64 = ciphertextBase64
    }

    public func canonicalSHA256Hex() -> String { SHA256.hexDigest(of: "\(format)|\(version)|\(kdf)|\(rounds)|\(saltBase64)|\(ciphertextBase64)") }

    public func validate(expectedSHA256: String) throws {
        guard format == CloakCompanionProtocol.expectedVaultFormat else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported vault format.") }
        guard version >= 1 else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported vault version.") }
        guard kdf == CloakCompanionProtocol.expectedVaultKDF,
              rounds >= CloakCompanionProtocol.minimumVaultKDFRounds,
              rounds <= CloakCompanionProtocol.maximumVaultKDFRounds else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Weak or invalid key derivation parameters.")
        }
        guard let saltData = Data(base64Encoded: saltBase64), saltData.count == CloakCompanionProtocol.requiredVaultSaltBytes else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid KDF salt.") }
        guard let cipherData = Data(base64Encoded: ciphertextBase64), cipherData.count >= 28 else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid encrypted ciphertext.") }
        if let utf8 = String(data: cipherData, encoding: .utf8), !SecretTripwire.scan(utf8).isEmpty {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Plaintext secret material detected.")
        }
        guard canonicalSHA256Hex() == expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("SHA-256 integrity checksum mismatch.")
        }
    }
}

public enum CloakGuardianHealth: Sendable, Equatable {
    case notBackedUp, healthy(ageDays: Int), stale(ageDays: Int), corrupted(String)
    public var label: String {
        switch self {
        case .notBackedUp: "No guardian shard saved"
        case .healthy(let days): days == 0 ? "Verified today" : "Verified · \(days)d ago"
        case .stale(let days): "Refresh recommended (\(days)d old)"
        case .corrupted: "Integrity check failed"
        }
    }
    public var isHealthy: Bool { if case .healthy = self { true } else { false } }
}

public struct CloakVaultGuardianBundle: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID { bundleID }
    public let schemaVersion: Int
    public let bundleID: UUID
    public let deviceName, createdAt, envelopeSHA256: String
    public let walletKinds: [String]
    public let walletAddresses: [String: String]
    public let envelope: CloakVaultGuardianEnvelope

    public init(schemaVersion: Int = 1, bundleID: UUID, deviceName: String, createdAt: String, walletKinds: [String], walletAddresses: [String: String], envelopeSHA256: String, envelope: CloakVaultGuardianEnvelope) {
        self.schemaVersion = schemaVersion; self.bundleID = bundleID; self.deviceName = deviceName; self.createdAt = createdAt
        self.walletKinds = walletKinds; self.walletAddresses = walletAddresses; self.envelopeSHA256 = envelopeSHA256; self.envelope = envelope
    }

    public func verifyIntegrity() throws {
        guard schemaVersion >= 1 else { throw CloakCompanionValidationError.corruptedGuardianEnvelope("Unsupported guardian schema version.") }
        for (kind, address) in walletAddresses {
            guard !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, EVMAddress(address) != nil else {
                throw CloakCompanionValidationError.corruptedGuardianEnvelope("Invalid wallet address metadata.")
            }
        }
        try envelope.validate(expectedSHA256: envelopeSHA256)
    }

    public var shortChecksum: String { let l = envelopeSHA256.lowercased(); return l.count >= 16 ? "\(l.prefix(8))…\(l.suffix(8))" : l }
    public var createdAtDate: Date? { RegentsTimestamp.parse(createdAt) }

    public func health(now: Date = Date(), staleAfterDays: Int = 90) -> CloakGuardianHealth {
        do { try verifyIntegrity() } catch { return .corrupted(error.localizedDescription) }
        guard let created = createdAtDate else { return .healthy(ageDays: 0) }
        let days = max(0, Int(now.timeIntervalSince(created) / 86_400))
        return days > staleAfterDays ? .stale(ageDays: days) : .healthy(ageDays: days)
    }

    public func qrRestorePayloadString() throws -> String {
        try verifyIntegrity()
        guard let string = String(data: try RegentsJSON.encodeSortedKeys(self), encoding: .utf8) else {
            throw CloakCompanionValidationError.corruptedGuardianEnvelope("Could not encode QR payload.")
        }
        return string
    }
}

// MARK: - "Cloak on Mac" Chat Turn & Live Thread Continuity

public struct CloakChatHistoryEntry: Codable, Sendable, Equatable {
    public let role: CloakTranscript.Role
    public let text: String
    public init(role: CloakTranscript.Role, text: String) { self.role = role; self.text = text }
}

public struct CloakChatTurnRequest: Codable, Sendable, Equatable {
    public static let maxHistoryMessages = 64
    public static let maxHistoryUTF8Bytes = 16_384

    public let turnID: UUID
    public let threadID: UUID?
    public let prompt: String
    public let history: [CloakChatHistoryEntry]
    public let model: String?
    public let sharedFolderIDs: [String]
    public let maxTokens: Int

    public init(turnID: UUID = UUID(), threadID: UUID? = nil, prompt: String, history: [CloakChatHistoryEntry] = [], model: String? = nil, sharedFolderIDs: [String] = [], maxTokens: Int = 1024) {
        self.turnID = turnID; self.threadID = threadID; self.prompt = prompt; self.history = Self.truncatedHistory(history)
        self.model = model; self.sharedFolderIDs = sharedFolderIDs; self.maxTokens = min(max(maxTokens, 64), 8192)
    }

    public static func truncatedHistory(_ entries: [CloakChatHistoryEntry]) -> [CloakChatHistoryEntry] {
        guard !entries.isEmpty else { return [] }
        let tail = entries.suffix(maxHistoryMessages)
        var keptReversed: [CloakChatHistoryEntry] = []
        var usedBytes = 0
        for entry in tail.reversed() {
            let entryBytes = entry.text.utf8.count
            if usedBytes + entryBytes <= maxHistoryUTF8Bytes {
                keptReversed.append(entry)
                usedBytes += entryBytes
            } else {
                break
            }
        }
        return keptReversed.reversed()
    }

    public static func from(thread: ChatThread, prompt: String, model: String?, sharedFolderIDs: [String] = [], maxTokens: Int = 1024) -> CloakChatTurnRequest {
        let history: [CloakChatHistoryEntry] = thread.messages.compactMap { msg in
            guard !msg.wasStopped, msg.toolCalls.isEmpty, msg.walletApproval == nil,
                  let role = CloakTranscript.Role(rawValue: msg.role.rawValue), let trimmed = msg.text.trimmedOrNil else { return nil }
            return CloakChatHistoryEntry(role: role, text: trimmed)
        }
        return CloakChatTurnRequest(turnID: UUID(), threadID: thread.cloakThreadID ?? thread.id, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), history: history, model: model?.trimmedOrNil, sharedFolderIDs: sharedFolderIDs, maxTokens: maxTokens)
    }
}

public struct CloakChatTurnResponse: Codable, Sendable, Equatable {
    public let turnID, threadID: UUID
    public let answer, model, route, completedAt: String
    public let securityProfile: CloakSecurityProfile
    public let groundedFolderNames: [String]
    public let latencyMs: Int

    public init(turnID: UUID, threadID: UUID, answer: String, model: String, route: String = "cloak_mac_local", securityProfile: CloakSecurityProfile = .localOnly, groundedFolderNames: [String] = [], latencyMs: Int = 0, completedAt: String) {
        self.turnID = turnID; self.threadID = threadID; self.answer = answer; self.model = model; self.route = route
        self.securityProfile = securityProfile; self.groundedFolderNames = groundedFolderNames; self.latencyMs = latencyMs; self.completedAt = completedAt
    }
}

public struct CloakThreadHandoffState: Sendable, Equatable {
    public let isPaired, canPushActiveThread: Bool
    public let macName, latestIncomingTitle: String?
    public let activeRoute: CloakTransportRoute
    public let incomingCount: Int
    public let lastSyncedAt: Date?

    public init(isPaired: Bool, macName: String?, activeRoute: CloakTransportRoute, canPushActiveThread: Bool, incomingCount: Int, latestIncomingTitle: String? = nil, lastSyncedAt: Date? = nil) {
        self.isPaired = isPaired; self.macName = macName; self.activeRoute = activeRoute; self.canPushActiveThread = canPushActiveThread
        self.incomingCount = incomingCount; self.latestIncomingTitle = latestIncomingTitle; self.lastSyncedAt = lastSyncedAt
    }
}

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

// MARK: - POIDH Scrubbed Proof Staging & Offline Receipt Verification (Wave 2)

public enum CloakPOIDHStagePolicy {
    public static let localOnlyBlockedMessage = "POIDH draft staging to desktop is blocked while iPhone is in Local-Only mode. Export the scrubbed JPEG locally or switch Allowed Connections."
    public static let maxBase64PayloadBytes = 8_000_000

    public static func isDesktopStagingAllowed(policy: AllowedConnectionsPolicy) -> Bool {
        policy != .localOnly
    }
}

#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
/// On-device clean-room image scrubber shared by iOS POIDH capture and RegentsKit tests.
/// Bakes EXIF orientation into upright pixels via `CGImageSourceCreateThumbnailAtIndex`
/// (with `kCGImageSourceCreateThumbnailWithTransform = true`), re-renders into a fresh pixel-only
/// `CGContext`, encodes clean JPEG, and verifies GPS/EXIF/ExifAux/IPTC/MakerNote removal.
public enum CloakImageMetadataScrubber {
    public struct ScrubbedJPEGResult: @unchecked Sendable {
        public let jpegData: Data
        public let cleanImage: CGImage
        public let strippedMetadataKeys: [String]
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let sha256Digest: String
    }

    public static func scrubJPEG(
        imageData: Data,
        maxPixelSize: Int = 2048,
        compressionQuality: Double = 0.84
    ) throws -> ScrubbedJPEGResult {
        guard imageData.count <= 30_000_000 else {
            throw CloakCompanionValidationError.invalidPairingPayload("Selected image exceeds the 30 MB clean-room preflight limit.")
        }
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not decode the selected image.")
        }

        var stripped: [String] = []
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            let sensitiveKeys: [(CFString, String)] = [
                (kCGImagePropertyGPSDictionary, "GPS"),
                (kCGImagePropertyExifDictionary, "EXIF"),
                (kCGImagePropertyTIFFDictionary, "TIFF"),
                (kCGImagePropertyIPTCDictionary, "IPTC"),
                (kCGImagePropertyMakerAppleDictionary, "Apple MakerNote"),
                (kCGImagePropertyExifAuxDictionary, "EXIF Aux"),
            ]
            for (key, label) in sensitiveKeys where props[key as String] != nil {
                stripped.append(label)
            }
        }

        // Decode with EXIF orientation baked into upright pixel orientation and bounded to <= maxPixelSize.
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let orientedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not decode oriented image pixels.")
        }

        let targetW = max(1, orientedImage.width)
        let targetH = max(1, orientedImage.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not allocate clean-room image buffer.")
        }
        ctx.interpolationQuality = .high
        ctx.draw(orientedImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let cleanCGImage = ctx.makeImage() else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not render scrubbed image.")
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not initialize JPEG encoder.")
        }
        let encodeOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: compressionQuality,
        ]
        CGImageDestinationAddImage(dest, cleanCGImage, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not encode clean JPEG proof.")
        }
        let scrubbedData = outData as Data

        // Post-encode verification: output is a valid readable JPEG, zero GPS/ExifAux/IPTC/MakerNote remain,
        // and any ImageIO-synthesized EXIF dictionary contains at most benign pixel dimension/colorspace keys.
        guard let verifySrc = CGImageSourceCreateWithData(scrubbedData as CFData, nil),
              CGImageSourceCreateImageAtIndex(verifySrc, 0, nil) != nil
        else {
            throw CloakCompanionValidationError.invalidPairingPayload("Encoded scrubbed JPEG failed readability verification.")
        }
        if let verifyProps = CGImageSourceCopyPropertiesAtIndex(verifySrc, 0, nil) as? [String: Any] {
            if verifyProps[kCGImagePropertyGPSDictionary as String] != nil
                || verifyProps[kCGImagePropertyExifAuxDictionary as String] != nil
                || verifyProps[kCGImagePropertyIPTCDictionary as String] != nil
                || verifyProps[kCGImagePropertyMakerAppleDictionary as String] != nil
            {
                throw CloakCompanionValidationError.redactionViolation("GPS/ExifAux/IPTC/MakerNote metadata remained after scrub")
            }
            if let exif = verifyProps[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                let benignExifKeys: Set<String> = [
                    kCGImagePropertyExifColorSpace as String,
                    kCGImagePropertyExifPixelXDimension as String,
                    kCGImagePropertyExifPixelYDimension as String,
                ]
                if !Set(exif.keys).isSubset(of: benignExifKeys) {
                    throw CloakCompanionValidationError.redactionViolation("Sensitive EXIF tags remained after scrub")
                }
            }
        }

        let digestHex = SHA256.hash(data: scrubbedData).map { String(format: "%02x", $0) }.joined()
        return ScrubbedJPEGResult(
            jpegData: scrubbedData,
            cleanImage: cleanCGImage,
            strippedMetadataKeys: stripped,
            pixelWidth: targetW,
            pixelHeight: targetH,
            sha256Digest: "sha256:\(digestHex)"
        )
    }
}
#endif

public struct CloakPOIDHPreflightReport: Codable, Sendable, Equatable {
    public let originalByteCount: Int
    public let scrubbedByteCount: Int
    public let strippedMetadataKeys: [String]
    public let ocrLineCount: Int
    public let detectedSecretKinds: [String]
    public let sha256Digest: String

    public init(
        originalByteCount: Int, scrubbedByteCount: Int, strippedMetadataKeys: [String],
        ocrLineCount: Int, detectedSecretKinds: [String], sha256Digest: String
    ) {
        self.originalByteCount = max(0, originalByteCount)
        self.scrubbedByteCount = max(0, scrubbedByteCount)
        self.strippedMetadataKeys = strippedMetadataKeys
        self.ocrLineCount = max(0, ocrLineCount)
        self.detectedSecretKinds = detectedSecretKinds
        self.sha256Digest = sha256Digest
    }

    public var isSafeToStage: Bool {
        scrubbedByteCount > 0
            && detectedSecretKinds.isEmpty
            && CloakApprovalBindingV3.isValidSHA256PrefixedDigest(sha256Digest)
    }
}

public struct CloakPOIDHStageProofRequest: Codable, Sendable, Equatable {
    public let bountyId: String?
    public let title: String
    public let caption: String
    public let sha256Digest: String
    public let mimeType: String
    public let imageBase64: String
    public let ocrLineCount: Int
    public let strippedMetadataCount: Int

    public init(
        bountyId: String? = nil, title: String, caption: String = "",
        sha256Digest: String, mimeType: String = "image/jpeg", imageBase64: String,
        ocrLineCount: Int = 0, strippedMetadataCount: Int = 0
    ) {
        self.bountyId = bountyId?.trimmedOrNil; self.title = title; self.caption = caption
        self.sha256Digest = sha256Digest; self.mimeType = mimeType; self.imageBase64 = imageBase64
        self.ocrLineCount = max(0, ocrLineCount); self.strippedMetadataCount = max(0, strippedMetadataCount)
    }

    public func validate(preflight: CloakPOIDHPreflightReport) throws {
        guard preflight.isSafeToStage else {
            let reason = preflight.detectedSecretKinds.isEmpty
                ? "Scrubbed proof failed preflight integrity checks."
                : "Blocked: OCR detected sensitive \(preflight.detectedSecretKinds.joined(separator: ", "))."
            throw CloakCompanionValidationError.redactionViolation(reason)
        }
        guard sha256Digest == preflight.sha256Digest,
              CloakApprovalBindingV3.isValidSHA256PrefixedDigest(sha256Digest)
        else {
            throw CloakCompanionValidationError.redactionViolation("Proof SHA-256 digest mismatch.")
        }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("Proof title is required.")
        }
        guard !imageBase64.isEmpty, imageBase64.utf8.count <= CloakPOIDHStagePolicy.maxBase64PayloadBytes else {
            throw CloakCompanionValidationError.invalidPairingPayload("Scrubbed image exceeds staging size limit.")
        }
        for field in [bountyId ?? "", title, caption] {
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

public struct CloakPOIDHStageProofResponse: Codable, Sendable, Equatable {
    public let staged: Bool
    public let draftId: String?
    public let message: String?

    public init(staged: Bool, draftId: String? = nil, message: String? = nil) {
        self.staged = staged; self.draftId = draftId?.trimmedOrNil; self.message = message?.trimmedOrNil
    }
}

public struct CloakReceiptVerificationReport: Sendable, Equatable {
    public let isVerified: Bool
    public let signatureVerified: Bool
    public let digestVerified: Bool
    public let redactionClean: Bool
    public let formatLabel: String
    public let opId: String?
    public let signerKeyId: String?
    public let policyEpoch: UInt64?
    public let payloadDigest: String?
    public let enclaveSummary: String?
    public let recordedAt: String?
    public let issues: [String]
}

/// 100% offline Ed25519 + SHA-256 verifier for Cloak ExecutionReceiptRecords and CloudReceiptBundles.
public enum CloakOfflineReceiptVerifier {
    private struct Envelope: Decodable {
        let payload: RawJSONValue?
        let payloadDigest: String?
        let bundleSHA256: String?
        let signerKeyId: String?
        let publicKeyB64: String?
        let signatureB64: String?
        let enclaveProvider: String?
        let enclaveMeasurement: String?
        let opId: String?
        let policyEpoch: UInt64?
        let recordedAt: String?
    }

    private struct RawJSONValue: Codable {
        let canonicalData: Data
        let opId: String?
        let policyEpoch: UInt64?
        let recordedAt: String?
        let stringValues: [String]

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let dict = try container.decode([String: AnyCodableScalar].self)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            canonicalData = try enc.encode(dict)
            opId = dict["opId"]?.stringValue
            policyEpoch = dict["policyEpoch"]?.uint64Value
            recordedAt = dict["recordedAt"]?.stringValue
            stringValues = dict.values.flatMap(\.allStringValues)
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(String(decoding: canonicalData, as: UTF8.self))
        }
    }

    private enum AnyCodableScalar: Codable {
        case string(String), int(Int64), uint(UInt64), double(Double), bool(Bool), array([AnyCodableScalar]), object([String: AnyCodableScalar]), null

        var stringValue: String? { if case .string(let s) = self { s } else { nil } }
        var allStringValues: [String] {
            switch self {
            case .string(let s): [s]
            case .array(let arr): arr.flatMap(\.allStringValues)
            case .object(let obj): obj.values.flatMap(\.allStringValues)
            default: []
            }
        }
        var uint64Value: UInt64? {
            switch self {
            case .uint(let u): u
            case .int(let i) where i >= 0: UInt64(i)
            default: nil
            }
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let u = try? c.decode(UInt64.self) { self = .uint(u) }
            else if let i = try? c.decode(Int64.self) { self = .int(i) }
            else if let d = try? c.decode(Double.self) { self = .double(d) }
            else if let s = try? c.decode(String.self) { self = .string(s) }
            else if let a = try? c.decode([AnyCodableScalar].self) { self = .array(a) }
            else if let o = try? c.decode([String: AnyCodableScalar].self) { self = .object(o) }
            else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let b): try c.encode(b)
            case .uint(let u): try c.encode(u)
            case .int(let i): try c.encode(i)
            case .double(let d): try c.encode(d)
            case .string(let s): try c.encode(s)
            case .array(let a): try c.encode(a)
            case .object(let o): try c.encode(o)
            }
        }
    }

    public static func verify(jsonString: String) -> CloakReceiptVerificationReport {
        let trimmed = jsonString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 262_144 else {
            return CloakReceiptVerificationReport(
                isVerified: false, signatureVerified: false, digestVerified: false, redactionClean: true,
                formatLabel: "Oversized JSON", opId: nil, signerKeyId: nil, policyEpoch: nil,
                payloadDigest: nil, enclaveSummary: nil, recordedAt: nil,
                issues: ["Receipt JSON exceeds the 256 KB offline verification limit."]
            )
        }
        guard let data = trimmed.data(using: .utf8),
              let env = try? JSONDecoder().decode(Envelope.self, from: data)
        else {
            return CloakReceiptVerificationReport(
                isVerified: false, signatureVerified: false, digestVerified: false, redactionClean: true,
                formatLabel: "Invalid JSON", opId: nil, signerKeyId: nil, policyEpoch: nil,
                payloadDigest: nil, enclaveSummary: nil, recordedAt: nil,
                issues: ["Could not parse JSON receipt or CloudReceiptBundle."]
            )
        }

        var issues: [String] = []
        let isCloudBundle = env.bundleSHA256 != nil || env.enclaveProvider != nil
        let formatLabel = isCloudBundle ? "CloudReceiptBundle · TEE + Ed25519" : "Cloak ExecutionReceipt · Ed25519"

        // 1. Redaction scan on visible receipt strings
        var scanStrings: [String] = [env.opId ?? "", env.signerKeyId ?? "", env.enclaveProvider ?? "", env.enclaveMeasurement ?? ""]
        if let p = env.payload { scanStrings.append(contentsOf: p.stringValues) }
        var redactionClean = true
        for field in scanStrings {
            if let leak = SecretTripwire.scan(field).first {
                redactionClean = false
                issues.append("Redaction violation: detected \(leak.kind) inside receipt.")
            }
        }

        // 2. Digest verification against canonical JCS payload
        let claimedDigest = (env.payloadDigest ?? env.bundleSHA256)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var digestVerified = false
        var computedDigest: String?
        if let payload = env.payload {
            let hex = SHA256.hash(data: payload.canonicalData).map { String(format: "%02x", $0) }.joined()
            computedDigest = "sha256:\(hex)"
            if let claimedDigest {
                let normalizedClaimed = claimedDigest.hasPrefix("sha256:") ? claimedDigest : "sha256:\(claimedDigest)"
                if normalizedClaimed == computedDigest {
                    digestVerified = true
                } else {
                    issues.append("SHA-256 payload digest mismatch (payload was modified).")
                }
            } else {
                issues.append("Receipt is missing payloadDigest / bundleSHA256.")
            }
        } else {
            issues.append("Receipt is missing canonical payload object.")
        }

        // 3. Ed25519 signature verification over canonical payload bytes or digest bytes
        var signatureVerified = false
        if let pubB64 = env.publicKeyB64?.trimmedOrNil,
           let sigB64 = env.signatureB64?.trimmedOrNil,
           let pubBytes = Data(base64Encoded: pubB64),
           let sigBytes = Data(base64Encoded: sigB64),
           let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubBytes)
        {
            if let payload = env.payload, pubKey.isValidSignature(sigBytes, for: payload.canonicalData) {
                signatureVerified = true
            } else if let computedDigest, pubKey.isValidSignature(sigBytes, for: Data(computedDigest.utf8)) {
                signatureVerified = true
            } else {
                issues.append("Ed25519 signature does not match publicKey and payload.")
            }
        } else {
            issues.append("Missing or malformed Ed25519 publicKeyB64 / signatureB64.")
        }

        let enclaveSummary: String? = {
            let parts = [env.enclaveProvider?.trimmedOrNil, env.enclaveMeasurement?.trimmedOrNil.map { String($0.prefix(16)) }].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        return CloakReceiptVerificationReport(
            isVerified: signatureVerified && digestVerified && redactionClean && issues.isEmpty,
            signatureVerified: signatureVerified,
            digestVerified: digestVerified,
            redactionClean: redactionClean,
            formatLabel: formatLabel,
            opId: env.payload?.opId ?? env.opId?.trimmedOrNil,
            signerKeyId: env.signerKeyId?.trimmedOrNil,
            policyEpoch: env.payload?.policyEpoch ?? env.policyEpoch,
            payloadDigest: computedDigest ?? claimedDigest,
            enclaveSummary: enclaveSummary,
            recordedAt: env.payload?.recordedAt ?? env.recordedAt?.trimmedOrNil,
            issues: issues
        )
    }

    public static func sampleSignedReceiptJSON() -> String {
        let key = Curve25519.Signing.PrivateKey()
        let payloadDict: [String: String] = [
            "opId": "agent_home.handoff.commit",
            "postureHash": "sha256:8f4d2e91c6a07b35d2f1e0c9b8a7654321fedcba9876543210abcdef12345678",
            "recordedAt": "2026-12-14T18:30:00Z",
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payloadData = (try? enc.encode(payloadDict)) ?? Data()
        let digest = "sha256:" + SHA256.hash(data: payloadData).map { String(format: "%02x", $0) }.joined()
        let sig = (try? key.signature(for: payloadData))?.base64EncodedString() ?? ""
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let payloadStr = String(decoding: payloadData, as: UTF8.self)
        return """
        {
          "payload": \(payloadStr),
          "payloadDigest": "\(digest)",
          "policyEpoch": 7,
          "signerKeyId": "cloak-local-ed25519-01",
          "publicKeyB64": "\(pub)",
          "signatureB64": "\(sig)"
        }
        """
    }
}

public struct CloakDesktopAllowancesResponse: Codable, Sendable, Equatable {
    public let routedViaTor: Bool
    public let network: String?
    public let chainId: UInt64?
    public let allowances: [CloakDesktopAllowanceEntry]

    public init(routedViaTor: Bool = true, network: String? = nil, chainId: UInt64? = nil, allowances: [CloakDesktopAllowanceEntry] = []) {
        self.routedViaTor = routedViaTor; self.network = network; self.chainId = chainId; self.allowances = allowances
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        routedViaTor = try c.decodeIfPresent(Bool.self, forKey: .routedViaTor) ?? true
        network = try c.decodeIfPresent(String.self, forKey: .network)?.trimmedOrNil
        chainId = try c.decodeIfPresent(UInt64.self, forKey: .chainId)
        allowances = try c.decodeIfPresent([CloakDesktopAllowanceEntry].self, forKey: .allowances) ?? []
    }

    public var unlimitedCount: Int { allowances.filter(\.isUnlimited).count }

    public func validateRedaction() throws {
        for a in allowances {
            for field in [a.token, a.tokenSymbol, a.spender, a.spenderLabel, a.allowanceFormatted] {
                if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
                let lower = field.lowercased()
                if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                    throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
                }
            }
        }
    }
}

public struct CloakLANEmbeddingsRequest: Codable, Sendable, Equatable {
    public let input: [String]
    public init(input: [String]) { self.input = input }
}

public struct CloakLANEmbeddingVector: Codable, Sendable, Equatable {
    public let index: Int
    public let embedding: [Double]
    public init(index: Int, embedding: [Double]) { self.index = index; self.embedding = embedding }
}

public struct CloakLANEmbeddingsResponse: Codable, Sendable, Equatable {
    public let data: [CloakLANEmbeddingVector]
    public let model: String?
    public init(data: [CloakLANEmbeddingVector], model: String? = nil) { self.data = data; self.model = model }
}

public struct CloakSystemOneDecisionRequest: Codable, Sendable, Equatable {
    public let prompt: String
    public init(prompt: String) { self.prompt = prompt }
}

public struct CloakSystemOneDecisionResponse: Codable, Sendable, Equatable {
    public let route: String?
    public let confidence: Double?
    public let reason: String?
    public init(route: String? = nil, confidence: Double? = nil, reason: String? = nil) {
        self.route = route; self.confidence = confidence; self.reason = reason
    }
}

public struct CloakControlAppsRequest: Codable, Sendable, Equatable {
    public let paused: Bool
    public init(paused: Bool) { self.paused = paused }
}

public struct CloakControlEarnRequest: Codable, Sendable, Equatable {
    public let provider, action: String
    public init(provider: String, action: String) { self.provider = provider; self.action = action }
}

public struct CloakControlTaskmarketRequest: Codable, Sendable, Equatable {
    public let action: String?
    public let autoAccept: Bool?
    public init(action: String? = nil, autoAccept: Bool? = nil) { self.action = action; self.autoAccept = autoAccept }
}

public struct CloakControlTaskmarketTaskActionRequest: Codable, Sendable, Equatable {
    public let action: String
    public init(action: String) { self.action = action }
}

public struct CloakTaskmarketTasksPage: Codable, Sendable, Equatable {
    public let tasks: [CloakTaskmarketTask]
    public let nextCursor: String?
    public init(tasks: [CloakTaskmarketTask], nextCursor: String? = nil) { self.tasks = tasks; self.nextCursor = nextCursor }

    public func validateRedaction() throws {
        for t in tasks {
            if let txHash = t.txHash?.trimmedOrNil, !CloakRemoteControlStatus.isValidTransactionHash(txHash) {
                throw CloakCompanionValidationError.redactionViolation("Malformed transaction hash")
            }
            for field in [t.title, t.requester, t.formattedRewardUSD ?? "", t.detail ?? "", t.pendingApprovalId ?? "", t.opKind ?? ""] {
                if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
                let lower = field.lowercased()
                if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                    throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
                }
            }
        }
    }
}

public struct CloakControlSecurityProfileRequest: Codable, Sendable, Equatable {
    public let securityProfile: String
    public init(securityProfile: String) { self.securityProfile = securityProfile }
}

// MARK: - Cloak Mesh Remote Models (`GET /v1/models`) & SSE Streaming (`POST /v1/chat/stream`)

private enum CloakMeshRedactionGuard {
    static func validateSafeText(_ value: String, fieldName: String? = nil) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        let lower = value.lowercased()
        if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("\\users\\") || lower.contains("file://") || lower.contains("..") {
            throw CloakCompanionValidationError.redactionViolation(fieldName ?? "Local filesystem path")
        }
    }

    static func isLowerHex(_ value: String, expectedCount: Int) -> Bool {
        guard value.utf8.count == expectedCount else { return false }
        return value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func validateMirrorHost(_ host: String) throws {
        guard !host.isEmpty else { return }
        try validateSafeText(host, fieldName: "Invalid mirror host")
        let forbidden: [Character] = [":", "@", "/", "?", "#", "\\"]
        if host.contains(where: { $0.isWhitespace || forbidden.contains($0) }) ||
            host.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw CloakCompanionValidationError.redactionViolation("Invalid mirror host")
        }
    }

    static func validateRelativePath(_ value: String, fieldName: String) throws {
        guard !value.isEmpty else { return }
        try validateSafeText(value, fieldName: fieldName)
        if value.hasPrefix("/") || value.hasPrefix("\\") || value.hasPrefix("~") ||
            value.contains("\\") || value.contains(":") ||
            value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw CloakCompanionValidationError.redactionViolation(fieldName)
        }
    }

    static func validateRevisionHex(_ value: String, fieldName: String) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        guard isLowerHex(value, expectedCount: 40) else {
            throw CloakCompanionValidationError.redactionViolation(fieldName)
        }
    }

    static func validateArtifactID(_ value: String) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        guard value.hasPrefix("sha256:"), isLowerHex(String(value.dropFirst(7)), expectedCount: 64) else {
            throw CloakCompanionValidationError.redactionViolation("Invalid artifactId digest")
        }
    }

    static func validateInfohashV2(_ value: String) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        guard isLowerHex(value, expectedCount: 64) else {
            throw CloakCompanionValidationError.redactionViolation("Invalid infohashV2 digest")
        }
    }
}

/// Desktop-verified provenance for OpenFace v0.3.7 / ModelTorrent / HF models.
/// Always computed locally by paired Cloak Desktop; never trusted from an unverified mirror.
public struct CloakOpenFaceProvenance: Codable, Sendable, Equatable, Hashable {
    public enum TrustState: String, Codable, Sendable, Equatable, Hashable {
        case verifiedWitness = "verified_witness"
        case publisherSigned = "publisher_signed"
        case regentsCurated = "regents_curated"
        case validUnapprovedSigner = "valid_unapproved_signer"
        case customMirror = "custom_mirror"
        case unsigned = "unsigned"
        case unknown = "unknown"

        public init(from decoder: any Decoder) throws {
            let single = try decoder.singleValueContainer()
            let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = TrustState(rawValue: raw) ?? .unknown
        }

        public var isVerifiedTrust: Bool {
            switch self {
            case .verifiedWitness, .publisherSigned, .regentsCurated: true
            case .validUnapprovedSigner, .customMirror, .unsigned, .unknown: false
            }
        }

        public var displayLabel: String {
            switch self {
            case .verifiedWitness: "OpenFace Verified"
            case .publisherSigned: "Publisher Signed"
            case .regentsCurated: "Curated"
            case .validUnapprovedSigner: "Unapproved · HTTPS"
            case .customMirror: "Custom Mirror"
            case .unsigned: "Unsigned"
            case .unknown: "Unverified"
            }
        }
    }

    public let mirrorHost: String
    public let repoId: String
    public let revision: String
    public let trustState: TrustState
    public let verifiedWitnessCount: Int
    public let validSignatureCount: Int
    public let signatureVersion: String
    public let transport: String
    public let swarmHealth: String?
    public let seedCount: Int?
    public let securityAuditStatus: String?
    public let licenseSpdx: String?
    public let sharingState: String?
    public let artifactId: String?
    public let infohashV2: String?

    public init(
        mirrorHost: String,
        repoId: String,
        revision: String,
        trustState: TrustState = .unknown,
        verifiedWitnessCount: Int = 0,
        validSignatureCount: Int = 0,
        signatureVersion: String = "v2",
        transport: String = "https",
        swarmHealth: String? = nil,
        seedCount: Int? = nil,
        securityAuditStatus: String? = nil,
        licenseSpdx: String? = nil,
        sharingState: String? = nil,
        artifactId: String? = nil,
        infohashV2: String? = nil
    ) {
        self.mirrorHost = mirrorHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.repoId = repoId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.revision = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trustState = trustState
        self.verifiedWitnessCount = max(0, verifiedWitnessCount)
        self.validSignatureCount = max(0, validSignatureCount)
        self.signatureVersion = signatureVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport.trimmingCharacters(in: .whitespacesAndNewlines)
        self.swarmHealth = swarmHealth?.trimmedOrNil
        self.seedCount = seedCount.map { max(0, $0) }
        self.securityAuditStatus = securityAuditStatus?.trimmedOrNil
        self.licenseSpdx = licenseSpdx?.trimmedOrNil
        self.sharingState = sharingState?.trimmedOrNil
        self.artifactId = artifactId?.trimmedOrNil
        self.infohashV2 = infohashV2?.trimmedOrNil
    }

    enum CodingKeys: String, CodingKey {
        case mirrorHost, mirror_host
        case repoId, repo_id
        case revision
        case trustState, trust_state
        case verifiedWitnessCount, verified_witness_count
        case validSignatureCount, valid_signature_count
        case signatureVersion, signature_version
        case transport
        case swarmHealth, swarm_health
        case seedCount, seed_count
        case securityAuditStatus, security_audit_status
        case licenseSpdx, license_spdx
        case sharingState, sharing_state
        case artifactId, artifact_id
        case infohashV2, infohash_v2
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mirrorHost = (try c.decodeIfPresent(String.self, forKey: .mirrorHost) ?? c.decodeIfPresent(String.self, forKey: .mirror_host) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        repoId = (try c.decodeIfPresent(String.self, forKey: .repoId) ?? c.decodeIfPresent(String.self, forKey: .repo_id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        revision = (try c.decodeIfPresent(String.self, forKey: .revision) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        trustState = try c.decodeIfPresent(TrustState.self, forKey: .trustState) ?? c.decodeIfPresent(TrustState.self, forKey: .trust_state) ?? .unknown
        verifiedWitnessCount = max(0, try c.decodeIfPresent(Int.self, forKey: .verifiedWitnessCount) ?? c.decodeIfPresent(Int.self, forKey: .verified_witness_count) ?? 0)
        validSignatureCount = max(0, try c.decodeIfPresent(Int.self, forKey: .validSignatureCount) ?? c.decodeIfPresent(Int.self, forKey: .valid_signature_count) ?? 0)
        signatureVersion = (try c.decodeIfPresent(String.self, forKey: .signatureVersion) ?? c.decodeIfPresent(String.self, forKey: .signature_version) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        transport = (try c.decodeIfPresent(String.self, forKey: .transport) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        swarmHealth = (try c.decodeIfPresent(String.self, forKey: .swarmHealth) ?? c.decodeIfPresent(String.self, forKey: .swarm_health))?.trimmedOrNil
        let rawSeedCount = try c.decodeIfPresent(Int.self, forKey: .seedCount) ?? c.decodeIfPresent(Int.self, forKey: .seed_count)
        seedCount = rawSeedCount.map { max(0, $0) }
        securityAuditStatus = (try c.decodeIfPresent(String.self, forKey: .securityAuditStatus) ?? c.decodeIfPresent(String.self, forKey: .security_audit_status))?.trimmedOrNil
        licenseSpdx = (try c.decodeIfPresent(String.self, forKey: .licenseSpdx) ?? c.decodeIfPresent(String.self, forKey: .license_spdx))?.trimmedOrNil
        sharingState = (try c.decodeIfPresent(String.self, forKey: .sharingState) ?? c.decodeIfPresent(String.self, forKey: .sharing_state))?.trimmedOrNil
        artifactId = (try c.decodeIfPresent(String.self, forKey: .artifactId) ?? c.decodeIfPresent(String.self, forKey: .artifact_id))?.trimmedOrNil
        infohashV2 = (try c.decodeIfPresent(String.self, forKey: .infohashV2) ?? c.decodeIfPresent(String.self, forKey: .infohash_v2))?.trimmedOrNil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mirrorHost, forKey: .mirrorHost)
        try c.encode(repoId, forKey: .repoId)
        try c.encode(revision, forKey: .revision)
        try c.encode(trustState, forKey: .trustState)
        try c.encode(verifiedWitnessCount, forKey: .verifiedWitnessCount)
        try c.encode(validSignatureCount, forKey: .validSignatureCount)
        try c.encode(signatureVersion, forKey: .signatureVersion)
        try c.encode(transport, forKey: .transport)
        try c.encodeIfPresent(swarmHealth, forKey: .swarmHealth)
        try c.encodeIfPresent(seedCount, forKey: .seedCount)
        try c.encodeIfPresent(securityAuditStatus, forKey: .securityAuditStatus)
        try c.encodeIfPresent(licenseSpdx, forKey: .licenseSpdx)
        try c.encodeIfPresent(sharingState, forKey: .sharingState)
        try c.encodeIfPresent(artifactId, forKey: .artifactId)
        try c.encodeIfPresent(infohashV2, forKey: .infohashV2)
    }

    public var isSecurityCaution: Bool {
        guard let status = securityAuditStatus?.lowercased(), !status.isEmpty else { return false }
        return status != "safe"
    }

    public var securityCautionBadgeLabel: String? {
        guard let status = securityAuditStatus?.lowercased(), !status.isEmpty, status != "safe" else { return nil }
        switch status {
        case "caution_pickle": return "Caution: Pickle"
        case "caution_python_code": return "Caution: Python"
        case "caution_pickle_and_code": return "Caution: Pickle + Code"
        default: return "Caution: Audit"
        }
    }

    public func validateRedaction() throws {
        try CloakMeshRedactionGuard.validateMirrorHost(mirrorHost)
        try CloakMeshRedactionGuard.validateRelativePath(repoId, fieldName: "Invalid repository identifier")
        try CloakMeshRedactionGuard.validateRevisionHex(revision, fieldName: "Invalid revision SHA")
        if let artifactId { try CloakMeshRedactionGuard.validateArtifactID(artifactId) }
        if let infohashV2 { try CloakMeshRedactionGuard.validateInfohashV2(infohashV2) }
        for field in [signatureVersion, transport, swarmHealth ?? "", securityAuditStatus ?? "", licenseSpdx ?? "", sharingState ?? ""] {
            try CloakMeshRedactionGuard.validateSafeText(field)
        }
    }
}

/// Hardware-fit assessment scoped strictly to the paired desktop's RAM/VRAM (never iPhone RAM).
public struct CloakDesktopHardwareFit: Codable, Sendable, Equatable, Hashable {
    public enum Status: String, Codable, Sendable, Equatable, Hashable {
        case optimal, fits, tight, tooLarge = "too_large", unknown

        public init(from decoder: any Decoder) throws {
            let single = try decoder.singleValueContainer()
            let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = Status(rawValue: raw) ?? .unknown
        }

        public var displayLabel: String {
            switch self {
            case .optimal: "Optimal"
            case .fits: "Fits"
            case .tight: "Tight"
            case .tooLarge: "Too large"
            case .unknown: "Unknown"
            }
        }
    }

    public let status: Status
    public let recommendedQuant: String?
    public let estimatedMemoryBytes: Int64?
    public let desktopHardwareLabel: String?
    public let selectiveQuantInclude: String?

    public init(
        status: Status = .unknown,
        recommendedQuant: String? = nil,
        estimatedMemoryBytes: Int64? = nil,
        desktopHardwareLabel: String? = nil,
        selectiveQuantInclude: String? = nil
    ) {
        self.status = status
        self.recommendedQuant = recommendedQuant?.trimmedOrNil
        self.estimatedMemoryBytes = estimatedMemoryBytes.map { max(0, $0) }
        self.desktopHardwareLabel = desktopHardwareLabel?.trimmedOrNil
        self.selectiveQuantInclude = selectiveQuantInclude?.trimmedOrNil
    }

    enum CodingKeys: String, CodingKey {
        case status
        case recommendedQuant, recommended_quant
        case estimatedMemoryBytes, estimated_memory_bytes
        case desktopHardwareLabel, desktop_hardware_label
        case selectiveQuantInclude, selective_quant_include
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .unknown
        recommendedQuant = (try c.decodeIfPresent(String.self, forKey: .recommendedQuant) ?? c.decodeIfPresent(String.self, forKey: .recommended_quant))?.trimmedOrNil
        let rawBytes = try c.decodeIfPresent(Int64.self, forKey: .estimatedMemoryBytes) ?? c.decodeIfPresent(Int64.self, forKey: .estimated_memory_bytes)
        estimatedMemoryBytes = rawBytes.map { max(0, $0) }
        desktopHardwareLabel = (try c.decodeIfPresent(String.self, forKey: .desktopHardwareLabel) ?? c.decodeIfPresent(String.self, forKey: .desktop_hardware_label))?.trimmedOrNil
        selectiveQuantInclude = (try c.decodeIfPresent(String.self, forKey: .selectiveQuantInclude) ?? c.decodeIfPresent(String.self, forKey: .selective_quant_include))?.trimmedOrNil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(recommendedQuant, forKey: .recommendedQuant)
        try c.encodeIfPresent(estimatedMemoryBytes, forKey: .estimatedMemoryBytes)
        try c.encodeIfPresent(desktopHardwareLabel, forKey: .desktopHardwareLabel)
        try c.encodeIfPresent(selectiveQuantInclude, forKey: .selectiveQuantInclude)
    }

    public func validateRedaction() throws {
        if let recommendedQuant { try CloakMeshRedactionGuard.validateSafeText(recommendedQuant) }
        if let desktopHardwareLabel { try CloakMeshRedactionGuard.validateSafeText(desktopHardwareLabel) }
        if let selectiveQuantInclude { try CloakMeshRedactionGuard.validateRelativePath(selectiveQuantInclude, fieldName: "Invalid selectiveQuantInclude path") }
    }
}

/// Primary badge presentation for a paired Cloak Desktop model, enforcing safety-first precedence.
public struct CloakMeshModelBadge: Sendable, Equatable, Hashable {
    public enum Tone: String, Sendable, Equatable, Hashable {
        case warning, success, muted, accent
    }

    public let priority: Int
    public let symbol: String?
    public let label: String
    public let tone: Tone

    public init(priority: Int, symbol: String?, label: String, tone: Tone) {
        self.priority = priority
        self.symbol = symbol
        self.label = label
        self.tone = tone
    }
}

public struct CloakMeshModel: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let family: String
    public let sizeBytes: Int64
    public let loaded: Bool
    public let pinned: Bool
    public let capabilities: [String]
    public let quant: String?
    public let contextWindow: Int?
    public let commitSha: String?
    public let verifiedChecks: [String]
    public let measuredTokPerSec: Double?
    public let sourceKind: String?
    public let openface: CloakOpenFaceProvenance?
    public let hardwareFit: CloakDesktopHardwareFit?

    public init(
        id: String,
        name: String,
        family: String = "",
        sizeBytes: Int64 = 0,
        loaded: Bool = false,
        pinned: Bool = false,
        capabilities: [String] = [],
        quant: String? = nil,
        contextWindow: Int? = nil,
        commitSha: String? = nil,
        verifiedChecks: [String] = [],
        measuredTokPerSec: Double? = nil,
        sourceKind: String? = nil,
        openface: CloakOpenFaceProvenance? = nil,
        hardwareFit: CloakDesktopHardwareFit? = nil
    ) {
        self.id = id
        self.name = name
        self.family = family
        self.sizeBytes = max(0, sizeBytes)
        self.loaded = loaded
        self.pinned = pinned
        self.capabilities = capabilities
        self.quant = quant?.trimmedOrNil
        self.contextWindow = contextWindow.flatMap { $0 > 0 ? $0 : nil }
        self.commitSha = commitSha?.trimmedOrNil
        self.verifiedChecks = verifiedChecks
        self.measuredTokPerSec = measuredTokPerSec.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.sourceKind = sourceKind?.trimmedOrNil
        self.openface = openface
        self.hardwareFit = hardwareFit
    }

    enum CodingKeys: String, CodingKey {
        case id, name, family, sizeBytes, size_bytes, loaded, pinned, capabilities, quant
        case contextWindow, context_window
        case commitSha, commit_sha
        case verifiedChecks, verified_checks
        case measuredTokPerSec, measured_tok_per_sec
        case sourceKind, source_kind
        case openface
        case hardwareFit, hardware_fit
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)?.trimmedOrNil ?? id
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? ""
        sizeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? c.decodeIfPresent(Int64.self, forKey: .size_bytes) ?? 0)
        loaded = try c.decodeIfPresent(Bool.self, forKey: .loaded) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        quant = try c.decodeIfPresent(String.self, forKey: .quant)?.trimmedOrNil
        let rawContext = try c.decodeIfPresent(Int.self, forKey: .contextWindow) ?? c.decodeIfPresent(Int.self, forKey: .context_window)
        contextWindow = rawContext.flatMap { $0 > 0 ? $0 : nil }
        commitSha = (try c.decodeIfPresent(String.self, forKey: .commitSha) ?? c.decodeIfPresent(String.self, forKey: .commit_sha))?.trimmedOrNil
        verifiedChecks = try c.decodeIfPresent([String].self, forKey: .verifiedChecks) ?? c.decodeIfPresent([String].self, forKey: .verified_checks) ?? []
        let rawTokPerSec = try c.decodeIfPresent(Double.self, forKey: .measuredTokPerSec) ?? c.decodeIfPresent(Double.self, forKey: .measured_tok_per_sec)
        measuredTokPerSec = rawTokPerSec.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        sourceKind = (try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? c.decodeIfPresent(String.self, forKey: .source_kind))?.trimmedOrNil
        openface = try c.decodeIfPresent(CloakOpenFaceProvenance.self, forKey: .openface)
        hardwareFit = try c.decodeIfPresent(CloakDesktopHardwareFit.self, forKey: .hardwareFit) ?? c.decodeIfPresent(CloakDesktopHardwareFit.self, forKey: .hardware_fit)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(family, forKey: .family)
        try c.encode(sizeBytes, forKey: .sizeBytes)
        try c.encode(loaded, forKey: .loaded)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(capabilities, forKey: .capabilities)
        try c.encodeIfPresent(quant, forKey: .quant)
        try c.encodeIfPresent(contextWindow, forKey: .contextWindow)
        try c.encodeIfPresent(commitSha, forKey: .commitSha)
        if !verifiedChecks.isEmpty { try c.encode(verifiedChecks, forKey: .verifiedChecks) }
        try c.encodeIfPresent(measuredTokPerSec, forKey: .measuredTokPerSec)
        try c.encodeIfPresent(sourceKind, forKey: .sourceKind)
        try c.encodeIfPresent(openface, forKey: .openface)
        try c.encodeIfPresent(hardwareFit, forKey: .hardwareFit)
    }

    public var primaryBadge: CloakMeshModelBadge {
        if let cautionLabel = openface?.securityCautionBadgeLabel {
            return CloakMeshModelBadge(priority: 1, symbol: "exclamationmark.triangle.fill", label: cautionLabel, tone: .warning)
        }
        if openface?.trustState == .validUnapprovedSigner {
            return CloakMeshModelBadge(priority: 2, symbol: "exclamationmark.shield", label: "Unapproved · HTTPS", tone: .warning)
        }
        if loaded {
            return CloakMeshModelBadge(priority: 3, symbol: "checkmark.circle.fill", label: "Loaded", tone: .success)
        }
        if let trust = openface?.trustState, trust.isVerifiedTrust {
            return CloakMeshModelBadge(priority: 4, symbol: "checkmark.seal.fill", label: trust.displayLabel, tone: .success)
        }
        if openface?.trustState == .customMirror {
            return CloakMeshModelBadge(priority: 5, symbol: "globe", label: "Custom Mirror", tone: .muted)
        }
        let fallback = family.trimmedOrNil ?? "Mesh"
        return CloakMeshModelBadge(priority: 6, symbol: nil, label: fallback, tone: .accent)
    }

    public func metadataParts(formattedSize: String? = nil, desktopShortLabel: String? = nil) -> [String] {
        var parts: [String] = []
        let badge = primaryBadge
        if loaded, badge.priority <= 2 {
            parts.append("Loaded")
        } else if badge.priority == 3, let of = openface, of.trustState.isVerifiedTrust {
            let prefix = of.signatureVersion.lowercased() == "v2" ? "OpenFace v2" : "OpenFace"
            parts.append(prefix)
        }
        if let quant = quant ?? hardwareFit?.recommendedQuant {
            parts.append(quant)
        }
        if let formattedSize = formattedSize?.trimmedOrNil {
            parts.append(formattedSize)
        }
        if let tps = measuredTokPerSec {
            parts.append(String(format: "%.1f tok/s", tps))
        }
        if let ctx = contextWindow {
            parts.append(ctx >= 1024 ? "\(ctx / 1024)K ctx" : "\(ctx) ctx")
        }
        if let fit = hardwareFit, fit.status != .unknown {
            let target = desktopShortLabel?.trimmedOrNil ?? "Desktop"
            let ramSuffix: String = {
                guard let hw = fit.desktopHardwareLabel else { return "" }
                if let range = hw.range(of: #"\b\d+(?:\.\d+)?\s*(?:GB|TB)\b"#, options: .regularExpression) {
                    return " (\(hw[range]))"
                }
                return ""
            }()
            switch fit.status {
            case .optimal, .fits: parts.append("Fits \(target)\(ramSuffix)")
            case .tight: parts.append("Tight on \(target)\(ramSuffix)")
            case .tooLarge: parts.append("Too large for \(target)\(ramSuffix)")
            case .unknown: break
            }
        }
        if openface?.sharingState?.lowercased() == "active" {
            parts.append("Seeding")
        }
        if openface?.swarmHealth?.lowercased() == "endangered" {
            if let seeds = openface?.seedCount {
                parts.append("Endangered (\(seeds) \(seeds == 1 ? "seed" : "seeds"))")
            } else {
                parts.append("Endangered")
            }
        }
        if openface == nil && hardwareFit == nil && measuredTokPerSec == nil && contextWindow == nil && !capabilities.isEmpty {
            parts.append(capabilities.prefix(3).joined(separator: " · "))
        }
        return parts
    }

    public func metadataSummary(formattedSize: String? = nil, desktopShortLabel: String? = nil) -> String {
        let parts = metadataParts(formattedSize: formattedSize, desktopShortLabel: desktopShortLabel)
        return parts.isEmpty ? id : parts.joined(separator: " · ")
    }

    public func validateRedaction() throws {
        for field in [id, name, family, quant ?? "", sourceKind ?? ""] + capabilities + verifiedChecks {
            try CloakMeshRedactionGuard.validateSafeText(field)
        }
        if let commitSha {
            try CloakMeshRedactionGuard.validateRevisionHex(commitSha, fieldName: "Invalid commitSha")
        }
        try openface?.validateRedaction()
        try hardwareFit?.validateRedaction()
    }

    public static func sortedCatalog(_ models: [CloakMeshModel]) -> [CloakMeshModel] {
        models.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.loaded != rhs.loaded { return lhs.loaded }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

public struct CloakMeshModelsResponse: Codable, Sendable, Equatable {
    public let models: [CloakMeshModel]

    public init(models: [CloakMeshModel]) {
        self.models = models
    }

    enum CodingKeys: String, CodingKey { case models, data }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let array = try? single.decode([CloakMeshModel].self) {
            models = array
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let list = try c.decodeIfPresent([CloakMeshModel].self, forKey: .models) {
            models = list
        } else if let list = try c.decodeIfPresent([CloakMeshModel].self, forKey: .data) {
            models = list
        } else {
            models = []
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(models, forKey: .models)
    }

    public func validateRedaction() throws {
        for model in models { try model.validateRedaction() }
    }
}

public struct CloakStreamMeta: Codable, Sendable, Equatable {
    public let route: String
    public let model: String
    public let darkbloomYielded: Bool

    public init(route: String, model: String, darkbloomYielded: Bool = false) {
        self.route = route
        self.model = model
        self.darkbloomYielded = darkbloomYielded
    }

    enum CodingKeys: String, CodingKey { case route, model, darkbloomYielded }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        darkbloomYielded = try c.decodeIfPresent(Bool.self, forKey: .darkbloomYielded) ?? false
    }
}

public struct CloakStreamDelta: Codable, Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    enum CodingKeys: String, CodingKey { case text }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

public struct CloakStreamDone: Codable, Sendable, Equatable {
    public let reply: String
    public let route: String
    public let model: String
    public let usedFolderIDs: [String]
    public let latencyMs: Int
    public let signature: String?

    public init(
        reply: String,
        route: String,
        model: String,
        usedFolderIDs: [String] = [],
        latencyMs: Int = 0,
        signature: String? = nil
    ) {
        self.reply = reply
        self.route = route
        self.model = model
        self.usedFolderIDs = usedFolderIDs
        self.latencyMs = latencyMs
        self.signature = signature
    }

    enum CodingKeys: String, CodingKey {
        case reply, route, model, usedFolderIDs, latencyMs, signature
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reply = try c.decodeIfPresent(String.self, forKey: .reply) ?? ""
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        usedFolderIDs = try c.decodeIfPresent([String].self, forKey: .usedFolderIDs) ?? []
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0
        signature = try c.decodeIfPresent(String.self, forKey: .signature)
    }
}

public struct CloakStreamErrorPayload: Codable, Sendable, Equatable {
    public let message: String
    public let code: String?

    public init(message: String, code: String? = nil) {
        self.message = message
        self.code = code
    }

    enum CodingKeys: String, CodingKey { case error, message, code }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decodeIfPresent(String.self, forKey: .message)?.trimmedOrNil
            ?? c.decodeIfPresent(String.self, forKey: .error)?.trimmedOrNil
            ?? "Cloak Desktop stream failed."
        code = try c.decodeIfPresent(String.self, forKey: .code)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(message, forKey: .message)
        try c.encodeIfPresent(code, forKey: .code)
    }
}

public enum CloakStreamEvent: Sendable, Equatable {
    case meta(CloakStreamMeta)
    case delta(CloakStreamDelta)
    case done(CloakStreamDone)
    case error(CloakStreamErrorPayload)
}

/// Incremental SSE parser for Cloak Mesh `/v1/chat/stream` (`event: meta|delta|done|error`).
public struct CloakSSEParser: Sendable {
    private var lineBuffer = Data()
    private var currentEventName: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func append(_ chunk: Data) -> [CloakStreamEvent] {
        var events: [CloakStreamEvent] = []
        for byte in chunk {
            if byte != UInt8(ascii: "\n") {
                lineBuffer.append(byte)
                continue
            }
            if lineBuffer.last == UInt8(ascii: "\r") {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            if let parsed = processLine(line) {
                events.append(parsed)
            }
        }
        return events
    }

    public mutating func finish() -> [CloakStreamEvent] {
        var events: [CloakStreamEvent] = []
        if !lineBuffer.isEmpty {
            if lineBuffer.last == UInt8(ascii: "\r") { lineBuffer.removeLast() }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            if let parsed = processLine(line) { events.append(parsed) }
        }
        if let flushed = flushFrame() {
            events.append(flushed)
        }
        return events
    }

    private mutating func processLine(_ line: String) -> CloakStreamEvent? {
        if line.isEmpty {
            return flushFrame()
        }
        if line.hasPrefix(":") {
            return nil
        }
        if line.hasPrefix("event:") {
            let value = line.dropFirst(6)
            currentEventName = String(value.hasPrefix(" ") ? value.dropFirst() : value)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return nil
        }
        if line.hasPrefix("data:") {
            let value = line.dropFirst(5)
            dataLines.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
            return nil
        }
        return nil
    }

    private mutating func flushFrame() -> CloakStreamEvent? {
        defer {
            currentEventName = nil
            dataLines.removeAll(keepingCapacity: true)
        }
        guard !dataLines.isEmpty else { return nil }
        let payloadString = dataLines.joined(separator: "\n")
        let payloadData = Data(payloadString.utf8)
        let eventName = currentEventName ?? "delta"
        switch eventName {
        case "meta":
            guard let meta = try? RegentsJSON.decode(CloakStreamMeta.self, from: payloadData) else { return nil }
            return .meta(meta)
        case "delta":
            guard let delta = try? RegentsJSON.decode(CloakStreamDelta.self, from: payloadData) else { return nil }
            return .delta(delta)
        case "done":
            guard let done = try? RegentsJSON.decode(CloakStreamDone.self, from: payloadData) else { return nil }
            return .done(done)
        case "error":
            if let err = try? RegentsJSON.decode(CloakStreamErrorPayload.self, from: payloadData) {
                return .error(err)
            }
            return .error(CloakStreamErrorPayload(message: payloadString.trimmedOrNil ?? "Cloak Desktop stream failed."))
        default:
            return nil
        }
    }
}

public enum CloakMeshStreamError: Error, LocalizedError, Sendable, Equatable {
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case serverError(Int, String?)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Cloak Desktop disconnected this iPhone. Scan a fresh pairing QR to reconnect."
        case .forbidden(let msg), .notFound(let msg): msg
        case .serverError(_, let detail): detail ?? "Cloak Desktop could not complete this streaming turn."
        }
    }
}

/// Shared SSE stream runner (`POST /v1/chat/stream`) with automatic transparent `404` fallback to `POST /v1/chat/turn`.
public enum CloakMeshStreamClient {
    public static func streamFromOrigin(
        origin: URL,
        bearerToken: String,
        request: CloakChatTurnRequest,
        session: URLSession,
        timeoutInterval: TimeInterval = 120,
        onEvent: @Sendable (CloakStreamEvent) -> Void
    ) async throws {
        let encodedBody = try RegentsJSON.encode(request)
        var streamReq = URLRequest(url: origin.appendingPathComponent("v1").appendingPathComponent("chat").appendingPathComponent("stream"))
        streamReq.httpMethod = "POST"
        streamReq.httpBody = encodedBody
        streamReq.timeoutInterval = timeoutInterval
        streamReq.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        streamReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: streamReq)
        defer { bytes.task.cancel() }

        guard let http = response as? HTTPURLResponse, response.url == streamReq.url else {
            throw CloakMeshStreamError.serverError(0, "Unexpected response from Cloak Desktop.")
        }

        if http.statusCode == 404 {
            bytes.task.cancel()
            try await fallbackTurnFromOrigin(
                origin: origin,
                bearerToken: bearerToken,
                encodedBody: encodedBody,
                session: session,
                timeoutInterval: min(timeoutInterval, 80),
                onEvent: onEvent
            )
            return
        }

        guard (200...299).contains(http.statusCode) else {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 16_384 { break }
            }
            throw mapHTTPError(statusCode: http.statusCode, data: errData)
        }

        var parser = CloakSSEParser()
        var lineBatch = Data()
        lineBatch.reserveCapacity(512)
        for try await byte in bytes {
            try Task.checkCancellation()
            lineBatch.append(byte)
            if byte == UInt8(ascii: "\n") || lineBatch.count >= 512 {
                let events = parser.append(lineBatch)
                lineBatch.removeAll(keepingCapacity: true)
                for event in events { onEvent(event) }
            }
        }
        if !lineBatch.isEmpty {
            for event in parser.append(lineBatch) { onEvent(event) }
        }
        for event in parser.finish() { onEvent(event) }
    }

    private static func fallbackTurnFromOrigin(
        origin: URL,
        bearerToken: String,
        encodedBody: Data,
        session: URLSession,
        timeoutInterval: TimeInterval,
        onEvent: @Sendable (CloakStreamEvent) -> Void
    ) async throws {
        var turnReq = URLRequest(url: origin.appendingPathComponent("v1").appendingPathComponent("chat").appendingPathComponent("turn"))
        turnReq.httpMethod = "POST"
        turnReq.httpBody = encodedBody
        turnReq.timeoutInterval = timeoutInterval
        turnReq.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        turnReq.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: turnReq)
        guard let http = response as? HTTPURLResponse, response.url == turnReq.url else {
            throw CloakMeshStreamError.serverError(0, "Unexpected response from Cloak Desktop.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw mapHTTPError(statusCode: http.statusCode, data: data)
        }
        let decoded = try RegentsJSON.decode(CloakChatTurnResponse.self, from: data)
        onEvent(.meta(CloakStreamMeta(route: decoded.route, model: decoded.model, darkbloomYielded: false)))
        if !decoded.answer.isEmpty {
            onEvent(.delta(CloakStreamDelta(text: decoded.answer)))
        }
        onEvent(.done(CloakStreamDone(
            reply: decoded.answer,
            route: decoded.route,
            model: decoded.model,
            usedFolderIDs: decoded.groundedFolderNames,
            latencyMs: decoded.latencyMs,
            signature: nil
        )))
    }

    private static func mapHTTPError(statusCode: Int, data: Data) -> CloakMeshStreamError {
        struct ErrorPayload: Decodable { let error, message: String? }
        let payload = try? RegentsJSON.decode(ErrorPayload.self, from: data)
        let detail = payload?.error ?? payload?.message
        switch statusCode {
        case 401: return .unauthorized
        case 403: return .forbidden(detail ?? "Cloak rejected this request due to security checks.")
        case 404: return .notFound(detail ?? "Chat endpoint not available on paired Cloak Desktop.")
        default: return .serverError(statusCode, detail)
        }
    }
}

// MARK: - Automatic Hybrid Inference Cascade

public struct CloakHybridCascadeContext: Sendable, Equatable {
    public let allowedConnections: AllowedConnectionsPolicy
    public let isPairedDesktopConfirmed: Bool
    public let desktopActiveRoute: CloakTransportRoute
    public let hasLANOrigin: Bool
    public let hasTailscaleOrigin: Bool
    public let preferredDesktopModel: String?
    public let isOnDeviceInklingInstalled: Bool
    public let onDeviceEffort: ReasoningEffort
    public let fallbackCloudRoute: InferenceRoute?
    public let isInternetOnline: Bool
    public let isLocalWiFiAvailable: Bool

    public init(
        allowedConnections: AllowedConnectionsPolicy,
        isPairedDesktopConfirmed: Bool,
        desktopActiveRoute: CloakTransportRoute,
        hasLANOrigin: Bool,
        hasTailscaleOrigin: Bool,
        preferredDesktopModel: String? = nil,
        isOnDeviceInklingInstalled: Bool,
        onDeviceEffort: ReasoningEffort = .medium,
        fallbackCloudRoute: InferenceRoute? = nil,
        isInternetOnline: Bool = true,
        isLocalWiFiAvailable: Bool = true
    ) {
        self.allowedConnections = allowedConnections
        self.isPairedDesktopConfirmed = isPairedDesktopConfirmed
        self.desktopActiveRoute = desktopActiveRoute
        self.hasLANOrigin = hasLANOrigin
        self.hasTailscaleOrigin = hasTailscaleOrigin
        self.preferredDesktopModel = preferredDesktopModel?.trimmedOrNil
        self.isOnDeviceInklingInstalled = isOnDeviceInklingInstalled
        self.onDeviceEffort = onDeviceEffort
        self.fallbackCloudRoute = fallbackCloudRoute
        self.isInternetOnline = isInternetOnline
        self.isLocalWiFiAvailable = isLocalWiFiAvailable
    }
}

public enum CloakHybridCascadeDecision: Sendable, Equatable {
    case cloakDesktop(
        modelID: String?,
        transportRoute: CloakTransportRoute,
        fallbackToLocalInkling: Bool,
        fallbackCloudRoute: InferenceRoute?
    )
    case onDeviceInkling(effort: ReasoningEffort)
    case privateCloud(InferenceRoute)
    case unavailable(String)
}

public enum CloakHybridCascadePlanner {
    /// Selects the deterministic local-first inference route for Auto / Hybrid mode:
    /// 1. Paired Cloak Desktop / GPU Rig when reachable (LAN-only under `.localOnly` or when internet is offline; LAN -> Tailscale when online).
    /// 2. On-Device Inkling (MLX) when installed (zero-network, Airplane-Mode ready).
    /// 3. Privacy-Shielded Cloud (Venice TEE / Boundless) ONLY when online, `allowedConnections != .localOnly`, and neither local option is available.
    public static func plan(_ ctx: CloakHybridCascadeContext) -> CloakHybridCascadeDecision {
        let allowedCloudFallback: InferenceRoute? = {
            guard ctx.isInternetOnline,
                  ctx.allowedConnections.allowsRemoteAI,
                  let route = ctx.fallbackCloudRoute,
                  route.privacyBoundary.leavesDevice else { return nil }
            return route
        }()

        let canUseLAN = ctx.isLocalWiFiAvailable && ctx.hasLANOrigin
        let canUseTailscale = ctx.isInternetOnline && ctx.allowedConnections != .localOnly && ctx.hasTailscaleOrigin

        if ctx.isPairedDesktopConfirmed {
            let desktopRoute: CloakTransportRoute? = switch ctx.desktopActiveRoute {
            case .lan:
                canUseLAN ? .lan : (canUseTailscale ? .tailscale : nil)
            case .tailscale:
                canUseTailscale ? .tailscale : (canUseLAN ? .lan : nil)
            case .offline:
                nil
            }
            if let desktopRoute {
                return .cloakDesktop(
                    modelID: ctx.preferredDesktopModel,
                    transportRoute: desktopRoute,
                    fallbackToLocalInkling: ctx.isOnDeviceInklingInstalled,
                    fallbackCloudRoute: allowedCloudFallback
                )
            }
        }

        if ctx.isOnDeviceInklingInstalled {
            return .onDeviceInkling(effort: ctx.onDeviceEffort)
        }

        if let cloud = allowedCloudFallback {
            return .privateCloud(cloud)
        }

        if !ctx.isInternetOnline {
            return .unavailable("You’re offline. Install an on-device model for Airplane Mode chat, or reconnect to use Private Cloud.")
        }
        if ctx.allowedConnections == .localOnly {
            return .unavailable("No local model is ready. Install an on-device model or connect to your paired Cloak Desktop over local Wi-Fi.")
        }
        return .unavailable("No inference backend is available. Install an on-device model, connect Cloak Desktop, or configure Venice / Boundless in Settings.")
    }
}
