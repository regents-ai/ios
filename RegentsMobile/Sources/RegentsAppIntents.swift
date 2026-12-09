import AppIntents
import Foundation
import RegentsCore

// MARK: - Main-Actor Bridge for Siri, Spotlight, Shortcuts & iPhone Action Button

enum RegentsAppRoute: Sendable {
    case newPrivateChat
    case wallet
    case requests
    case pairedScreenshots
}

@MainActor
final class RegentsAppRouteRelay {
    static let shared = RegentsAppRouteRelay()

    private weak var model: AppModel?
    private var pendingRoute: RegentsAppRoute?

    private init() {}

    func attach(model: AppModel) {
        self.model = model
        flushIfUnlocked()
    }

    func flushIfUnlocked() {
        guard let model, !model.isAppLocked, let pending = pendingRoute else { return }
        pendingRoute = nil
        apply(pending, on: model)
    }

    func dispatch(_ route: RegentsAppRoute) {
        if let model, !model.isAppLocked {
            apply(route, on: model)
        } else {
            pendingRoute = route
        }
    }

    func walletSummaryDialog() -> String {
        guard let model else {
            return "Open Regents to view your Base Wallet balance."
        }
        if model.isAppLocked {
            return "Unlock Regents to view your Base Wallet balance."
        }
        guard model.wallet.isSignedIn else {
            return "You are not signed in to Regents Wallet yet."
        }
        if model.preferences.hideBalances || model.universalPrivacy.maskWidgets || model.universalPrivacy.isPrivacyModeEnabled {
            return "Balance privacy mode is enabled in Regents."
        }
        let smart = model.wallet.primaryHoldings?.usdcBalance ?? "0.00"
        let prefix = model.networkMonitor.posture.isOnline ? "Your Base Smart Account holds" : "Offline cached balance: your Base Smart Account last held"
        if let total = model.wallet.totalEcosystemUSDC(agents: model.agentsStore.agents) {
            return "\(prefix) $\(smart) USDC, with \(total.formattedUSD) USDC across your wallet and paired agents."
        }
        return "\(prefix) $\(smart) USDC."
    }

    func pendingRequestsDialog() -> String {
        guard let model else {
            return "Opening payment requests in Regents."
        }
        if model.isAppLocked {
            return "Unlock Regents to review agent payment requests."
        }
        guard model.wallet.isSignedIn else {
            return "Sign in to Regents first to review agent payment requests."
        }
        let count = model.wallet.waitingPaymentRequestCount
        if count == 0 {
            return "You have no agent payment requests waiting for your signature."
        }
        return count == 1
            ? "You have 1 agent payment request waiting for your signature."
            : "You have \(count) agent payment requests waiting for your signature."
    }

    /// Reuse an existing thread for the "Ask Regents" private on-device shortcut
    /// ONLY when it is both empty and already configured for on-device Inkling.
    /// An empty cloud thread (e.g. Venice or Boundless) must never be reused, so
    /// invoking Ask Regents opens a fresh local Inkling thread while preserving
    /// any cloud thread and its draft.
    static func canReuseActiveThreadForPrivateChat(_ activeThread: ChatThread?) -> Bool {
        guard let active = activeThread, active.messages.isEmpty else {
            return false
        }
        if case .onDeviceInkling = active.route {
            return true
        }
        return false
    }

    private func apply(_ route: RegentsAppRoute, on model: AppModel) {
        model.router.handleRoute(route, chat: model.chat, wallet: model.wallet)
    }
}

// MARK: - App Intents

struct AskRegentsIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Regents"
    static let description = IntentDescription("Opens Regents directly into a private on-device Inkling 2 Mini chat.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RegentsAppRouteRelay.shared.dispatch(.newPrivateChat)
        return .result()
    }
}

struct CheckWalletBalanceIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Regents Wallet Balance"
    static let description = IntentDescription("Opens your Base Smart Account wallet and summarizes available USDC.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        RegentsAppRouteRelay.shared.dispatch(.wallet)
        let message = RegentsAppRouteRelay.shared.walletSummaryDialog()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct ReviewPaymentRequestsIntent: AppIntent {
    static let title: LocalizedStringResource = "Review Agent Payment Requests"
    static let description = IntentDescription("Opens Regents Requests to review pending Base USDC payment requests from paired agents.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        RegentsAppRouteRelay.shared.dispatch(.requests)
        let message = RegentsAppRouteRelay.shared.pendingRequestsDialog()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct SearchPairedScreenshotsIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Paired Screenshots"
    static let description = IntentDescription("Opens paired Cloak desktop screenshot search in Regents Agents.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RegentsAppRouteRelay.shared.dispatch(.pairedScreenshots)
        return .result()
    }
}

// MARK: - Siri & Action Button Shortcuts Provider

struct RegentsAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskRegentsIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Start a private chat in \(.applicationName)",
                "Open local chat in \(.applicationName)",
            ],
            shortTitle: "Ask Regents",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
        AppShortcut(
            intent: CheckWalletBalanceIntent(),
            phrases: [
                "Check my \(.applicationName) balance",
                "Show my \(.applicationName) wallet",
            ],
            shortTitle: "Wallet Balance",
            systemImageName: "creditcard"
        )
        AppShortcut(
            intent: ReviewPaymentRequestsIntent(),
            phrases: [
                "Review payment requests in \(.applicationName)",
                "Check agent requests in \(.applicationName)",
            ],
            shortTitle: "Payment Requests",
            systemImageName: "bell.badge"
        )
        AppShortcut(
            intent: SearchPairedScreenshotsIntent(),
            phrases: [
                "Find paired screenshots in \(.applicationName)",
                "Search Cloak screenshots with \(.applicationName)",
            ],
            shortTitle: "Find Paired Screenshots",
            systemImageName: "photo.on.rectangle.angled"
        )
    }
}
