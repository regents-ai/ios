import Foundation
import Observation
import RegentsCore
import SwiftUI

// MARK: - Universal Privacy Mode Controller

/// Single synchronized "Privacy Mode" controller linking:
///   1. Balance Privacy Shield (`hideBalances`)
///   2. App Switcher Curtain & Biometric Lock (`appSwitcherCurtain`)
///   3. Home & Lock Screen Widget Masking (`maskWidgets`)
///   4. Cloak Local-Only Routing (`cloakLocalOnly`)
/// Individual subsystem overrides remain preserved whenever the user customizes a shield.
@MainActor
@Observable
final class RegentUniversalPrivacyController {
    static let storageKey = "regents.privacy.universalState.v1"

    private(set) var state: RegentUniversalPrivacyState
    private let defaults: UserDefaults
    private var onStateApplied: ((RegentUniversalPrivacyState) -> Void)?

    init(defaults: UserDefaults = .standard, initial: RegentUniversalPrivacyState? = nil) {
        self.defaults = defaults
        if let initial {
            self.state = initial
        } else if let data = defaults.data(forKey: Self.storageKey),
                  let decoded = try? JSONDecoder().decode(RegentUniversalPrivacyState.self, from: data)
        {
            self.state = decoded
        } else {
            self.state = RegentUniversalPrivacyState()
        }
    }

    var isPrivacyModeEnabled: Bool {
        get { state.isMasterEnabled }
        set { setMasterEnabled(newValue) }
    }

    var hideBalances: Bool { state.hideBalances }
    var appSwitcherCurtain: Bool { state.appSwitcherCurtain }
    var maskWidgets: Bool { state.maskWidgets }
    var cloakLocalOnly: Bool { state.cloakLocalOnly }
    var statusSummary: String { state.statusSummary }
    var activeShieldCount: Int { state.activeCount }
    var hasCustomOverrides: Bool { state.hasCustomOverrides }

    /// Connects this controller to `AppModel` so toggling Privacy Mode (or any individual shield)
    /// updates Balance Privacy Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only routing together.
    func attach(to model: AppModel) {
        // Hydrate initial state from existing AppModel preferences if no persisted state exists yet.
        if defaults.data(forKey: Self.storageKey) == nil {
            let hydrated = RegentUniversalPrivacyState(
                isMasterEnabled: model.hideBalances
                    && model.requireBiometricAppLock
                    && model.allowedConnections == .localOnly,
                hideBalances: model.hideBalances,
                appSwitcherCurtain: model.requireBiometricAppLock || model.hideBalances,
                maskWidgets: model.hideBalances,
                cloakLocalOnly: model.allowedConnections == .localOnly
            )
            state = hydrated
            persist()
        }

        onStateApplied = { [weak model] next in
            guard let model else { return }
            if model.hideBalances != next.hideBalances {
                model.hideBalances = next.hideBalances
            }
            if model.requireBiometricAppLock != next.appSwitcherCurtain {
                model.requireBiometricAppLock = next.appSwitcherCurtain
            }
            let desiredConnections: AllowedConnectionsPolicy = next.cloakLocalOnly ? .localOnly : .cloudAllowed
            if model.allowedConnections != desiredConnections {
                model.allowedConnections = desiredConnections
            }
            model.liveActivityCoordinator.syncWidgetSnapshot(from: model)
        }
    }

    func setMasterEnabled(_ enabled: Bool) {
        state.setMasterEnabled(enabled)
        commitAndNotify()
    }

    func setSubsystem(_ subsystem: RegentPrivacySubsystem, enabled: Bool) {
        state.setSubsystem(subsystem, enabled: enabled)
        commitAndNotify()
    }

    func binding(for subsystem: RegentPrivacySubsystem) -> Binding<Bool> {
        Binding(
            get: { self.state.isEnabled(subsystem) },
            set: { self.setSubsystem(subsystem, enabled: $0) }
        )
    }

    var masterBinding: Binding<Bool> {
        Binding(
            get: { self.state.isMasterEnabled },
            set: { self.setMasterEnabled($0) }
        )
    }

    private func commitAndNotify() {
        persist()
        onStateApplied?(state)
        RegentHapticEngine.shared.playPrivacyToggle()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - Universal Privacy Mode Toggle Card (Settings & Control Deck)

struct RegentUniversalPrivacyToggleCard: View {
    @Bindable var controller: RegentUniversalPrivacyController

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showIndividualControls = false

    private var accentTone: Color {
        if controller.isPrivacyModeEnabled {
            return controller.hasCustomOverrides ? Color.regentWarning : Color.regentSuccess
        }
        return chapter.key
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: controller.isPrivacyModeEnabled ? "lock.shield.fill" : "shield")
                    .font(.regentIconLarge)
                    .foregroundStyle(accentTone)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 40, height: 40)
                    .background(Color.regentTintFill(accentTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                Toggle(isOn: controller.masterBinding) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Privacy Mode")
                            .font(.regentDisplay(17, relativeTo: .headline))
                            .foregroundStyle(Color.regentChrome)
                        Text(controller.statusSummary)
                            .font(.regentMono(12, relativeTo: .caption))
                            .foregroundStyle(controller.isPrivacyModeEnabled ? accentTone : Color.regentTextMuted)
                    }
                }
                .regentAccentTint()
            }

            Text("Synchronizes Balance Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only AI routing in one switch.")
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)

            RegentDivider(tone: .border)

            Button {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    showIndividualControls.toggle()
                }
            } label: {
                HStack {
                    Text(showIndividualControls ? "Hide individual overrides" : "Customize individual shields")
                        .font(.regentMedium(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentChrome)
                    Spacer(minLength: RegentSpacing.xs)
                    if controller.hasCustomOverrides {
                        Text("Custom")
                            .font(.regentMono(11, relativeTo: .caption2))
                            .foregroundStyle(Color.regentWarning)
                            .padding(.horizontal, RegentSpacing.compact)
                            .padding(.vertical, RegentSpacing.xxxs)
                            .background(Color.regentTintFill(Color.regentWarning), in: Capsule())
                    }
                    Image(systemName: "chevron.down")
                        .font(.regentIconSmallBold)
                        .foregroundStyle(Color.regentTextMuted)
                        .rotationEffect(.degrees(showIndividualControls ? 180 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(RegentPressScaleButtonStyle())

            if showIndividualControls {
                RegentHairlines {
                    ForEach(RegentPrivacySubsystem.allCases) { subsystem in
                        subsystemRow(subsystem)
                    }
                }
                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private func subsystemRow(_ subsystem: RegentPrivacySubsystem) -> some View {
        let isOverridden = controller.state.overriddenSubsystems.contains(subsystem)
        return Toggle(isOn: controller.binding(for: subsystem)) {
            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                Image(systemName: subsystem.systemSymbol)
                    .font(.regentIconMedium)
                    .foregroundStyle(controller.state.isEnabled(subsystem) ? Color.regentSuccess : Color.regentTextMuted)
                    .frame(width: 24)
                    .padding(.top, RegentSpacing.xxxs)

                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(subsystem.title)
                            .font(.regentMedium(14, relativeTo: .subheadline))
                            .foregroundStyle(Color.regentChrome)
                        if isOverridden {
                            Text("Override")
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(Color.regentWarning)
                        }
                    }
                    Text(subsystem.subtitle)
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .regentAccentTint()
        .padding(.vertical, RegentSpacing.sm)
    }
}

// MARK: - Compact Universal Privacy Mode Toolbar Pill

struct RegentUniversalPrivacyPill: View {
    @Bindable var controller: RegentUniversalPrivacyController

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = controller.isPrivacyModeEnabled
        let tone: Color = active ? Color.regentSuccess : Color.regentChrome

        Button {
            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                controller.setMasterEnabled(!active)
            }
        } label: {
            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: active ? "lock.shield.fill" : "shield")
                    .font(.regentIconSmallBold)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(active ? "Private" : "Privacy")
                    .font(.regentMedium(12, relativeTo: .caption))
                    .lineLimit(1)
            }
            .foregroundStyle(tone)
            .padding(.horizontal, RegentSpacing.sm)
            .frame(minHeight: 34)
            .background(
                active ? Color.regentTintFill(Color.regentSuccess) : Color.regentTrack,
                in: Capsule()
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityLabel(active ? "Privacy Mode on" : "Privacy Mode off")
        .accessibilityValue(controller.statusSummary)
        .accessibilityHint("Toggles Balance Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only routing together.")
    }
}
