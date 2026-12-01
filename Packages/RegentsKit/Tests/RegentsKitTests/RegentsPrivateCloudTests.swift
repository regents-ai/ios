import Foundation
import RegentsCore
import RegentsPrivateCloud
import Testing

private struct MockTransport: RemoteTransport {
    let handler: @Sendable (RemoteHTTPRequest) async throws -> RemoteHTTPResponse

    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse {
        try await handler(request)
    }

    static func response(status: Int, body: Data, headers: [String: String] = [:]) -> RemoteHTTPResponse {
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            continuation.yield(body)
            continuation.finish()
        }
        return RemoteHTTPResponse(status: status, headers: headers, body: stream)
    }

    static func chunkedResponse(status: Int, chunks: [Data]) -> RemoteHTTPResponse {
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        return RemoteHTTPResponse(status: status, headers: [:], body: stream)
    }
}

@Suite("RegentsPrivateCloud")
struct RegentsPrivateCloudTests {
    @Test("SSEEventParser reassembles split lines and CRLF frames")
    func sseParserSplitChunks() {
        var parser = SSEEventParser()
        let part1 = Data("data: {\"a\":".utf8)
        let part2 = Data("1}\r\n\r\ndata: [DONE]\n\n".utf8)
        #expect(parser.append(part1).isEmpty)
        let events = parser.append(part2)
        #expect(events == ["{\"a\":1}", "[DONE]"])
    }

    @Test("VeniceClient filters Private and TEE models while excluding offline/anonymous by default")
    func veniceModelFiltering() async throws {
        let catalogJSON = """
        {
          "data": [
            {
              "id": "tee-llama-3.3",
              "type": "text",
              "model_spec": {
                "name": "Llama 3.3 TEE",
                "privacy": "private",
                "offline": false,
                "availableContextTokens": 131072,
                "capabilities": { "supportsTeeAttestation": true, "supportsFunctionCalling": true },
                "pricing": { "input": { "usd": 0.4 }, "output": { "usd": 1.2 } }
              }
            },
            {
              "id": "priv-qwen",
              "type": "text",
              "model_spec": {
                "name": "Qwen Private",
                "privacy": "private",
                "offline": false,
                "availableContextTokens": 65536,
                "capabilities": { "supportsTeeAttestation": false, "supportsFunctionCalling": true },
                "pricing": { "input": { "usd": 0.2 }, "output": { "usd": 0.6 } }
              }
            },
            {
              "id": "anon-upstream",
              "type": "text",
              "model_spec": {
                "name": "Upstream Anon",
                "privacy": "anonymized",
                "offline": false,
                "pricing": { "input": { "usd": 1.0 }, "output": { "usd": 3.0 } }
              }
            },
            {
              "id": "offline-model",
              "type": "text",
              "model_spec": {
                "name": "Offline",
                "privacy": "private",
                "offline": true,
                "pricing": { "input": { "usd": 0.1 }, "output": { "usd": 0.2 } }
              }
            }
          ]
        }
        """

        let client = VeniceClient(transport: MockTransport { _ in
            MockTransport.response(status: 200, body: Data(catalogJSON.utf8))
        })

        let privateOnly = try await client.fetchModels(includeAnonymous: false)
        #expect(privateOnly.map(\.id) == ["tee-llama-3.3", "priv-qwen"])
        #expect(privateOnly[0].tier == .tee)
        #expect(privateOnly[1].tier == .private)

        let withAnon = try await client.fetchModels(includeAnonymous: true)
        #expect(withAnon.count == 3)
    }

    @Test("VeniceClient executes x402 Base USDC EIP-3009 top-up flow end-to-end")
    func veniceX402TopUpFlow() async throws {
        let userAddr = try #require(EVMAddress("0x1111111111111111111111111111111111111111"))
        let termsJSON = """
        {
          "accepts": [{
            "scheme": "exact",
            "network": "eip155:8453",
            "asset": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
            "amount": "5000000",
            "payTo": "0x3333333333333333333333333333333333333333",
            "maxTimeoutSeconds": 300,
            "extra": { "name": "USD Coin", "version": "2" }
          }]
        }
        """

        let client = VeniceClient(
            transport: MockTransport { req in
                if req.headers["payment-signature"] == nil {
                    return MockTransport.response(status: 402, body: Data(termsJSON.utf8))
                }
                let rawHeader = try #require(req.headers["payment-signature"])
                let decoded = try #require(Data(base64Encoded: rawHeader))
                let text = String(decoding: decoded, as: UTF8.self)
                #expect(text.contains("\"x402Version\":2"))
                #expect(text.contains("\"value\":\"10000000\""))
                #expect(text.contains("0xdeadbeef"))
                return MockTransport.response(
                    status: 200,
                    body: Data(#"{"data":{"amountCredited":10.0,"newBalance":12.5}}"#.utf8)
                )
            },
            now: { Date(timeIntervalSince1970: 1_760_000_000) },
            randomBytes: { count in Array(repeating: 0xAB, count: count) }
        )

        let terms = try await client.fetchTopUpTerms()
        #expect(terms.minimumAmount.microUnits == 5_000_000)

        let signer = VeniceWalletSigner(
            address: userAddr,
            signPersonalMessage: { _ in "0xsig" },
            signTypedData: { typedData in
                let text = String(decoding: typedData, as: UTF8.self)
                #expect(text.contains("TransferWithAuthorization"))
                #expect(text.contains("0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"))
                return "0xdeadbeef"
            }
        )

        let amount = try #require(BaseUSDC.parse("10.00"))
        let receipt = try await client.topUpWithBaseUSDC(amount: amount, terms: terms, signer: signer)
        #expect(receipt.creditedUSD == Decimal(10))
        #expect(receipt.newBalanceUSD == Decimal(string: "12.5"))
    }

    @Test("VeniceClient streams reasoning, text, and multi-chunk tool calls")
    func veniceStreamingWithTools() async throws {
        let sseChunks = [
            Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"Thinking...\"}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"Hi \"}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"list_agents\",\"arguments\":\"{\"}}]}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"}\"}}]}}]}\n\n".utf8),
            Data("data: [DONE]\n\n".utf8),
        ]

        let client = VeniceClient(transport: MockTransport { req in
            #expect(req.headers["authorization"] == "Bearer venice-secret")
            return MockTransport.chunkedResponse(status: 200, chunks: sseChunks)
        })

        var events: [StreamEvent] = []
        for try await event in client.streamChat(
            modelID: "tee-llama-3.3",
            messages: [ChatMessage(role: .user, text: "Hello")],
            tools: RegentsToolSpec.assistantCatalog,
            auth: .apiKey("venice-secret")
        ) {
            events.append(event)
        }

        #expect(events.contains(.thinking("Thinking...")))
        #expect(events.contains(.text("Hi ")))
        #expect(events.contains(.toolCall(ChatToolCall(id: "call_1", name: "list_agents", argumentsJSON: "{}"))))
    }

    @Test("BoundlessClient decodes public catalog and streams via bearer gateway and Tempo MPP payer")
    func boundlessCatalogAndCompletion() async throws {
        struct FakePayer: BoundlessMPPPayer {
            func complete(requestBody: Data) async throws -> Data {
                Data(#"{"choices":[{"message":{"reasoning_content":"Step 1","content":"Done via Tempo MPP"}}],"usage":{"completion_tokens":42}}"#.utf8)
            }
        }

        let client = BoundlessClient(transport: MockTransport { req in
            if req.url.path.hasSuffix("/v1/models") {
                return MockTransport.response(
                    status: 200,
                    body: Data(#"{"data":[{"id":"meta/llama-4","owned_by":"boundless","pricing":{"input":0.3,"output":0.9}}]}"#.utf8)
                )
            }
            return MockTransport.chunkedResponse(status: 200, chunks: [
                Data("data: {\"choices\":[{\"delta\":{\"content\":\"Gateway OK\"}}]}\n\n".utf8),
                Data("data: [DONE]\n\n".utf8),
            ])
        })

        let models = try await client.fetchModels()
        #expect(models.count == 1)
        #expect(models[0].displayName == "llama-4")

        var mppEvents: [StreamEvent] = []
        for try await event in client.streamChat(
            modelID: "meta/llama-4",
            messages: [ChatMessage(role: .user, text: "Ping")],
            tools: [],
            auth: .tempoMPP(FakePayer())
        ) {
            mppEvents.append(event)
        }
        #expect(mppEvents.contains(.thinking("Step 1")))
        #expect(mppEvents.contains(.text("Done via Tempo MPP")))

        let gatewayURL = try #require(URL(string: "https://cloak.example/v1/chat/completions"))
        var gwEvents: [StreamEvent] = []
        for try await event in client.streamChat(
            modelID: "meta/llama-4",
            messages: [ChatMessage(role: .user, text: "Ping")],
            tools: [],
            auth: .bearerGateway(endpointURL: gatewayURL, apiKey: "gw-key")
        ) {
            gwEvents.append(event)
        }
        #expect(gwEvents.contains(.text("Gateway OK")))
    }
}
