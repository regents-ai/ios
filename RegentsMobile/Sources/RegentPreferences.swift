import Foundation
import Observation
import RegentsCore
import RegentsPrivateCloud

enum RegentAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case paper = "paper"
    case obsidian = "obsidian"
    case system = "system"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .paper: "Yukon Paper"
        case .obsidian: "Obsidian"
        case .system: "System"
        }
    }

    var summary: String {
        switch self {
        case .paper: "Warm stone paper canvas with matte mineral cards."
        case .obsidian: "Dark carbon canvas with matte mineral cards."
        case .system: "Matches your iPhone light or dark appearance."
        }
    }
}

private actor PrivateCloudKeychainWriter {
    static let shared = PrivateCloudKeychainWriter()
    private var latestSeqByKey: [String: UInt64] = [:]

    func write(_ value: String, key: PrivateCloudKeychain.SecretKey, seq: UInt64) {
        let keyID = key.rawValue
        guard seq >= (latestSeqByKey[keyID] ?? 0) else { return }
        latestSeqByKey[keyID] = seq
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            PrivateCloudKeychain.delete(key)
        } else {
            PrivateCloudKeychain.saveString(trimmed, for: key)
        }
    }
}

@MainActor
@Observable
final class RegentPreferences {
    let allowsLiveActions: Bool
    @ObservationIgnored private var isHydratingKeychain = false
    @ObservationIgnored private var keychainWriteSeq: UInt64 = 0
    @ObservationIgnored var onHideBalancesChanged: (() -> Void)?
    @ObservationIgnored var onAppLockDisabled: (() -> Void)?
    @ObservationIgnored var onAllowedConnectionsChanged: ((AllowedConnectionsPolicy) -> Void)?
    @ObservationIgnored var onSyncPrivacyFromPreferences: (() -> Void)?

    var hideBalances: Bool { didSet { save("regents.privacy.hideBalances", hideBalances); onHideBalancesChanged?(); onSyncPrivacyFromPreferences?() } }
    var requireBiometricForSigning: Bool { didSet { save("regents.security.requireBiometricForSigning", requireBiometricForSigning) } }
    var requireBiometricAppLock: Bool { didSet { save("regents.security.requireBiometricAppLock", requireBiometricAppLock); if !requireBiometricAppLock { onAppLockDisabled?() } } }
    var allowedConnections: AllowedConnectionsPolicy { didSet { save("regents.security.allowedConnections", allowedConnections.rawValue); onAllowedConnectionsChanged?(allowedConnections); onSyncPrivacyFromPreferences?() } }
    var privacyShieldPolicy: PrivacyShieldPolicy {
        didSet { save("regents.shield.blockSecrets", privacyShieldPolicy.blockSecrets); save("regents.shield.maskEntities", privacyShieldPolicy.maskEntities) }
    }
    var privateTermsText: String {
        didSet { privacyShieldPolicy.privateTerms = PrivacyShieldPolicy.parsePrivateTerms(privateTermsText); save("regents.shield.privateTerms", privateTermsText) }
    }
    var reviewBeforeCloudSend: Bool { didSet { save("regents.cloud.reviewBeforeSend", reviewBeforeCloudSend) } }
    var useVeniceWalletX402: Bool { didSet { save("regents.venice.useX402", useVeniceWalletX402) } }
    var chatHistoryID: String? { didSet { save("regents.chat.historyID", chatHistoryID) } }
    var lastRampSubdivision: String { didSet { save("regents.ramp.lastSubdivision", lastRampSubdivision) } }
    var hasCompletedExpressFunding: Bool { didSet { save("regents.funding.hasCompletedExpress", hasCompletedExpressFunding) } }
    var dismissedTrioSetupGuide: Bool { didSet { save("regents.onboarding.dismissedTrioGuide", dismissedTrioSetupGuide) } }
    var appearanceMode: RegentAppearanceMode { didSet { save("regents.ui.appearanceMode", appearanceMode.rawValue) } }
    var veniceAPIKey: String { didSet { saveKeychain(veniceAPIKey, key: .veniceAPIKey) } }
    var boundlessGatewayURL: String { didSet { saveKeychain(boundlessGatewayURL, key: .boundlessGatewayURL) } }
    var boundlessGatewayKey: String { didSet { saveKeychain(boundlessGatewayKey, key: .boundlessGatewayKey) } }

    init(isPreview: Bool) {
        allowsLiveActions = !isPreview
        let d = isPreview ? nil : UserDefaults.standard, terms = d?.string(forKey: "regents.shield.privateTerms") ?? ""
        hideBalances = d?.bool(forKey: "regents.privacy.hideBalances") ?? false
        requireBiometricForSigning = d?.object(forKey: "regents.security.requireBiometricForSigning") as? Bool ?? true
        requireBiometricAppLock = d?.bool(forKey: "regents.security.requireBiometricAppLock") ?? false
        allowedConnections = d?.string(forKey: "regents.security.allowedConnections").flatMap(AllowedConnectionsPolicy.init(rawValue:)) ?? .cloudAllowed
        privateTermsText = terms
        privacyShieldPolicy = PrivacyShieldPolicy(blockSecrets: d?.object(forKey: "regents.shield.blockSecrets") as? Bool ?? true,
            maskEntities: d?.object(forKey: "regents.shield.maskEntities") as? Bool ?? true, privateTerms: PrivacyShieldPolicy.parsePrivateTerms(terms))
        reviewBeforeCloudSend = d?.object(forKey: "regents.cloud.reviewBeforeSend") as? Bool ?? true
        useVeniceWalletX402 = d?.object(forKey: "regents.venice.useX402") as? Bool ?? true
        chatHistoryID = d?.string(forKey: "regents.chat.historyID")
        lastRampSubdivision = d?.string(forKey: "regents.ramp.lastSubdivision") ?? ""
        hasCompletedExpressFunding = d?.bool(forKey: "regents.funding.hasCompletedExpress") ?? false
        dismissedTrioSetupGuide = d?.bool(forKey: "regents.onboarding.dismissedTrioGuide") ?? false
        appearanceMode = d?.string(forKey: "regents.ui.appearanceMode").flatMap(RegentAppearanceMode.init(rawValue:)) ?? .paper
        veniceAPIKey = ""; boundlessGatewayURL = ""; boundlessGatewayKey = ""
    }

    func applyHydratedKeychain(veniceAPIKey: String, boundlessGatewayURL: String, boundlessGatewayKey: String) {
        isHydratingKeychain = true
        if self.veniceAPIKey.isEmpty { self.veniceAPIKey = veniceAPIKey }
        if self.boundlessGatewayURL.isEmpty { self.boundlessGatewayURL = boundlessGatewayURL }
        if self.boundlessGatewayKey.isEmpty { self.boundlessGatewayKey = boundlessGatewayKey }
        isHydratingKeychain = false
    }

    private func save<T>(_ key: String, _ value: T?) {
        guard allowsLiveActions else { return }
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func saveKeychain(_ value: String, key: PrivateCloudKeychain.SecretKey) {
        guard allowsLiveActions, !isHydratingKeychain else { return }
        keychainWriteSeq &+= 1
        let seq = keychainWriteSeq
        Task(priority: .utility) { await PrivateCloudKeychainWriter.shared.write(value, key: key, seq: seq) }
    }
}
