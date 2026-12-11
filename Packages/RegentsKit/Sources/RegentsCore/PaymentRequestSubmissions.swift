import Foundation

/// A payment the wallet broadcast for a payment request. It stays saved on the phone until the server
/// has taken or refused that exact payment, so every payment is reported and counted.
public struct PaymentRequestLocalSubmission: Codable, Sendable, Equatable {
    public let requestId: String
    public let smartAccount: String
    public let userOperationHash: String
    public let transactionHash: String?
    public let submittedAt: Date

    public init(requestId: String, smartAccount: String, userOperationHash: String, transactionHash: String?, submittedAt: Date) {
        self.requestId = requestId; self.smartAccount = smartAccount; self.userOperationHash = userOperationHash
        self.transactionHash = transactionHash; self.submittedAt = submittedAt
    }
}

/// One file per payment, named by the payment's own user-operation hash, so a second payment for a
/// request never replaces the first.
public struct PaymentRequestSubmissionStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func file(for submission: PaymentRequestLocalSubmission) -> URL {
        directory.appending(path: "\(submission.smartAccount.lowercased())-\(submission.userOperationHash.lowercased()).json")
    }

    @concurrent public func save(_ submission: PaymentRequestLocalSubmission) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try RegentsJSON.encode(submission).write(to: file(for: submission), options: [.atomic, .completeFileProtection])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var dir = directory; try dir.setResourceValues(values)
    }

    /// Every saved payment for a wallet, with the file it was read from.
    @concurrent public func saved(forWallet wallet: String) async -> [(file: URL, submission: PaymentRequestLocalSubmission)] {
        let wallet = wallet.lowercased()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "json", file.lastPathComponent.lowercased().hasPrefix(wallet + "-"),
                  let data = try? Data(contentsOf: file),
                  let submission = try? RegentsJSON.decode(PaymentRequestLocalSubmission.self, from: data),
                  submission.smartAccount.lowercased() == wallet else { return nil }
            return (file, submission)
        }
    }

    @concurrent public func remove(_ file: URL) async { try? FileManager.default.removeItem(at: file) }
}

extension RegentsAPIError {
    /// The server's final word that it will never count this payment for the request:
    /// the transaction paid another request, does not pay this one, or the request is gone.
    public var isFinalPaymentRefusal: Bool {
        guard case .http(_, let code, _) = self else { return false }
        return ["PaymentAlreadyUsed", "PaymentDoesNotMatch", "PaymentRequestNotFound"].contains(code)
    }
}
