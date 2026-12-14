import Foundation
import RegentsCore
import Testing

@Suite("RegentsAccountModels")
struct RegentsAccountModelsTests {
    // MARK: - Unified Regents Account Summary

    @Test("RegentsAccountSummary decodes contract JSON and formats handle, Keyfleet Key, wallets, and devices")
    func accountSummaryDecodingAndFormatting() throws {
        let json = """
        {
          "account": {
            "handle": "sean",
            "displayName": "Sean",
            "privyUserId": "did:privy:user_123",
            "keyfleetKey": {
              "id": "kf_key_01",
              "label": "Keyfleet Key #42",
              "verified": true,
              "fingerprint": "kf:a1b2c3d4e5f67890"
            },
            "primarySmartAccount": "0x1111111111111111111111111111111111111111",
            "linkedWallets": [
              {
                "address": "0x1111111111111111111111111111111111111111",
                "label": "Base Smart Account",
                "kind": "smart_account",
                "chainId": 8453,
                "isPrimary": true
              },
              {
                "address": "0x2222222222222222222222222222222222222222",
                "label": "Treasury Agent",
                "kind": "agent",
                "chainId": 8453,
                "isPrimary": false
              }
            ],
            "pairedDevices": [
              {
                "id": "dev_iphone",
                "name": "Sean's iPhone 16 Pro",
                "kind": "iphone",
                "lastSeenAt": "2026-12-06T18:00:00.000Z",
                "pairedAt": "2026-11-01T10:00:00.000Z"
              },
              {
                "id": "dev_mac",
                "name": "Cloak MacBook Pro",
                "kind": "cloak_mac",
                "lastSeenAt": "2026-12-06T17:58:00.000Z",
                "pairedAt": "2026-11-15T09:30:00.000Z"
              }
            ],
            "source": "regents_bridge"
          }
        }
        """

        let decoded = try JSONDecoder().decode(RegentsAccountResponse.self, from: Data(json.utf8))
        let account = decoded.account
        #expect(account.formattedHandle == "@sean")
        #expect(account.resolvedTitle == "Sean")
        #expect(account.hasVerifiedKeyfleetKey)
        #expect(account.keyfleetKey?.shortFingerprint == "kf:a1b…f67890")
        #expect(account.shortPrimarySmartAccount == "0x1111…1111")
        #expect(account.linkedWalletsCount == 2)
        #expect(account.pairedDevicesCount == 2)
        #expect(account.linkedWallets[0].kind == .smartAccount)
        #expect(account.pairedDevices[1].kind == .cloakMac)
        #expect(account.source == .regentsBridge)

        // Handles already starting with @ or blank strings normalize cleanly
        let atHandle = RegentsAccountSummary(handle: "@alice", privyUserId: "did:privy:2")
        #expect(atHandle.formattedHandle == "@alice")
        let emptyHandle = RegentsAccountSummary(handle: "   ", privyUserId: "did:privy:3")
        #expect(emptyHandle.formattedHandle == "@regent")
    }

    // MARK: - Spend Policy Engine (Fail-Closed)

    @Test("RegentSpendPolicy evaluates fail-closed across limits, thresholds, pause, zero, and overflow")
    func spendPolicyFailClosedEvaluation() {
        let fiveDollars = BaseUSDC(microUnits: 5_000_000)
        let twoDollars = BaseUSDC(microUnits: 2_000_000)
        let threeDollars = BaseUSDC(microUnits: 3_000_000)
        let sixDollars = BaseUSDC(microUnits: 6_000_000)

        // Missing policy fails closed to require Face ID
        #expect(RegentSpendPolicy.evaluate(nil, amountUSDC: twoDollars) == .requireFaceID(reason: .missingPolicy))
        #expect(RegentSpendPolicy.evaluate(nil, amountUSDC: .zero) == .deny(reason: .invalidAmount))

        // Balanced policy: $5/day auto-approve, Face ID above $5, $2 already spent
        let policy = RegentSpendPolicy(
            subjectId: "ag_1",
            subjectName: "Muse Alpha",
            subjectKind: .agent,
            dailyAutoApproveLimitUSDC: fiveDollars,
            faceIDThresholdUSDC: fiveDollars,
            spentTodayUSDC: twoDollars,
            isPaused: false
        )
        #expect(policy.remainingDailyAutoApproveUSDC == threeDollars)
        #expect(policy.dailyUtilizationFraction == 0.4)
        #expect(policy.humanRuleSummary == "Auto-approve up to $5/day · Face ID above $5 · Pause anytime")

        // Within remaining daily cap & <= Face ID threshold -> auto-approve
        #expect(policy.evaluate(amountUSDC: threeDollars) == .autoApprove(remainingDailyUSDC: .zero))
        #expect(policy.evaluate(amountUSDC: BaseUSDC(microUnits: 1_500_000)) == .autoApprove(remainingDailyUSDC: BaseUSDC(microUnits: 1_500_000)))

        // Exceeds remaining daily cap (but <= single-tx Face ID threshold) -> require Face ID
        #expect(policy.evaluate(amountUSDC: BaseUSDC(microUnits: 3_000_001)) == .requireFaceID(reason: .exceedsDailyAutoApproveLimit))

        // Exceeds Face ID threshold -> require Face ID
        #expect(policy.evaluate(amountUSDC: sixDollars) == .requireFaceID(reason: .exceedsFaceIDThreshold))

        // Zero amount & invalid string amounts fail closed -> deny
        #expect(policy.evaluate(amountUSDC: .zero) == .deny(reason: .invalidAmount))
        #expect(policy.evaluate(amountString: "-1.00") == .deny(reason: .invalidAmount))
        #expect(policy.evaluate(amountString: "not-a-number") == .deny(reason: .invalidAmount))
        #expect(policy.evaluate(amountString: "0") == .deny(reason: .invalidAmount))
        #expect(policy.evaluate(amountString: "2.50") == .autoApprove(remainingDailyUSDC: BaseUSDC(microUnits: 500_000)))

        // Paused policy ALWAYS denies even tiny amounts
        var paused = policy
        paused.isPaused = true
        #expect(paused.evaluate(amountUSDC: BaseUSDC(microUnits: 1)) == .deny(reason: .policyPaused))
        #expect(paused.evaluate(amountString: "1.00") == .deny(reason: .policyPaused))

        // $0 daily limit or $0 Face ID threshold fails closed to Face ID
        let strict = RegentSpendPolicy(
            subjectId: "cloak-mac",
            subjectName: "Cloak on Mac",
            subjectKind: .cloakMac,
            dailyAutoApproveLimitUSDC: .zero,
            faceIDThresholdUSDC: .zero,
            spentTodayUSDC: .zero,
            isPaused: false
        )
        #expect(strict.evaluate(amountUSDC: BaseUSDC(microUnits: 1)) == .requireFaceID(reason: .autoApproveDisabled))

        // UInt64 overflow on spentToday + amount fails closed to deny
        let overflowPolicy = RegentSpendPolicy(
            subjectId: "ag_overflow",
            subjectName: "Overflow Test",
            dailyAutoApproveLimitUSDC: BaseUSDC(microUnits: UInt64.max),
            faceIDThresholdUSDC: BaseUSDC(microUnits: UInt64.max),
            spentTodayUSDC: BaseUSDC(microUnits: UInt64.max - 10),
            isPaused: false
        )
        #expect(overflowPolicy.evaluate(amountUSDC: BaseUSDC(microUnits: 11)) == .deny(reason: .dailyOverflow))
    }

    @Test("RegentSpendPolicy wire JSON round-trip matches micro-USDC backend contract")
    func spendPolicyWireRoundTrip() throws {
        let json = """
        {
          "policy": {
            "subjectId": "cloak_mac_01",
            "subjectName": "Cloak MacBook Pro",
            "subjectKind": "cloak_mac",
            "dailyAutoApproveLimitMicroUSDC": 25000000,
            "faceIdThresholdMicroUSDC": 10000000,
            "spentTodayMicroUSDC": 4500000,
            "isPaused": false,
            "updatedAt": "2026-12-06T18:00:00.000Z",
            "resetAt": "2026-12-07T00:00:00.000Z"
          }
        }
        """
        let decoded = try JSONDecoder().decode(SpendPolicySingleResponse.self, from: Data(json.utf8))
        let policy = decoded.policy
        #expect(policy.subjectKind == .cloakMac)
        #expect(policy.dailyAutoApproveLimitUSDC == BaseUSDC(microUnits: 25_000_000))
        #expect(policy.faceIDThresholdUSDC == BaseUSDC(microUnits: 10_000_000))
        #expect(policy.spentTodayUSDC == BaseUSDC(microUnits: 4_500_000))
        #expect(policy.resetDate != nil)

        let putBody = UpdateSpendPolicyRequest(from: policy)
        let encoded = try JSONEncoder().encode(putBody)
        let dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(dict["subjectId"] as? String == "cloak_mac_01")
        #expect(dict["subjectKind"] as? String == "cloak_mac")
        #expect(dict["dailyAutoApproveLimitMicroUSDC"] as? UInt64 == 25_000_000)
        #expect(dict["faceIdThresholdMicroUSDC"] as? UInt64 == 10_000_000)
        #expect(dict["isPaused"] as? Bool == false)
    }

    // MARK: - Unified Activity Ledger & Safe CSV/JSON Export

    @Test("UnifiedActivityItem validates BaseScan URLs strictly and neutralizes CSV formula injection", arguments: [
        ("=CMD|' /C calc'!A0", "'=CMD|' /C calc'!A0"),
        ("+SUM(A1:A5)", "'+SUM(A1:A5)"),
        ("-2+3", "'-2+3"),
        ("@HYPERLINK(\"http://evil\")", "\"'@HYPERLINK(\"\"http://evil\"\")\""),
        ("  =1+1", "\"'  =1+1\""),
        ("Simple, \"quoted\" title", "\"Simple, \"\"quoted\"\" title\""),
        ("Normal Receipt", "Normal Receipt"),
    ])
    func csvFormulaInjectionSafety(input: String, expected: String) {
        #expect(UnifiedActivityExporter.sanitizeCSVField(input) == expected)
    }

    @Test("UnifiedActivityItem validates BaseScan links and exports RFC 4180 CSV & JSON")
    func activityBaseScanAndExport() throws {
        let validHash = "0x" + String(repeating: "a1", count: 32)
        let validItem = UnifiedActivityItem(
            id: "act_1",
            kind: .paymentRequest,
            title: "=Muse Alpha",
            subtitle: "Base, \"priority\" refill",
            status: .complete,
            direction: .out,
            amountUSDC: "12.50",
            amountMicroUSDC: 12_500_000,
            counterparty: "0x2222…2222",
            txHash: validHash,
            baseScanUrl: "https://basescan.org/tx/\(validHash)",
            timestamp: "2026-12-06T18:00:00.000Z"
        )
        #expect(validItem.baseScanURL?.absoluteString == "https://basescan.org/tx/\(validHash)")
        #expect(validItem.formattedSignedAmount == "−$12.50")

        let epochItem = UnifiedActivityItem(
            id: "act_epoch",
            kind: .refill,
            title: "Epoch Zero",
            status: .failed,
            direction: .out,
            amountUSDC: "1.00",
            timestamp: "1970-01-01T00:00:00Z"
        )
        #expect(epochItem.parsedDate == nil)

        // Evil URL is rejected; falls back to nil when txHash is also invalid
        let evilItem = UnifiedActivityItem(
            id: "act_2",
            kind: .refill,
            title: "Venice Refill",
            status: .complete,
            direction: .out,
            amountUSDC: "5.00",
            txHash: "0x1234",
            baseScanUrl: "https://evil.example/tx/\(validHash)",
            timestamp: "2026-12-06T17:00:00.000Z"
        )
        #expect(evilItem.baseScanURL == nil)

        // HTTP (non-HTTPS) BaseScan URL is rejected, but valid txHash produces clean HTTPS URL
        let fallbackItem = UnifiedActivityItem(
            id: "act_3",
            kind: .onramp,
            title: "Coinbase Deposit",
            status: .complete,
            direction: .in,
            amountUSDC: "50.00",
            txHash: validHash,
            baseScanUrl: "http://basescan.org/tx/\(validHash)",
            timestamp: "2026-12-06T16:00:00.000Z"
        )
        #expect(fallbackItem.baseScanURL?.absoluteString == "https://basescan.org/tx/\(validHash)")

        let csv = UnifiedActivityExporter.exportCSV([validItem, evilItem])
        #expect(csv.hasPrefix("id,timestamp,kind,direction,status,title,subtitle,amountUSDC,amountMicroUSDC,counterparty,txHash,baseScanUrl\r\n"))
        #expect(csv.contains("'=Muse Alpha"))
        #expect(csv.contains("\"Base, \"\"priority\"\" refill\""))
        #expect(csv.hasSuffix("\r\n"))

        let jsonText = try UnifiedActivityExporter.exportJSON([validItem])
        #expect(jsonText.contains("\"count\" : 1"))
        #expect(jsonText.contains("\"id\" : \"act_1\""))
    }

    // MARK: - QR Sign-In Challenge

    @Test("RegentQRSignInChallenge enforces strict expiration and single-use status")
    func qrChallengeExpiry() {
        let now = Date(timeIntervalSince1970: 1_765_044_000)
        let future = RegentsTimestamp.format(now.addingTimeInterval(90))
        let past = RegentsTimestamp.format(now.addingTimeInterval(-10))

        let pending = RegentQRSignInChallenge(
            challengeId: "qr_1",
            target: .regentsWeb,
            origin: "regents.sh",
            deviceName: "Safari on macOS",
            locationHint: "San Francisco, US",
            expiresAt: future,
            status: .pending
        )
        #expect(!pending.isExpired(at: now))
        #expect(pending.canRespond(at: now))
        #expect(pending.remainingSeconds(at: now) == 90)

        let expired = RegentQRSignInChallenge(
            challengeId: "qr_2",
            target: .cloakMac,
            origin: "Cloak on Mac",
            expiresAt: past,
            status: .pending
        )
        #expect(expired.isExpired(at: now))
        #expect(!expired.canRespond(at: now))
        #expect(expired.remainingSeconds(at: now) == 0)

        let alreadyUsed = RegentQRSignInChallenge(
            challengeId: "qr_3",
            target: .regentsWeb,
            origin: "regents.sh",
            expiresAt: future,
            status: .approved
        )
        #expect(!alreadyUsed.canRespond(at: now))
    }

    // MARK: - Universal Privacy Mode State Machine

    @Test("RegentUniversalPrivacyState synchronizes all 4 shields and preserves individual overrides")
    func universalPrivacyStateAndOverrides() {
        var state = RegentUniversalPrivacyState(
            isMasterEnabled: false,
            hideBalances: true,
            appSwitcherCurtain: false,
            maskWidgets: false,
            cloakLocalOnly: false
        )
        #expect(state.activeCount == 1)

        // Enabling master Privacy Mode activates all 4 shields and saves prior baseline
        state.setMasterEnabled(true)
        #expect(state.isMasterEnabled)
        #expect(state.hideBalances && state.appSwitcherCurtain && state.maskWidgets && state.cloakLocalOnly)
        #expect(state.allowedConnectionsPolicy == .localOnly)
        #expect(state.statusSummary == "All 4 shields active")

        // User overrides Cloak Local-Only OFF while keeping master Privacy Mode active
        state.setSubsystem(.cloakLocalOnly, enabled: false)
        #expect(state.isMasterEnabled)
        #expect(state.hasCustomOverrides)
        #expect(!state.cloakLocalOnly)
        #expect(state.allowedConnectionsPolicy == .cloudAllowed)
        #expect(state.activeCount == 3)
        #expect(state.statusSummary == "3 of 4 shields active · Custom override")

        // Turning master OFF restores baseline (hideBalances was true before!) while keeping overridden cloakLocalOnly false
        state.setMasterEnabled(false)
        #expect(!state.isMasterEnabled)
        #expect(state.hideBalances == true)
        #expect(state.appSwitcherCurtain == false)
        #expect(state.maskWidgets == false)
        #expect(state.cloakLocalOnly == false)

        // Manually turning on all 4 shields auto-reflects master Privacy Mode ON
        state.setSubsystem(.appSwitcherCurtain, enabled: true)
        state.setSubsystem(.widgetMasking, enabled: true)
        state.setSubsystem(.cloakLocalOnly, enabled: true)
        #expect(state.isMasterEnabled)
        #expect(state.activeCount == 4)

        // Turning all 4 shields off individually steps master OFF
        for sub in RegentPrivacySubsystem.allCases {
            state.setSubsystem(sub, enabled: false)
        }
        #expect(!state.isMasterEnabled)
        #expect(state.activeCount == 0)
        #expect(state.statusSummary == "Standard posture")
    }

    // MARK: - RegentsAPIClient Pillar 3 Endpoints

    @Test("RegentsAPIClient calls /mobile/account, /mobile/spend-policies, /mobile/activity, and /mobile/qr-auth/* with exact contract")
    func apiClientPillar3Endpoints() async throws {
        let validHash = "0x" + String(repeating: "ab", count: 32)
        let wallet = try #require(EVMAddress("0x1111111111111111111111111111111111111111"))

        let client = RegentsAPIClient(
            baseURL: URL(string: "https://api.regents.test")!,
            tokenProvider: { "test-privy-jwt" },
            dataLoader: { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-privy-jwt")
                let url = try #require(request.url)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

                switch (request.httpMethod, url.path) {
                case ("GET", "/mobile/account"):
                    #expect(url.query?.contains("walletAddress=\(wallet.rawValue)") == true)
                    #expect(request.value(forHTTPHeaderField: "Privy-Id-Token") == "id-token-1")
                    let body = """
                    {"account":{"handle":"sean","displayName":"Sean","privyUserId":"did:privy:1","keyfleetKey":null,"primarySmartAccount":"\(wallet.rawValue)","linkedWallets":[],"pairedDevices":[],"source":"local_fallback"}}
                    """
                    return (Data(body.utf8), response)

                case ("GET", "/mobile/spend-policies"):
                    let body = """
                    {"policies":[{"subjectId":"ag_1","subjectName":"Muse","subjectKind":"agent","dailyAutoApproveLimitMicroUSDC":5000000,"faceIdThresholdMicroUSDC":5000000,"spentTodayMicroUSDC":1000000,"isPaused":false,"updatedAt":"2026-12-06T18:00:00.000Z","resetAt":"2026-12-07T00:00:00.000Z"}]}
                    """
                    return (Data(body.utf8), response)

                case ("PUT", "/mobile/spend-policies"):
                    let body = """
                    {"policy":{"subjectId":"ag_1","subjectName":"Muse","subjectKind":"agent","dailyAutoApproveLimitMicroUSDC":25000000,"faceIdThresholdMicroUSDC":10000000,"spentTodayMicroUSDC":1000000,"isPaused":true,"updatedAt":"2026-12-06T18:01:00.000Z","resetAt":"2026-12-07T00:00:00.000Z"}}
                    """
                    return (Data(body.utf8), response)

                case ("GET", "/mobile/activity"):
                    if url.query?.contains("format=csv") == true {
                        let csv = "id,timestamp,kind,direction,status,title,subtitle,amountUSDC,amountMicroUSDC,counterparty,txHash,baseScanUrl\r\nact_1,2026-12-06T18:00:00.000Z,onramp,in,complete,Coinbase Deposit,,25.00,25000000,,\(validHash),https://basescan.org/tx/\(validHash)\r\n"
                        return (Data(csv.utf8), response)
                    }
                    let body = """
                    {"items":[{"id":"act_1","kind":"onramp","title":"Coinbase Deposit","subtitle":null,"status":"complete","direction":"in","amountUSDC":"25.00","amountMicroUSDC":25000000,"counterparty":null,"txHash":"\(validHash)","baseScanUrl":"https://basescan.org/tx/\(validHash)","timestamp":"2026-12-06T18:00:00.000Z"}],"nextCursor":"cur_2"}
                    """
                    return (Data(body.utf8), response)

                case ("GET", "/mobile/qr-auth/chal_99"):
                    let body = """
                    {"challenge":{"challengeId":"chal_99","target":"regents_web","origin":"regents.sh","deviceName":"Safari","locationHint":"NYC","expiresAt":"2026-12-06T18:05:00.000Z","status":"pending","approvedAt":null}}
                    """
                    return (Data(body.utf8), response)

                case ("POST", "/mobile/qr-auth/approve"):
                    let body = """
                    {"challenge":{"challengeId":"chal_99","target":"regents_web","origin":"regents.sh","deviceName":"Safari","locationHint":"NYC","expiresAt":"2026-12-06T18:05:00.000Z","status":"approved","approvedAt":"2026-12-06T18:02:00.000Z"},"linkedDevice":{"id":"dev_web","name":"Safari","kind":"web","lastSeenAt":"2026-12-06T18:02:00.000Z","pairedAt":"2026-12-06T18:02:00.000Z"}}
                    """
                    return (Data(body.utf8), response)

                default:
                    Issue.record("Unexpected request: \(request.httpMethod ?? "?") \(url.absoluteString)")
                    return (Data(), response)
                }
            }
        )

        let account = try await client.fetchAccountSummary(walletAddress: wallet, privyIDToken: "id-token-1")
        #expect(account.formattedHandle == "@sean")
        #expect(account.source == .localFallback)

        let policies = try await client.listSpendPolicies()
        #expect(policies.count == 1)
        #expect(policies[0].dailyAutoApproveLimitUSDC == BaseUSDC(microUnits: 5_000_000))

        var updated = policies[0]
        updated.dailyAutoApproveLimitUSDC = BaseUSDC(microUnits: 25_000_000)
        updated.faceIDThresholdUSDC = BaseUSDC(microUnits: 10_000_000)
        updated.isPaused = true
        let saved = try await client.upsertSpendPolicy(updated)
        #expect(saved.isPaused)
        #expect(saved.dailyAutoApproveLimitUSDC == BaseUSDC(microUnits: 25_000_000))

        let page = try await client.fetchUnifiedActivity(limit: 25)
        #expect(page.items.count == 1)
        #expect(page.nextCursor == "cur_2")
        #expect(page.items[0].baseScanURL?.absoluteString == "https://basescan.org/tx/\(validHash)")

        let csv = try await client.fetchUnifiedActivityCSV(limit: 25)
        #expect(csv.contains("Coinbase Deposit"))

        let challenge = try await client.fetchQRAuthChallenge(challengeID: "chal_99")
        #expect(challenge.status == .pending)
        #expect(challenge.target == .regentsWeb)

        let approved = try await client.submitQRAuthDecision(
            challengeID: "chal_99",
            decision: .approve,
            deviceName: "Sean's iPhone",
            biometricVerified: true
        )
        #expect(approved.challenge.status == .approved)
        #expect(approved.linkedDevice?.kind == .web)
    }

    @Test("RegentsAPIClient decodes 403/409/410 QR auth error envelopes cleanly")
    func qrAuthErrorEnvelopes() async {
        let cases: [(Int, String, String)] = [
            (403, "BiometricVerificationRequired", "Face ID is required."),
            (409, "QrChallengeAlreadyUsed", "This QR code has already been used."),
            (410, "QrChallengeExpired", "This QR code has expired."),
        ]

        for (status, code, message) in cases {
            let client = RegentsAPIClient(
                baseURL: URL(string: "https://api.regents.test")!,
                tokenProvider: { "test-privy-jwt" },
                dataLoader: { request in
                    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                    let body = #"{"error":{"code":"\#(code)","message":"\#(message)"}}"#
                    return (Data(body.utf8), response)
                }
            )
            do {
                _ = try await client.submitQRAuthDecision(
                    challengeID: "chal_err",
                    decision: .approve,
                    biometricVerified: false
                )
                Issue.record("Expected HTTP \(status) error")
            } catch {
                #expect(error == .http(status: status, code: code, message: message))
            }
        }
    }

    @Test("UnifiedActivityItem.mergeLocal merges payment requests in reverse-chronological order")
    func mergeLocalActivity() {
        let validHash = "0x" + String(repeating: "c2", count: 32)
        let req1 = MobilePaymentRequest(
            id: "req_old",
            agentId: "ag_1",
            agentName: "Muse",
            agentWallet: "0x1111111111111111111111111111111111111111",
            to: "0x2222222222222222222222222222222222222222",
            amount: "4.00",
            amountRaw: "4000000",
            note: "API credits",
            createdAt: "2026-12-06T12:00:00.000Z",
            status: .paid,
            txHash: validHash
        )
        let req2 = MobilePaymentRequest(
            id: "req_new",
            agentId: "ag_2",
            agentName: "Treasury",
            agentWallet: "0x1111111111111111111111111111111111111111",
            to: "0x3333333333333333333333333333333333333333",
            amount: "15.00",
            amountRaw: "15000000",
            note: "",
            createdAt: "2026-12-06T18:00:00.000Z",
            status: .waiting,
            txHash: nil
        )
        let merged = UnifiedActivityItem.mergeLocal(ramps: [], requests: [req1, req2])
        #expect(merged.map(\.id) == ["req:req_new", "req:req_old"])
        #expect(merged[0].status == .pending)
        #expect(merged[1].status == .complete)
        #expect(merged[1].baseScanURL?.absoluteString == "https://basescan.org/tx/\(validHash)")
    }

    // MARK: - Trio Machine Directory, Unified Inbox & Cross-Surface Wallet Reconciliation

    @Test("RegentsMachineDirectory and UnifiedInboxResponse decode flexible IDs, sprites, routines, and keyboard presence")
    func trioDirectoryAndInboxDecoding() throws {
        let dirJSON = """
        {
          "privyUserId": "did:privy:sean",
          "desktopActiveAtKeyboard": true,
          "cloakDesktops": [
            {
              "deviceId": "dev_mac_1",
              "platform": "macos",
              "label": "Sean Mac Studio",
              "boxPubKeyB64Url": "box-key-1",
              "tailscaleOrigin": "https://studio.tail1234.ts.net",
              "fingerprint": "0011223344556677",
              "lastSeenAtUnix": 1796828400,
              "activeAtKeyboard": true
            }
          ],
          "cloudSprites": [
            {
              "id": 42,
              "spriteName": "hermes-sprite",
              "url": "https://hermes-sprite.sprites.dev",
              "status": "sleeping",
              "observedAt": "2026-12-09T14:55:00Z",
              "wakeOnOpenOnly": true
            }
          ],
          "siwaAgents": [
            {
              "id": 7,
              "name": "Hermes",
              "harness": "hermes",
              "wallet": "0x1111111111111111111111111111111111111111",
              "lastContactAt": "2026-12-09T14:50:00Z"
            }
          ]
        }
        """

        let directory = try RegentsJSON.decode(RegentsMachineDirectory.self, from: Data(dirJSON.utf8))
        #expect(directory.desktopActiveAtKeyboard)
        #expect(directory.cloakDesktops.count == 1)
        #expect(directory.cloakDesktops[0].resolvedPlatform == .macos)
        #expect(directory.cloudSprites.count == 1)
        #expect(directory.cloudSprites[0].id == "42")
        #expect(!directory.cloudSprites[0].isAwake)
        #expect(directory.cloudSprites[0].statusLabel == "Asleep")
        #expect(directory.siwaAgents[0].id == "7")

        // Never-wake policy blocks background pass on sleeping sprite, permits explicit tap
        #expect(!MachineDirectoryPolicy.canRequestPass(targetKind: .cloudSprite, currentStatus: "sleeping", backgroundPoll: true))
        #expect(MachineDirectoryPolicy.canRequestPass(targetKind: .cloudSprite, currentStatus: "sleeping", backgroundPoll: false))
        #expect(MachineDirectoryPolicy.canRequestPass(targetKind: .cloudSprite, currentStatus: "running", backgroundPoll: true))
        #expect(MachineDirectoryPolicy.canRequestPass(targetKind: .cloakDesktop, currentStatus: "online", backgroundPoll: true))

        let inboxJSON = """
        {
          "desktopActiveAtKeyboard": true,
          "unreadCount": 2,
          "items": [
            {
              "id": "inbox-1",
              "kind": "cloak_approval",
              "approvalKind": "secret_tripwire",
              "externalId": "ext-1",
              "machineId": "dev_mac_1",
              "machineName": "Sean Mac Studio",
              "title": "Secret Tripwire Triggered",
              "summary": "Blocked outbound secret.",
              "status": "pending",
              "pushSuppressedReason": "desktop_keyboard_active",
              "createdAt": "2026-12-09T15:00:00Z"
            },
            {
              "id": 99,
              "kind": "techtree_routine",
              "title": "Techtree Eval Complete",
              "summary": "New checkpoint passed all checks.",
              "status": "pending",
              "createdAt": "2026-12-09T14:58:00Z"
            }
          ]
        }
        """
        let inbox = try RegentsJSON.decode(UnifiedInboxResponse.self, from: Data(inboxJSON.utf8))
        #expect(inbox.desktopActiveAtKeyboard)
        #expect(inbox.unreadCount == 2)
        #expect(inbox.items.count == 2)
        #expect(inbox.items[0].resolvedApprovalKind == .secretTripwire)
        #expect(inbox.items[0].pushSuppressedReason == "desktop_keyboard_active")
        #expect(inbox.items[1].id == "99")
        #expect(inbox.items[1].isRoutine)
    }

    @Test("RegentsAccountSummary reconciles iOS CDP Smart Account alongside Android Embedded EOA and Web Wallet")
    func accountCrossSurfaceWalletReconciliation() throws {
        let cdp = try #require(EVMAddress("0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB"))
        let androidEOA = "0x2222222222222222222222222222222222222222"
        let webWallet = "0x3333333333333333333333333333333333333333"

        let summary = RegentsAccountSummary(
            handle: "@sean",
            displayName: "Sean",
            privyUserId: "did:privy:sean",
            primarySmartAccount: cdp.rawValue,
            linkedWallets: [
                RegentsLinkedWallet(address: androidEOA, label: "Embedded Wallet", kind: .embedded, chainId: 8453, isPrimary: false),
                RegentsLinkedWallet(address: webWallet, label: "External Wallet", kind: .external, chainId: 8453, isPrimary: false),
            ],
            source: .regentsBridge
        )

        let reconciled = summary.reconcilingLocalSigner(smartAccount: cdp)
        #expect(reconciled.activeSignerAddress == cdp.rawValue)
        #expect(reconciled.primarySmartAccount == cdp.rawValue)
        #expect(reconciled.linkedWallets.count == 3)
        #expect(reconciled.linkedWallets[0].label == "iOS Smart Account (CDP)")
        #expect(reconciled.linkedWallets[0].isPrimary)
        #expect(reconciled.linkedWallets[1].label == "Android Embedded Wallet")
        #expect(reconciled.linkedWallets[2].label == "Web Wallet")
    }

    @Test("RegentsAPIClient calls Trio /mobile/account/wallet, /mobile/directory, /pass, /mobile/inbox, and /ack with Privy-Id-Token")
    func apiClientTrioEndpoints() async throws {
        let smart = try #require(EVMAddress("0x4B0897b0513fdC7C541B6d9D7E929C4e5364D2dB"))
        let client = RegentsAPIClient(
            baseURL: URL(string: "https://api.regents.test")!,
            tokenProvider: { "privy-access-jwt" },
            dataLoader: { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer privy-access-jwt")
                #expect(request.value(forHTTPHeaderField: "Privy-Id-Token") == "privy-id-tok")
                let url = try #require(request.url)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

                switch (request.httpMethod, url.path) {
                case ("POST", "/mobile/account/wallet"):
                    let body = """
                    {"wallet":{"address":"\(smart.rawValue)","label":"iOS Smart Account (CDP)","kind":"smart_account","chainId":8453,"isPrimary":true},"linkedWallets":[{"address":"\(smart.rawValue)","label":"iOS Smart Account (CDP)","kind":"smart_account","chainId":8453,"isPrimary":true}]}
                    """
                    return (Data(body.utf8), response)

                case ("GET", "/mobile/directory"):
                    let body = """
                    {"privyUserId":"did:privy:sean","desktopActiveAtKeyboard":false,"cloakDesktops":[],"cloudSprites":[{"id":"sp-1","spriteName":"hermes-1","status":"sleeping","wakeOnOpenOnly":true}],"siwaAgents":[]}
                    """
                    return (Data(body.utf8), response)

                case ("POST", "/mobile/directory/machines/sp-1/pass"):
                    let body = """
                    {"passToken":"tok-300","machineId":"sp-1","targetKind":"cloud_sprite","endpointUrl":"https://hermes-1.sprites.dev","status":"sleeping","expiresAtUnix":1796828700,"ttlSeconds":300}
                    """
                    return (Data(body.utf8), response)

                case ("GET", "/mobile/inbox"):
                    let body = """
                    {"items":[{"id":"in-1","kind":"keyfleet_routine","title":"Digest","summary":"All clear","status":"pending","createdAt":"2026-12-09T15:00:00Z"}],"unreadCount":1,"desktopActiveAtKeyboard":false}
                    """
                    return (Data(body.utf8), response)

                case ("POST", "/mobile/inbox/in-1/ack"):
                    let body = """
                    {"item":{"id":"in-1","kind":"keyfleet_routine","title":"Digest","summary":"All clear","status":"acknowledged","createdAt":"2026-12-09T15:00:00Z"}}
                    """
                    return (Data(body.utf8), response)

                default:
                    Issue.record("Unexpected Trio request: \(request.httpMethod ?? "?") \(url.absoluteString)")
                    return (Data(), response)
                }
            }
        )

        let reg = try await client.registerMobileWallet(address: smart, privyIDToken: "privy-id-tok")
        #expect(reg.wallet.label == "iOS Smart Account (CDP)")

        let dir = try await client.fetchDirectory(privyIDToken: "privy-id-tok")
        #expect(dir.cloudSprites.count == 1)

        let pass = try await client.mintMachinePass(machineId: "sp-1", targetKind: .cloudSprite, backgroundPoll: false, privyIDToken: "privy-id-tok")
        #expect(pass.passToken == "tok-300")

        let inbox = try await client.fetchInbox(privyIDToken: "privy-id-tok")
        #expect(inbox.unreadCount == 1)

        let acked = try await client.ackInboxItem(id: "in-1", status: .acknowledged, privyIDToken: "privy-id-tok")
        #expect(acked.status == .acknowledged)
    }
}
