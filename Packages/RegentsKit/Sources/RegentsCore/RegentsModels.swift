import Foundation

// MARK: - API Error Envelope

public struct APIErrorEnvelope: Decodable, Sendable, Equatable {
    public struct Detail: Decodable, Sendable, Equatable { public let code: String; public let message: String }
    public let error: Detail
}

public enum RegentsAPIError: Error, LocalizedError, Sendable, Equatable {
    case unauthenticated, invalidURL, offline
    case http(status: Int, code: String, message: String)
    case decoding(String), transport(String)

    public var errorDescription: String? {
        switch self {
        case .unauthenticated: "Sign in to continue."
        case .invalidURL: "Server URL is invalid."
        case .offline: "You’re offline. Showing your last saved data until you reconnect."
        case .http(_, _, let message): message
        case .decoding(let detail): "Unexpected server response (\(detail))."
        case .transport(let detail): "Network error: \(detail)"
        }
    }

    /// True when the error represents offline / airplane mode or transient network loss
    /// (background refreshes should keep cached data visible rather than popping modal alerts).
    public var isConnectivityError: Bool {
        switch self {
        case .offline:
            return true
        case .transport(let detail):
            let lower = detail.lowercased()
            return lower.contains("offline")
                || lower.contains("timed out")
                || lower.contains("network connection was lost")
                || lower.contains("cannot connect")
                || lower.contains("could not connect")
                || lower.contains("not connected")
                || lower.contains("data connection")
                || lower.contains("dns")
        default:
            return false
        }
    }
}

// MARK: - Auth & Wallet

public struct CDPTokenResponse: Decodable, Sendable, Equatable { public let token: String }

public struct BaseWalletHoldings: Codable, Sendable, Equatable, Identifiable {
    public var id: String { walletAddress.lowercased() }
    public let walletAddress: String
    public let ethBalance: String
    public let usdcBalance: String

    enum CodingKeys: String, CodingKey { case walletAddress = "wallet_address", ethBalance = "eth_balance", usdcBalance = "usdc_balance" }

    public init(walletAddress: String, ethBalance: String, usdcBalance: String) {
        self.walletAddress = walletAddress; self.ethBalance = ethBalance; self.usdcBalance = usdcBalance
    }
}

public struct BasePortfolio: Codable, Sendable, Equatable {
    public let chainId: Int
    public let blockNumber: Int
    public let wallets: [BaseWalletHoldings]

    enum CodingKeys: String, CodingKey { case chainId = "chain_id", blockNumber = "block_number", wallets }

    public init(chainId: Int, blockNumber: Int, wallets: [BaseWalletHoldings]) {
        self.chainId = chainId; self.blockNumber = blockNumber; self.wallets = wallets
    }
}

public struct MobilePortfolioResponse: Decodable, Sendable, Equatable { public let portfolio: BasePortfolio }

public struct EvmTokenBalance: Decodable, Sendable, Equatable, Identifiable {
    public struct Token: Decodable, Sendable, Equatable { public let symbol: String?; public let contractAddress: String?; public let name: String? }

    public struct Amount: Decodable, Sendable, Equatable {
        public let amount: String
        public let decimals: Int
        enum CodingKeys: String, CodingKey { case amount, decimals }

        public init(amount: String, decimals: Int) { self.amount = amount; self.decimals = decimals }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            amount = try c.decode(String.self, forKey: .amount)
            if let intDec = try? c.decode(Int.self, forKey: .decimals) {
                decimals = intDec
            } else {
                decimals = Int(try c.decode(String.self, forKey: .decimals)) ?? 18
            }
        }
    }

    public var id: String { "\(token.symbol ?? "TOKEN"):\(token.contractAddress ?? "native")" }
    public let token: Token
    public let amount: Amount
    public let usdPrice: Double?
    public let usdValue: Double?
}

public struct EvmBalancesResponse: Decodable, Sendable, Equatable {
    public let address: String; public let network: String
    public let balances: [EvmTokenBalance]; public let totalBalances: Int
}

public struct HostedOnrampSessionResponse: Decodable, Sendable, Equatable {
    public struct Session: Decodable, Sendable, Equatable { public let onrampUrl: String }
    public let session: Session?
    public let onrampUrl: String?
    public var resolvedURL: URL? { RampTransaction.coinbaseCheckoutURL(session?.onrampUrl ?? onrampUrl) }
}

// MARK: - My Agents & SIWA Pairing

public enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case muse, grokBot = "grok_bot", hermes, other
    public var id: String { rawValue }

    public var displayName: String {
        switch self { case .muse: "Muse"; case .grokBot: "Grok Bot"; case .hermes: "Hermes"; case .other: "Other agent" }
    }

    public var systemSymbol: String {
        switch self { case .muse: "sparkles"; case .grokBot: "cpu"; case .hermes: "paperplane.circle"; case .other: "cube" }
    }
}

public enum AgentTrust: String, Codable, Sendable, Equatable {
    case paired, addressOnly = "address_only"
    public var label: String { self == .paired ? "Paired" : "Address only" }
}

public struct MobileAgent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let kind: AgentKind
    public let walletAddress: String
    public let trust: AgentTrust
    public let addedAt: String
    public let usdcBalance: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, walletAddress, trust, paired, addedAt, createdAt, usdcBalance
    }

    public init(id: String, name: String, kind: AgentKind, walletAddress: String, trust: AgentTrust, addedAt: String, usdcBalance: String?) {
        self.id = id; self.name = name; self.kind = kind; self.walletAddress = walletAddress
        self.trust = trust; self.addedAt = addedAt; self.usdcBalance = usdcBalance
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(AgentKind.self, forKey: .kind) ?? .other
        walletAddress = try c.decode(String.self, forKey: .walletAddress)
        if let decodedTrust = try c.decodeIfPresent(AgentTrust.self, forKey: .trust) {
            trust = decodedTrust
        } else if let paired = try c.decodeIfPresent(Bool.self, forKey: .paired) {
            trust = paired ? .paired : .addressOnly
        } else {
            trust = .addressOnly
        }
        addedAt = try c.decodeIfPresent(String.self, forKey: .addedAt)
            ?? c.decodeIfPresent(String.self, forKey: .createdAt)
            ?? ""
        usdcBalance = try c.decodeIfPresent(String.self, forKey: .usdcBalance)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encode(walletAddress, forKey: .walletAddress)
        try c.encode(trust, forKey: .trust)
        try c.encode(trust == .paired, forKey: .paired)
        try c.encode(addedAt, forKey: .addedAt)
        try c.encodeIfPresent(usdcBalance, forKey: .usdcBalance)
    }
}

public struct AgentsListResponse: Decodable, Sendable, Equatable { public let agents: [MobileAgent]; public let balancesAvailable: Bool }
public struct SingleAgentResponse: Decodable, Sendable, Equatable { public let agent: MobileAgent }
public struct PairingCodeIssued: Decodable, Sendable, Equatable {
    public let code: String
    public let expiresAt: String
    public let name: String?
    public let kind: AgentKind?

    public init(code: String, expiresAt: String, name: String? = nil, kind: AgentKind? = nil) {
        self.code = code
        self.expiresAt = expiresAt
        self.name = name
        self.kind = kind
    }
}

public struct PairingCodeStatus: Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable, Equatable {
        case waiting, awaitingConfirmation = "needs_confirmation", gone = "expired"

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            switch try c.decode(String.self) {
            case "waiting": self = .waiting
            case "needs_confirmation", "awaiting_confirmation": self = .awaitingConfirmation
            case "expired", "gone": self = .gone
            case let raw: throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown pairing code status: \(raw)")
            }
        }
    }

    public let status: Status
    public let walletAddress: String?
    public let expiresAt: String?
}

// MARK: - Payment Requests

public enum PaymentRequestStatus: String, Codable, Sendable, Equatable {
    case waiting, paid, declined
    public var label: String { rawValue.capitalized }
}

public struct MobilePaymentRequest: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let agentId: String
    public let agentName: String
    public let agentWallet: String
    public let to: String
    public let amount: String
    public let amountRaw: String
    public let note: String
    public let createdAt: String
    public let status: PaymentRequestStatus
    public let txHash: String?

    public init(
        id: String, agentId: String, agentName: String, agentWallet: String,
        to: String, amount: String, amountRaw: String, note: String,
        createdAt: String, status: PaymentRequestStatus, txHash: String?
    ) {
        self.id = id; self.agentId = agentId; self.agentName = agentName; self.agentWallet = agentWallet
        self.to = to; self.amount = amount; self.amountRaw = amountRaw; self.note = note
        self.createdAt = createdAt; self.status = status; self.txHash = txHash
    }
}

public struct PaymentRequestsListResponse: Decodable, Sendable, Equatable { public let requests: [MobilePaymentRequest] }
public struct PaymentRequestResponse: Decodable, Sendable, Equatable { public let request: MobilePaymentRequest }

public struct PreparedUsdcTransfer: Codable, Sendable, Equatable {
    public let action: String
    public let chainId: Int
    public let requestId: String
    public let to: String
    public let value: String
    public let data: String
    public let expectedSigner: String
    public let recipient: String
    public let amountRaw: String

    enum CodingKeys: String, CodingKey {
        case action, chainId = "chain_id", requestId = "request_id", to, value, data
        case expectedSigner = "expected_signer", recipient, amountRaw = "amount_raw"
    }

    public func validate(forSignedInWallet wallet: EVMAddress) -> Bool {
        guard action == "pay",
              chainId == Int(BaseChain.chainID),
              to.lowercased() == BaseChain.usdcContract.lowercased(),
              value == "0",
              expectedSigner.lowercased() == wallet.lowercased,
              data.hasPrefix("0xa9059cbb"),
              data.count == 138,
              let expectedRecipient = EVMAddress(recipient),
              amountRaw.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let expectedAmount = UInt64(amountRaw), expectedAmount > 0
        else { return false }

        let payload = String(data.dropFirst(10))
        guard payload.isASCIIHex else { return false }
        let recipientWord = payload.prefix(64)
        let amountWord = payload.dropFirst(64)
        guard recipientWord.prefix(24).allSatisfy({ $0 == "0" }),
              "0x" + recipientWord.dropFirst(24).lowercased() == expectedRecipient.lowercased,
              amountWord.prefix(48).allSatisfy({ $0 == "0" }),
              let calldataAmount = UInt64(amountWord.dropFirst(48), radix: 16),
              calldataAmount == expectedAmount
        else { return false }
        return true
    }
}

public struct ServerSpendPolicyEvaluation: Codable, Sendable, Equatable {
    public let decision: SpendPolicyDecision.WireCode
    public let reason: String
    public let requiresFaceId: Bool
    public let remainingDailyAutoApproveMicroUSDC: UInt64

    public init(decision: SpendPolicyDecision.WireCode, reason: String, requiresFaceId: Bool, remainingDailyAutoApproveMicroUSDC: UInt64) {
        self.decision = decision
        self.reason = reason
        self.requiresFaceId = requiresFaceId
        self.remainingDailyAutoApproveMicroUSDC = remainingDailyAutoApproveMicroUSDC
    }
}

public struct PreparePaymentRequestResponse: Decodable, Sendable, Equatable {
    public let walletAction: PreparedUsdcTransfer
    public let policyEvaluation: ServerSpendPolicyEvaluation?
    enum CodingKeys: String, CodingKey {
        case walletAction = "wallet_action"
        case policyEvaluation
    }
}
