import CoreImage.CIFilterBuiltins
import Observation
import RegentsCore
import SwiftUI
import UIKit

// MARK: - Chapters

/// Each tab reads in one key colour; its glows and field art take the chapter's darker glow and ramp.
enum RegentChapter: CaseIterable, Hashable, Sendable {
    case lilac, coral, lime

    private static let lilacKey = Color(hex: 0x968EF1)
    private static let coralKey = Color(hex: 0xEB7D81)
    private static let limeKey = Color(hex: 0xC9F56C)

    private static let lilacGlow = Color(hex: 0x422E8E)
    private static let coralGlow = Color(hex: 0x8F3842)
    private static let limeGlow = Color(hex: 0x526527)

    private static let lilacGlowRest = Color(hex: 0x2E2454)
    private static let coralGlowRest = Color(hex: 0x382124)
    private static let limeGlowRest = Color(hex: 0x303621)

    private static let lilacKeyMuted = lilacKey.opacity(0.7)
    private static let coralKeyMuted = coralKey.opacity(0.7)
    private static let limeKeyMuted = limeKey.opacity(0.7)

    private static let lilacRamp: [Color] = [0x2B234B, 0x5138C7, 0x6A82DF, 0x6BA584, 0x568320, 0x6F9B41, 0xBDEFE8, 0xE3C976].map(Color.init(hex:))
    private static let coralRamp: [Color] = [0x4F262A, 0xA03936, 0xB76038, 0x849B3D, 0x3AD457, 0x2EAF9B, 0x4891EE, 0xA9FFFA].map(Color.init(hex:))
    private static let limeRamp: [Color] = [0x2C4423, 0x4E792A, 0x856A3D, 0xC34D5F, 0xA85597, 0x7E69F0, 0xA1BCF8, 0xB5E4FB].map(Color.init(hex:))

    var key: Color {
        switch self {
        case .lilac: Self.lilacKey
        case .coral: Self.coralKey
        case .lime: Self.limeKey
        }
    }

    var keyMuted: Color {
        switch self {
        case .lilac: Self.lilacKeyMuted
        case .coral: Self.coralKeyMuted
        case .lime: Self.limeKeyMuted
        }
    }

    var glow: Color {
        switch self {
        case .lilac: Self.lilacGlow
        case .coral: Self.coralGlow
        case .lime: Self.limeGlow
        }
    }

    var glowRest: Color {
        switch self {
        case .lilac: Self.lilacGlowRest
        case .coral: Self.coralGlowRest
        case .lime: Self.limeGlowRest
        }
    }

    /// Eight precomputed stops, coolest to hottest, used only by field art (zero per-frame allocation).
    var ramp: [Color] {
        switch self {
        case .lilac: Self.lilacRamp
        case .coral: Self.coralRamp
        case .lime: Self.limeRamp
        }
    }
}

@MainActor @Observable
final class RegentStage {
    static let shared = RegentStage()
    /// Sheets currently up. Art on any page beneath the top sheet dims.
    var sheetDepth = 0

    private init() {}
}

extension EnvironmentValues {
    /// Constant per-tab chapter color context so tab switches never invalidate inactive tabs.
    @Entry var regentChapter: RegentChapter = .lilac
    /// How many sheets deep a view sits: 0 on a tab page, 1 inside a sheet, 2 inside a sheet on a sheet.
    @Entry var regentSheetLevel = 0
}

// MARK: - Environment-Resolved Chapter ShapeStyle (Zero Cross-Tab Invalidation)

struct RegentChapterStyle: ShapeStyle, Sendable {
    enum Role: Sendable {
        case key
        case keyMuted
        case glow
    }

    let role: Role

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let chapter = environment.regentChapter
        let color: Color = switch role {
        case .key: chapter.key
        case .keyMuted: chapter.keyMuted
        case .glow: chapter.glow
        }
        return color.resolve(in: environment)
    }
}

extension ShapeStyle where Self == RegentChapterStyle {
    static var regentText: RegentChapterStyle { RegentChapterStyle(role: .key) }
    static var regentAccent: RegentChapterStyle { RegentChapterStyle(role: .key) }
    static var regentRule: RegentChapterStyle { RegentChapterStyle(role: .key) }
    static var regentGlow: RegentChapterStyle { RegentChapterStyle(role: .glow) }
    static var regentKeyMuted: RegentChapterStyle { RegentChapterStyle(role: .keyMuted) }
}

// MARK: - Colour

enum RegentOpacity {
    static let tintFill: Double = 0.12
    static let sheetDim: Double = 0.45
    static let balanceGlowPeak: Double = 0.30
    static let balanceGlowRest: Double = 0.80
    static let edgeFlare: Double = 0.85
    static let slideTrackFill: Double = 0.24
    static let sparklineArea: Double = 0.22
    static let subtleGrid: Double = 0.14
    static let disabledControl: Double = 0.45
    static let fadedLabel: Double = 0.15
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    static let regentBg = Color(hex: 0x1C1C1C)
    static let regentSurface = Color(hex: 0x232323)
    static let regentOnAccent = Color(hex: 0x1C1C1C)

    /// Neutral near-white for long-form prose, code blocks, and typed input on the dark ground.
    static let regentProse = Color.white.opacity(0.92)
    static let regentTextMuted = Color.white.opacity(0.62)
    static let regentBorder = Color.white.opacity(0.07)
    static let regentChrome = Color.white
    static let regentOnChrome = Color(hex: 0x1C1C1C)
    static let regentChromePressed = Color(hex: 0xBEBEBE)
    static let regentScrim = Color(hex: 0x1C1C1C).opacity(0.65)
    static let regentSheetDim = Color.black.opacity(RegentOpacity.sheetDim)
    static let regentTrack = Color.white.opacity(0.15)
    static let regentPillDone = Color.white.opacity(0.27)

    static let regentSuccess = Color(hex: 0xABFAF2)
    static let regentWarning = Color(hex: 0xE9C572)
    static let regentError = Color(hex: 0xE05B8E)

    static func regentTintFill(_ tone: Color) -> Color {
        tone.opacity(RegentOpacity.tintFill)
    }
}

// MARK: - Typography with Dynamic Type Scaling

extension Font {
    /// The measured sizes assume a 0.72 em cap height; Archivo's is 0.686, so its faces scale by 1.05.
    private static let archivoCapScale: CGFloat = 1.05

    static func regentDisplay(_ size: CGFloat = 24, relativeTo textStyle: TextStyle = .title2) -> Font {
        .custom("Archivo-ExpandedBlack", size: size * archivoCapScale, relativeTo: textStyle)
    }

    static func regentEyebrow(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .subheadline) -> Font {
        .custom("Archivo-ExpandedMedium", size: size * archivoCapScale, relativeTo: textStyle)
    }

    static func regentNumeral(_ size: CGFloat, relativeTo textStyle: TextStyle = .largeTitle) -> Font {
        .custom("Archivo-NarrowBlack", size: size * archivoCapScale, relativeTo: textStyle)
    }

    static func regentBody(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .body) -> Font {
        .custom("Geist-Regular", size: size, relativeTo: textStyle)
    }

    static func regentMedium(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .body) -> Font {
        .custom("Geist-Medium", size: size, relativeTo: textStyle)
    }

    static func regentSemiBold(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .headline) -> Font {
        .custom("Geist-SemiBold", size: size, relativeTo: textStyle)
    }

    static func regentMono(_ size: CGFloat = 13, relativeTo textStyle: TextStyle = .footnote) -> Font {
        .custom("GeistMono-Regular", size: size, relativeTo: textStyle)
    }

    /// Semantic SF Symbol icon weights scaled cleanly with Dynamic Type.
    static let regentIconMicro = Font.caption2
    static let regentIconMicroMedium = Font.caption2.weight(.medium)
    static let regentIconMicroBold = Font.caption2.weight(.semibold)
    static let regentIconSmall = Font.caption
    static let regentIconSmallMedium = Font.caption.weight(.medium)
    static let regentIconSmallBold = Font.caption.weight(.semibold)
    static let regentIconMedium = Font.callout.weight(.medium)
    static let regentIconAction = Font.system(size: 17, weight: .semibold)
    static let regentIconLarge = Font.title3
}

private struct RegentEyebrowStyle: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .font(.regentEyebrow(size))
            .tracking(size * 1.05 * 0.05)
            .textCase(nil)
            .foregroundStyle(.regentText)
    }
}

extension View {
    /// Applies the active environment chapter key color as `.tint(...)` without reading global stage state.
    func regentAccentTint() -> some View {
        modifier(RegentAccentTintModifier())
    }

    /// Eyebrows and labels: the wide medium face, 0.05 em tracking, in the key colour.
    func regentEyebrowStyle(_ size: CGFloat = 16) -> some View {
        modifier(RegentEyebrowStyle(size: size))
    }

    /// Standard recessed pill track with hairline border (used by physical sliders and telemetry frames).
    func regentTrackCapsule() -> some View {
        background(Color.regentTrack, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.regentBorder, lineWidth: RegentSpacing.hairline)
            }
    }
}

private struct RegentAccentTintModifier: ViewModifier {
    @Environment(\.regentChapter) private var chapter

    func body(content: Content) -> some View {
        content.tint(chapter.key)
    }
}

// MARK: - Geometry & Motion

enum RegentRadius {
    static let outer: CGFloat = 12
    static let card: CGFloat = 12
    static let chip: CGFloat = 12
}

enum RegentSpacing {
    static let hairline: CGFloat = 1
    static let xxxs: CGFloat = 2
    static let pillInset: CGFloat = 3
    static let xxs: CGFloat = 4
    static let tight: CGFloat = 5
    static let xs: CGFloat = 6
    static let compact: CGFloat = 8
    static let sm: CGFloat = 10
    static let cardInset: CGFloat = 12
    static let content: CGFloat = 14
    static let md: CGFloat = 16
    static let section: CGFloat = 18
    static let stack: CGFloat = 20
    static let lg: CGFloat = 24
    static let bottomClearance: CGFloat = 28
    static let slideThumb: CGFloat = 48
    static let slideTrackHeight: CGFloat = 56
}

enum RegentListInsets {
    static let standard = EdgeInsets(top: 0, leading: RegentSpacing.md, bottom: 0, trailing: RegentSpacing.md)
    static let trailingAction = EdgeInsets(top: 0, leading: RegentSpacing.md, bottom: 0, trailing: RegentSpacing.compact)
    static let buttonRow = EdgeInsets(top: RegentSpacing.xs, leading: 0, bottom: RegentSpacing.xs, trailing: 0)
}

enum RegentMotion {
    static let standard = Animation.spring(duration: 0.22, bounce: 0.0)
    static let momentum = Animation.spring(duration: 0.28, bounce: 0.08)
    static let snappy = Animation.spring(duration: 0.16, bounce: 0.0)
    static let enter = Animation.spring(duration: 0.22, bounce: 0.0)
    static let fade = Animation.easeOut(duration: 0.18)
    static let count = Animation.easeOut(duration: 0.35)
    static let reduceMotionCrossfade = Animation.easeOut(duration: 0.12)

    static let stagger: Double = 0.02
    static let bodyDelay: Double = 0.03

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduceMotionCrossfade : animation
    }

    static func transition(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 6).combined(with: .opacity),
            removal: .opacity
        )
    }

    static func entranceDelay(_ index: Int) -> Double {
        Double(min(max(index, 0), 3)) * stagger
    }
}

/// Crisp, zero-layout-jump entrance: subtle 6 pt lift with critically-damped spring (immediate interactivity).
private struct StaggeredEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let index: Int

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0.01)
            .offset(y: appeared || reduceMotion ? 0 : 6)
            .onAppear {
                guard !appeared else { return }
                let rise = RegentMotion.enter.delay(RegentMotion.entranceDelay(index))
                withAnimation(RegentMotion.animation(rise, reduceMotion: reduceMotion)) { appeared = true }
            }
    }
}

/// A body line settles quickly after its headline without hiding content for over a second.
private struct BodyFadeEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let headlineIndex: Int

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0.01)
            .onAppear {
                guard !appeared else { return }
                let delay = RegentMotion.entranceDelay(headlineIndex) + RegentMotion.bodyDelay
                withAnimation(RegentMotion.animation(RegentMotion.fade.delay(delay), reduceMotion: reduceMotion)) {
                    appeared = true
                }
            }
    }
}

/// A control settles briskly without locking out interaction on tab switch.
private struct ControlEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0.01)
            .scaleEffect(appeared || reduceMotion ? 1 : 0.96)
            .onAppear {
                guard !appeared else { return }
                let clamped = min(delay, 0.06)
                let arrive = RegentMotion.enter.delay(clamped)
                withAnimation(RegentMotion.animation(arrive, reduceMotion: reduceMotion)) { appeared = true }
            }
    }
}

extension View {
    func staggeredEntrance(_ index: Int) -> some View {
        modifier(StaggeredEntrance(index: index))
    }

    func bodyFadeEntrance(after headlineIndex: Int = 0) -> some View {
        modifier(BodyFadeEntrance(headlineIndex: headlineIndex))
    }

    func controlEntrance(delay: Double) -> some View {
        modifier(ControlEntrance(delay: delay))
    }

    /// Every sheet: flat ground, rounded top, and the art on the pages beneath dimmed while it is up.
    func regentSheet(detents: Set<PresentationDetent> = [.large]) -> some View {
        modifier(RegentSheet(detents: detents))
    }
}

private struct RegentSheet: ViewModifier {
    let detents: Set<PresentationDetent>
    @Environment(\.regentSheetLevel) private var level

    func body(content: Content) -> some View {
        content
            .environment(\.regentSheetLevel, level + 1)
            .onAppear { RegentStage.shared.sheetDepth += 1 }
            .onDisappear { RegentStage.shared.sheetDepth -= 1 }
            .presentationDetents(detents)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(24)
            .presentationBackground(Color.regentBg)
    }
}

// The same three battlements and two courses of square tiles as the app icon.
struct RegentEmblem: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width / 5, rect.height / 3)
        let origin = CGPoint(x: rect.midX - unit * 2.5, y: rect.midY - unit * 1.5)
        var path = Path()
        for row in 0..<3 {
            for column in 0..<5 where row > 0 || column.isMultiple(of: 2) {
                let tile = CGRect(x: origin.x + CGFloat(column) * unit, y: origin.y + CGFloat(row) * unit,
                                  width: unit, height: unit)
                path.addRect(tile.insetBy(dx: unit * 0.025, dy: unit * 0.025))
            }
        }
        return path
    }
}

/// A centred story block: headline, one body line, one pill.
struct RegentEmptyState: View {
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: RegentSpacing.md) {
            Text(title)
                .font(.regentDisplay(24))
                .foregroundStyle(.regentText)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .staggeredEntrance(0)
            Text(detail)
                .font(.regentBody(16))
                .lineSpacing(1.2)
                .foregroundStyle(.regentKeyMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .fixedSize(horizontal: false, vertical: true)
                .bodyFadeEntrance()
            Button(actionTitle, action: action)
                .buttonStyle(RegentPrimaryButtonStyle(fillsWidth: false))
                .padding(.top, RegentSpacing.sm)
                .controlEntrance(delay: 1.0)
        }
        .frame(maxWidth: .infinity)
        .padding(RegentSpacing.lg)
    }
}

// MARK: - Grouped Lists

/// A grouped section on surface, with key-colour rules, an eyebrow header and a white hint footer.
struct RegentSection<Content: View, Header: View, Footer: View>: View {
    @Environment(\.regentChapter) private var chapter
    private let content: Content
    private let header: Header
    private let footer: Footer
    private var boxed = true

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    /// Rows sit on the page itself, divided only by the key-colour hairlines.
    func unboxed() -> Self {
        var section = self
        section.boxed = false
        return section
    }

    var body: some View {
        Section {
            content
        } header: {
            header.regentEyebrowStyle(14)
        } footer: {
            footer
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
        }
        .listRowBackground(boxed ? Color.regentSurface : Color.clear)
        .listRowSeparatorTint(chapter.key)
        .listSectionSeparator(.hidden)
    }
}

extension RegentSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension RegentSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension RegentSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

extension RegentSection where Header == Text, Footer == EmptyView {
    init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(titleKey) }, footer: { EmptyView() })
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

extension View {
    /// A grouped Form or List on the page's backdrop, its rows in Geist and the key colour.
    func regentGroupedList(_ backdrop: RegentBackdropStyle = .plain) -> some View {
        scrollContentBackground(.hidden)
            .font(.regentBody(16))
            .foregroundStyle(.regentText)
            .regentBackdrop(backdrop)
    }
}

// MARK: - Reusable Surfaces & Controls (44pt+ Targets, Reduce Motion Safe)

struct RegentCardModifier: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
                    .strokeBorder(Color.regentBorder, lineWidth: 1)
            )
    }
}

extension View {
    func regentCard(padding: CGFloat = 16) -> some View {
        modifier(RegentCardModifier(padding: padding))
    }

    /// A white glyph on a translucent disc, visible on flat ground and on art.
    func regentDisc(_ diameter: CGFloat) -> some View {
        font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.regentChrome)
            .frame(width: diameter, height: diameter)
            .background(Color.regentTrack, in: Circle())
    }
}

/// Canonical 1 pt horizontal divider using either chapter rule or subtle surface border.
struct RegentDivider: View {
    enum Tone: Sendable {
        case rule
        case border
    }

    var tone: Tone = .rule

    var body: some View {
        switch tone {
        case .rule:
            Rectangle().fill(.regentRule).frame(height: RegentSpacing.hairline)
        case .border:
            Rectangle().fill(Color.regentBorder).frame(height: RegentSpacing.hairline)
        }
    }
}

/// Canonical radial accent glow behind a hero balance figure.
struct RegentBalanceGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        let glow = EllipticalGradient(colors: [chapter.glow.opacity(RegentOpacity.balanceGlowPeak), .clear])
        Group {
            if reduceMotion {
                glow.opacity(RegentOpacity.balanceGlowRest)
            } else {
                glow.phaseAnimator([0.6, 1.0]) { content, intensity in
                    content.opacity(intensity)
                } animation: { _ in
                    .easeInOut(duration: 1.9)
                }
            }
        }
        .frame(width: 360, height: 200)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Unboxed rows with a 1 pt key-colour hairline between each.
struct RegentHairlines<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { rows in
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        RegentDivider(tone: .rule)
                    }
                    row
                }
            }
        }
    }
}

/// A label and its value on one line, stacking when the value is too long to sit beside it.
struct RegentFactRow<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.md) {
                labelText
                Spacer(minLength: 0)
                value.multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 4) {
                labelText
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var labelText: some View {
        Text(label)
            .font(.regentBody(14, relativeTo: .subheadline))
            .foregroundStyle(Color.regentTextMuted)
    }
}

extension RegentFactRow where Value == RegentFactValue {
    init(_ label: String, value: String, mono: Bool = false) {
        self.init(label: label) { RegentFactValue(text: value, mono: mono) }
    }
}

struct RegentFactValue: View {
    let text: String
    let mono: Bool

    var body: some View {
        Text(text)
            .font(mono ? .regentMono(13, relativeTo: .footnote) : .regentMedium(15, relativeTo: .subheadline))
            .foregroundStyle(Color.regentChrome)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// The white pill. Fills its container unless it hugs its label.
struct RegentPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var fillsWidth = true

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.regentSemiBold(16, relativeTo: .callout))
            .foregroundStyle(Color.regentOnChrome)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 48)
            .padding(.horizontal, 24)
            .background(
                isEnabled ? (pressed ? Color.regentChromePressed : Color.regentChrome) : Color.regentPillDone,
                in: Capsule()
            )
            .contentShape(Capsule())
            .scaleEffect(pressed && !reduceMotion ? 0.95 : 1)
            .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct RegentSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.regentSemiBold(16, relativeTo: .callout))
            .foregroundStyle(Color.regentChrome)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 16)
            .background(Color.regentTrack, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.95 : 1)
            .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct RegentPressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1)
            .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - Honest Cloak-Style Privacy Boundary Pill

struct PrivacyBoundaryPill: View {
    let route: InferenceRoute
    @Environment(\.regentChapter) private var chapter
    private var boundary: PrivacyBoundary { route.privacyBoundary }
    private var compactLabel: String {
        switch route {
        case .onDeviceInkling: "On-Device"
        case .cloakMac: "Cloak on Mac"
        case .venice(_, _, let tier): "Venice \(tier.label)"
        case .boundless: "Boundless MPP"
        }
    }
    private var pillSymbol: String {
        if case .cloakMac = route { return "laptopcomputer.and.iphone" }
        return boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill"
    }
    private var tone: Color { boundary.leavesDevice ? chapter.key : Color.regentSuccess }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showExplanation = false

    var body: some View {
        Button {
            showExplanation = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: pillSymbol)
                    .font(.caption.weight(.semibold))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(compactLabel)
                    .font(.regentDisplay(13, relativeTo: .caption))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(tone)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(tone.opacity(0.12), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .accessibilityLabel("Privacy boundary: \(boundary.badge)")
        .accessibilityHint("Shows what data stays on your iPhone and what crosses the network.")
        .sheet(isPresented: $showExplanation) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(boundary.badge, systemImage: pillSymbol)
                            .font(.regentDisplay(17, relativeTo: .headline))
                            .foregroundStyle(tone)
                        Text(boundary.detail)
                            .font(.regentBody(16))
                            .lineSpacing(1.2)
                            .foregroundStyle(Color.regentProse)
                        if boundary.leavesDevice {
                            Text("Regents Mobile uses ephemeral direct HTTPS (no cookies or cache). To mask your IP address, route this app through a VPN such as WireGuard or Orbot in iOS Settings. iCloud Private Relay does not cover these HTTPS requests.")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .regentBackdrop(.plain)
                .navigationTitle("Chat privacy")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showExplanation = false }
                    }
                }
            }
            .regentSheet(detents: [.medium, .large])
        }
    }
}

// MARK: - Native CoreImage QR Code Renderer

struct QRCodeView: View {
    let payload: String

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    @MainActor private static let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 16
        return cache
    }()

    @MainActor
    private static func cachedQRImage(for payload: String) -> UIImage? {
        let key = payload as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // Render at native 1px-per-module size; SwiftUI Image.interpolation(.none) upscales razor-sharp on GPU.
        guard let cgImage = ciContext.createCGImage(output, from: output.extent) else { return nil }
        let image = UIImage(cgImage: cgImage)
        imageCache.setObject(image, forKey: key)
        return image
    }

    private var qrImage: UIImage? {
        Self.cachedQRImage(for: payload)
    }

    @MainActor
    static func clearCache() {
        imageCache.removeAllObjects()
    }

    var body: some View {
        if let qrImage {
            Image(uiImage: qrImage)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(RegentSpacing.cardInset)
                .background(Color.regentChrome)
                .clipShape(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
        } else {
            ContentUnavailableView("QR Unavailable", systemImage: "qrcode")
        }
    }
}

// MARK: - Formatting Helpers

enum ByteFormatters {
    /// Zero-allocation decimal file-size formatter matching ByteCountFormatter(.useGB/.useMB, .file).
    static func formatBytes(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        if clamped >= 1_000_000_000 {
            let gb = Double(clamped) / 1_000_000_000.0
            let rounded = (gb * 100.0).rounded() / 100.0
            return String(format: "%.2f GB", rounded)
        }
        let mb = Double(clamped) / 1_000_000.0
        if mb >= 10.0 {
            return String(format: "%.0f MB", mb.rounded())
        }
        return String(format: "%.1f MB", (mb * 10.0).rounded() / 10.0)
    }
}
