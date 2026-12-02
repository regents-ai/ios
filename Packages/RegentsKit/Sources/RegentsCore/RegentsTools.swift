import Foundation

/// Schema declaration for a Regents assistant tool exposed to both local
/// `Inkling-2-Mini` (`tool_declare`) and OpenAI-compatible remote models (Venice/Boundless).
public struct RegentsToolSpec: Sendable, Equatable {
    public let name: String
    public let description: String
    public let parametersJSON: String

    public init(name: String, description: String, parametersJSON: String) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
    }

    public var parametersObject: [String: Any] {
        guard let data = parametersJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return ["type": "object", "properties": [:]]
        }
        return obj
    }

    public static let assistantCatalog: [RegentsToolSpec] = [
        RegentsToolSpec(
            name: "get_wallet_balance",
            description: "Read the user's current Base wallet address and Base USDC/ETH balance.",
            parametersJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#
        ),
        RegentsToolSpec(
            name: "list_agents",
            description: "List the user's Regents agents (paired and address-only) with their live Base USDC balances.",
            parametersJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#
        ),
        RegentsToolSpec(
            name: "list_payment_requests",
            description: "List recent Base USDC payment requests from paired agents, including waiting requests.",
            parametersJSON: #"{"type":"object","properties":{"status":{"type":"string","enum":["all","waiting","paid","declined"]}},"additionalProperties":false}"#
        ),
        RegentsToolSpec(
            name: "draft_agent_payment",
            description: "Draft a Base USDC transfer to an agent or Base address for the user to review and sign on their phone. Never moves funds automatically.",
            parametersJSON: #"{"type":"object","properties":{"recipient":{"type":"string","description":"Agent name or 0x Base address"},"amount_usdc":{"type":"string","description":"Positive USDC amount with a decimal point and no grouping separators, e.g. 5.00"},"note":{"type":"string","description":"Short reason shown on the approval card"}},"required":["recipient","amount_usdc"],"additionalProperties":false}"#
        ),
    ]

    public static let assistantSystemPrompt = """
    You are Regents Assistant running inside Regents Mobile on iOS. You help the user inspect their Base USDC wallet, manage paired Regents agents, triage agent payment requests, and draft Base USDC transfers.
    Rules:
    - Never claim a transfer has been sent unless the user explicitly confirmed it.
    - Use `draft_agent_payment` whenever the user asks to pay or fund an agent; the app presents a human-signed confirmation card.
    - Keep responses concise, factual, and clear.
    """
}

/// Snapshot of live Regents state read by local assistant tools.
public struct RegentsToolContext: Sendable {
    public let walletAddress: String?
    public let usdcBalance: String?
    public let ethBalance: String?
    public let agents: [MobileAgent]
    public let paymentRequests: [MobilePaymentRequest]

    public init(
        walletAddress: String?,
        usdcBalance: String?,
        ethBalance: String?,
        agents: [MobileAgent],
        paymentRequests: [MobilePaymentRequest]
    ) {
        self.walletAddress = walletAddress
        self.usdcBalance = usdcBalance
        self.ethBalance = ethBalance
        self.agents = agents
        self.paymentRequests = paymentRequests
    }
}

public struct RegentsToolExecutionResult: Sendable, Equatable {
    public let outputJSON: String
    public let walletApproval: PendingWalletApproval?

    public init(outputJSON: String, walletApproval: PendingWalletApproval? = nil) {
        self.outputJSON = outputJSON
        self.walletApproval = walletApproval
    }
}

/// Deterministic, side-effect-free executor for Regents local assistant tools.
public enum RegentsToolExecutor {
    public static func execute(_ call: ChatToolCall, context: RegentsToolContext) -> RegentsToolExecutionResult {
        let args = parseArgs(call.argumentsJSON)

        switch call.name {
        case "get_wallet_balance":
            let payload: [String: Any] = [
                "chain": "base",
                "wallet_address": context.walletAddress ?? "not_connected",
                "usdc_balance": context.usdcBalance ?? "unavailable",
                "eth_balance": context.ethBalance ?? "unavailable",
            ]
            return RegentsToolExecutionResult(outputJSON: encodeJSON(payload))

        case "list_agents":
            let rows: [[String: Any]] = context.agents.map { agent in
                [
                    "id": agent.id,
                    "name": agent.name,
                    "kind": agent.kind.displayName,
                    "trust": agent.trust.rawValue,
                    "wallet_address": agent.walletAddress,
                    "usdc_balance": agent.usdcBalance ?? "unavailable",
                ]
            }
            return RegentsToolExecutionResult(outputJSON: encodeJSON(["agents": rows, "count": rows.count]))

        case "list_payment_requests":
            let filter = (args["status"] as? String)?.lowercased() ?? "all"
            let filtered = context.paymentRequests.filter { req in
                filter == "all" || req.status.rawValue == filter
            }
            let rows: [[String: Any]] = filtered.prefix(20).map { req in
                [
                    "id": req.id,
                    "agent_name": req.agentName,
                    "to": req.to,
                    "amount_usdc": req.amount,
                    "note": req.note,
                    "status": req.status.rawValue,
                ]
            }
            return RegentsToolExecutionResult(outputJSON: encodeJSON(["requests": rows, "count": rows.count]))

        case "draft_agent_payment":
            guard let rawRecipient = (args["recipient"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawRecipient.isEmpty,
                  let rawAmount = args["amount_usdc"] as? String,
                  let amount = BaseUSDC.parseUserAmount(rawAmount, locale: Locale(identifier: "en_US_POSIX"))
            else {
                return RegentsToolExecutionResult(
                    outputJSON: encodeJSON(["error": "recipient and a positive amount_usdc with up to 6 decimals and no grouping separators are required"])
                )
            }

            let resolvedAddress: String
            let resolvedName: String
            if let valid = EVMAddress(rawRecipient) {
                resolvedAddress = valid.rawValue
                let matched = context.agents.first { $0.walletAddress.lowercased() == valid.lowercased }
                resolvedName = matched?.name ?? valid.shortDisplay
            } else if let matched = context.agents.first(where: { $0.name.localizedCaseInsensitiveCompare(rawRecipient) == .orderedSame }) {
                resolvedAddress = matched.walletAddress
                resolvedName = matched.name
            } else {
                return RegentsToolExecutionResult(
                    outputJSON: encodeJSON(["error": "No listed agent named '\(rawRecipient)' and it is not a valid 0x Base address."])
                )
            }

            let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Agent funding"
            let approval = PendingWalletApproval(
                recipientName: resolvedName,
                recipientAddress: resolvedAddress,
                amountUSDC: amount.decimalString,
                note: note
            )
            return RegentsToolExecutionResult(
                outputJSON: encodeJSON([
                    "status": "awaiting_user_approval",
                    "recipient_name": resolvedName,
                    "recipient_address": resolvedAddress,
                    "amount_usdc": amount.decimalString,
                    "note": note,
                ]),
                walletApproval: approval
            )

        default:
            return RegentsToolExecutionResult(outputJSON: encodeJSON(["error": "Unknown tool: \(call.name)"]))
        }
    }

    private static func parseArgs(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }
        return dict
    }

    private static func encodeJSON(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return text
    }
}
