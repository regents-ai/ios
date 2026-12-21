import RegentsCore
import SwiftUI

struct AgentSpendPolicySheet: View {
    let initialPolicy: RegentSpendPolicy
    var hideBalances = false
    let onSave: (RegentSpendPolicy) async throws -> RegentSpendPolicy

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var draft: RegentSpendPolicy
    @State private var dailyCapText: String
    @State private var faceIDThresholdText: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var presetTick = 0

    init(policy: RegentSpendPolicy, hideBalances: Bool = false, onSave: @escaping (RegentSpendPolicy) async throws -> RegentSpendPolicy) {
        self.initialPolicy = policy; self.hideBalances = hideBalances; self.onSave = onSave; _draft = State(initialValue: policy)
        _dailyCapText = State(initialValue: Self.editableString(for: policy.dailyAutoApproveLimitUSDC))
        _faceIDThresholdText = State(initialValue: Self.editableString(for: policy.faceIDThresholdUSDC))
    }

    private static func editableString(for amount: BaseUSDC) -> String {
        amount.microUnits.isMultiple(of: 1_000_000)
            ? String(amount.microUnits / 1_000_000)
            : amount.formattedUserInput()
    }
    private var hasUnsavedChanges: Bool {
        draft.dailyAutoApproveLimitUSDC != initialPolicy.dailyAutoApproveLimitUSDC || draft.faceIDThresholdUSDC != initialPolicy.faceIDThresholdUSDC || draft.isPaused != initialPolicy.isPaused
    }
    private var inputValidationError: String? {
        guard let dailyCap = BaseUSDC.parseUserAmount(dailyCapText, allowZero: true) else { return "Enter a valid non-negative daily USDC cap." }
        guard let faceIDThreshold = BaseUSDC.parseUserAmount(faceIDThresholdText, allowZero: true) else { return "Enter a valid non-negative Face ID threshold." }
        if faceIDThreshold > dailyCap {
            return "\(RegentBiometricGate.hardwareLabel) threshold cannot exceed the daily auto-approve cap."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.section) {
                    subjectAndRuleCard
                    dailyMeterCard
                    presetSelectorSection.disabled(isSaving)
                    customThresholdsCard.disabled(isSaving)
                    pauseControlCard.disabled(isSaving)
                    liveGuardrailPreviewCard
                    if let error = inputValidationError ?? errorMessage {
                        Text(error).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentError).fixedSize(horizontal: false, vertical: true)
                    }
                    Button { Task { await savePolicy() } } label: {
                        HStack(spacing: RegentSpacing.compact) {
                            if isSaving { ProgressView().controlSize(.small).tint(Color.regentOnChrome) }
                            Text(isSaving ? "Saving Guardrails…" : "Save Guardrails")
                        }
                    }.buttonStyle(RegentPrimaryButtonStyle()).disabled(isSaving || inputValidationError != nil || !hasUnsavedChanges)
                }.padding(.horizontal, RegentSpacing.md).padding(.top, RegentSpacing.sm).padding(.bottom, RegentSpacing.bottomClearance)
            }
            .regentBackdrop(.plain).navigationTitle("Spend Guardrails").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                    RegentHelpButton(topic: .spendPolicy).disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .onChange(of: dailyCapText) { _, _ in errorMessage = nil }
            .onChange(of: faceIDThresholdText) { _, _ in errorMessage = nil }
            .onChange(of: draft.isPaused) { _, _ in errorMessage = nil }
            .sensoryFeedback(.selection, trigger: presetTick)
        }.regentSheet(detents: [.large])
    }

    private var subjectAndRuleCard: some View {
        let statusTone: Color = draft.isPaused ? .regentWarning : ((draft.dailyAutoApproveLimitUSDC == .zero || draft.faceIDThresholdUSDC == .zero) ? chapter.key : .regentSuccess)
        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.compact) {
                HStack(spacing: RegentSpacing.sm) {
                    Image(systemName: draft.subjectKind.systemSymbol).font(.regentIconMedium).foregroundStyle(statusTone)
                        .frame(width: 36, height: 36).background(Color.regentTintFill(statusTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text(draft.subjectName).font(.regentDisplay(18, relativeTo: .headline)).foregroundStyle(Color.regentChrome).fixedSize(horizontal: false, vertical: true)
                        Text(draft.subjectKind.displayLabel).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                    }
                }
            } trailing: {
                HStack(spacing: RegentSpacing.xxs) {
                    Circle().fill(statusTone).frame(width: 6, height: 6)
                    Text(draft.isPaused ? "Paused" : "Active").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(statusTone).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }.padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xxs).background(Color.regentTintFill(statusTone), in: Capsule())
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: draft.isPaused)
            }
            RegentDivider(tone: .border)
            Text(draft.humanRuleSummary).font(.regentMedium(15, relativeTo: .subheadline)).foregroundStyle(Color.regentProse)
                .contentTransition(.opacity).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: draft.humanRuleSummary).fixedSize(horizontal: false, vertical: true)
        }.regentCard(padding: RegentSpacing.md)
    }

    private var dailyMeterCard: some View {
        let fraction = draft.dailyUtilizationFraction
        let barTone: Color = (draft.isPaused || fraction >= 0.85) ? .regentWarning : chapter.key
        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxs) {
                Text("Today’s Auto-Approve Meter").regentEyebrowStyle(13)
            } trailing: {
                Text(hideBalances ? "•••• / •••• USDC" : "\(draft.spentTodayUSDC.formattedUSD) / \(draft.dailyAutoApproveLimitUSDC.formattedUSD)")
                    .font(.regentMono(13, relativeTo: .footnote)).foregroundStyle(Color.regentChrome).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
            }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.regentTrack)
                Capsule().fill(barTone).scaleEffect(x: fraction > 0 ? max(0.03, fraction) : 0, y: 1, anchor: .leading).clipShape(Capsule())
                    .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: fraction)
                    .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: draft.isPaused)
            }.frame(height: 10).accessibilityLabel("Daily auto-approve utilization").accessibilityValue("\(Int((fraction * 100).rounded())) percent used")
            RegentAdaptiveRow(horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxs) {
                Text(remainingSummaryText).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
            } trailing: { Text("Resets 00:00 UTC").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted) }
        }.regentCard(padding: RegentSpacing.md)
    }

    private var remainingSummaryText: String {
        if draft.isPaused { return "Spending is paused" }
        if hideBalances { return "Remaining today: ••••" }
        return draft.dailyAutoApproveLimitUSDC == .zero ? "Auto-approve disabled" : "\(draft.remainingDailyAutoApproveUSDC.formattedUSD) left before Face ID"
    }

    private var presetSelectorSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            Text("Quick Presets").regentEyebrowStyle(13)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: RegentSpacing.compact) { ForEach(RegentSpendPolicy.Preset.allPresets) { presetPill($0) } }.padding(.vertical, RegentSpacing.xxxs)
            }
        }
    }

    private func presetPill(_ preset: RegentSpendPolicy.Preset) -> some View {
        let selected = !draft.isPaused && draft.dailyAutoApproveLimitUSDC == preset.dailyAutoApproveLimitUSDC && draft.faceIDThresholdUSDC == preset.faceIDThresholdUSDC
        return Button {
            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                draft.dailyAutoApproveLimitUSDC = preset.dailyAutoApproveLimitUSDC; draft.faceIDThresholdUSDC = preset.faceIDThresholdUSDC; draft.isPaused = false
                dailyCapText = Self.editableString(for: preset.dailyAutoApproveLimitUSDC); faceIDThresholdText = Self.editableString(for: preset.faceIDThresholdUSDC)
            }; presetTick += 1
        } label: {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(preset.title).font(.regentSemiBold(14, relativeTo: .subheadline)).foregroundStyle(selected ? Color.regentOnChrome : Color.regentChrome)
                Text(preset.subtitle).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(selected ? Color.regentOnChrome : Color.regentTextMuted)
            }.padding(.horizontal, RegentSpacing.content).padding(.vertical, RegentSpacing.sm).frame(minHeight: 48)
                .background(selected ? chapter.key : Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var customThresholdsCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            Text("Custom Limits (Base USDC)").regentEyebrowStyle(13)
            RegentHairlines {
                SpendLimitRow(title: "Daily auto-approve cap", hint: "Max per 24h without Face ID", accessibilityLabel: "Daily auto-approve limit in USDC", text: $dailyCapText) { parsed in
                    draft.dailyAutoApproveLimitUSDC = parsed
                }
                SpendLimitRow(title: "\(RegentBiometricGate.hardwareLabel) above", hint: "Single transfer trigger", accessibilityLabel: "Face ID threshold in USDC", text: $faceIDThresholdText) { draft.faceIDThresholdUSDC = $0 }
            }
            if draft.faceIDThresholdUSDC > draft.dailyAutoApproveLimitUSDC {
                Text("Requests above your daily cap always require \(RegentBiometricGate.hardwareLabel). Saving will cap the single-transfer trigger at \(draft.dailyAutoApproveLimitUSDC.formattedUSD).")
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.regentCard(padding: RegentSpacing.md)
    }

    private var pauseControlCard: some View {
        Toggle(isOn: $draft.isPaused) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Label("Pause all spending", systemImage: draft.isPaused ? "pause.circle.fill" : "pause.circle")
                    .font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(draft.isPaused ? Color.regentWarning : Color.regentChrome)
                Text("Instant kill switch. Blocks every autonomous transfer immediately.").font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
            }
        }.regentAccentTint().onChange(of: draft.isPaused) { _, _ in RegentHapticEngine.shared.playPrivacyToggle() }.regentCard(padding: RegentSpacing.md)
    }

    private var liveGuardrailPreviewCard: some View {
        let samples = [2_000_000, 10_000_000, 50_000_000].map { BaseUSDC(microUnits: $0) }
        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Live Guardrail Check").regentEyebrowStyle(13)
            RegentHairlines {
                ForEach(samples, id: \.microUnits) { amount in
                    HStack {
                        Text("\(amount.formattedUSD) request").font(.regentMono(13, relativeTo: .footnote)).foregroundStyle(Color.regentProse).monospacedDigit()
                        Spacer(minLength: RegentSpacing.xs); decisionBadge(draft.evaluate(amountUSDC: amount))
                    }.padding(.vertical, RegentSpacing.compact)
                }
            }
        }.regentCard(padding: RegentSpacing.md)
    }

    private func decisionBadge(_ decision: SpendPolicyDecision) -> some View {
        let (label, tone): (String, Color) = switch decision {
        case .autoApprove: ("Auto-approve", .regentSuccess); case .requireFaceID: ("Requires \(RegentBiometricGate.hardwareLabel)", chapter.key); case .deny: ("Blocked", .regentError)
        }
        return Text(label).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(tone)
            .padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xxs).background(Color.regentTintFill(tone), in: Capsule())
    }

    private func savePolicy() async {
        guard !isSaving, inputValidationError == nil else { return }
        var normalized = draft
        if normalized.faceIDThresholdUSDC > normalized.dailyAutoApproveLimitUSDC {
            normalized.faceIDThresholdUSDC = normalized.dailyAutoApproveLimitUSDC
        }
        errorMessage = nil; isSaving = true; defer { isSaving = false }
        do { draft = try await onSave(normalized); RegentHapticEngine.shared.playTransactionConfirmed(); dismiss() }
        catch { errorMessage = error.localizedDescription; RegentHapticEngine.shared.playCancelSnapBack() }
    }
}

private struct SpendLimitRow: View {
    let title: String, hint: String, accessibilityLabel: String
    @Binding var text: String
    let onValidUpdate: (BaseUSDC) -> Void

    var body: some View {
        RegentAdaptiveRow(horizontalSpacing: RegentSpacing.sm, verticalSpacing: RegentSpacing.xs) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(title).font(.regentMedium(15, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome)
                Text(hint).font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
            }
        } trailing: {
            HStack(spacing: RegentSpacing.xxs) {
                Text("$").font(.regentMono(15, relativeTo: .callout)).foregroundStyle(Color.regentTextMuted)
                TextField("0", text: $text).font(.regentMono(16, relativeTo: .callout)).foregroundStyle(Color.regentChrome)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(minWidth: 64, maxWidth: 96).accessibilityLabel(accessibilityLabel)
                    .onChange(of: text) { _, v in if let parsed = BaseUSDC.parseUserAmount(v, allowZero: true) { onValidUpdate(parsed) } }
            }.padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.compact)
                .background(Color.regentTrack, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
        }.padding(.vertical, RegentSpacing.compact)
    }
}
