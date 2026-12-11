import OSLog
import QuartzCore
import RegentsCore
import RegentsInkling
import SwiftUI
import UIKit
import UserNotifications

#if DEBUG
private struct PreviewPresentationHost: UIViewControllerRepresentable {
    let onAppear: () -> Void
    final class Controller: UIViewController {
        var onFirstAppearance: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); onFirstAppearance?(); onFirstAppearance = nil }
    }
    func makeUIViewController(context: Context) -> Controller { let c = Controller(); c.onFirstAppearance = onAppear; return c }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}
#endif

@main
struct RegentsMobileApp: App {
    @UIApplicationDelegateAdaptor(RegentsAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @State private var hasLeftForeground = false
    @Environment(\.scenePhase) private var scenePhase

    private static let logger = Logger(subsystem: "com.regentslabs.mobile", category: "App")

    private var preferredScheme: ColorScheme? {
        switch model.preferences.appearanceMode {
        case .paper: .light
        case .obsidian: .dark
        case .system: nil
        }
    }

    init() {
        let size: CGFloat = 15
        let title: UIFont
        if let bundled = UIFont(name: "Geist-SemiBold", size: size) {
            title = bundled
        } else {
            Self.logger.warning("Geist-SemiBold is missing from the app bundle; falling back to system font")
            title = UIFont.systemFont(ofSize: size, weight: .semibold)
        }
        UINavigationBar.appearance().titleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: title),
            .foregroundColor: UIColor(Color.regentChrome),
        ]
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(model).environment(model.router).environment(model.preferences)
                .environment(model.wallet).environment(model.chat).environment(model.agentsStore)
                .environment(model.cloak).environment(appDelegate.memoryTerminations)
                .preferredColorScheme(preferredScheme).tint(Color.regentChrome)
                .task {
                    guard model.allowsLiveActions else {
                        #if DEBUG
                        await PreviewDebugSnapshotter.captureAfterDelay()
                        #endif
                        return
                    }
                    // Attach appDelegate immediately BEFORE waiting for first frame so background
                    // URLSession wakes and cold-launch notifications never see appModel == nil.
                    appDelegate.attach(model: model); RegentsAppRouteRelay.shared.attach(model: model)
                    await FirstFrameCommitGate.waitForNextFrame()
                    CapabilityCache.shared.warmUp()
                    model.networkMonitor.startIfNeeded()
                    model.router.refreshHomeScreenQuickActions(waitingPaymentRequestCount: model.wallet.waitingPaymentRequestCount)
                    if model.isAppLocked { Task { await model.unlockAppWithBiometrics() } }
                    await model.bootstrap()
                    await model.chat.ingestSharedInbox()
                    model.syncWidgets()
                }
                .onOpenURL { model.handleIncomingURL($0) }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in Task { await model.chat.handleMemoryWarning() } }
                .onChange(of: scenePhase) { _, newPhase in
                    guard model.allowsLiveActions else { return }
                    if newPhase == .background {
                        hasLeftForeground = true
                        model.markBackgrounded()
                        Task { await model.handleBackgroundTransition() }
                        return
                    }
                    guard newPhase == .active, hasLeftForeground else { return }
                    hasLeftForeground = false
                    CapabilityCache.shared.refresh()
                    model.evaluateAppLockOnForeground()
                    Task { await model.handleForegroundTransition() }
                }
                .background {
                    let showCurtain = model.isAppLocked || (model.allowsLiveActions && scenePhase != .active
                        && (model.preferences.hideBalances || model.preferences.requireBiometricAppLock || model.universalPrivacy.appSwitcherCurtain))
                    RegentPrivacyCurtainWindowBridge(
                        isVisible: showCurtain,
                        isLocked: model.isAppLocked,
                        isAuthenticating: model.isAuthenticatingUnlock,
                        authError: model.appLockError
                    ) { Task { await model.unlockAppWithBiometrics() } }
                }
                .overlay {
                    let showCurtain = model.isAppLocked || (model.allowsLiveActions && scenePhase != .active
                        && (model.preferences.hideBalances || model.preferences.requireBiometricAppLock || model.universalPrivacy.appSwitcherCurtain))
                    if showCurtain {
                        RegentPrivacyCurtainView(isLocked: model.isAppLocked, isAuthenticating: model.isAuthenticatingUnlock,
                                                 authError: model.appLockError) { Task { await model.unlockAppWithBiometrics() } }.transition(.opacity)
                    }
                }
                .animation(RegentMotion.fade, value: model.isAppLocked)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Private Chat") { guard !model.isAppLocked else { return }; model.router.selectedTab = .chat; _ = model.chat.createNewThread(route: model.chat.preferredOnDeviceRoute(effort: .medium)) }.keyboardShortcut("n", modifiers: .command).disabled(model.isAppLocked)
                Button("Quick Actions") { guard !model.isAppLocked else { return }; var tx = Transaction(); tx.disablesAnimations = true; withTransaction(tx) { model.router.present(.commandPalette) } }.keyboardShortcut("k", modifiers: .command).disabled(model.isAppLocked)
            }
            CommandMenu("Navigate") {
                Button("Chat") { guard !model.isAppLocked else { return }; model.router.selectedTab = .chat }.keyboardShortcut("1", modifiers: .command).disabled(model.isAppLocked)
                Button("Base Wallet") { guard !model.isAppLocked else { return }; model.router.selectedTab = .wallet }.keyboardShortcut("2", modifiers: .command).disabled(model.isAppLocked)
                Button("Agents") { guard !model.isAppLocked else { return }; model.router.selectedTab = .agents; model.router.selectedAgentsSection = .agents }.keyboardShortcut("3", modifiers: .command).disabled(model.isAppLocked)
                Button("Work") { guard !model.isAppLocked else { return }; model.router.selectedTab = .work }.keyboardShortcut("4", modifiers: .command).disabled(model.isAppLocked)
                Button("Agent Requests") { guard !model.isAppLocked else { return }; model.router.selectedTab = .agents; model.router.selectedAgentsSection = .requests }.keyboardShortcut("5", modifiers: .command).disabled(model.isAppLocked)
                Divider()
                Button(model.universalPrivacy.isPrivacyModeEnabled ? "Disable Privacy Mode" : "Enable Privacy Mode") { guard !model.isAppLocked else { return }; model.universalPrivacy.isPrivacyModeEnabled.toggle() }.keyboardShortcut("h", modifiers: [.command, .shift]).disabled(model.isAppLocked)
                Button("Settings") { guard !model.isAppLocked else { return }; var tx = Transaction(); tx.disablesAnimations = true; withTransaction(tx) { model.router.present(.settings) } }.keyboardShortcut(",", modifiers: .command).disabled(model.isAppLocked)
            }
        }
    }
}

struct RootTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeChapter: RegentChapter {
        switch router.selectedTab { case .chat: .lilac; case .wallet, .work: .lime; case .agents: .coral }
    }

    private var requestsBadgeText: String? {
        let count = wallet.waitingPaymentRequestCount
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    private var workBadgeText: String? {
        let count = cloak.pendingApprovals.count + (cloak.controlStatus?.taskmarket?.offeredTaskCount ?? 0)
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    var body: some View {
        @Bindable var routerBindable = router
        TabView(selection: $routerBindable.selectedTab) {
            Tab("Chat", systemImage: "bubble.left.and.text.bubble.right", value: AppTab.chat) {
                ChatTabView().environment(\.regentChapter, .lilac)
                    #if DEBUG
                    .background {
                        if router.previewMode != nil {
                            PreviewPresentationHost {
                                Task { @MainActor in
                                    await FirstFrameCommitGate.waitForNextFrame()
                                    PreviewFixtures.presentInitialPreviewSheet(router: router, wallet: wallet, cloak: cloak)
                                }
                            }.allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    #endif
            }
            Tab("Wallet", systemImage: "creditcard", value: AppTab.wallet) { WalletTabView().environment(\.regentChapter, .lime) }
            Tab("Agents", systemImage: "cpu", value: AppTab.agents) { AgentsTabView().environment(\.regentChapter, .coral) }
                .badge(requestsBadgeText.map(Text.init))
            Tab("Work", systemImage: "briefcase", value: AppTab.work) { WorkTabView().environment(\.regentChapter, .lime) }
                .badge(workBadgeText.map(Text.init))
        }
        .regentFastSheet(item: $routerBindable.activeModal, onDismiss: {
            if chat.pendingCloudReview != nil {
                chat.cancelPendingCloudReview()
            }
            router.handleModalDismissed()
        }) { modalContent(for: $0).regentFastNavigation() }
        .alert("Notice", isPresented: Binding(get: { router.errorMessage != nil }, set: { if !$0 { router.errorMessage = nil } })) {
            Button("OK", role: .cancel) { router.errorMessage = nil }
        } message: { Text(router.errorMessage ?? "") }
        .overlay(alignment: .bottom) {
            #if DEBUG
            if router.previewMode != nil && !UIPreviewMode.hideBreakToggle {
                PreviewBreakToggleBar()
                    .padding(.bottom, RegentSpacing.xs)
            }
            #endif
        }
        .overlay(alignment: .top) {
            ZStack {
                if let toast = router.statusMessage {
                    let toastID = router.statusToastID
                    StatusToastView(message: toast) { if router.statusToastID == toastID { router.statusMessage = nil } }
                        .id(toastID).padding(.top, RegentSpacing.compact).padding(.horizontal, RegentSpacing.md)
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
                }
            }
            .animation(RegentMotion.animation(router.statusMessage != nil ? RegentMotion.standard : RegentMotion.exit, reduceMotion: reduceMotion), value: router.statusToastID)
        }
    }

    @ViewBuilder
    private func modalContent(for modal: RootModal) -> some View {
        switch modal {
        case .signIn: SignInView().environment(\.regentChapter, activeChapter)
        case .expressFunding: RegentFundingSheet(mode: .onboarding) { router.dismissModal() }.environment(\.regentChapter, .lime)
        case .fundingShortfall(let ctx):
            RegentFundingSheet(mode: .shortfall(ctx)) { if case .fundingShortfall = router.activeModal { router.dismissModal() } }.environment(\.regentChapter, .lime)
        case .ramp(let dir): RegentFundingSheet(mode: .ramp(dir)).environment(\.regentChapter, .lime)
        case .sendUSDC(let r, let q): RegentTransferSheet(mode: .directSend(initialRecipient: r, initialPaymentQR: q)).environment(\.regentChapter, .lime)
        case .veniceTopUp: RegentTransferSheet(mode: .veniceTopUp).environment(\.regentChapter, .lime)
        case .cloakRefill(let target): RegentTransferSheet(mode: .cloakRefill(target)).environment(\.regentChapter, .lime)
        case .paymentRequest(let req): RegentTransferSheet(mode: .paymentRequest(req)).environment(\.regentChapter, .lilac)
        case .unifiedActivity:
            NavigationStack {
                UnifiedActivityView(items: wallet.unifiedActivity.isEmpty ? UnifiedActivityItem.mergeLocal(ramps: wallet.rampActivity, requests: wallet.paymentRequests) : wallet.unifiedActivity,
                                    isLoading: wallet.isLoadingUnifiedActivity, hideBalances: preferences.hideBalances, hasMore: wallet.unifiedActivityNextCursor != nil,
                                    onRefresh: { await wallet.refreshUnifiedActivity(reset: true) }, onLoadMore: { await wallet.refreshUnifiedActivity(reset: false) })
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("Done") { router.dismissModal() }
                        RegentHelpButton(topic: .activity)
                    }
                }
            }.environment(\.regentChapter, .lime).regentSheet(detents: [.large])
        case .vaultGuardian:
            CloakVaultGuardianView(transport: cloak.transport, requireBiometric: preferences.requireBiometricForSigning).environment(\.regentChapter, activeChapter)
        case .spendPolicy(let policy):
            AgentSpendPolicySheet(policy: policy, hideBalances: preferences.hideBalances) { try await wallet.saveSpendPolicy($0) }.environment(\.regentChapter, .coral)
        case .qrScanner:
            RegentUniversalQRScannerSheet { router.handleScannedQR($0, wallet: wallet, cloak: cloak) }.environment(\.regentChapter, activeChapter)
        case .qrSignInApproval(let challenge): RegentApprovalSheet(target: .qrSignIn(challenge)).environment(\.regentChapter, activeChapter)
        case .cloakRemoteApproval(let request): RegentApprovalSheet(target: .cloakRemote(request)).environment(\.regentChapter, activeChapter)
        case .commandPalette: RegentCommandPaletteSheet(model: model).environment(\.regentChapter, activeChapter)
        case .controlDeck: CloakControlDeckSheet().environment(\.regentChapter, .lilac)
        case .modelPicker:
            if let t = chat.activeThread { ModelPickerSheet(threadID: t.id, currentRoute: t.route).environment(\.regentChapter, .lilac) }
            else { EmptyModalAutoDismissView { router.dismissModal() } }
        case .inferenceInspector:
            if let t = chat.activeThread { InferenceInspectorSheet(thread: t).environment(\.regentChapter, .lilac) }
            else { EmptyModalAutoDismissView { router.dismissModal() } }
        case .cloudInspector:
            if let p = chat.pendingCloudReview {
                CloudRequestReviewSheet(
                    prepared: p,
                    isToolRound: chat.isPendingCloudToolRound,
                    onSend: { autoApproveToolRounds in
                        chat.approvePendingCloudReview(autoApproveToolRounds: autoApproveToolRounds)
                        router.dismissModal()
                    },
                    onCancel: { chat.cancelPendingCloudReview(); router.dismissModal() }
                ).environment(\.regentChapter, .lilac)
            } else { EmptyModalAutoDismissView { router.dismissModal() } }
        case .connectedVaults:
            NavigationStack {
                ScrollView {
                    ConnectedVaultsDrawer(onOpenVeniceTopUp: { router.presentAfterDismiss(.veniceTopUp) }, onOpenCloakHandoff: { router.selectedTab = .chat; router.presentAfterDismiss(.controlDeck) }).padding()
                }.regentBackdrop(.plain).navigationTitle("Connected Vaults").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .connectedVaults) }
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { router.dismissModal() } }
                    }
            }.environment(\.regentChapter, .lime).regentSheet()
        case .settings: SettingsView().environment(\.regentChapter, activeChapter)
        case .accountCard:
            if let s = wallet.accountSummary { RegentsAccountDetailSheet(summary: s) { router.presentAfterDismiss(.qrScanner) }.environment(\.regentChapter, activeChapter) }
            else { EmptyModalAutoDismissView { router.dismissModal() } }
        case .threadList: ThreadListSheet().environment(\.regentChapter, .lilac)
        case .trioSetup: RegentTrioConnectSheet().environment(\.regentChapter, activeChapter)
        #if DEBUG
        case .extensionsShowcase: ExtensionsShowcaseSheet().environment(\.regentChapter, .lilac)
        #endif
        }
    }
}

private struct EmptyModalAutoDismissView: View {
    let dismissAction: () -> Void
    var body: some View {
        Color.clear.task { dismissAction() }
    }
}

private struct StatusToastView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @GestureState(resetTransaction: Transaction(animation: RegentMotion.momentum)) private var translation: CGFloat?
    let message: String; let dismiss: () -> Void
    private var dampedTranslation: CGFloat { guard let raw = translation else { return 0 }; return raw > 0 ? raw * 0.22 : raw }

    var body: some View {
        HStack(spacing: RegentSpacing.sm) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.regentSuccess)
            Text(message).font(.regentMedium(13, relativeTo: .footnote)).foregroundStyle(Color.regentChrome).fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) { Image(systemName: "xmark").font(.regentIconSmallBold).foregroundStyle(Color.regentTextMuted).frame(width: 44, height: 44) }
                .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, RegentSpacing.md).padding(.trailing, RegentSpacing.xxs).background(Color.regentScrim, in: Capsule())
        .offset(y: reduceMotion ? 0 : dampedTranslation)
        .simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .global)
                .updating($translation) { v, o, tx in tx.animation = nil; tx.tracksVelocity = true; o = v.translation.height }
                .onEnded { if $0.translation.height < -48 || $0.predictedEndTranslation.height < -70 { dismiss() } }
        )
        .task(id: voiceOver || translation != nil) {
            guard !voiceOver, translation == nil else { return }; do { try await Task.sleep(for: .seconds(3.2)) } catch { return }; dismiss()
        }.accessibilityElement(children: .contain).accessibilityAction(.escape, dismiss)
    }
}

@MainActor
enum FirstFrameCommitGate {
    private final class Tick: NSObject {
        var remaining: Int; var link: CADisplayLink?; var resume: (() -> Void)?
        init(frames: Int, resume: @escaping () -> Void) { self.remaining = frames; self.resume = resume }
        @objc func fired() { remaining -= 1; if remaining <= 0 { link?.invalidate(); link = nil; let fn = resume; resume = nil; fn?() } }
    }
    static func waitForNextFrame() async {
        await withCheckedContinuation { cont in
            let t = Tick(frames: 1) { cont.resume() }
            let link = CADisplayLink(target: t, selector: #selector(Tick.fired)); t.link = link; link.add(to: .main, forMode: .common)
        }
    }
}

@MainActor
final class RegentsAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let memoryTerminations = MemoryTerminationHistory()
    private weak var appModel: AppModel?
    private var pendingRampNotification: UUID?, pendingQuickActionType: String?, pendingPaymentNotification: (requestID: String, decline: Bool)?, backgroundHandlers: [String: () -> Void] = [:]

    func attach(model: AppModel) {
        self.appModel = model
        if let id = pendingRampNotification {
            if let url = URL(string: "regentsmobile://wallet?rampId=\(id.uuidString)") { model.handleIncomingURL(url) }
            pendingRampNotification = nil
        }
        if let t = pendingQuickActionType {
            if let action = RegentQuickAction(rawValue: t) { model.handleIncomingURL(action.deepLinkURL) }
            pendingQuickActionType = nil
        }
        if let pendingPayment = pendingPaymentNotification {
            pendingPaymentNotification = nil
            Task { await model.handleNotificationRoute(requestID: pendingPayment.requestID, declineImmediately: pendingPayment.decline) }
        }
        let pay = UNNotificationAction(identifier: "PAY_REQUEST", title: "Review & Pay", options: [.foreground, .authenticationRequired])
        let dec = UNNotificationAction(identifier: "DECLINE_REQUEST", title: "Decline", options: [.destructive, .authenticationRequired])
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([UNNotificationCategory(identifier: "payment_request", actions: [pay, dec], intentIdentifiers: [], options: [])])
        Task { if [.authorized, .provisional, .ephemeral].contains(await center.notificationSettings().authorizationStatus) { UIApplication.shared.registerForRemoteNotifications() } }
    }

    func routeQuickAction(_ item: UIApplicationShortcutItem) {
        if let model = appModel, let action = RegentQuickAction(rawValue: item.type) { model.handleIncomingURL(action.deepLinkURL) }
        else { pendingQuickActionType = item.type }
    }

    func application(_ application: UIApplication, configurationForConnecting s: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let shortcut = options.shortcutItem { pendingQuickActionType = shortcut.type }
        let config = UISceneConfiguration(name: nil, sessionRole: s.role); config.delegateClass = RegentsSceneDelegate.self; return config
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Task { await memoryTerminations.hydrate() }; if #available(iOS 27, *) { Task { await memoryTerminations.collect() } }
        UNUserNotificationCenter.current().delegate = self; return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { appModel?.wallet.registerDeviceToken(deviceToken) }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard let model = appModel else { completionHandler(); return }; backgroundHandlers[identifier] = completionHandler
        Task { [weak self] in
            if identifier.contains("nanbeige") {
                await model.chat.nanbeigeModelManager.registerBackgroundEventsCompletionHandler(identifier: identifier) { [weak self] in
                    Task { @MainActor [weak self] in self?.backgroundHandlers.removeValue(forKey: identifier)?() }
                }
            } else {
                await model.chat.modelManager.registerBackgroundEventsCompletionHandler(identifier: identifier) { [weak self] in
                    Task { @MainActor [weak self] in self?.backgroundHandlers.removeValue(forKey: identifier)?() }
                }
            }
        }
    }

    static func requestPaymentNotifications() async {
        if (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) == true { UIApplication.shared.registerForRemoteNotifications() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in completionHandler([.banner, .badge, .sound]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let info = response.notification.request.content.userInfo, details = info["body"] as? [String: Any] ?? [:]
        let rampID = ((details["rampId"] ?? info["rampId"]) as? String).flatMap(UUID.init(uuidString:))
        let requestID = info["requestId"] as? String ?? info["request_id"] as? String ?? details["requestId"] as? String
        let decline = response.actionIdentifier == "DECLINE_REQUEST"
        Task { @MainActor in
            defer { completionHandler() }
            if let rampID {
                if let m = self.appModel {
                    if let url = URL(string: "regentsmobile://wallet?rampId=\(rampID.uuidString)") {
                        m.handleIncomingURL(url)
                    }
                } else {
                    self.pendingRampNotification = rampID
                }
                return
            }
            guard let requestID else { return }
            if let m = self.appModel {
                await m.handleNotificationRoute(requestID: requestID, declineImmediately: decline)
            } else {
                self.pendingPaymentNotification = (requestID, decline)
            }
        }
    }
}

@MainActor
final class RegentsSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        if let appDelegate = UIApplication.shared.delegate as? RegentsAppDelegate { appDelegate.routeQuickAction(shortcutItem); completionHandler(true) }
        else { completionHandler(false) }
    }
}
