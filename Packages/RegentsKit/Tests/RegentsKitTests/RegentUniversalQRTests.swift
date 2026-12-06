import Foundation
import RegentsCore
import Testing

@Suite("RegentUniversalQR")
struct RegentUniversalQRTests {
    private static let sampleRecipient = "0x1111111111111111111111111111111111111111"
    private static let sampleUSDC = BaseChain.usdcContract

    // MARK: - (a) regents.sh Web / Device Sign-In & Link QR

    @Test("Parses regents.sh HTTPS QR sign-in and device-link URLs")
    func parsesRegentsHTTPSAuthQR() throws {
        let signInRaw = "https://regents.sh/mobile/qr-auth/chal_9f82ab10?deviceName=MacBook%20Pro&locationHint=New%20York&target=regents_web"
        let parsed = try RegentUniversalQR.parse(signInRaw)
        guard case .regentsAuth(let auth) = parsed else {
            Issue.record("Expected .regentsAuth, got \(parsed)")
            return
        }
        #expect(auth.challengeID == "chal_9f82ab10")
        #expect(auth.action == .signIn)
        #expect(auth.target == .regentsWeb)
        #expect(auth.originHost == "regents.sh")
        #expect(auth.deviceName == "MacBook Pro")
        #expect(auth.locationHint == "New York")
        #expect(parsed.kindLabel == "Web Sign-In")

        let linkRaw = "https://regents.sh/device-link/link_abc123?device=Cloak%20Studio&target=cloak_mac"
        let parsedLink = try RegentUniversalQR.parse(linkRaw)
        guard case .regentsAuth(let link) = parsedLink else {
            Issue.record("Expected .regentsAuth for device link")
            return
        }
        #expect(link.challengeID == "link_abc123")
        #expect(link.action == .deviceLink)
        #expect(link.target == .cloakMac)
        #expect(link.deviceName == "Cloak Studio")
    }

    @Test("Parses regentsmobile:// and JSON regents QR auth payloads")
    func parsesCustomSchemeAndJSONAuthQR() throws {
        let schemeQR = try RegentUniversalQR.parse("regentsmobile://qr-auth/chal_xyz789?origin=regents.sh&device=Chrome%20on%20macOS")
        guard case .regentsAuth(let auth1) = schemeQR else {
            Issue.record("Expected .regentsAuth")
            return
        }
        #expect(auth1.challengeID == "chal_xyz789")
        #expect(auth1.deviceName == "Chrome on macOS")

        let json = """
        {"type":"regents_qr_auth","challengeId":"chal_json_01","target":"regents_web","origin":"regents.sh","deviceName":"Safari","expiresAt":"2026-12-06T23:30:00Z"}
        """
        let jsonQR = try RegentUniversalQR.parse(json)
        guard case .regentsAuth(let auth2) = jsonQR else {
            Issue.record("Expected .regentsAuth from JSON")
            return
        }
        #expect(auth2.challengeID == "chal_json_01")
        #expect(auth2.deviceName == "Safari")
        #expect(auth2.expiresAt != nil)
    }

    @Test("Rejects untrusted sign-in origins")
    func rejectsUntrustedSignInOrigin() {
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("https://evil-regents.sh/qr-auth/chal_123456")
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://qr-auth/chal_123456?origin=phishing.example.com")
        }
    }

    // MARK: - (b) Cloak Mac Pairing Invite QR (LAN + Tailscale URL & JSON)

    @Test("Parses Cloak Mac v2 dual-endpoint LAN + Tailscale URL matching Cloak companion contract")
    func parsesCloakV2DualEndpointURL() throws {
        let raw = "regentsmobile://cloak-pair?v=2&invite=abcDEF1234567890_-xyz&lan=http://192.168.1.42:17654&server=https://studio.tailnet-abc.ts.net:8443&bonjour=StudioMac&name=Sean%20Studio&fp=0123456789abcdef"
        let parsed = try RegentUniversalQR.parse(raw)
        guard case .cloakPairing(let cloak) = parsed else {
            Issue.record("Expected .cloakPairing, got \(parsed)")
            return
        }
        #expect(cloak.version == 2)
        #expect(cloak.invite == "abcDEF1234567890_-xyz")
        #expect(cloak.lanURL?.absoluteString == "http://192.168.1.42:17654")
        #expect(cloak.tailscaleURL?.absoluteString == "https://studio.tailnet-abc.ts.net:8443")
        #expect(cloak.preferredURL == cloak.lanURL)
        #expect(cloak.bonjourServiceName == "StudioMac")
        #expect(cloak.deviceName == "Sean Studio")
        #expect(cloak.fingerprint == "0123456789abcdef")
        #expect(cloak.legacyCloakPairURL != nil)
    }

    @Test("Parses Cloak Mac v2 JSON payload and legacy Tailscale-only URL")
    func parsesCloakJSONAndLegacyURL() throws {
        let json = """
        {"v":2,"type":"cloak-pair","invite":"token_987654","lan":"http://10.0.0.14:17654","server":"https://mini.tail123.ts.net","bonjour":"MacMini","name":"Mac Mini","fp":"aabbccdd11223344"}
        """
        let fromJSON = try RegentUniversalQR.parse(json)
        guard case .cloakPairing(let cloak1) = fromJSON else {
            Issue.record("Expected .cloakPairing from JSON")
            return
        }
        #expect(cloak1.lanURL?.host == "10.0.0.14")
        #expect(cloak1.tailscaleURL?.host == "mini.tail123.ts.net")
        #expect(cloak1.deviceName == "Mac Mini")

        let legacy = "regentsmobile://cloak-pair?server=https://laptop.tail99.ts.net&invite=legacyToken_1"
        let fromLegacy = try RegentUniversalQR.parse(legacy)
        guard case .cloakPairing(let cloak2) = fromLegacy else {
            Issue.record("Expected .cloakPairing from legacy URL")
            return
        }
        #expect(cloak2.version == 1)
        #expect(cloak2.lanURL == nil)
        #expect(cloak2.tailscaleURL?.host == "laptop.tail99.ts.net")
    }

    @Test("Rejects Cloak pairing QRs with public HTTP LAN hosts or non-ts.net servers")
    func rejectsUntrustedCloakEndpoints() {
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://cloak-pair?v=2&invite=validToken&lan=http://8.8.8.8:17654")
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://cloak-pair?v=2&invite=validToken&server=https://attacker.com")
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://cloak-pair?v=2&invite=validToken")
        }
    }

    // MARK: - (c) Agent Pairing Code QR

    @Test("Parses agent pairing QRs from URL, JSON, prefixed string, and structured bare code")
    func parsesAgentPairingQRs() throws {
        let fromURL = try RegentUniversalQR.parse("regentsmobile://pair-agent?code=ABCD-EFGH&name=Muse%20Alpha&kind=muse&wallet=\(Self.sampleRecipient)")
        guard case .agentPairing(let agent1) = fromURL else {
            Issue.record("Expected .agentPairing from URL")
            return
        }
        #expect(agent1.code == "ABCD-EFGH")
        #expect(agent1.agentName == "Muse Alpha")
        #expect(agent1.kind == .muse)
        #expect(agent1.walletAddress?.lowercased == Self.sampleRecipient.lowercased())

        let fromJSON = try RegentUniversalQR.parse(#"{"type":"siwa_pair","code":"WXYZ-1234","name":"Hermes","kind":"hermes"}"#)
        guard case .agentPairing(let agent2) = fromJSON else {
            Issue.record("Expected .agentPairing from JSON")
            return
        }
        #expect(agent2.code == "WXYZ-1234")
        #expect(agent2.kind == .hermes)

        let fromPrefix = try RegentUniversalQR.parse("SIWA:MUSE-7742")
        guard case .agentPairing(let agent3) = fromPrefix else {
            Issue.record("Expected .agentPairing from SIWA prefix")
            return
        }
        #expect(agent3.code == "MUSE-7742")

        let fromBare = try RegentUniversalQR.parse("K9M2-P4Q8")
        guard case .agentPairing(let agent4) = fromBare else {
            Issue.record("Expected .agentPairing from bare structured code")
            return
        }
        #expect(agent4.code == "K9M2-P4Q8")
    }

    // MARK: - (d) Base EVM Address & EIP-681 Payment Request URI

    @Test("Parses bare Base address and plain ethereum: URI")
    func parsesBareAddressAndEthereumURI() throws {
        let bare = try RegentUniversalQR.parse(Self.sampleRecipient)
        guard case .basePayment(let p1) = bare else {
            Issue.record("Expected .basePayment")
            return
        }
        #expect(p1.recipient.lowercased == Self.sampleRecipient.lowercased())
        #expect(p1.amountUSDC == nil)
        #expect(p1.chainID == BaseChain.chainID)

        let eipPlain = try RegentUniversalQR.parse("ethereum:pay-\(Self.sampleRecipient)@8453")
        guard case .basePayment(let p2) = eipPlain else {
            Issue.record("Expected .basePayment for pay- prefix")
            return
        }
        #expect(p2.recipient.lowercased == Self.sampleRecipient.lowercased())
        #expect(p2.chainID == 8453)
    }

    @Test("Parses EIP-681 Base USDC ERC-20 transfer URI with integer and scientific uint256")
    func parsesEIP681BaseUSDCTransfer() throws {
        let intURI = "ethereum:\(Self.sampleUSDC)@8453/transfer?address=\(Self.sampleRecipient)&uint256=25000000&memo=Coffee"
        let p1 = try RegentUniversalQR.parse(intURI)
        guard case .basePayment(let transfer1) = p1 else {
            Issue.record("Expected .basePayment")
            return
        }
        #expect(transfer1.recipient.lowercased == Self.sampleRecipient.lowercased())
        #expect(transfer1.amountUSDC == BaseUSDC(microUnits: 25_000_000))
        #expect(transfer1.memo == "Coffee")

        let sciURI = "ethereum:\(Self.sampleUSDC)@8453/transfer?address=\(Self.sampleRecipient)&uint256=1.25e6"
        let p2 = try RegentUniversalQR.parse(sciURI)
        guard case .basePayment(let transfer2) = p2 else {
            Issue.record("Expected .basePayment for scientific notation")
            return
        }
        #expect(transfer2.amountUSDC == BaseUSDC(microUnits: 1_250_000))
    }

    @Test("Rejects non-Base chain IDs, unknown ERC-20 contracts, and invalid payloads", arguments: [
        "",
        "   ",
        "not a qr code at all",
        "ethereum:0x1111111111111111111111111111111111111111@1",
        "ethereum:0x1111111111111111111111111111111111111111@137",
        "ethereum:0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48@8453/transfer?address=0x1111111111111111111111111111111111111111&uint256=1000000",
        "ethereum:0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913@8453/transfer?address=0x1111111111111111111111111111111111111111&uint256=0",
        "ethereum:0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913@8453/transfer?address=0x1111111111111111111111111111111111111111&uint256=-5",
    ])
    func rejectsInvalidOrUnsupportedPayloads(payload: String) {
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse(payload)
        }
    }
}
