import SwiftUI

enum RegentFieldKind: Float, Sendable {
    case rings = 1
    case arcs = 2
}

enum RegentBackdropStyle: Sendable {
    /// Flat ground, for the chat conversation and dense sheets.
    case plain
    /// Breathing corner glows, for pages that show objects or cards.
    case glows
    /// Field art at the top and bottom edges, for pages that are only type.
    case field(RegentFieldKind)
}

extension View {
    func regentBackdrop(_ style: RegentBackdropStyle) -> some View {
        background { RegentBackdrop(style: style).ignoresSafeArea() }
    }
}

struct RegentBackdrop: View {
    let style: RegentBackdropStyle

    var body: some View {
        switch style {
        case .plain:
            Color.regentBg
        case .glows:
            RegentArt(kind: 0)
        case .field(let kind):
            RegentArt(kind: kind.rawValue)
        }
    }
}

/// Glows (kind 0) and field art (kinds 1 and 2), drawn by one shader at up to 30 frames a second.
private struct RegentArt: View {
    let kind: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var start = Date.now

    // 205.2 s holds a whole number of 5.4 s field loops and 3.8 s glow breaths, so the clock wraps seamlessly.
    private static let clockWrap = 205.2

    var body: some View {
        let chapter = RegentStage.shared.chapter
        let paused = reduceMotion || !visible || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { context in
            let time = Float(context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: Self.clockWrap))
            GeometryReader { proxy in
                Rectangle().fill(
                    ShaderLibrary.regentBackdrop(
                        .float2(proxy.size),
                        .float(time),
                        .float(kind),
                        .color(Color.regentBg),
                        .colorArray(chapter.ramp),
                        .color(chapter.glow),
                        .color(chapter.glowRest)
                    )
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/// An inner glow on the screen edge that flares in the new chapter's colour when the chapter changes.
struct RegentEdgeGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flares = 0

    // There is no public reading of the display's corner radius; this matches current iPhones closely.
    private static let screenCornerRadius: Float = 47

    var body: some View {
        let chapter = RegentStage.shared.chapter
        GeometryReader { proxy in
            Rectangle().fill(
                ShaderLibrary.regentEdgeGlow(
                    .float2(proxy.size),
                    .color(chapter.glow),
                    .float(Self.screenCornerRadius)
                )
            )
        }
        .keyframeAnimator(initialValue: 0.0, trigger: flares) { content, intensity in
            content.opacity(intensity)
        } keyframes: { _ in
            KeyframeTrack {
                MoveKeyframe(1.0)
                LinearKeyframe(1.0, duration: 0.3)
                LinearKeyframe(0.0, duration: 1.0, timingCurve: .easeOut)
            }
        }
        .onChange(of: chapter) {
            guard !reduceMotion else { return }
            flares += 1
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
