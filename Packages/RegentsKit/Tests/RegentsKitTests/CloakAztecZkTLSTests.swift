import CryptoKit
import Foundation
import RegentsCore
import Testing

@Suite("CloakAztecZkTLS")
struct CloakAztecZkTLSTests {
    private static let sampleSessionID = "6f9619ff-8b86-d011-b42d-00cf4fc96401"
    private static let sampleFP = "0123456789abcdef"
    private static let sampleIntentHash = "sha256:" + String(repeating: "a", count: 64)
    private static let sampleRecipientCommitment = "sha256:" + String(repeating: "b", count: 64)
    private static let sampleProofCommitment = "sha256:" + String(repeating: "c", count: 64)
    private static let sampleNullifierHash = "sha256:" + String(repeating: "d", count: 64)
    private static let samplePostureHash = "sha256:" + String(repeating: "e", count: 64)
    private static let sampleTxHash = "0x" + String(repeating: "f", count: 64)

    @Test("Parses minimal-info Aztec handoff QR across regentsmobile, Universal Link, cloak://, and JSON")
    func parsesAllCanonicalQRFormats() throws {
        let expires = "2026-12-16T12:00:00Z"
        let urls = [
            "regentsmobile://aztec-handoff?v=1&sessionId=\(Self.sampleSessionID)&action=fund&network=aztec-sandbox&fp=\(Self.sampleFP)&expiresAt=\(expires)",
            "https://regents.sh/mobile/aztec-handoff?v=1&sessionId=\(Self.sampleSessionID)&action=fund&network=aztec-sandbox&fp=\(Self.sampleFP)&expiresAt=\(expires)",
            "cloak://aztec-handoff?v=1&sessionId=\(Self.sampleSessionID)&action=fund&network=aztec-sandbox&fp=\(Self.sampleFP)&expiresAt=\(expires)",
        ]

        for raw in urls {
            let parsed = try RegentUniversalQR.parse(raw)
            guard case .aztecHandoff(let handoff) = parsed else {
                Issue.record("Expected .aztecHandoff for \(raw)")
                return
            }
            #expect(handoff.version == 1)
            #expect(handoff.sessionId == Self.sampleSessionID)
            #expect(handoff.action == .fund)
            #expect(handoff.network == .sandbox)
            #expect(handoff.desktopFingerprint == Self.sampleFP)
            #expect(handoff.expiresAt != nil)
            #expect(handoff.matchesPairedDesktop(fingerprint: Self.sampleFP.uppercased()))
            #expect(!handoff.matchesPairedDesktop(fingerprint: "fedcba9876543210"))
            #expect(!handoff.matchesPairedDesktop(fingerprint: nil))

            let url = try #require(URL(string: raw))
            #expect(RegentsDeepLinkRoute.parse(url) == .universalQR(parsed))
        }

        for typeName in ["aztec_handoff", "aztec-handoff"] {
            let json = """
            {"v":1,"type":"\(typeName)","sessionId":"\(Self.sampleSessionID)","action":"claim","network":"aztec-testnet","fp":"\(Self.sampleFP)","expiresAt":"\(expires)"}
            """
            let parsed = try RegentUniversalQR.parse(json)
            guard case .aztecHandoff(let handoff) = parsed else {
                Issue.record("Expected .aztecHandoff for JSON type \(typeName)")
                return
            }
            #expect(handoff.action == .claim)
            #expect(handoff.network == .testnet)
        }
    }

    @Test("Rejects mainnet, spoofed origins, sensitive keys, and banking PII in Aztec handoff QRs")
    func rejectsUnsafeAztecHandoffQRs() {
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse(
                "regentsmobile://aztec-handoff?v=1&sessionId=\(Self.sampleSessionID)&action=fund&network=aztec-mainnet&fp=\(Self.sampleFP)"
            )
        }
        #expect(throws: RegentUniversalQRError.untrustedOrigin("evil.com")) {
            _ = try RegentUniversalQR.parse(
                "https://evil.com/mobile/aztec-handoff?v=1&sessionId=\(Self.sampleSessionID)&action=fund&network=aztec-sandbox"
            )
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse(
                "regentsmobile://aztec-handoff?v=1&sessionId=\(Self.sampleSessionID)&action=fund&network=aztec-sandbox&cookie=revolut_session=abc"
            )
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse(
                #"{"v":1,"type":"aztec_handoff","sessionId":"DE89370400440532013000","action":"fund","network":"aztec-sandbox"}"#
            )
        }
    }

    @Test("Exact integer fiat parser handles EU decimal commas, strict thousands, and rejects ambiguous forms")
    func fiatMinorUnitParsingAndFormatting() {
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("25") == 2_500)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("25.5") == 2_550)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("€12.34") == 1_234)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("1.00") == 100)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("5000.00") == 500_000)

        // European decimal commas must never be stripped into 10x/100x overcharges.
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("25,50") == 2_550)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("€25,50") == 2_550)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("12,5") == 1_250)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("1,250.50") == 125_050)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("1,250") == 125_000)

        #expect(CloakAztecFiatCurrency.parseMajorToMinor("0") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("0.99") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("0,99") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("5000.01") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("5,000.01") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("-10.00") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("12.345") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("1,2345") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("1,25,00") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("12,34.50") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("1.250,50") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("01,250") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("25,") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor(",50") == nil)
        #expect(CloakAztecFiatCurrency.parseMajorToMinor("NaN") == nil)

        #expect(CloakAztecFiatCurrency.eur.formatMinor(2_505) == "€25.05 EUR")
        #expect(CloakAztecFiatCurrency.gbp.formatMinor(100, includeCode: false) == "£1.00")
    }

    @Test("Banking PII firewall catches IBAN, Luhn card PAN, Revolut cookies, HTML, and secrets with zero false positives")
    func bankingPIIGuardDetectsLeaksAndAllowsCleanDigests() {
        #expect(CloakBankingPIIGuard.scan("DE89370400440532013000").contains("Bank IBAN"))
        #expect(CloakBankingPIIGuard.scan("4532 0151 1283 0366").contains("Payment Card Number"))
        #expect(CloakBankingPIIGuard.scan("Cookie: revolut_session=secret123").contains("Session Cookie Header"))
        #expect(CloakBankingPIIGuard.scan("<!DOCTYPE html><table><tr><td>Balance</td></tr></table>").contains("Raw Bank HTML Document"))
        #expect(CloakBankingPIIGuard.scan("alice@example.com").contains("Personal Email Address"))
        #expect(CloakBankingPIIGuard.scan("/Users/alice/Downloads/revolut.html").contains("Local filesystem path"))

        #expect(CloakBankingPIIGuard.scan(Self.sampleProofCommitment).isEmpty)
        #expect(CloakBankingPIIGuard.scan("0x1a2b..fe01").isEmpty)
        #expect(CloakBankingPIIGuard.scan("@regents_sandbox").isEmpty)
        #expect(CloakBankingPIIGuard.scan("€25.00 EUR · TLSNotary Local Verifier").isEmpty)
    }

    @Test("Revolut link validator only permits strict HTTPS revolut.me and pay.revolut.com URLs")
    func revolutLinkValidator() {
        #expect(CloakRevolutLinkValidator.validatedPayURL("https://revolut.me/regents_sandbox") != nil)
        #expect(CloakRevolutLinkValidator.validatedPayURL("https://pay.revolut.com/checkout/abc") != nil)
        #expect(CloakRevolutLinkValidator.validatedPayURL("http://revolut.me/regents_sandbox") == nil)
        #expect(CloakRevolutLinkValidator.validatedPayURL("https://revolut.me.evil.com/x") == nil)
        #expect(CloakRevolutLinkValidator.validatedPayURL("https://user@revolut.me/x") == nil)
        #expect(CloakRevolutLinkValidator.validatedPayURL("https://revolut.me:8443/x") == nil)
        #expect(CloakRevolutLinkValidator.sanitizedRevtag("regents_sandbox") == "@regents_sandbox")
        #expect(CloakRevolutLinkValidator.sanitizedRevtag("@bad tag!") == nil)
    }

    @Test("Wallets summary decodes legacy payloads without aztec and v1 payloads with aztec rail")
    func walletsSummaryAdditiveAztecRail() throws {
        let legacyJSON = """
        {
          "version": 1,
          "generatedAt": "2026-12-16T08:00:00Z",
          "deviceName": "Mac Studio",
          "securityProfile": "privateCloud",
          "totalSpendableMicroUSD": 1000000,
          "formattedTotalUSD": "$1.00",
          "isLowBalance": false,
          "boundless": {"status":"ready","chainID":8453,"network":"Base","asset":"USDC","walletBalanceMicroUSD":0,"activeDepositMicroUSD":0,"totalMicroUSD":0,"canRefill":false},
          "surplus": {"status":"ready","billingMode":"wallet","chainID":8453,"network":"Base","asset":"USDC","walletBalanceMicroUSD":0,"apiCreditMicroUSD":0,"totalMicroUSD":0,"canRefill":false},
          "venice": {"status":"ready","billingMode":"wallet","chainID":8453,"network":"Base","asset":"USDC","walletBalanceMicroUSD":0,"usdCreditMicroUSD":0,"diemCreditMicroUSD":0,"totalMicroUSD":0,"canRefill":false},
          "arc": {"status":"idle","chainID":5042,"network":"Arc","asset":"USDC","erc20BalanceMicroUSD":0,"gatewayBalanceMicroUSD":0,"totalMicroUSD":0,"pendingCCTPBurns":0,"bridgeAvailable":true,"canRefill":false},
          "shielded": {"status":"ready","network":"Ethereum","chainID":1,"torPosture":"connected","noteCount":1,"shieldedBalanceText":"0.1 ETH","isAvailable":true}
        }
        """
        let legacy = try RegentsJSON.decode(CloakLocalWalletsSummary.self, from: Data(legacyJSON.utf8))
        #expect(legacy.aztec == nil)
        try legacy.validateRedaction()

        let aztecJSON = legacyJSON.replacingOccurrences(
            of: #""isAvailable":true}"#,
            with: #""isAvailable":true},"aztec":{"status":"ready","network":"aztec-sandbox","isPreviewNetwork":true,"pxeReady":true,"torPosture":"connected","noteCount":2,"shieldedBalanceText":"25.00 OXDAI","assetSymbol":"OXDAI","aztecAddressShort":"0x1a2b..fe01","revolutRailEnabled":true,"pendingHandoffCount":1}"#
        )
        let modern = try RegentsJSON.decode(CloakLocalWalletsSummary.self, from: Data(aztecJSON.utf8))
        let aztec = try #require(modern.aztec)
        #expect(aztec.status == .ready)
        #expect(aztec.parsedNetwork == .sandbox)
        #expect(aztec.torPosture == .connected)
        #expect(aztec.noteCount == 2)
        #expect(aztec.assetSymbol == "OXDAI")
        try modern.validateRedaction()

        let untruncated = CloakAztecWalletSummary(
            status: .ready,
            aztecAddressShort: "0x1234567890abcdef1234567890abcdef"
        )
        #expect(throws: CloakCompanionValidationError.self) {
            try untruncated.validateRedaction()
        }
    }

    @Test("Handoff session decodes frozen v1 fields including 0x txHash without false-positive redaction failure")
    func handoffSessionDecodingAndRedaction() throws {
        let json = """
        {
          "sessionId": "\(Self.sampleSessionID)",
          "status": "settled_shielded",
          "action": "fund",
          "network": "aztec-sandbox",
          "isPreviewNetwork": true,
          "fiatRail": "revolut",
          "revolutRevtag": "@regents_sandbox",
          "revolutPayUrl": "https://revolut.me/regents_sandbox",
          "expectedAmountDisplay": "€25.00 EUR",
          "fiatCurrency": "EUR",
          "fiatAmountMinor": 2500,
          "targetAsset": "OXDAI",
          "zkTlsScheme": "zktls_tlsnotary_v1",
          "notaryLabel": "TLSNotary Local Verifier",
          "intentHash": "\(Self.sampleIntentHash)",
          "recipientCommitment": "\(Self.sampleRecipientCommitment)",
          "aztecRecipientShort": "0x1a2b..fe01",
          "torRouted": true,
          "localProofVerified": true,
          "proofCommitment": "\(Self.sampleProofCommitment)",
          "nullifierHash": "\(Self.sampleNullifierHash)",
          "noteCommitment": "\(Self.samplePostureHash)",
          "txHash": "\(Self.sampleTxHash)",
          "revision": 4,
          "createdAt": "2026-12-16T08:00:00Z",
          "expiresAt": "2026-12-16T08:15:00Z",
          "updatedAt": "2026-12-16T08:05:00Z",
          "isLocalSimulation": true
        }
        """
        let session = try RegentsJSON.decode(CloakAztecHandoffSession.self, from: Data(json.utf8))
        #expect(session.status == .settledShielded)
        #expect(session.revision == 4)
        #expect(session.txHash == Self.sampleTxHash)
        #expect(session.validatedRevolutPayURL?.absoluteString == "https://revolut.me/regents_sandbox")
        // Untrusted wire JSON must never hijack a desktop session into local simulation mode.
        #expect(session.isLocalSimulation == false)
        try session.validateRedaction()

        // Top-level handoff list response must enforce preview network safety even with empty handoffs.
        let mainnetList = CloakAztecHandoffListResponse(
            handoffs: [],
            network: "aztec-mainnet",
            isPreviewNetwork: false,
            pxeReady: true,
            torPosture: .connected,
            revolutRailEnabled: true
        )
        #expect(throws: CloakCompanionValidationError.self) {
            try mainnetList.validateRedaction()
        }
    }

    @Test("Local zkTLS proof verifier checks payload SHA-256, public signals, and blocks base64-smuggled banking PII")
    func localProofVerifierEndToEndAndTamperRejection() throws {
        let now = Date(timeIntervalSince1970: 1_797_400_000)
        let session = CloakAztecHandoffSession.makeLocalSandboxSimulation(
            action: .fund,
            fiatCurrency: .eur,
            fiatAmountMinor: 2_500,
            targetAsset: .oxdai,
            zkTlsScheme: .tlsNotaryV1,
            memoTag: "sandbox-demo",
            now: now
        )
        let sampleJSON = try CloakAztecLocalProofVerifier.makeSandboxDemoProofJSON(for: session, now: now)
        let (request, report) = try CloakAztecLocalProofVerifier.verify(rawJSON: sampleJSON, against: session, now: now)

        #expect(request.sessionId == session.sessionId)
        #expect(request.proofScheme == CloakAztecZkTlsScheme.tlsNotaryV1.rawValue)
        #expect(request.localProofVerified)
        #expect(request.networkMode == "sandbox_loopback")
        #expect(report.checks.count == 4)
        let allVerified = report.checks.allSatisfy(\.isVerified)
        #expect(allVerified)

        // Tampered proofCommitment must fail local SHA-256 verification.
        let tampered = sampleJSON.replacingOccurrences(of: request.proofCommitment, with: Self.sampleProofCommitment)
        #expect(throws: CloakAztecProofVerificationError.commitmentMismatch) {
            _ = try CloakAztecLocalProofVerifier.verify(rawJSON: tampered, against: session, now: now)
        }

        // Base64-smuggled Revolut Cookie inside proofPayloadBase64 must be blocked locally.
        let leakedPayload = Data("Cookie: revolut_session=stolen_cookie_12345".utf8)
        let leakedCommitment = CloakAztecLocalProofVerifier.payloadCommitment(for: leakedPayload)
        let leakedBundle = CloakAztecLocalProofBundle(
            proofScheme: CloakAztecZkTlsScheme.tlsNotaryV1.rawValue,
            notaryLabel: "TLSNotary Local Verifier",
            publicSignals: request.publicSignals,
            proofCommitment: leakedCommitment,
            nullifierHash: Self.sampleNullifierHash,
            proofPayloadBase64: leakedPayload.base64EncodedString()
        )
        let leakedJSON = String(decoding: try RegentsJSON.encode(leakedBundle), as: UTF8.self)
        #expect(throws: CloakAztecProofVerificationError.sensitiveDataDetected("Session Cookie Header")) {
            _ = try CloakAztecLocalProofVerifier.verify(rawJSON: leakedJSON, against: session, now: now)
        }

        // Amount mismatch must fail before desktop relay.
        let wrongAmountSignals = CloakAztecProofPublicSignals(
            fiatCurrency: .eur,
            fiatAmountMinor: 9_900,
            timestampBucket: "2026-12-16",
            recipientCommitment: session.recipientCommitment
        )
        let cleanPayload = Data("clean-witness-bytes".utf8)
        let wrongAmountBundle = CloakAztecLocalProofBundle(
            proofScheme: CloakAztecZkTlsScheme.peerTeeNitroV3.rawValue,
            notaryLabel: "Peer Nitro TEE Attestor",
            publicSignals: wrongAmountSignals,
            proofCommitment: CloakAztecLocalProofVerifier.payloadCommitment(for: cleanPayload),
            nullifierHash: Self.sampleNullifierHash,
            proofPayloadBase64: cleanPayload.base64EncodedString()
        )
        let wrongAmountJSON = String(decoding: try RegentsJSON.encode(wrongAmountBundle), as: UTF8.self)
        #expect(throws: CloakAztecProofVerificationError.amountMismatch(expected: "€25.00 EUR", actual: "€99.00 EUR")) {
            _ = try CloakAztecLocalProofVerifier.verify(rawJSON: wrongAmountJSON, against: session, now: now)
        }

        // Sandbox demo proof helper must refuse non-sandbox (testnet) sessions.
        let testnetSession = CloakAztecHandoffSession(
            sessionId: Self.sampleSessionID,
            status: .intentReady,
            action: .fund,
            network: CloakAztecNetwork.testnet.rawValue,
            isPreviewNetwork: true,
            expectedAmountDisplay: "€25.00 EUR",
            fiatCurrency: .eur,
            fiatAmountMinor: 2_500,
            intentHash: Self.sampleIntentHash,
            recipientCommitment: Self.sampleRecipientCommitment,
            torRouted: true,
            createdAt: RegentsTimestamp.format(now),
            expiresAt: RegentsTimestamp.format(now.addingTimeInterval(600))
        )
        #expect(throws: CloakAztecProofVerificationError.sandboxOnlyHelper) {
            _ = try CloakAztecLocalProofVerifier.makeSandboxDemoProofJSON(for: testnetSession, now: now)
        }

        // Valid testnet proof produces networkMode == "tor_only".
        let testnetWitness = Data("valid-testnet-zktls-proof".utf8)
        let testnetBundle = CloakAztecLocalProofBundle(
            proofScheme: CloakAztecZkTlsScheme.primusV1.rawValue,
            notaryLabel: "Primus zkTLS Attestor",
            publicSignals: CloakAztecProofPublicSignals(
                fiatCurrency: .eur,
                fiatAmountMinor: 2_500,
                timestampBucket: "2026-12-16",
                recipientCommitment: Self.sampleRecipientCommitment
            ),
            proofCommitment: CloakAztecLocalProofVerifier.payloadCommitment(for: testnetWitness),
            nullifierHash: Self.sampleNullifierHash,
            proofPayloadBase64: testnetWitness.base64EncodedString()
        )
        let testnetJSON = String(decoding: try RegentsJSON.encode(testnetBundle), as: UTF8.self)
        let (testnetReq, _) = try CloakAztecLocalProofVerifier.verify(rawJSON: testnetJSON, against: testnetSession, now: now)
        #expect(testnetReq.networkMode == "tor_only")
    }

    @Test("ApprovalBindingV3 enforces Aztec preview/Tor/local-proof gates and signs canonical JCS digest")
    func approvalBindingV3AztecSafetyGatesAndSignature() throws {
        let artifactDigest = try CloakAztecProtocol.canonicalApprovalArtifactSha256(
            action: .fund,
            intentHash: Self.sampleIntentHash,
            network: .testnet,
            nullifierHash: Self.sampleNullifierHash,
            proofCommitment: Self.sampleProofCommitment,
            sessionId: Self.sampleSessionID,
            targetAsset: .oxdai
        )
        #expect(CloakApprovalBindingV3.isValidSHA256PrefixedDigest(artifactDigest))

        func makeApproval(
            kind: CloakRemoteApprovalKind = .aztecZkTlsFund,
            meta: CloakApprovalAztecZkTlsMetadata?
        ) -> CloakRemoteApprovalRequest {
            CloakRemoteApprovalRequest(
                id: UUID(uuidString: "A1100000-0000-0000-0000-000000000042")!,
                kind: kind,
                title: "Aztec Revolut Deposit",
                summary: "Deposit €25.00 EUR into shielded OXDAI on Aztec Testnet.",
                amountMicroUSD: 27_000_000,
                formattedAmount: "$27.00",
                sourceRail: "revolut",
                destinationRail: "aztec",
                destinationAddress: "0x1a2b..fe01",
                reason: "User-initiated Revolut zkTLS shielded deposit",
                deviceName: "Mac Studio",
                createdAt: "2026-12-16T08:00:00Z",
                expiresAt: "2026-12-16T08:10:00Z",
                challengeNonce: "nonce-aztec-001",
                aztecZkTlsMetadata: meta,
                schemaVersion: 3,
                stage: kind == .aztecZkTlsClaim ? .execute : .claimOrFund,
                artifactOrArgsSha256: artifactDigest,
                currency: "USD",
                policyEpoch: 7,
                postureHash: Self.samplePostureHash,
                approvingPrincipalId: "owner-1"
            )
        }

        // Valid Testnet + Tor + verified local proof passes safety gate and signs P-256 v3.
        let validMeta = CloakApprovalAztecZkTlsMetadata(
            network: "aztec-testnet",
            isPreviewNetwork: true,
            fiatRail: "revolut",
            fiatAmountDisplay: "€25.00 EUR",
            zkTlsScheme: "zktls_tlsnotary_v1",
            notaryLabel: "TLSNotary Local Verifier",
            proofCommitment: Self.sampleProofCommitment,
            nullifierHash: Self.sampleNullifierHash,
            aztecRecipientShort: "0x1a2b..fe01",
            torRouted: true,
            localProofVerified: true
        )
        let validReq = makeApproval(meta: validMeta)
        #expect(validReq.safetyBlockReason == nil)
        let binding = try validReq.validatedApprovalBindingV3(approvingDeviceId: "iPhone 16 Pro")
        let key = P256.Signing.PrivateKey()
        let sig = try CloakRemoteApprovalDecisionRequest.signV3(binding: binding, decision: .approved, using: key)
        #expect(sig.hasPrefix(CloakCompanionProtocol.approvalSignaturePrefix))
        #expect(CloakRemoteApprovalDecisionRequest.verifyV3Signature(sig, binding: binding, decision: .approved, publicKey: key.publicKey))

        // Sandbox allows non-Tor loopback.
        let sandboxMeta = CloakApprovalAztecZkTlsMetadata(
            network: "aztec-sandbox",
            isPreviewNetwork: true,
            fiatAmountDisplay: "€25.00 EUR",
            notaryLabel: "TLSNotary Local Verifier",
            proofCommitment: Self.sampleProofCommitment,
            nullifierHash: Self.sampleNullifierHash,
            torRouted: false,
            localProofVerified: true
        )
        #expect(makeApproval(meta: sandboxMeta).safetyBlockReason == nil)

        // Testnet without Tor is blocked.
        let clearnetTestnet = CloakApprovalAztecZkTlsMetadata(
            network: "aztec-testnet",
            isPreviewNetwork: true,
            fiatAmountDisplay: "€25.00 EUR",
            notaryLabel: "TLSNotary Local Verifier",
            proofCommitment: Self.sampleProofCommitment,
            nullifierHash: Self.sampleNullifierHash,
            torRouted: false,
            localProofVerified: true
        )
        #expect(makeApproval(meta: clearnetTestnet).safetyBlockReason?.contains("Tor") == true)

        // Mainnet / non-preview is blocked.
        let mainnetMeta = CloakApprovalAztecZkTlsMetadata(
            network: "aztec-mainnet",
            isPreviewNetwork: false,
            fiatAmountDisplay: "€25.00 EUR",
            notaryLabel: "TLSNotary Local Verifier",
            proofCommitment: Self.sampleProofCommitment,
            nullifierHash: Self.sampleNullifierHash,
            torRouted: true,
            localProofVerified: true
        )
        #expect(makeApproval(meta: mainnetMeta).safetyBlockReason?.contains("Sandbox and Testnet") == true)

        // Unverified local proof is blocked.
        let unverifiedMeta = CloakApprovalAztecZkTlsMetadata(
            network: "aztec-sandbox",
            isPreviewNetwork: true,
            fiatAmountDisplay: "€25.00 EUR",
            notaryLabel: "TLSNotary Local Verifier",
            proofCommitment: Self.sampleProofCommitment,
            nullifierHash: Self.sampleNullifierHash,
            torRouted: true,
            localProofVerified: false
        )
        #expect(makeApproval(meta: unverifiedMeta).safetyBlockReason?.contains("local verification") == true)

        // Missing metadata on aztec_zktls_fund is blocked.
        #expect(makeApproval(meta: nil).safetyBlockReason?.contains("missing") == true)

        // Local-Only policy guard blocks desktop handoff actions.
        #expect(!CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: .localOnly))
        #expect(CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: .cloudAllowed))
    }

    @Test("EUR and GBP remote approvals format matching fiat symbols and block spoofed or unparseable display labels")
    func eurAndGbpApprovalDisplayAndMismatchGuards() throws {
        let artifactDigest = try CloakAztecProtocol.canonicalApprovalArtifactSha256(
            action: .fund,
            intentHash: Self.sampleIntentHash,
            network: .sandbox,
            nullifierHash: Self.sampleNullifierHash,
            proofCommitment: Self.sampleProofCommitment,
            sessionId: Self.sampleSessionID,
            targetAsset: .oxdai
        )
        let validMeta = CloakApprovalAztecZkTlsMetadata(
            network: "aztec-sandbox",
            isPreviewNetwork: true,
            fiatRail: "revolut",
            fiatAmountDisplay: "€25.00 EUR",
            zkTlsScheme: "zktls_tlsnotary_v1",
            notaryLabel: "TLSNotary Local Verifier",
            proofCommitment: Self.sampleProofCommitment,
            nullifierHash: Self.sampleNullifierHash,
            aztecRecipientShort: "0x1a2b..fe01",
            torRouted: true,
            localProofVerified: true
        )

        func makeFiatApproval(currency: String, amountMicro: UInt64, formatted: String) -> CloakRemoteApprovalRequest {
            CloakRemoteApprovalRequest(
                id: UUID(uuidString: "A1100000-0000-0000-0000-000000000099")!,
                kind: .aztecZkTlsFund,
                title: "Aztec Revolut Deposit",
                summary: "Deposit into shielded OXDAI on Aztec Sandbox.",
                amountMicroUSD: amountMicro,
                formattedAmount: formatted,
                sourceRail: "revolut",
                destinationRail: "aztec",
                destinationAddress: "0x1a2b..fe01",
                reason: "User-initiated Revolut zkTLS shielded deposit",
                deviceName: "Mac Studio",
                createdAt: "2026-12-16T08:00:00Z",
                expiresAt: "2026-12-16T08:10:00Z",
                challengeNonce: "nonce-eur-001",
                aztecZkTlsMetadata: validMeta,
                schemaVersion: 3,
                stage: .claimOrFund,
                artifactOrArgsSha256: artifactDigest,
                currency: currency,
                policyEpoch: 7,
                postureHash: Self.samplePostureHash,
                approvingPrincipalId: "owner-1"
            )
        }

        // Valid EUR approval (dot and EU comma formatting)
        let validEUR = makeFiatApproval(currency: "EUR", amountMicro: 25_000_000, formatted: "€25.00 EUR")
        #expect(validEUR.verifiedDisplayAmount == "€25.00 EUR")
        #expect(validEUR.amountMismatchWarning == nil)
        #expect(validEUR.safetyBlockReason == nil)

        let validEUComma = makeFiatApproval(currency: "EUR", amountMicro: 25_500_000, formatted: "€25,50 EUR")
        #expect(validEUComma.verifiedDisplayAmount == "€25.50 EUR")
        #expect(validEUComma.amountMismatchWarning == nil)
        #expect(validEUComma.safetyBlockReason == nil)

        // Valid GBP approval
        let validGBP = makeFiatApproval(currency: "GBP", amountMicro: 12_500_000, formatted: "£12.50 GBP")
        #expect(validGBP.verifiedDisplayAmount == "£12.50 GBP")
        #expect(validGBP.amountMismatchWarning == nil)
        #expect(validGBP.safetyBlockReason == nil)

        // Spoofed EUR numeric mismatch (1000x overcharge attempt) MUST block
        let spoofedEUR = makeFiatApproval(currency: "EUR", amountMicro: 5_000_000_000, formatted: "€5.00 EUR")
        #expect(spoofedEUR.amountMismatchWarning != nil)
        #expect(spoofedEUR.safetyBlockReason?.contains("Blocked:") == true)

        // Unparseable EUR display label MUST block (never fail open)
        let unparseableEUR = makeFiatApproval(currency: "EUR", amountMicro: 5_000_000, formatted: "€five EUR")
        #expect(unparseableEUR.amountMismatchWarning != nil)
        #expect(unparseableEUR.safetyBlockReason?.contains("Blocked:") == true)

        // Mismatched currency symbol/code MUST block
        let wrongSymbol = makeFiatApproval(currency: "EUR", amountMicro: 25_000_000, formatted: "$25.00 USD")
        #expect(wrongSymbol.amountMismatchWarning != nil)
        #expect(wrongSymbol.safetyBlockReason?.contains("Blocked:") == true)

        // Spoofed GBP numeric mismatch MUST block
        let spoofedGBP = makeFiatApproval(currency: "GBP", amountMicro: 99_000_000, formatted: "£9.90 GBP")
        #expect(spoofedGBP.amountMismatchWarning != nil)
        #expect(spoofedGBP.safetyBlockReason?.contains("Blocked:") == true)
    }
}
