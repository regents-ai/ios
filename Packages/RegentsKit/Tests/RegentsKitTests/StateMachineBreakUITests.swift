import CryptoKit
import Foundation
import os
import RegentsCore
import RegentsInkling
import RegentsPrivateCloud
import Testing

private struct MockBreakUITransport: RemoteTransport {
    let handler: @Sendable (RemoteHTTPRequest) async throws -> RemoteHTTPResponse

    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse {
        try await handler(request)
    }

    static func chunkedResponse(status: Int, chunks: [Data]) -> RemoteHTTPResponse {
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
        return RemoteHTTPResponse(status: status, headers: [:], body: stream)
    }
}

@Suite("State-Machine /break-ui Regressions")
struct StateMachineBreakUITests {
    @Test("CloakRemoteApprovalRequest.isExpired fails closed on unparseable or missing timestamps")
    func cloakApprovalExpiryFailsClosed() throws {
        func makeApproval(expiresAt: String) throws -> CloakRemoteApprovalRequest {
            let json = """
            {
              "id": "\(UUID().uuidString)",
              "kind": "wallet_transfer",
              "title": "Send USDC",
              "summary": "Transfer 5 USDC",
              "amountMicroUSD": 5000000,
              "formattedAmount": "$5.00 USDC",
              "sourceRail": "base",
              "reason": "Test",
              "deviceName": "Mac Studio",
              "status": "pending",
              "createdAt": "2026-12-09T10:00:00Z",
              "expiresAt": "\(expiresAt)",
              "challengeNonce": "nonce-1"
            }
            """
            return try RegentsJSON.decode(CloakRemoteApprovalRequest.self, from: Data(json.utf8))
        }

        let now = try #require(RegentsTimestamp.parse("2026-12-09T10:02:00Z"))
        let future = try makeApproval(expiresAt: "2026-12-09T10:05:00Z")
        let past = try makeApproval(expiresAt: "2026-12-09T10:01:00Z")
        let malformed = try makeApproval(expiresAt: "not-a-timestamp")
        let empty = try makeApproval(expiresAt: "")

        #expect(future.isExpired(at: now) == false)
        #expect(past.isExpired(at: now) == true)
        #expect(malformed.isExpired(at: now) == true)
        #expect(empty.isExpired(at: now) == true)
    }

    @Test("CloudWireMessage preserves toolName and toolCalls and updates PreparedCloudRequest fingerprint")
    func cloudWireMessagePreservesToolsAndFingerprint() throws {
        let call = ChatToolCall(id: "call_42", name: "get_wallet_balance", argumentsJSON: "{}")
        let assistantMsg = CloudWireMessage(index: 1, role: "assistant", content: "", toolCalls: [call])
        let toolMsg = CloudWireMessage(index: 2, role: "tool", content: #"{"usdc":"12.50"}"#, toolName: "get_wallet_balance", toolCalls: [call])

        let encoded = try RegentsJSON.encode([assistantMsg, toolMsg])
        let decoded = try RegentsJSON.decode([CloudWireMessage].self, from: encoded)
        #expect(decoded == [assistantMsg, toolMsg])
        #expect(decoded[0].toolCalls == [call])
        #expect(decoded[1].toolName == "get_wallet_balance")

        // Backwards-compatible decoding of legacy receipts without toolName/toolCalls.
        let legacyJSON = #"{"id":"0-user","role":"user","content":"Hi"}"#
        let legacy = try RegentsJSON.decode(CloudWireMessage.self, from: Data(legacyJSON.utf8))
        #expect(legacy.toolName == nil)
        #expect(legacy.toolCalls.isEmpty)

        // PreparedCloudRequest fingerprint changes when tool output or tool calls change.
        let threadID = UUID()
        let route = InferenceRoute.venice(modelID: "llama-3.3-70b", modelName: "Llama 3.3", tier: .private)
        let reqA = PreparedCloudRequest(
            threadID: threadID, route: route,
            wireMessages: [CloudWireMessage(index: 0, role: "user", content: "Check"), assistantMsg, toolMsg],
            outgoingText: toolMsg.content, redactionMap: RedactionMap(), replacementCount: 0, priorTurnCount: 1
        )
        let altToolMsg = CloudWireMessage(index: 2, role: "tool", content: #"{"usdc":"12.50"}"#, toolName: "list_agents", toolCalls: [call])
        let reqB = PreparedCloudRequest(
            threadID: threadID, route: route,
            wireMessages: [CloudWireMessage(index: 0, role: "user", content: "Check"), assistantMsg, altToolMsg],
            outgoingText: altToolMsg.content, redactionMap: RedactionMap(), replacementCount: 0, priorTurnCount: 1
        )
        #expect(reqA.fingerprint != reqB.fingerprint)
    }

    @Test("SSEEventParser.finish flushes unterminated final event and OpenAIChatCodec throws on mid-stream error or truncated tool JSON")
    func openAIStreamErrorAndTruncatedToolCall() async throws {
        var parser = SSEEventParser()
        #expect(parser.append(Data("data: {\"choices\":[]}".utf8)).isEmpty)
        #expect(parser.finish() == ["{\"choices\":[]}"])
        #expect(parser.finish().isEmpty)

        // 1. Mid-stream HTTP 200 SSE {"error": ...} must throw OpenAIStreamError.providerError.
        let errorClient = VeniceClient(transport: MockBreakUITransport { _ in
            MockBreakUITransport.chunkedResponse(status: 200, chunks: [
                Data("data: {\"choices\":[{\"delta\":{\"content\":\"Part\"}}]}\n\n".utf8),
                Data("data: {\"error\":{\"message\":\"Upstream provider overloaded\"}}\n\n".utf8),
            ])
        })
        var sawProviderError = false
        do {
            for try await _ in errorClient.streamChat(
                modelID: "tee-llama-3.3",
                messages: [ChatMessage(role: .user, text: "Hi")],
                tools: [],
                auth: .apiKey("k")
            ) {}
        } catch let err as OpenAIStreamError {
            if case .providerError(let msg) = err {
                #expect(msg.contains("overloaded"))
                sawProviderError = true
            }
        }
        #expect(sawProviderError)

        // 2. Unclean EOF mid-tool-call (truncated JSON, no [DONE] or finish_reason) must throw instead of emitting broken tool call.
        let truncatedClient = VeniceClient(transport: MockBreakUITransport { _ in
            MockBreakUITransport.chunkedResponse(status: 200, chunks: [
                Data("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_bad\",\"function\":{\"name\":\"draft_agent_payment\",\"arguments\":\"{\\\"amount\\\":\\\"10\"}}]}}]}\n\n".utf8),
            ])
        })
        var emittedToolCalls: [ChatToolCall] = []
        var sawTruncatedError = false
        do {
            for try await event in truncatedClient.streamChat(
                modelID: "tee-llama-3.3",
                messages: [ChatMessage(role: .user, text: "Pay")],
                tools: RegentsToolSpec.assistantCatalog,
                auth: .apiKey("k")
            ) {
                if case .toolCall(let call) = event { emittedToolCalls.append(call) }
            }
        } catch let err as OpenAIStreamError {
            if case .truncatedToolCall = err { sawTruncatedError = true }
        }
        #expect(emittedToolCalls.isEmpty)
        #expect(sawTruncatedError)
    }

    @Test("InklingModelManager verifies an installed checkpoint offline and emits .waitingForWiFi on cellular")
    func inklingOfflineVerifyAndCellularWaitingForWiFi() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-breakui-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let cfgData = Data(#"{"model_type":"inkling"}"#.utf8)
        let spec = InklingCheckpointSpec(
            repoID: "test/inkling-breakui",
            revision: InklingCheckpointSpec.pinnedInkling2MiniRevision,
            localFolderName: "inkling-breakui",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["config.json"],
            files: [InklingPinnedFile(
                path: "config.json",
                byteCount: Int64(cfgData.count),
                sha256: SHA256.hash(data: cfgData).map { String(format: "%02x", $0) }.joined()
            )]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()

        // 1. Fresh empty directory on cellular with .wifiOnly -> transitions to .waitingForWiFi (not silent .notInstalled).
        let cellular = RegentNetworkPosture(isOnline: true, isExpensive: true, isConstrained: false)
        let cellularManager = InklingModelManager(
            storage: storage,
            networkPostureProvider: { cellular }
        )
        await cellularManager.startDownload(networkPolicy: .wifiOnly)
        #expect(await cellularManager.currentState() == .waitingForWiFi)

        // 2. Installed checkpoint verified while offline -> checks the pinned SHA-256 and stays .installed.
        let cfgURL = try storage.safeDestinationURL(for: "config.json")
        try cfgData.write(to: cfgURL)

        let offline = RegentNetworkPosture(isOnline: false, isExpensive: false, isConstrained: false)
        let offlineManager = InklingModelManager(
            storage: storage,
            networkPostureProvider: { offline }
        )
        let initialState = await offlineManager.currentState()
        #expect(initialState == .installed(totalBytes: Int64(cfgData.count), fileCount: 1))

        #expect(try await offlineManager.verifyInstalledCheckpoint() == 1)
        #expect(await offlineManager.currentState() == .installed(totalBytes: Int64(cfgData.count), fileCount: 1))
    }

    @Test("InklingModelManager.refreshLocalState preserves paused parallel .part.json progress")
    func inklingRefreshPreservesPausedParallelProgress() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "inkling-paused-refresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let totalBytes: Int64 = 32_768
        let pinnedSHA = String(repeating: "a", count: 64)
        let spec = InklingCheckpointSpec(
            repoID: "test/inkling-paused",
            revision: InklingCheckpointSpec.pinnedInkling2MiniRevision,
            localFolderName: "inkling-paused",
            minimumFreeDiskBytes: 1_000_000,
            requiredFiles: ["weights.safetensors"],
            files: [InklingPinnedFile(path: "weights.safetensors", byteCount: totalBytes, sha256: pinnedSHA)]
        )
        let storage = InklingModelStorage(baseDirectory: tmp, spec: spec)
        try storage.ensureModelDirectoryExcludedFromBackup()

        let dest = try storage.safeDestinationURL(for: "weights.safetensors")
        let partURL = dest.appendingPathExtension("part")
        let sidecarURL = InklingParallelDownloadPlan.sidecarURL(for: partURL)
        var plan = InklingParallelDownloadPlan.makePlan(
            filePath: "weights.safetensors",
            totalBytes: totalBytes,
            expectedSHA256: pinnedSHA,
            segmentCount: 4
        )
        plan.segments[0].completedBytes = plan.segments[0].totalBytes
        try Data(repeating: 1, count: Int(totalBytes)).write(to: partURL)
        try plan.writeAtomically(to: sidecarURL)

        // Storage helper stays pure (.notInstalled), while InklingModelManager surfaces paused bytes.
        #expect(storage.inspectInstalledState() == .notInstalled)

        let manager = InklingModelManager(storage: storage)
        await manager.refreshLocalState()
        let state = await manager.currentState()
        if case .paused(let downloaded, let total) = state {
            #expect(downloaded == plan.segments[0].totalBytes)
            #expect(total >= totalBytes)
        } else {
            Issue.record("Expected .paused state reflecting .part.json bytes, got \(state)")
        }
    }
}
