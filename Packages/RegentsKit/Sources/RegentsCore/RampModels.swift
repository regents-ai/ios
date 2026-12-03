import Foundation

public enum RampDirection: String, Codable, Sendable, Identifiable {
    case buy, sell
    public var id: Self { self }
}

public enum RampMethod: String, Codable, Sendable { case coinbase, applePay }
public enum RampAmountSide: String, Codable, Sendable { case fiat, crypto }

public struct RampOptions: Decodable, Sendable {
    public let currencies: [String]
    public let paymentMethods: [String]
    public struct Limits: Decodable, Sendable {
        public let min: String?
        public let max: String?
    }
    public let limitsByCurrency: [String: [String: Limits]]?
    public let paymentMethodsByCurrency: [String: [String]]?
    public let guestApplePay: Bool
}

public struct RampTransaction: Decodable, Identifiable, Equatable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case awaitingCheckout, pending, transferRequired, submitted, complete, failed, expired
    }

    public struct Quote: Decodable, Equatable, Sendable {
        public let fiatAmount: String?
        public let cryptoAmount: String?
        public let fees: String?
        public let fiatCurrency: String
        public let expiresAt: String?
        public let estimatedArrival: String?
    }

    public struct Transfer: Codable, Equatable, Sendable {
        public let address: EVMAddress
        public let amount: String
        public let expiresAt: String
        public let currency: String
        public let network: String
    }

    public let id: UUID
    public let direction: RampDirection
    public let method: RampMethod
    public let status: Status
    public let amount: String
    public let amountSide: RampAmountSide
    public let currency: String
    public let country: String
    public let subdivision: String?
    public let paymentMethod: String?
    public let walletAddress: EVMAddress
    public let createdAt: String
    public let updatedAt: String
    public let checkoutUrl: String?
    public let quote: Quote?
    public let settlement: Quote?
    public let transfer: Transfer?
    public let providerId: String?
    public let userOperationHash: String?
    public let transactionHash: String?
    public let failureReason: String?
    public let refundAddress: String?

    public static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }

    public var canResumeCheckout: Bool {
        status == .pending && method == .applePay
    }

    public var checkoutURL: URL? {
        Self.coinbaseCheckoutURL(checkoutUrl)
    }

    public static func coinbaseCheckoutURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == "pay.coinbase.com",
              url.port == nil || url.port == 443, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    public var explorerURL: URL? {
        guard let hash = transactionHash, hash.count == 66, hash.hasPrefix("0x"),
              hash.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return URL(string: "https://basescan.org/tx/" + hash)
    }

    public func transferForSigning(wallet: EVMAddress, now: Date) -> Transfer? {
        guard direction == .sell, status == .transferRequired, method == .coinbase,
              walletAddress.lowercased == wallet.lowercased, userOperationHash == nil, transactionHash == nil,
              let transfer, transfer.currency.uppercased() == "USDC", transfer.network.lowercased() == "base",
              transfer.address.lowercased != wallet.lowercased, transfer.address.lowercased != BaseChain.usdcContract.lowercased(),
              transfer.address.lowercased != "0x" + String(repeating: "0", count: 40),
              let deadline = Self.date(transfer.expiresAt), deadline > now,
              amountSide == .crypto, let requested = BaseUSDC.parse(amount),
              BaseUSDC.parse(transfer.amount) == requested else { return nil }
        return transfer
    }
}
