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

    @Test("ApprovalBindingV3 and CloakRemoteApprovalRequest fail closed on missing or malformed fields before signing")
    func approvalBindingV3FailsClosedOnMissingOrMalformedFields() throws {
        let validDigest = "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let validPosture = "sha256:1111111111111111111111111111111111111111111111111111111111111111"
        let now = "2026-12-14T18:00:00Z"
        let future = "2026-12-14T19:00:00Z"

        func makeReq(
            kind: CloakRemoteApprovalKind = .erc7730ClearSign,
            amountMicroUSD: UInt64 = 1_000_000,
            formattedAmount: String = "$1.00",
            schemaVersion: UInt32? = 3,
            stage: CloakApprovalStage? = .execute,
            artifact: String? = validDigest,
            policyEpoch: UInt64? = 7,
            posture: String? = validPosture,
            expiresAt: String = future,
            nonce: String = "nonce-valid-01"
        ) -> CloakRemoteApprovalRequest {
            CloakRemoteApprovalRequest(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                kind: kind,
                title: "Swap USDC",
                summary: "Swap 1 USDC",
                amountMicroUSD: amountMicroUSD,
                formattedAmount: formattedAmount,
                sourceRail: "base",
                destinationRail: "base",
                destinationAddress: "0x1111111111111111111111111111111111111111",
                reason: "ERC-7730 clear-sign",
                deviceName: "Mac Studio",
                createdAt: now,
                expiresAt: expiresAt,
                challengeNonce: nonce,
                schemaVersion: schemaVersion,
                stage: stage,
                artifactOrArgsSha256: artifact,
                currency: "USDC",
                policyEpoch: policyEpoch,
                postureHash: posture,
                approvingPrincipalId: "00000000-0000-4000-8000-0000000000aa"
            )
        }

        // Valid v3 request builds & signs cleanly
        let validBinding = try makeReq().validatedApprovalBindingV3(approvingDeviceId: "iPhone")
        #expect(validBinding.schemaVersion == 3)
        #expect(validBinding.stage == .execute)
        #expect(validBinding.policyEpoch == 7)
        #expect(validBinding.destination == "base:0x1111111111111111111111111111111111111111")

        // Missing or malformed required fields MUST fail closed
        #expect(makeReq(kind: .unknown).safetyBlockReason != nil)
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(kind: .unknown).validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(makeReq(stage: nil).safetyBlockReason != nil)
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(stage: nil).validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(makeReq(policyEpoch: nil).safetyBlockReason != nil)
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(policyEpoch: nil).validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(makeReq(artifact: nil).safetyBlockReason != nil)
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(artifact: nil).validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(artifact: "sha256:UPPERCASE").validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(makeReq(posture: nil).safetyBlockReason != nil)
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(posture: "not-a-hash").validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(expiresAt: "").validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq(nonce: "   ").validatedApprovalBindingV3(approvingDeviceId: "iPhone") }
        #expect(throws: CloakCompanionValidationError.self) { _ = try makeReq().validatedApprovalBindingV3(approvingDeviceId: "  ") }

        // safetyBlockReason blocks approve signing fail-closed, while well-formed reject remains possible
        let mismatched = makeReq(amountMicroUSD: 10_000_000, formattedAmount: "$1.00")
        #expect(mismatched.safetyBlockReason != nil)
        #expect(throws: CloakCompanionValidationError.self) { _ = try mismatched.validatedApprovalBindingV3(approvingDeviceId: "iPhone", requireSafetyClear: true) }
        let rejectBinding = try mismatched.validatedApprovalBindingV3(approvingDeviceId: "iPhone", requireSafetyClear: false)
        #expect(rejectBinding.maxCostMicroUsd == 10_000_000)

        // Direct CloakApprovalBindingV3.canonicalJCSData() rejects empty/unknown/malformed digests
        let badDirect = CloakApprovalBindingV3(
            schemaVersion: 3,
            approvalId: "00000000-0000-4000-8000-000000000001",
            operationKind: "unknown",
            stage: .execute,
            destination: "base",
            artifactOrArgsSha256: "",
            maxCostMicroUsd: 0,
            currency: "USD",
            expiresAtRfc3339: future,
            policyEpoch: 1,
            postureHash: "",
            challengeNonce: "n1",
            approvingPrincipalId: "",
            approvingDeviceId: "iPhone"
        )
        #expect(throws: CloakCompanionValidationError.self) { _ = try badDirect.canonicalJCSData() }
    }

    @Test("CloakDesktopAllowancePolicy blocks outbound Tor allowance scans under .localOnly")
    func desktopAllowancePolicyEnforcesLocalOnlyIsolation() {
        #expect(!CloakDesktopAllowancePolicy.isAllowanceScanAllowed(policy: .localOnly))
        #expect(CloakDesktopAllowancePolicy.isAllowanceScanAllowed(policy: .cloudAllowed))
        #expect(CloakDesktopAllowancePolicy.localOnlyBlockedMessage.localizedCaseInsensitiveContains("Local-Only"))
    }
}
