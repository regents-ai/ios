import QuartzCore
import RegentsCore
import RegentsInkling
import SwiftUI
import UIKit
import UserNotifications

#if DEBUG
enum UIPreviewMode: String {
    case chatEmpty = "chat-empty"
    case chatPopulated = "chat-populated"
    case wallet, agents, requests, inspector, settings, signin
    case requestDetail = "request-detail"
    case controlDeck = "control-deck"
    case extensionsShowcase = "extensions-showcase"
    case commandPalette = "command-palette"
    case appLock = "app-lock"
    case modelPicker = "model-picker"
    case writingTraining = "writing-training"
    case writingTrainingOutsideUS = "writing-training-outside-us"
    case v3UniversalQR = "v3-universal-qr"
    case v3ExpressFunding = "v3-express-funding"
    case v3Shortfall = "v3-shortfall"
    case v3SpendPolicy = "v3-spend-policy"
    case v3UnifiedActivity = "v3-unified-activity"
    case v3QRSignIn = "v3-qr-signin"
    case v3CloakApproval = "v3-cloak-approval"
    case v3VaultGuardian = "v3-vault-guardian"

    static let current: Self? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-ui-preview"),
              arguments.indices.contains(flag + 1) else { return nil }
        return Self(rawValue: arguments[flag + 1])
    }()
}

/// Sheet bindings can be consumed before UIKit attaches the first tab to its window.
private struct PreviewPresentationHost: UIViewControllerRepresentable {
    let onAppear: () -> Void

    final class Controller: UIViewController {
        var onFirstAppearance: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onFirstAppearance?()
            onFirstAppearance = nil
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onFirstAppearance = onAppear
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}
}
#endif

@main
struct RegentsMobileApp: App {
    @UIApplicationDelegateAdaptor(RegentsAppDelegate.self) private var appDelegate
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Inline titles sit between two buttons; the medium wide face at 14 fits every title in the app.
        guard let title = UIFont(name: "Archivo-ExpandedMedium", size: 14 * 1.05) else {
            preconditionFailure("Archivo-ExpandedMedium is missing from the app bundle")
        }
        UINavigationBar.appearance().titleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: title),
            .foregroundColor: UIColor(Color.regentChrome),
        ]
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(model: model)
                .environment(appDelegate.memoryTerminations)
                .preferredColorScheme(.dark)
                // System chrome inherits white; switches, sliders, progress and checks set the key colour.
                .tint(Color.regentChrome)
                .task {
                    guard model.allowsLiveActions else { return }
                    // Wait for the first rendered frame commit before booting Privy/CDP SDKs.
                    await FirstFrameCommitGate.waitForNextFrame()
                    appDelegate.attach(model: model)
                    RegentsAppRouteRelay.shared.attach(model: model)
                    model.networkMonitor.startIfNeeded()
                    model.refreshHomeScreenQuickActions()
                    await model.bootstrap()
                    await model.ingestSharedInbox()
                    model.liveActivityCoordinator.syncWidgetSnapshot(from: model)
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
                        model.evaluateAppLockOnForeground()
                        model.cloakCompanion.startLANDiscovery()
                        Task { await model.syncCloak() }
                        Task {
                            if model.cloakCompanion.isPairedAndConfirmed {
                                await model.cloakCompanion.refreshCompanionState()
                            }
                        }
                        Task { await model.ingestSharedInbox() }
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
                .overlay {
                    let showCurtain = model.isAppLocked
                        || (model.allowsLiveActions && scenePhase != .active && (model.hideBalances || model.requireBiometricAppLock || model.universalPrivacy.appSwitcherCurtain))
                    if showCurtain {
                        RegentPrivacyCurtainView(
                            isLocked: model.isAppLocked,
                            isAuthenticating: model.isAuthenticatingUnlock,
                            authError: model.appLockError,
                            onUnlock: {
                                Task { await model.unlockAppWithBiometrics() }
                            }
                        )
                        .transition(.opacity)
                    }
                }
                .animation(RegentMotion.fade, value: model.isAppLocked)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Private Chat") {
                    model.selectedTab = .chat
                    _ = model.createNewThread(route: .onDeviceInkling(effort: .medium))
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Quick Actions") {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        model.showingCommandPalette = true
                    }
                }
                .keyboardShortcut("k", modifiers: .command)
            }
            CommandMenu("Navigate") {
                Button("Chat") { model.selectedTab = .chat }.keyboardShortcut("1", modifiers: .command)
                Button("Base Wallet") { model.selectedTab = .wallet }.keyboardShortcut("2", modifiers: .command)
                Button("Agents") { model.selectedTab = .agents }.keyboardShortcut("3", modifiers: .command)
                Button("Requests") { model.selectedTab = .requests }.keyboardShortcut("4", modifiers: .command)
                Divider()
                Button(model.universalPrivacy.isPrivacyModeEnabled ? "Disable Privacy Mode" : "Enable Privacy Mode") {
                    model.universalPrivacy.isPrivacyModeEnabled.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Settings") {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        model.showingSettingsSheet = true
                    }
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

struct RootTabView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeChapter: RegentChapter {
        switch model.selectedTab {
        case .chat, .requests: .lilac
        case .wallet: .lime
        case .agents: .coral
        }
    }

    private enum RootModalSheet: Identifiable {
        case signIn
        case settings
        case commandPalette
        case universalQR
        case expressFunding
        case qrSignIn(RegentQRSignInChallenge)
        case cloakApproval(CloakRemoteApprovalRequest)
        case unifiedActivity
        case vaultGuardian
        #if DEBUG
        case previewShortfall(RegentFundingShortfallContext)
        case previewSpendPolicy(RegentSpendPolicy)
        case extensionsShowcase
        #endif

        var id: String {
            switch self {
            case .signIn: "signIn"
            case .settings: "settings"
            case .commandPalette: "commandPalette"
            case .universalQR: "universalQR"
            case .expressFunding: "expressFunding"
            case .qrSignIn(let c): "qrSignIn-\(c.id)"
            case .cloakApproval(let r): "cloakApproval-\(r.id.uuidString)"
            case .unifiedActivity: "unifiedActivity"
            case .vaultGuardian: "vaultGuardian"
            #if DEBUG
            case .previewShortfall(let ctx): "previewShortfall-\(ctx.id.uuidString)"
            case .previewSpendPolicy(let p): "previewSpendPolicy-\(p.id)"
            case .extensionsShowcase: "extensionsShowcase"
            #endif
            }
        }
    }

    private var activeRootSheet: Binding<RootModalSheet?> {
        Binding(
            get: {
                if let challenge = model.pendingQRSignInChallenge { return .qrSignIn(challenge) }
                if let approval = model.pendingCloakApproval { return .cloakApproval(approval) }
                if model.showingUniversalQRScanner { return .universalQR }
                if model.showingExpressFundingSheet { return .expressFunding }
                if model.showingUnifiedActivitySheet { return .unifiedActivity }
                if model.showingVaultGuardianSheet { return .vaultGuardian }
                if model.showingSignInSheet { return .signIn }
                if model.showingSettingsSheet { return .settings }
                if model.showingCommandPalette { return .commandPalette }
                #if DEBUG
                if let ctx = model.previewShortfallContext { return .previewShortfall(ctx) }
                if let policy = model.previewSpendPolicy { return .previewSpendPolicy(policy) }
                if model.showingExtensionsShowcase { return .extensionsShowcase }
                #endif
                return nil
            },
            set: { next in
                guard next == nil else { return }
                model.pendingQRSignInChallenge = nil
                model.pendingCloakApproval = nil
                model.showingUniversalQRScanner = false
                model.showingExpressFundingSheet = false
                model.showingUnifiedActivitySheet = false
                model.showingVaultGuardianSheet = false
                model.showingSignInSheet = false
                model.showingSettingsSheet = false
                model.showingCommandPalette = false
                #if DEBUG
                model.previewShortfallContext = nil
                model.previewSpendPolicy = nil
                model.showingExtensionsShowcase = false
                #endif
            }
        )
    }

    var body: some View {
        TabView(selection: $model.selectedTab) {
            Tab("Chat", systemImage: "bubble.left.and.text.bubble.right", value: AppTab.chat) {
                ChatTabView(model: model)
                    .environment(\.regentChapter, .lilac)
                    #if DEBUG
                    .background {
                        if model.previewMode != nil {
                            PreviewPresentationHost {
                                Task { @MainActor in
                                    await FirstFrameCommitGate.waitForNextFrame()
                                    model.presentInitialPreviewSheet()
                                }
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    #endif
            }

            Tab("Wallet", systemImage: "creditcard", value: AppTab.wallet) {
                WalletTabView(model: model)
                    .environment(\.regentChapter, .lime)
            }

            Tab("Agents", systemImage: "cpu", value: AppTab.agents) {
                AgentsTabView(model: model)
                    .environment(\.regentChapter, .coral)
            }

            Tab("Requests", systemImage: "bell.badge", value: AppTab.requests) {
                RequestsTabView(model: model)
                    .environment(\.regentChapter, .lilac)
            }
            .badge(model.waitingPaymentRequestCount)
        }
        .sheet(item: activeRootSheet) { sheet in
            switch sheet {
            case .signIn:
                SignInView(model: model)
                    .environment(\.regentChapter, activeChapter)
            case .settings:
                SettingsView(model: model)
                    .environment(\.regentChapter, activeChapter)
            case .commandPalette:
                RegentCommandPaletteSheet(model: model)
                    .environment(\.regentChapter, activeChapter)
            case .universalQR:
                RegentUniversalQRScannerSheet { qr in
                    model.handleScannedQR(qr)
                }
                .environment(\.regentChapter, activeChapter)
            case .expressFunding:
                ExpressFundingOnboardingSheet(model: model) {
                    model.showingExpressFundingSheet = false
                }
                .environment(\.regentChapter, .lime)
            case .qrSignIn(let challenge):
                QRSignInApprovalSheet(
                    challenge: challenge,
                    accountHandle: model.accountSummary?.formattedHandle,
                    requireBiometrics: model.requireBiometricForSigning,
                    onApprove: { verified in
                        try await model.approveQRSignIn(challenge: challenge, biometricVerified: verified)
                    },
                    onDeny: {
                        try await model.denyQRSignIn(challenge: challenge)
                    }
                )
                .environment(\.regentChapter, activeChapter)
            case .cloakApproval(let request):
                CloakRemoteApprovalSheet(request: request, transport: model.cloakCompanion)
                    .environment(\.regentChapter, activeChapter)
            case .unifiedActivity:
                NavigationStack {
                    UnifiedActivityView(
                        items: model.unifiedActivity.isEmpty
                            ? UnifiedActivityItem.mergeLocal(ramps: model.rampActivity, requests: model.paymentRequests)
                            : model.unifiedActivity,
                        isLoading: model.isLoadingUnifiedActivity,
                        hideBalances: model.hideBalances,
                        hasMore: model.unifiedActivityNextCursor != nil,
                        onRefresh: { await model.refreshUnifiedActivity(reset: true) },
                        onLoadMore: { await model.refreshUnifiedActivity(reset: false) }
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { model.showingUnifiedActivitySheet = false }
                        }
                    }
                }
                .environment(\.regentChapter, .lime)
                .regentSheet(detents: [.large])
            case .vaultGuardian:
                CloakVaultGuardianView(
                    transport: model.cloakCompanion,
                    requireBiometric: model.requireBiometricForSigning
                )
                .environment(\.regentChapter, activeChapter)
            #if DEBUG
            case .previewShortfall(let context):
                RegentFundingShortfallSheet(model: model, context: context) {
                    model.previewShortfallContext = nil
                }
                .environment(\.regentChapter, .lime)
            case .previewSpendPolicy(let policy):
                AgentSpendPolicySheet(policy: policy, hideBalances: model.hideBalances) { updated in
                    try await model.saveSpendPolicy(updated)
                }
                .environment(\.regentChapter, .coral)
            case .extensionsShowcase:
                ExtensionsShowcaseSheet()
                    .environment(\.regentChapter, .lilac)
            #endif
            }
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
                    StatusToast(message: toast) {
                        if model.statusMessage == toast { model.statusMessage = nil }
                    }
                    .id(toast)
                    .padding(.top, RegentSpacing.compact)
                    .padding(.horizontal, RegentSpacing.md)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity),
                                removal: .move(edge: .top).combined(with: .opacity)
                            )
                    )
                }
            }
            .animation(
                RegentMotion.animation(
                    model.statusMessage != nil ? RegentMotion.standard : RegentMotion.exit,
                    reduceMotion: reduceMotion
                ),
                value: model.statusMessage
            )
        }
    }
}

private struct StatusToast: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @GestureState(resetTransaction: Transaction(animation: RegentMotion.momentum))
    private var translation: CGFloat?

    let message: String
    let dismiss: () -> Void

    private var dampedTranslation: CGFloat {
        guard let raw = translation else { return 0 }
        // Rising friction when pulling downward past the top edge; 1:1 tracking when swiping up to dismiss.
        return raw > 0 ? raw * 0.22 : raw
    }

    var body: some View {
        HStack(spacing: RegentSpacing.sm) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.regentSuccess)
            Text(message)
                .font(.regentMedium(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentChrome)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, RegentSpacing.md)
        .padding(.trailing, RegentSpacing.xxs)
        .background(Color.regentScrim, in: Capsule())
        .offset(y: reduceMotion ? 0 : dampedTranslation)
        .simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .global)
                .updating($translation) { value, offset, transaction in
                    transaction.animation = nil
                    transaction.tracksVelocity = true
                    offset = value.translation.height
                }
                .onEnded { value in
                    if value.translation.height < -48 || value.predictedEndTranslation.height < -70 {
                        dismiss()
                    }
                }
        )
        .task(id: voiceOver || translation != nil) {
            guard !voiceOver, translation == nil else { return }
            do { try await Task.sleep(for: .seconds(3.2)) } catch { return }
            dismiss()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, dismiss)
    }
}

@MainActor
enum FirstFrameCommitGate {
    private final class Tick: NSObject {
        var remaining: Int
        var link: CADisplayLink?
        var resume: (() -> Void)?
        init(frames: Int, resume: @escaping () -> Void) {
            self.remaining = frames
            self.resume = resume
        }
        @objc func fired() {
            remaining -= 1
            if remaining <= 0 {
                link?.invalidate()
                link = nil
                let fn = resume
                resume = nil
                fn?()
            }
        }
    }

    static func waitForNextFrame() async {
        await withCheckedContinuation { continuation in
            let tick = Tick(frames: 2) {
                continuation.resume()
            }
            let link = CADisplayLink(target: tick, selector: #selector(Tick.fired))
            tick.link = link
            link.add(to: .main, forMode: .common)
        }
    }
}

// MARK: - Native APNs & Background URLSession Delegate

@MainActor
final class RegentsAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let memoryTerminations = MemoryTerminationHistory()
    private weak var appModel: AppModel?
    private var pendingRampNotification: UUID?
    private var pendingQuickActionType: String?
    private var backgroundHandlers: [String: () -> Void] = [:]

    func attach(model: AppModel) {
        self.appModel = model
        if let id = pendingRampNotification {
            model.openRampReceipt(id: id)
            pendingRampNotification = nil
        }
        if let shortcutType = pendingQuickActionType {
            model.handleQuickAction(type: shortcutType)
            pendingQuickActionType = nil
        }
        configureNotifications()
    }

    func routeQuickAction(_ shortcutItem: UIApplicationShortcutItem) {
        if let model = appModel {
            model.handleQuickAction(type: shortcutItem.type)
        } else {
            pendingQuickActionType = shortcutItem.type
        }
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let shortcut = options.shortcutItem {
            pendingQuickActionType = shortcut.type
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = RegentsSceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Task { await memoryTerminations.hydrate() }
        if #available(iOS 27, *) {
            Task { await memoryTerminations.collect() }
        }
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
            let status = await center.notificationSettings().authorizationStatus
            if status == .authorized || status == .provisional || status == .ephemeral {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    static func requestPaymentNotifications() async {
        let center = UNUserNotificationCenter.current()
        if (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor in completionHandler([.banner, .badge, .sound]) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let details = userInfo["body"] as? [String: Any] ?? [:]
        let rampID = ((details["rampId"] ?? userInfo["rampId"]) as? String).flatMap(UUID.init(uuidString:))
        let requestID = userInfo["requestId"] as? String ?? userInfo["request_id"] as? String ?? details["requestId"] as? String
        let actionID = response.actionIdentifier
        Task { @MainActor in
            // UIKit closes its notification launch transaction in this callback.
            defer { completionHandler() }
            if let rampID {
                if let model = self.appModel { model.openRampReceipt(id: rampID) }
                else { self.pendingRampNotification = rampID }
                return
            }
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

@MainActor
final class RegentsSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        if let appDelegate = UIApplication.shared.delegate as? RegentsAppDelegate {
            appDelegate.routeQuickAction(shortcutItem)
            completionHandler(true)
        } else {
            completionHandler(false)
        }
    }
}
