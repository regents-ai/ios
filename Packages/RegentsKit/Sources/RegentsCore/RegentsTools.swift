import Foundation

public struct RegentsToolSpec: Sendable, Equatable {
    public let name: String
    public let description: String
    public let parametersJSON: String

    public init(name: String, description: String, parametersJSON: String) {
        self.name = name; self.description = description; self.parametersJSON = parametersJSON
    }

    public var parametersObject: [String: Any] {
        RegentsJSON.decodeFoundationDict(parametersJSON) ?? ["type": "object", "properties": [:]]
    }

    public static let assistantCatalog: [RegentsToolSpec] = [
        .init(name: "get_wallet_balance", description: "Read the user's current Base wallet address and Base USDC/ETH balance.", parametersJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#),
        .init(name: "list_agents", description: "List the user's Regents agents (paired and address-only) with their live Base USDC balances.", parametersJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#),
        .init(name: "list_payment_requests", description: "List recent Base USDC payment requests from paired agents, including waiting requests.", parametersJSON: #"{"type":"object","properties":{"status":{"type":"string","enum":["all","waiting","paid","declined"]}},"additionalProperties":false}"#),
        .init(name: "draft_agent_payment", description: "Draft a Base USDC transfer to an agent or Base address for the user to review and sign on their phone. Never moves funds automatically.", parametersJSON: #"{"type":"object","properties":{"recipient":{"type":"string","description":"Agent name or 0x Base address"},"amount_usdc":{"type":"string","description":"Positive USDC amount with a decimal point and no grouping separators, e.g. 5.00"},"note":{"type":"string","description":"Short reason shown on the approval card"}},"required":["recipient","amount_usdc"],"additionalProperties":false}"#),
    ]

    public static let assistantSystemPrompt = """
    You are Regents Assistant running inside Regents Mobile on iOS. You help the user inspect their Base USDC wallet, manage paired Regents agents, triage agent payment requests, and draft Base USDC transfers.
    Rules:
    - Never claim a transfer has been sent unless the user explicitly confirmed it.
    - Use `draft_agent_payment` whenever the user asks to pay or fund an agent; the app presents a human-signed confirmation card.
    - Keep responses concise, factual, and clear.
    """
}

public struct RegentsToolContext: Sendable {
    public let walletAddress: String?
    public let usdcBalance: String?
    public let ethBalance: String?
    public let agents: [MobileAgent]
    public let paymentRequests: [MobilePaymentRequest]

    public init(walletAddress: String?, usdcBalance: String?, ethBalance: String?, agents: [MobileAgent], paymentRequests: [MobilePaymentRequest]) {
        self.walletAddress = walletAddress; self.usdcBalance = usdcBalance; self.ethBalance = ethBalance
        self.agents = agents; self.paymentRequests = paymentRequests
    }
}

public struct RegentsToolExecutionResult: Sendable, Equatable {
    public let outputJSON: String
    public let walletApproval: PendingWalletApproval?
    public init(outputJSON: String, walletApproval: PendingWalletApproval? = nil) {
        self.outputJSON = outputJSON; self.walletApproval = walletApproval
    }
}

public enum RegentsToolExecutor {
    public static func execute(_ call: ChatToolCall, context: RegentsToolContext) -> RegentsToolExecutionResult {
        let args = RegentsJSON.decodeFoundationDict(call.argumentsJSON) ?? [:]
        switch call.name {
        case "get_wallet_balance":
            return .init(outputJSON: RegentsJSON.encodeFoundation([
                "chain": "base", "wallet_address": context.walletAddress ?? "not_connected",
                "usdc_balance": context.usdcBalance ?? "unavailable", "eth_balance": context.ethBalance ?? "unavailable",
            ]))
        case "list_agents":
            let rows: [[String: Any]] = context.agents.map {
                ["id": $0.id, "name": $0.name, "kind": $0.kind.displayName, "trust": $0.trust.rawValue,
                 "wallet_address": $0.walletAddress, "usdc_balance": $0.usdcBalance ?? "unavailable"]
            }
            return .init(outputJSON: RegentsJSON.encodeFoundation(["agents": rows, "count": rows.count]))
        case "list_payment_requests":
            let filter = (args["status"] as? String)?.lowercased() ?? "all"
            let rows: [[String: Any]] = context.paymentRequests.filter { filter == "all" || $0.status.rawValue == filter }.prefix(20).map {
                ["id": $0.id, "agent_name": $0.agentName, "to": $0.to, "amount_usdc": $0.amount, "note": $0.note, "status": $0.status.rawValue]
            }
            return .init(outputJSON: RegentsJSON.encodeFoundation(["requests": rows, "count": rows.count]))
        case "draft_agent_payment":
            guard let rawRecipient = (args["recipient"] as? String)?.trimmedOrNil,
                  let rawAmount = args["amount_usdc"] as? String,
                  let amount = BaseUSDC.parseUserAmount(rawAmount, locale: Locale(identifier: "en_US_POSIX")) else {
                return .init(outputJSON: RegentsJSON.encodeFoundation(["error": "recipient and a positive amount_usdc with up to 6 decimals and no grouping separators are required"]))
            }
            let resolvedAddress: String, resolvedName: String
            if let valid = EVMAddress(rawRecipient) {
                guard !valid.isZeroAddress, !valid.isUSDCContract else {
                    return .init(outputJSON: RegentsJSON.encodeFoundation(["error": "Refused unsafe recipient address (zero address or Base USDC contract)."]))
                }
                guard valid.hasValidEIP55Checksum else {
                    return .init(outputJSON: RegentsJSON.encodeFoundation(["error": "Recipient 0x address failed EIP-55 mixed-case checksum validation. Verify the address for typos."]))
                }
                resolvedAddress = valid.rawValue
                resolvedName = context.agents.first { $0.walletAddress.lowercased() == valid.lowercased }?.name ?? valid.shortDisplay
            } else {
                let matches = context.agents.filter { $0.name.localizedCaseInsensitiveCompare(rawRecipient) == .orderedSame }
                if matches.count > 1 {
                    let options = matches.map { "\($0.name) (\(EVMAddress($0.walletAddress)?.shortDisplay ?? $0.walletAddress))" }.joined(separator: ", ")
                    return .init(outputJSON: RegentsJSON.encodeFoundation(["error": "Multiple agents share the name '\(rawRecipient)': \(options). Ask the user which 0x address to pay."]))
                }
                guard let matched = matches.first else {
                    return .init(outputJSON: RegentsJSON.encodeFoundation(["error": "No listed agent named '\(rawRecipient)' and it is not a valid 0x Base address."]))
                }
                resolvedAddress = matched.walletAddress; resolvedName = matched.name
            }
            let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Agent funding"
            return .init(
                outputJSON: RegentsJSON.encodeFoundation(["status": "awaiting_user_approval", "recipient_name": resolvedName, "recipient_address": resolvedAddress, "amount_usdc": amount.decimalString, "note": note]),
                walletApproval: PendingWalletApproval(recipientName: resolvedName, recipientAddress: resolvedAddress, amountUSDC: amount.decimalString, note: note)
            )
        default:
            return .init(outputJSON: RegentsJSON.encodeFoundation(["error": "Unknown tool: \(call.name)"]))
        }
    }
}
