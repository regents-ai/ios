import CryptoKit
import Foundation
import os
import RegentsCore
import Testing
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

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

    @Test("Pillar 3 Private Money approvals decode RAILGUN, Privacy Pools v2, zkAPI, and PQ Frames and enforce fail-closed guards")
    func pillar3PrivateMoneyApprovalsAndGuards() throws {
        let json = """
        {
          "approvals": [
            {
              "id": "\(UUID().uuidString)",
              "kind": "railgun_shielded",
              "title": "RAILGUN Shielded Transfer",
              "summary": "Unshield 25 USDC to Base",
              "amountMicroUSD": 25000000,
              "formattedAmount": "$25.00 USDC",
              "sourceRail": "railgun",
              "destinationRail": "base",
              "reason": "RAILGUN shielded operation requires biometric co-sign",
              "deviceName": "Mac Studio",
              "status": "pending",
              "createdAt": "2026-12-07T23:00:00Z",
              "expiresAt": "2026-12-07T23:05:00Z",
              "challengeNonce": "nonce-rg-1",
              "privacyMetadata": {
                "protocolBadge": "RAILGUN v3",
                "proofCommitment": "0x1234567890abcdef1234567890abcdef",
                "relayerFeeFormatted": "$0.12 USDC",
                "torRouted": true,
                "spendGuardrailCap": "$50.00 / day"
              }
            },
            {
              "id": "\(UUID().uuidString)",
              "kind": "privacy_pools_v2",
              "title": "Privacy Pools v2 Handoff",
              "summary": "Base ppUSDC -> x402 withdrawal",
              "amountMicroUSD": 12000000,
              "formattedAmount": "$12.00 ppUSDC",
              "sourceRail": "privacy_pools_v2",
              "destinationRail": "x402",
              "reason": "ASP-verified withdrawal",
              "deviceName": "Mac Studio",
              "status": "pending",
              "createdAt": "2026-12-07T23:00:00Z",
              "expiresAt": "2026-12-07T23:05:00Z",
              "challengeNonce": "nonce-pp-2",
              "privacyMetadata": {
                "protocolBadge": "Privacy Pools v2",
                "aspStatus": "pending",
                "aspRoot": "0xaabbccddeeff00112233445566778899",
                "formalModelRef": "PrivacyPoolsV2Lifecycle.tla"
              }
            },
            {
              "id": "\(UUID().uuidString)",
              "kind": "zkapi_credential",
              "title": "Mint zkAPI Anon Credential",
              "summary": "Blinded one-time credential over Tor",
              "amountMicroUSD": 5000000,
              "formattedAmount": "$5.00 ETH",
              "sourceRail": "zkapi",
              "destinationRail": "tor_anon",
              "reason": "Anonymous credential issuance",
              "deviceName": "Linux Rig",
              "status": "pending",
              "createdAt": "2026-12-07T23:00:00Z",
              "expiresAt": "2026-12-07T23:05:00Z",
              "challengeNonce": "nonce-zk-3",
              "privacyMetadata": {
                "protocolBadge": "zkAPI Blinded",
                "proofCommitment": "0xfeedfacecafebeef1122334455667788",
                "torRouted": true
              }
            },
            {
              "id": "\(UUID().uuidString)",
              "kind": "pq_frame_tx",
              "title": "Post-Quantum Frame Tx",
              "summary": "EIP-8141 LeanSPHINCS frame",
              "amountMicroUSD": 10000000,
              "formattedAmount": "$10.00 USDC",
              "sourceRail": "pq_frames",
              "destinationRail": "base",
              "reason": "PQ Frame co-sign",
              "deviceName": "Windows PC",
              "status": "pending",
              "createdAt": "2026-12-07T23:00:00Z",
              "expiresAt": "2026-12-07T23:05:00Z",
              "challengeNonce": "nonce-pq-4",
              "privacyMetadata": {
                "protocolBadge": "EIP-8141 · LeanSPHINCS-128s",
                "pqScheme": "LeanSPHINCS-128s",
                "frameNonce": 7,
                "torRouted": false,
                "formalModelRef": "PqFramesAccountLifecycle.tla"
              }
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(CloakPendingApprovalsResponse.self, from: Data(json.utf8))
        #expect(decoded.approvals.count == 4)

        let rg = decoded.approvals[0]
        #expect(rg.kind == .railgunShielded)
        #expect(rg.kind.isPrivateMoneyRail)
        #expect(rg.safetyBlockReason == nil)
        #expect(rg.privacyMetadata?.shortProofCommitment == "0x12345678…abcdef")

        // Fail-closed: pending ASP blocks Privacy Pools v2 approval on mobile
        let pp = decoded.approvals[1]
        #expect(pp.kind == .privacyPoolsV2)
        #expect(pp.privacyMetadata?.isASPPending == true)
        #expect(pp.safetyBlockReason != nil)

        // zkAPI valid over Tor
        let zk = decoded.approvals[2]
        #expect(zk.kind == .zkapiCredential)
        #expect(zk.safetyBlockReason == nil)

        // Fail-closed: clearnet PQ Frame blocked on mobile
        let pq = decoded.approvals[3]
        #expect(pq.kind == .pqFrameTx)
        #expect(pq.privacyMetadata?.frameNonce == 7)
        #expect(pq.safetyBlockReason != nil)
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

    @Test("CloakRemoteControlStatus decodes Cloak Incognito + Darkbloom/Antseed JSON, verifies HMAC, and enforces cross-platform redaction")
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

    @Test("CloakRemoteControlStatus decodes shared Golden JSON Taskmarket contract, opKind, pendingApprovalId, Tempo OUSD, taskmarket_action approval, and redaction")
    func taskmarketContractAndRedaction() throws {
        // Exact shared Golden JSON fixture aligned 1:1 with Cloak Desktop (macOS/Windows/Linux handoff server)
        let goldenJSON = """
        {
          "version": 1,
          "platform": "macos",
          "deviceName": "Sean's Mac Studio",
          "securityProfile": "privateCloud",
          "appsPaused": false,
          "connectedAppCount": 2,
          "earn": {
            "providers": [
              {
                "id": "darkbloom",
                "name": "Darkbloom",
                "status": "serving",
                "canControl": true,
                "activeModel": "Qwen 3.8 27B",
                "pausedByQoS": false,
                "requestsServed": 42,
                "earnedMicroUSD": 3400000,
                "formattedEarnedUSD": "$3.40",
                "settlement": "0% Regents cut · EigenLayer",
                "detail": "Serving idle compute (0% Regents cut)"
              },
              {
                "id": "antseed",
                "name": "Antseed",
                "status": "coming_soon",
                "canControl": false,
                "pausedByQoS": false,
                "requestsServed": 0,
                "settlement": "P2P USDC on Base",
                "detail": "Peer-to-peer AI inference marketplace"
              }
            ]
          },
          "taskmarket": {
            "status": "running",
            "canControl": true,
            "workerEnabled": true,
            "autoAccept": false,
            "pausedByQoS": false,
            "activeTaskCount": 1,
            "queuedTaskCount": 1,
            "completedTaskCount": 14,
            "totalEarnedMicroUSD": 42500000,
            "formattedEarnedUSD": "$42.50",
            "pendingEscrowMicroUSD": 12000000,
            "formattedPendingUSD": "$12.00",
            "settlement": "Base USDC · x402",
            "activeModel": "Qwen 3.8 27B",
            "detail": "1 active · 1 awaiting approval · Base USDC",
            "activeTasks": [
              {
                "id": "6f9619ff-8b86-d011-b42d-00cf4fc964ff",
                "title": "Claim task TM-8942 (csv-normalization)",
                "requester": "daydreams-ops",
                "status": "offered",
                "rewardMicroUSD": 4500000,
                "formattedRewardUSD": "$4.50",
                "progress": null,
                "canCancel": true,
                "canAccept": true,
                "createdAt": "2026-12-09T19:40:00Z",
                "expiresAt": "2026-12-09T19:55:00Z",
                "txHash": null,
                "detail": "Awaiting approval · fee cap $0.05",
                "pendingApprovalId": "A1100000-0000-0000-0000-000000000042",
                "opKind": "claimTask"
              }
            ]
          },
          "updatedAt": "2026-12-09T19:55:00Z"
        }
        """
        let status = try JSONDecoder().decode(CloakRemoteControlStatus.self, from: Data(goldenJSON.utf8))
        try status.validateRedaction()
        #expect(status.combinedEarnedUSDC.microUnits == 45_900_000)
        #expect(status.combinedEarnedUSDC.formattedUSD == "$45.90")
        let tm = try #require(status.taskmarket)
        #expect(tm.isRunning)
        #expect(tm.displayEarnedUSD == "$42.50")
        #expect(tm.displayPendingUSD == "$12.00")
        #expect(tm.settlementAssetSymbol == "USDC")
        #expect(tm.offeredTaskCount == 1)
        #expect(tm.activeTasks.count == 1)
        #expect(tm.activeTasks[0].pendingApprovalUUID == UUID(uuidString: "A1100000-0000-0000-0000-000000000042"))
        #expect(tm.activeTasks[0].displayOpKindLabel == "Claim Task")
        #expect(tm.activeTasks[0].parsedCreatedDate != nil)
        #expect(tm.activeTasks[0].parsedExpiresDate != nil)

        // Tempo OUSD rail + progress clamping + epoch-zero timestamp guard
        let tempoStatus = CloakTaskmarketStatus(
            status: "running", settlement: "Tempo OUSD · MPP",
            activeTasks: [
                CloakTaskmarketTask(
                    id: "tm-tempo-1", title: "Submit work", requester: "tempo-ops", status: "running",
                    progress: 1.42, createdAt: "1970-01-01T00:00:00Z", opKind: "submitWork"
                )
            ]
        )
        #expect(tempoStatus.settlementAssetSymbol == "OUSD")
        #expect(tempoStatus.activeTasks[0].clampedProgress == 1.0)
        #expect(tempoStatus.activeTasks[0].parsedCreatedDate == nil)
        #expect(tempoStatus.activeTasks[0].displayOpKindLabel == "Submit Work")

        // Taskmarket biometric approval kind decodes cleanly from /v1/approvals/pending
        let approvalJSON = """
        {
          "approvals": [
            {
              "id": "A1100000-0000-0000-0000-000000000042",
              "kind": "taskmarket_action",
              "title": "Claim task TM-8942",
              "summary": "Authorize fee cap $0.05 on Base USDC · x402",
              "amountMicroUSD": 50000,
              "formattedAmount": "$0.05 USDC",
              "sourceRail": "taskmarket",
              "destinationRail": "base",
              "reason": "Financial Taskmarket action requires Face ID",
              "deviceName": "Sean's Mac Studio",
              "status": "pending",
              "createdAt": "2026-12-09T19:40:00Z",
              "expiresAt": "2026-12-09T19:55:00Z",
              "challengeNonce": "tm-nonce-1"
            }
          ]
        }
        """
        let decodedApprovals = try JSONDecoder().decode(CloakPendingApprovalsResponse.self, from: Data(approvalJSON.utf8))
        #expect(decodedApprovals.approvals.count == 1)
        #expect(decodedApprovals.approvals[0].kind == .taskmarketAction)
        #expect(decodedApprovals.approvals[0].kind.label == "Taskmarket Action")
        #expect(!decodedApprovals.approvals[0].kind.isPrivateMoneyRail)

        // Control request wire format supports configure + omitted action + start/stop + task actions
        let configData = try JSONEncoder().encode(CloakControlTaskmarketRequest(action: "configure", autoAccept: true))
        let taskActionData = try JSONEncoder().encode(CloakControlTaskmarketTaskActionRequest(action: "accept"))
        #expect(String(data: configData, encoding: .utf8)?.contains("\"action\":\"configure\"") == true)
        #expect(String(data: configData, encoding: .utf8)?.contains("\"autoAccept\":true") == true)
        #expect(String(data: taskActionData, encoding: .utf8)?.contains("\"action\":\"accept\"") == true)

        // Redaction blocks local filesystem paths and secrets inside task titles/details/opKind
        let leakyTask = CloakTaskmarketTask(
            id: "tm_bad", title: "Inspect /Users/sean/private/keys.json", requester: "ops", status: "running",
            createdAt: "2026-12-09T19:40:00Z"
        )
        let leakyStatus = CloakRemoteControlStatus(
            deviceName: "Mac", securityProfile: .privateCloud, appsPaused: false, connectedAppCount: 1,
            earn: .init(providers: []),
            taskmarket: CloakTaskmarketStatus(status: "running", activeTasks: [leakyTask]),
            updatedAt: "2026-12-09T19:55:00Z"
        )
        #expect(throws: CloakCompanionValidationError.self) {
            try leakyStatus.validateRedaction()
        }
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

    @Test("CloakMeshModel decodes remote /v1/models catalog, sorts pinned/loaded first, and enforces redaction")
    func cloakMeshModelDecodingSortingAndRedaction() throws {
        let json = """
        {
          "models": [
            {
              "id": "llama3.3-70b-q4",
              "name": "Llama 3.3 70B",
              "family": "llama",
              "sizeBytes": 42500000000,
              "loaded": false,
              "pinned": false,
              "capabilities": ["tools"],
              "quant": "Q4_K_M"
            },
            {
              "id": "qwen3.5-27b-q4",
              "name": "Qwen 3.5 27B",
              "family": "qwen",
              "size_bytes": 17400000000,
              "loaded": true,
              "pinned": true,
              "capabilities": ["vision", "tools", "reasoning"],
              "quant": "Q4_K_M"
            },
            {
              "id": "gemma3-12b-q6",
              "name": "Gemma 3 12B",
              "family": "gemma",
              "sizeBytes": 9800000000,
              "loaded": true,
              "pinned": false,
              "capabilities": ["vision"],
              "quant": "Q6_K"
            }
          ]
        }
        """
        let body = Data(json.utf8)
        let token = "mesh-models-hmac-token"
        let sig = CloakCompanionSignatureVerifier.signHeaderValue(body: body, bearerToken: token)
        #expect(CloakCompanionSignatureVerifier.verify(headerValue: sig, body: body, bearerToken: token))

        let decoded = try RegentsJSON.decode(CloakMeshModelsResponse.self, from: body)
        try decoded.validateRedaction()
        #expect(decoded.models.count == 3)

        let sorted = CloakMeshModel.sortedCatalog(decoded.models)
        #expect(sorted.map(\.id) == ["qwen3.5-27b-q4", "gemma3-12b-q6", "llama3.3-70b-q4"])
        #expect(sorted[0].pinned && sorted[0].loaded)
        #expect(sorted[0].sizeBytes == 17_400_000_000)
        #expect(sorted[0].quant == "Q4_K_M")
        #expect(sorted[0].capabilities == ["vision", "tools", "reasoning"])

        // Rejects leaked filesystem paths in model metadata
        let leaky = CloakMeshModel(id: "/Users/sean/models/qwen.gguf", name: "Qwen")
        #expect(throws: CloakCompanionValidationError.self) {
            try leaky.validateRedaction()
        }
    }

    @Test("CloakSSEParser parses meta, delta, done, and error frames across split chunks and CRLF boundaries")
    func cloakSSEParserFrames() throws {
        var parser = CloakSSEParser()
        let wire = [
            ": keepalive comment\r\n",
            "event: meta\r\n",
            "data: {\"route\":\"cloak_mac_local\",\"model\":\"qwen3.5-27b-q4\",\"darkbloomYielded\":true}\r\n",
            "\r\n",
            "event: delta\n",
            "data: {\"text\":\"Hello \"}\n",
            "\n",
            "event: delta\n",
            "data: {\"text\":\"world!\"}\n",
            "\n",
            "event: done\n",
            "data: {\"reply\":\"Hello world!\",\"route\":\"cloak_mac_local\",\"model\":\"qwen3.5-27b-q4\",\"usedFolderIDs\":[\"notes\",\"docs\"],\"latencyMs\":312,\"signature\":\"hmac-sha256=abcdef\"}\n",
            "\n",
            "event: error\n",
            "data: {\"error\":\"rate limited\",\"code\":\"busy\"}",
        ].joined()

        // Feed in tiny 7-byte slices to stress split-line & split-UTF8 boundary handling
        let data = Data(wire.utf8)
        var events: [CloakStreamEvent] = []
        var offset = 0
        while offset < data.count {
            let end = min(offset + 7, data.count)
            events.append(contentsOf: parser.append(data.subdata(in: offset ..< end)))
            offset = end
        }
        events.append(contentsOf: parser.finish())

        #expect(events.count == 5)
        #expect(events[0] == .meta(CloakStreamMeta(route: "cloak_mac_local", model: "qwen3.5-27b-q4", darkbloomYielded: true)))
        #expect(events[1] == .delta(CloakStreamDelta(text: "Hello ")))
        #expect(events[2] == .delta(CloakStreamDelta(text: "world!")))
        #expect(events[3] == .done(CloakStreamDone(
            reply: "Hello world!",
            route: "cloak_mac_local",
            model: "qwen3.5-27b-q4",
            usedFolderIDs: ["notes", "docs"],
            latencyMs: 312,
            signature: "hmac-sha256=abcdef"
        )))
        #expect(events[4] == .error(CloakStreamErrorPayload(message: "rate limited", code: "busy")))
    }

    @Test("CloakMeshStreamClient streams SSE from /v1/chat/stream and transparently falls back to /v1/chat/turn on HTTP 404")
    func cloakMeshStreamAnd404Fallback() async throws {
        let origin = try #require(URL(string: "http://192.168.1.42:17654"))
        let req = CloakChatTurnRequest(prompt: "Explain Swift actors", model: "qwen3.5-27b-q4")

        // 1. Live SSE stream path (/v1/chat/stream -> 200 text/event-stream)
        let ssePayload = Data("""
        event: meta
        data: {"route":"cloak_mac_local","model":"qwen3.5-27b-q4","darkbloomYielded":true}

        event: delta
        data: {"text":"Actors "}

        event: delta
        data: {"text":"isolate state."}

        event: done
        data: {"reply":"Actors isolate state.","route":"cloak_mac_local","model":"qwen3.5-27b-q4","usedFolderIDs":["f1"],"latencyMs":250,"signature":"hmac-sha256=0011"}

        """.utf8)

        MockCloakSSEURLProtocol.register { request in
            if request.url?.path == "/v1/chat/stream" {
                return (200, ["Content-Type": "text/event-stream"], ssePayload)
            }
            return (500, [:], Data())
        }
        defer { MockCloakSSEURLProtocol.clear() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockCloakSSEURLProtocol.self]
        let session = URLSession(configuration: cfg)

        let collected = OSAllocatedUnfairLock(initialState: [CloakStreamEvent]())
        try await CloakMeshStreamClient.streamFromOrigin(
            origin: origin,
            bearerToken: "tok",
            request: req,
            session: session
        ) { event in
            collected.withLock { $0.append(event) }
        }

        let liveEvents = collected.withLock { $0 }
        #expect(liveEvents.count == 4)
        #expect(liveEvents[0] == .meta(CloakStreamMeta(route: "cloak_mac_local", model: "qwen3.5-27b-q4", darkbloomYielded: true)))
        #expect(liveEvents[1] == .delta(CloakStreamDelta(text: "Actors ")))
        #expect(liveEvents[2] == .delta(CloakStreamDelta(text: "isolate state.")))
        #expect(liveEvents[3] == .done(CloakStreamDone(reply: "Actors isolate state.", route: "cloak_mac_local", model: "qwen3.5-27b-q4", usedFolderIDs: ["f1"], latencyMs: 250, signature: "hmac-sha256=0011")))

        // 2. Transparent 404 fallback (/v1/chat/stream -> 404, then /v1/chat/turn -> 200 JSON)
        let turnResponse = CloakChatTurnResponse(
            turnID: req.turnID,
            threadID: req.threadID ?? UUID(),
            answer: "Legacy desktop reply.",
            model: "qwen3.5-27b-q4",
            route: "cloak_mac_local",
            securityProfile: .localOnly,
            groundedFolderNames: ["Notes"],
            latencyMs: 610,
            completedAt: "2026-12-07T18:00:00Z"
        )
        let turnData = try RegentsJSON.encode(turnResponse)
        let hitPaths = OSAllocatedUnfairLock(initialState: [String]())

        MockCloakFallbackURLProtocol.register { request in
            let path = request.url?.path ?? ""
            hitPaths.withLock { $0.append(path) }
            if path == "/v1/chat/stream" {
                return (404, ["Content-Type": "application/json"], Data(#"{"error":"not found"}"#.utf8))
            }
            if path == "/v1/chat/turn" {
                return (200, ["Content-Type": "application/json"], turnData)
            }
            return (500, [:], Data())
        }
        defer { MockCloakFallbackURLProtocol.clear() }

        let fallbackCfg = URLSessionConfiguration.ephemeral
        fallbackCfg.protocolClasses = [MockCloakFallbackURLProtocol.self]
        let fallbackSession = URLSession(configuration: fallbackCfg)

        let fallbackCollected = OSAllocatedUnfairLock(initialState: [CloakStreamEvent]())
        try await CloakMeshStreamClient.streamFromOrigin(
            origin: origin,
            bearerToken: "tok",
            request: req,
            session: fallbackSession
        ) { event in
            fallbackCollected.withLock { $0.append(event) }
        }

        #expect(hitPaths.withLock { $0 } == ["/v1/chat/stream", "/v1/chat/turn"])
        let fbEvents = fallbackCollected.withLock { $0 }
        #expect(fbEvents.count == 3)
        #expect(fbEvents[0] == .meta(CloakStreamMeta(route: "cloak_mac_local", model: "qwen3.5-27b-q4", darkbloomYielded: false)))
        #expect(fbEvents[1] == .delta(CloakStreamDelta(text: "Legacy desktop reply.")))
        #expect(fbEvents[2] == .done(CloakStreamDone(reply: "Legacy desktop reply.", route: "cloak_mac_local", model: "qwen3.5-27b-q4", usedFolderIDs: ["Notes"], latencyMs: 610, signature: nil)))
    }

    @Test("CloakHybridCascadePlanner honors localOnly vs cloudAllowed cascade order (Desktop -> Inkling -> Shielded Cloud)")
    func hybridCascadeRouteSelection() throws {
        let veniceTEE = InferenceRoute.venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3 70B TEE", tier: .tee)

        // 1. localOnly + paired LAN Desktop -> uses LAN Desktop, never exposes cloud fallback
        let localLAN = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .localOnly,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .lan,
            hasLANOrigin: true,
            hasTailscaleOrigin: true,
            preferredDesktopModel: "qwen3.5-27b-q4",
            isOnDeviceInklingInstalled: true,
            onDeviceEffort: .high,
            fallbackCloudRoute: veniceTEE
        ))
        #expect(localLAN == .cloakDesktop(modelID: "qwen3.5-27b-q4", transportRoute: .lan, fallbackToLocalInkling: true, fallbackCloudRoute: nil))

        // 2. localOnly + Tailscale-only Desktop -> MUST block Tailscale and fall back to On-Device Inkling
        let localTailscaleBlocked = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .localOnly,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .tailscale,
            hasLANOrigin: false,
            hasTailscaleOrigin: true,
            isOnDeviceInklingInstalled: true,
            onDeviceEffort: .medium,
            fallbackCloudRoute: veniceTEE
        ))
        #expect(localTailscaleBlocked == .onDeviceInkling(effort: .medium))

        // 3. localOnly + offline Desktop + no Inkling + cloud configured -> MUST NOT escalate to cloud
        let localUnavailable = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .localOnly,
            isPairedDesktopConfirmed: false,
            desktopActiveRoute: .offline,
            hasLANOrigin: false,
            hasTailscaleOrigin: false,
            isOnDeviceInklingInstalled: false,
            fallbackCloudRoute: veniceTEE
        ))
        if case .unavailable(let reason) = localUnavailable {
            #expect(reason.contains("local"))
        } else {
            Issue.record("Expected .unavailable under .localOnly when no local option exists")
        }

        // 4. cloudAllowed + Tailscale Desktop reachable -> uses Tailscale Desktop with local + cloud fallbacks
        let cloudTailscale = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .cloudAllowed,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .tailscale,
            hasLANOrigin: false,
            hasTailscaleOrigin: true,
            preferredDesktopModel: "llama3.3-70b-q4",
            isOnDeviceInklingInstalled: true,
            onDeviceEffort: .low,
            fallbackCloudRoute: veniceTEE
        ))
        #expect(cloudTailscale == .cloakDesktop(modelID: "llama3.3-70b-q4", transportRoute: .tailscale, fallbackToLocalInkling: true, fallbackCloudRoute: veniceTEE))

        // 5. cloudAllowed + Desktop offline + Inkling installed -> prefers On-Device Inkling over Cloud!
        let cloudLocalFirst = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .cloudAllowed,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .offline,
            hasLANOrigin: true,
            hasTailscaleOrigin: true,
            isOnDeviceInklingInstalled: true,
            onDeviceEffort: .medium,
            fallbackCloudRoute: veniceTEE
        ))
        #expect(cloudLocalFirst == .onDeviceInkling(effort: .medium))

        // 6. cloudAllowed + Desktop offline + Inkling NOT installed -> escalates to Privacy-Shielded Cloud
        let cloudEscalation = CloakHybridCascadePlanner.plan(CloakHybridCascadeContext(
            allowedConnections: .cloudAllowed,
            isPairedDesktopConfirmed: true,
            desktopActiveRoute: .offline,
            hasLANOrigin: true,
            hasTailscaleOrigin: true,
            isOnDeviceInklingInstalled: false,
            fallbackCloudRoute: veniceTEE
        ))
        #expect(cloudEscalation == .privateCloud(veniceTEE))

        // 7. InferenceRoute.hybridAuto & ChatMessage.darkbloomYielded round-trip + ActiveGuarantee integration
        let hybridRoute = InferenceRoute.hybridAuto(effort: .medium, preferredDesktopModel: "qwen3.5-27b-q4")
        #expect(hybridRoute.isHybridAuto)
        #expect(!hybridRoute.privacyBoundary.leavesDevice)
        let guarantees = ActiveGuarantee.evaluate(
            route: hybridRoute, policy: .localOnly, shieldEnabled: true,
            reviewBeforeCloudSend: false, hasLocalMemory: false, toolsEnabled: false
        )
        #expect(guarantees.contains { $0.id == "hybrid-auto-exec" })

        var msg = ChatMessage(role: .assistant, text: "Streamed answer")
        msg.darkbloomYielded = true
        let encodedMsg = try RegentsJSON.encode(msg)
        let decodedMsg = try RegentsJSON.decode(ChatMessage.self, from: encodedMsg)
        #expect(decodedMsg.darkbloomYielded == true)
    }

    @Test("CloakDarkbloomMonitor decodes live telemetry Golden JSON, preserves legacy omitted compatibility, sanitizes negatives, computes RAM coexistence, and enforces redaction")
    func darkbloomMonitorContractAndRedaction() throws {
        let goldenJSON = """
        {
          "version": 1,
          "platform": "macos",
          "deviceName": "Sean's Mac Studio",
          "securityProfile": "privateCloud",
          "appsPaused": false,
          "connectedAppCount": 2,
          "earn": {
            "providers": [
              {
                "id": "darkbloom",
                "name": "Darkbloom",
                "status": "serving",
                "canControl": true,
                "activeModel": "Qwen 3.8 27B",
                "pausedByQoS": false,
                "requestsServed": 48,
                "earnedMicroUSD": 3400000,
                "formattedEarnedUSD": "$3.40",
                "settlement": "0% Regents cut · EigenLayer",
                "detail": "Serving idle compute"
              }
            ]
          },
          "darkbloom": {
            "state": "running",
            "servingMode": "network",
            "providerStatus": "online",
            "routableModelCount": 2,
            "linked": true,
            "providerName": "sean-mac-studio",
            "version": "0.9.14",
            "memoryUsedGB": 21.4,
            "memoryBudgetGB": 44.0,
            "cloakMemoryGB": 8.2,
            "totalRAMGB": 64.0,
            "idleMaxRAMGB": 40,
            "localBurstYielded": false,
            "handoffNote": null,
            "tokensPerSecond": 46.8,
            "activeRequests": 2,
            "requestsServed": 48,
            "outputTokens": 184200,
            "uptimeSeconds": 16920,
            "sessionStartedAt": "2026-12-09T15:00:00Z",
            "lastHeartbeatAt": "2026-12-09T19:42:00Z",
            "sessionEarnedMicroUSD": 3400000,
            "todayEarnedMicroUSD": 6850000,
            "weekEarnedMicroUSD": 28400000,
            "lifetimeEarnedMicroUSD": 142900000,
            "payoutBalanceMicroUSD": 19250000,
            "settledRecords": 312,
            "pausedByQoS": false,
            "qosReason": null,
            "pauseOnBattery": true,
            "pauseOnHighThermal": true,
            "quietHoursEnabled": false,
            "models": [
              {
                "id": "qwen3.8-27b-q4",
                "displayName": "Qwen 3.8 27B",
                "quantization": "Q4_K_M",
                "memoryGB": 17.2,
                "sizeGB": 16.4,
                "downloaded": true,
                "serving": true,
                "loaded": true,
                "registration": "routable",
                "compactRate": "$0.08 / $0.24 /M"
              },
              {
                "id": "qwen3-8b-q4",
                "displayName": "Qwen 3 8B Fast",
                "quantization": "Q4_K_M",
                "memoryGB": 4.2,
                "sizeGB": 4.6,
                "downloaded": true,
                "serving": true,
                "loaded": true,
                "registration": "routable",
                "compactRate": "$0.03 / $0.09 /M"
              }
            ],
            "activeOperation": {
              "id": "op_1",
              "action": "download",
              "state": "running",
              "model": "llama3.3-70b",
              "message": "Downloading shard 3 of 8",
              "progress": 1.35
            }
          },
          "updatedAt": "2026-12-09T19:42:00Z"
        }
        """

        let decoded = try JSONDecoder().decode(CloakRemoteControlStatus.self, from: Data(goldenJSON.utf8))
        try decoded.validateRedaction()
        let db = try #require(decoded.darkbloom)
        #expect(db.state == "running")
        #expect(db.servingModeLabel == "Earn (Network + Local)")
        #expect(db.healthSummary.label == "Live · 2 models")
        #expect(db.healthSummary.severity == .live)
        #expect(db.resolvedMemoryUsedGB == 21.4)
        #expect(db.effectiveMemoryBudgetGB == 40.0)
        #expect(abs(db.combinedRAMUsedGB - 29.6) < 0.001)
        #expect(db.ramUtilizationFraction != nil && abs(db.ramUtilizationFraction! - (29.6 / 64.0)) < 0.001)
        #expect(!db.isLoadsOnDemand)
        #expect(db.formattedPayoutBalanceUSD == "$19.25")
        #expect(db.formattedSessionEarnedUSD == "$3.40")
        #expect(db.formattedTodayEarnedUSD == "$6.85")
        #expect(db.formattedWeekEarnedUSD == "$28.40")
        #expect(db.formattedLifetimeEarnedUSD == "$142.90")
        #expect(db.parsedSessionStartedAt != nil)
        #expect(db.parsedLastHeartbeatAt != nil)
        #expect(db.models.count == 2)
        #expect(db.models[0].isRoutable)
        #expect(db.activeOperation?.isRunning == true)
        #expect(db.activeOperation?.clampedProgress == 1.0)

        // Legacy payload without `darkbloom` decodes cleanly
        let legacyJSON = """
        {
          "version": 1,
          "platform": "macos",
          "deviceName": "Legacy Mac",
          "securityProfile": "privateCloud",
          "appsPaused": false,
          "connectedAppCount": 0,
          "earn": { "providers": [] },
          "updatedAt": "2026-12-09T19:42:00Z"
        }
        """
        let legacy = try JSONDecoder().decode(CloakRemoteControlStatus.self, from: Data(legacyJSON.utf8))
        #expect(legacy.darkbloom == nil)

        // Sanitizes negative metrics & evaluates QoS / Yielded / Loads-on-demand states
        let negativeJSON = """
        {
          "state": "running",
          "servingMode": "network",
          "routableModelCount": -5,
          "memoryUsedGB": -4.0,
          "tokensPerSecond": -12.5,
          "activeRequests": -2,
          "requestsServed": -10,
          "pausedByQoS": true,
          "qosReason": "Paused on battery power"
        }
        """
        let qosMonitor = try JSONDecoder().decode(CloakDarkbloomMonitor.self, from: Data(negativeJSON.utf8))
        #expect(qosMonitor.routableModelCount == 0)
        #expect(qosMonitor.memoryUsedGB == nil)
        #expect(qosMonitor.tokensPerSecond == nil)
        #expect(qosMonitor.activeRequests == 0)
        #expect(qosMonitor.requestsServed == 0)
        #expect(qosMonitor.isLoadsOnDemand)
        #expect(qosMonitor.healthSummary.label == "QoS Paused")
        #expect(qosMonitor.healthSummary.severity == .attention)

        let yieldedMonitor = CloakDarkbloomMonitor(state: "running", localBurstYielded: true, handoffNote: "Yielded for local chat")
        #expect(yieldedMonitor.healthSummary.label == "Yielded")
        #expect(yieldedMonitor.healthSummary.severity == .working)

        // Redaction rejects local filesystem paths and leaked secrets inside Darkbloom telemetry
        for badNote in [
            "Model at /Users/sean/.darkbloom/models/qwen.gguf",
            "Cache in C:\\Users\\sean\\AppData\\darkbloom",
            "Token sk-1234567890abcdef1234567890abcdef"
        ] {
            let leakyControl = CloakRemoteControlStatus(
                deviceName: "Mac", securityProfile: .privateCloud, appsPaused: false, connectedAppCount: 1,
                earn: .init(providers: []),
                darkbloom: CloakDarkbloomMonitor(state: "running", handoffNote: badNote),
                updatedAt: "2026-12-09T19:42:00Z"
            )
            #expect(throws: CloakCompanionValidationError.self) {
                try leakyControl.validateRedaction()
            }
        }
    }

    @Test("CloakMeshModel decodes OpenFace v0.3.7 Golden JSON, preserves all fields across CompanionCacheSnapshot Codable round-trip, and handles legacy/unknown enums")
    func cloakMeshModelOpenFaceGoldenRoundTripAndLegacy() throws {
        let artifact = "sha256:" + String(repeating: "a1", count: 32)
        let infohash = String(repeating: "b2", count: 32)
        let revision = String(repeating: "c3", count: 20)
        let goldenJSON = """
        {
          "models": [
            {
              "id": "qwen3.5-27b-q4",
              "name": "Keyfleet Signing Key Model",
              "family": "qwen",
              "sizeBytes": 17400000000,
              "loaded": true,
              "pinned": true,
              "capabilities": ["tools", "reasoning"],
              "quant": "Q4_K_M",
              "contextWindow": 32768,
              "commitSha": "\(revision)",
              "verifiedChecks": ["ed25519_v2", "safetensors_audit"],
              "measuredTokPerSec": 46.8,
              "sourceKind": "openface",
              "openface": {
                "mirrorHost": "openface.co",
                "repoId": "Qwen/Qwen3.5-27B-Instruct-GGUF",
                "revision": "\(revision)",
                "trustState": "verified_witness",
                "verifiedWitnessCount": 2,
                "validSignatureCount": 2,
                "signatureVersion": "v2",
                "transport": "p2p_hybrid",
                "swarmHealth": "healthy",
                "seedCount": 14,
                "securityAuditStatus": "safe",
                "licenseSpdx": "Apache-2.0",
                "sharingState": "active",
                "artifactId": "\(artifact)",
                "infohashV2": "\(infohash)"
              },
              "hardwareFit": {
                "status": "optimal",
                "recommendedQuant": "Q4_K_M",
                "estimatedMemoryBytes": 19200000000,
                "desktopHardwareLabel": "Apple Silicon · 64 GB",
                "selectiveQuantInclude": "*Q4_K_M*.gguf"
              }
            },
            {
              "id": "legacy-8field-model",
              "name": "Legacy Desktop Model",
              "family": "llama",
              "sizeBytes": 8000000000,
              "loaded": false,
              "pinned": false,
              "capabilities": ["tools"],
              "quant": "Q4_K_M"
            },
            {
              "id": "future-enum-tor-model",
              "name": "Future Enum Model",
              "family": "mistral",
              "sizeBytes": -500,
              "loaded": false,
              "pinned": false,
              "capabilities": [],
              "contextWindow": -1024,
              "measuredTokPerSec": -12.5,
              "openface": {
                "mirrorHost": "openface.co",
                "repoId": "mistralai/Future-Model",
                "revision": "\(revision)",
                "trustState": "future_trust_state_v9",
                "verifiedWitnessCount": -3,
                "validSignatureCount": -1,
                "signatureVersion": "v2",
                "transport": "tor_onion",
                "swarmHealth": "endangered",
                "seedCount": null
              },
              "hardwareFit": {
                "status": "future_fit_v9",
                "estimatedMemoryBytes": -999
              }
            }
          ]
        }
        """

        let decoded = try RegentsJSON.decode(CloakMeshModelsResponse.self, from: Data(goldenJSON.utf8))
        try decoded.validateRedaction()
        #expect(decoded.models.count == 3)

        // Round-trip through JSONEncoder -> JSONDecoder (mirrors CompanionCacheSnapshot disk persistence)
        let persistedBytes = try RegentsJSON.encode(decoded)
        let restored = try RegentsJSON.decode(CloakMeshModelsResponse.self, from: persistedBytes)
        try restored.validateRedaction()
        #expect(restored == decoded)

        let rich = try #require(restored.models.first(where: { $0.id == "qwen3.5-27b-q4" }))
        #expect(rich.contextWindow == 32_768)
        #expect(rich.commitSha == revision)
        #expect(rich.verifiedChecks == ["ed25519_v2", "safetensors_audit"])
        #expect(rich.measuredTokPerSec == 46.8)
        #expect(rich.sourceKind == "openface")
        let of = try #require(rich.openface)
        #expect(of.mirrorHost == "openface.co")
        #expect(of.repoId == "Qwen/Qwen3.5-27B-Instruct-GGUF")
        #expect(of.revision == revision)
        #expect(of.trustState == .verifiedWitness)
        #expect(of.verifiedWitnessCount == 2)
        #expect(of.validSignatureCount == 2)
        #expect(of.signatureVersion == "v2")
        #expect(of.transport == "p2p_hybrid")
        #expect(of.swarmHealth == "healthy")
        #expect(of.seedCount == 14)
        #expect(of.securityAuditStatus == "safe")
        #expect(of.licenseSpdx == "Apache-2.0")
        #expect(of.sharingState == "active")
        #expect(of.artifactId == artifact)
        #expect(of.infohashV2 == infohash)
        let fit = try #require(rich.hardwareFit)
        #expect(fit.status == .optimal)
        #expect(fit.recommendedQuant == "Q4_K_M")
        #expect(fit.estimatedMemoryBytes == 19_200_000_000)
        #expect(fit.desktopHardwareLabel == "Apple Silicon · 64 GB")
        #expect(fit.selectiveQuantInclude == "*Q4_K_M*.gguf")

        // Legacy 8-field model decodes cleanly with nil optional extensions
        let legacy = try #require(restored.models.first(where: { $0.id == "legacy-8field-model" }))
        #expect(legacy.openface == nil)
        #expect(legacy.hardwareFit == nil)
        #expect(legacy.contextWindow == nil)
        #expect(legacy.measuredTokPerSec == nil)
        #expect(legacy.verifiedChecks.isEmpty)

        // Unknown future enums fall back to .unknown, negative counts clamp to 0, nil seedCount preserved under Tor
        let future = try #require(restored.models.first(where: { $0.id == "future-enum-tor-model" }))
        #expect(future.sizeBytes == 0)
        #expect(future.contextWindow == nil)
        #expect(future.measuredTokPerSec == nil)
        #expect(future.openface?.trustState == .unknown)
        #expect(future.openface?.verifiedWitnessCount == 0)
        #expect(future.openface?.validSignatureCount == 0)
        #expect(future.openface?.seedCount == nil)
        #expect(future.hardwareFit?.status == .unknown)
        #expect(future.hardwareFit?.estimatedMemoryBytes == 0)

        // Direct init also sanitizes NaN / Infinity / non-positive metrics
        let nanModel = CloakMeshModel(id: "nan-test", name: "NaN Test", contextWindow: 0, measuredTokPerSec: .nan)
        let infModel = CloakMeshModel(id: "inf-test", name: "Inf Test", measuredTokPerSec: .infinity)
        #expect(nanModel.contextWindow == nil)
        #expect(nanModel.measuredTokPerSec == nil)
        #expect(infModel.measuredTokPerSec == nil)
    }

    @Test("CloakMeshModel redaction allows per-field OpenFace digests alongside key-named models and rejects secrets, 0x keys, bad hosts, and path traversal")
    func cloakMeshModelOpenFaceRedactionAndPrivacyShield54() throws {
        let validRevision = String(repeating: "d4", count: 20)
        let validArtifact = "sha256:" + String(repeating: "e5", count: 32)
        let validInfohash = String(repeating: "f6", count: 32)

        // Non-false-positive: PrivacyShield.swift:54 MUST NOT trigger across separate fields when name contains "signing key"
        let safeKeyNamedModel = CloakMeshModel(
            id: "keyfleet-model",
            name: "Keyfleet Signing Key Model",
            commitSha: validRevision,
            openface: CloakOpenFaceProvenance(
                mirrorHost: "openface.co",
                repoId: "regents/keyfleet-model",
                revision: validRevision,
                trustState: .verifiedWitness,
                artifactId: validArtifact,
                infohashV2: validInfohash
            ),
            hardwareFit: CloakDesktopHardwareFit(
                status: .fits,
                desktopHardwareLabel: "Apple Silicon · 64 GB",
                selectiveQuantInclude: "gguf/*Q4_K_M*.gguf"
            )
        )
        try safeKeyNamedModel.validateRedaction()

        // Fail-closed cases that MUST throw redactionViolation
        let invalidModels: [CloakMeshModel] = [
            // Inline signing_key + 64-hex inside a single field triggers PrivacyShield:54
            CloakMeshModel(id: "bad-inline-key", name: "signing_key " + validInfohash),
            // Bare 0x 64-hex private key
            CloakMeshModel(id: "bad-0x-key", name: "0x" + validInfohash),
            // API secret key
            CloakMeshModel(id: "bad-api-key", name: "sk-proj-1234567890abcdefghijklmno"),
            // Invalid artifactId format (missing sha256: prefix or wrong length)
            CloakMeshModel(id: "bad-artifact", name: "Bad Artifact", openface: .init(mirrorHost: "openface.co", repoId: "org/repo", revision: validRevision, artifactId: "0x" + validInfohash)),
            // Invalid infohashV2 format (0x prefix)
            CloakMeshModel(id: "bad-infohash", name: "Bad Infohash", openface: .init(mirrorHost: "openface.co", repoId: "org/repo", revision: validRevision, infohashV2: "0x" + validInfohash)),
            // Invalid revision (branch name instead of 40-hex commit SHA)
            CloakMeshModel(id: "bad-rev", name: "Bad Rev", openface: .init(mirrorHost: "openface.co", repoId: "org/repo", revision: "main")),
            // Mirror host with scheme / credentials / path
            CloakMeshModel(id: "bad-host-scheme", name: "Bad Host", openface: .init(mirrorHost: "https://openface.co", repoId: "org/repo", revision: validRevision)),
            CloakMeshModel(id: "bad-host-creds", name: "Bad Creds", openface: .init(mirrorHost: "user@openface.co", repoId: "org/repo", revision: validRevision)),
            // Path traversal or absolute path in selectiveQuantInclude
            CloakMeshModel(id: "bad-traversal", name: "Bad Glob", hardwareFit: .init(status: .fits, selectiveQuantInclude: "../secrets/*.gguf")),
            CloakMeshModel(id: "bad-abs-glob", name: "Bad Abs", hardwareFit: .init(status: .fits, selectiveQuantInclude: "/Users/sean/models/*.gguf")),
            // Local filesystem paths in desktopHardwareLabel or repoId
            CloakMeshModel(id: "bad-home-path", name: "Bad Path", hardwareFit: .init(status: .fits, desktopHardwareLabel: "/home/alice/models")),
            CloakMeshModel(id: "bad-win-path", name: "Bad Win", openface: .init(mirrorHost: "openface.co", repoId: "C:\\Users\\alice\\repo", revision: validRevision)),
            CloakMeshModel(id: "bad-win-d-path", name: "Bad Win D", hardwareFit: .init(status: .fits, desktopHardwareLabel: "D:\\Users\\alice\\models")),
            CloakMeshModel(id: "bad-tilde-glob", name: "Bad Tilde", hardwareFit: .init(status: .fits, selectiveQuantInclude: "~/models/*.gguf")),
            CloakMeshModel(id: "bad-drive-glob", name: "Bad Drive", hardwareFit: .init(status: .fits, selectiveQuantInclude: "C:weights.gguf")),
            CloakMeshModel(id: "bad-host-ctrl", name: "Bad Ctrl", openface: .init(mirrorHost: "openface.co\u{0000}evil", repoId: "org/repo", revision: validRevision)),
        ]
        for bad in invalidModels {
            #expect(throws: CloakCompanionValidationError.self) {
                try bad.validateRedaction()
            }
        }

        // Case-insensitive sharingState / swarmHealth metadata projection
        let mixedCaseModel = CloakMeshModel(
            id: "mixed-case", name: "Mixed Case", loaded: false,
            openface: .init(mirrorHost: "openface.co", repoId: "org/repo", revision: validRevision, trustState: .verifiedWitness, swarmHealth: "ENDANGERED", seedCount: 1, sharingState: "ACTIVE")
        )
        try mixedCaseModel.validateRedaction()
        let mixedParts = mixedCaseModel.metadataParts()
        #expect(mixedParts.contains("Seeding"))
        #expect(mixedParts.contains("Endangered (1 seed)"))
    }

    @Test("CloakMeshModel primaryBadge enforces safety-first precedence so security cautions and unapproved signers unconditionally outrank Loaded")
    func cloakMeshModelSafetyBadgePrecedence() {
        let rev = String(repeating: "a0", count: 20)

        // Priority 1: caution_pickle / caution_python_code / caution_pickle_and_code ALWAYS outrank Loaded
        for (audit, expectedLabel) in [
            ("caution_pickle", "Caution: Pickle"),
            ("caution_python_code", "Caution: Python"),
            ("caution_pickle_and_code", "Caution: Pickle + Code"),
        ] {
            let loadedCaution = CloakMeshModel(
                id: "m-\(audit)", name: "Risky Loaded Model", loaded: true, quant: "Q4_K_M",
                openface: .init(mirrorHost: "openface.co", repoId: "org/repo", revision: rev, trustState: .verifiedWitness, securityAuditStatus: audit)
            )
            #expect(loadedCaution.primaryBadge.priority == 1)
            #expect(loadedCaution.primaryBadge.label == expectedLabel)
            #expect(loadedCaution.primaryBadge.tone == .warning)
            #expect(loadedCaution.primaryBadge.symbol == "exclamationmark.triangle.fill")
            let parts = loadedCaution.metadataParts(formattedSize: "16.4 GB", desktopShortLabel: "Mac")
            #expect(parts.first == "Loaded")
        }

        // Priority 2: valid_unapproved_signer ALWAYS outranks Loaded
        let loadedUnapproved = CloakMeshModel(
            id: "m-unapproved", name: "Unapproved Loaded", loaded: true, quant: "Q5_K_M",
            openface: .init(mirrorHost: "mirror.example", repoId: "org/repo", revision: rev, trustState: .validUnapprovedSigner, securityAuditStatus: "safe")
        )
        #expect(loadedUnapproved.primaryBadge.priority == 2)
        #expect(loadedUnapproved.primaryBadge.label == "Unapproved · HTTPS")
        #expect(loadedUnapproved.primaryBadge.tone == .warning)
        #expect(loadedUnapproved.metadataParts(formattedSize: "14.2 GB").first == "Loaded")

        // Priority 3: Loaded wins ONLY when safe & approved, keeping OpenFace v2 provenance in leading mono metadata
        let loadedVerified = CloakMeshModel(
            id: "m-loaded-safe", name: "Qwen 3.5 27B", loaded: true, quant: "Q4_K_M", contextWindow: 32_768, measuredTokPerSec: 46.8,
            openface: .init(mirrorHost: "openface.co", repoId: "Qwen/Qwen3.5-27B", revision: rev, trustState: .verifiedWitness, signatureVersion: "v2", securityAuditStatus: "safe", sharingState: "active"),
            hardwareFit: .init(status: .optimal, desktopHardwareLabel: "Apple Silicon · 64 GB")
        )
        #expect(loadedVerified.primaryBadge.priority == 3)
        #expect(loadedVerified.primaryBadge.label == "Loaded")
        #expect(loadedVerified.primaryBadge.tone == .success)
        let loadedMeta = loadedVerified.metadataSummary(formattedSize: "16.4 GB", desktopShortLabel: "Mac")
        #expect(loadedMeta.hasPrefix("OpenFace v2 · Q4_K_M · 16.4 GB · 46.8 tok/s · 32K ctx · Fits Mac (64 GB) · Seeding"))

        // Priority 4: Unloaded verified OpenFace shows OpenFace Verified badge
        let unloadedVerified = CloakMeshModel(
            id: "m-unloaded-safe", name: "Llama 3.3", loaded: false,
            openface: .init(mirrorHost: "openface.co", repoId: "meta/Llama", revision: rev, trustState: .verifiedWitness, swarmHealth: "endangered", seedCount: 2, securityAuditStatus: "safe")
        )
        #expect(unloadedVerified.primaryBadge.priority == 4)
        #expect(unloadedVerified.primaryBadge.label == "OpenFace Verified")
        #expect(unloadedVerified.metadataParts().contains("Endangered (2 seeds)"))

        // Priority 5 & 6: Custom mirror and plain fallback
        let customMirror = CloakMeshModel(
            id: "m-custom", name: "Custom", loaded: false,
            openface: .init(mirrorHost: "models.corp.example", repoId: "corp/model", revision: rev, trustState: .customMirror)
        )
        #expect(customMirror.primaryBadge.priority == 5)
        #expect(customMirror.primaryBadge.label == "Custom Mirror")

        let legacyFallback = CloakMeshModel(id: "m-legacy", name: "Legacy", family: "qwen", loaded: false)
        #expect(legacyFallback.primaryBadge.priority == 6)
        #expect(legacyFallback.primaryBadge.label == "qwen")
    }

    @Test("Phase 2A on-device copy avoids stale Inkling-only wording in shared core policies and help")
    func phase2AOnDeviceCopyGeneralization() {
        #expect(PrivacyShieldError.secretBlocked([.init(kind: "API Key")]).localizedDescription.contains("an on-device model"))
        #expect(!AllowedConnectionsPolicy.localOnly.summary.contains("Inkling"))
        #expect(!AllowedConnectionsPolicy.cloudAllowed.summary.contains("Inkling"))
        #expect(!RegentQuickAction.newChat.subtitle(pendingRequestCount: 0).contains("Inkling"))
        #expect(!RegentPrivacySubsystem.cloakLocalOnly.subtitle.contains("Inkling"))
        #expect(RegentsWidgetSnapshot.signedOut.inklingStatusLabel == "On-Device AI")
        for topic in [RegentHelpTopic.chat, .controlDeck, .signIn] {
            #expect(!topic.subtitle.contains("Inkling"))
            #expect(!topic.offlineNote.contains("Inkling"))
        }
    }

    @Test("Wave 1 Cloak 10x companion approval kinds, clear-sign risk ack, control telemetry, Agent Home, OpenFace & work deep links")
    func wave1Companion10xContractsAndRedaction() throws {
        // 1. All 7 Wave 1 approval kinds + unknown fallback
        let kindsJSON = """
        ["agent_home_proposal","erc7730_clear_sign","safe_exec_tx","allowance_revoke","arkhai_deal","secrets_broker_lease","secret_tripwire","future_unknown_kind"]
        """
        let decodedKinds = try RegentsJSON.decode([CloakRemoteApprovalKind].self, from: Data(kindsJSON.utf8))
        #expect(decodedKinds == [.agentHomeProposal, .erc7730ClearSign, .safeExecTx, .allowanceRevoke, .arkhaiDeal, .secretsBrokerLease, .secretTripwire, .unknown])
        #expect(CloakRemoteApprovalKind.erc7730ClearSign.isClearSignWalletAction)
        #expect(CloakRemoteApprovalKind.safeExecTx.isClearSignWalletAction)
        #expect(CloakRemoteApprovalKind.allowanceRevoke.isClearSignWalletAction)
        #expect(!CloakRemoteApprovalKind.agentHomeProposal.isClearSignWalletAction)

        // 2. ERC-7730 Clear-Sign risk acknowledgement gate
        let safeClear = CloakApprovalClearSignMetadata(intentLabel: "Swap 10 USDC", protocolName: "Uniswap", isUnlimitedApproval: false, isUpgradeableProxy: false, warnings: [])
        #expect(!safeClear.requiresExplicitRiskAck)
        let unlimitedClear = CloakApprovalClearSignMetadata(intentLabel: "Approve USDC", protocolName: "Uniswap", isUnlimitedApproval: true)
        #expect(unlimitedClear.requiresExplicitRiskAck)
        let proxyClear = CloakApprovalClearSignMetadata(intentLabel: "Execute Safe tx", protocolName: "Safe", isUpgradeableProxy: true)
        #expect(proxyClear.requiresExplicitRiskAck)
        let warnClear = CloakApprovalClearSignMetadata(intentLabel: "Transfer", warnings: ["Unverified spender"])
        #expect(warnClear.requiresExplicitRiskAck)

        // 3. Extended CloakRemoteControlStatus with PolicyEpoch, capabilities, SpendGuardrails, MemoryGovernor
        let controlJSON = """
        {
          "version": 1,
          "platform": "macos",
          "deviceName": "Sean's Mac Studio",
          "securityProfile": "privateCloud",
          "appsPaused": false,
          "connectedAppCount": 3,
          "earn": { "providers": [] },
          "capabilities": ["chat", "openface-browse", "agent-home", "clear-sign"],
          "policyEpoch": 9,
          "postureHash": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
          "strictOfflineSession": false,
          "spendGuardrails": {
            "enabled": true,
            "dailySpentMicroUSD": 5000000,
            "dailyLimitMicroUSD": 20000000,
            "formattedDailySpent": "$5.00",
            "formattedDailyLimit": "$20.00",
            "quarantined": false
          },
          "memoryGovernor": {
            "activeEngine": "local",
            "activeModel": "Qwen 3.5 27B",
            "usedRAMGB": 16.0,
            "budgetRAMGB": 44.0,
            "totalRAMGB": 64.0,
            "canPreemptForChat": true
          },
          "pendingAgentHomeProposalCount": 2,
          "updatedAt": "2026-12-14T18:00:00Z"
        }
        """
        let control = try RegentsJSON.decode(CloakRemoteControlStatus.self, from: Data(controlJSON.utf8))
        try control.validateRedaction()
        #expect(control.policyEpoch == 9)
        #expect(control.capabilities.contains("openface-browse"))
        #expect(control.spendGuardrails?.burnRatio == 0.25)
        #expect(control.memoryGovernor?.usageFraction == 0.25)
        #expect(control.memoryGovernor?.canPreemptForChat == true)
        #expect(control.pendingAgentHomeProposalCount == 2)
        #expect(control.humanFirstPostureLabel == "All modes")

        // 4. Personal Agent Home snapshot decode & redaction rejection
        let cleanHome = CloakAgentHomeSnapshot(
            policyEpoch: 9,
            postureHash: "sha256:abcd",
            packs: [.init(id: "pack-1", name: "Regents iOS", packVersion: 3, handoffCount: 2, hasLocalNotes: true, updatedAt: "2026-12-14T18:00:00Z")],
            pendingProposals: [.init(id: "prop-1", opId: "handoff.commit", summary: "Commit notes", exactEffect: "Append 1 KB", proposalHash: "sha256:1234", policyEpoch: 9, postureHash: "sha256:abcd", destinationLabel: "Regents iOS", expiresAt: "2026-12-14T19:00:00Z")],
            recentReceipts: [.init(id: "rcpt-1", opId: "pack.capture", outcome: "completed", verified: true, completedAt: "2026-12-14T18:00:00Z")]
        )
        try cleanHome.validateRedaction()
        let leakyHome = CloakAgentHomeSnapshot(packs: [.init(id: "pack-1", name: "/Users/sean/secret", packVersion: 1)])
        #expect(throws: CloakCompanionValidationError.self) { try leakyHome.validateRedaction() }

        // 5. OpenFace discover response & redaction rejection
        let rev = String(repeating: "a", count: 40)
        let discover = OpenFaceDiscoverResponse(
            mirrorHost: "openface.co",
            verifiedOnly: true,
            desktopHardwareLabel: "Apple Silicon · 64 GB",
            desktopTorActive: true,
            models: [
                OpenFaceDiscoverModel(
                    id: "qwen3.5-27b", name: "Qwen 3.5 27B", repoId: "Qwen/Qwen3.5-27B-GGUF", revision: rev,
                    installedOnDesktop: false, recommendedQuant: "Q4_K_M",
                    availableQuants: [.init(quant: "Q4_K_M", includePattern: "*Q4_K_M*.gguf", sizeBytes: 17_000_000_000)],
                    openface: CloakOpenFaceProvenance(mirrorHost: "openface.co", repoId: "Qwen/Qwen3.5-27B-GGUF", revision: rev, trustState: .verifiedWitness, verifiedWitnessCount: 2, validSignatureCount: 2)
                )
            ]
        )
        try discover.validateRedaction()
        let badDiscover = OpenFaceDiscoverResponse(
            models: [
                OpenFaceDiscoverModel(
                    id: "bad", name: "Bad", repoId: "../etc/passwd", revision: "not-a-sha",
                    openface: CloakOpenFaceProvenance(mirrorHost: "openface.co", repoId: "org/model", revision: rev)
                )
            ]
        )
        #expect(throws: CloakCompanionValidationError.self) { try badDiscover.validateRedaction() }

        // 6. Desktop ERC-20 allowances summary
        let allowances = CloakDesktopAllowancesResponse(
            routedViaTor: true,
            network: "Base",
            chainId: 8453,
            allowances: [
                .init(chainId: 8453, token: "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913", tokenSymbol: "USDC", spender: "0x3fC91A3afd70395Cd496C647d5a6CC9D4B2b7FAD", spenderLabel: "Uniswap", allowanceFormatted: "Unlimited", isUnlimited: true),
                .init(chainId: 8453, token: "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913", tokenSymbol: "USDC", spender: "0x1111111254EEB25477B68fb85Ed929f73A960582", spenderLabel: "1inch", allowanceFormatted: "$50.00", isUnlimited: false),
            ]
        )
        try allowances.validateRedaction()
        #expect(allowances.unlimitedCount == 1)

        // 7. Work deep links (Control Center / Action Button / Siri)
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://work")!) == .work(action: nil))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://work?action=lock-local")!) == .work(action: "lock-local"))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://work?action=pause-apps")!) == .work(action: "pause-apps"))
    }

    @Test("Wave 2 POIDH scrubber preflight, active 11-engine cockpit redaction, secrets/tripwire metadata, offline Ed25519 receipt verifier & Cloak widget snapshot")
    func wave2SensorCockpitReceiptVerifierAndWidgetContracts() throws {
        // 1. Secrets Broker & Live Tripwire metadata
        let sb = CloakApprovalSecretsBrokerMetadata(handleName: "github-release", operationType: "git-ssh-sign", requestingAgent: "Claude Code", hostOrRepo: "regents-ai/ios", ttlSeconds: 900)
        #expect(sb.operationLabel == "Git SSH Commit Sign")
        let tw = CloakApprovalTripwireMetadata(secretKind: "OpenAI API Key", redactedPreview: "sk-proj-****", sourceApp: "Cursor", targetEndpoint: "api.example.com")
        #expect(tw.requiresExplicitRiskAck)

        // 2. Active desktop engines decoding + redaction guard
        let activeJSON = """
        {
          "version": 1,
          "platform": "macos",
          "deviceName": "Mac Studio",
          "securityProfile": "privateCloud",
          "appsPaused": false,
          "connectedAppCount": 2,
          "earn": { "providers": [] },
          "activeEngines": [
            {
              "id": "yukon",
              "kind": "yukon",
              "name": "Yukon Benchmark",
              "status": "running",
              "primaryMetricLabel": "Frontier",
              "primaryMetricValue": "0.842",
              "secondaryDetail": "Trial 4/5",
              "activeRunCount": 1,
              "canStop": true,
              "hardwareBadge": "MLX"
            }
          ],
          "updatedAt": "2026-12-14T19:00:00Z"
        }
        """
        let decodedControl = try RegentsJSON.decode(CloakRemoteControlStatus.self, from: Data(activeJSON.utf8))
        try decodedControl.validateRedaction()
        #expect(decodedControl.activeEngines.count == 1)
        #expect(decodedControl.activeEngines[0].isRunning)

        let leakyEngineControl = CloakRemoteControlStatus(
            deviceName: "Mac Studio", securityProfile: .privateCloud, appsPaused: false, connectedAppCount: 1,
            earn: .init(providers: []),
            activeEngines: [.init(id: "e1", kind: "yukon", name: "Yukon", status: "running", secondaryDetail: "/Users/sean/.ssh/id_ed25519")],
            updatedAt: "2026-12-14T19:00:00Z"
        )
        #expect(throws: CloakCompanionValidationError.self) { try leakyEngineControl.validateRedaction() }

        // 3. POIDH scrubbed proof preflight + Local-Only policy
        let validDigest = "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let cleanReport = CloakPOIDHPreflightReport(originalByteCount: 240_000, scrubbedByteCount: 120_000, strippedMetadataKeys: ["GPS", "EXIF"], ocrLineCount: 4, detectedSecretKinds: [], sha256Digest: validDigest)
        #expect(cleanReport.isSafeToStage)
        let cleanReq = CloakPOIDHStageProofRequest(bountyId: "bounty-42", title: "Sunset at ferry", caption: "Clean photo", sha256Digest: validDigest, imageBase64: "AAAA")
        try cleanReq.validate(preflight: cleanReport)

        let secretReport = CloakPOIDHPreflightReport(originalByteCount: 240_000, scrubbedByteCount: 120_000, strippedMetadataKeys: ["EXIF"], ocrLineCount: 2, detectedSecretKinds: ["API Key"], sha256Digest: validDigest)
        #expect(!secretReport.isSafeToStage)
        #expect(throws: CloakCompanionValidationError.self) { try cleanReq.validate(preflight: secretReport) }

        let mismatchedReq = CloakPOIDHStageProofRequest(title: "Sunset", sha256Digest: "sha256:0000000000000000000000000000000000000000000000000000000000000000", imageBase64: "AAAA")
        #expect(throws: CloakCompanionValidationError.self) { try mismatchedReq.validate(preflight: cleanReport) }

        let pathReq = CloakPOIDHStageProofRequest(title: "/Users/sean/Desktop/shot.jpg", sha256Digest: validDigest, imageBase64: "AAAA")
        #expect(throws: CloakCompanionValidationError.self) { try pathReq.validate(preflight: cleanReport) }

        #expect(!CloakPOIDHStagePolicy.isDesktopStagingAllowed(policy: .localOnly))
        #expect(CloakPOIDHStagePolicy.isDesktopStagingAllowed(policy: .cloudAllowed))

        // 4. Offline Ed25519 receipt verifier
        let sampleJSON = CloakOfflineReceiptVerifier.sampleSignedReceiptJSON()
        let verified = CloakOfflineReceiptVerifier.verify(jsonString: sampleJSON)
        #expect(verified.isVerified)
        #expect(verified.signatureVerified)
        #expect(verified.digestVerified)
        #expect(verified.redactionClean)
        #expect(verified.policyEpoch == 7)

        let tamperedJSON = sampleJSON.replacingOccurrences(of: "agent_home.handoff.commit", with: "agent_home.tampered")
        let tamperedReport = CloakOfflineReceiptVerifier.verify(jsonString: tamperedJSON)
        #expect(!tamperedReport.isVerified)
        #expect(!tamperedReport.digestVerified)
        #expect(!tamperedReport.signatureVerified)

        // 5. Cloak posture widget snapshot & Share Extension destination round-trip
        let snap = RegentsWidgetSnapshot.placeholder
        #expect(snap.cloakPaired)
        #expect(snap.cloakPolicyEpoch == 7)
        let encodedSnap = try RegentsJSON.encode(snap)
        let decodedSnap = try RegentsJSON.decode(RegentsWidgetSnapshot.self, from: encodedSnap)
        #expect(decodedSnap == snap)

        let shareItem = RegentsSharedInboxItem(
            id: UUID(), createdAt: Date(), promptText: "Save note", sharedText: "Important context",
            sharedURL: "https://regents.sh", attachmentFilename: nil, attachmentDisplayName: nil,
            attachmentKind: nil, destination: .cloakContextPack
        )
        let encodedShare = try RegentsJSON.encode(shareItem)
        let decodedShare = try RegentsJSON.decode(RegentsSharedInboxItem.self, from: encodedShare)
        #expect(decodedShare.destination == .cloakContextPack)
    }

    #if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    @Test("CloakImageMetadataScrubber bakes EXIF Orientation=6 into upright portrait pixels and strips GPS, EXIF, and ExifAux")
    func poidhScrubberBakesExifOrientationAndStripsMetadata() throws {
        // Synthesize a 40x20 landscape raw sensor image tagged with EXIF Orientation=6 (90 deg CW -> upright 20x40 portrait)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.7, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let rawCGImage = try #require(ctx.makeImage())

        let dirtyData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(dirtyData, UTType.jpeg.identifier as CFString, 1, nil))
        let dirtyProps: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.7749,
                kCGImagePropertyGPSLongitude: 122.4194,
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: "private camera comment",
            ],
            kCGImagePropertyExifAuxDictionary: [
                kCGImagePropertyExifAuxLensModel: "Secret Lens 24mm",
            ],
        ]
        CGImageDestinationAddImage(dest, rawCGImage, dirtyProps as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let scrubbed = try CloakImageMetadataScrubber.scrubJPEG(imageData: dirtyData as Data, maxPixelSize: 2048)

        // Orientation=6 MUST be baked into upright 20x40 portrait dimensions
        #expect(scrubbed.pixelWidth == 20)
        #expect(scrubbed.pixelHeight == 40)
        #expect(scrubbed.cleanImage.width == 20)
        #expect(scrubbed.cleanImage.height == 40)
        #expect(scrubbed.strippedMetadataKeys.contains("GPS"))
        #expect(scrubbed.strippedMetadataKeys.contains("EXIF"))
        #expect(scrubbed.strippedMetadataKeys.contains("EXIF Aux"))

        // Post-scrub JPEG must be a valid JPEG decoding directly to upright 20x40 portrait pixels
        // with zero GPS, ExifAux, IPTC, or MakerApple dictionaries and zero sensitive EXIF tags.
        #expect(scrubbed.jpegData.prefix(2) == Data([0xFF, 0xD8]))
        let outSource = try #require(CGImageSourceCreateWithData(scrubbed.jpegData as CFData, nil))
        let decodedOut = try #require(CGImageSourceCreateImageAtIndex(outSource, 0, nil))
        #expect(decodedOut.width == 20)
        #expect(decodedOut.height == 40)
        if let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [String: Any] {
            #expect(outProps[kCGImagePropertyGPSDictionary as String] == nil)
            #expect(outProps[kCGImagePropertyExifAuxDictionary as String] == nil)
            #expect(outProps[kCGImagePropertyIPTCDictionary as String] == nil)
            #expect(outProps[kCGImagePropertyMakerAppleDictionary as String] == nil)
            if let outExif = outProps[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                let benign: Set<String> = [
                    kCGImagePropertyExifColorSpace as String,
                    kCGImagePropertyExifPixelXDimension as String,
                    kCGImagePropertyExifPixelYDimension as String,
                ]
                #expect(Set(outExif.keys).isSubset(of: benign))
            }
            if let w = (outProps[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue { #expect(w == 20) }
            if let h = (outProps[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue { #expect(h == 40) }
        }
        let expectedHash = "sha256:" + SHA256.hash(data: scrubbed.jpegData).map { String(format: "%02x", $0) }.joined()
        #expect(scrubbed.sha256Digest == expectedHash)
    }
    #endif
}

private final class MockCloakSSEURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) { lock.lock(); handler = block; lock.unlock() }
    static func clear() { lock.lock(); handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let (status, headers, body) = block(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class MockCloakFallbackURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static func register(_ block: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) { lock.lock(); handler = block; lock.unlock() }
    static func clear() { lock.lock(); handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let block = Self.handler; Self.lock.unlock()
        guard let block, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let (status, headers, body) = block(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
