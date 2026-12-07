import CryptoKit
import Foundation
import RegentsCore
import Testing

@Suite("CloakCompanion")
struct CloakCompanionTests {
    @Test("CloakPairingInvite parses v2 URL with LAN + Tailscale, LAN-only, Tailscale-only, and JSON QR formats")
    func pairingInviteParsing() throws {
        let dualURL = "regentsmobile://cloak-pair?v=2&invite=AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde&lan=http://192.168.1.42:17654&server=https://macbook.tail1234.ts.net:8443&bonjour=Seans-MacBook&name=Sean%E2%80%99s%20MacBook&fp=0123456789abcdef"
        let parsed = try CloakPairingInvite.parse(dualURL)
        #expect(parsed.version == 2)
        #expect(parsed.lanOrigin?.absoluteString == "http://192.168.1.42:17654")
        #expect(parsed.tailscaleOrigin?.absoluteString == "https://macbook.tail1234.ts.net:8443")
        #expect(parsed.bonjourServiceName == "Seans-MacBook")
        #expect(parsed.deviceName == "Sean’s MacBook")
        #expect(parsed.fingerprint == "0123456789abcdef")

        // LAN-only QR JSON
        let jsonPayload = """
        {"v":2,"type":"cloak-pair","invite":"Token_12345","lan":"http://10.0.0.18:17654","name":"Studio Mac","fp":"abcdef0123456789"}
        """
        let fromJSON = try CloakPairingInvite.parse(jsonPayload)
        #expect(fromJSON.lanOrigin?.absoluteString == "http://10.0.0.18:17654")
        #expect(fromJSON.tailscaleOrigin == nil)
        #expect(fromJSON.deviceName == "Studio Mac")

        // Reject public non-private LAN host and non-Tailscale remote server
        #expect(throws: CloakCompanionValidationError.self) {
            _ = try CloakPairingInvite.parse("regentsmobile://cloak-pair?v=2&invite=abc123&lan=http://8.8.8.8:17654")
        }
        #expect(throws: CloakCompanionValidationError.self) {
            _ = try CloakPairingInvite.parse("regentsmobile://cloak-pair?v=2&invite=abc123&server=https://evil.example.com")
        }
    }

    @Test("CloakBonjourTXTRecord parses _cloak-handoff._tcp metadata and CloakPairedMacEndpoint prefers LAN before Tailscale")
    func bonjourAndEndpointResolution() throws {
        let txt = try #require(CloakBonjourTXTRecord.parse([
            "v": "2",
            "proto": "cloak-handoff",
            "device": "MacBook Pro",
            "fp": "0011223344556677",
            "ts": "https://mbp.tail99.ts.net:8443",
            "caps": "wallets,approvals,guardian,chat,screenshots,transfers",
        ]))
        #expect(txt.version == 2)
        #expect(txt.deviceName == "MacBook Pro")
        #expect(txt.tailscaleOrigin?.absoluteString == "https://mbp.tail99.ts.net:8443")
        #expect(txt.capabilities.contains("wallets"))
        #expect(txt.capabilities.contains("guardian"))

        let paired = CloakPairedMacEndpoint(
            deviceName: "MacBook Pro",
            fingerprint: "0011223344556677",
            bonjourServiceName: "MacBook-Pro",
            lanOrigin: URL(string: "http://192.168.1.10:17654"),
            tailscaleOrigin: URL(string: "https://mbp.tail99.ts.net:8443"),
            token: "secret-device-token",
            confirmed: true
        )
        let discovered = CloakDiscoveredMac(
            serviceName: "MacBook-Pro",
            lanOrigin: try #require(URL(string: "http://192.168.1.99:17654")),
            txt: txt
        )

        let lanFirst = paired.resolvedCandidates(discoveredMacs: [discovered], preferLAN: true)
        #expect(lanFirst.count == 3)
        #expect(lanFirst[0].origin.absoluteString == "http://192.168.1.99:17654")
        #expect(lanFirst[0].route == .lan)
        #expect(lanFirst[0].source == .bonjourLive)
        #expect(lanFirst[1].origin.absoluteString == "http://192.168.1.10:17654")
        #expect(lanFirst[1].source == .pairedLAN)
        #expect(lanFirst[2].origin.absoluteString == "https://mbp.tail99.ts.net:8443")
        #expect(lanFirst[2].route == .tailscale)

        // Failover when preferLAN is false puts Tailscale first
        let remoteFirst = paired.resolvedCandidates(discoveredMacs: [discovered], preferLAN: false)
        #expect(remoteFirst.first?.route == .tailscale)
    }

    @Test("CloakCompanionSignatureVerifier verifies HMAC-SHA256 with cloak-companion-sig-v1 key derivation")
    func responseSignatureVerification() {
        let body = Data(#"{"version":1,"totalSpendableMicroUSD":16000000}"#.utf8)
        let token = "device-bearer-token-32-bytes-url-safe"
        let header = CloakCompanionSignatureVerifier.signHeaderValue(body: body, bearerToken: token)

        #expect(header.hasPrefix("hmac-sha256="))
        #expect(CloakCompanionSignatureVerifier.verify(headerValue: header, body: body, bearerToken: token))
        #expect(!CloakCompanionSignatureVerifier.verify(headerValue: header, body: Data("tampered".utf8), bearerToken: token))
        #expect(!CloakCompanionSignatureVerifier.verify(headerValue: header, body: body, bearerToken: "wrong-token"))
        #expect(!CloakCompanionSignatureVerifier.verify(headerValue: nil, body: body, bearerToken: token))
    }

    @Test("CloakLocalWalletsSummary decodes Cloak Mac v2 JSON, extracts Base refill targets, and blocks leaked secrets")
    func localWalletsSummaryDecodingAndRedaction() throws {
        let json = """
        {
          "version": 1,
          "generatedAt": "2026-12-06T18:10:00Z",
          "deviceName": "MacBook Pro",
          "securityProfile": "localOnly",
          "totalSpendableMicroUSD": 16500000,
          "formattedTotalUSD": "$16.50",
          "isLowBalance": false,
          "boundless": {
            "status": "ready",
            "chainID": 4217,
            "network": "Tempo",
            "asset": "USDC.e",
            "depositAddress": "0x1111111111111111111111111111111111111111",
            "walletBalanceMicroUSD": 2000000,
            "activeDepositMicroUSD": 3000000,
            "totalMicroUSD": 5000000,
            "canRefill": true
          },
          "surplus": {
            "status": "ready",
            "billingMode": "wallet",
            "chainID": 8453,
            "network": "Base",
            "asset": "USDC",
            "depositAddress": "0x2222222222222222222222222222222222222222",
            "walletBalanceMicroUSD": 4500000,
            "apiCreditMicroUSD": 0,
            "totalMicroUSD": 4500000,
            "canRefill": true
          },
          "venice": {
            "status": "low",
            "billingMode": "wallet",
            "chainID": 8453,
            "network": "Base",
            "asset": "USDC",
            "depositAddress": "0x3333333333333333333333333333333333333333",
            "walletBalanceMicroUSD": 1000000,
            "usdCreditMicroUSD": 4000000,
            "diemCreditMicroUSD": 2000000,
            "totalMicroUSD": 7000000,
            "canRefill": true
          },
          "arc": {
            "status": "idle",
            "chainID": 5042,
            "network": "Arc",
            "asset": "USDC",
            "depositAddress": "0x4444444444444444444444444444444444444444",
            "erc20BalanceMicroUSD": 0,
            "gatewayBalanceMicroUSD": 0,
            "totalMicroUSD": 0,
            "pendingCCTPBurns": 0,
            "bridgeAvailable": true,
            "canRefill": true
          },
          "shielded": {
            "status": "ready",
            "network": "Ethereum",
            "chainID": 1,
            "torPosture": "connected",
            "noteCount": 3,
            "shieldedBalanceText": "0.42 ETH",
            "isAvailable": true
          }
        }
        """

        let summary = try JSONDecoder().decode(CloakLocalWalletsSummary.self, from: Data(json.utf8))
        try summary.validateRedaction()

        #expect(summary.totalSpendableUSDC == BaseUSDC(microUnits: 16_500_000))
        #expect(summary.securityProfile == .localOnly)
        #expect(summary.venice.status == .low)
        #expect(summary.shielded.torPosture == .connected)
        #expect(summary.shielded.noteCount == 3)
        #expect(summary.refillTargets.count == 4)
        #expect(summary.primaryBaseRefillTarget?.rail == .surplus)
        #expect(summary.primaryBaseRefillTarget?.supportsDirectBaseUSDCRefill == true)
        #expect(summary.refillTargets.first(where: { $0.rail == .boundless })?.supportsDirectBaseUSDCRefill == false)

        // Ensure local path leak is rejected by validateRedaction
        let leaky = CloakLocalWalletsSummary(
            generatedAt: summary.generatedAt,
            deviceName: "/Users/sean/Library/Cloak",
            securityProfile: .localOnly,
            totalSpendableMicroUSD: 0,
            formattedTotalUSD: "$0.00",
            isLowBalance: false,
            boundless: summary.boundless,
            surplus: summary.surplus,
            venice: summary.venice,
            arc: summary.arc,
            shielded: summary.shielded
        )
        #expect(throws: CloakCompanionValidationError.self) {
            try leaky.validateRedaction()
        }
    }

    @Test("CloakRemoteApprovalRequest decodes pending approval and enforces biometric gate on approval decision")
    func remoteApprovalDecisionSafety() throws {
        let id = UUID()
        let json = """
        {
          "approvals": [{
            "id": "\(id.uuidString)",
            "kind": "arc_bridge",
            "title": "Bridge 150 USDC via Arc",
            "summary": "Move 150.00 USDC from Arc Gateway to Base",
            "amountMicroUSD": 150000000,
            "formattedAmount": "$150.00 USDC",
            "sourceRail": "arc",
            "destinationRail": "base",
            "destinationAddress": "0x71C9000000000000000000000000000000004F2A",
            "reason": "Exceeds $50 daily auto-approve threshold",
            "deviceName": "MacBook Pro",
            "status": "pending",
            "createdAt": "2026-12-06T18:00:00Z",
            "expiresAt": "2026-12-06T18:10:00Z",
            "challengeNonce": "nonce-abc-123"
          }]
        }
        """

        let decoded = try JSONDecoder().decode(CloakPendingApprovalsResponse.self, from: Data(json.utf8))
        let approval = try #require(decoded.approvals.first)
        #expect(approval.id == id)
        #expect(approval.kind == .arcBridge)
        #expect(approval.amountUSDC == BaseUSDC(microUnits: 150_000_000))
        #expect(approval.destinationShortDisplay == "0x71C9…4F2A")

        // Approving without biometric verification MUST fail closed
        #expect(throws: CloakCompanionValidationError.biometricVerificationRequired) {
            _ = try CloakRemoteApprovalDecisionRequest(
                decision: .approved,
                challengeNonce: approval.challengeNonce,
                biometricVerified: false,
                decidedByDevice: "iPhone"
            )
        }

        // Rejecting without biometrics is permitted
        let rejected = try CloakRemoteApprovalDecisionRequest(
            decision: .rejected,
            challengeNonce: approval.challengeNonce,
            biometricVerified: false,
            decidedByDevice: "iPhone",
            note: "Not initiated by me"
        )
        #expect(rejected.decision == .rejected)

        // Approving with Face ID verified succeeds
        let approved = try CloakRemoteApprovalDecisionRequest(
            decision: .approved,
            challengeNonce: approval.challengeNonce,
            biometricVerified: true,
            decidedByDevice: "iPhone"
        )
        #expect(approved.biometricVerified)
    }

    @Test("CloakVaultGuardianBundle verifies canonical SHA-256 envelope checksum and produces QR restore payload")
    func vaultGuardianIntegrityAndHealth() throws {
        let salt = Data(repeating: 0xAB, count: 32).base64EncodedString()
        let ciphertext = Data(repeating: 0xCD, count: 64).base64EncodedString()
        let envelope = CloakVaultGuardianEnvelope(
            format: "regents-cloak-wallet-vault",
            version: 1,
            kdf: "pbkdf2-hmac-sha512",
            rounds: 600_000,
            saltBase64: salt,
            ciphertextBase64: ciphertext
        )
        let checksum = envelope.canonicalSHA256Hex()
        let now = Date()
        let bundle = CloakVaultGuardianBundle(
            schemaVersion: 1,
            bundleID: UUID(),
            deviceName: "MacBook Pro",
            createdAt: now.ISO8601Format(),
            walletKinds: ["venice", "surplus", "tempo", "arc"],
            walletAddresses: ["venice": "0x3333333333333333333333333333333333333333"],
            envelopeSHA256: checksum,
            envelope: envelope
        )

        try bundle.verifyIntegrity()
        #expect(bundle.health(now: now).isHealthy)
        let qr = try bundle.qrRestorePayloadString()
        #expect(qr.contains(checksum))

        // Tampered checksum fails verification
        let tampered = CloakVaultGuardianBundle(
            schemaVersion: 1,
            bundleID: bundle.bundleID,
            deviceName: bundle.deviceName,
            createdAt: bundle.createdAt,
            walletKinds: bundle.walletKinds,
            walletAddresses: bundle.walletAddresses,
            envelopeSHA256: String(repeating: "0", count: 64),
            envelope: envelope
        )
        #expect(throws: CloakCompanionValidationError.self) {
            try tampered.verifyIntegrity()
        }
        if case .corrupted = tampered.health(now: now) {
            // expected
        } else {
            Issue.record("Expected corrupted health state for mismatched checksum")
        }
    }

    @Test("InferenceRoute.cloakMac integrates cleanly with ChatModels, ActiveGuarantee, and CloakChatTurnRequest")
    func cloakMacChatRouteAndTurnRequest() throws {
        let route = InferenceRoute.cloakMac(modelName: "Qwen 2.5 32B (Cloak)")
        #expect(route.isPairedMac)
        #expect(route.shortProviderName == "Cloak Desktop")
        #expect(route.displayTitle == "Qwen 2.5 32B (Cloak)")
        #expect(route.privacyBoundary.leavesDevice == false)

        let guarantees = ActiveGuarantee.evaluate(
            route: route,
            policy: .localOnly,
            shieldEnabled: true,
            reviewBeforeCloudSend: false,
            hasLocalMemory: false,
            toolsEnabled: false
        )
        #expect(guarantees.contains { $0.id == "cloak-mac-exec" })

        var thread = ChatThread(title: "Mac Architecture", route: route, messages: [
            ChatMessage(role: .user, text: "Inspect my notes"),
            ChatMessage(role: .assistant, text: "Ready."),
        ])
        thread.cloakThreadID = UUID()

        let req = CloakChatTurnRequest.from(thread: thread, prompt: "Summarize today's draft", model: "qwen2.5:32b")
        #expect(req.threadID == thread.cloakThreadID)
        #expect(req.history.count == 2)
        #expect(req.prompt == "Summarize today's draft")
        #expect(req.model == "qwen2.5:32b")

        let responseJSON = """
        {
          "turnID": "\(req.turnID.uuidString)",
          "threadID": "\(thread.cloakThreadID!.uuidString)",
          "answer": "Here is your local summary.",
          "model": "qwen2.5:32b",
          "route": "cloak_mac_local",
          "securityProfile": "localOnly",
          "groundedFolderNames": ["Notes"],
          "latencyMs": 420,
          "completedAt": "2026-12-06T18:12:00Z"
        }
        """
        let decoded = try JSONDecoder().decode(CloakChatTurnResponse.self, from: Data(responseJSON.utf8))
        #expect(decoded.answer == "Here is your local summary.")
        #expect(decoded.groundedFolderNames == ["Notes"])
        #expect(decoded.securityProfile == .localOnly)
    }

    @Test("CloakDesktopPlatform parses cross-platform TXT, invite URL, and JSON metadata")
    func crossPlatformMetadataParsing() throws {
        #expect(CloakDesktopPlatform.parse("macos") == .macos)
        #expect(CloakDesktopPlatform.parse("darwin") == .macos)
        #expect(CloakDesktopPlatform.parse("windows") == .windows)
        #expect(CloakDesktopPlatform.parse("win32") == .windows)
        #expect(CloakDesktopPlatform.parse("linux") == .linux)
        #expect(CloakDesktopPlatform.parse("unknown") == .unknown)
        #expect(CloakDesktopPlatform.parse("solaris") == nil)

        let txt = try #require(CloakBonjourTXTRecord.parse([
            "v": "2",
            "proto": "cloak-handoff",
            "device": "Linux GPU Rig",
            "fp": "0123456789abcdef",
            "os": "linux",
            "caps": "control,earn",
        ]))
        #expect(txt.platform == .linux)
        #expect(txt.capabilities.contains("control"))

        let urlInvite = try CloakPairingInvite.parse(
            "regentsmobile://cloak-pair?v=2&invite=token_win_123&lan=http://192.168.1.42:17654&name=Workstation&fp=0123456789abcdef&platform=windows"
        )
        #expect(urlInvite.platform == .windows)
        #expect(urlInvite.deviceName == "Workstation")

        let jsonInvite = try CloakPairingInvite.parse("""
        {"v":2,"type":"cloak-pair","invite":"token_linux_456","lan":"http://10.0.0.18:17654","name":"Ubuntu Box","fp":"abcdef0123456789","os":"linux"}
        """)
        #expect(jsonInvite.platform == .linux)
        #expect(jsonInvite.deviceName == "Ubuntu Box")
    }

    @Test("CloakRemoteControlStatus decodes CloakDoor + Darkbloom/Antseed JSON, verifies HMAC, and enforces cross-platform redaction")
    func remoteControlStatusDecodingAndRedaction() throws {
        let json = """
        {
          "version": 1,
          "platform": "macos",
          "deviceName": "Sean's Mac Studio",
          "securityProfile": "privateCloud",
          "appsPaused": false,
          "connectedAppCount": 3,
          "earn": {
            "providers": [
              {
                "id": "darkbloom",
                "name": "Darkbloom",
                "status": "serving",
                "canControl": true,
                "activeModel": "Qwen 3.5 27B",
                "pausedByQoS": false,
                "requestsServed": 42,
                "formattedEarnedUSD": "$3.85",
                "settlement": "0% Regents fee",
                "detail": "Serving idle Apple Silicon compute"
              },
              {
                "id": "antseed",
                "name": "Antseed",
                "status": "coming_soon",
                "canControl": false,
                "pausedByQoS": false,
                "requestsServed": 0,
                "settlement": "USDC P2P",
                "detail": "Peer-to-peer USDC inference marketplace"
              }
            ]
          },
          "updatedAt": "2026-12-07T18:30:00Z"
        }
        """
        let body = Data(json.utf8)
        let bearer = "companion-bearer-v3-secret"
        let header = CloakCompanionSignatureVerifier.signHeaderValue(body: body, bearerToken: bearer)
        #expect(CloakCompanionSignatureVerifier.verify(headerValue: header, body: body, bearerToken: bearer))

        let status = try JSONDecoder().decode(CloakRemoteControlStatus.self, from: body)
        try status.validateRedaction()
        #expect(status.platform == .macos)
        #expect(status.appsPaused == false)
        #expect(status.connectedAppCount == 3)
        #expect(status.earn.providers.count == 2)
        #expect(status.earn.providers[0].isServing)
        #expect(status.earn.providers[0].statusLabel == "Serving")
        #expect(status.earn.providers[1].canControl == false)
        #expect(status.earn.providers[1].statusLabel == "Coming Soon")

        // Verify redaction blocks Windows, Linux, and macOS filesystem paths as well as API keys
        for badDetail in [
            "Serving from /Users/sean/models/qwen.gguf",
            "Cache at /home/ubuntu/.cloak/models",
            "Model in C:\\Users\\sean\\AppData\\cloak",
            "Key sk-1234567890abcdef1234567890abcdef"
        ] {
            let leaked = CloakRemoteControlStatus(
                platform: .windows,
                deviceName: "Desktop",
                securityProfile: .privateCloud,
                appsPaused: false,
                connectedAppCount: 1,
                earn: CloakEarnStatus(providers: [
                    CloakEarnProviderStatus(
                        id: "darkbloom",
                        name: "Darkbloom",
                        status: "error",
                        canControl: true,
                        settlement: "0% Regents fee",
                        detail: badDetail
                    )
                ]),
                updatedAt: "2026-12-07T18:30:00Z"
            )
            #expect(throws: CloakCompanionValidationError.self) {
                try leaked.validateRedaction()
            }
        }

        // Control request wire format matches Go sidecar expectations
        let appsData = try JSONEncoder().encode(CloakControlAppsRequest(paused: true))
        let earnData = try JSONEncoder().encode(CloakControlEarnRequest(provider: "darkbloom", action: "stop"))
        let lockData = try JSONEncoder().encode(CloakControlSecurityProfileRequest(securityProfile: "localOnly"))
        #expect(String(data: appsData, encoding: .utf8)?.contains("\"paused\":true") == true)
        #expect(String(data: earnData, encoding: .utf8)?.contains("\"provider\":\"darkbloom\"") == true)
        #expect(String(data: lockData, encoding: .utf8)?.contains("\"securityProfile\":\"localOnly\"") == true)
    }

    @Test("v3 hardening: guardian KDF/salt/EVM checks, wallet summary path leaks, approval P-256 signature, cancelled status, localOnly Tailscale block, and chat history cap")
    func v3SecurityAndReliabilityHardening() throws {
        // 1. CloakLocalWalletsSummary rejects Linux /home/ and Windows C:\Users\ path leaks
        let dummyBoundless = CloakBoundlessWalletSummary(status: .ready, depositAddress: nil, walletBalanceMicroUSD: 0, activeDepositMicroUSD: 0, totalMicroUSD: 0, canRefill: false)
        let dummySurplus = CloakSurplusWalletSummary(status: .ready, depositAddress: nil, walletBalanceMicroUSD: 0, apiCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: false)
        let dummyVenice = CloakVeniceWalletSummary(status: .ready, depositAddress: nil, walletBalanceMicroUSD: 0, usdCreditMicroUSD: 0, diemCreditMicroUSD: 0, totalMicroUSD: 0, canRefill: false)
        let dummyArc = CloakArcWalletSummary(status: .idle, depositAddress: nil, erc20BalanceMicroUSD: 0, gatewayBalanceMicroUSD: 0, totalMicroUSD: 0, canRefill: false)
        let dummyShielded = CloakShieldedWalletSummary(status: .idle)
        for leakyName in ["/home/ubuntu/.cloak", "C:\\Users\\alice\\AppData\\cloak", "c:\\users\\bob"] {
            let summary = CloakLocalWalletsSummary(
                generatedAt: "2026-12-07T00:00:00Z", deviceName: leakyName, securityProfile: .localOnly,
                totalSpendableMicroUSD: 0, formattedTotalUSD: "$0.00", isLowBalance: false,
                boundless: dummyBoundless, surplus: dummySurplus, venice: dummyVenice, arc: dummyArc, shielded: dummyShielded
            )
            #expect(throws: CloakCompanionValidationError.self) { try summary.validateRedaction() }
        }

        // 2. Guardian envelope rejects weak/non-standard KDF, excessive rounds > 5M, non-32-byte salt, and invalid EVM address
        let salt32 = Data(repeating: 0xAA, count: 32).base64EncodedString()
        let salt16 = Data(repeating: 0xAA, count: 16).base64EncodedString()
        let cipher = Data(repeating: 0xBB, count: 64).base64EncodedString()

        let wrongKDF = CloakVaultGuardianEnvelope(kdf: "pbkdf2-hmac-sha256", rounds: 600_000, saltBase64: salt32, ciphertextBase64: cipher)
        #expect(throws: CloakCompanionValidationError.self) { try wrongKDF.validate(expectedSHA256: wrongKDF.canonicalSHA256Hex()) }

        let tooManyRounds = CloakVaultGuardianEnvelope(kdf: "pbkdf2-hmac-sha512", rounds: 5_000_001, saltBase64: salt32, ciphertextBase64: cipher)
        #expect(throws: CloakCompanionValidationError.self) { try tooManyRounds.validate(expectedSHA256: tooManyRounds.canonicalSHA256Hex()) }

        let shortSalt = CloakVaultGuardianEnvelope(kdf: "pbkdf2-hmac-sha512", rounds: 600_000, saltBase64: salt16, ciphertextBase64: cipher)
        #expect(throws: CloakCompanionValidationError.self) { try shortSalt.validate(expectedSHA256: shortSalt.canonicalSHA256Hex()) }

        let validEnv = CloakVaultGuardianEnvelope(kdf: "pbkdf2-hmac-sha512", rounds: 600_000, saltBase64: salt32, ciphertextBase64: cipher)
        let badAddrBundle = CloakVaultGuardianBundle(
            bundleID: UUID(), deviceName: "Desktop", createdAt: "2026-12-07T00:00:00Z",
            walletKinds: ["venice"], walletAddresses: ["venice": "not-an-evm-address"],
            envelopeSHA256: validEnv.canonicalSHA256Hex(), envelope: validEnv
        )
        #expect(throws: CloakCompanionValidationError.self) { try badAddrBundle.verifyIntegrity() }

        // 3. Approval cancelled status & P-256 device signature
        let decodedCancelled = try JSONDecoder().decode(CloakRemoteApprovalStatus.self, from: Data(#""cancelled""#.utf8))
        #expect(decodedCancelled == .cancelled)

        let key = P256.Signing.PrivateKey()
        let approvalID = UUID()
        let sig = try CloakRemoteApprovalDecisionRequest.sign(approvalID: approvalID, challengeNonce: "nonce-xyz", decision: .approved, using: key)
        #expect(sig.hasPrefix(CloakCompanionProtocol.approvalSignaturePrefix))
        #expect(CloakRemoteApprovalDecisionRequest.verifySignature(sig, approvalID: approvalID, challengeNonce: "nonce-xyz", decision: .approved, publicKey: key.publicKey))
        #expect(!CloakRemoteApprovalDecisionRequest.verifySignature(sig, approvalID: approvalID, challengeNonce: "nonce-xyz", decision: .rejected, publicKey: key.publicKey))
        #expect(!CloakRemoteApprovalDecisionRequest.verifySignature(sig, approvalID: UUID(), challengeNonce: "nonce-xyz", decision: .approved, publicKey: key.publicKey))

        // 4. Local-only policy blocks Tailscale failover candidates
        let paired = CloakPairedMacEndpoint(
            deviceName: "Studio", lanOrigin: URL(string: "http://192.168.1.50:17654"),
            tailscaleOrigin: URL(string: "https://studio.tail123.ts.net:8443"), token: "tok", confirmed: true
        )
        let localOnlyCandidates = paired.resolvedCandidates(discoveredMacs: [], preferLAN: true, allowTailscale: false)
        #expect(localOnlyCandidates.count == 1)
        #expect(localOnlyCandidates.allSatisfy { $0.route == .lan })

        // 5. Chat turn history is truncated to 64 messages and 16 KB UTF-8
        let manyEntries = (0..<100).map { CloakChatHistoryEntry(role: .user, text: "msg-\($0)") }
        let reqCountCapped = CloakChatTurnRequest(prompt: "hi", history: manyEntries)
        #expect(reqCountCapped.history.count == CloakChatTurnRequest.maxHistoryMessages)
        #expect(reqCountCapped.history.first?.text == "msg-36")
        #expect(reqCountCapped.history.last?.text == "msg-99")

        let largeEntries = (0..<10).map { CloakChatHistoryEntry(role: .user, text: String(repeating: "a", count: 4000) + "-\($0)") }
        let reqByteCapped = CloakChatTurnRequest(prompt: "hi", history: largeEntries)
        let totalBytes = reqByteCapped.history.reduce(0) { $0 + $1.text.utf8.count }
        #expect(totalBytes <= CloakChatTurnRequest.maxHistoryUTF8Bytes)
        #expect(reqByteCapped.history.count == 4)
        #expect(reqByteCapped.history.last?.text.hasSuffix("-9") == true)
    }
}
