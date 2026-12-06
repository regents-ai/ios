import CDPCore
import Foundation
import os
import PrivySDK
import RegentsCore
import RegentsPrivateCloud

private let walletLogger = Logger(subsystem: "com.regentslabs.mobile", category: "wallet")

/// Public mobile configuration (never carries backend secrets).
public struct RegentsWalletConfig: Sendable, Equatable {
    public let apiBaseURL: URL
    public let privyAppID: String
    public let privyClientID: String
    public let cdpProjectID: String

    public init(apiBaseURL: URL, privyAppID: String, privyClientID: String, cdpProjectID: String) {
        self.apiBaseURL = apiBaseURL
        self.privyAppID = privyAppID
        self.privyClientID = privyClientID
        self.cdpProjectID = cdpProjectID
    }
}

public struct SignedInWalletSession: Sendable, Equatable {
    public let privyUserID: String
    public let linkedEmail: String?
    public let linkedPhone: String?
    public let smartAccountAddress: EVMAddress?
    public let ownerEOAAddress: EVMAddress?

    public init(
        privyUserID: String,
        linkedEmail: String?,
        linkedPhone: String?,
        smartAccountAddress: EVMAddress?,
        ownerEOAAddress: EVMAddress?
    ) {
        self.privyUserID = privyUserID
        self.linkedEmail = linkedEmail
        self.linkedPhone = linkedPhone
        self.smartAccountAddress = smartAccountAddress
        self.ownerEOAAddress = ownerEOAAddress
    }
}

public struct TransferExecutionResult: Sendable, Equatable {
    public let userOperationHash: String
    public let transactionHash: String?
    public let status: String
}

public enum RegentsWalletError: Error, LocalizedError, Sendable {
    case notConfigured
    case notSignedIn
    case walletNotReady
    case invalidPreparedAction
    case userOperationFailed(String)
    case signatureDeclined
    case walletAccessTokenUnavailable

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Wallet configuration is missing for this build."
        case .notSignedIn: "Sign in with email or phone to use your wallet."
        case .walletNotReady: "Your Base smart account is still opening. Try again in a moment."
        case .invalidPreparedAction: "This payment call did not match your Base smart wallet and was refused."
        case .userOperationFailed(let status): "Base transfer did not complete (\(status))."
        case .signatureDeclined: "You canceled wallet approval."
        case .walletAccessTokenUnavailable: "Could not read your wallet access token. Sign in again."
        }
    }
}

/// Deep module owning Privy user authentication + Coinbase CDP Base Smart Account
/// lifecycle. Zero global singletons; all auth/wallet state is isolated in this actor.
public actor RegentsWalletController {
    private let config: RegentsWalletConfig
    private var privyClient: (any Privy)?
    private var privyInitTask: Task<any Privy, Never>?
    private var cdpClient: WalletsClient?
    private var activeUser: (any PrivyUser)?
    private var cdpUser: CDPCore.User?

    public init(config: RegentsWalletConfig) {
        self.config = config
    }

    private func ensurePrivy() async -> any Privy {
        if let privyClient { return privyClient }
        if let existing = privyInitTask {
            return await existing.value
        }
        let cfg = PrivyConfig(appId: config.privyAppID, appClientId: config.privyClientID)
        let task = Task { @MainActor in
            PrivySdk.initialize(config: cfg)
        }
        privyInitTask = task
        let created = await task.value
        privyClient = created
        privyInitTask = nil
        return created
    }

    /// Initializes the CDP client with Privy->Backend custom JWT auth and restores
    /// any existing Privy + CDP wallet session on Base (no Solana account creation).
    public func restoreSession() async throws -> SignedInWalletSession? {
        let privy = await ensurePrivy()
        let client = try await ensureCDPClient()
        let state = await privy.getAuthState()
        switch state {
        case .authenticated(let user):
            activeUser = user
            try await ensureCDPAuthenticated(client: client)
            return makeSessionSnapshot(privyUser: user, cdpUser: cdpUser)
        case .notReady, .authenticatedUnverified, .unauthenticated:
            activeUser = nil
            cdpUser = nil
            return nil
        @unknown default:
            activeUser = nil
            cdpUser = nil
            return nil
        }
    }

    // MARK: - Privy Email & SMS OTP Sign-In (No ChatGPT loopback spoof!)

    public func sendEmailCode(to email: String) async throws {
        try await ensurePrivy().email.sendCode(to: email.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func verifyEmailCode(_ code: String, email: String) async throws -> SignedInWalletSession {
        let user = try await ensurePrivy().email.loginWithCode(
            code.trimmingCharacters(in: .whitespacesAndNewlines),
            sentTo: email.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        activeUser = user
        let client = try await ensureCDPClient()
        try await ensureCDPAuthenticated(client: client)
        return makeSessionSnapshot(privyUser: user, cdpUser: cdpUser)
    }

    public func sendSMSCode(to phoneE164: String) async throws {
        try await ensurePrivy().sms.sendCode(to: phoneE164.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func verifySMSCode(_ code: String, phoneE164: String) async throws -> SignedInWalletSession {
        let user = try await ensurePrivy().sms.loginWithCode(
            code.trimmingCharacters(in: .whitespacesAndNewlines),
            sentTo: phoneE164.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        activeUser = user
        let client = try await ensureCDPClient()
        try await ensureCDPAuthenticated(client: client)
        return makeSessionSnapshot(privyUser: user, cdpUser: cdpUser)
    }

    // MARK: - Sign in with Apple & Passkey (Privy + ASAuthorization)

    /// Authenticates via Sign in with Apple through Privy OAuth and opens the user's Base Smart Account.
    public func signInWithApple(appURLScheme: String = "regentsmobile") async throws -> SignedInWalletSession {
        let user = try await ensurePrivy().oAuth.login(with: .apple, appUrlScheme: appURLScheme)
        activeUser = user
        let client = try await ensureCDPClient()
        try await ensureCDPAuthenticated(client: client)
        return makeSessionSnapshot(privyUser: user, cdpUser: cdpUser)
    }

    /// Authenticates with an iCloud Keychain / Face ID Passkey via Privy + ASAuthorization.
    /// When `createIfNeeded` is true and no existing credential is found, creates a new passkey cleanly.
    public func signInWithPasskey(
        relyingParty: String = "regents.sh",
        createIfNeeded: Bool = true,
        displayName: String? = nil
    ) async throws -> SignedInWalletSession {
        let privy = await ensurePrivy()
        let user: any PrivyUser
        do {
            user = try await privy.passkey.login(relyingParty: relyingParty)
        } catch {
            guard createIfNeeded, isNoPasskeyCredentialsError(error) else {
                throw error
            }
            user = try await privy.passkey.signup(relyingParty: relyingParty, displayName: displayName)
        }
        activeUser = user
        let client = try await ensureCDPClient()
        try await ensureCDPAuthenticated(client: client)
        return makeSessionSnapshot(privyUser: user, cdpUser: cdpUser)
    }

    private func isNoPasskeyCredentialsError(_ error: any Error) -> Bool {
        let description = String(describing: error).lowercased()
        return description.contains("passkeynocredentials") || description.contains("no credentials")
    }

    public func signOut() async {
        if let user = activeUser {
            await user.logout()
        }
        if let client = cdpClient {
            try? await client.signOut()
        }
        activeUser = nil
        cdpUser = nil
    }

    // MARK: - Tokens & API Client

    public func privyAccessToken() async throws -> String? {
        let user: any PrivyUser
        if let existing = activeUser {
            user = existing
        } else if let fetched = await ensurePrivy().getUser() {
            activeUser = fetched
            user = fetched
        } else {
            return nil
        }
        return try await user.getAccessToken()
    }

    public func writingOrderTokens(for userID: String) async throws -> (access: String, identity: String) {
        if let user = activeUser, user.id == userID {
            let access = try await user.getAccessToken()
            if activeUser?.id == userID, let identity = user.identityToken {
                return (access, identity)
            }
        }
        throw RegentsAPIError.unauthenticated
    }

    public func cdpAccessToken() async throws -> String {
        let client = try await ensureCDPClient()
        guard let token = try await client.getAccessToken(), !token.isEmpty else {
            throw RegentsWalletError.walletAccessTokenUnavailable
        }
        return token
    }

    public nonisolated func makeAPIClient() -> RegentsAPIClient {
        RegentsAPIClient(baseURL: config.apiBaseURL) { [self] in
            try await self.privyAccessToken()
        }
    }

    public func currentSession() -> SignedInWalletSession? {
        guard let user = activeUser else { return nil }
        return makeSessionSnapshot(privyUser: user, cdpUser: cdpUser)
    }

    // MARK: - Base USDC Transfers (Gasless CDP Smart Account)

    public func sendBaseUSDC(
        to recipient: EVMAddress,
        amount: BaseUSDC,
        idempotencyKey: String = UUID().uuidString
    ) async throws -> TransferExecutionResult {
        let client = try await ensureCDPClient()
        guard let smartAccount = smartAccountAddress() else {
            throw RegentsWalletError.walletNotReady
        }

        let op = try await client.sendEvmSmartAccountUsdc(
            SendEvmSmartAccountUsdcOptions(
                evmSmartAccount: smartAccount.rawValue,
                to: recipient.rawValue,
                amount: amount.decimalString,
                network: .base,
                useCdpPaymaster: true,
                idempotencyKey: idempotencyKey
            )
        )
        return try await awaitUserOperation(
            client: client,
            userOpHash: op.userOperationHash,
            smartAccount: smartAccount
        )
    }

    /// Returns the operation reference immediately so the app can recover after interruption.
    public func submitRampTransfer(_ receipt: RampTransaction) async throws -> String {
        let client = try await ensureCDPClient()
        guard let account = smartAccountAddress(), let transfer = receipt.transferForSigning(wallet: account, now: .now),
              let amount = BaseUSDC.parse(transfer.amount) else { throw RegentsWalletError.invalidPreparedAction }
        do {
            let operation = try await client.sendEvmSmartAccountUsdc(
                SendEvmSmartAccountUsdcOptions(evmSmartAccount: account.rawValue, to: transfer.address.rawValue,
                                               amount: amount.decimalString, network: .base, useCdpPaymaster: true,
                                               idempotencyKey: receipt.id.uuidString.lowercased())
            )
            return operation.userOperationHash
        } catch CDPCoreError.mfa(.cancelled, _) {
            throw RegentsWalletError.signatureDeclined
        }
    }

    public func rampOperation(hash: String, wallet: EVMAddress) async throws -> TransferExecutionResult {
        let client = try await ensureCDPClient()
        guard smartAccountAddress()?.lowercased == wallet.lowercased else { throw RegentsWalletError.invalidPreparedAction }
        let operation = try await client.getUserOperation(
            GetUserOperationOptions(userOperationHash: hash, evmSmartAccount: wallet.rawValue, network: .base)
        )
        return TransferExecutionResult(userOperationHash: hash, transactionHash: operation.transactionHash,
                                       status: operation.status.rawValue)
    }

    /// Executes a server-prepared payment-request USDC transfer after strictly verifying
    /// Base mainnet chain ID, USDC contract, and expected signer match our smart account.
    public func executePreparedPaymentRequest(
        _ prepared: PreparedUsdcTransfer,
        idempotencyKey: String = UUID().uuidString
    ) async throws -> TransferExecutionResult {
        let client = try await ensureCDPClient()
        guard let smartAccount = smartAccountAddress() else {
            throw RegentsWalletError.walletNotReady
        }
        guard prepared.validate(forSignedInWallet: smartAccount) else {
            throw RegentsWalletError.invalidPreparedAction
        }

        let call = EvmCall(to: prepared.to, value: prepared.value, data: prepared.data)
        let op = try await client.sendUserOperation(
            SendUserOperationOptions(
                evmSmartAccount: smartAccount.rawValue,
                network: .base,
                calls: [call],
                useCdpPaymaster: true,
                idempotencyKey: idempotencyKey
            )
        )
        return try await awaitUserOperation(
            client: client,
            userOpHash: op.userOperationHash,
            smartAccount: smartAccount
        )
    }

    // MARK: - Venice x402 Base Signer Bridge (Uses CDP EOA Owner Account)

    /// Returns a `VeniceWalletSigner` backed by the user's CDP embedded EOA account
    /// so Venice `SIGN-IN-WITH-X` and EIP-3009 Base USDC top-ups sign natively in hardware/CDP.
    public func makeVeniceWalletSigner() throws -> VeniceWalletSigner {
        guard let eoa = ownerEOAAddress() else {
            throw RegentsWalletError.walletNotReady
        }
        return VeniceWalletSigner(
            address: eoa,
            signPersonalMessage: { [self] message in
                try await self.signEvmMessage(address: eoa, message: message)
            },
            signTypedData: { [self] typedDataJSON in
                try await self.signEvmTypedData(address: eoa, typedDataJSON: typedDataJSON)
            }
        )
    }

    private func signEvmMessage(address: EVMAddress, message: String) async throws -> String {
        let client = try await ensureCDPClient()
        let result = try await client.signEvmMessage(
            SignEvmMessageOptions(evmAccount: address.rawValue, message: message)
        )
        return result.signature
    }

    private func signEvmTypedData(address: EVMAddress, typedDataJSON: Data) async throws -> String {
        let client = try await ensureCDPClient()
        let typedData = try JSONDecoder().decode(EIP712TypedData.self, from: typedDataJSON)
        let result = try await client.signEvmTypedData(
            SignEvmTypedDataOptions(evmAccount: address.rawValue, typedData: typedData)
        )
        return result.signature
    }

    // MARK: - Internal CDP Lifecycle

    private func ensureCDPClient() async throws -> WalletsClient {
        if let existing = cdpClient {
            return existing
        }
        let apiClient = makeAPIClient()
        let cdpConfig = CDPCoreConfig(
            projectId: config.cdpProjectID,
            customAuth: CustomAuth {
                try await apiClient.createCDPToken()
            },
            useMock: false,
            debugging: false,
            basePath: "https://api.cdp.coinbase.com/platform",
            ethereum: EthereumConfig(createOnLogin: .smart, enableSpendPermissions: false),
            solana: nil,
            callbackURLScheme: "regentsmobile"
        )
        let client = try WalletsClient(config: cdpConfig)
        await client.start()
        cdpClient = client
        cdpUser = await client.getCurrentUser()
        return client
    }

    private func ensureCDPAuthenticated(client: WalletsClient) async throws {
        if await client.isSignedIn(), let existing = await client.getCurrentUser() {
            cdpUser = existing
            return
        }
        _ = try await client.authenticateWithJWT()
        cdpUser = await client.getCurrentUser()
        walletLogger.info("CDP Base smart account authenticated")
    }

    private func awaitUserOperation(
        client: WalletsClient,
        userOpHash: String,
        smartAccount: EVMAddress
    ) async throws -> TransferExecutionResult {
        for _ in 0..<30 {
            let status = try await client.getUserOperation(
                GetUserOperationOptions(
                    userOperationHash: userOpHash,
                    evmSmartAccount: smartAccount.rawValue,
                    network: .base
                )
            )
            switch status.status {
            case .complete:
                return TransferExecutionResult(
                    userOperationHash: userOpHash,
                    transactionHash: status.transactionHash,
                    status: status.status.rawValue
                )
            case .failed, .dropped:
                throw RegentsWalletError.userOperationFailed(status.status.rawValue)
            case .pending, .signed, .broadcast:
                try await Task.sleep(for: .seconds(1))
            @unknown default:
                try await Task.sleep(for: .seconds(1))
            }
        }
        return TransferExecutionResult(
            userOperationHash: userOpHash,
            transactionHash: nil,
            status: "pending"
        )
    }

    private func smartAccountAddress() -> EVMAddress? {
        cdpUser?.evmSmartAccountObjects?.first.flatMap { EVMAddress($0.address) }
    }

    private func ownerEOAAddress() -> EVMAddress? {
        cdpUser?.evmAccountObjects?.first.flatMap { EVMAddress($0.address) }
    }

    private func makeSessionSnapshot(privyUser: any PrivyUser, cdpUser: CDPCore.User?) -> SignedInWalletSession {
        var email: String?
        var phone: String?
        for account in privyUser.linkedAccounts {
            switch account {
            case .email(let value): email = value.email
            case .apple(let value): if email == nil { email = value.email }
            case .phone(let value): phone = value.phoneNumber
            default: break
            }
        }
        return SignedInWalletSession(
            privyUserID: privyUser.id,
            linkedEmail: email,
            linkedPhone: phone,
            smartAccountAddress: cdpUser?.evmSmartAccountObjects?.first.flatMap { EVMAddress($0.address) },
            ownerEOAAddress: cdpUser?.evmAccountObjects?.first.flatMap { EVMAddress($0.address) }
        )
    }
}
