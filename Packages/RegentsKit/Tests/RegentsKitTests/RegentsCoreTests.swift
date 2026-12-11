import CryptoKit
import Foundation
@testable import RegentsCore
import Testing

@Suite("RegentsCore")
struct RegentsCoreTests {
    @Test("BIP-39 wordlist holds all 2,048 words, including those at line breaks in the source")
    func bip39WordlistIsComplete() {
        #expect(BIP39EnglishWordlist.words.count == 2048)
        #expect(BIP39EnglishWordlist.words.contains("acid"))
        #expect(BIP39EnglishWordlist.words.contains("acoustic"))
    }

    // MARK: - BaseUSDC & EVMAddress

    @Test("BaseUSDC parses valid human amounts and rejects invalid inputs")
    func baseUSDCParsing() {
        #expect(BaseUSDC.parse("1")?.microUnits == 1_000_000)
        #expect(BaseUSDC.parse("$12.50")?.microUnits == 12_500_000)
        #expect(BaseUSDC.parse("0.000001")?.microUnits == 1)
        #expect(BaseUSDC.parse("1,234.567890")?.microUnits == 1_234_567_890)
        #expect(BaseUSDC.parse("0", allowZero: true)?.microUnits == 0)

        #expect(BaseUSDC.parse("0") == nil)
        #expect(BaseUSDC.parse("-5") == nil)
        #expect(BaseUSDC.parse("1.0000001") == nil)
        #expect(BaseUSDC.parse("abc") == nil)
        #expect(BaseUSDC.parse("") == nil)
        #expect(BaseUSDC.parse("1.2.3") == nil)
        #expect(BaseUSDC.parse("9999999999999999999999999") == nil)
    }

    @Test("BaseUSDC formats exact decimal strings without floating-point drift")
    func baseUSDCFormatting() {
        #expect(BaseUSDC(microUnits: 0).decimalString == "0.00")
        #expect(BaseUSDC(microUnits: 5_000_000).formattedUSD == "$5.00")
        #expect(BaseUSDC(microUnits: 125_000).decimalString == "0.125")
        #expect(BaseUSDC(microUnits: 1).decimalString == "0.000001")
        #expect(BaseUSDC.formatUSD("0.000001") == "$0.000001")
        let grouped = BaseUSDC.formatUSD("12345678.901234")
        #expect(grouped.hasPrefix("$"))
        #expect(grouped.contains("901234"))
        #expect(grouped.count > "$12345678.901234".count)
    }

    @Test("EVMAddress validates 20-byte hex format")
    func evmAddressValidation() {
        let addr = EVMAddress("0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913")
        #expect(addr != nil)
        #expect(addr?.shortDisplay == "0x8335…2913")
        #expect(EVMAddress("833589fCD6eDb6E08f4c7C32D4f71b54bdA02913") == nil)
        #expect(EVMAddress("0x1234") == nil)
        #expect(EVMAddress("0xZZZZ89fCD6eDb6E08f4c7C32D4f71b54bdA02913") == nil)
    }

    @Test("PreparedUsdcTransfer validates Base mainnet USDC transfer calldata strictly")
    func preparedTransferValidation() throws {
        let signer = try #require(EVMAddress("0x1111111111111111111111111111111111111111"))
        let validCalldata = "0xa9059cbb"
            + "0000000000000000000000002222222222222222222222222222222222222222"
            + "00000000000000000000000000000000000000000000000000000000004c4b40"

        let json = """
        {
          "action": "pay",
          "chain_id": 8453,
          "request_id": "req_1",
          "to": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
          "value": "0",
          "data": "\(validCalldata)",
          "expected_signer": "0x1111111111111111111111111111111111111111",
          "recipient": "0x2222222222222222222222222222222222222222",
          "amount_raw": "5000000"
        }
        """
        let prepared = try JSONDecoder().decode(PreparedUsdcTransfer.self, from: Data(json.utf8))
        #expect(prepared.validate(forSignedInWallet: signer))

        let wrongSigner = try #require(EVMAddress("0x9999999999999999999999999999999999999999"))
        #expect(!prepared.validate(forSignedInWallet: wrongSigner))

        let wrongChainJSON = json.replacingOccurrences(of: "8453", with: "1")
        let wrongChain = try JSONDecoder().decode(PreparedUsdcTransfer.self, from: Data(wrongChainJSON.utf8))
        #expect(!wrongChain.validate(forSignedInWallet: signer))
    }

    // MARK: - Inkling Chat Template & Stream Parser

    @Test("InklingChatTemplate emits exact Jinja effort levels and tool declarations")
    func inklingPromptRendering() {
        let prompt = InklingChatTemplate.renderPrompt(
            messages: [
                ChatMessage(role: .system, text: "Be brief."),
                ChatMessage(role: .user, text: "What is my balance?"),
            ],
            reasoningEffort: .medium,
            tools: RegentsToolSpec.assistantCatalog
        )

        #expect(prompt.contains("<|message_system|>tool_declare<|content_xml|>"))
        #expect(prompt.contains("\"name\":\"draft_agent_payment\""))
        #expect(prompt.contains("<|message_system|><|content_text|>Be brief.<|end_message|>"))
        #expect(prompt.contains("<|message_system|><|content_text|>Thinking effort level: 0.7<|end_message|>"))
        #expect(prompt.hasSuffix("<|message_user|><|content_text|>What is my balance?<|end_message|>"))
    }

    @Test("InklingStreamParser splits chunked thinking, text, and tool call blocks cleanly")
    func inklingStreamParserChunked() {
        let full = "<|message_model|><|content_thinking|>Need wallet balance.<|end_message|>"
            + "<|message_model|>get_wallet_balance<|content_invoke_tool_json|>{\"name\":\"get_wallet_balance\",\"args\":{}}<|end_message|>"
            + "<|message_model|><|content_text|>Checking now.<|end_message|><|content_model_end_sampling|>"

        var parser = InklingStreamParser()
        var thinking = ""
        var text = ""
        var calls: [ChatToolCall] = []

        // Feed 3-character slices to stress tag boundary splitting.
        var idx = full.startIndex
        while idx < full.endIndex {
            let next = full.index(idx, offsetBy: 3, limitedBy: full.endIndex) ?? full.endIndex
            for event in parser.push(String(full[idx..<next])) {
                switch event {
                case .thinking(let s): thinking += s
                case .text(let s): text += s
                case .toolCall(let c): calls.append(c)
                case .completed: break
                }
            }
            idx = next
        }
        for event in parser.finish() {
            switch event {
            case .thinking(let s): thinking += s
            case .text(let s): text += s
            case .toolCall(let c): calls.append(c)
            case .completed: break
            }
        }

        #expect(thinking == "Need wallet balance.")
        #expect(text == "Checking now.")
        #expect(calls.count == 1)
        #expect(calls.first?.name == "get_wallet_balance")
    }

    @Test("InklingStreamParser handles text before thinking in a single chunk without dropping text")
    func inklingStreamParserEarliestTagOrdering() {
        var parser = InklingStreamParser()
        let singleChunk = "<|message_model|><|content_text|>Hello!<|end_message|><|message_model|><|content_thinking|>Follow-up<|end_message|>"
        let events = parser.push(singleChunk) + parser.finish()
        let texts = events.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
        let thoughts = events.compactMap { if case .thinking(let s) = $0 { s } else { nil } }.joined()
        #expect(texts == "Hello!")
        #expect(thoughts == "Follow-up")
    }

    // MARK: - Regents Tools (Human-Signed Payment Guard)

    @Test("draft_agent_payment resolves named agent and always creates awaitingUser approval")
    func draftAgentPaymentCreatesHumanApproval() {
        let agent = MobileAgent(
            id: "ag_1",
            name: "Muse Alpha",
            kind: .muse,
            walletAddress: "0x2222222222222222222222222222222222222222",
            trust: .paired,
            addedAt: "2026-11-30T00:00:00Z",
            usdcBalance: "14.25"
        )
        let ctx = RegentsToolContext(
            walletAddress: "0x1111111111111111111111111111111111111111",
            usdcBalance: "100.00",
            ethBalance: "0.05",
            agents: [agent],
            paymentRequests: []
        )

        let call = ChatToolCall(
            name: "draft_agent_payment",
            argumentsJSON: #"{"recipient":"Muse Alpha","amount_usdc":"7.5","note":"API top-up"}"#
        )
        let result = RegentsToolExecutor.execute(call, context: ctx)
        #expect(result.walletApproval?.state == .awaitingUser)
        #expect(result.walletApproval?.recipientName == "Muse Alpha")
        #expect(result.walletApproval?.recipientAddress == agent.walletAddress)
        #expect(result.walletApproval?.amountUSDC == "7.50")
        #expect(result.outputJSON.contains("awaiting_user_approval"))

        let badCall = ChatToolCall(
            name: "draft_agent_payment",
            argumentsJSON: #"{"recipient":"Unknown","amount_usdc":"-5"}"#
        )
        let badResult = RegentsToolExecutor.execute(badCall, context: ctx)
        #expect(badResult.walletApproval == nil)
        #expect(badResult.outputJSON.contains("error"))
    }

    // MARK: - EncryptedChatStore

    @Test("EncryptedChatStore seals threads with ChaCha20-Poly1305 and blocks wrong keys")
    func encryptedChatStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "regents-chat-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "threads.sealed")
        let key = SymmetricKey(size: .bits256)
        let store = EncryptedChatStore(fileURL: file, key: key)

        let secretPhrase = "ultra-private-seed-phrase-canary-98765"
        let thread = ChatThread(
            title: "Private Note",
            route: .onDeviceInkling(effort: .high),
            toolsEnabled: true,
            messages: [ChatMessage(role: .user, text: secretPhrase)]
        )
        try store.save([thread])

        let rawDisk = try Data(contentsOf: file)
        #expect(!String(decoding: rawDisk, as: UTF8.self).contains(secretPhrase))

        let loaded = try store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.messages.first?.text == secretPhrase)

        let wrongStore = EncryptedChatStore(fileURL: file, key: SymmetricKey(size: .bits256))
        #expect(throws: Error.self) {
            _ = try wrongStore.load()
        }
    }

    // MARK: - RegentsAPIClient

    @Test("RegentsAPIClient sends Bearer auth and decodes hosted onramp and structured errors")
    func apiClientRequestsAndErrorEnvelopes() async throws {
        let wallet = try #require(EVMAddress("0x1111111111111111111111111111111111111111"))
        let baseURL = try #require(URL(string: "https://api.regents.test"))

        let client = RegentsAPIClient(
            baseURL: baseURL,
            tokenProvider: { "privy-jwt-123" },
            dataLoader: { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer privy-jwt-123")
                let url = try #require(request.url)
                if url.path == "/server/api" {
                    let body = try #require(request.httpBody)
                    let text = String(decoding: body, as: UTF8.self)
                    #expect(text.contains("onramp_session"))
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(#"{"session":{"onrampUrl":"https://pay.coinbase.com/buy/select-asset?sessionToken=abc"}}"#.utf8), resp)
                }
                let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":{"code":"NOT_FOUND","message":"Agent missing"}}"#.utf8), resp)
            }
        )

        let onrampURL = try await client.createHostedOnrampSession(
            partnerUserRef: "did:privy:user1",
            destinationAddress: wallet
        )
        #expect(onrampURL.host == "pay.coinbase.com")

        do {
            _ = try await client.getPaymentRequest(id: "req_missing")
            Issue.record("Expected RegentsAPIError.http")
        } catch let error {
            #expect(error == .http(status: 404, code: "NOT_FOUND", message: "Agent missing"))
        }
    }

    @Test("PairingCodeIssued and MobileAgent decode live server payloads and cached formats")
    func agentPairingAndRecordServerContractDecoding() throws {
        let decoder = JSONDecoder()

        // Live server POST /mobile/agents/pairing-codes omits name and kind
        let issuedJSON = #"{"code":"ABCD-EFGH","expiresAt":"2026-12-08T18:10:00.000Z"}"#
        let issued = try decoder.decode(PairingCodeIssued.self, from: Data(issuedJSON.utf8))
        #expect(issued.code == "ABCD-EFGH")
        #expect(issued.expiresAt == "2026-12-08T18:10:00.000Z")
        #expect(issued.name == nil)
        #expect(issued.kind == nil)

        // Live server GET /mobile/agents and POST .../confirm return paired (Bool) + createdAt
        let listJSON = """
        {
          "agents": [
            {
              "id": "ag_live_1",
              "name": "Contessa dots ios",
              "kind": "other",
              "walletAddress": "0x1111111111111111111111111111111111111111",
              "paired": true,
              "createdAt": "2026-12-08T18:05:00.000Z",
              "usdcBalance": "42.50"
            },
            {
              "id": "ag_live_2",
              "name": "Watch Wallet",
              "kind": "muse",
              "walletAddress": "0x2222222222222222222222222222222222222222",
              "paired": false,
              "createdAt": "2026-12-08T18:06:00.000Z",
              "usdcBalance": null
            }
          ],
          "balancesAvailable": true
        }
        """
        let list = try decoder.decode(AgentsListResponse.self, from: Data(listJSON.utf8))
        #expect(list.balancesAvailable)
        #expect(list.agents.count == 2)
        #expect(list.agents[0].trust == .paired)
        #expect(list.agents[0].addedAt == "2026-12-08T18:05:00.000Z")
        #expect(list.agents[0].usdcBalance == "42.50")
        #expect(list.agents[1].trust == .addressOnly)
        #expect(list.agents[1].usdcBalance == nil)

        // Round-trip cached MobileAgent preserves trust + addedAt
        let encoded = try JSONEncoder().encode(list.agents[0])
        let roundTripped = try decoder.decode(MobileAgent.self, from: encoded)
        #expect(roundTripped == list.agents[0])
    }

    @Test("PairingCodeStatus decodes OpenAPI v3 and legacy polling states")
    func pairingCodeStatusDecoding() throws {
        let decoder = JSONDecoder()
        let cases: [(String, PairingCodeStatus.Status)] = [
            (#"{"status":"waiting","expiresAt":"2026-12-01T00:10:00Z"}"#, .waiting),
            (#"{"status":"needs_confirmation","walletAddress":"0x1111111111111111111111111111111111111111"}"#, .awaitingConfirmation),
            (#"{"status":"awaiting_confirmation","walletAddress":"0x1111111111111111111111111111111111111111"}"#, .awaitingConfirmation),
            (#"{"status":"expired"}"#, .gone),
            (#"{"status":"gone"}"#, .gone),
        ]
        for (json, expected) in cases {
            let decoded = try decoder.decode(PairingCodeStatus.self, from: Data(json.utf8))
            #expect(decoded.status == expected)
        }
    }

    @Test("WritingModelOrder decodes shared tweet-writer-v5 stages and desktop download orders")
    func sharedTweetWriterOrderDecoding() throws {
        let json = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "product": "tweet-writer-v5",
          "stage": "choosePayment",
          "websiteURL": "https://regents.sh/techtree/account/orders/11111111-2222-3333-4444-555555555555"
        }
        """
        let order = try JSONDecoder().decode(WritingModelOrder.self, from: Data(json.utf8))
        #expect(order.product == WritingModelOrder.tweetWriterProduct)
        #expect(order.handle == nil)
        #expect(order.stage == .choosePayment)

        let unknownStageJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "product": "tweet-writer-v5",
          "stage": "futureStage"
        }
        """
        let unknown = try JSONDecoder().decode(WritingModelOrder.self, from: Data(unknownStageJSON.utf8))
        #expect(unknown.stage == .unavailable)
    }

    @Test("BaseUSDC.sum and subtractingClamped aggregate exact micro-units without overflow or drift")
    func baseUSDCAggregationMath() {
        let a = BaseUSDC.parse("1248.50")!
        let b = BaseUSDC.parse("420.00")!
        let c = BaseUSDC.parse("85.500001")!
        let total = BaseUSDC.sum([a, b, c])
        #expect(total.decimalString == "1754.000001")
        #expect(a.subtractingClamped(b).decimalString == "828.50")
        #expect(b.subtractingClamped(a) == .zero)
        #expect(BaseUSDC.sum([BaseUSDC(microUnits: UInt64.max), .oneDollar]).microUnits == UInt64.max)
    }
}
