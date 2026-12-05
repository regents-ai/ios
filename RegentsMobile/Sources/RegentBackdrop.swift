import SwiftUI

enum RegentBackdropStyle: Sendable {
    /// Flat ground, for the chat conversation and dense sheets.
    case plain
    /// Breathing corner glows, for pages that show objects or lists, and for sheets.
    case glows
    /// Ripples in the top and bottom edge bands, for tab pages that are only type.
    case field
}

extension View {
    func regentBackdrop(_ style: RegentBackdropStyle) -> some View {
        background {
            // Read inside the page's safe area: the floor is where the tab bar, a composer or the keyboard begins.
            GeometryReader { proxy in
                RegentBackdrop(style: style, floor: proxy.frame(in: .global).maxY - proxy.safeAreaInsets.bottom)
                    .ignoresSafeArea()
            }
        }
    }
}

struct RegentBackdrop: View {
    let style: RegentBackdropStyle
    let floor: CGFloat

    var body: some View {
        switch style {
        case .plain:
            Color.regentBg
        case .glows:
            RegentArt(kind: 0, floor: floor)
        case .field:
            RegentArt(kind: 1, floor: floor)
        }
    }
}

/// Glows (kind 0) and field art (kind 1), drawn by one shader at up to 30 frames a second.
private struct RegentArt: View {
    let kind: Float
    let floor: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentSheetLevel) private var sheetLevel
    @State private var visible = false
    @State private var start = Date.now

    // 205.2 s holds a whole number of 5.4 s field loops and 3.8 s glow breaths, so the clock wraps seamlessly.
    private static let clockWrap = 205.2

    var body: some View {
        let stage = RegentStage.shared
        let chapter = stage.chapter
        let covered = stage.sheetDepth > sheetLevel
        let paused = reduceMotion || !visible || scenePhase != .active || covered
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { context in
            let time = Float(context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: Self.clockWrap))
            GeometryReader { proxy in
                // The field's lower band rests on the floor, clear of the tab bar, composer and keyboard.
                Rectangle().fill(
                    ShaderLibrary.regentBackdrop(
                        .float2(proxy.size),
                        .float(time),
                        .float(kind),
                        .float(max(0, proxy.frame(in: .global).maxY - floor)),
                        .color(Color.regentBg),
                        .colorArray(chapter.ramp),
                        .color(chapter.glow),
                        .color(chapter.glowRest)
                    )
                )
            }
        }
        // A sheet on top dims the art beneath it, as the system dims the page behind a sheet.
        .overlay { Color.black.opacity(covered ? 0.45 : 0) }
        .animation(.easeOut(duration: 0.3), value: covered)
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
