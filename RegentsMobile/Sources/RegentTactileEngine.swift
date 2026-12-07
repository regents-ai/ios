import CoreHaptics
import LocalAuthentication
import RegentsCore
import SwiftUI
import UIKit

// MARK: - CoreHaptics Tactile Engine (Zero Cold-Launch Overhead)

/// Lazily initializes CoreHaptics on first tactile cue so cold launch stays untouched,
/// gracefully falling back to UIFeedbackGenerator on Simulator or devices without CHHapticEngine.
@MainActor
final class RegentHapticEngine {
    static let shared = RegentHapticEngine()

    private var engine: CHHapticEngine?
    private var supportsHaptics: Bool?

    private init() {}

    private func preparedEngine() -> CHHapticEngine? {
        if supportsHaptics == nil {
            supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        }
        guard supportsHaptics == true else { return nil }
        if let engine {
            try? engine.start()
            return engine
        }
        do {
            let created = try CHHapticEngine()
            created.isAutoShutdownEnabled = true
            created.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    try? self?.engine?.start()
                }
            }
            created.stoppedHandler = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.engine = nil
                }
            }
            try created.start()
            engine = created
            return created
        } catch {
            supportsHaptics = false
            return nil
        }
    }

    /// Subtle rising mechanical detent as the user drags across signing thresholds.
    func playSlideDetent(progress: Double) {
        let clamped = min(max(progress, 0.0), 1.0)
        let intensity = Float(0.32 + clamped * 0.52)
        let sharpness = Float(0.35 + clamped * 0.55)
        guard let engine = preparedEngine() else {
            let gen = UIImpactFeedbackGenerator(style: clamped > 0.7 ? .medium : .light)
            gen.impactOccurred(intensity: CGFloat(intensity))
            return
        }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: 0
        )
        play(events: [event], on: engine)
    }

    /// Crisp tactile vault lock-in when crossing the slide-to-sign commit threshold.
    func playSignatureLock() {
        guard let engine = preparedEngine() else {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            return
        }
        let lock = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.92),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85),
            ],
            relativeTime: 0
        )
        play(events: [lock], on: engine)
    }

    /// Two-beat cryptographic settlement chord when an on-chain transaction confirms.
    func playTransactionConfirmed() {
        guard let engine = preparedEngine() else {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        }
        let first = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.72),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65),
            ],
            relativeTime: 0
        )
        let second = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.90),
            ],
            relativeTime: 0.11
        )
        let warmTail = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25),
            ],
            relativeTime: 0.12,
            duration: 0.14
        )
        play(events: [first, second, warmTail], on: engine)
    }

    /// Light damped recoil when a drag cancels before reaching threshold.
    func playCancelSnapBack() {
        guard let engine = preparedEngine() else {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.45)
            return
        }
        let recoil = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25),
            ],
            relativeTime: 0
        )
        play(events: [recoil], on: engine)
    }

    /// Crisp micro-tick for privacy shield & quick-filter toggles.
    func playPrivacyToggle() {
        guard let engine = preparedEngine() else {
            UISelectionFeedbackGenerator().selectionChanged()
            return
        }
        let click = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.55),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.80),
            ],
            relativeTime: 0
        )
        play(events: [click], on: engine)
    }

    private func play(events: [CHHapticEvent], on engine: CHHapticEngine) {
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Best-effort tactile enhancement; never disrupt functional flows.
        }
    }
}

// MARK: - Biometric Signing Gate (Face ID / Touch ID / Device Passcode)

enum RegentBiometricError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            "Authentication cancelled before signing."
        case .failed(let detail):
            detail
        }
    }
}

enum RegentBiometricGate {
    /// Authenticates the device owner via Face ID / Touch ID / Passcode when required.
    /// Automatically proceeds when no device passcode is configured (e.g. Simulator).
    static func authorize(reason: String, required: Bool) async throws {
        guard required else { return }
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var canEvalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &canEvalError) else {
            // If device has no passcode/biometrics enrolled (such as Simulator), allow signing rather than hard-locking.
            if let code = canEvalError.flatMap({ LAError.Code(rawValue: $0.code) }),
               code == .passcodeNotSet || code == .biometryNotEnrolled || code == .biometryNotAvailable {
                return
            }
            throw RegentBiometricError.failed(canEvalError?.localizedDescription ?? "Device authentication is unavailable.")
        }
        do {
            let verified = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            if !verified {
                throw RegentBiometricError.cancelled
            }
        } catch let error as LAError where error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
            throw RegentBiometricError.cancelled
        } catch {
            throw RegentBiometricError.failed(error.localizedDescription)
        }
    }

    /// Human-readable label for the hardware biometric available on this device.
    static var hardwareLabel: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    static var hardwareSymbol: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.shield"
        }
    }
}

// MARK: - 1:1 Tactile Slide-to-Sign Physical Payment Control

/// Direct-manipulation physical slider for irreversible on-chain USDC signing:
/// - Track phase: strict 1:1 finger tracking (zero spring lag) with elastic rubber-band past limits and rising CoreHaptics detents.
/// - Release phase: distance OR high-velocity flick commits, locking into Face ID + signing state and choreographing confirmation.
/// - Accessibility: VoiceOver & Reduce Motion present an accessible direct-confirm button with zero drag barrier.
struct RegentSlideToSignControl: View {
    enum Phase: Equatable {
        case ready
        case signing
        case confirmed
    }

    let label: String
    let biometricEnabled: Bool
    let isDisabled: Bool
    let phase: Phase
    let onCommit: () -> Void

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var lastDetentStep = 0

    private let thumbSize = RegentSpacing.slideThumb
    private let trackHeight = RegentSpacing.slideTrackHeight
    private let trackInset = RegentSpacing.xxs

    var body: some View {
        if reduceMotion || voiceOver {
            accessibleDirectButton
        } else {
            sliderControl
        }
    }

    private var accessibleDirectButton: some View {
        Button {
            guard phase == .ready, !isDisabled else { return }
            RegentHapticEngine.shared.playSignatureLock()
            onCommit()
        } label: {
            HStack(spacing: RegentSpacing.compact) {
                switch phase {
                case .ready:
                    Image(systemName: biometricEnabled ? RegentBiometricGate.hardwareSymbol : "signature")
                        .font(.regentIconMedium)
                    Text(label)
                case .signing:
                    ProgressView()
                        .tint(Color.regentOnChrome)
                    Text("Signing…")
                case .confirmed:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.regentIconMedium)
                    Text("Confirmed")
                }
            }
        }
        .buttonStyle(RegentPrimaryButtonStyle())
        .disabled(isDisabled || phase != .ready)
        .accessibilityHint("Authenticates and signs this Base USDC transaction.")
    }

    private var sliderControl: some View {
        GeometryReader { proxy in
            let maxTravel = max(1, proxy.size.width - thumbSize - trackInset * 2)
            let effectiveOffset: CGFloat = switch phase {
            case .ready: dragOffset
            case .signing, .confirmed: maxTravel
            }
            let progress = min(max(Double(effectiveOffset / maxTravel), 0), 1)
            let totalWidth = max(1, proxy.size.width)
            let fillScale = min(1, max((thumbSize + trackInset * 2) / totalWidth, (effectiveOffset + thumbSize + trackInset * 2) / totalWidth))

            ZStack(alignment: .leading) {
                // Base dark track
                Color.clear
                    .regentTrackCapsule()

                // Live linked progress fill trail (composite-only scaleX — zero 120Hz layout passes during drag)
                Capsule()
                    .fill(
                        phase == .confirmed
                            ? Color.regentTintFill(Color.regentSuccess)
                            : chapter.key.opacity(RegentOpacity.slideTrackFill + progress * RegentOpacity.slideTrackFill)
                    )
                    .scaleEffect(x: fillScale, y: 1, anchor: .leading)
                    .clipShape(Capsule())

                // Center instruction label fading smoothly as thumb approaches
                HStack(spacing: RegentSpacing.xs) {
                    if phase == .confirmed {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.regentSuccess)
                        Text("Confirmed on Base")
                            .foregroundStyle(Color.regentSuccess)
                    } else if phase == .signing {
                        Text("Authorizing signature…")
                            .foregroundStyle(Color.regentChrome)
                    } else {
                        Text(label)
                            .foregroundStyle(Color.regentChrome)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.right.2")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(.regentAccent)
                    }
                }
                .font(.regentDisplay(14, relativeTo: .callout))
                .frame(maxWidth: .infinity)
                .padding(.leading, phase == .ready ? thumbSize : RegentSpacing.md)
                .padding(.trailing, phase == .ready ? RegentSpacing.md : thumbSize)
                .opacity(phase == .ready ? max(RegentOpacity.fadedLabel, 1.0 - progress * 1.15) : 1.0)
                .allowsHitTesting(false)

                // Direct-manipulation draggable thumb
                Circle()
                    .fill(phase == .confirmed ? Color.regentSuccess : Color.regentChrome)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay {
                        Group {
                            switch phase {
                            case .ready:
                                Image(systemName: biometricEnabled ? RegentBiometricGate.hardwareSymbol : "arrow.right")
                                    .font(.regentIconAction)
                                    .foregroundStyle(Color.regentOnChrome)
                                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            case .signing:
                                ProgressView()
                                    .tint(Color.regentOnChrome)
                            case .confirmed:
                                Image(systemName: "checkmark")
                                    .font(.regentIconAction)
                                    .foregroundStyle(Color.regentOnChrome)
                            }
                        }
                    }
                    .scaleEffect(isDragging && !reduceMotion ? 1.04 : 1.0)
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: isDragging)
                    .offset(x: trackInset + effectiveOffset)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard phase == .ready, !isDisabled else { return }
                                if !isDragging {
                                    isDragging = true
                                    lastDetentStep = 0
                                }
                                let raw = value.translation.width
                                // Strict 1:1 tracking inside bounds, damped rubber-band past limits.
                                let clamped: CGFloat
                                if raw < 0 {
                                    clamped = raw * 0.14
                                } else if raw > maxTravel {
                                    clamped = maxTravel + (raw - maxTravel) * 0.14
                                } else {
                                    clamped = raw
                                }
                                dragOffset = clamped

                                let p = Double(min(max(clamped / maxTravel, 0), 1))
                                let step = detentStep(for: p)
                                if step != lastDetentStep {
                                    lastDetentStep = step
                                    if step > 0 {
                                        RegentHapticEngine.shared.playSlideDetent(progress: p)
                                    }
                                }
                            }
                            .onEnded { value in
                                guard phase == .ready, !isDisabled else {
                                    isDragging = false
                                    return
                                }
                                isDragging = false
                                let p = Double(min(max(dragOffset / maxTravel, 0), 1))
                                let predicted = value.predictedEndTranslation.width
                                let committed = p >= 0.84 || (p >= 0.62 && predicted >= maxTravel * 1.05)

                                if committed {
                                    RegentHapticEngine.shared.playSignatureLock()
                                    withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                                        dragOffset = maxTravel
                                    }
                                    onCommit()
                                } else {
                                    if p > 0.12 {
                                        RegentHapticEngine.shared.playCancelSnapBack()
                                    }
                                    withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) {
                                        dragOffset = 0
                                    }
                                }
                            }
                    )
            }
        }
        .frame(height: trackHeight)
        .opacity(isDisabled && phase == .ready ? RegentOpacity.disabledControl : 1.0)
        .onChange(of: phase) { _, next in
            if next == .ready {
                withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                    dragOffset = 0
                }
            } else if next == .confirmed {
                RegentHapticEngine.shared.playTransactionConfirmed()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(phase == .signing ? "Signing" : phase == .confirmed ? "Confirmed" : "Ready")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard phase == .ready, !isDisabled else { return }
            RegentHapticEngine.shared.playSignatureLock()
            onCommit()
        }
    }

    private func detentStep(for progress: Double) -> Int {
        switch progress {
        case 0.92...: 4
        case 0.72..<0.92: 3
        case 0.48..<0.72: 2
        case 0.24..<0.48: 1
        default: 0
        }
    }
}

// MARK: - Quick Amount Pills ($5, $10, $25, $50, Max)

struct RegentQuickAmountBar: View {
    let presets: [String]
    let maxAmountText: String?
    @Binding var amountText: String
    @Environment(\.regentChapter) private var chapter
    @State private var selectionTicks = 0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.compact) {
                ForEach(presets, id: \.self) { value in
                    pill(title: "$\(value)", value: value)
                }
                if let maxAmountText, !maxAmountText.isEmpty, maxAmountText != "0.00" {
                    pill(title: "Max", value: maxAmountText)
                }
            }
            .padding(.vertical, RegentSpacing.xxxs)
        }
        .sensoryFeedback(.selection, trigger: selectionTicks)
    }

    private func pill(title: String, value: String) -> some View {
        let selected = amountText == value
        return Button {
            amountText = value
            selectionTicks += 1
        } label: {
            Text(title)
                .font(.regentMono(13, relativeTo: .footnote))
                .foregroundStyle(selected ? Color.regentOnChrome : Color.regentChrome)
                .padding(.horizontal, RegentSpacing.cardInset)
                .frame(minHeight: 34)
                .background(selected ? chapter.key : Color.regentTrack, in: Capsule())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
    }
}

// MARK: - Live 120Hz GPU Streaming Cadence Indicator

struct LiveTokenPulseView: View {
    let label: String
    let tokPerSec: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        HStack(spacing: RegentSpacing.xs) {
            if reduceMotion {
                Circle()
                    .fill(chapter.key)
                    .frame(width: 6, height: 6)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate * 5.2
                    HStack(spacing: RegentSpacing.xxxs) {
                        ForEach(0..<3, id: \.self) { bar in
                            let wave = 0.35 + 0.65 * (0.5 + 0.5 * sin(t + Double(bar) * 1.15))
                            Capsule()
                                .fill(chapter.key)
                                .frame(width: 2.5, height: 12)
                                .scaleEffect(y: 0.33 + CGFloat(wave) * 0.67, anchor: .center)
                        }
                    }
                    .frame(height: 12)
                }
            }
            Text(label)
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(.regentAccent)
            if let tokPerSec, tokPerSec > 0.1 {
                Text(String(format: "%.1f tok/s", tokPerSec))
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, RegentSpacing.sm)
        .padding(.vertical, RegentSpacing.xxs)
        .background(Color.regentTintFill(chapter.key), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Asymmetric Hold-to-Confirm Destructive Control (1.4s Linear Fill, 160ms Snap-Back)

/// Prevents accidental slips on destructive actions using a GPU-composited leading capsule fill
/// (1.4s linear hold + rising CoreHaptics pulse, 160ms `RegentMotion.snappy` snap-back on early release).
/// Automatically degrades to a direct confirmation button under VoiceOver or Reduce Motion.
struct RegentHoldToConfirmButton: View {
    let title: String
    let holdingTitle: String
    let symbol: String
    var tone: Color = .regentError
    var holdDuration: Double = 1.4
    var isWorking: Bool = false
    var isDisabled: Bool = false
    let onConfirm: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @State private var isHolding = false
    @State private var fillProgress: CGFloat = 0
    @State private var holdTask: Task<Void, Never>?

    private var useDirectButton: Bool {
        reduceMotion || voiceOver
    }

    var body: some View {
        if useDirectButton {
            Button(role: .destructive) {
                guard !isWorking, !isDisabled else { return }
                RegentHapticEngine.shared.playSignatureLock()
                onConfirm()
            } label: {
                buttonLabel(active: false)
            }
            .buttonStyle(RegentPressScaleButtonStyle())
            .disabled(isWorking || isDisabled)
            .accessibilityHint("Triggers immediately because Reduce Motion or VoiceOver is enabled.")
        } else {
            ZStack {
                Capsule()
                    .fill(Color.regentSurface)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                tone.opacity(isHolding ? RegentOpacity.disabledControl : RegentOpacity.slideTrackFill),
                                lineWidth: RegentSpacing.hairline
                            )
                    )

                // GPU-composited leading fill (scaleX only — zero per-frame layout pass)
                Capsule()
                    .fill(tone.opacity(RegentOpacity.slideTrackFill))
                    .scaleEffect(x: fillProgress, y: 1, anchor: .leading)
                    .clipShape(Capsule())
                    .allowsHitTesting(false)

                buttonLabel(active: isHolding)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Capsule())
            .scaleEffect(isHolding ? 0.97 : 1.0)
            .animation(RegentMotion.snappy, value: isHolding)
            .opacity((isDisabled || isWorking) ? RegentOpacity.disabledControl : 1.0)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isWorking, !isDisabled else { return }
                        let outOfBounds = abs(value.translation.width) > 48 || abs(value.translation.height) > 48
                        if outOfBounds {
                            cancelHold()
                            return
                        }
                        if !isHolding {
                            startHold()
                        }
                    }
                    .onEnded { _ in
                        if isHolding {
                            cancelHold()
                        }
                    }
            )
            .onDisappear { cancelHold(playHaptic: false) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityHint("Hold to confirm destructive action.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                guard !isWorking, !isDisabled else { return }
                RegentHapticEngine.shared.playSignatureLock()
                onConfirm()
            }
        }
    }

    private func buttonLabel(active: Bool) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            if isWorking {
                ProgressView().tint(tone)
            } else {
                Image(systemName: symbol)
                    .font(.regentIconMedium)
            }
            Text(active ? holdingTitle : title)
                .font(.regentSemiBold(15, relativeTo: .callout))
        }
        .foregroundStyle(tone)
        .padding(.horizontal, RegentSpacing.md)
    }

    private func startHold() {
        holdTask?.cancel()
        isHolding = true
        RegentHapticEngine.shared.playSlideDetent(progress: 0.25)
        withAnimation(.linear(duration: holdDuration)) {
            fillProgress = 1.0
        }
        holdTask = Task { @MainActor in
            let halfDelay = UInt64((holdDuration * 0.5) * 1_000_000_000)
            let restDelay = UInt64((holdDuration * 0.5) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: halfDelay)
            guard !Task.isCancelled, isHolding else { return }
            RegentHapticEngine.shared.playSlideDetent(progress: 0.72)
            try? await Task.sleep(nanoseconds: restDelay)
            guard !Task.isCancelled, isHolding else { return }
            isHolding = false
            RegentHapticEngine.shared.playSignatureLock()
            onConfirm()
            withAnimation(RegentMotion.snappy) {
                fillProgress = 0
            }
        }
    }

    private func cancelHold(playHaptic: Bool = true) {
        holdTask?.cancel()
        holdTask = nil
        let wasHolding = isHolding
        isHolding = false
        if wasHolding, playHaptic {
            RegentHapticEngine.shared.playCancelSnapBack()
        }
        withAnimation(RegentMotion.snappy) {
            fillProgress = 0
        }
    }
}
