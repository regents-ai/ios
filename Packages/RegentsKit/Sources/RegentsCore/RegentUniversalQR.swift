import Foundation

// MARK: - Universal QR Error

public enum RegentUniversalQRError: Error, LocalizedError, Equatable, Sendable {
    case emptyPayload
    case unrecognizedFormat
    case invalidChallengeID
    case untrustedOrigin(String)
    case invalidCloakInvite
    case missingCloakEndpoint
    case untrustedCloakEndpoint(String)
    case invalidAgentPairingCode
    case invalidEVMAddress
    case unsupportedChain(UInt64)
    case unsupportedToken(String)
    case invalidAmount

    public var errorDescription: String? {
        switch self {
        case .emptyPayload:
            "No QR code content was detected."
        case .unrecognizedFormat:
            "This QR code isn’t a regents.sh sign-in, Cloak Mac invite, agent pairing code, or Base payment link."
        case .invalidChallengeID:
            "This sign-in QR code has an invalid or malformed challenge."
        case .untrustedOrigin(let host):
            "Refused sign-in QR from untrusted origin (\(host))."
        case .invalidCloakInvite:
            "This Cloak pairing QR is missing a valid invite token."
        case .missingCloakEndpoint:
            "This Cloak pairing QR needs a LAN or Tailscale address."
        case .untrustedCloakEndpoint(let detail):
            "Refused Cloak endpoint (\(detail)). Only local LAN and *.ts.net Tailscale hosts are allowed."
        case .invalidAgentPairingCode:
            "This agent pairing QR has an invalid pairing code."
        case .invalidEVMAddress:
            "This payment QR doesn’t contain a valid Base 0x address."
        case .unsupportedChain(let chainID):
            "This payment request targets chain \(chainID). Regents Mobile sends USDC on Base Mainnet (8453) only."
        case .unsupportedToken(let contract):
            "Unsupported token contract (\(contract)). Only Base USDC is supported."
        case .invalidAmount:
            "This payment QR specifies an invalid or unsupported USDC amount."
        }
    }
}

// MARK: - Typed Universal QR Models

/// Unified parser output for all four QR payload families supported by Regents Mobile:
/// 1. `regents.sh` web/device sign-in & link QR
/// 2. Cloak Mac pairing invite QR (LAN + Tailscale URL or JSON)
/// 3. Agent SIWA pairing code QR
/// 4. Base EVM address or EIP-681 Base USDC payment request URI
public enum RegentUniversalQR: Equatable, Hashable, Sendable {
    case regentsAuth(RegentsAuthQR)
    case cloakPairing(CloakPairingQR)
    case agentPairing(AgentPairingQR)
    case basePayment(BasePaymentQR)

    public var kindLabel: String {
        switch self {
        case .regentsAuth(let auth):
            auth.action == .deviceLink ? "Device Link" : "Web Sign-In"
        case .cloakPairing:
            "Cloak on Mac"
        case .agentPairing:
            "Agent Pairing"
        case .basePayment(let payment):
            payment.amountUSDC != nil ? "Base Payment Request" : "Base Address"
        }
    }

    public var summaryTitle: String {
        switch self {
        case .regentsAuth(let auth):
            if let device = auth.deviceName, !device.isEmpty {
                return auth.action == .deviceLink ? "Link \(device)" : "Sign in on \(device)"
            }
            return auth.action == .deviceLink ? "Link device to \(auth.originHost)" : "Sign in to \(auth.originHost)"
        case .cloakPairing(let cloak):
            if let name = cloak.deviceName, !name.isEmpty {
                return "Pair \(name)"
            }
            return "Pair Cloak on Mac"
        case .agentPairing(let agent):
            if let name = agent.agentName, !name.isEmpty {
                return "Pair \(name)"
            }
            return "Pair Agent · \(agent.code)"
        case .basePayment(let payment):
            if let amount = payment.amountUSDC {
                return "Send \(amount.formattedUSD) USDC"
            }
            return "Send to \(payment.recipient.shortDisplay)"
        }
    }

    public var summarySubtitle: String {
        switch self {
        case .regentsAuth(let auth):
            var parts = [auth.originHost]
            if let location = auth.locationHint, !location.isEmpty {
                parts.append(location)
            }
            parts.append("Face ID required")
            return parts.joined(separator: " · ")
        case .cloakPairing(let cloak):
            switch (cloak.lanURL != nil, cloak.tailscaleURL != nil) {
            case (true, true):
                return "LAN + Tailscale automatic failover"
            case (true, false):
                return "Local Wi-Fi · \(cloak.lanURL?.host ?? "LAN")"
            case (false, true):
                return "Tailscale · \(cloak.tailscaleURL?.host ?? "ts.net")"
            case (false, false):
                return cloak.bonjourServiceName ?? "Cloak companion"
            }
        case .agentPairing(let agent):
            if let wallet = agent.walletAddress {
                return "Code \(agent.code) · \(wallet.shortDisplay)"
            }
            return "One-time SIWA pairing code"
        case .basePayment(let payment):
            if let memo = payment.memo, !memo.isEmpty {
                return "\(payment.recipient.shortDisplay) · \(memo)"
            }
            return "Base Mainnet · \(payment.recipient.shortDisplay)"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .regentsAuth:
            "person.badge.key.fill"
        case .cloakPairing:
            "desktopcomputer"
        case .agentPairing:
            "cpu"
        case .basePayment:
            "arrow.up.right.circle.fill"
        }
    }

    /// Parses any supported QR string into a strictly validated `RegentUniversalQR`.
    public static func parse(_ raw: String) throws -> RegentUniversalQR {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RegentUniversalQRError.emptyPayload
        }

        // 1. JSON envelope (Cloak Mac v2 pairing, regents.sh auth, or agent pairing)
        if trimmed.hasPrefix("{") {
            return try parseJSONPayload(trimmed)
        }

        // 2. Bare EVM address (0x + 40 hex chars)
        if let address = EVMAddress(trimmed) {
            return .basePayment(
                BasePaymentQR(
                    recipient: address,
                    amountUSDC: nil,
                    chainID: BaseChain.chainID,
                    memo: nil,
                    rawURI: trimmed
                )
            )
        }

        // 3. EIP-681 URI (`ethereum:...`)
        if trimmed.lowercased().hasPrefix("ethereum:") {
            return .basePayment(try parseEIP681(trimmed))
        }

        // 4. Prefixed agent pairing codes (`siwa:CODE`, `regent-pair:CODE`)
        if let agent = try parsePrefixedAgentCode(trimmed) {
            return .agentPairing(agent)
        }

        // 5. URL-based payloads (`regentsmobile://`, `https://regents.sh/...`, `cloak://`, `base:...`)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
            if let parsed = try parseURLPayload(url, raw: trimmed) {
                return parsed
            }
        }

        // 6. Bare structured SIWA agent pairing code (`ABCD-EFGH` or `ABCD-EFGH-IJKL`)
        if let bareAgent = parseBareAgentPairingCode(trimmed) {
            return .agentPairing(bareAgent)
        }

        throw RegentUniversalQRError.unrecognizedFormat
    }
}

// MARK: - Payload Structs

public struct RegentsAuthQR: Equatable, Hashable, Sendable {
    public enum Action: String, Codable, Hashable, Sendable {
        case signIn = "sign_in"
        case deviceLink = "device_link"
    }

    public enum Target: String, Codable, Hashable, Sendable {
        case regentsWeb = "regents_web"
        case cloakMac = "cloak_mac"
    }

    public let challengeID: String
    public let action: Action
    public let target: Target
    public let originHost: String
    public let deviceName: String?
    public let locationHint: String?
    public let expiresAt: Date?
    public let sourceURL: URL?

    public init(
        challengeID: String,
        action: Action = .signIn,
        target: Target = .regentsWeb,
        originHost: String = "regents.sh",
        deviceName: String? = nil,
        locationHint: String? = nil,
        expiresAt: Date? = nil,
        sourceURL: URL? = nil
    ) {
        self.challengeID = challengeID
        self.action = action
        self.target = target
        self.originHost = originHost
        self.deviceName = deviceName
        self.locationHint = locationHint
        self.expiresAt = expiresAt
        self.sourceURL = sourceURL
    }
}

public struct CloakPairingQR: Equatable, Hashable, Sendable {
    public let version: Int
    public let invite: String
    public let lanURL: URL?
    public let tailscaleURL: URL?
    public let bonjourServiceName: String?
    public let deviceName: String?
    public let fingerprint: String?

    public init(
        version: Int = 2,
        invite: String,
        lanURL: URL?,
        tailscaleURL: URL?,
        bonjourServiceName: String? = nil,
        deviceName: String? = nil,
        fingerprint: String? = nil
    ) {
        self.version = version
        self.invite = invite
        self.lanURL = lanURL
        self.tailscaleURL = tailscaleURL
        self.bonjourServiceName = bonjourServiceName
        self.deviceName = deviceName
        self.fingerprint = fingerprint
    }

    /// Prefers local LAN when available, falling back to Tailscale.
    public var preferredURL: URL? {
        lanURL ?? tailscaleURL
    }

    /// Reconstructs a legacy `regentsmobile://cloak-pair?server=...&invite=...` URL when Tailscale is available.
    public var legacyCloakPairURL: URL? {
        guard let tailscaleURL else { return nil }
        var components = URLComponents()
        components.scheme = "regentsmobile"
        components.host = "cloak-pair"
        components.queryItems = [
            URLQueryItem(name: "server", value: tailscaleURL.absoluteString),
            URLQueryItem(name: "invite", value: invite),
        ]
        return components.url
    }
}

public struct AgentPairingQR: Equatable, Hashable, Sendable {
    public let code: String
    public let agentName: String?
    public let kind: AgentKind?
    public let walletAddress: EVMAddress?

    public init(
        code: String,
        agentName: String? = nil,
        kind: AgentKind? = nil,
        walletAddress: EVMAddress? = nil
    ) {
        self.code = code
        self.agentName = agentName
        self.kind = kind
        self.walletAddress = walletAddress
    }
}

public struct BasePaymentQR: Equatable, Hashable, Sendable {
    public let recipient: EVMAddress
    public let amountUSDC: BaseUSDC?
    public let chainID: UInt64
    public let memo: String?
    public let rawURI: String

    public init(
        recipient: EVMAddress,
        amountUSDC: BaseUSDC?,
        chainID: UInt64 = BaseChain.chainID,
        memo: String? = nil,
        rawURI: String
    ) {
        self.recipient = recipient
        self.amountUSDC = amountUSDC
        self.chainID = chainID
        self.memo = memo
        self.rawURI = rawURI
    }
}

// MARK: - Internal Parsers & Strict Validators

private extension RegentUniversalQR {
    static func parseJSONPayload(_ raw: String) throws -> RegentUniversalQR {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw RegentUniversalQRError.unrecognizedFormat
        }

        let rawType = stringValue(object, keys: ["type", "kind", "proto"])?.lowercased()

        // Cloak Mac pairing JSON
        if rawType == "cloak-pair" || rawType == "cloak_pair" || rawType == "cloak-handoff" || rawType == "cloak_handoff"
            || (rawType == nil && stringValue(object, keys: ["invite"]) != nil
                && (stringValue(object, keys: ["lan", "lanUrl", "lan_url", "server", "tailscale", "tailscaleUrl", "tailscale_url", "bonjour"]) != nil))
        {
            return .cloakPairing(try parseCloakJSON(object))
        }

        // regents.sh web/device sign-in & link JSON
        if rawType == "regents_qr_auth" || rawType == "qr_auth" || rawType == "qr-auth"
            || rawType == "regents_device_link" || rawType == "device_link" || rawType == "device-link"
            || (rawType == nil && stringValue(object, keys: ["challengeId", "challenge_id"]) != nil)
        {
            return .regentsAuth(try parseRegentsAuthJSON(object, rawType: rawType))
        }

        // Agent pairing JSON
        if rawType == "agent_pair" || rawType == "agent-pair" || rawType == "agent_pairing" || rawType == "siwa_pair" || rawType == "siwa-pair" {
            return .agentPairing(try parseAgentJSON(object))
        }

        throw RegentUniversalQRError.unrecognizedFormat
    }

    static func parseCloakJSON(_ object: [String: Any]) throws -> CloakPairingQR {
        guard let invite = stringValue(object, keys: ["invite", "token"]),
              isValidOpaqueToken(invite)
        else {
            throw RegentUniversalQRError.invalidCloakInvite
        }

        let lanRaw = stringValue(object, keys: ["lan", "lanUrl", "lan_url"])
        let tsRaw = stringValue(object, keys: ["server", "tailscale", "tailscaleUrl", "tailscale_url"])
        let bonjour = sanitizedOptionalLabel(stringValue(object, keys: ["bonjour", "bonjourService", "bonjour_service", "serviceName"]))
        let deviceName = sanitizedOptionalLabel(stringValue(object, keys: ["name", "deviceName", "device_name", "device"]))
        let fingerprint = sanitizedFingerprint(stringValue(object, keys: ["fp", "fingerprint", "deviceId", "device_id"]))
        let version = intValue(object, keys: ["v", "version"]) ?? 2

        let lanURL = try lanRaw.map(validateLANEndpoint)
        let tailscaleURL = try tsRaw.map(validateTailscaleEndpoint)
        guard lanURL != nil || tailscaleURL != nil || bonjour != nil else {
            throw RegentUniversalQRError.missingCloakEndpoint
        }

        return CloakPairingQR(
            version: version,
            invite: invite,
            lanURL: lanURL,
            tailscaleURL: tailscaleURL,
            bonjourServiceName: bonjour,
            deviceName: deviceName,
            fingerprint: fingerprint
        )
    }

    static func parseRegentsAuthJSON(_ object: [String: Any], rawType: String?) throws -> RegentsAuthQR {
        guard let challenge = stringValue(object, keys: ["challengeId", "challenge_id", "challenge"]),
              isValidChallengeToken(challenge)
        else {
            throw RegentUniversalQRError.invalidChallengeID
        }

        let originRaw = stringValue(object, keys: ["origin", "originHost", "host"]) ?? "regents.sh"
        let originHost = try validateRegentsOriginHost(originRaw)
        let targetRaw = stringValue(object, keys: ["target"])?.lowercased()
        let target: RegentsAuthQR.Target = targetRaw == "cloak_mac" || targetRaw == "cloak-mac" ? .cloakMac : .regentsWeb
        let actionRaw = stringValue(object, keys: ["action"])?.lowercased() ?? rawType
        let action: RegentsAuthQR.Action = (actionRaw?.contains("link") == true) ? .deviceLink : .signIn
        let deviceName = sanitizedOptionalLabel(stringValue(object, keys: ["deviceName", "device_name", "device"]))
        let locationHint = sanitizedOptionalLabel(stringValue(object, keys: ["locationHint", "location_hint", "location"]))
        let expiresAt = parseISO8601Date(stringValue(object, keys: ["expiresAt", "expires_at"]))

        return RegentsAuthQR(
            challengeID: challenge,
            action: action,
            target: target,
            originHost: originHost,
            deviceName: deviceName,
            locationHint: locationHint,
            expiresAt: expiresAt,
            sourceURL: nil
        )
    }

    static func parseAgentJSON(_ object: [String: Any]) throws -> AgentPairingQR {
        guard let rawCode = stringValue(object, keys: ["code", "pairingCode", "pairing_code"]),
              isValidAgentPairingCode(rawCode)
        else {
            throw RegentUniversalQRError.invalidAgentPairingCode
        }
        let name = sanitizedOptionalLabel(stringValue(object, keys: ["name", "agentName", "agent_name"]))
        let kind = stringValue(object, keys: ["kind", "agentKind"]).flatMap { AgentKind(rawValue: $0.lowercased()) }
        let walletRaw = stringValue(object, keys: ["wallet", "walletAddress", "wallet_address"])
        let wallet: EVMAddress?
        if let walletRaw {
            guard let parsed = EVMAddress(walletRaw) else {
                throw RegentUniversalQRError.invalidEVMAddress
            }
            wallet = parsed
        } else {
            wallet = nil
        }
        return AgentPairingQR(code: rawCode, agentName: name, kind: kind, walletAddress: wallet)
    }

    static func parseURLPayload(_ url: URL, raw: String) throws -> RegentUniversalQR? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased()
        else {
            return nil
        }

        let host = components.host?.lowercased() ?? ""
        let pathSegments = url.pathComponents.filter { $0 != "/" }
        let query = queryDictionary(components.queryItems)

        // (a) Custom app scheme: `regentsmobile://...`
        if scheme == "regentsmobile" {
            switch host {
            case "cloak-pair":
                return .cloakPairing(try parseCloakQuery(query))

            case "qr-auth", "device-link", "auth":
                let action: RegentsAuthQR.Action = host == "device-link" ? .deviceLink : (query["action"]?.lowercased().contains("link") == true ? .deviceLink : .signIn)
                let challenge = pathSegments.first ?? query["challengeId"] ?? query["challenge_id"] ?? query["challenge"] ?? query["id"]
                return .regentsAuth(try buildRegentsAuth(challenge: challenge, query: query, defaultHost: "regents.sh", action: action, sourceURL: url))

            case "pair-agent":
                return .agentPairing(try parseAgentQuery(query, pathCode: pathSegments.first))

            case "agents" where pathSegments.first?.lowercased() == "pair":
                return .agentPairing(try parseAgentQuery(query, pathCode: pathSegments.dropFirst().first))

            case "pay", "send":
                return .basePayment(try parseBasePaymentQuery(query, pathAddress: pathSegments.first, rawURI: raw))

            default:
                return nil
            }
        }

        // (b) Cloak direct scheme: `cloak://pair?...`
        if scheme == "cloak", host == "pair" || host == "cloak-pair" {
            return .cloakPairing(try parseCloakQuery(query))
        }

        // (c) Base scheme shortcut: `base:0xRecipient?amount=10` or `base://pay?to=0x...`
        if scheme == "base" {
            let opaqueAddress = components.host?.isEmpty == false ? components.host : components.path
            let pathAddress = (opaqueAddress?.lowercased() == "pay" || opaqueAddress?.lowercased() == "send")
                ? pathSegments.first
                : opaqueAddress
            return .basePayment(try parseBasePaymentQuery(query, pathAddress: pathAddress, rawURI: raw))
        }

        // (d) Clean HTTPS regents.sh links
        if scheme == "https" {
            guard components.user == nil, components.password == nil,
                  components.port == nil || components.port == 443
            else {
                throw RegentUniversalQRError.untrustedOrigin(host)
            }

            if isTrustedRegentsHost(host) {
                let loweredSegments = pathSegments.map { $0.lowercased() }
                // `https://regents.sh/mobile/qr-auth/<id>`, `/qr-auth/<id>`, `/auth/qr`, `/device-link`, `/mobile/device-link/<id>`
                if loweredSegments.count >= 2, loweredSegments[0] == "mobile",
                   loweredSegments[1] == "qr-auth" || loweredSegments[1] == "device-link" || loweredSegments[1] == "auth"
                {
                    let action: RegentsAuthQR.Action = loweredSegments[1] == "device-link" ? .deviceLink : .signIn
                    let challenge = pathSegments.count >= 3 ? pathSegments[2] : (query["challengeId"] ?? query["challenge_id"] ?? query["challenge"])
                    return .regentsAuth(try buildRegentsAuth(challenge: challenge, query: query, defaultHost: host, action: action, sourceURL: url))
                }
                if let first = loweredSegments.first, first == "qr-auth" || first == "device-link" || first == "link" {
                    let action: RegentsAuthQR.Action = first == "qr-auth" ? .signIn : .deviceLink
                    let challenge = pathSegments.count >= 2 ? pathSegments[1] : (query["challengeId"] ?? query["challenge_id"] ?? query["challenge"])
                    return .regentsAuth(try buildRegentsAuth(challenge: challenge, query: query, defaultHost: host, action: action, sourceURL: url))
                }
                if loweredSegments.count >= 2, (loweredSegments[0] == "auth" || loweredSegments[0] == "login"),
                   loweredSegments[1] == "qr" || loweredSegments[1] == "device" || loweredSegments[1] == "link"
                {
                    let action: RegentsAuthQR.Action = loweredSegments[1] == "link" || loweredSegments[1] == "device" ? .deviceLink : .signIn
                    let challenge = pathSegments.count >= 3 ? pathSegments[2] : (query["challengeId"] ?? query["challenge_id"] ?? query["challenge"])
                    return .regentsAuth(try buildRegentsAuth(challenge: challenge, query: query, defaultHost: host, action: action, sourceURL: url))
                }

                // `https://regents.sh/mobile/pair-agent?code=...` or `https://siwa.regents.sh/pair?code=...`
                if (loweredSegments.count >= 2 && loweredSegments[0] == "mobile" && loweredSegments[1] == "pair-agent")
                    || (loweredSegments.first == "pair" || loweredSegments.first == "pair-agent")
                {
                    let pathCode = loweredSegments.first == "mobile"
                        ? (pathSegments.count >= 3 ? pathSegments[2] : nil)
                        : (pathSegments.count >= 2 ? pathSegments[1] : nil)
                    return .agentPairing(try parseAgentQuery(query, pathCode: pathCode))
                }
            } else if pathSegments.contains(where: { $0.lowercased() == "qr-auth" || $0.lowercased() == "device-link" }) {
                throw RegentUniversalQRError.untrustedOrigin(host)
            }
        }

        return nil
    }

    static func parseCloakQuery(_ query: [String: String]) throws -> CloakPairingQR {
        guard let invite = query["invite"] ?? query["token"], isValidOpaqueToken(invite) else {
            throw RegentUniversalQRError.invalidCloakInvite
        }

        let lanURL = try (query["lan"] ?? query["lan_url"]).map(validateLANEndpoint)
        let tailscaleURL = try (query["server"] ?? query["tailscale"] ?? query["tailscale_url"]).map(validateTailscaleEndpoint)
        let bonjour = sanitizedOptionalLabel(query["bonjour"] ?? query["service"])
        let deviceName = sanitizedOptionalLabel(query["name"] ?? query["device"] ?? query["deviceName"])
        let fingerprint = sanitizedFingerprint(query["fp"] ?? query["fingerprint"])
        let version = query["v"].flatMap(Int.init) ?? (lanURL != nil || bonjour != nil ? 2 : 1)

        guard lanURL != nil || tailscaleURL != nil || bonjour != nil else {
            throw RegentUniversalQRError.missingCloakEndpoint
        }

        return CloakPairingQR(
            version: version,
            invite: invite,
            lanURL: lanURL,
            tailscaleURL: tailscaleURL,
            bonjourServiceName: bonjour,
            deviceName: deviceName,
            fingerprint: fingerprint
        )
    }

    static func buildRegentsAuth(
        challenge: String?,
        query: [String: String],
        defaultHost: String,
        action: RegentsAuthQR.Action,
        sourceURL: URL
    ) throws -> RegentsAuthQR {
        guard let challenge, isValidChallengeToken(challenge) else {
            throw RegentUniversalQRError.invalidChallengeID
        }
        let originHost = try validateRegentsOriginHost(query["origin"] ?? defaultHost)
        let targetRaw = query["target"]?.lowercased()
        let target: RegentsAuthQR.Target = targetRaw == "cloak_mac" || targetRaw == "cloak-mac" ? .cloakMac : .regentsWeb
        let resolvedAction: RegentsAuthQR.Action = query["action"]?.lowercased().contains("link") == true ? .deviceLink : action
        let deviceName = sanitizedOptionalLabel(query["deviceName"] ?? query["device_name"] ?? query["device"])
        let locationHint = sanitizedOptionalLabel(query["locationHint"] ?? query["location_hint"] ?? query["location"])
        let expiresAt = parseISO8601Date(query["expiresAt"] ?? query["expires_at"])

        return RegentsAuthQR(
            challengeID: challenge,
            action: resolvedAction,
            target: target,
            originHost: originHost,
            deviceName: deviceName,
            locationHint: locationHint,
            expiresAt: expiresAt,
            sourceURL: sourceURL
        )
    }

    static func parseAgentQuery(_ query: [String: String], pathCode: String?) throws -> AgentPairingQR {
        guard let rawCode = query["code"] ?? pathCode, isValidAgentPairingCode(rawCode) else {
            throw RegentUniversalQRError.invalidAgentPairingCode
        }
        let name = sanitizedOptionalLabel(query["name"] ?? query["agent"])
        let kind = query["kind"].flatMap { AgentKind(rawValue: $0.lowercased()) }
        let wallet: EVMAddress?
        if let rawWallet = query["wallet"] ?? query["address"] {
            guard let parsed = EVMAddress(rawWallet) else {
                throw RegentUniversalQRError.invalidEVMAddress
            }
            wallet = parsed
        } else {
            wallet = nil
        }
        return AgentPairingQR(code: rawCode, agentName: name, kind: kind, walletAddress: wallet)
    }

    static func parsePrefixedAgentCode(_ raw: String) throws -> AgentPairingQR? {
        let prefixes = ["siwa:", "regent-pair:", "regents-pair:"]
        let lowered = raw.lowercased()
        for prefix in prefixes where lowered.hasPrefix(prefix) {
            let remainder = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidAgentPairingCode(remainder) else {
                throw RegentUniversalQRError.invalidAgentPairingCode
            }
            return AgentPairingQR(code: remainder)
        }
        return nil
    }

    /// Matches structured SIWA-style pairing codes like `ABCD-EFGH` or `REG-9K2M-4P7Q` without swallowing arbitrary text.
    static func parseBareAgentPairingCode(_ raw: String) -> AgentPairingQR? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ (3...6).contains($0.count) }),
              parts.allSatisfy({ part in
                  part.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }
              })
        else {
            return nil
        }
        return AgentPairingQR(code: raw)
    }

    static func parseBasePaymentQuery(_ query: [String: String], pathAddress: String?, rawURI: String) throws -> BasePaymentQR {
        if let rawChain = query["chainId"] ?? query["chain_id"] {
            guard let chainID = UInt64(rawChain) else {
                throw RegentUniversalQRError.unsupportedChain(0)
            }
            guard chainID == BaseChain.chainID else {
                throw RegentUniversalQRError.unsupportedChain(chainID)
            }
        }
        guard let rawAddress = query["to"] ?? query["address"] ?? pathAddress,
              let recipient = EVMAddress(rawAddress)
        else {
            throw RegentUniversalQRError.invalidEVMAddress
        }
        let amountUSDC: BaseUSDC?
        if let rawAmount = query["amount"] ?? query["usdc"] {
            guard let parsed = BaseUSDC.parse(rawAmount, allowZero: false) else {
                throw RegentUniversalQRError.invalidAmount
            }
            amountUSDC = parsed
        } else if let rawUnits = query["uint256"] ?? query["amountRaw"] {
            amountUSDC = try parseUint256MicroUSDC(rawUnits)
        } else {
            amountUSDC = nil
        }
        let memo = sanitizedOptionalLabel(query["memo"] ?? query["note"] ?? query["label"])
        return BasePaymentQR(
            recipient: recipient,
            amountUSDC: amountUSDC,
            chainID: BaseChain.chainID,
            memo: memo,
            rawURI: rawURI
        )
    }

    /// Parses EIP-681 `ethereum:` URIs for Base Mainnet (8453) addresses and ERC-20 Base USDC `/transfer` requests.
    static func parseEIP681(_ raw: String) throws -> BasePaymentQR {
        let body = String(raw.dropFirst("ethereum:".count))
        let querySplit = body.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let head = String(querySplit[0])
        let queryString = querySplit.count == 2 ? String(querySplit[1]) : nil

        let pathSplit = head.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        var targetSegment = String(pathSplit[0])
        let functionName = pathSplit.count == 2 ? String(pathSplit[1]) : nil

        // EIP-681 optional `pay-` prefix
        if targetSegment.lowercased().hasPrefix("pay-") {
            targetSegment = String(targetSegment.dropFirst(4))
        }

        // Optional `@chainId`
        let chainSplit = targetSegment.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let targetAddressRaw = String(chainSplit[0])
        var chainID = BaseChain.chainID
        if chainSplit.count == 2 {
            guard let parsedChain = UInt64(chainSplit[1]) else {
                throw RegentUniversalQRError.unsupportedChain(0)
            }
            guard parsedChain == BaseChain.chainID else {
                throw RegentUniversalQRError.unsupportedChain(parsedChain)
            }
            chainID = parsedChain
        }

        guard let targetAddress = EVMAddress(targetAddressRaw) else {
            throw RegentUniversalQRError.invalidEVMAddress
        }

        let queryItems: [URLQueryItem]
        if let queryString, let comps = URLComponents(string: "https://eip681.local/?" + queryString) {
            queryItems = comps.queryItems ?? []
        } else {
            queryItems = []
        }
        let query = queryDictionary(queryItems)
        let memo = sanitizedOptionalLabel(query["memo"] ?? query["note"] ?? query["label"])

        if let functionName, !functionName.isEmpty {
            guard functionName.lowercased() == "transfer" else {
                throw RegentUniversalQRError.unrecognizedFormat
            }
            guard targetAddress.lowercased == BaseChain.usdcContract.lowercased() else {
                throw RegentUniversalQRError.unsupportedToken(targetAddress.rawValue)
            }
            guard let recipientRaw = query["address"], let recipient = EVMAddress(recipientRaw) else {
                throw RegentUniversalQRError.invalidEVMAddress
            }
            let amountUSDC: BaseUSDC?
            if let rawUnits = query["uint256"] {
                amountUSDC = try parseUint256MicroUSDC(rawUnits)
            } else {
                amountUSDC = nil
            }
            return BasePaymentQR(
                recipient: recipient,
                amountUSDC: amountUSDC,
                chainID: chainID,
                memo: memo,
                rawURI: raw
            )
        }

        // Plain `ethereum:0xRecipient[@8453]` (with optional decimal `amount` or `usdc` extension param)
        let amountUSDC: BaseUSDC?
        if let rawAmount = query["amount"] ?? query["usdc"] {
            guard let parsed = BaseUSDC.parse(rawAmount, allowZero: false) else {
                throw RegentUniversalQRError.invalidAmount
            }
            amountUSDC = parsed
        } else if let rawUnits = query["uint256"] {
            amountUSDC = try parseUint256MicroUSDC(rawUnits)
        } else {
            amountUSDC = nil
        }

        return BasePaymentQR(
            recipient: targetAddress,
            amountUSDC: amountUSDC,
            chainID: chainID,
            memo: memo,
            rawURI: raw
        )
    }

    /// Parses EIP-681 `uint256` values in integer (`25000000`) or scientific (`25e6`, `1.25e6`) form into exact Base USDC micro-units.
    static func parseUint256MicroUSDC(_ raw: String) throws -> BaseUSDC {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else {
            throw RegentUniversalQRError.invalidAmount
        }

        // Plain integer micro-units
        if trimmed.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
            guard let units = UInt64(trimmed), units > 0 else {
                throw RegentUniversalQRError.invalidAmount
            }
            return BaseUSDC(microUnits: units)
        }

        // EIP-681 scientific notation: `<digits>[.<digits>](e|E)[+]<exp>`
        let lowered = trimmed.lowercased()
        let parts = lowered.split(separator: "e", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw RegentUniversalQRError.invalidAmount
        }
        let mantissa = String(parts[0])
        var expStr = String(parts[1])
        if expStr.hasPrefix("+") { expStr.removeFirst() }
        guard let exponent = Int(expStr), (0...18).contains(exponent) else {
            throw RegentUniversalQRError.invalidAmount
        }

        let decimalParts = mantissa.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard decimalParts.count <= 2 else {
            throw RegentUniversalQRError.invalidAmount
        }
        let wholeDigits = String(decimalParts[0])
        let fracDigits = decimalParts.count == 2 ? String(decimalParts[1]) : ""
        guard !wholeDigits.isEmpty || !fracDigits.isEmpty,
              wholeDigits.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              fracDigits.utf8.allSatisfy({ (0x30...0x39).contains($0) })
        else {
            throw RegentUniversalQRError.invalidAmount
        }

        // Shift decimal point right by `exponent` to obtain integer micro-units.
        let combined = wholeDigits + fracDigits
        let shift = exponent - fracDigits.count
        let integerDigits: String
        if shift >= 0 {
            integerDigits = combined + String(repeating: "0", count: shift)
        } else {
            // Fractional micro-units would be sub-atomic; only allow if trailing digits are all zeros.
            let dropCount = -shift
            guard dropCount < combined.count else {
                throw RegentUniversalQRError.invalidAmount
            }
            let suffix = combined.suffix(dropCount)
            guard suffix.allSatisfy({ $0 == "0" }) else {
                throw RegentUniversalQRError.invalidAmount
            }
            integerDigits = String(combined.dropLast(dropCount))
        }

        let normalized = integerDigits.drop(while: { $0 == "0" })
        guard !normalized.isEmpty, let units = UInt64(normalized), units > 0 else {
            throw RegentUniversalQRError.invalidAmount
        }
        return BaseUSDC(microUnits: units)
    }

    static func validateTailscaleEndpoint(_ raw: String) throws -> URL {
        guard let parsed = URLComponents(string: raw),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host?.lowercased(),
              host.hasSuffix(".ts.net"),
              host.count > ".ts.net".count,
              parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil,
              parsed.path.isEmpty || parsed.path == "/",
              let url = parsed.url
        else {
            throw RegentUniversalQRError.untrustedCloakEndpoint(raw)
        }
        return url
    }

    static func validateLANEndpoint(_ raw: String) throws -> URL {
        guard let parsed = URLComponents(string: raw),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host?.lowercased(),
              isLocalLANHost(host),
              parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil,
              parsed.path.isEmpty || parsed.path == "/",
              let url = parsed.url
        else {
            throw RegentUniversalQRError.untrustedCloakEndpoint(raw)
        }
        return url
    }

    static func isLocalLANHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        if octets[0] == 10 { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 169 && octets[1] == 254 { return true }
        return false
    }

    static func isTrustedRegentsHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "regents.sh"
            || lower.hasSuffix(".regents.sh")
            || lower == "regents-mobile-server.fly.dev"
    }

    static func validateRegentsOriginHost(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String
        if let url = URL(string: trimmed), let parsedHost = url.host, !parsedHost.isEmpty {
            host = parsedHost.lowercased()
        } else {
            host = trimmed.lowercased()
        }
        guard isTrustedRegentsHost(host) || host.hasSuffix(".ts.net") else {
            throw RegentUniversalQRError.untrustedOrigin(host)
        }
        return host
    }

    static func isValidOpaqueToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 256 else { return false }
        return value.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte)
                || (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || byte == 0x2D // '-'
                || byte == 0x5F // '_'
        }
    }

    static func isValidChallengeToken(_ value: String) -> Bool {
        guard value.utf8.count >= 6, value.utf8.count <= 256 else { return false }
        return value.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte)
                || (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || byte == 0x2D
                || byte == 0x5F
                || byte == 0x2E // '.'
        }
    }

    static func isValidAgentPairingCode(_ value: String) -> Bool {
        guard value.utf8.count >= 4, value.utf8.count <= 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte)
                || (0x41...0x5A).contains(byte)
                || (0x61...0x7A).contains(byte)
                || byte == 0x2D
                || byte == 0x5F
        }
    }

    static func sanitizedOptionalLabel(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(120))
    }

    static func sanitizedFingerprint(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 64 else { return nil }
        guard trimmed.utf8.allSatisfy({
            (0x30...0x39).contains($0)
                || (0x41...0x5A).contains($0)
                || (0x61...0x7A).contains($0)
                || $0 == 0x2D || $0 == 0x5F || $0 == 0x3A
        }) else {
            return nil
        }
        return trimmed
    }

    static func queryDictionary(_ items: [URLQueryItem]?) -> [String: String] {
        var result: [String: String] = [:]
        for item in items ?? [] {
            if let value = item.value, !value.isEmpty {
                result[item.name] = value
            }
        }
        return result
    }

    static func stringValue(_ object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    static func intValue(_ object: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let value = object[key] as? Int { return value }
            if let str = object[key] as? String, let parsed = Int(str) { return parsed }
        }
        return nil
    }

    static func parseISO8601Date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }
}
