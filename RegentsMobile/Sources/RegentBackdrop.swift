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

    var body: some View {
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
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Field art (kind 1), GPU-composited by the Metal shader with zero idle TimelineView ticks
/// so tab switches and sheet presentations settle immediately.
private struct RegentArt: View {
    let kind: Float
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        GeometryReader { proxy in
            let safeBottom = proxy.safeAreaInsets.bottom
            let fullSize = CGSize(
                width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                height: proxy.size.height + proxy.safeAreaInsets.top + safeBottom
            )
            Rectangle().fill(
                ShaderLibrary.regentBackdrop(
                    .float2(fullSize),
                    .float(0),
                    .float(kind),
                    .float(max(0, safeBottom)),
                    .color(Color.regentBg),
                    .colorArray(chapter.ramp),
                    .color(chapter.glow),
                    .color(chapter.glowRest)
                )
            )
            .ignoresSafeArea()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

