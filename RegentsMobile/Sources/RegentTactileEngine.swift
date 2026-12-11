import CoreHaptics
import LocalAuthentication
import RegentsCore
import SwiftUI
import UIKit

@MainActor
final class RegentHapticEngine {
    static let shared = RegentHapticEngine()
    private var engine: CHHapticEngine?, supportsHaptics: Bool?
    private init() {}

    private func preparedEngine() -> CHHapticEngine? {
        if supportsHaptics == nil { supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics }
        guard supportsHaptics == true else { return nil }
        if let engine { try? engine.start(); return engine }
        do {
            let created = try CHHapticEngine(); created.isAutoShutdownEnabled = true
            created.resetHandler = { [weak self, weak created] in Task { @MainActor [weak self, weak created] in guard let self, self.engine === created else { return }; try? self.engine?.start() } }
            created.stoppedHandler = { [weak self, weak created] _ in Task { @MainActor [weak self, weak created] in guard let self, self.engine === created else { return }; self.engine = nil } }
            try created.start(); engine = created; return created
        } catch { return nil }
    }

    func playSlideDetent(progress: Double) {
        let clamped = min(max(progress, 0), 1), intensity = Float(0.32 + clamped * 0.52)
        play([transient(intensity, Float(0.35 + clamped * 0.55))]) {
            UIImpactFeedbackGenerator(style: clamped > 0.7 ? .medium : .light).impactOccurred(intensity: CGFloat(intensity))
        }
    }
    func playSignatureLock() { play([transient(0.92, 0.85)]) { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() } }
    func playCancelSnapBack() { play([transient(0.42, 0.25)]) { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.45) } }
    func playPrivacyToggle() { play([transient(0.55, 0.80)]) { UISelectionFeedbackGenerator().selectionChanged() } }
    func playTransactionConfirmed() {
        play([
            transient(0.72, 0.65, at: 0), transient(1.0, 0.90, at: 0.11),
            CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: 0.35), .init(parameterID: .hapticSharpness, value: 0.25)
            ], relativeTime: 0.12, duration: 0.14)
        ]) { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func transient(_ intensity: Float, _ sharpness: Float, at time: TimeInterval = 0) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            .init(parameterID: .hapticIntensity, value: intensity), .init(parameterID: .hapticSharpness, value: sharpness)
        ], relativeTime: time)
    }
    private func play(_ events: [CHHapticEvent], fallback: () -> Void) {
        guard let engine = preparedEngine() else { fallback(); return }
        try? engine.makePlayer(with: try CHHapticPattern(events: events, parameters: [])).start(atTime: CHHapticTimeImmediate)
    }
}

enum RegentBiometricError: LocalizedError {
    case cancelled, failed(String)
    var errorDescription: String? { switch self { case .cancelled: "Authentication cancelled before signing."; case .failed(let detail): detail } }
}

enum RegentBiometricGate {
    @discardableResult
    static func authorize(reason: String, required: Bool) async throws -> Bool {
        guard required else { return false }
        let context = LAContext(); context.localizedCancelTitle = "Cancel"; var canEvalError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &canEvalError) else {
            if let code = canEvalError.flatMap({ LAError.Code(rawValue: $0.code) }),
               [.passcodeNotSet, .biometryNotEnrolled, .biometryNotAvailable].contains(code) {
                throw RegentBiometricError.failed("Enable Face ID, Touch ID, or a device passcode in iOS Settings to authorize this action.")
            }
            throw RegentBiometricError.failed(canEvalError?.localizedDescription ?? "Device authentication is unavailable.")
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { throw RegentBiometricError.cancelled }
            return true
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            throw RegentBiometricError.cancelled
        } catch { throw RegentBiometricError.failed(error.localizedDescription) }
    }

    @MainActor static var hardwareLabel: String { CapabilityCache.shared.warmUp(); return CapabilityCache.shared.biometricKind.label }
    @MainActor static var hardwareSymbol: String { CapabilityCache.shared.warmUp(); return CapabilityCache.shared.biometricKind.symbol }
}

/// Only `.confirmed` ends the control. While `.signing` it shows progress and still takes another slide.
struct RegentSlideToSignControl: View {
    enum Phase: Equatable { case ready, signing, confirmed }
    let label: String, biometricEnabled: Bool, isDisabled: Bool, phase: Phase
    let onCommit: () -> Void

    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var gestureActive = false
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var lastDetentStep = 0

    private let thumbSize = RegentSpacing.slideThumb, trackHeight = RegentSpacing.slideTrackHeight, trackInset = RegentSpacing.xxs

    var body: some View { if reduceMotion || voiceOver { accessibleDirectButton } else { sliderControl } }

    private var accessibleDirectButton: some View {
        Button {
            guard phase != .confirmed, !isDisabled else { return }
            RegentHapticEngine.shared.playSignatureLock(); onCommit()
        } label: {
            HStack(spacing: RegentSpacing.compact) {
                switch phase {
                case .ready: Image(systemName: biometricEnabled ? RegentBiometricGate.hardwareSymbol : "signature").font(.regentIconMedium); Text(label)
                case .signing: ProgressView().tint(Color.regentOnChrome); Text("Signing…")
                case .confirmed: Image(systemName: "checkmark.circle.fill").font(.regentIconMedium); Text("Confirmed")
                }
            }
        }.buttonStyle(RegentPrimaryButtonStyle()).disabled(isDisabled || phase == .confirmed)
            .accessibilityHint("Authenticates and signs this Base USDC transaction.")
    }

    private var sliderControl: some View {
        GeometryReader { proxy in
            let maxTravel = max(1, proxy.size.width - thumbSize - trackInset * 2)
            let effectiveOffset: CGFloat = phase == .confirmed ? maxTravel : dragOffset
            let progress = min(max(Double(effectiveOffset / maxTravel), 0), 1), totalWidth = max(1, proxy.size.width)
            let fillScale = min(1, max((thumbSize + trackInset * 2) / totalWidth, (effectiveOffset + thumbSize + trackInset * 2) / totalWidth))

            ZStack(alignment: .leading) {
                Color.clear.regentTrackCapsule()
                Capsule().fill(phase == .confirmed ? Color.regentTintFill(Color.regentSuccess) : chapter.key.opacity(RegentOpacity.slideTrackFill * (1 + progress)))
                    .scaleEffect(x: fillScale, y: 1, anchor: .leading).clipShape(Capsule())
                HStack(spacing: RegentSpacing.xs) {
                    switch phase {
                    case .confirmed: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.regentSuccess); Text("Confirmed on Base").foregroundStyle(Color.regentSuccess)
                    case .signing: Text("Authorizing signature…").foregroundStyle(Color.regentChrome)
                    case .ready: Text(label).foregroundStyle(Color.regentChrome).lineLimit(1).minimumScaleFactor(0.62); Image(systemName: "chevron.right.2").font(.regentIconSmallBold).foregroundStyle(.regentAccent)
                    }
                }
                .font(.regentDisplay(14, relativeTo: .callout)).frame(maxWidth: .infinity)
                .padding(.leading, phase == .confirmed ? RegentSpacing.md : (thumbSize + trackInset + RegentSpacing.sm))
                .padding(.trailing, phase == .confirmed ? (thumbSize + trackInset + RegentSpacing.sm) : RegentSpacing.md)
                .opacity(phase == .confirmed ? 1.0 : max(RegentOpacity.fadedLabel, 1.0 - progress * 1.15)).allowsHitTesting(false)

                Circle().fill(phase == .confirmed ? Color.regentSuccess : Color.regentChrome).frame(width: thumbSize, height: thumbSize)
                    .overlay {
                        switch phase {
                        case .ready: Image(systemName: biometricEnabled ? RegentBiometricGate.hardwareSymbol : "arrow.right").font(.regentIconAction).foregroundStyle(Color.regentOnChrome).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        case .signing: ProgressView().tint(Color.regentOnChrome)
                        case .confirmed: Image(systemName: "checkmark").font(.regentIconAction).foregroundStyle(Color.regentOnChrome)
                        }
                    }
                    .scaleEffect(isDragging && !reduceMotion ? 1.04 : 1.0)
                    .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: isDragging)
                    .offset(x: trackInset + effectiveOffset)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($gestureActive) { _, state, _ in state = true }
                            .onChanged { value in
                                guard phase != .confirmed, !isDisabled else { return }
                                if !isDragging { isDragging = true; lastDetentStep = 0 }
                                let raw = value.translation.width
                                dragOffset = raw < 0 ? raw * 0.14 : (raw > maxTravel ? maxTravel + (raw - maxTravel) * 0.14 : raw)
                                let p = Double(min(max(dragOffset / maxTravel, 0), 1)), step = [0.24, 0.48, 0.72, 0.92].count { p >= $0 }
                                if step != lastDetentStep { lastDetentStep = step; if step > 0 { RegentHapticEngine.shared.playSlideDetent(progress: p) } }
                            }
                            .onEnded { value in
                                isDragging = false
                                guard phase != .confirmed, !isDisabled else {
                                    withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { dragOffset = 0 }
                                    return
                                }
                                let p = Double(min(max(dragOffset / maxTravel, 0), 1))
                                if p >= 0.84 || (p >= 0.62 && value.predictedEndTranslation.width >= maxTravel * 1.05) {
                                    RegentHapticEngine.shared.playSignatureLock()
                                    withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { dragOffset = maxTravel }
                                    onCommit()
                                    // Return the thumb to the start on the next tick so another slide can follow.
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(50))
                                        if !isDragging, dragOffset != 0 {
                                            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { dragOffset = 0 }
                                        }
                                    }
                                } else {
                                    if p > 0.12 { RegentHapticEngine.shared.playCancelSnapBack() }
                                    withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) { dragOffset = 0 }
                                }
                            }
                    )
            }
        }
        .frame(height: trackHeight).opacity(isDisabled && phase != .confirmed ? RegentOpacity.disabledControl : 1.0)
        .onChange(of: phase) { _, next in
            if next == .confirmed { RegentHapticEngine.shared.playTransactionConfirmed() }
            else if !isDragging { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { dragOffset = 0 } }
        }
        .onChange(of: isDisabled) { _, disabled in
            if disabled, phase != .confirmed {
                isDragging = false
                withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { dragOffset = 0 }
            }
        }
        .onChange(of: scenePhase) { _, next in
            if next != .active, phase != .confirmed {
                isDragging = false
                dragOffset = 0
            }
        }
        .onChange(of: gestureActive) { _, active in
            // If iOS interrupts the DragGesture without firing onEnded, snap the thumb cleanly back.
            if !active, isDragging, phase != .confirmed {
                isDragging = false
                withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) { dragOffset = 0 }
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
        .accessibilityValue(phase == .signing ? "Signing" : phase == .confirmed ? "Confirmed" : "Ready").accessibilityAddTraits(.isButton)
        .accessibilityAction { guard phase != .confirmed, !isDisabled else { return }; RegentHapticEngine.shared.playSignatureLock(); onCommit() }
    }
}

struct RegentQuickAmountBar: View {
    let presets: [String], maxAmountText: String?
    @Binding var amountText: String
    @Environment(\.regentChapter) private var chapter
    @State private var selectionTicks = 0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.compact) {
                ForEach(presets, id: \.self) { pill(title: "$\($0)", value: $0) }
                if let maxAmountText, !maxAmountText.isEmpty, maxAmountText != "0.00" { pill(title: "Max", value: maxAmountText) }
            }.padding(.vertical, RegentSpacing.xxxs)
        }.sensoryFeedback(.selection, trigger: selectionTicks)
    }

    private func pill(title: String, value: String) -> some View {
        let selected = amountText == value
        return Button { amountText = value; selectionTicks += 1 } label: {
            Text(title).font(.regentMono(13, relativeTo: .footnote)).foregroundStyle(selected ? Color.regentOnChrome : Color.regentChrome)
                .padding(.horizontal, RegentSpacing.cardInset).frame(minHeight: 34).background(selected ? chapter.key : Color.regentTrack, in: Capsule())
        }.buttonStyle(RegentPressScaleButtonStyle())
    }
}

struct LiveTokenPulseView: View {
    let label: String, tokPerSec: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        HStack(spacing: RegentSpacing.xs) {
            if reduceMotion { Circle().fill(chapter.key).frame(width: 6, height: 6) }
            else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate * 5.2
                    HStack(spacing: RegentSpacing.xxxs) {
                        ForEach(0..<3, id: \.self) { bar in
                            let wave = 0.35 + 0.65 * (0.5 + 0.5 * sin(t + Double(bar) * 1.15))
                            Capsule().fill(chapter.key).frame(width: 2.5, height: 12).scaleEffect(y: 0.33 + CGFloat(wave) * 0.67, anchor: .center)
                        }
                    }.frame(height: 12)
                }
            }
            Text(label).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(.regentAccent)
            if let tokPerSec, tokPerSec > 0.1 {
                Text(String(format: "%.1f tok/s", tokPerSec)).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).monospacedDigit()
            }
        }.padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xxs)
            .background(Color.regentTintFill(chapter.key), in: Capsule()).accessibilityElement(children: .combine)
    }
}

struct RegentHoldToConfirmButton: View {
    let title, holdingTitle, symbol: String
    var tone: Color = .regentError, holdDuration: Double = 1.4, isWorking: Bool = false, isDisabled: Bool = false
    let onConfirm: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var touchDown = false
    @State private var isHolding = false
    @State private var confirmedThisGesture = false
    @State private var fillProgress: CGFloat = 0
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        if reduceMotion || voiceOver {
            Button(role: .destructive) { guard !isWorking, !isDisabled else { return }; RegentHapticEngine.shared.playSignatureLock(); onConfirm() } label: { buttonLabel(active: false) }
                .buttonStyle(RegentPressScaleButtonStyle()).disabled(isWorking || isDisabled)
                .accessibilityHint("Triggers immediately because Reduce Motion or VoiceOver is enabled.")
        } else {
            ZStack {
                Capsule().fill(Color.regentSurface)
                    .overlay(Capsule().strokeBorder(tone.opacity(isHolding ? RegentOpacity.disabledControl : RegentOpacity.slideTrackFill), lineWidth: RegentSpacing.hairline))
                Capsule().fill(tone.opacity(RegentOpacity.slideTrackFill)).scaleEffect(x: fillProgress, y: 1, anchor: .leading).clipShape(Capsule()).allowsHitTesting(false)
                buttonLabel(active: isHolding)
            }
            .frame(maxWidth: .infinity, minHeight: 48).contentShape(Capsule()).scaleEffect(isHolding ? 0.97 : 1.0).animation(RegentMotion.snappy, value: isHolding)
            .opacity((isDisabled || isWorking) ? RegentOpacity.disabledControl : 1.0)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touchDown) { _, state, _ in state = true }
                    .onChanged { v in
                        guard !isWorking, !isDisabled, !confirmedThisGesture else {
                            if isHolding { cancelHold(playHaptic: false) }
                            return
                        }
                        if abs(v.translation.width) > 48 || abs(v.translation.height) > 48 { cancelHold(); return }
                        if !isHolding { startHold() }
                    }
                    .onEnded { _ in
                        confirmedThisGesture = false
                        if isHolding { cancelHold() }
                    }
            )
            .onChange(of: touchDown) { _, active in
                if !active {
                    confirmedThisGesture = false
                    if isHolding { cancelHold(playHaptic: false) }
                }
            }
            .onChange(of: scenePhase) { _, next in if next != .active { confirmedThisGesture = false; cancelHold(playHaptic: false) } }
            .onChange(of: isDisabled) { _, disabled in if disabled { cancelHold(playHaptic: false) } }
            .onChange(of: isWorking) { _, working in if working { cancelHold(playHaptic: false) } }
            .onDisappear { cancelHold(playHaptic: false) }
            .accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityHint("Hold to confirm destructive action.").accessibilityAddTraits(.isButton)
            .accessibilityAction { guard !isWorking, !isDisabled else { return }; RegentHapticEngine.shared.playSignatureLock(); onConfirm() }
        }
    }

    private func buttonLabel(active: Bool) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            if isWorking { ProgressView().tint(tone) } else { Image(systemName: symbol).font(.regentIconMedium) }
            Text(active ? holdingTitle : title).font(.regentSemiBold(15, relativeTo: .callout))
        }.foregroundStyle(tone).padding(.horizontal, RegentSpacing.md)
    }

    private func startHold() {
        holdTask?.cancel(); isHolding = true; RegentHapticEngine.shared.playSlideDetent(progress: 0.25)
        withAnimation(.linear(duration: holdDuration)) { fillProgress = 1.0 }
        holdTask = Task { @MainActor in
            let half = UInt64((holdDuration * 0.5) * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: half) } catch { return }
            guard !Task.isCancelled, isHolding, touchDown, !isDisabled, !isWorking, scenePhase == .active else { return }
            RegentHapticEngine.shared.playSlideDetent(progress: 0.72)
            do { try await Task.sleep(nanoseconds: half) } catch { return }
            guard !Task.isCancelled, isHolding, touchDown, !isDisabled, !isWorking, scenePhase == .active else { return }
            confirmedThisGesture = true
            isHolding = false; holdTask = nil
            RegentHapticEngine.shared.playSignatureLock(); onConfirm()
            withAnimation(RegentMotion.snappy) { fillProgress = 0 }
        }
    }

    private func cancelHold(playHaptic: Bool = true) {
        holdTask?.cancel(); holdTask = nil; let wasHolding = isHolding; isHolding = false
        if wasHolding, playHaptic { RegentHapticEngine.shared.playCancelSnapBack() }
        withAnimation(RegentMotion.snappy) { fillProgress = 0 }
    }
}
