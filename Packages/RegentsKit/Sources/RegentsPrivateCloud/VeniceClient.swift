import Foundation
import RegentsCore

/// Signs Venice x402 Base USDC requests (`SIGN-IN-WITH-X` EIP-191 and
/// EIP-3009 `TransferWithAuthorization` EIP-712).
public struct VeniceWalletSigner: Sendable {
    public let address: EVMAddress
    public let signPersonalMessage: @Sendable (_ message: String) async throws -> String
    public let signTypedData: @Sendable (_ typedDataJSON: Data) async throws -> String

    public init(
        address: EVMAddress,
        signPersonalMessage: @escaping @Sendable (_ message: String) async throws -> String,
        signTypedData: @escaping @Sendable (_ typedDataJSON: Data) async throws -> String
    ) {
        self.address = address
        self.signPersonalMessage = signPersonalMessage
        self.signTypedData = signTypedData
    }
}

public enum VeniceAuth: Sendable {
    case apiKey(String)
    case wallet(VeniceWalletSigner)
}

public struct VeniceModel: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let tier: CloudPrivacyTier
    public let offline: Bool
    public let remapped: Bool
    public let contextTokens: Int
    public let inputUSDPerMillion: Decimal
    public let outputUSDPerMillion: Decimal
    public let supportsTools: Bool

    public init(
        id: String,
        name: String,
        tier: CloudPrivacyTier,
        offline: Bool,
        remapped: Bool,
        contextTokens: Int,
        inputUSDPerMillion: Decimal,
        outputUSDPerMillion: Decimal,
        supportsTools: Bool = true
    ) {
        self.id = id
        self.name = name
        self.tier = tier
        self.offline = offline
        self.remapped = remapped
        self.contextTokens = contextTokens
        self.inputUSDPerMillion = inputUSDPerMillion
        self.outputUSDPerMillion = outputUSDPerMillion
        self.supportsTools = supportsTools
    }
}

public struct VeniceAccountBalance: Sendable, Equatable {
    public let usd: Decimal?
    public let diem: Decimal?
    public let canSpend: Bool
}

public struct VeniceTopUpTerms: Sendable, Equatable {
    public let payTo: EVMAddress
    public let minimumAmount: BaseUSDC
    public let maxTimeoutSeconds: Int
    public let domainName: String
    public let domainVersion: String
}

public struct VeniceTopUpReceipt: Sendable, Equatable {
    public let creditedUSD: Decimal
    public let newBalanceUSD: Decimal
}

public enum VeniceError: Error, LocalizedError, Sendable, Equatable {
    case invalidCredentials
    case insufficientFunds
    case spendLimitReached
    case modelUnavailable(String)
    case rateLimited
    case signingFailed
    case invalidTopUpTerms
    case belowMinimumTopUp(BaseUSDC)
    case paymentRefused
    case http(Int, String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCredentials: "Venice rejected your API key or wallet sign-in."
        case .insufficientFunds: "Your Venice balance is too low. Top up with Base USDC or add credit."
        case .spendLimitReached: "This Venice API key hit its configured spending limit."
        case .modelUnavailable(let id): "Venice model '\(id)' is offline or unavailable."
        case .rateLimited: "Venice is rate-limiting requests. Try again shortly."
        case .signingFailed: "Could not sign the Venice wallet authorization."
        case .invalidTopUpTerms: "Venice did not advertise valid Base USDC x402 terms."
        case .belowMinimumTopUp(let min): "Minimum Venice top-up is \(min.formattedUSD)."
        case .paymentRefused: "Venice refused the Base USDC x402 top-up."
        case .http(let status, let msg): "Venice error (\(status)): \(msg)"
        case .decoding(let msg): "Could not decode Venice response: \(msg)"
        }
    }
}

/// Pure-Swift Venice AI client ported from Regents Cloak (`Venice.swift` + `VeniceWallet.swift`).
/// Supports `Private` and `TEE` models, OpenAI-compatible SSE streaming with tool calling,
/// API key auth, and Base USDC `x402` accountless wallet payments.
public struct VeniceClient: Sendable {
    public static let apiBase = "https://api.venice.ai/api/v1/"
    private static let siwxDomain = "api.venice.ai"
    private static let siwxStatement = "Sign in to Venice AI"

    private let transport: any RemoteTransport
    private let now: @Sendable () -> Date
    private let randomBytes: @Sendable (Int) -> [UInt8]

    public init(
        transport: any RemoteTransport = DirectHTTPSTransport(),
        now: @escaping @Sendable () -> Date = Date.init,
        randomBytes: @escaping @Sendable (Int) -> [UInt8] = { count in
            (0..<count).map { _ in UInt8.random(in: .min ... .max) }
        }
    ) {
        self.transport = transport
        self.now = now
        self.randomBytes = randomBytes
    }

    // MARK: - Live Model Catalog (Public)

    public func fetchModels(includeAnonymous: Bool = false) async throws -> [VeniceModel] {
        let url = URL(string: Self.apiBase + "models?type=text")!
        let response = try await transport.send(RemoteHTTPRequest(method: "GET", url: url))
        let data = try await response.readAll()
        guard response.status == 200 else {
            throw Self.classifyHTTP(response.status, body: data)
        }
        guard let listed = try? JSONDecoder().decode(VeniceModelsPayload.self, from: data) else {
            throw VeniceError.decoding("models catalog")
        }
        return listed.models.filter { !$0.offline && !$0.remapped && (includeAnonymous || $0.tier != .anonymous) }
    }

    // MARK: - Account / x402 Balance

    public func fetchBalance(auth: VeniceAuth) async throws -> VeniceAccountBalance {
        switch auth {
        case .apiKey:
            let req = try await authorizedRequest(method: "GET", path: "api_keys/rate_limits", auth: auth)
            let res = try await transport.send(req)
            let data = try await res.readAll()
            guard res.status == 200 else { throw Self.classifyHTTP(res.status, body: data) }
            struct Payload: Decodable {
                struct Account: Decodable {
                    struct Balances: Decodable { let USD: Decimal?; let DIEM: Decimal? }
                    let accessPermitted: Bool
                    let balances: Balances
                }
                let data: Account
            }
            guard let parsed = try? JSONDecoder().decode(Payload.self, from: data).data else {
                throw VeniceError.decoding("rate limits")
            }
            return VeniceAccountBalance(usd: parsed.balances.USD, diem: parsed.balances.DIEM, canSpend: parsed.accessPermitted)

        case .wallet(let signer):
            let req = try await authorizedRequest(method: "GET", path: "x402/balance/\(signer.address.rawValue)", auth: auth)
            let res = try await transport.send(req)
            let data = try await res.readAll()
            guard res.status == 200 else { throw Self.classifyHTTP(res.status, body: data) }
            struct Payload: Decodable {
                struct Wallet: Decodable { let balanceUsd: Decimal; let canConsume: Bool }
                let data: Wallet
            }
            guard let parsed = try? JSONDecoder().decode(Payload.self, from: data).data else {
                throw VeniceError.decoding("x402 balance")
            }
            return VeniceAccountBalance(usd: parsed.balanceUsd, diem: nil, canSpend: parsed.canConsume)
        }
    }

    // MARK: - Base USDC x402 Top-Up

    public func fetchTopUpTerms() async throws -> VeniceTopUpTerms {
        let url = URL(string: Self.apiBase + "x402/top-up")!
        let response = try await transport.send(RemoteHTTPRequest(method: "POST", url: url))
        let data = try await response.readAll()
        guard response.status == 402 else {
            throw Self.classifyHTTP(response.status, body: data)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accepts = root["accepts"] as? [[String: Any]],
              let baseEntry = accepts.first(where: {
                  ($0["scheme"] as? String) == "exact"
                      && ($0["network"] as? String) == "eip155:8453"
                      && (($0["asset"] as? String)?.lowercased() == BaseChain.usdcContract.lowercased())
              }),
              let amountStr = baseEntry["amount"] as? String,
              let minUnits = UInt64(amountStr),
              let payToRaw = baseEntry["payTo"] as? String,
              let payTo = EVMAddress(payToRaw),
              let timeout = baseEntry["maxTimeoutSeconds"] as? Int,
              (30...86_400).contains(timeout),
              let extra = baseEntry["extra"] as? [String: Any],
              let name = extra["name"] as? String,
              let version = extra["version"] as? String,
              name == BaseChain.usdcDomainName,
              version == BaseChain.usdcDomainVersion
        else {
            throw VeniceError.invalidTopUpTerms
        }

        return VeniceTopUpTerms(
            payTo: payTo,
            minimumAmount: BaseUSDC(microUnits: minUnits),
            maxTimeoutSeconds: timeout,
            domainName: name,
            domainVersion: version
        )
    }

    public func topUpWithBaseUSDC(
        amount: BaseUSDC,
        terms: VeniceTopUpTerms,
        signer: VeniceWalletSigner
    ) async throws -> VeniceTopUpReceipt {
        guard amount >= terms.minimumAmount else {
            throw VeniceError.belowMinimumTopUp(terms.minimumAmount)
        }
        let nowSec = Int(now().timeIntervalSince1970)
        let nonceHex = "0x" + Self.hexString(randomBytes(32))
        let transfer = EIP3009Transfer(
            from: signer.address.rawValue,
            to: terms.payTo.rawValue,
            valueUnits: amount.rawUnitsString,
            validAfter: nowSec - 600,
            validBefore: nowSec + terms.maxTimeoutSeconds,
            nonce: nonceHex
        )
        let typedData = Self.buildEIP3009TypedData(transfer: transfer, terms: terms)
        let signature: String
        do {
            signature = try await signer.signTypedData(typedData)
        } catch {
            throw VeniceError.signingFailed
        }

        let paymentHeader = Self.buildX402PaymentHeader(transfer: transfer, signature: signature)
        let url = URL(string: Self.apiBase + "x402/top-up")!
        let response = try await transport.send(
            RemoteHTTPRequest(method: "POST", url: url, headers: ["payment-signature": paymentHeader])
        )
        let data = try await response.readAll()
        guard response.status == 200 else {
            if [400, 401, 402].contains(response.status) {
                throw VeniceError.paymentRefused
            }
            throw Self.classifyHTTP(response.status, body: data)
        }
        struct Taken: Decodable {
            struct Credit: Decodable { let amountCredited: Decimal; let newBalance: Decimal }
            let data: Credit
        }
        guard let credit = try? JSONDecoder().decode(Taken.self, from: data).data else {
            throw VeniceError.decoding("x402 top-up receipt")
        }
        return VeniceTopUpReceipt(creditedUSD: credit.amountCredited, newBalanceUSD: credit.newBalance)
    }

    // MARK: - Streaming Chat Completions (Text + Reasoning + Tools)

    public func streamChat(
        modelID: String,
        messages: [ChatMessage],
        tools: [RegentsToolSpec],
        auth: VeniceAuth,
        parameters: InferenceParameters = .balanced,
        onRequestSent: @escaping @Sendable () async -> Void = {}
    ) -> AsyncThrowingStream<StreamEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let startedAt = ContinuousClock.now
                    var firstTokenTime: Duration?
                    let body = try OpenAIChatCodec.encodeRequest(
                        modelID: modelID,
                        messages: messages,
                        tools: tools,
                        parameters: parameters,
                        extraFields: [
                            "venice_parameters": [
                                "include_venice_system_prompt": false,
                                "enable_web_search": "off",
                            ]
                        ]
                    )
                    let request = try await authorizedRequest(method: "POST", path: "chat/completions", auth: auth, body: body)
                    try Task.checkCancellation()
                    let response = try await transport.send(request, onRequestSent: onRequestSent)
                    guard response.status == 200 else {
                        let errBody = try await response.readAll()
                        throw Self.classifyHTTP(response.status, body: errBody)
                    }

                    var parser = SSEEventParser()
                    var toolAccumulator = OpenAIToolCallAccumulator()
                    var completionTokens: Int?
                    var costUSD: Decimal?

                    for try await chunk in response.body {
                        for event in parser.append(chunk) {
                            if event == "[DONE]" {
                                for call in toolAccumulator.finalize() {
                                    continuation.yield(.toolCall(call))
                                }
                                let ttft = firstTokenTime.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 }
                                continuation.yield(.completed(GenerationMetrics(
                                    timeToFirstTokenSeconds: ttft,
                                    generatedTokens: completionTokens,
                                    costUSD: costUSD
                                )))
                                continuation.finish()
                                return
                            }

                            let decoded = try OpenAIChatCodec.decodeStreamChunk(Data(event.utf8))
                            if let reasoning = decoded.reasoningDelta, !reasoning.isEmpty {
                                if firstTokenTime == nil { firstTokenTime = startedAt.duration(to: .now) }
                                continuation.yield(.thinking(reasoning))
                            }
                            if let text = decoded.contentDelta, !text.isEmpty {
                                if firstTokenTime == nil { firstTokenTime = startedAt.duration(to: .now) }
                                continuation.yield(.text(text))
                            }
                            toolAccumulator.ingest(decoded.toolCallDeltas)
                            if let tok = decoded.completionTokens { completionTokens = tok }
                            if let usd = decoded.costUSD { costUSD = usd }
                        }
                    }

                    for call in toolAccumulator.finalize() {
                        continuation.yield(.toolCall(call))
                    }
                    continuation.yield(.completed(GenerationMetrics(generatedTokens: completionTokens, costUSD: costUSD)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Auth & Wire Format Helpers (Aligned with Cloak VeniceWallet.swift)

    private func authorizedRequest(
        method: String,
        path: String,
        auth: VeniceAuth,
        body: Data? = nil
    ) async throws -> RemoteHTTPRequest {
        let url = URL(string: Self.apiBase + path)!
        var headers: [String: String] = body == nil ? [:] : ["content-type": "application/json"]
        switch auth {
        case .apiKey(let key):
            headers["authorization"] = "Bearer \(key)"
        case .wallet(let signer):
            let nonce = Self.hexString(randomBytes(16))
            headers["sign-in-with-x"] = try await Self.buildSIWXHeader(
                for: url,
                signer: signer,
                now: now(),
                nonce: nonce
            )
        }
        return RemoteHTTPRequest(method: method, url: url, headers: headers, body: body)
    }

    public static func buildSIWXMessage(
        address: String,
        uri: String,
        nonce: String,
        issuedAt: String,
        expirationTime: String
    ) -> String {
        """
        \(siwxDomain) wants you to sign in with your Ethereum account:
        \(address)

        \(siwxStatement)

        URI: \(uri)
        Version: 1
        Chain ID: 8453
        Nonce: \(nonce)
        Issued At: \(issuedAt)
        Expiration Time: \(expirationTime)
        """
    }

    public static func buildSIWXHeader(
        for url: URL,
        signer: VeniceWalletSigner,
        now: Date,
        nonce: String
    ) async throws -> String {
        let fmt = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let issued = fmt.format(now)
        let expires = fmt.format(now.addingTimeInterval(300))
        let message = buildSIWXMessage(
            address: signer.address.rawValue,
            uri: url.absoluteString,
            nonce: nonce,
            issuedAt: issued,
            expirationTime: expires
        )
        let signature: String
        do {
            signature = try await signer.signPersonalMessage(message)
        } catch {
            throw VeniceError.signingFailed
        }

        let ordered: OrderedJSON = .object([
            ("domain", .string(siwxDomain)),
            ("address", .string(signer.address.rawValue)),
            ("statement", .string(siwxStatement)),
            ("uri", .string(url.absoluteString)),
            ("version", .string("1")),
            ("nonce", .string(nonce)),
            ("issuedAt", .string(issued)),
            ("expirationTime", .string(expires)),
            ("chainId", .string("eip155:8453")),
            ("type", .string("eip191")),
            ("signature", .string(signature)),
        ])
        return Data(ordered.encoded.utf8).base64EncodedString()
    }

    struct EIP3009Transfer {
        let from: String
        let to: String
        let valueUnits: String
        let validAfter: Int
        let validBefore: Int
        let nonce: String

        var orderedFields: OrderedJSON {
            .object([
                ("from", .string(from)),
                ("to", .string(to)),
                ("value", .string(valueUnits)),
                ("validAfter", .string(String(validAfter))),
                ("validBefore", .string(String(validBefore))),
                ("nonce", .string(nonce)),
            ])
        }
    }

    static func buildEIP3009TypedData(transfer: EIP3009Transfer, terms: VeniceTopUpTerms) -> Data {
        func field(_ name: String, _ type: String) -> OrderedJSON {
            .object([("name", .string(name)), ("type", .string(type))])
        }
        let doc: OrderedJSON = .object([
            ("types", .object([
                ("EIP712Domain", .array([
                    field("name", "string"),
                    field("version", "string"),
                    field("chainId", "uint256"),
                    field("verifyingContract", "address"),
                ])),
                ("TransferWithAuthorization", .array([
                    field("from", "address"),
                    field("to", "address"),
                    field("value", "uint256"),
                    field("validAfter", "uint256"),
                    field("validBefore", "uint256"),
                    field("nonce", "bytes32"),
                ])),
            ])),
            ("primaryType", .string("TransferWithAuthorization")),
            ("domain", .object([
                ("name", .string(terms.domainName)),
                ("version", .string(terms.domainVersion)),
                ("chainId", .int(8453)),
                ("verifyingContract", .string(BaseChain.usdcContract)),
            ])),
            ("message", transfer.orderedFields),
        ])
        return Data(doc.encoded.utf8)
    }

    static func buildX402PaymentHeader(transfer: EIP3009Transfer, signature: String) -> String {
        let doc: OrderedJSON = .object([
            ("x402Version", .int(2)),
            ("scheme", .string("exact")),
            ("network", .string("base")),
            ("payload", .object([
                ("signature", .string(signature)),
                ("authorization", transfer.orderedFields),
            ])),
        ])
        return Data(doc.encoded.utf8).base64EncodedString()
    }

    private static func classifyHTTP(_ status: Int, body: Data) -> VeniceError {
        let raw = String(decoding: body.prefix(240), as: UTF8.self)
        switch status {
        case 401: return .invalidCredentials
        case 402:
            if raw.contains("SPEND_LIMIT") { return .spendLimitReached }
            return .insufficientFunds
        case 429: return .rateLimited
        case 404: return .modelUnavailable("requested model")
        default: return .http(status, raw.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: status) : raw)
        }
    }

    private static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Deterministic Ordered JSON (Byte-exact for Venice SIWX & x402)

indirect enum OrderedJSON {
    case string(String)
    case int(Int)
    case array([OrderedJSON])
    case object([(String, OrderedJSON)])

    var encoded: String {
        switch self {
        case .string(let s): Self.escape(s)
        case .int(let n): String(n)
        case .array(let items): "[" + items.map(\.encoded).joined(separator: ",") + "]"
        case .object(let fields): "{" + fields.map { Self.escape($0.0) + ":" + $0.1.encoded }.joined(separator: ",") + "}"
        }
    }

    private static func escape(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{8}": out += "\\b"
            case "\u{C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

private struct VeniceModelsPayload: Decodable {
    struct Lossy: Decodable {
        let entry: Entry?
        init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }
    }
    struct Entry: Decodable {
        let id: String
        let type: String
        let model_spec: Spec
    }
    struct Spec: Decodable {
        struct Capabilities: Decodable {
            let supportsTeeAttestation: Bool?
            let supportsFunctionCalling: Bool?
        }
        struct Pricing: Decodable {
            struct Rate: Decodable { let usd: Decimal }
            let input: Rate
            let output: Rate
        }
        struct Deprecation: Decodable { let autoRemap: Bool? }
        let name: String
        let privacy: String
        let offline: Bool?
        let availableContextTokens: Int?
        let capabilities: Capabilities?
        let pricing: Pricing
        let deprecation: Deprecation?
    }

    let data: [Lossy]

    var models: [VeniceModel] {
        data.compactMap(\.entry).filter { $0.type == "text" }.map { entry in
            let spec = entry.model_spec
            let tier: CloudPrivacyTier =
                if spec.capabilities?.supportsTeeAttestation == true { .tee }
                else if spec.privacy == "private" { .private }
                else { .anonymous }
            return VeniceModel(
                id: entry.id,
                name: spec.name,
                tier: tier,
                offline: spec.offline ?? false,
                remapped: spec.deprecation?.autoRemap ?? false,
                contextTokens: spec.availableContextTokens ?? 32_768,
                inputUSDPerMillion: spec.pricing.input.usd,
                outputUSDPerMillion: spec.pricing.output.usd,
                supportsTools: spec.capabilities?.supportsFunctionCalling ?? true
            )
        }
    }
}
