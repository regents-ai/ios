import SwiftUI
import UIKit

/// Dedicated top-level `UIWindow` (`windowLevel = .alert + 1`) that renders `RegentPrivacyCurtainView`
/// ABOVE all presented SwiftUI `.sheet`, `.fullScreenCover`, and `.alert` modals as well as in the
/// iOS App Switcher snapshot.
///
/// A standard SwiftUI `.overlay` on `WindowGroup` renders behind UIKit modal presentations, which
/// would leave open Settings, payment approval, or QR sign-in sheets readable and interactive while
/// Face ID lock or App Switcher privacy curtain is active.
@MainActor
final class RegentPrivacyCurtainWindowController {
    private var curtainWindow: UIWindow?
    private var hostingController: UIHostingController<RegentPrivacyCurtainView>?

    func update(
        isVisible: Bool,
        isLocked: Bool,
        isAuthenticating: Bool,
        authError: String?,
        onUnlock: @escaping () -> Void
    ) {
        if !isVisible {
            dismiss()
            return
        }

        let content = RegentPrivacyCurtainView(
            isLocked: isLocked,
            isAuthenticating: isAuthenticating,
            authError: authError,
            onUnlock: onUnlock
        )

        if let hostingController, let curtainWindow {
            hostingController.rootView = content
            if curtainWindow.isHidden {
                show(curtainWindow, makeKey: isLocked)
            } else if isLocked, !curtainWindow.isKeyWindow {
                curtainWindow.makeKey()
            }
            return
        }

        guard let scene = activeWindowScene() else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level.alert + 1
        window.backgroundColor = .black

        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.accessibilityViewIsModal = true

        curtainWindow = window
        hostingController = host
        show(window, makeKey: isLocked)
    }

    func dismiss() {
        guard let window = curtainWindow else { return }
        window.isHidden = true
        window.resignKey()
        window.rootViewController = nil
        curtainWindow = nil
        hostingController = nil
        restorePrimaryKeyWindow()
    }

    private func show(_ window: UIWindow, makeKey: Bool) {
        if makeKey {
            window.makeKeyAndVisible()
        } else {
            window.isHidden = false
        }
    }

    private func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
    }

    private func restorePrimaryKeyWindow() {
        guard let scene = activeWindowScene() else { return }
        scene.windows
            .first(where: { $0 !== curtainWindow && !$0.isHidden && $0.windowLevel == .normal })?
            .makeKey()
    }
}

/// Zero-size SwiftUI bridge that binds `RegentPrivacyCurtainWindowController` to SwiftUI state
/// while keeping a fallback in-window overlay only if no `UIWindowScene` is attached yet.
struct RegentPrivacyCurtainWindowBridge: View {
    let isVisible: Bool
    let isLocked: Bool
    let isAuthenticating: Bool
    let authError: String?
    let onUnlock: () -> Void

    @State private var controller = RegentPrivacyCurtainWindowController()

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { sync() }
            .onChange(of: isVisible) { _, _ in sync() }
            .onChange(of: isLocked) { _, _ in sync() }
            .onChange(of: isAuthenticating) { _, _ in sync() }
            .onChange(of: authError) { _, _ in sync() }
            .onDisappear { controller.dismiss() }
    }

    private func sync() {
        controller.update(
            isVisible: isVisible,
            isLocked: isLocked,
            isAuthenticating: isAuthenticating,
            authError: authError,
            onUnlock: onUnlock
        )
    }
}
