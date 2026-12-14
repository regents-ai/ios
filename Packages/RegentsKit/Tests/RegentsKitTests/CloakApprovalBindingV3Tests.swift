import CryptoKit
import Foundation
import RegentsCore
import Testing

@Suite("Cloak ApprovalBindingV3 & Minimal Push Wakeup Contract")
struct CloakApprovalBindingV3Tests {
    @Test("CloakApprovalBindingV3 canonical JCS matches shared cross-language vector SHA-256")
    func canonicalJcsMatchesSharedVector() throws {
        let binding = CloakApprovalBindingV3(
            schemaVersion: 3,
            approvalId: "00000000-0000-4000-8000-000000000001",
            operationKind: "tm.claim",
            stage: .claimOrFund,
            destination: "base:0x1111111111111111111111111111111111111111",
            artifactOrArgsSha256: "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            maxCostMicroUsd: 2_500_000,
            currency: "USDC",
            expiresAtRfc3339: "2026-12-14T12:00:00Z",
            policyEpoch: 7,
            postureHash: "sha256:1111111111111111111111111111111111111111111111111111111111111111",
            challengeNonce: "nonce-fixed-01",
            approvingPrincipalId: "00000000-0000-4000-8000-0000000000aa",
            approvingDeviceId: "iphone-se-01"
        )
        #expect(try binding.canonicalSHA256() == "sha256:4edd8703876f50b83b65d36c347744eadb615c9fb54486a8558c36e889b4ad8c")

        // Hardware P-256 signature verifies exact stage and policyEpoch and rejects drift.
        let key = P256.Signing.PrivateKey()
        let sig = try CloakRemoteApprovalDecisionRequest.signV3(binding: binding, decision: .approved, using: key)
        #expect(sig.hasPrefix("p256-der-base64:"))
        #expect(CloakRemoteApprovalDecisionRequest.verifyV3Signature(sig, binding: binding, decision: .approved, publicKey: key.publicKey))
        let legacySig = CloakCompanionProtocol.legacyApprovalSignaturePrefix + String(sig.dropFirst(CloakCompanionProtocol.approvalSignaturePrefix.count))
        #expect(CloakRemoteApprovalDecisionRequest.verifyV3Signature(legacySig, binding: binding, decision: .approved, publicKey: key.publicKey))

        let tamperedStage = CloakApprovalBindingV3(
            schemaVersion: 3,
            approvalId: binding.approvalId,
            operationKind: binding.operationKind,
            stage: .finalPublish,
            destination: binding.destination,
            artifactOrArgsSha256: binding.artifactOrArgsSha256,
            maxCostMicroUsd: binding.maxCostMicroUsd,
            currency: binding.currency,
            expiresAtRfc3339: binding.expiresAtRfc3339,
            policyEpoch: binding.policyEpoch,
            postureHash: binding.postureHash,
            challengeNonce: binding.challengeNonce,
            approvingPrincipalId: binding.approvingPrincipalId,
            approvingDeviceId: binding.approvingDeviceId
        )
        #expect(!CloakRemoteApprovalDecisionRequest.verifyV3Signature(sig, binding: tamperedStage, decision: .approved, publicKey: key.publicKey))

        let driftedEpoch = CloakApprovalBindingV3(
            schemaVersion: 3,
            approvalId: binding.approvalId,
            operationKind: binding.operationKind,
            stage: binding.stage,
            destination: binding.destination,
            artifactOrArgsSha256: binding.artifactOrArgsSha256,
            maxCostMicroUsd: binding.maxCostMicroUsd,
            currency: binding.currency,
            expiresAtRfc3339: binding.expiresAtRfc3339,
            policyEpoch: 8,
            postureHash: binding.postureHash,
            challengeNonce: binding.challengeNonce,
            approvingPrincipalId: binding.approvingPrincipalId,
            approvingDeviceId: binding.approvingDeviceId
        )
        #expect(!CloakRemoteApprovalDecisionRequest.verifyV3Signature(sig, binding: driftedEpoch, decision: .approved, publicKey: key.publicKey))
    }

    @Test("Minimal push wakeup payload carries zero plaintext amounts, destinations, or titles")
    func minimalPushWakeupExcludesSensitiveFields() throws {
        let wakeup = CloakMinimalPushWakeupPayload(
            deviceFingerprint: "0123456789abcdef",
            proposalId: UUID()
        )
        let encoded = try JSONEncoder().encode(wakeup)
        let obj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(obj.keys) == ["type", "deviceFingerprint", "proposalId", "urgency"])
    }
}
