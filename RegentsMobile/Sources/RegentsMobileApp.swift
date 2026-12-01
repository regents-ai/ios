import RegentsInkling
import SwiftUI
import UIKit
import UserNotifications

#if DEBUG
enum UIPreviewMode: String {
    case chatEmpty = "chat-empty"
    case chatPopulated = "chat-populated"
    case wallet, agents, requests, inspector, settings, signin
    case controlDeck = "control-deck"
    case modelPicker = "model-picker"

    static let current: Self? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-ui-preview"),
              arguments.indices.contains(flag + 1) else { return nil }
        return Self(rawValue: arguments[flag + 1])
    }()
}
#endif

@main
struct RegentsMobileApp: App {
    @UIApplicationDelegateAdaptor(RegentsAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @AppStorage("regents.appearance") private var appearanceRaw = RegentAppearance.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    private var appearance: RegentAppearance {
        #if DEBUG
        if model.previewMode != nil { return model.previewAppearance }
        #endif
        return RegentAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(model: model)
                .preferredColorScheme(appearance.colorScheme)
                .tint(Color.regentAccent)
                .task {
                    guard model.allowsLiveActions else { return }
                    appDelegate.attach(model: model)
                    await model.bootstrap()
                }
                .onOpenURL { url in
                    guard model.allowsLiveActions else { return }
                    model.handleDeepLink(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    Task { await model.handleMemoryWarning() }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    guard model.allowsLiveActions else { return }
                    switch newPhase {
                    case .background:
                        Task { await model.handleBackgroundTransition() }
                    case .active:
                        Task {
                            _ = await model.modelManager.refreshLocalState()
                            if model.isSignedIn {
                                await model.refreshAllRegentsData()
                            }
                        }
                    default:
                        break
                    }
                }
        }
    }
}

struct RootTabView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TabView(selection: $model.selectedTab) {
            Tab("Chat", systemImage: "bubble.left.and.text.bubble.right", value: AppTab.chat) {
                ChatTabView(model: model)
            }

            Tab("Wallet", systemImage: "creditcard", value: AppTab.wallet) {
                WalletTabView(model: model)
            }

            Tab("Agents", systemImage: "cpu", value: AppTab.agents) {
                AgentsTabView(model: model)
            }

            Tab("Requests", systemImage: "bell.badge", value: AppTab.requests) {
                RequestsTabView(model: model)
            }
            .badge(model.waitingPaymentRequestCount)
        }
        .sheet(isPresented: $model.showingSignInSheet) {
            SignInView(model: model)
        }
        .sheet(isPresented: $model.showingSettingsSheet) {
            SettingsView(model: model)
        }
        .alert("Notice", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .top) {
            ZStack {
                if let toast = model.statusMessage {
                    StatusBannerView(message: toast) {
                        model.statusMessage = nil
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, 16)
                    .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(3.2))
                        if !Task.isCancelled, model.statusMessage == toast {
                            model.statusMessage = nil
                        }
                    }
                }
            }
            .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: model.statusMessage)
        }
    }
}

private struct StatusBannerView: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.regentSuccess)
            Text(message)
                .font(.regentMedium(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, RegentSpacing.md)
        .padding(.trailing, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.regentBorder, lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Native APNs & Background URLSession Delegate

@MainActor
final class RegentsAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private weak var appModel: AppModel?
    private var backgroundHandlers: [String: () -> Void] = [:]

    func attach(model: AppModel) {
        self.appModel = model
        configureNotifications()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        appModel?.registerDeviceToken(deviceToken)
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard let model = appModel else {
            completionHandler()
            return
        }
        backgroundHandlers[identifier] = completionHandler
        Task { [weak self] in
            await model.modelManager.registerBackgroundEventsCompletionHandler(
                identifier: identifier,
                completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.backgroundHandlers.removeValue(forKey: identifier)?()
                    }
                }
            )
        }
    }

    private func configureNotifications() {
        let payAction = UNNotificationAction(
            identifier: "PAY_REQUEST",
            title: "Review & Pay",
            options: [.foreground, .authenticationRequired]
        )
        let declineAction = UNNotificationAction(
            identifier: "DECLINE_REQUEST",
            title: "Decline",
            options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: "payment_request",
            actions: [payAction, declineAction],
            intentIdentifiers: [],
            options: []
        )
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([category])
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .badge, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let requestID = userInfo["requestId"] as? String ?? userInfo["request_id"] as? String
        let actionID = response.actionIdentifier
        await MainActor.run {
            guard let model = self.appModel, let requestID else { return }
            Task {
                await model.handleNotificationRoute(
                    requestID: requestID,
                    declineImmediately: actionID == "DECLINE_REQUEST"
                )
            }
        }
    }
}
