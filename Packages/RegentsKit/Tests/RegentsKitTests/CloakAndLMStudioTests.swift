import CryptoKit
import Foundation
import RegentsCore
import RegentsInkling
import Testing

@Suite("CloakAndLMStudioFeatures")
struct CloakAndLMStudioTests {
    @Test("SecretTripwire detects private keys, API keys, and seed phrases without false positives on normal text")
    func secretTripwireDetection() {
        #expect(SecretTripwire.scan("Send 5.00 USDC to my paired Muse agent on Base.").isEmpty)

        let pem = SecretTripwire.scan("-----BEGIN PRIVATE KEY-----\nabc123")
        #expect(pem.contains(SecretFinding(kind: "PEM Private Key")))

        let openai = SecretTripwire.scan("export OPENAI_API_KEY=sk-proj-abcdefghijklmnopqrstuvwxyz123456")
        #expect(openai.contains(SecretFinding(kind: "OpenAI / API Secret Key")))

        let seed = SecretTripwire.scan("seed phrase: abandon ability able about above absent absorb abstract absurd abuse access accident")
        #expect(seed.contains(SecretFinding(kind: "Seed Phrase Keyword")))
    }

    @Test("RedactionMap masks emails, 0x addresses, .eth names, IPs, and custom private terms and restores them cleanly")
    func redactionMapRoundTrip() {
        var map = RedactionMap()
        let input = "Email sean@regents.sh about Acme Corp and 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913 or vitalik.eth from 10.0.0.42 (not 127.0.0.1)."
        let (masked, count) = map.mask(input, privateTerms: ["Acme Corp"])

        #expect(count == 5)
        #expect(!masked.contains("sean@regents.sh"))
        #expect(!masked.contains("Acme Corp"))
        #expect(!masked.contains("0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"))
        #expect(!masked.contains("vitalik.eth"))
        #expect(!masked.contains("10.0.0.42"))
        #expect(masked.contains("127.0.0.1"))

        let reply = "Sent note to [EMAIL_1] regarding [ENTITY_1] and [ETH_1] ([ENS_1]) on [IP_1]."
        let (restored, restoredCount) = map.restore(reply)
        #expect(restoredCount == 5)
        #expect(restored.contains("sean@regents.sh"))
        #expect(restored.contains("Acme Corp"))
        #expect(restored.contains("0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"))
        #expect(restored.contains("vitalik.eth"))
        #expect(restored.contains("10.0.0.42"))
    }

    @Test("Markdown and LatexMath preserve currency dollars while parsing headings, tables, code, and math")
    func markdownAndLatexSafety() {
        let md = """
        # Summary

        Send $5–$10 USDC and check \\(E = mc^2\\).

        ```swift
        let x = 42
        ```

        | Asset | Chain |
        | --- | --- |
        | USDC | Base |
        """
        let blocks = Markdown.blocks(md)
        #expect(blocks.count == 4)

        let parts = LatexMath.splitInline("Send $5–$10 USDC and check \\(E = mc^2\\).")
        let mathSpans = parts.compactMap { part -> String? in
            if case .math(let latex, _) = part { return latex }
            return nil
        }
        #expect(mathSpans == ["E = mc^2"])
    }

    @Test("LocalMemoryStore saves and clamps USER.md and MEMORY.md with iCloud backup disabled")
    func localMemoryPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "regents-mem-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalMemoryStore(folder: dir)

        let hugeUser = String(repeating: "a", count: LocalMemoryStore.userLimit + 500)
        try store.save(.init(userProfile: hugeUser, memoryNotes: "Prefers Swift 6"))
        let loaded = store.load()
        #expect(loaded.userProfile.count == LocalMemoryStore.userLimit)
        #expect(loaded.memoryNotes == "Prefers Swift 6")
        #expect(loaded.localPromptBlock?.contains("USER.md") == true)

        let values = try store.userFile.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test("InklingSampler supports greedy argmax, repetition penalty, top-k, and top-p sampling")
    func samplerBehavior() {
        let logits: [Float] = [0.5, 4.0, 3.8, -2.0]

        // Greedy fast path picks index 1.
        let greedy = InklingSampler.sample(
            logits: logits,
            recentTokens: [],
            parameters: InferenceParameters(temperature: 0.0, topP: 1.0, topK: 0, repetitionPenalty: 1.0)
        )
        #expect(greedy == 1)

        // Heavy repetition penalty on token 1 flips argmax to token 2.
        let penalized = InklingSampler.sample(
            logits: logits,
            recentTokens: [1],
            parameters: InferenceParameters(temperature: 0.0, topP: 1.0, topK: 0, repetitionPenalty: 1.5)
        )
        #expect(penalized == 2)

        // Top-K = 1 always picks highest logit even with high temperature.
        let topK1 = InklingSampler.sample(
            logits: logits,
            recentTokens: [],
            parameters: InferenceParameters(temperature: 1.2, topP: 1.0, topK: 1, repetitionPenalty: 1.0),
            randomUnit: { 0.99 }
        )
        #expect(topK1 == 1)

        // Deterministic RNG draw near 1.0 with topK=2 selects second-highest candidate (index 2).
        let sampledSecond = InklingSampler.sample(
            logits: logits,
            recentTokens: [],
            parameters: InferenceParameters(temperature: 1.0, topP: 0.99, topK: 2, repetitionPenalty: 1.0),
            randomUnit: { 0.95 }
        )
        #expect(sampledSecond == 2)
    }

    @Test("InklingModelManager imports a valid local checkpoint directory and rejects incomplete folders")
    func localCheckpointImport() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appending(path: "regents-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let srcDir = tmpRoot.appending(path: "source-checkpoint", directoryHint: .isDirectory)
        let dstBase = tmpRoot.appending(path: "app-support-models", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        // Use the existing fixture bytes for all six required files.
        let checkpoint = InklingCheckpointSpec.inkling2Mini
        let header = Data(#"{"w":{"dtype":"F16","shape":[1],"data_offsets":[0,2]}}"#.utf8)
        var length = UInt64(header.count).littleEndian
        let weights = Data(bytes: &length, count: 8) + header + Data([0, 0])
        let files = checkpoint.requiredFiles.map { path in
            (path, path.hasSuffix(".safetensors") ? weights : Data(#"{"ok":true}"#.utf8))
        }
        let spec = InklingCheckpointSpec(
            repoID: checkpoint.repoID, revision: checkpoint.revision, localFolderName: checkpoint.localFolderName,
            minimumFreeDiskBytes: checkpoint.minimumFreeDiskBytes, requiredFiles: checkpoint.requiredFiles,
            files: files.map { path, data in
                InklingPinnedFile(path: path, byteCount: Int64(data.count),
                                  sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            }
        )
        let storage = InklingModelStorage(baseDirectory: dstBase, spec: spec)
        let manager = InklingModelManager(storage: storage)

        // Incomplete folder must fail cleanly.
        await #expect(throws: InklingModelError.self) {
            try await manager.importLocalDirectory(from: srcDir)
        }

        for (path, data) in files { try data.write(to: srcDir.appending(path: path)) }
        try await manager.importLocalDirectory(from: srcDir)
        let state = await manager.currentState()
        #expect(state.isInstalled)
        let excluded = try storage.modelDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
    }

    @Test("AllowedConnectionsPolicy and ActiveGuarantee accurately reflect Local-Only vs Cloud-Allowed")
    func securityPolicyAndGuarantees() {
        #expect(!AllowedConnectionsPolicy.localOnly.allowsRemoteAI)
        #expect(AllowedConnectionsPolicy.cloudAllowed.allowsRemoteAI)

        let localGuarantees = ActiveGuarantee.evaluate(
            route: .onDeviceInkling(effort: .medium),
            policy: .localOnly,
            shieldEnabled: true,
            reviewBeforeCloudSend: false,
            hasLocalMemory: true,
            toolsEnabled: true
        )
        #expect(localGuarantees.contains { $0.id == "local-exec" })
        #expect(localGuarantees.contains { $0.id == "local-mem" })
        #expect(localGuarantees.contains { $0.id == "human-signed" })
        #expect(localGuarantees.contains { $0.id == "policy-local" })
    }
}
