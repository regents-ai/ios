import RegentsCore
import SwiftUI

// MARK: - Spend Guardrails Sheet (Simple Human Rule Editor + Presets + Live Daily Meter)

/// Simple human rule editor for an agent or Cloak on Mac spending guardrail:
/// "Auto-approve up to $5/day · Face ID above $5 · Pause anytime"
/// Features quick preset pills, a live daily spend meter, fail-closed simulation preview, and instant pause.
struct AgentSpendPolicySheet: View {
    let initialPolicy: RegentSpendPolicy
    var hideBalances: Bool = false
    let onSave: (RegentSpendPolicy) async throws -> RegentSpendPolicy

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var draft: RegentSpendPolicy
    @State private var dailyCapText: String
    @State private var faceIDThresholdText: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var presetTick = 0

    init(
        policy: RegentSpendPolicy,
        hideBalances: Bool = false,
        onSave: @escaping (RegentSpendPolicy) async throws -> RegentSpendPolicy
    ) {
        self.initialPolicy = policy
        self.hideBalances = hideBalances
        self.onSave = onSave
        _draft = State(initialValue: policy)
        _dailyCapText = State(initialValue: Self.editableString(for: policy.dailyAutoApproveLimitUSDC))
        _faceIDThresholdText = State(initialValue: Self.editableString(for: policy.faceIDThresholdUSDC))
    }

    private static func editableString(for amount: BaseUSDC) -> String {
        if amount.microUnits.isMultiple(of: 1_000_000) {
            return String(amount.microUnits / 1_000_000)
        }
        return amount.decimalString
    }

    private var hasUnsavedChanges: Bool {
        draft.dailyAutoApproveLimitUSDC != initialPolicy.dailyAutoApproveLimitUSDC
            || draft.faceIDThresholdUSDC != initialPolicy.faceIDThresholdUSDC
            || draft.isPaused != initialPolicy.isPaused
    }

    private var inputValidationError: String? {
        guard BaseUSDC.parse(dailyCapText, allowZero: true) != nil else {
            return "Enter a valid non-negative daily USDC cap."
        }
        guard BaseUSDC.parse(faceIDThresholdText, allowZero: true) != nil else {
            return "Enter a valid non-negative Face ID threshold."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.section) {
                    subjectAndRuleCard
                    dailyMeterCard
                    presetSelectorSection
                    customThresholdsCard
                    pauseControlCard
                    failClosedPreviewCard

                    if let error = inputValidationError ?? errorMessage {
                        Text(error)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        Task { await savePolicy() }
                    } label: {
                        HStack(spacing: RegentSpacing.compact) {
                            if isSaving {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Color.regentOnChrome)
                            }
                            Text(isSaving ? "Saving Guardrails…" : "Save Guardrails")
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(isSaving || inputValidationError != nil || !hasUnsavedChanges)
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.top, RegentSpacing.sm)
                .padding(.bottom, RegentSpacing.bottomClearance)
            }
            .regentBackdrop(.plain)
            .navigationTitle("Spend Guardrails")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
            }
            .sensoryFeedback(.selection, trigger: presetTick)
        }
        .regentSheet(detents: [.large])
    }

    // MARK: - Subject & Plain-Language Rule Banner

    private var subjectAndRuleCard: some View {
        let statusTone: Color = if draft.isPaused {
            Color.regentWarning
        } else if draft.dailyAutoApproveLimitUSDC == .zero || draft.faceIDThresholdUSDC == .zero {
            chapter.key
        } else {
            Color.regentSuccess
        }

        let stacked = typeSize.isAccessibilitySize
        let headerLayout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.compact))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.sm))

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            headerLayout {
                HStack(spacing: RegentSpacing.sm) {
                    Image(systemName: draft.subjectKind.systemSymbol)
                        .font(.regentIconMedium)
                        .foregroundStyle(statusTone)
                        .frame(width: 36, height: 36)
                        .background(Color.regentTintFill(statusTone), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        Text(draft.subjectName)
                            .font(.regentDisplay(18, relativeTo: .headline))
                            .foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(draft.subjectKind.displayLabel)
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                }
                if !stacked {
                    Spacer(minLength: RegentSpacing.xs)
                }
                HStack(spacing: RegentSpacing.xxs) {
                    Circle()
                        .fill(statusTone)
                        .frame(width: 6, height: 6)
                    Text(draft.isPaused ? "Paused" : "Active")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(statusTone)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, RegentSpacing.sm)
                .padding(.vertical, RegentSpacing.xxs)
                .background(Color.regentTintFill(statusTone), in: Capsule())
                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: draft.isPaused)
            }

            RegentDivider(tone: .border)

            Text(draft.humanRuleSummary)
                .font(.regentMedium(15, relativeTo: .subheadline))
                .foregroundStyle(Color.regentProse)
                .contentTransition(.opacity)
                .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: draft.humanRuleSummary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .regentCard(padding: RegentSpacing.md)
    }

    // MARK: - Live Daily Spend Meter

    private var dailyMeterCard: some View {
        let fraction = draft.dailyUtilizationFraction
        let barTone: Color = if draft.isPaused {
            Color.regentWarning
        } else if fraction >= 0.85 {
            Color.regentWarning
        } else {
            chapter.key
        }

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            let stacked = typeSize.isAccessibilitySize
            let headerLayout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xxs))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: RegentSpacing.xs))

            headerLayout {
                Text("Today’s Auto-Approve Meter")
                    .regentEyebrowStyle(13)
                Spacer(minLength: 0)
                Text(meterAmountText)
                    .font(.regentMono(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentChrome)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }

            GeometryReader { proxy in
                let fillWidth = max(fraction > 0 ? 8 : 0, proxy.size.width * CGFloat(fraction))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.regentTrack)
                    Capsule()
                        .fill(barTone)
                        .frame(width: fillWidth)
                        .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: fraction)
                        .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: draft.isPaused)
                }
            }
            .frame(height: 10)
            .accessibilityLabel("Daily auto-approve utilization")
            .accessibilityValue("\(Int((fraction * 100).rounded())) percent used")

            let footerLayout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xxs))
                : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.xs))

            footerLayout {
                Text(remainingSummaryText)
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if !stacked {
                    Spacer(minLength: RegentSpacing.xs)
                }
                Text("Resets 00:00 UTC")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private var meterAmountText: String {
        if hideBalances { return "•••• / •••• USDC" }
        return "\(draft.spentTodayUSDC.formattedUSD) / \(draft.dailyAutoApproveLimitUSDC.formattedUSD)"
    }

    private var remainingSummaryText: String {
        if draft.isPaused { return "Spending is paused" }
        if hideBalances { return "Remaining today: ••••" }
        if draft.dailyAutoApproveLimitUSDC == .zero { return "Auto-approve disabled" }
        return "\(draft.remainingDailyAutoApproveUSDC.formattedUSD) left before Face ID"
    }

    // MARK: - Quick Preset Pills

    private var presetSelectorSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
            Text("Quick Presets")
                .regentEyebrowStyle(13)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: RegentSpacing.compact) {
                    ForEach(RegentSpendPolicy.Preset.allPresets) { preset in
                        presetPill(preset)
                    }
                }
                .padding(.vertical, RegentSpacing.xxxs)
            }
        }
    }

    private func presetPill(_ preset: RegentSpendPolicy.Preset) -> some View {
        let selected = !draft.isPaused
            && draft.dailyAutoApproveLimitUSDC == preset.dailyAutoApproveLimitUSDC
            && draft.faceIDThresholdUSDC == preset.faceIDThresholdUSDC

        return Button {
            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                draft.dailyAutoApproveLimitUSDC = preset.dailyAutoApproveLimitUSDC
                draft.faceIDThresholdUSDC = preset.faceIDThresholdUSDC
                draft.isPaused = false
                dailyCapText = Self.editableString(for: preset.dailyAutoApproveLimitUSDC)
                faceIDThresholdText = Self.editableString(for: preset.faceIDThresholdUSDC)
            }
            presetTick += 1
        } label: {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(preset.title)
                    .font(.regentSemiBold(14, relativeTo: .subheadline))
                    .foregroundStyle(selected ? Color.regentOnChrome : Color.regentChrome)
                Text(preset.subtitle)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(selected ? Color.regentOnChrome : Color.regentTextMuted)
            }
            .padding(.horizontal, RegentSpacing.content)
            .padding(.vertical, RegentSpacing.sm)
            .frame(minHeight: 48)
            .background(
                selected ? chapter.key : Color.regentSurface,
                in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
            )
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Custom Cap & Face ID Threshold Controls

    private var customThresholdsCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.cardInset) {
            Text("Custom Limits (Base USDC)")
                .regentEyebrowStyle(13)

            RegentHairlines {
                SpendLimitRow(
                    title: "Daily auto-approve cap",
                    hint: "Max per 24h without Face ID",
                    accessibilityLabel: "Daily auto-approve limit in USDC",
                    text: $dailyCapText
                ) { parsed in
                    draft.dailyAutoApproveLimitUSDC = parsed
                    if draft.faceIDThresholdUSDC > parsed {
                        draft.faceIDThresholdUSDC = parsed
                        faceIDThresholdText = Self.editableString(for: parsed)
                    }
                }

                SpendLimitRow(
                    title: "\(RegentBiometricGate.hardwareLabel) above",
                    hint: "Single transfer trigger",
                    accessibilityLabel: "Face ID threshold in USDC",
                    text: $faceIDThresholdText
                ) { parsed in
                    draft.faceIDThresholdUSDC = parsed
                }
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    // MARK: - Instant Pause Kill-Switch

    private var pauseControlCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Toggle(isOn: $draft.isPaused) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Label("Pause all spending", systemImage: draft.isPaused ? "pause.circle.fill" : "pause.circle")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(draft.isPaused ? Color.regentWarning : Color.regentChrome)
                    Text("Fail-closed kill switch. Blocks every autonomous transfer immediately.")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .regentAccentTint()
            .onChange(of: draft.isPaused) { _, _ in
                RegentHapticEngine.shared.playPrivacyToggle()
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    // MARK: - Live Fail-Closed Rule Check Preview

    private var failClosedPreviewCard: some View {
        let samples: [BaseUSDC] = [
            BaseUSDC(microUnits: 2_000_000),
            BaseUSDC(microUnits: 10_000_000),
            BaseUSDC(microUnits: 50_000_000),
        ]

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Live Guardrail Check")
                .regentEyebrowStyle(13)

            RegentHairlines {
                ForEach(samples, id: \.microUnits) { amount in
                    let decision = draft.evaluate(amountUSDC: amount)
                    HStack {
                        Text("\(amount.formattedUSD) request")
                            .font(.regentMono(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentProse)
                            .monospacedDigit()
                        Spacer(minLength: RegentSpacing.xs)
                        decisionBadge(decision)
                    }
                    .padding(.vertical, RegentSpacing.compact)
                }
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private func decisionBadge(_ decision: SpendPolicyDecision) -> some View {
        let (label, tone): (String, Color) = switch decision {
        case .autoApprove:
            ("Auto-approve", Color.regentSuccess)
        case .requireFaceID:
            ("Requires \(RegentBiometricGate.hardwareLabel)", chapter.key)
        case .deny:
            ("Blocked", Color.regentError)
        }
        return Text(label)
            .font(.regentMono(11, relativeTo: .caption2))
            .foregroundStyle(tone)
            .padding(.horizontal, RegentSpacing.sm)
            .padding(.vertical, RegentSpacing.xxs)
            .background(Color.regentTintFill(tone), in: Capsule())
    }

    @MainActor
    private func savePolicy() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }

        do {
            let saved = try await onSave(draft)
            draft = saved
            RegentHapticEngine.shared.playTransactionConfirmed()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            RegentHapticEngine.shared.playCancelSnapBack()
        }
    }
}

private struct SpendLimitRow: View {
    let title: String
    let hint: String
    let accessibilityLabel: String
    @Binding var text: String
    let onValidUpdate: (BaseUSDC) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RegentSpacing.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: RegentSpacing.sm))

        layout {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(title)
                    .font(.regentMedium(15, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentChrome)
                Text(hint)
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: RegentSpacing.xxs) {
                Text("$")
                    .font(.regentMono(15, relativeTo: .callout))
                    .foregroundStyle(Color.regentTextMuted)
                TextField("0", text: $text)
                    .font(.regentMono(16, relativeTo: .callout))
                    .foregroundStyle(Color.regentChrome)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 64, maxWidth: 96)
                    .accessibilityLabel(accessibilityLabel)
                    .onChange(of: text) { _, newValue in
                        if let parsed = BaseUSDC.parse(newValue, allowZero: true) {
                            onValidUpdate(parsed)
                        }
                    }
            }
            .padding(.horizontal, RegentSpacing.sm)
            .padding(.vertical, RegentSpacing.compact)
            .background(Color.regentTrack, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
        }
        .padding(.vertical, RegentSpacing.compact)
    }
}
