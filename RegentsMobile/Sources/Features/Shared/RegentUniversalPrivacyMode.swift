import Foundation
import Observation
import RegentsCore
import SwiftUI

@MainActor
@Observable
final class RegentUniversalPrivacyController {
    static let storageKey = "regents.privacy.universalState.v1"

    private(set) var state: RegentUniversalPrivacyState
    private let defaults: UserDefaults
    private var allowsLiveActions = true
    private var isSyncingFromModel = false
    private var onStateApplied: ((RegentUniversalPrivacyState) -> Void)?

    init(defaults: UserDefaults = .standard, initial: RegentUniversalPrivacyState? = nil) {
        self.defaults = defaults
        if let initial { self.state = initial }
        else if let data = defaults.data(forKey: Self.storageKey),
                let decoded = try? RegentsJSON.decode(RegentUniversalPrivacyState.self, from: data) { self.state = decoded }
        else { self.state = RegentUniversalPrivacyState() }
    }

    var isPrivacyModeEnabled: Bool { get { state.isMasterEnabled } set { setMasterEnabled(newValue) } }
    var hideBalances: Bool { state.hideBalances }
    var appSwitcherCurtain: Bool { state.appSwitcherCurtain }
    var maskWidgets: Bool { state.maskWidgets }
    var cloakLocalOnly: Bool { state.cloakLocalOnly }
    var statusSummary: String { state.statusSummary }
    var activeShieldCount: Int { state.activeCount }
    var hasCustomOverrides: Bool { state.hasCustomOverrides }

    func attach(to model: AppModel) {
        allowsLiveActions = model.allowsLiveActions
        if !allowsLiveActions || defaults.data(forKey: Self.storageKey) == nil {
            state = RegentUniversalPrivacyState(
                isMasterEnabled: model.hideBalances && model.allowedConnections == .localOnly,
                hideBalances: model.hideBalances, appSwitcherCurtain: model.hideBalances,
                maskWidgets: model.hideBalances, cloakLocalOnly: model.allowedConnections == .localOnly
            )
            persist()
        } else {
            syncFromPreferences(hideBalances: model.hideBalances, allowedConnections: model.allowedConnections)
        }
        onStateApplied = { [weak model, weak self] next in
            guard let model, let self else { return }
            self.isSyncingFromModel = true
            defer { self.isSyncingFromModel = false }
            if model.hideBalances != next.hideBalances { model.hideBalances = next.hideBalances }
            // Decision 1: Keep App Switcher Curtain decoupled from Biometric App Lock so turning off
            // Privacy Mode never silently disables a user's Face ID App Lock.
            let desired: AllowedConnectionsPolicy = next.cloakLocalOnly ? .localOnly : .cloudAllowed
            if model.allowedConnections != desired { model.allowedConnections = desired }
            model.liveActivityCoordinator.syncWidgetSnapshot(from: model)
            model.liveActivityCoordinator.syncRampSettlementActivity(transactions: model.wallet.rampActivity, hideBalances: model.hideBalances || next.maskWidgets)
        }
    }

    func syncFromPreferences(hideBalances: Bool, allowedConnections: AllowedConnectionsPolicy) {
        guard !isSyncingFromModel else { return }
        let wantLocal = allowedConnections == .localOnly
        var changed = false
        if state.hideBalances != hideBalances { state.setSubsystem(.balanceShield, enabled: hideBalances); changed = true }
        if state.cloakLocalOnly != wantLocal { state.setSubsystem(.cloakLocalOnly, enabled: wantLocal); changed = true }
        if changed { persist() }
    }

    func setMasterEnabled(_ enabled: Bool) { state.setMasterEnabled(enabled); commitAndNotify() }
    func setSubsystem(_ subsystem: RegentPrivacySubsystem, enabled: Bool) { state.setSubsystem(subsystem, enabled: enabled); commitAndNotify() }
    func binding(for subsystem: RegentPrivacySubsystem) -> Binding<Bool> { Binding(get: { self.state.isEnabled(subsystem) }, set: { self.setSubsystem(subsystem, enabled: $0) }) }
    var masterBinding: Binding<Bool> { Binding(get: { self.state.isMasterEnabled }, set: { self.setMasterEnabled($0) }) }

    private func commitAndNotify() { persist(); onStateApplied?(state); RegentHapticEngine.shared.playPrivacyToggle() }
    private func persist() {
        guard allowsLiveActions else { return }
        if let data = try? RegentsJSON.encode(state) { defaults.set(data, forKey: Self.storageKey) }
    }
}

struct RegentUniversalPrivacyToggleCard: View {
    @Bindable var controller: RegentUniversalPrivacyController
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showIndividualControls = false

    private var accentTone: Color { controller.isPrivacyModeEnabled ? (controller.hasCustomOverrides ? .regentWarning : .regentSuccess) : chapter.key }

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            HStack(spacing: RegentSpacing.sm) {
                Image(systemName: controller.isPrivacyModeEnabled ? "lock.shield.fill" : "shield")
                    .font(.regentIconLarge).foregroundStyle(accentTone).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 40, height: 40).background(Color.regentTintFill(accentTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                Toggle(isOn: controller.masterBinding) {
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text("Privacy Mode").font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(Color.regentChrome)
                        Text(controller.statusSummary).font(.regentMono(12, relativeTo: .caption)).foregroundStyle(controller.isPrivacyModeEnabled ? accentTone : Color.regentTextMuted)
                    }
                }.regentAccentTint()
            }
            Text("Synchronizes Balance Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only AI routing in one switch.")
                .font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
            RegentDivider(tone: .border)
            Button {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { showIndividualControls.toggle() }
            } label: {
                HStack {
                    Text(showIndividualControls ? "Hide individual overrides" : "Customize individual shields")
                        .font(.regentMedium(13, relativeTo: .footnote)).foregroundStyle(Color.regentChrome)
                    Spacer(minLength: RegentSpacing.xs)
                    if controller.hasCustomOverrides {
                        Text("Custom").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentWarning)
                            .padding(.horizontal, RegentSpacing.compact).padding(.vertical, RegentSpacing.xxxs)
                            .background(Color.regentTintFill(Color.regentWarning), in: Capsule())
                    }
                    Image(systemName: "chevron.down").font(.regentIconSmallBold).foregroundStyle(Color.regentTextMuted).rotationEffect(.degrees(showIndividualControls ? 180 : 0))
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(RegentPressScaleButtonStyle())
            if showIndividualControls {
                RegentHairlines { ForEach(RegentPrivacySubsystem.allCases) { subsystemRow($0) } }.transition(RegentMotion.transition(reduceMotion: reduceMotion))
            }
        }.regentCard(padding: RegentSpacing.md)
    }

    private func subsystemRow(_ subsystem: RegentPrivacySubsystem) -> some View {
        Toggle(isOn: controller.binding(for: subsystem)) {
            HStack(alignment: .top, spacing: RegentSpacing.sm) {
                Image(systemName: subsystem.systemSymbol).font(.regentIconMedium)
                    .foregroundStyle(controller.state.isEnabled(subsystem) ? Color.regentSuccess : Color.regentTextMuted).frame(width: 24).padding(.top, RegentSpacing.xxxs)
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(subsystem.title).font(.regentMedium(14, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome)
                        if controller.state.overriddenSubsystems.contains(subsystem) {
                            Text("Override").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentWarning)
                        }
                    }
                    Text(subsystem.subtitle).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.regentAccentTint().padding(.vertical, RegentSpacing.sm)
    }
}

struct RegentUniversalPrivacyPill: View {
    @Bindable var controller: RegentUniversalPrivacyController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = controller.isPrivacyModeEnabled
        Button { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { controller.setMasterEnabled(!active) } } label: {
            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: active ? "lock.shield.fill" : "shield").font(.regentIconSmallBold).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(active ? "Private" : "Privacy").font(.regentMedium(12, relativeTo: .caption)).lineLimit(1)
            }
            .foregroundStyle(active ? Color.regentSuccess : Color.regentChrome).padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34)
            .background(active ? Color.regentTintFill(Color.regentSuccess) : Color.regentTrack, in: Capsule())
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityLabel(active ? "Privacy Mode on" : "Privacy Mode off")
        .accessibilityValue(controller.statusSummary)
        .accessibilityHint("Toggles Balance Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only routing together.")
    }
}
