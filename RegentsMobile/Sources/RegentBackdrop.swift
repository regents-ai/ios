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
    @ViewBuilder
    func regentBackdrop(_ style: RegentBackdropStyle) -> some View {
        switch style {
        case .plain:
            background { Color.regentBg.ignoresSafeArea() }
        case .glows:
            background { RegentCornerGlows() }
        case .field:
            background { RegentArt(kind: 1) }
        }
    }
}

/// GPU-composited corner glows matching the chapter palette (top-leading glowRest, bottom-trailing glow)
/// with zero TimelineView ticks, zero GeometryReader passes, and zero tab-switch main-thread overhead.
private struct RegentCornerGlows: View {
    @Environment(\.regentChapter) private var chapter
    @Environment(\.regentSheetLevel) private var sheetLevel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let covered = RegentStage.shared.sheetDepth > sheetLevel
        ZStack {
            Color.regentBg
            RadialGradient(
                colors: [chapter.glowRest, .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 170
            )
            RadialGradient(
                colors: [chapter.glow, chapter.glowRest, .clear],
                center: .bottomTrailing,
                startRadius: 30,
                endRadius: 190
            )
            if covered {
                Color.regentSheetDim
            }
        }
        .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: covered)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Field art (kind 1), drawn by the Metal shader at up to 30 frames a second.
/// Uses a single GeometryReader outside TimelineView and constant @Environment(\.regentChapter)
/// so switching tabs never invalidates inactive tabs.
private struct RegentArt: View {
    let kind: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentSheetLevel) private var sheetLevel
    @Environment(\.regentChapter) private var chapter
    @State private var visible = false
    @State private var start = Date.now

    // 205.2 s holds a whole number of 5.4 s field loops and 3.8 s glow breaths, so the clock wraps seamlessly.
    private static let clockWrap = 205.2

    var body: some View {
        let covered = RegentStage.shared.sheetDepth > sheetLevel
        let paused = reduceMotion || !visible || scenePhase != .active || covered
        GeometryReader { proxy in
            let safeBottom = proxy.safeAreaInsets.bottom
            let fullSize = CGSize(
                width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                height: proxy.size.height + proxy.safeAreaInsets.top + safeBottom
            )
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { context in
                let time = Float(context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: Self.clockWrap))
                // The field's lower band rests on the floor, clear of the tab bar, composer and keyboard.
                Rectangle().fill(
                    ShaderLibrary.regentBackdrop(
                        .float2(fullSize),
                        .float(time),
                        .float(kind),
                        .float(max(0, safeBottom)),
                        .color(Color.regentBg),
                        .colorArray(chapter.ramp),
                        .color(chapter.glow),
                        .color(chapter.glowRest)
                    )
                )
            }
            .ignoresSafeArea()
        }
        // A sheet on top dims the art beneath it, as the system dims the page behind a sheet.
        .overlay { Color.regentSheetDim.opacity(covered ? 1 : 0).ignoresSafeArea() }
        .animation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion), value: covered)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

