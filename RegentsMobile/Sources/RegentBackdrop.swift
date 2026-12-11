import SwiftUI

enum RegentBackdropStyle: Sendable {
    /// Clean architectural Yukon stone paper ground for dense threads and sheets.
    case plain
    /// Clean Yukon stone paper ground for primary dashboards (zero glowing neon corner blobs).
    case glows
    /// Subtle Yukon dot-grid drafting field for empty states and hero landing views.
    case field
}

extension View {
    @ViewBuilder
    func regentBackdrop(_ style: RegentBackdropStyle) -> some View {
        switch style {
        case .plain, .glows:
            background { Color.regentBg.ignoresSafeArea() }
        case .field:
            background { YukonDraftingField() }
        }
    }
}

/// Ultra-subtle architectural dot matrix on warm stone paper (0fps idle overhead, no glowing neon blobs).
private struct YukonDraftingField: View {
    var body: some View {
        ZStack {
            Color.regentBg
            Canvas { ctx, size in
                let step: CGFloat = 24
                var y: CGFloat = 12
                while y < size.height {
                    var x: CGFloat = 12
                    while x < size.width {
                        ctx.fill(Path(ellipseIn: CGRect(x: x - 0.85, y: y - 0.85, width: 1.7, height: 1.7)), with: .color(.regentDraftingDot))
                        x += step
                    }
                    y += step
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
