import CryptoKit
@preconcurrency import DeviceCheck
import Foundation
import RegentsCore
import RegentsPrivateCloud
import UIKit

@MainActor
enum CoinbaseAppCheckout {
    private struct Registration: Codable {
        let project: String
        let keyID: String
    }

    enum Installation {
        case current, legacy, unavailable

        @MainActor static func detect() -> Self {
            guard DCAppAttestService.shared.isSupported else { return .unavailable }
            if UIApplication.shared.canOpenURL(URL(string: "com.coinbase.cdp.onramp.v2://")!) { return .current }
            if UIApplication.shared.canOpenURL(URL(string: "com.coinbase.cdp.onramp://")!) { return .legacy }
            return .unavailable
        }

        func supports(_ receipt: RampTransaction) -> Bool {
            guard receipt.direction == .buy, receipt.method == .coinbase else { return false }
            // Only the newer app accepts both the selected funding method and an exact crypto amount.
            guard self == .current, let method = receipt.paymentMethod else { return false }
            return ["CARD", "DEBIT_CARD", "ACH", "ACH_BANK_ACCOUNT", "APPLE_PAY", "GOOGLE_PAY", "FIAT_WALLET"].contains(method)
        }
    }

    private static var registrationTasks: [String: Task<String, any Error>] = [:]

    static func purchaseURL(receipt: UUID, project: String, api: RegentsAPIClient) async throws -> URL {
        var canRenewKey = true
        var canRenewChallenge = true
        while true {
            var attemptedKey: String?
            do {
                let key = try await registeredKey(receipt: receipt, project: project, api: api)
                attemptedKey = key
                let challenge = try await api.coinbaseAppPurchaseChallenge(for: receipt, keyID: key)
                let hash = try challengeHash(challenge)
                let assertion = try await DCAppAttestService.shared.generateAssertion(key, clientDataHash: hash)
                return try await api.coinbaseAppSession(for: receipt, challenge: challenge, keyID: key, assertion: assertion)
            } catch {
                if canRenewKey && isInvalidKey(error) {
                    canRenewKey = false
                    deleteCachedRegistrationIfMatching(keyID: attemptedKey, project: project)
                    continue
                }
                if case RegentsAPIError.http(_, "AppAttestChallengeExpired", _) = error, canRenewChallenge {
                    canRenewChallenge = false
                    continue
                }
                throw error
            }
        }
    }

    private static func deleteCachedRegistrationIfMatching(keyID: String?, project: String) {
        guard let data = PrivateCloudKeychain.loadData(for: .coinbaseAppRegistration),
              let cached = try? RegentsJSON.decode(Registration.self, from: data),
              cached.project == project else { return }
        if keyID == nil || cached.keyID == keyID {
            PrivateCloudKeychain.delete(.coinbaseAppRegistration)
        }
    }

    private static func registeredKey(receipt: UUID, project: String, api: RegentsAPIClient) async throws -> String {
        if let data = PrivateCloudKeychain.loadData(for: .coinbaseAppRegistration),
           let cached = try? RegentsJSON.decode(Registration.self, from: data), cached.project == project {
            return cached.keyID
        }
        if let existingTask = registrationTasks[project] {
            return try await existingTask.value
        }
        let task = Task<String, any Error> {
            let challenge = try await api.coinbaseAppAttestationChallenge(for: receipt)
            let hash = try challengeHash(challenge)
            let service = DCAppAttestService.shared
            let key = try await service.generateKey()
            let attestation = try await service.attestKey(key, clientDataHash: hash)
            let registered = try await api.registerCoinbaseAppKey(for: receipt, challenge: challenge, keyID: key, attestation: attestation)
            guard registered == key else { throw RegentsAPIError.decoding("Coinbase could not confirm this device") }
            let data = try RegentsJSON.encode(Registration(project: project, keyID: registered))
            PrivateCloudKeychain.saveData(data, for: .coinbaseAppRegistration)
            return key
        }
        registrationTasks[project] = task
        defer { registrationTasks.removeValue(forKey: project) }
        return try await task.value
    }

    private static func challengeHash(_ challenge: String) throws -> Data {
        let base64 = challenge.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: base64 + padding), !bytes.isEmpty else {
            throw RegentsAPIError.decoding("Coinbase returned an invalid device challenge")
        }
        return Data(SHA256.hash(data: bytes))
    }

    private static func isInvalidKey(_ error: any Error) -> Bool {
        if case RegentsAPIError.http(_, "AppAttestKeyInvalid", _) = error { return true }
        let apple = error as NSError
        return apple.domain == DCError.errorDomain && apple.code == DCError.invalidKey.rawValue
    }
}
