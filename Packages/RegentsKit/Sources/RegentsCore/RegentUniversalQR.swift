import Foundation

public enum RegentUniversalQRError: Error, LocalizedError, Equatable, Sendable {
    case emptyPayload, unrecognizedFormat, invalidChallengeID, untrustedOrigin(String)
    case invalidCloakInvite, missingCloakEndpoint, untrustedCloakEndpoint(String)
    case invalidAgentPairingCode, invalidEVMAddress, unsupportedChain(UInt64), unsupportedToken(String), invalidAmount
    case invalidAztecHandoff(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPayload: "No QR code content was detected."
        case .unrecognizedFormat: "This QR code isn’t a regents.sh sign-in, Cloak Desktop invite, Aztec handoff, agent pairing code, or Base payment link."
        case .invalidChallengeID: "This sign-in QR code has an invalid or malformed challenge."
        case .untrustedOrigin(let host): "Refused sign-in QR from untrusted origin (\(host))."
        case .invalidCloakInvite: "This Cloak pairing QR is missing a valid invite token."
        case .missingCloakEndpoint: "This Cloak pairing QR needs a LAN or Tailscale address."
        case .untrustedCloakEndpoint(let detail): "Refused Cloak endpoint (\(detail)). Only local LAN and *.ts.net Tailscale hosts are allowed."
        case .invalidAgentPairingCode: "This agent pairing QR has an invalid pairing code."
        case .invalidEVMAddress: "This payment QR doesn’t contain a valid Base 0x address."
        case .unsupportedChain(let id): "This payment request targets chain \(id). Regents Mobile sends USDC on Base Mainnet (8453) only."
        case .unsupportedToken(let contract): "Unsupported token contract (\(contract)). Only Base USDC is supported."
        case .invalidAmount: "This payment QR specifies an invalid or unsupported USDC amount."
        case .invalidAztecHandoff(let detail): detail
        }
    }
}

public enum RegentUniversalQR: Equatable, Hashable, Sendable {
    case regentsAuth(RegentsAuthQR), cloakPairing(CloakPairingQR), agentPairing(AgentPairingQR), basePayment(BasePaymentQR), aztecHandoff(AztecHandoffQR)

    public var kindLabel: String {
        switch self {
        case .regentsAuth(let a): a.action == .deviceLink ? "Device Link" : "Web Sign-In"
        case .cloakPairing: "Cloak Desktop"; case .agentPairing: "Agent Pairing"
        case .basePayment(let p): p.amountUSDC != nil ? "Base Payment Request" : "Base Address"
        case .aztecHandoff: "Aztec · zk.money"
        }
    }

    public var summaryTitle: String {
        switch self {
        case .regentsAuth(let a):
            if let d = a.deviceName, !d.isEmpty { return a.action == .deviceLink ? "Link \(d)" : "Sign in on \(d)" }
            return a.action == .deviceLink ? "Link device to \(a.originHost)" : "Sign in to \(a.originHost)"
        case .cloakPairing(let c): return c.deviceName.flatMap(\.trimmedOrNil).map { "Pair \($0)" } ?? "Pair Cloak Desktop"
        case .agentPairing(let a): return a.agentName.flatMap(\.trimmedOrNil).map { "Pair \($0)" } ?? "Pair Agent · \(a.code)"
        case .basePayment(let p): return p.amountUSDC.map { "Send \($0.formattedUSD) USDC" } ?? "Send to \(p.recipient.shortDisplay)"
        case .aztecHandoff(let h): return "\(h.action.label) · \(h.network.shortLabel)"
        }
    }

    public var summarySubtitle: String {
        switch self {
        case .regentsAuth(let a):
            ([a.originHost] + [a.locationHint].compactMap { $0?.trimmedOrNil } + ["Face ID required"]).joined(separator: " · ")
        case .cloakPairing(let c):
            switch (c.lanURL != nil, c.tailscaleURL != nil) {
            case (true, true): "LAN + Tailscale automatic failover"
            case (true, false): "Local Wi-Fi · \(c.lanURL?.host ?? "LAN")"
            case (false, true): "Tailscale · \(c.tailscaleURL?.host ?? "ts.net")"
            case (false, false): c.bonjourServiceName ?? "Cloak companion"
            }
        case .agentPairing(let a): a.walletAddress.map { "Code \(a.code) · \($0.shortDisplay)" } ?? "One-time SIWA pairing code"
        case .basePayment(let p): p.memo.flatMap(\.trimmedOrNil).map { "\(p.recipient.shortDisplay) · \($0)" } ?? "Base Mainnet · \(p.recipient.shortDisplay)"
        case .aztecHandoff(let h):
            ([h.network.label, "Revolut zkTLS"] + [h.desktopFingerprint.map { "Desktop \($0.prefix(8))…" }].compactMap { $0 }).joined(separator: " · ")
        }
    }

    public var systemSymbol: String {
        switch self {
        case .regentsAuth: "person.badge.key.fill"; case .cloakPairing: "desktopcomputer"
        case .agentPairing: "cpu"; case .basePayment: "arrow.up.right.circle.fill"
        case .aztecHandoff: "lock.shield.fill"
        }
    }

    public static func parse(_ raw: String) throws -> RegentUniversalQR {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RegentUniversalQRError.emptyPayload }
        if trimmed.hasPrefix("{") { return try parseJSONPayload(trimmed) }
        if let address = EVMAddress(trimmed) {
            return .basePayment(BasePaymentQR(recipient: address, amountUSDC: nil, chainID: BaseChain.chainID, memo: nil, rawURI: trimmed))
        }
        if trimmed.lowercased().hasPrefix("ethereum:") { return .basePayment(try parseEIP681(trimmed)) }
        if let agent = try parsePrefixedAgentCode(trimmed) { return .agentPairing(agent) }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), !scheme.isEmpty,
           let parsed = try parseURLPayload(url, raw: trimmed) { return parsed }
        if let bare = parseBareAgentPairingCode(trimmed) { return .agentPairing(bare) }
        throw RegentUniversalQRError.unrecognizedFormat
    }
}

public struct RegentsAuthQR: Equatable, Hashable, Sendable {
    public enum Action: String, Codable, Hashable, Sendable { case signIn = "sign_in", deviceLink = "device_link" }
    public enum Target: String, Codable, Hashable, Sendable { case regentsWeb = "regents_web", cloakMac = "cloak_mac" }

    public let challengeID, originHost: String
    public let action: Action
    public let target: Target
    public let deviceName, locationHint: String?
    public let expiresAt: Date?
    public let sourceURL: URL?

    public init(challengeID: String, action: Action = .signIn, target: Target = .regentsWeb, originHost: String = "regents.sh", deviceName: String? = nil, locationHint: String? = nil, expiresAt: Date? = nil, sourceURL: URL? = nil) {
        self.challengeID = challengeID; self.action = action; self.target = target; self.originHost = originHost
        self.deviceName = deviceName; self.locationHint = locationHint; self.expiresAt = expiresAt; self.sourceURL = sourceURL
    }
}

public struct CloakPairingQR: Equatable, Hashable, Sendable {
    public let version: Int
    public let invite: String
    public let lanURL, tailscaleURL: URL?
    public let bonjourServiceName, deviceName, fingerprint, spkiPin: String?

    public init(version: Int = 2, invite: String, lanURL: URL?, tailscaleURL: URL?, bonjourServiceName: String? = nil, deviceName: String? = nil, fingerprint: String? = nil, spkiPin: String? = nil) {
        self.version = version; self.invite = invite; self.lanURL = lanURL; self.tailscaleURL = tailscaleURL
        self.bonjourServiceName = bonjourServiceName; self.deviceName = deviceName; self.fingerprint = fingerprint
        self.spkiPin = spkiPin
    }

    public var preferredURL: URL? { lanURL ?? tailscaleURL }
    public var legacyCloakPairURL: URL? {
        guard let tailscaleURL else { return nil }
        var c = URLComponents(); c.scheme = "regentsmobile"; c.host = "cloak-pair"
        var items: [URLQueryItem] = [.init(name: "server", value: tailscaleURL.absoluteString), .init(name: "invite", value: invite)]
        if let spkiPin, !spkiPin.isEmpty { items.append(.init(name: "spki", value: spkiPin)) }
        c.queryItems = items
        return c.url
    }
}

public struct AgentPairingQR: Equatable, Hashable, Sendable {
    public let code: String
    public let agentName: String?
    public let kind: AgentKind?
    public let walletAddress: EVMAddress?

    public init(code: String, agentName: String? = nil, kind: AgentKind? = nil, walletAddress: EVMAddress? = nil) {
        self.code = code; self.agentName = agentName; self.kind = kind; self.walletAddress = walletAddress
    }
}

public struct BasePaymentQR: Equatable, Hashable, Sendable {
    public let recipient: EVMAddress
    public let amountUSDC: BaseUSDC?
    public let chainID: UInt64
    public let memo: String?
    public let rawURI: String

    public init(recipient: EVMAddress, amountUSDC: BaseUSDC?, chainID: UInt64 = BaseChain.chainID, memo: String? = nil, rawURI: String) {
        self.recipient = recipient; self.amountUSDC = amountUSDC; self.chainID = chainID; self.memo = memo; self.rawURI = rawURI
    }
}

private extension RegentUniversalQR {
    static func parseJSONPayload(_ raw: String) throws -> RegentUniversalQR {
        guard let obj = RegentsJSON.decodeFoundationDict(raw) else { throw RegentUniversalQRError.unrecognizedFormat }
        let rawType = stringValue(obj, ["type", "kind", "proto"])?.lowercased()
        let cloakKeys = ["lan", "lanUrl", "lan_url", "server", "tailscale", "tailscaleUrl", "tailscale_url", "bonjour"]

        if ["cloak-pair", "cloak_pair", "cloak-handoff", "cloak_handoff"].contains(rawType)
            || (rawType == nil && stringValue(obj, ["invite"]) != nil && stringValue(obj, cloakKeys) != nil) {
            return .cloakPairing(try buildCloakPairing(
                invite: stringValue(obj, ["invite", "token"]), lanRaw: stringValue(obj, ["lan", "lanUrl", "lan_url"]),
                tsRaw: stringValue(obj, ["server", "tailscale", "tailscaleUrl", "tailscale_url"]),
                bonjourRaw: stringValue(obj, ["bonjour", "bonjourService", "bonjour_service", "serviceName"]),
                nameRaw: stringValue(obj, ["name", "deviceName", "device_name", "device"]),
                fpRaw: stringValue(obj, ["fp", "fingerprint", "deviceId", "device_id"]),
                spkiRaw: stringValue(obj, ["spki", "spkiPin", "spki_pin"]),
                version: intValue(obj, ["v", "version"]) ?? 2
            ))
        }
        if ["regents_qr_auth", "qr_auth", "qr-auth", "regents_device_link", "device_link", "device-link"].contains(rawType)
            || (rawType == nil && stringValue(obj, ["challengeId", "challenge_id"]) != nil) {
            let action: RegentsAuthQR.Action = ((stringValue(obj, ["action"])?.lowercased() ?? rawType)?.contains("link") == true) ? .deviceLink : .signIn
            return .regentsAuth(try buildRegentsAuth(
                challenge: stringValue(obj, ["challengeId", "challenge_id", "challenge"]),
                originRaw: stringValue(obj, ["origin", "originHost", "host"]) ?? "regents.sh",
                targetRaw: stringValue(obj, ["target"]), action: action,
                deviceRaw: stringValue(obj, ["deviceName", "device_name", "device"]),
                locationRaw: stringValue(obj, ["locationHint", "location_hint", "location"]),
                expiresRaw: stringValue(obj, ["expiresAt", "expires_at"]), sourceURL: nil
            ))
        }
        if ["agent_pair", "agent-pair", "agent_pairing", "siwa_pair", "siwa-pair"].contains(rawType) {
            return .agentPairing(try buildAgentPairing(
                code: stringValue(obj, ["code", "pairingCode", "pairing_code"]),
                nameRaw: stringValue(obj, ["name", "agentName", "agent_name"]),
                kindRaw: stringValue(obj, ["kind", "agentKind"]),
                walletRaw: stringValue(obj, ["wallet", "walletAddress", "wallet_address"])
            ))
        }
        if ["aztec_handoff", "aztec-handoff"].contains(rawType) {
            return .aztecHandoff(try buildAztecHandoff(
                rawPayload: raw,
                forbiddenKeys: Set(obj.keys.map { $0.lowercased() }),
                version: intValue(obj, ["v", "version"]) ?? 1,
                sessionIdRaw: stringValue(obj, ["sessionId", "session_id"]),
                actionRaw: stringValue(obj, ["action"]),
                networkRaw: stringValue(obj, ["network"]),
                fpRaw: stringValue(obj, ["fp", "fingerprint"]),
                expiresRaw: stringValue(obj, ["expiresAt", "expires_at"]),
                sourceURL: nil
            ))
        }
        throw RegentUniversalQRError.unrecognizedFormat
    }

    static func parseURLPayload(_ url: URL, raw: String) throws -> RegentUniversalQR? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = c.scheme?.lowercased() else { return nil }
        let host = c.host?.lowercased() ?? "", segs = url.pathComponents.filter { $0 != "/" }, q = queryDictionary(c.queryItems)

        func auth(_ defaultHost: String, _ challenge: String?, _ action: RegentsAuthQR.Action) throws -> RegentsAuthQR {
            try buildRegentsAuth(
                challenge: challenge ?? q["challengeId"] ?? q["challenge_id"] ?? q["challenge"] ?? q["id"],
                originRaw: q["origin"] ?? defaultHost, targetRaw: q["target"],
                action: q["action"]?.lowercased().contains("link") == true ? .deviceLink : action,
                deviceRaw: q["deviceName"] ?? q["device_name"] ?? q["device"],
                locationRaw: q["locationHint"] ?? q["location_hint"] ?? q["location"],
                expiresRaw: q["expiresAt"] ?? q["expires_at"], sourceURL: url
            )
        }
        func cloak() throws -> CloakPairingQR {
            let lanRaw = q["lan"] ?? q["lan_url"], tsRaw = q["server"] ?? q["tailscale"] ?? q["tailscale_url"], bj = q["bonjour"] ?? q["service"]
            return try buildCloakPairing(
                invite: q["invite"] ?? q["token"], lanRaw: lanRaw, tsRaw: tsRaw, bonjourRaw: bj,
                nameRaw: q["name"] ?? q["device"] ?? q["deviceName"], fpRaw: q["fp"] ?? q["fingerprint"],
                spkiRaw: q["spki"] ?? q["spkiPin"] ?? q["spki_pin"],
                version: q["v"].flatMap(Int.init) ?? ((lanRaw != nil || bj != nil) ? 2 : 1)
            )
        }
        func agent(_ pathCode: String?) throws -> AgentPairingQR {
            try buildAgentPairing(code: q["code"] ?? pathCode, nameRaw: q["name"] ?? q["agent"], kindRaw: q["kind"], walletRaw: q["wallet"] ?? q["address"])
        }

        if scheme == "regentsmobile" {
            switch host {
            case "cloak-pair": return .cloakPairing(try cloak())
            case "aztec-handoff":
                return .aztecHandoff(try buildAztecHandoff(
                    rawPayload: raw,
                    forbiddenKeys: Set(q.keys.map { $0.lowercased() }),
                    version: q["v"].flatMap(Int.init) ?? 1,
                    sessionIdRaw: q["sessionId"] ?? q["session_id"] ?? segs.first,
                    actionRaw: q["action"],
                    networkRaw: q["network"],
                    fpRaw: q["fp"] ?? q["fingerprint"],
                    expiresRaw: q["expiresAt"] ?? q["expires_at"],
                    sourceURL: url
                ))
            case "qr-auth", "device-link", "auth": return .regentsAuth(try auth("regents.sh", segs.first, host == "device-link" ? .deviceLink : .signIn))
            case "pair-agent": return .agentPairing(try agent(segs.first))
            case "agents" where segs.first?.lowercased() == "pair": return .agentPairing(try agent(segs.dropFirst().first))
            case "pay", "send": return .basePayment(try parseBasePaymentQuery(q, pathAddress: segs.first, rawURI: raw))
            default: return nil
            }
        }
        if scheme == "cloak" {
            if host == "pair" || host == "cloak-pair" { return .cloakPairing(try cloak()) }
            if host == "aztec-handoff" {
                return .aztecHandoff(try buildAztecHandoff(
                    rawPayload: raw,
                    forbiddenKeys: Set(q.keys.map { $0.lowercased() }),
                    version: q["v"].flatMap(Int.init) ?? 1,
                    sessionIdRaw: q["sessionId"] ?? q["session_id"] ?? segs.first,
                    actionRaw: q["action"],
                    networkRaw: q["network"],
                    fpRaw: q["fp"] ?? q["fingerprint"],
                    expiresRaw: q["expiresAt"] ?? q["expires_at"],
                    sourceURL: url
                ))
            }
        }
        if scheme == "base" {
            let opaque = c.host?.isEmpty == false ? c.host : c.path
            let pathAddr = (opaque?.lowercased() == "pay" || opaque?.lowercased() == "send") ? segs.first : opaque
            return .basePayment(try parseBasePaymentQuery(q, pathAddress: pathAddr, rawURI: raw))
        }
        if scheme == "https" {
            guard c.user == nil, c.password == nil, c.port == nil || c.port == 443 else { throw RegentUniversalQRError.untrustedOrigin(host) }
            let low = segs.map { $0.lowercased() }
            guard isTrustedRegentsHost(host) else {
                if low.contains("qr-auth") || low.contains("device-link") || low.contains("aztec-handoff") {
                    throw RegentUniversalQRError.untrustedOrigin(host)
                }
                return nil
            }
            if low.count >= 2, low[0] == "mobile", ["qr-auth", "device-link", "auth"].contains(low[1]) {
                return .regentsAuth(try auth(host, segs.count >= 3 ? segs[2] : nil, low[1] == "device-link" ? .deviceLink : .signIn))
            }
            if let first = low.first, ["qr-auth", "device-link", "link"].contains(first) {
                return .regentsAuth(try auth(host, segs.count >= 2 ? segs[1] : nil, first == "qr-auth" ? .signIn : .deviceLink))
            }
            if low.count >= 2, low[0] == "auth" || low[0] == "login", ["qr", "device", "link"].contains(low[1]) {
                return .regentsAuth(try auth(host, segs.count >= 3 ? segs[2] : nil, low[1] == "qr" ? .signIn : .deviceLink))
            }
            if (low.count >= 2 && low[0] == "mobile" && low[1] == "pair-agent") || low.first == "pair" || low.first == "pair-agent" {
                let idx = low.first == "mobile" ? 2 : 1
                return .agentPairing(try agent(segs.count > idx ? segs[idx] : nil))
            }
            if low.count >= 2, low[0] == "mobile", low[1] == "aztec-handoff" {
                return .aztecHandoff(try buildAztecHandoff(
                    rawPayload: raw,
                    forbiddenKeys: Set(q.keys.map { $0.lowercased() }),
                    version: q["v"].flatMap(Int.init) ?? 1,
                    sessionIdRaw: q["sessionId"] ?? q["session_id"] ?? (segs.count >= 3 ? segs[2] : nil),
                    actionRaw: q["action"],
                    networkRaw: q["network"],
                    fpRaw: q["fp"] ?? q["fingerprint"],
                    expiresRaw: q["expiresAt"] ?? q["expires_at"],
                    sourceURL: url
                ))
            }
        }
        return nil
    }

    static func buildCloakPairing(invite: String?, lanRaw: String?, tsRaw: String?, bonjourRaw: String?, nameRaw: String?, fpRaw: String?, spkiRaw: String? = nil, version: Int) throws -> CloakPairingQR {
        guard let invite, CloakEndpointValidator.isValidInviteToken(invite) else { throw RegentUniversalQRError.invalidCloakInvite }
        let lanURL = try lanRaw.map { raw -> URL in
            guard let url = CloakEndpointValidator.validatedLANOrigin(raw) else { throw RegentUniversalQRError.untrustedCloakEndpoint(raw) }
            return url
        }
        let tsURL = try tsRaw.map { raw -> URL in
            guard let url = CloakEndpointValidator.validatedTailscaleOrigin(raw) else { throw RegentUniversalQRError.untrustedCloakEndpoint(raw) }
            return url
        }
        let bonjour = sanitizedOptionalLabel(bonjourRaw)
        guard lanURL != nil || tsURL != nil || bonjour != nil else { throw RegentUniversalQRError.missingCloakEndpoint }
        let spkiPin = sanitizedSPKIPin(spkiRaw)
        return CloakPairingQR(version: version, invite: invite, lanURL: lanURL, tailscaleURL: tsURL, bonjourServiceName: bonjour, deviceName: sanitizedOptionalLabel(nameRaw), fingerprint: sanitizedFingerprint(fpRaw), spkiPin: spkiPin)
    }

    static func sanitizedSPKIPin(_ value: String?) -> String? {
        guard let trimmed = value?.trimmedOrNil, trimmed.count <= 128 else { return nil }
        let raw = trimmed.hasPrefix("sha256/") ? String(trimmed.dropFirst("sha256/".count)) : trimmed
        if raw.count == 64 && raw.isASCIIHex { return "sha256/\(raw.lowercased())" }
        if let decoded = Data(base64Encoded: raw), decoded.count == 32 { return "sha256/\(decoded.base64EncodedString())" }
        return nil
    }

    static func buildRegentsAuth(challenge: String?, originRaw: String, targetRaw: String?, action: RegentsAuthQR.Action, deviceRaw: String?, locationRaw: String?, expiresRaw: String?, sourceURL: URL?) throws -> RegentsAuthQR {
        guard let challenge, isValidASCIIID(challenge, min: 6, max: 256, extra: [0x2E]) else { throw RegentUniversalQRError.invalidChallengeID }
        let originHost = try validateRegentsOriginHost(originRaw), targetLow = targetRaw?.lowercased()
        let target: RegentsAuthQR.Target = (targetLow == "cloak_mac" || targetLow == "cloak-mac") ? .cloakMac : .regentsWeb
        return RegentsAuthQR(challengeID: challenge, action: action, target: target, originHost: originHost, deviceName: sanitizedOptionalLabel(deviceRaw), locationHint: sanitizedOptionalLabel(locationRaw), expiresAt: RegentsTimestamp.parse(expiresRaw), sourceURL: sourceURL)
    }

    static func buildAgentPairing(code: String?, nameRaw: String?, kindRaw: String?, walletRaw: String?) throws -> AgentPairingQR {
        guard let code, isValidASCIIID(code, min: 4, max: 64) else { throw RegentUniversalQRError.invalidAgentPairingCode }
        let wallet = try walletRaw.map { raw -> EVMAddress in
            guard let parsed = EVMAddress(raw) else { throw RegentUniversalQRError.invalidEVMAddress }
            return parsed
        }
        return AgentPairingQR(code: code, agentName: sanitizedOptionalLabel(nameRaw), kind: kindRaw.flatMap { AgentKind(rawValue: $0.lowercased()) }, walletAddress: wallet)
    }

    static func buildAztecHandoff(
        rawPayload: String,
        forbiddenKeys: Set<String>,
        version: Int,
        sessionIdRaw: String?,
        actionRaw: String?,
        networkRaw: String?,
        fpRaw: String?,
        expiresRaw: String?,
        sourceURL: URL?
    ) throws -> AztecHandoffQR {
        guard version == 1 else {
            throw RegentUniversalQRError.invalidAztecHandoff("Unsupported Aztec handoff QR version (\(version)).")
        }
        let disallowedFields: Set<String> = [
            "proof", "proofpayloadbase64", "cookie", "iban", "authorization",
            "token", "secret", "password", "amount", "fiatamountminor",
        ]
        if let leakedKey = forbiddenKeys.first(where: { disallowedFields.contains($0) }) {
            throw RegentUniversalQRError.invalidAztecHandoff("Refused Aztec handoff QR carrying unexpected sensitive field (\(leakedKey)).")
        }
        if let pii = CloakBankingPIIGuard.scan(rawPayload).first {
            throw RegentUniversalQRError.invalidAztecHandoff("Refused Aztec handoff QR containing sensitive data (\(pii)).")
        }
        guard let sessionId = sessionIdRaw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              isValidASCIIID(sessionId, min: 6, max: 128) else {
            throw RegentUniversalQRError.invalidAztecHandoff("This Aztec handoff QR is missing a valid sessionId.")
        }
        guard let action = CloakAztecHandoffAction.parse(actionRaw) else {
            throw RegentUniversalQRError.invalidAztecHandoff("This Aztec handoff QR has an unrecognized action.")
        }
        let network = CloakAztecNetwork.parse(networkRaw)
        guard network.isPreviewSafe else {
            let label = networkRaw?.trimmedOrNil ?? "unknown"
            throw RegentUniversalQRError.invalidAztecHandoff("Blocked Aztec handoff for network “\(label)”. Only Sandbox and Testnet preview networks are allowed.")
        }
        let fingerprint: String?
        if let fpTrimmed = fpRaw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !fpTrimmed.isEmpty {
            guard CloakBonjourTXTRecord.isValidFingerprint(fpTrimmed) else {
                throw RegentUniversalQRError.invalidAztecHandoff("This Aztec handoff QR has an invalid desktop fingerprint.")
            }
            fingerprint = fpTrimmed
        } else {
            fingerprint = nil
        }
        let expiresAt: Date?
        if let expTrimmed = expiresRaw?.trimmedOrNil {
            guard let parsed = RegentsTimestamp.parse(expTrimmed) else {
                throw RegentUniversalQRError.invalidAztecHandoff("This Aztec handoff QR has an invalid expiresAt timestamp.")
            }
            expiresAt = parsed
        } else {
            expiresAt = nil
        }
        return AztecHandoffQR(
            version: version,
            sessionId: sessionId,
            action: action,
            network: network,
            desktopFingerprint: fingerprint,
            expiresAt: expiresAt,
            sourceURL: sourceURL
        )
    }

    static func parsePrefixedAgentCode(_ raw: String) throws -> AgentPairingQR? {
        let lowered = raw.lowercased()
        for prefix in ["siwa:", "regent-pair:", "regents-pair:"] where lowered.hasPrefix(prefix) {
            let code = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidASCIIID(code, min: 4, max: 64) else { throw RegentUniversalQRError.invalidAgentPairingCode }
            return AgentPairingQR(code: code)
        }
        return nil
    }

    static func parseBareAgentPairingCode(_ raw: String) -> AgentPairingQR? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ (3...6).contains($0.count) && $0.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) } }) else { return nil }
        return AgentPairingQR(code: raw)
    }

    static func parseBasePaymentQuery(_ query: [String: String], pathAddress: String?, rawURI: String) throws -> BasePaymentQR {
        if let rawChain = query["chainId"] ?? query["chain_id"] {
            guard let chainID = UInt64(rawChain) else { throw RegentUniversalQRError.unsupportedChain(0) }
            guard chainID == BaseChain.chainID else { throw RegentUniversalQRError.unsupportedChain(chainID) }
        }
        guard let rawAddr = query["to"] ?? query["address"] ?? pathAddress, let recipient = EVMAddress(rawAddr) else { throw RegentUniversalQRError.invalidEVMAddress }
        return BasePaymentQR(recipient: recipient, amountUSDC: try parseQueryUSDCAmount(query), chainID: BaseChain.chainID, memo: sanitizedOptionalLabel(query["memo"] ?? query["note"] ?? query["label"]), rawURI: rawURI)
    }

    static func parseEIP681(_ raw: String) throws -> BasePaymentQR {
        let qSplit = String(raw.dropFirst("ethereum:".count)).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pSplit = qSplit[0].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        var targetSeg = String(pSplit[0])
        if targetSeg.lowercased().hasPrefix("pay-") { targetSeg = String(targetSeg.dropFirst(4)) }
        let cSplit = targetSeg.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        var chainID = BaseChain.chainID
        if cSplit.count == 2 {
            guard let parsed = UInt64(cSplit[1]) else { throw RegentUniversalQRError.unsupportedChain(0) }
            guard parsed == BaseChain.chainID else { throw RegentUniversalQRError.unsupportedChain(parsed) }
            chainID = parsed
        }
        guard let targetAddr = EVMAddress(String(cSplit[0])) else { throw RegentUniversalQRError.invalidEVMAddress }
        let query = queryDictionary(qSplit.count == 2 ? URLComponents(string: "https://eip681.local/?" + qSplit[1])?.queryItems : nil)
        let memo = sanitizedOptionalLabel(query["memo"] ?? query["note"] ?? query["label"])
        if pSplit.count == 2, !pSplit[1].isEmpty {
            guard pSplit[1].lowercased() == "transfer" else { throw RegentUniversalQRError.unrecognizedFormat }
            guard targetAddr.lowercased == BaseChain.usdcContract.lowercased() else { throw RegentUniversalQRError.unsupportedToken(targetAddr.rawValue) }
            guard let recipientRaw = query["address"], let recipient = EVMAddress(recipientRaw) else { throw RegentUniversalQRError.invalidEVMAddress }
            return BasePaymentQR(recipient: recipient, amountUSDC: try query["uint256"].map(parseUint256MicroUSDC), chainID: chainID, memo: memo, rawURI: raw)
        }
        return BasePaymentQR(recipient: targetAddr, amountUSDC: try parseQueryUSDCAmount(query), chainID: chainID, memo: memo, rawURI: raw)
    }

    static func parseQueryUSDCAmount(_ query: [String: String]) throws -> BaseUSDC? {
        if let rawAmount = query["amount"] ?? query["usdc"] {
            guard let parsed = BaseUSDC.parse(rawAmount, allowZero: false) else { throw RegentUniversalQRError.invalidAmount }
            return parsed
        }
        return try (query["uint256"] ?? query["amountRaw"]).map(parseUint256MicroUSDC)
    }

    static func parseUint256MicroUSDC(_ raw: String) throws -> BaseUSDC {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { throw RegentUniversalQRError.invalidAmount }
        if trimmed.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
            guard let units = UInt64(trimmed), units > 0 else { throw RegentUniversalQRError.invalidAmount }
            return BaseUSDC(microUnits: units)
        }
        let parts = trimmed.lowercased().split(separator: "e", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let exponent = Int(parts[1].hasPrefix("+") ? String(parts[1].dropFirst()) : String(parts[1])), (0...18).contains(exponent) else {
            throw RegentUniversalQRError.invalidAmount
        }
        let dec = parts[0].split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard dec.count <= 2 else { throw RegentUniversalQRError.invalidAmount }
        let whole = String(dec[0]), frac = dec.count == 2 ? String(dec[1]) : ""
        guard !whole.isEmpty || !frac.isEmpty, whole.utf8.allSatisfy({ (0x30...0x39).contains($0) }), frac.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
            throw RegentUniversalQRError.invalidAmount
        }
        let combined = whole + frac, shift = exponent - frac.count
        let digits: String
        if shift >= 0 { digits = combined + String(repeating: "0", count: shift) }
        else {
            let drop = -shift
            guard drop < combined.count, combined.suffix(drop).allSatisfy({ $0 == "0" }) else { throw RegentUniversalQRError.invalidAmount }
            digits = String(combined.dropLast(drop))
        }
        guard let units = UInt64(digits.drop { $0 == "0" }), units > 0 else { throw RegentUniversalQRError.invalidAmount }
        return BaseUSDC(microUnits: units)
    }

    static func hasNonEmptySubdomain(_ host: String, suffix: String) -> Bool {
        guard host.hasSuffix(suffix), host.count > suffix.count else { return false }
        let prefix = host.dropLast(suffix.count)
        return !prefix.isEmpty && !prefix.hasPrefix(".") && !prefix.hasSuffix(".")
    }

    static func isTrustedRegentsHost(_ host: String) -> Bool {
        let low = host.lowercased()
        return low == "regents.sh" || hasNonEmptySubdomain(low, suffix: ".regents.sh") || low == "regents-mobile-server.fly.dev"
    }

    static func validateRegentsOriginHost(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String
        if trimmed.contains("://") {
            guard let c = URLComponents(string: trimmed), c.scheme?.lowercased() == "https",
                  c.user == nil, c.password == nil, c.port == nil || c.port == 443,
                  c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
                  let parsed = c.host?.lowercased(), !parsed.isEmpty else {
                throw RegentUniversalQRError.untrustedOrigin(trimmed.lowercased())
            }
            host = parsed
        } else {
            guard !trimmed.isEmpty, !trimmed.contains(where: { "@/?#:".contains($0) || $0.isWhitespace }) else {
                throw RegentUniversalQRError.untrustedOrigin(trimmed.lowercased())
            }
            host = trimmed.lowercased()
        }
        guard isTrustedRegentsHost(host) else {
            throw RegentUniversalQRError.untrustedOrigin(host)
        }
        return host
    }

    static func isValidASCIIID(_ value: String, min: Int, max: Int, extra: [UInt8] = []) -> Bool {
        (min...max).contains(value.utf8.count) && value.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F || extra.contains($0)
        }
    }

    static func sanitizedOptionalLabel(_ value: String?) -> String? { value?.trimmedOrNil.map { String($0.prefix(120)) } }

    static func sanitizedFingerprint(_ value: String?) -> String? {
        guard let trimmed = value?.trimmedOrNil, isValidASCIIID(trimmed, min: 1, max: 64, extra: [0x3A]) else { return nil }
        return trimmed
    }

    static func queryDictionary(_ items: [URLQueryItem]?) -> [String: String] {
        (items ?? []).reduce(into: [:]) { if let v = $1.value, !v.isEmpty { $0[$1.name] = v } }
    }

    static func stringValue(_ object: [String: Any], _ keys: [String]) -> String? {
        keys.lazy.compactMap { (object[$0] as? String)?.trimmedOrNil }.first
    }

    static func intValue(_ object: [String: Any], _ keys: [String]) -> Int? {
        for key in keys {
            if let v = object[key] as? Int { return v }
            if let s = object[key] as? String, let v = Int(s) { return v }
        }
        return nil
    }
}
