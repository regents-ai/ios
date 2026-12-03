import Foundation

// MARK: - API Error Envelope

public struct APIErrorEnvelope: Decodable, Sendable, Equatable {
    public struct Detail: Decodable, Sendable, Equatable {
        public let code: String
        public let message: String
    }

    public let error: Detail
}

public enum RegentsAPIError: Error, LocalizedError, Sendable, Equatable {
    case unauthenticated
    case invalidURL
    case http(status: Int, code: String, message: String)
    case decoding(String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .unauthenticated:
            "Sign in to continue."
        case .invalidURL:
            "Server URL is invalid."
        case .http(_, _, let message):
            message
        case .decoding(let detail):
            "Unexpected server response (\(detail))."
        case .transport(let detail):
            "Network error: \(detail)"
        }
    }
}

// MARK: - Auth & Wallet

public struct CDPTokenResponse: Decodable, Sendable, Equatable {
    public let token: String
}

public struct BaseWalletHoldings: Codable, Sendable, Equatable, Identifiable {
    public var id: String { walletAddress.lowercased() }
    public let walletAddress: String
    public let ethBalance: String
    public let usdcBalance: String

    enum CodingKeys: String, CodingKey {
        case walletAddress = "wallet_address"
        case ethBalance = "eth_balance"
        case usdcBalance = "usdc_balance"
    }

    public init(walletAddress: String, ethBalance: String, usdcBalance: String) {
        self.walletAddress = walletAddress
        self.ethBalance = ethBalance
        self.usdcBalance = usdcBalance
    }
}

public struct BasePortfolio: Codable, Sendable, Equatable {
    public let chainId: Int
    public let blockNumber: Int
    public let wallets: [BaseWalletHoldings]

    enum CodingKeys: String, CodingKey {
        case chainId = "chain_id"
        case blockNumber = "block_number"
        case wallets
    }

    public init(chainId: Int, blockNumber: Int, wallets: [BaseWalletHoldings]) {
        self.chainId = chainId
        self.blockNumber = blockNumber
        self.wallets = wallets
    }
}

public struct MobilePortfolioResponse: Decodable, Sendable, Equatable {
    public let portfolio: BasePortfolio
}

public struct EvmTokenBalance: Decodable, Sendable, Equatable, Identifiable {
    public struct Token: Decodable, Sendable, Equatable {
        public let symbol: String?
        public let contractAddress: String?
        public let name: String?
    }

    public struct Amount: Decodable, Sendable, Equatable {
        public let amount: String
        public let decimals: Int

        public init(amount: String, decimals: Int) {
            self.amount = amount
            self.decimals = decimals
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            amount = try container.decode(String.self, forKey: .amount)
            if let intDec = try? container.decode(Int.self, forKey: .decimals) {
                decimals = intDec
            } else {
                let strDec = try container.decode(String.self, forKey: .decimals)
                decimals = Int(strDec) ?? 18
            }
        }

        enum CodingKeys: String, CodingKey { case amount, decimals }
    }

    public var id: String { "\(token.symbol ?? "TOKEN"):\(token.contractAddress ?? "native")" }
    public let token: Token
    public let amount: Amount
    public let usdPrice: Double?
    public let usdValue: Double?
}

public struct EvmBalancesResponse: Decodable, Sendable, Equatable {
    public let address: String
    public let network: String
    public let balances: [EvmTokenBalance]
    public let totalBalances: Int
}

public struct HostedOnrampSessionResponse: Decodable, Sendable, Equatable {
    public struct Session: Decodable, Sendable, Equatable {
        public let onrampUrl: String
    }

    public let session: Session?
    public let onrampUrl: String?

    public var resolvedURL: URL? {
        let raw = session?.onrampUrl ?? onrampUrl
        return RampTransaction.coinbaseCheckoutURL(raw)
    }
}

// MARK: - My Agents & SIWA Pairing

public enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case muse
    case grokBot = "grok_bot"
    case hermes
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .muse: "Muse"
        case .grokBot: "Grok Bot"
        case .hermes: "Hermes"
        case .other: "Other agent"
        }
    }

    public var systemSymbol: String {
        switch self {
        case .muse: "sparkles"
        case .grokBot: "cpu"
        case .hermes: "paperplane.circle"
        case .other: "cube"
        }
    }
}

public enum AgentTrust: String, Codable, Sendable, Equatable {
    case paired
    case addressOnly = "address_only"

    public var label: String {
        switch self {
        case .paired: "Paired"
        case .addressOnly: "Address only"
        }
    }
}

public struct MobileAgent: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let kind: AgentKind
    public let walletAddress: String
    public let trust: AgentTrust
    public let addedAt: String
    public let usdcBalance: String?

    public init(
        id: String,
        name: String,
        kind: AgentKind,
        walletAddress: String,
        trust: AgentTrust,
        addedAt: String,
        usdcBalance: String?
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.walletAddress = walletAddress
        self.trust = trust
        self.addedAt = addedAt
        self.usdcBalance = usdcBalance
    }
}

public struct AgentsListResponse: Decodable, Sendable, Equatable {
    public let agents: [MobileAgent]
    public let balancesAvailable: Bool
}

public struct SingleAgentResponse: Decodable, Sendable, Equatable {
    public let agent: MobileAgent
}

public struct PairingCodeIssued: Decodable, Sendable, Equatable {
    public let code: String
    public let expiresAt: String
    public let name: String
    public let kind: AgentKind
}

public struct PairingCodeStatus: Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable, Equatable {
        case waiting
        case awaitingConfirmation = "needs_confirmation"
        case gone = "expired"

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            switch raw {
            case "waiting":
                self = .waiting
            case "needs_confirmation", "awaiting_confirmation":
                self = .awaitingConfirmation
            case "expired", "gone":
                self = .gone
            default:
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown pairing code status: \(raw)"
                )
            }
        }
    }

    public let status: Status
    public let walletAddress: String?
    public let expiresAt: String?
}

// MARK: - Payment Requests

public enum PaymentRequestStatus: String, Codable, Sendable, Equatable {
    case waiting
    case paid
    case declined

    public var label: String {
        switch self {
        case .waiting: "Waiting"
        case .paid: "Paid"
        case .declined: "Declined"
        }
    }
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
        id: String,
        agentId: String,
        agentName: String,
        agentWallet: String,
        to: String,
        amount: String,
        amountRaw: String,
        note: String,
        createdAt: String,
        status: PaymentRequestStatus,
        txHash: String?
    ) {
        self.id = id
        self.agentId = agentId
        self.agentName = agentName
        self.agentWallet = agentWallet
        self.to = to
        self.amount = amount
        self.amountRaw = amountRaw
        self.note = note
        self.createdAt = createdAt
        self.status = status
        self.txHash = txHash
    }
}

public struct PaymentRequestsListResponse: Decodable, Sendable, Equatable {
    public let requests: [MobilePaymentRequest]
}

public struct PaymentRequestResponse: Decodable, Sendable, Equatable {
    public let request: MobilePaymentRequest
}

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
        case action
        case chainId = "chain_id"
        case requestId = "request_id"
        case to, value, data
        case expectedSigner = "expected_signer"
        case recipient
        case amountRaw = "amount_raw"
    }

    /// Verifies server-prepared calldata matches the signed-in wallet, Base mainnet,
    /// and canonical Base USDC contract before prompting the user to sign.
    public func validate(forSignedInWallet wallet: EVMAddress) -> Bool {
        action == "pay"
            && chainId == Int(BaseChain.chainID)
            && to.lowercased() == BaseChain.usdcContract.lowercased()
            && value == "0"
            && expectedSigner.lowercased() == wallet.lowercased
            && data.hasPrefix("0xa9059cbb") // ERC-20 transfer(address,uint256)
            && data.count == 138
    }
}

public struct PreparePaymentRequestResponse: Decodable, Sendable, Equatable {
    public let walletAction: PreparedUsdcTransfer

    enum CodingKeys: String, CodingKey {
        case walletAction = "wallet_action"
    }
}
