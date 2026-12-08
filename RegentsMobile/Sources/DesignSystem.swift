import CoreImage.CIFilterBuiltins
import LocalAuthentication
import Observation
import PassKit
import RegentsCore
import SwiftUI
import UIKit

// MARK: - Chapters

enum RegentChapter: CaseIterable, Hashable, Sendable {
    case lilac, coral, lime
    private static let lilacKey = Color(hex: 0x968EF1), coralKey = Color(hex: 0xEB7D81), limeKey = Color(hex: 0xC9F56C)
    private static let lilacGlow = Color(hex: 0x422E8E), coralGlow = Color(hex: 0x8F3842), limeGlow = Color(hex: 0x526527)
    private static let lilacGlowRest = Color(hex: 0x2E2454), coralGlowRest = Color(hex: 0x382124), limeGlowRest = Color(hex: 0x303621)
    private static let lilacKeyMuted = lilacKey.opacity(0.7), coralKeyMuted = coralKey.opacity(0.7), limeKeyMuted = limeKey.opacity(0.7)
    private static let lilacRamp = [0x2B234B, 0x5138C7, 0x6A82DF, 0x6BA584, 0x568320, 0x6F9B41, 0xBDEFE8, 0xE3C976].map(Color.init(hex:))
    private static let coralRamp = [0x4F262A, 0xA03936, 0xB76038, 0x849B3D, 0x3AD457, 0x2EAF9B, 0x4891EE, 0xA9FFFA].map(Color.init(hex:))
    private static let limeRamp = [0x2C4423, 0x4E792A, 0x856A3D, 0xC34D5F, 0xA85597, 0x7E69F0, 0xA1BCF8, 0xB5E4FB].map(Color.init(hex:))

    var key: Color { switch self { case .lilac: Self.lilacKey; case .coral: Self.coralKey; case .lime: Self.limeKey } }
    var keyMuted: Color { switch self { case .lilac: Self.lilacKeyMuted; case .coral: Self.coralKeyMuted; case .lime: Self.limeKeyMuted } }
    var glow: Color { switch self { case .lilac: Self.lilacGlow; case .coral: Self.coralGlow; case .lime: Self.limeGlow } }
    var glowRest: Color { switch self { case .lilac: Self.lilacGlowRest; case .coral: Self.coralGlowRest; case .lime: Self.limeGlowRest } }
    var ramp: [Color] { switch self { case .lilac: Self.lilacRamp; case .coral: Self.coralRamp; case .lime: Self.limeRamp } }
}

// MARK: - Capability Cache

enum BiometricKind: Equatable, Sendable {
    case none, faceID, touchID, opticID
    var label: String { switch self { case .faceID: "Face ID"; case .touchID: "Touch ID"; case .opticID: "Optic ID"; case .none: "Passcode" } }
    var symbol: String { switch self { case .faceID: "faceid"; case .touchID: "touchid"; case .opticID: "opticid"; case .none: "lock.shield" } }
}

@MainActor @Observable
final class CapabilityCache {
    static let shared = CapabilityCache()
    private(set) var canUseCoinbaseApp = false
    private(set) var coinbaseInstallation: CoinbaseAppCheckout.Installation = .unavailable
    private(set) var canMakeApplePayPayments = false
    private(set) var biometricKind: BiometricKind = .none
    private(set) var isoCountries: [(code: String, name: String)] = []
    @ObservationIgnored private var hasWarmed = false
    @ObservationIgnored private var lastRefreshedAt: Date = .distantPast
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var countriesTask: Task<Void, Never>?
    private init() {}

    func warmUp() {
        guard !hasWarmed else { return }; hasWarmed = true; refresh(force: true)
        if isoCountries.isEmpty {
            countriesTask = Task(priority: .utility) { let loaded = await Self.buildISOCountriesOffMain(); if !Task.isCancelled { self.isoCountries = loaded } }
        }
    }

    func refresh(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastRefreshedAt) >= 2.0 else { return }
        lastRefreshedAt = now
        let installation = CoinbaseAppCheckout.Installation.detect(), canCoinbase = installation == .current
        let canApplePay = PKPaymentAuthorizationController.canMakePayments()
        if coinbaseInstallation != installation { coinbaseInstallation = installation }
        if canUseCoinbaseApp != canCoinbase { canUseCoinbaseApp = canCoinbase }
        if canMakeApplePayPayments != canApplePay { canMakeApplePayPayments = canApplePay }
        probeTask?.cancel()
        probeTask = Task(priority: .utility) { let kind = await Self.probeBiometricKindOffMain(); if !Task.isCancelled, self.biometricKind != kind { self.biometricKind = kind } }
    }

    @concurrent private static func probeBiometricKindOffMain() async -> BiometricKind {
        let context = LAContext(); _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType { case .faceID: return .faceID; case .touchID: return .touchID; case .opticID: return .opticID; default: return .none }
    }

    @concurrent private static func buildISOCountriesOffMain() async -> [(code: String, name: String)] {
        let current = Locale.current
        return Locale.Region.isoRegions.filter { $0.identifier.count == 2 }
            .map { (code: $0.identifier, name: current.localizedString(forRegionCode: $0.identifier) ?? $0.identifier) }.sorted { $0.name < $1.name }
    }
}

extension EnvironmentValues { @Entry var regentChapter: RegentChapter = .lilac }

struct RegentChapterStyle: ShapeStyle, Sendable {
    enum Role: Sendable { case key, keyMuted, glow }
    let role: Role
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let ch = environment.regentChapter
        let c: Color = switch role { case .key: ch.key; case .keyMuted: ch.keyMuted; case .glow: ch.glow }
        return c.resolve(in: environment)
    }
}

extension ShapeStyle where Self == RegentChapterStyle {
    static var regentText: RegentChapterStyle { .init(role: .key) }
    static var regentAccent: RegentChapterStyle { .init(role: .key) }
    static var regentRule: RegentChapterStyle { .init(role: .key) }
    static var regentGlow: RegentChapterStyle { .init(role: .glow) }
    static var regentKeyMuted: RegentChapterStyle { .init(role: .keyMuted) }
}

// MARK: - Colour & Typography

enum RegentOpacity {
    static let tintFill = 0.12, balanceGlowPeak = 0.30, balanceGlowRest = 0.80, edgeFlare = 0.85
    static let slideTrackFill = 0.24, sparklineArea = 0.22, subtleGrid = 0.14, disabledControl = 0.45, fadedLabel = 0.15
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    static let regentBg = Color(hex: 0x1C1C1C), regentSurface = Color(hex: 0x232323), regentOnAccent = Color(hex: 0x1C1C1C)
    static let regentProse = Color.white.opacity(0.92), regentTextMuted = Color.white.opacity(0.62), regentBorder = Color.white.opacity(0.07)
    static let regentChrome = Color.white, regentOnChrome = Color(hex: 0x1C1C1C), regentChromePressed = Color(hex: 0xBEBEBE)
    static let regentScrim = Color(hex: 0x1C1C1C).opacity(0.65), regentTrack = Color.white.opacity(0.15), regentPillDone = Color.white.opacity(0.27)
    static let regentSuccess = Color(hex: 0xABFAF2), regentWarning = Color(hex: 0xE9C572), regentError = Color(hex: 0xE05B8E)
    static func regentTintFill(_ tone: Color) -> Color { tone.opacity(RegentOpacity.tintFill) }
}

extension Font {
    private static let archivoCapScale: CGFloat = 1.05
    static func regentDisplay(_ size: CGFloat = 24, relativeTo textStyle: TextStyle = .title2) -> Font { .custom("Archivo-ExpandedBlack", size: size * archivoCapScale, relativeTo: textStyle) }
    static func regentEyebrow(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .subheadline) -> Font { .custom("Archivo-ExpandedMedium", size: size * archivoCapScale, relativeTo: textStyle) }
    static func regentNumeral(_ size: CGFloat, relativeTo textStyle: TextStyle = .largeTitle) -> Font { .custom("Archivo-NarrowBlack", size: size * archivoCapScale, relativeTo: textStyle) }
    static func regentBody(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .body) -> Font { .custom("Geist-Regular", size: size, relativeTo: textStyle) }
    static func regentMedium(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .body) -> Font { .custom("Geist-Medium", size: size, relativeTo: textStyle) }
    static func regentSemiBold(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .headline) -> Font { .custom("Geist-SemiBold", size: size, relativeTo: textStyle) }
    static func regentMono(_ size: CGFloat = 13, relativeTo textStyle: TextStyle = .footnote) -> Font { .custom("GeistMono-Regular", size: size, relativeTo: textStyle) }
    static let regentIconMicro = Font.caption2, regentIconMicroMedium = Font.caption2.weight(.medium), regentIconMicroBold = Font.caption2.weight(.semibold)
    static let regentIconSmall = Font.caption, regentIconSmallMedium = Font.caption.weight(.medium), regentIconSmallBold = Font.caption.weight(.semibold)
    static let regentIconMedium = Font.callout.weight(.medium), regentIconAction = Font.system(size: 17, weight: .semibold), regentIconLarge = Font.title3
}

private struct RegentEyebrowStyle: ViewModifier {
    let size: CGFloat
    func body(content: Content) -> some View { content.font(.regentEyebrow(size)).tracking(size * 1.05 * 0.05).textCase(nil).foregroundStyle(.regentText) }
}
private struct RegentAccentTintModifier: ViewModifier {
    @Environment(\.regentChapter) private var chapter
    func body(content: Content) -> some View { content.tint(chapter.key) }
}

extension View {
    func regentAccentTint() -> some View { modifier(RegentAccentTintModifier()) }
    func regentEyebrowStyle(_ size: CGFloat = 16) -> some View { modifier(RegentEyebrowStyle(size: size)) }
    func regentTrackCapsule() -> some View {
        background(Color.regentTrack, in: Capsule()).overlay { Capsule().strokeBorder(Color.regentBorder, lineWidth: RegentSpacing.hairline) }
    }
}

// MARK: - Geometry & Motion

enum RegentRadius { static let outer: CGFloat = 12, card: CGFloat = 12, chip: CGFloat = 12 }
enum RegentSpacing {
    static let hairline: CGFloat = 1, xxxs: CGFloat = 2, pillInset: CGFloat = 3, xxs: CGFloat = 4
    static let tight: CGFloat = 5, xs: CGFloat = 6, compact: CGFloat = 8, sm: CGFloat = 10
    static let cardInset: CGFloat = 12, content: CGFloat = 14, md: CGFloat = 16, section: CGFloat = 18
    static let stack: CGFloat = 20, lg: CGFloat = 24, bottomClearance: CGFloat = 28, slideThumb: CGFloat = 48, slideTrackHeight: CGFloat = 56
}
enum RegentListInsets {
    static let standard = EdgeInsets(top: 0, leading: RegentSpacing.md, bottom: 0, trailing: RegentSpacing.md)
    static let trailingAction = EdgeInsets(top: 0, leading: RegentSpacing.md, bottom: 0, trailing: RegentSpacing.compact)
    static let buttonRow = EdgeInsets(top: RegentSpacing.xs, leading: 0, bottom: RegentSpacing.xs, trailing: 0)
}
enum RegentMotion {
    static let snappy: Animation = .spring(duration: 0.11, bounce: 0.04)
    static let standard: Animation = .spring(duration: 0.14, bounce: 0.04)
    static let enter: Animation = .spring(duration: 0.14, bounce: 0.04)
    static let exit: Animation = .easeOut(duration: 0.10)
    static let momentum: Animation = .spring(duration: 0.18, bounce: 0.04)
    static let fade: Animation = .easeOut(duration: 0.11)
    static let reduceMotionCrossfade: Animation = .easeOut(duration: 0.10)
    static let bodyDelay: Double = 0.035
    private static let nonUniformDelays: [Double] = [0.0, 0.04, 0.07, 0.095]

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation { reduceMotion ? reduceMotionCrossfade : animation }
    static func transition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .scale(scale: 0.97).combined(with: .offset(y: 6)).combined(with: .opacity), removal: .opacity)
    }
    static func entranceDelay(_ index: Int) -> Double { nonUniformDelays[min(max(index, 0), nonUniformDelays.count - 1)] }
}

private struct RegentEntranceModifier: ViewModifier {
    let baseAnimation: Animation, delay: Double, scales: Bool
    func body(content: Content) -> some View { content }
}

private struct RegentTransitionAccelerator: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {}
    final class Controller: UIViewController {
        private weak var acceleratedContainer: UIView?
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); accelerate(animated) }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); accelerate(animated) }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); resetSpeed() }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); resetSpeed() }
        private func accelerate(_ animated: Bool) {
            guard animated, let coord = sequence(first: self as UIViewController, next: \.parent)
                .compactMap({ $0.navigationController?.transitionCoordinator ?? $0.transitionCoordinator }).first,
                  coord.isAnimated, !coord.isInteractive else { return }
            let container = coord.containerView; acceleratedContainer = container; container.layer.speed = 3.0
            coord.notifyWhenInteractionChanges { ctx in if ctx.isInteractive { ctx.containerView.layer.speed = 1.0 } }
            coord.animate(alongsideTransition: nil) { ctx in ctx.containerView.layer.speed = 1.0 }
        }
        private func resetSpeed() { acceleratedContainer?.layer.speed = 1.0; acceleratedContainer = nil }
    }
}

private struct RegentSheet: ViewModifier {
    let detents: Set<PresentationDetent>
    func body(content: Content) -> some View {
        content.presentationDetents(detents).presentationDragIndicator(.visible).presentationCornerRadius(24).presentationBackground(Color.regentBg)
    }
}

private struct BoolSheetItem: Identifiable { let id: UUID }

private struct RegentFastBoolSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let heightFraction: CGFloat, onDismiss: (() -> Void)?, sheetContent: () -> SheetContent
    @State private var token: BoolSheetItem?
    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, show in if show { if token == nil { token = BoolSheetItem(id: UUID()) } } else { token = nil } }
            .onChange(of: token?.id) { _, id in if id == nil && isPresented { isPresented = false } }
            .regentFastSheet(item: $token, heightFraction: heightFraction, onDismiss: onDismiss) { _ in sheetContent() }
    }
}

private struct RegentFastSheetModifier<Item: Identifiable, SheetContent: View>: ViewModifier {
    @Binding var item: Item?
    let heightFraction: CGFloat, onDismiss: (() -> Void)?, sheetContent: (Item) -> SheetContent
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(NavigationRouter.self) private var router: NavigationRouter?
    @Environment(WalletStore.self) private var wallet: WalletStore?
    @Environment(ChatStore.self) private var chat: ChatStore?
    @Environment(AgentsStore.self) private var agentsStore: AgentsStore?
    @Environment(CloakCompanionStore.self) private var cloak: CloakCompanionStore?
    @Environment(RegentPreferences.self) private var preferences: RegentPreferences?
    @Environment(MemoryTerminationHistory.self) private var memoryTerminations: MemoryTerminationHistory?
    @Environment(\.regentChapter) private var chapter

    func body(content: Content) -> some View {
        content.background {
            RegentSheetAnchor(item: $item, heightFraction: heightFraction, onDismiss: onDismiss) { current in
                AnyView(sheetContent(current)
                    .environment(model).environment(router).environment(wallet).environment(chat)
                    .environment(agentsStore).environment(cloak).environment(preferences).environment(memoryTerminations)
                    .environment(\.regentChapter, chapter).preferredColorScheme(.dark).tint(Color.regentChrome))
            }.frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct RegentSheetAnchor<Item: Identifiable>: UIViewControllerRepresentable {
    @Binding var item: Item?
    let heightFraction: CGFloat, onDismiss: (() -> Void)?, buildView: (Item) -> AnyView
    func makeCoordinator() -> Coordinator { Coordinator(itemBinding: $item, onDismiss: onDismiss) }
    func makeUIViewController(context: Context) -> AnchorVC {
        let vc = AnchorVC(); vc.onWindowReady = { [weak c = context.coordinator, weak vc] in if let vc { c?.sync(from: vc) } }; return vc
    }
    func updateUIViewController(_ vc: AnchorVC, context: Context) {
        let c = context.coordinator
        c.itemBinding = _item; c.onDismiss = onDismiss; c.heightFraction = heightFraction
        c.latestItem = item; c.latestRootView = item.map(buildView); c.sync(from: vc)
    }

    final class AnchorVC: UIViewController {
        var onWindowReady: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); onWindowReady?() }
    }

    @MainActor final class Coordinator: NSObject, UIViewControllerTransitioningDelegate {
        var itemBinding: Binding<Item?>, onDismiss: (() -> Void)?, heightFraction: CGFloat = 1.0
        var latestItem: Item?, latestRootView: AnyView?
        private weak var presentedHost: UIHostingController<AnyView>?
        private weak var anchorVC: AnchorVC?
        private weak var activePresentation: RegentSheetPresentationController?
        private var presentedHostKey: ObjectIdentifier?, presentedID: Item.ID?, isDismissing = false

        init(itemBinding: Binding<Item?>, onDismiss: (() -> Void)?) { self.itemBinding = itemBinding; self.onDismiss = onDismiss; super.init() }

        func sync(from anchor: AnchorVC) {
            anchorVC = anchor
            if isDismissing, presentedHost?.presentingViewController == nil, presentedHost?.isBeingDismissed != true {
                if let hk = presentedHostKey, let id = presentedID { handleDismissed(hostKey: hk, dismissedID: id) } else { isDismissing = false }
            }
            guard anchor.view.window != nil, !anchor.isBeingDismissed, !isDismissing else { return }
            if let hostKey = presentedHostKey, let activeID = presentedID {
                if let host = presentedHost, let latest = latestItem, latest.id == activeID {
                    if let root = latestRootView { host.rootView = root }
                } else if let host = presentedHost, host.isBeingPresented {
                    if let tc = host.transitionCoordinator {
                        tc.animate(alongsideTransition: nil) { [weak self, weak anchor] _ in if let anchor { self?.sync(from: anchor) } }
                    } else { DispatchQueue.main.async { [weak self, weak anchor] in if let anchor { self?.sync(from: anchor) } } }
                } else if let host = presentedHost, host.isBeingDismissed {
                    isDismissing = true
                    host.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] ctx in
                        if ctx.isCancelled { self?.isDismissing = false; if let a = self?.anchorVC { self?.sync(from: a) } }
                        else { self?.handleDismissed(hostKey: hostKey, dismissedID: activeID) }
                    }
                } else if let host = presentedHost, let p = host.presentingViewController {
                    isDismissing = true; host.view.endEditing(true)
                    p.dismiss(animated: true) { [weak self] in self?.handleDismissed(hostKey: hostKey, dismissedID: activeID) }
                } else {
                    handleDismissed(hostKey: hostKey, dismissedID: activeID)
                }
                return
            }
            guard let latest = latestItem, let rootView = latestRootView else { return }
            var presenter: UIViewController = anchor
            while let parent = presenter.parent { presenter = parent }
            while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
            if let existing = presenter.presentedViewController, existing.isBeingDismissed {
                if let tc = existing.transitionCoordinator {
                    tc.animate(alongsideTransition: nil) { [weak self, weak anchor] _ in if let anchor { self?.sync(from: anchor) } }
                } else { DispatchQueue.main.async { [weak self, weak anchor] in if let anchor { self?.sync(from: anchor) } } }
                return
            }
            if presenter.isBeingPresented || presenter.isBeingDismissed {
                DispatchQueue.main.async { [weak self, weak anchor] in if let anchor { self?.sync(from: anchor) } }; return
            }
            let host = UIHostingController(rootView: rootView)
            host.view.backgroundColor = UIColor(Color.regentBg); host.modalPresentationStyle = .custom; host.transitioningDelegate = self
            presentedHost = host; presentedHostKey = ObjectIdentifier(host); presentedID = latest.id
            presenter.present(host, animated: true) { [weak self, weak anchor] in
                guard let self, let anchor, self.latestItem?.id != self.presentedID else { return }
                self.sync(from: anchor)
            }
        }

        private func handleDismissed(hostKey: ObjectIdentifier, dismissedID: Item.ID) {
            guard presentedHostKey == hostKey else { return }
            presentedHost = nil; presentedHostKey = nil; presentedID = nil; isDismissing = false
            let shouldClearBinding = itemBinding.wrappedValue?.id == dismissedID
            if latestItem?.id == dismissedID { latestItem = nil; latestRootView = nil }
            let binding = itemBinding, finish = onDismiss
            DispatchQueue.main.async { [weak self, weak anchor = anchorVC] in
                if shouldClearBinding, binding.wrappedValue?.id == dismissedID { binding.wrappedValue = nil }
                finish?()
                if let anchor, self?.latestItem != nil { self?.sync(from: anchor) }
            }
        }

        func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
            let pc = RegentSheetPresentationController(presentedViewController: presented, presenting: presenting)
            pc.heightFraction = heightFraction
            if let id = presentedID {
                let hostKey = ObjectIdentifier(presented)
                pc.onDismissComplete = { [weak self] in self?.handleDismissed(hostKey: hostKey, dismissedID: id) }
                pc.onDismissCancelled = { [weak self] in
                    guard let self, self.presentedHostKey == hostKey else { return }
                    self.isDismissing = false
                    if let anchor = self.anchorVC, self.latestItem?.id != self.presentedID { self.sync(from: anchor) }
                }
            }
            activePresentation = pc; return pc
        }
        func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? { RegentSheetAnimator(isPresenting: true) }
        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? { RegentSheetAnimator(isPresenting: false) }
        func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? { activePresentation?.interactionController }
    }
}

@MainActor private final class RegentSheetPresentationController: UIPresentationController, UIGestureRecognizerDelegate {
    var heightFraction: CGFloat = 1.0, onDismissComplete: (() -> Void)?, onDismissCancelled: (() -> Void)?, interactionController: UIPercentDrivenInteractiveTransition?
    private let dimmingView = UIView()

    override var frameOfPresentedViewInContainerView: CGRect {
        let b = containerView?.bounds ?? .zero, maxH = max(200, b.height - (containerView?.safeAreaInsets.top ?? 0) - 12)
        let h = heightFraction >= 1.0 ? maxH : min(maxH, max(200, b.height * heightFraction))
        return CGRect(x: 0, y: b.height - h, width: b.width, height: h)
    }

    override func presentationTransitionWillBegin() {
        guard let containerView else { return }
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.55); dimmingView.alpha = 0; dimmingView.frame = containerView.bounds
        dimmingView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap)))
        containerView.insertSubview(dimmingView, at: 0)
        if let pv = presentedView {
            pv.layer.cornerRadius = 24; pv.layer.cornerCurve = .continuous; pv.clipsToBounds = true
            pv.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]; pv.accessibilityViewIsModal = true
        }
        if let c = presentedViewController.transitionCoordinator { c.animate(alongsideTransition: { _ in self.dimmingView.alpha = 1 }) } else { dimmingView.alpha = 1 }
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        guard completed else { dimmingView.removeFromSuperview(); return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))); pan.delegate = self; presentedView?.addGestureRecognizer(pan)
    }

    override func dismissalTransitionWillBegin() {
        presentedViewController.view.endEditing(true)
        if let c = presentedViewController.transitionCoordinator { c.animate(alongsideTransition: { _ in self.dimmingView.alpha = 0 }) } else { dimmingView.alpha = 0 }
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        guard completed else { dimmingView.alpha = 1; onDismissCancelled?(); return }
        dimmingView.removeFromSuperview()
        let done = onDismissComplete; onDismissComplete = nil; onDismissCancelled = nil
        done?()
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        dimmingView.frame = containerView?.bounds ?? .zero
        if !presentedViewController.isBeingPresented && !presentedViewController.isBeingDismissed && interactionController == nil {
            presentedView?.frame = frameOfPresentedViewInContainerView
        }
    }

    @objc private func handleBackdropTap() {
        if !presentedViewController.isModalInPresentation { presentedViewController.view.endEditing(true); presentedViewController.dismiss(animated: true) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !presentedViewController.isModalInPresentation, let pan = gestureRecognizer as? UIPanGestureRecognizer, let pv = presentedView else { return false }
        let v = pan.velocity(in: pv); guard v.y > 0 && abs(v.y) > abs(v.x) else { return false }
        let loc = pan.location(in: pv)
        return loc.y < 64 || !hasScrolledScrollView(at: loc, in: pv)
    }

    private func hasScrolledScrollView(at point: CGPoint, in root: UIView) -> Bool {
        var hit = root.hitTest(point, with: nil)
        while let v = hit, v !== root {
            if let sv = v as? UIScrollView, sv.contentSize.height > sv.bounds.height, sv.contentOffset.y > -sv.adjustedContentInset.top + 1 { return true }
            hit = v.superview
        }
        return false
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let pv = presentedView else { return }
        let p = max(0, min(1, pan.translation(in: pv).y / max(1, pv.bounds.height)))
        switch pan.state {
        case .began: presentedViewController.view.endEditing(true); interactionController = UIPercentDrivenInteractiveTransition(); presentedViewController.dismiss(animated: true)
        case .changed: interactionController?.update(p)
        case .ended:
            if p > 0.35 || pan.velocity(in: pv).y > 650 { interactionController?.finish() } else { interactionController?.cancel() }
            interactionController = nil
        case .cancelled, .failed: interactionController?.cancel(); interactionController = nil
        default: break
        }
    }
}

@MainActor private final class RegentSheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let isPresenting: Bool
    private var activeAnimator: UIViewPropertyAnimator?
    init(isPresenting: Bool) { self.isPresenting = isPresenting }
    func transitionDuration(using ctx: UIViewControllerContextTransitioning?) -> TimeInterval { UIAccessibility.isReduceMotionEnabled ? 0.08 : (isPresenting ? 0.14 : 0.10) }
    func animateTransition(using ctx: UIViewControllerContextTransitioning) { interruptibleAnimator(using: ctx).startAnimation() }
    func interruptibleAnimator(using ctx: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let activeAnimator { return activeAnimator }
        let reduce = UIAccessibility.isReduceMotionEnabled, dur = transitionDuration(using: ctx), anim: UIViewPropertyAnimator
        if isPresenting {
            let toView = ctx.view(forKey: .to) ?? UIView(), finalFrame = ctx.viewController(forKey: .to).map { ctx.finalFrame(for: $0) } ?? ctx.containerView.bounds
            toView.frame = reduce ? finalFrame : finalFrame.offsetBy(dx: 0, dy: finalFrame.height); toView.alpha = reduce ? 0 : 1
            ctx.containerView.addSubview(toView)
            anim = reduce ? UIViewPropertyAnimator(duration: dur, curve: .easeOut) : UIViewPropertyAnimator(duration: dur, timingParameters: UICubicTimingParameters(controlPoint1: CGPoint(x: 0.22, y: 1.0), controlPoint2: CGPoint(x: 0.36, y: 1.0)))
            anim.addAnimations { toView.frame = finalFrame; toView.alpha = 1 }
            anim.addCompletion { [weak self] pos in
                self?.activeAnimator = nil; let done = pos == .end && !ctx.transitionWasCancelled
                if !done { toView.removeFromSuperview() }
                ctx.completeTransition(done)
            }
        } else {
            let fromView = ctx.view(forKey: .from) ?? UIView(), initialFrame = ctx.viewController(forKey: .from).map { ctx.initialFrame(for: $0) } ?? fromView.frame
            anim = UIViewPropertyAnimator(duration: dur, curve: ctx.isInteractive ? .linear : .easeOut)
            anim.addAnimations { if reduce { fromView.alpha = 0 } else { fromView.frame = initialFrame.offsetBy(dx: 0, dy: initialFrame.height) } }
            anim.addCompletion { [weak self] pos in
                self?.activeAnimator = nil; let done = pos == .end && !ctx.transitionWasCancelled
                if done { fromView.removeFromSuperview() } else { fromView.frame = initialFrame; fromView.alpha = 1 }
                ctx.completeTransition(done)
            }
        }
        activeAnimator = anim; return anim
    }
}

extension View {
    func bodyFadeEntrance(after headlineIndex: Int = 0) -> some View {
        modifier(RegentEntranceModifier(baseAnimation: RegentMotion.fade, delay: RegentMotion.entranceDelay(headlineIndex) + RegentMotion.bodyDelay, scales: false))
    }
    func controlEntrance(delay: Double) -> some View {
        modifier(RegentEntranceModifier(baseAnimation: RegentMotion.enter, delay: min(max(delay, 0), 0.095), scales: true))
    }
    func regentSheet(detents: Set<PresentationDetent> = [.large]) -> some View { modifier(RegentSheet(detents: detents)) }
    func regentFastNavigation() -> some View {
        background { RegentTransitionAccelerator().allowsHitTesting(false).accessibilityHidden(true) }
    }
    func regentFastSheet<Item: Identifiable, SheetContent: View>(item: Binding<Item?>, heightFraction: CGFloat = 1.0, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> SheetContent) -> some View {
        modifier(RegentFastSheetModifier(item: item, heightFraction: heightFraction, onDismiss: onDismiss, sheetContent: content))
    }
    func regentFastSheet<SheetContent: View>(isPresented: Binding<Bool>, heightFraction: CGFloat = 1.0, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> SheetContent) -> some View {
        modifier(RegentFastBoolSheetModifier(isPresented: isPresented, heightFraction: heightFraction, onDismiss: onDismiss, sheetContent: content))
    }
}

struct RegentEmblem: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width / 5, rect.height / 3), origin = CGPoint(x: rect.midX - unit * 2.5, y: rect.midY - unit * 1.5)
        var path = Path()
        for row in 0..<3 {
            for col in 0..<5 where row > 0 || col.isMultiple(of: 2) {
                path.addRect(CGRect(x: origin.x + CGFloat(col) * unit, y: origin.y + CGFloat(row) * unit, width: unit, height: unit).insetBy(dx: unit * 0.025, dy: unit * 0.025))
            }
        }
        return path
    }
}

struct RegentEmptyState: View {
    let title, detail, actionTitle: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: RegentSpacing.md) {
            Text(title).font(.regentDisplay(24)).foregroundStyle(.regentText).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text(detail).font(.regentBody(16)).lineSpacing(1.2).foregroundStyle(.regentKeyMuted)
                .multilineTextAlignment(.center).frame(maxWidth: 300).fixedSize(horizontal: false, vertical: true).bodyFadeEntrance()
            Button(actionTitle, action: action).buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                .padding(.top, RegentSpacing.sm).controlEntrance(delay: 0.07)
        }.frame(maxWidth: .infinity).padding(RegentSpacing.lg)
    }
}

// MARK: - Grouped Lists & Surfaces

struct RegentSection<Content: View, Header: View, Footer: View>: View {
    @Environment(\.regentChapter) private var chapter
    private let content: Content, header: Header, footer: Footer
    private var boxed = true
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) { self.content = content(); self.header = header(); self.footer = footer() }
    func unboxed() -> Self { var copy = self; copy.boxed = false; return copy }
    var body: some View {
        Section { content } header: { header.regentEyebrowStyle(14) } footer: { footer.font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted) }
            .listRowBackground(boxed ? Color.regentSurface : Color.clear).listRowSeparatorTint(chapter.key).listSectionSeparator(.hidden)
    }
}
extension RegentSection where Header == EmptyView, Footer == EmptyView { init(@ViewBuilder content: () -> Content) { self.init(content: content, header: { EmptyView() }, footer: { EmptyView() }) } }
extension RegentSection where Footer == EmptyView { init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) { self.init(content: content, header: header, footer: { EmptyView() }) } }
extension RegentSection where Header == EmptyView { init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) { self.init(content: content, header: { EmptyView() }, footer: footer) } }
extension RegentSection where Header == Text, Footer == EmptyView {
    init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) { self.init(content: content, header: { Text(titleKey) }, footer: { EmptyView() }) }
    @_disfavoredOverload init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) { self.init(content: content, header: { Text(title) }, footer: { EmptyView() }) }
}
extension View {
    func regentGroupedList(_ backdrop: RegentBackdropStyle = .plain) -> some View { scrollContentBackground(.hidden).font(.regentBody(16)).foregroundStyle(.regentText).regentBackdrop(backdrop) }
    func regentCard(padding: CGFloat = 16) -> some View { modifier(RegentCardModifier(padding: padding)) }
    func regentDisc(_ diameter: CGFloat) -> some View { font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.regentChrome).frame(width: diameter, height: diameter).background(Color.regentTrack, in: Circle()) }
}
struct RegentCardModifier: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
        content.padding(padding).background(Color.regentSurface, in: shape).overlay(shape.strokeBorder(Color.regentBorder, lineWidth: 1))
    }
}
struct RegentDivider: View {
    enum Tone: Sendable { case rule, border }
    var tone: Tone = .rule
    var body: some View { Group { switch tone { case .rule: Rectangle().fill(.regentRule); case .border: Rectangle().fill(Color.regentBorder) } }.frame(height: RegentSpacing.hairline) }
}
struct RegentBalanceGlow: View {
    @Environment(\.regentChapter) private var chapter
    var body: some View { EllipticalGradient(colors: [chapter.glow.opacity(RegentOpacity.balanceGlowPeak), .clear]).opacity(RegentOpacity.balanceGlowRest).frame(width: 360, height: 200).allowsHitTesting(false).accessibilityHidden(true) }
}
struct RegentHairlines<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { Group(subviews: content) { rows in VStack(spacing: 0) { ForEach(rows) { row in if row.id != rows.first?.id { RegentDivider(tone: .rule) }; row } } } }
}
struct RegentFactRow<Value: View>: View {
    let label: String; @ViewBuilder let value: Value
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.md) { labelText; Spacer(minLength: 0); value.multilineTextAlignment(.trailing) }
            VStack(alignment: .leading, spacing: 4) { labelText; value }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 12).accessibilityElement(children: .combine)
    }
    private var labelText: some View { Text(label).font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted) }
}
extension RegentFactRow where Value == RegentFactValue { init(_ label: String, value: String, mono: Bool = false) { self.init(label: label) { RegentFactValue(text: value, mono: mono) } } }
struct RegentFactValue: View {
    let text: String, mono: Bool
    var body: some View { Text(text).font(mono ? .regentMono(13, relativeTo: .footnote) : .regentMedium(15, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
}
struct RegentPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var fillsWidth = true
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label.font(.regentSemiBold(16, relativeTo: .callout)).foregroundStyle(Color.regentOnChrome).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 48).padding(.horizontal, 24).padding(.vertical, RegentSpacing.xs)
            .background(isEnabled ? (pressed ? Color.regentChromePressed : Color.regentChrome) : Color.regentPillDone, in: Capsule())
            .contentShape(Capsule()).scaleEffect(pressed && !reduceMotion ? 0.97 : 1).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
struct RegentSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.regentSemiBold(16, relativeTo: .callout)).foregroundStyle(Color.regentChrome).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 48).padding(.horizontal, 16).padding(.vertical, RegentSpacing.xs).background(Color.regentTrack, in: Capsule())
            .contentShape(Capsule()).opacity(isEnabled ? 1 : 0.45).scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
struct RegentPressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - Privacy Boundary Pill

struct PrivacyBoundaryPill: View {
    let route: InferenceRoute
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showExplanation = false
    private var boundary: PrivacyBoundary { route.privacyBoundary }
    private var compactLabel: String {
        switch route { case .hybridAuto: "Auto · Hybrid"; case .onDeviceInkling: "On-Device"; case .cloakMac: "Cloak Desktop"; case .venice(_, _, let t): "Venice \(t.label)"; case .boundless: "Boundless MPP" }
    }
    private var pillSymbol: String {
        switch route {
        case .hybridAuto: "sparkles.rectangle.stack.fill"
        case .cloakMac: "laptopcomputer.and.iphone"
        default: boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill"
        }
    }
    private var tone: Color { boundary.leavesDevice ? chapter.key : Color.regentSuccess }

    var body: some View {
        Button { showExplanation = true } label: {
            HStack(spacing: 6) {
                Image(systemName: pillSymbol).font(.caption.weight(.semibold)).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(compactLabel).font(.regentDisplay(13, relativeTo: .caption)).lineLimit(1).minimumScaleFactor(0.8)
            }.foregroundStyle(tone).padding(.horizontal, 12).padding(.vertical, 8).background(tone.opacity(0.12), in: Capsule()).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityLabel("Privacy boundary: \(boundary.badge)")
        .accessibilityHint("Shows what data stays on your iPhone and what crosses the network.")
        .regentFastSheet(isPresented: $showExplanation, heightFraction: 0.55) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(boundary.badge, systemImage: pillSymbol).font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(tone)
                        Text(boundary.detail).font(.regentBody(16)).lineSpacing(1.2).foregroundStyle(Color.regentProse)
                        if boundary.leavesDevice {
                            Text("Regents Mobile uses ephemeral direct HTTPS (no cookies or cache). To mask your IP address, route this app through a VPN such as WireGuard or Orbot in iOS Settings. iCloud Private Relay does not cover these HTTPS requests.").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                        }
                    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding()
                }.regentBackdrop(.plain).navigationTitle("Chat privacy").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showExplanation = false } } }
            }
        }
    }
}

struct RegentCopyButton: View {
    enum Style { case icon, compactPill, labeled(String) }
    let text: String, style: Style, haptic: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var copyCount = 0
    init(_ text: String, style: Style = .icon, haptic: Bool = true) { self.text = text; self.style = style; self.haptic = haptic }
    var body: some View {
        Button { UIPasteboard.general.string = text; copied = true; copyCount += 1 } label: { labelContent }
            .buttonStyle(RegentPressScaleButtonStyle()).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: copied)
            .sensoryFeedback(.success, trigger: haptic ? copyCount : 0)
            .task(id: copyCount) { guard copyCount > 0 else { return }; do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }; copied = false }
    }
    @ViewBuilder private var labelContent: some View {
        let symbol = copied ? "checkmark" : "doc.on.doc", fg = copied ? Color.regentSuccess : Color.regentChrome
        switch style {
        case .icon: Image(systemName: symbol).font(.regentIconSmallMedium).foregroundStyle(fg).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        case .compactPill: HStack(spacing: RegentSpacing.tight) { Image(systemName: symbol).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)); Text(copied ? "Copied" : "Copy") }.font(.regentSemiBold(12, relativeTo: .caption)).foregroundStyle(fg).padding(.horizontal, RegentSpacing.sm).frame(minHeight: 36).background(Color.regentTrack, in: Capsule())
        case .labeled(let title): HStack(spacing: RegentSpacing.xs) { Text(copied ? "Copied" : title).font(.regentMono(13, relativeTo: .footnote)).lineLimit(1); Image(systemName: symbol).font(.regentIconSmallMedium).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)) }.foregroundStyle(fg)
        }
    }
}

struct RegentPillPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    var equalWidth: Bool = true, symbol: ((Option) -> String?)? = nil
    let label: (Option) -> String
    @Namespace private var indicator
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectionTicks = 0
    init(_ options: [Option], selection: Binding<Option>, equalWidth: Bool = true, symbol: ((Option) -> String?)? = nil, label: @escaping (Option) -> String) {
        self.options = options; self._selection = selection; self.equalWidth = equalWidth; self.symbol = symbol; self.label = label
    }
    var body: some View {
        Group {
            if typeSize.isAccessibilitySize && options.count > 2 { LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: RegentSpacing.compact) { ForEach(options) { pillButton(for: $0) } } }
            else { HStack(spacing: RegentSpacing.compact) { ForEach(options) { pillButton(for: $0) } } }
        }.sensoryFeedback(.selection, trigger: selectionTicks)
    }
    private func pillButton(for option: Option) -> some View {
        let isSelected = selection == option
        return Button { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { selection = option }; selectionTicks += 1 } label: {
            HStack(spacing: RegentSpacing.xs) { if let icon = symbol?(option) { Image(systemName: icon).font(.regentIconSmallMedium) }; Text(label(option)).font(.regentMedium(13, relativeTo: .footnote)).lineLimit(1).minimumScaleFactor(0.85) }
            .foregroundStyle(isSelected ? Color.regentOnChrome : Color.regentChrome).padding(.horizontal, equalWidth ? RegentSpacing.xs : RegentSpacing.content)
            .frame(maxWidth: (equalWidth || (typeSize.isAccessibilitySize && options.count > 2)) ? .infinity : nil, minHeight: 36)
            .background { if isSelected { Capsule().fill(chapter.key).matchedGeometryEffect(id: "regent-pill-picker", in: indicator) } else { Capsule().fill(Color.regentSurface) } }
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct RegentAdaptiveRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var alignment: VerticalAlignment = .center, horizontalSpacing: CGFloat = RegentSpacing.md, verticalSpacing: CGFloat = RegentSpacing.xs
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: verticalSpacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: horizontalSpacing))
        layout { leading().frame(maxWidth: .infinity, alignment: .leading); trailing() }
    }
}

// MARK: - CoreImage QR & Formatting

struct QRCodeView: View {
    let payload: String
    @Environment(\.displayScale) private var displayScale
    @State private var qrImage: UIImage?
    @State private var failedPayload: String?
    private final class Store: @unchecked Sendable {
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 16; return c }()
    }
    nonisolated private static let store = Store()
    nonisolated static func clearCache() { store.cache.removeAllObjects() }
    nonisolated private static func cacheKey(payload: String, pixelSize: Int) -> NSString { "\(pixelSize):\(payload)" as NSString }
    nonisolated private static func generateImage(payload: String, pixelSize: Int) -> UIImage? {
        let key = cacheKey(payload: payload, pixelSize: pixelSize)
        if let cached = store.cache.object(forKey: key) { return cached }
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(payload.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(CGFloat(pixelSize) / max(1, output.extent.width))), scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = store.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = UIImage(cgImage: cg); store.cache.setObject(image, forKey: key); return image
    }
    var body: some View {
        GeometryReader { proxy in
            let pixelSize = max(120, Int((max(120, min(proxy.size.width, proxy.size.height)) * displayScale).rounded()))
            let key = Self.cacheKey(payload: payload, pixelSize: pixelSize), displayed = qrImage ?? Self.store.cache.object(forKey: key)
            Group {
                if let displayed { Image(uiImage: displayed).interpolation(.none).resizable().scaledToFit().padding(RegentSpacing.cardInset).background(Color.regentChrome).clipShape(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)) }
                else if failedPayload == payload { ContentUnavailableView("QR Unavailable", systemImage: "qrcode") }
                else { RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous).fill(Color.regentSurface).overlay { ProgressView().regentAccentTint() } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).task(id: "\(pixelSize):\(payload)") {
                if let cached = Self.store.cache.object(forKey: key) { qrImage = cached; failedPayload = nil; return }
                let generated = await Task.detached(priority: .userInitiated) { Self.generateImage(payload: payload, pixelSize: pixelSize) }.value
                if !Task.isCancelled { qrImage = generated; failedPayload = generated == nil ? payload : nil }
            }
        }
    }
}
enum ByteFormatters {
    static func formatBytes(_ bytes: Int64) -> String {
        let c = max(0, bytes); if c >= 1_000_000_000 { return String(format: "%.2f GB", ((Double(c) / 1_000_000_000) * 100).rounded() / 100) }
        let mb = Double(c) / 1_000_000; return mb >= 10 ? String(format: "%.0f MB", mb.rounded()) : String(format: "%.1f MB", (mb * 10).rounded() / 10)
    }
}
