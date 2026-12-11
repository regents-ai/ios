import Foundation
import RegentsCore
import Testing

@Suite("Payment request submissions")
struct PaymentRequestSubmissionsTests {
    @Test("Two payments for one request both stay saved, and finishing one keeps the other")
    func twoPaymentsForOneRequest() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PaymentRequestSubmissions-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PaymentRequestSubmissionStore(directory: dir)
        func payment(_ hash: String) -> PaymentRequestLocalSubmission {
            PaymentRequestLocalSubmission(requestId: "req_1", smartAccount: "0xabc", userOperationHash: hash, transactionHash: nil, submittedAt: Date(timeIntervalSince1970: 1_765_000_000))
        }
        let first = payment("0x01"), second = payment("0x02")

        try await store.save(first)
        try await store.save(second)
        #expect(Set(await store.saved(forWallet: "0xABC").map(\.submission.userOperationHash)) == ["0x01", "0x02"])

        await store.remove(store.file(for: first))
        #expect(await store.saved(forWallet: "0xabc").map(\.submission) == [second])
    }

    @Test("Only the server's final refusal clears a saved payment", arguments: [
        ("PaymentAlreadyUsed", true), ("PaymentDoesNotMatch", true), ("PaymentRequestNotFound", true),
        ("PaymentNotFound", false), ("WalletSignInEnded", false), ("BaseRpcError", false),
    ])
    func finalRefusal(code: String, clears: Bool) {
        #expect(RegentsAPIError.http(status: 409, code: code, message: "").isFinalPaymentRefusal == clears)
        #expect(!RegentsAPIError.offline.isFinalPaymentRefusal)
    }
}
