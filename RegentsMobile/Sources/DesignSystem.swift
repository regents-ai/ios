import CoreImage.CIFilterBuiltins
import LocalAuthentication
import Observation
import PassKit
import RegentsCore
import SwiftUI
import UIKit

// MARK: - Yukon Matte Mineral Tile Palette (distilled from yukon1.mp4)

enum YukonTileTone: String, CaseIterable, Hashable, Sendable {
    case carbon      // HashSmash — obsidian technical authority
    case terracotta  // CurveSmash — agents & SIWA swarms
    case forest      // ECDSA.fail — Base Smart Account & verified funds
    case cerulean    // consensus.fast — Cloak Desktop mesh & LAN/Tailscale
    case cobalt      // shrincspl-us — Private Cloud (Venice / Boundless)
    case teal        // ecdsa.fail Lean — on-device private Inkling MLX
    case ochre       // Proximity Prize — pending approvals & guardrails
    case amethyst    // ShorECDLP — shielded ZK / RAILGUN / Privacy Mode
    case crimson     // SNARK.fast — critical alerts & signing warnings
    case berry       // sig.golf — Face ID signatures & proofs
    case steel       // labinius.fast — Control Deck & runtime telemetry
    case indigo      // commit.golf — Regents Account & Trio identity
    case olive       // precompile.fast — idle earn & Darkbloom throughput

    var topColor: Color {
        switch self {
        case .carbon: Color(hex: 0x1A1A1E)
        case .terracotta: Color(hex: 0x7F4334)
        case .forest: Color(hex: 0x276243)
        case .cerulean: Color(hex: 0x26738D)
        case .cobalt: Color(hex: 0x19527A)
        case .teal: Color(hex: 0x0A5F55)
        case .ochre: Color(hex: 0x91541E)
        case .amethyst: Color(hex: 0x52257F)
        case .crimson: Color(hex: 0x9F2A4A)
        case .berry: Color(hex: 0x6E275C)
        case .steel: Color(hex: 0x2B4062)
        case .indigo: Color(hex: 0x231571)
        case .olive: Color(hex: 0x446028)
        }
    }

    var bottomColor: Color {
        switch self {
        case .carbon: Color(hex: 0x0E0D11)
        case .terracotta: Color(hex: 0x693325)
        case .forest: Color(hex: 0x1B5135)
        case .cerulean: Color(hex: 0x1C5F78)
        case .cobalt: Color(hex: 0x0E4166)
        case .teal: Color(hex: 0x044C44)
        case .ochre: Color(hex: 0x7A4312)
        case .amethyst: Color(hex: 0x41196B)
        case .crimson: Color(hex: 0x841D3A)
        case .berry: Color(hex: 0x591B4A)
        case .steel: Color(hex: 0x203252)
        case .indigo: Color(hex: 0x170B60)
        case .olive: Color(hex: 0x354E1C)
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Chapters (Yukon Mineral Accents, AA+/AAA on Stone Paper & Obsidian)

enum RegentChapter: CaseIterable, Hashable, Sendable {
    case lilac, coral, lime

    private static let cobaltKey = Color.adaptive(light: 0x19527A, dark: 0x6BB3DB)
    private static let terracottaKey = Color.adaptive(light: 0x8B3E2F, dark: 0xE48973)
    private static let forestKey = Color.adaptive(light: 0x1F5B3C, dark: 0x5BC08E)

    private static let cobaltGlow = Color.adaptive(light: 0x19527A, dark: 0x1E4B6B)
    private static let terracottaGlow = Color.adaptive(light: 0x7F4334, dark: 0x693325)
    private static let forestGlow = Color.adaptive(light: 0x276243, dark: 0x1B5135)

    private static let cobaltGlowRest = Color.adaptive(light: 0xE8ECEF, dark: 0x18232E)
    private static let terracottaGlowRest = Color.adaptive(light: 0xF0E8E5, dark: 0x261A18)
    private static let forestGlowRest = Color.adaptive(light: 0xE7EEEA, dark: 0x17241D)

    private static let cobaltRamp = [0x19527A, 0x26738D, 0x0A5F55, 0x2B4062, 0x231571, 0x52257F, 0x6E275C, 0xF27D52].map(Color.init(hex:))
    private static let terracottaRamp = [0x7F4334, 0x91541E, 0x9F2A4A, 0x6E275C, 0x52257F, 0x2B4062, 0x26738D, 0xF27D52].map(Color.init(hex:))
    private static let forestRamp = [0x276243, 0x0A5F55, 0x446028, 0x26738D, 0x19527A, 0x2B4062, 0x91541E, 0xF27D52].map(Color.init(hex:))

    var key: Color { switch self { case .lilac: Self.cobaltKey; case .coral: Self.terracottaKey; case .lime: Self.forestKey } }
    var keyMuted: Color { key.opacity(0.72) }
    var glow: Color { switch self { case .lilac: Self.cobaltGlow; case .coral: Self.terracottaGlow; case .lime: Self.forestGlow } }
    var glowRest: Color { switch self { case .lilac: Self.cobaltGlowRest; case .coral: Self.terracottaGlowRest; case .lime: Self.forestGlowRest } }
    var ramp: [Color] { switch self { case .lilac: Self.cobaltRamp; case .coral: Self.terracottaRamp; case .lime: Self.forestRamp } }
    var mineralTone: YukonTileTone { switch self { case .lilac: .teal; case .coral: .terracotta; case .lime: .forest } }
}

// MARK: - Capability Cache

enum BiometricKind: Equatable, Sendable {
    case none, faceID, touchID, opticID
    var label: String { switch self { case .faceID: "Face ID"; case .touchID: "Touch ID"; case .opticID: "Optic ID"; case .none: "Passcode" } }
    var symbol: String { switch self { case .faceID: "faceid"; case .touchID: "touchid"; case .opticID: "opticid"; case .none: "lock.shield" } }
}

@MainActor @Observable
final class CapabilityCache {
    static let shared = CapabilityCache()
    private(set) var canUseCoinbaseApp = false
    private(set) var coinbaseInstallation: CoinbaseAppCheckout.Installation = .unavailable
    private(set) var canMakeApplePayPayments = false
    private(set) var biometricKind: BiometricKind = .none
    private(set) var isoCountries: [(code: String, name: String)] = []
    @ObservationIgnored private var hasWarmed = false
    @ObservationIgnored private var lastRefreshedAt: Date = .distantPast
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var countriesTask: Task<Void, Never>?
    private init() {}

    func warmUp() {
        guard !hasWarmed else { return }; hasWarmed = true; refresh(force: true)
        if isoCountries.isEmpty {
            countriesTask = Task(priority: .utility) { let loaded = await Self.buildISOCountriesOffMain(); if !Task.isCancelled { self.isoCountries = loaded } }
        }
    }

    func refresh(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastRefreshedAt) >= 2.0 else { return }
        lastRefreshedAt = now
        let installation = CoinbaseAppCheckout.Installation.detect(), canCoinbase = installation == .current
        let canApplePay = PKPaymentAuthorizationController.canMakePayments()
        if coinbaseInstallation != installation { coinbaseInstallation = installation }
        if canUseCoinbaseApp != canCoinbase { canUseCoinbaseApp = canCoinbase }
        if canMakeApplePayPayments != canApplePay { canMakeApplePayPayments = canApplePay }
        probeTask?.cancel()
        probeTask = Task(priority: .utility) { let kind = await Self.probeBiometricKindOffMain(); if !Task.isCancelled, self.biometricKind != kind { self.biometricKind = kind } }
    }

    @concurrent private static func probeBiometricKindOffMain() async -> BiometricKind {
        let context = LAContext(); _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType { case .faceID: return .faceID; case .touchID: return .touchID; case .opticID: return .opticID; default: return .none }
    }

    @concurrent private static func buildISOCountriesOffMain() async -> [(code: String, name: String)] {
        let current = Locale.current
        return Locale.Region.isoRegions.filter { $0.identifier.count == 2 }
            .map { (code: $0.identifier, name: current.localizedString(forRegionCode: $0.identifier) ?? $0.identifier) }.sorted { $0.name < $1.name }
    }
}

extension EnvironmentValues { @Entry var regentChapter: RegentChapter = .lilac }

/// Resolves semantic ink, mineral accent, and neutral architectural rules without flooding prose in neon accents.
struct RegentChapterStyle: ShapeStyle, Sendable {
    enum Role: Sendable { case ink, inkMuted, accent, rule, glow }
    let role: Role
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let ch = environment.regentChapter
        let c: Color = switch role {
        case .ink: Color.regentChrome
        case .inkMuted: Color.regentTextMuted
        case .accent: ch.key
        case .rule: Color.regentBorder
        case .glow: ch.glow
        }
        return c.resolve(in: environment)
    }
}

extension ShapeStyle where Self == RegentChapterStyle {
    static var regentText: RegentChapterStyle { .init(role: .ink) }
    static var regentAccent: RegentChapterStyle { .init(role: .accent) }
    static var regentRule: RegentChapterStyle { .init(role: .rule) }
    static var regentGlow: RegentChapterStyle { .init(role: .glow) }
    static var regentKeyMuted: RegentChapterStyle { .init(role: .inkMuted) }
}

// MARK: - Colour & Swiss Typography

enum RegentOpacity {
    static let tintFill = 0.12, balanceGlowPeak = 0.0, balanceGlowRest = 0.0, edgeFlare = 0.0
    static let slideTrackFill = 0.22, sparklineArea = 0.18, subtleGrid = 0.16, disabledControl = 0.45, fadedLabel = 0.20
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    fileprivate static func adaptive(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let alpha = traits.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }

    /// Warm stone paper (#F3F0ED) in Yukon Paper mode; deep carbon (#121214) in Obsidian mode.
    static let regentBg = adaptive(light: 0xF3F0ED, dark: 0x121214)
    /// Pure white (#FFFFFF) editorial card on stone paper; elevated charcoal (#1B1B1F) in Obsidian mode.
    static let regentSurface = adaptive(light: 0xFFFFFF, dark: 0x1B1B1F)
    /// Soft stone recess (#EAE5DF) for upcoming / secondary containers.
    static let regentSurfaceMuted = adaptive(light: 0xEAE5DF, dark: 0x16161A)
    /// Always crisp white ink on saturated mineral accents / error banners.
    static let regentOnAccent = Color.white
    /// Body prose ink (#1C1B1E on paper; #F2F0EC in Obsidian).
    static let regentProse = adaptive(light: 0x1C1B1E, dark: 0xF2F0EC)
    /// Architectural warm slate secondary ink (#5E5B57 on paper; #A6A29C in Obsidian).
    static let regentTextMuted = adaptive(light: 0x5E5B57, dark: 0xA6A29C)
    /// Crisp architectural 1px border (#141312 @ 9% on paper; #FFFFFF @ 10% in Obsidian).
    static let regentBorder = adaptive(light: 0x141312, lightAlpha: 0.09, dark: 0xFFFFFF, darkAlpha: 0.10)
    static let regentDraftingDot = adaptive(light: 0x000000, lightAlpha: 0.045, dark: 0xFFFFFF, darkAlpha: 0.055)
    static let regentComposerShadow = Color.black.opacity(0.05)
    static let regentChartBaseline = regentBorder.opacity(0.65)
    static let regentChartBackground = regentSurfaceMuted.opacity(0.6)
    /// Primary ink & solid primary button fill (#111113 carbon on paper; #F7F5F2 in Obsidian).
    static let regentChrome = adaptive(light: 0x111113, dark: 0xF7F5F2)
    /// Foreground on primary chrome button (#FFFFFF on carbon; #121214 on light obsidian chrome).
    static let regentOnChrome = adaptive(light: 0xFFFFFF, dark: 0x121214)
    static let regentChromePressed = adaptive(light: 0x2F2F34, dark: 0xD5D1CB)
    /// Floating toolbar/toast surface (#FFFFFF @ 94% on paper; #1C1C20 @ 92% in Obsidian).
    static let regentScrim = adaptive(light: 0xFFFFFF, lightAlpha: 0.94, dark: 0x1C1C20, darkAlpha: 0.92)
    /// Recessed warm stone control track (#E7E2DC on paper; #FFFFFF @ 13% in Obsidian).
    static let regentTrack = adaptive(light: 0xE7E2DC, dark: 0xFFFFFF, darkAlpha: 0.13)
    static let regentPillDone = adaptive(light: 0xC9C3BC, dark: 0xFFFFFF, darkAlpha: 0.25)

    /// High-contrast semantic tones tuned for both Yukon Paper and Obsidian.
    static let regentSuccess = adaptive(light: 0x0E6F5C, dark: 0x5CD6B8)
    static let regentWarning = adaptive(light: 0x9A5B13, dark: 0xEBB364)
    static let regentError = adaptive(light: 0xA62648, dark: 0xEE6E8E)

    /// Signature Yukon live frontier spark pip (#F27D52 — from yukon1.mp4 curves & active markers).
    static let yukonSpark = Color(hex: 0xF27D52)
    /// Crisp ink tokens inside matte mineral color-block cards (always high-contrast white spectrum).
    static let yukonOnMineral = Color.white
    static let yukonOnMineralMuted = Color.white.opacity(0.76)
    static let yukonOnMineralSubtle = Color.white.opacity(0.56)
    static let yukonMineralRule = Color.white.opacity(0.18)
    static let yukonMineralFill = yukonOnMineral.opacity(0.16)
    static let yukonMineralRecess = yukonOnMineral.opacity(0.10)
    static let yukonMineralSelected = yukonOnMineral.opacity(0.20)

    // Status dots on mineral cards keep their contrast in both appearances.
    static let yukonLive = Color(red: 0.25, green: 0.85, blue: 0.62)
    static let yukonCritical = Color(red: 1.0, green: 0.36, blue: 0.44)
    static let yukonInactive = yukonOnMineral.opacity(RegentOpacity.disabledControl)

    static func regentTintFill(_ tone: Color) -> Color { tone.opacity(RegentOpacity.tintFill) }
}

extension Font {
    /// Clean Swiss neo-grotesque display voice (Geist SemiBold) — replaces wide/chunky Archivo.
    static func regentDisplay(_ size: CGFloat = 24, relativeTo textStyle: TextStyle = .title2) -> Font {
        .custom(size >= 22 ? "Geist-SemiBold" : "Geist-SemiBold", size: size, relativeTo: textStyle)
    }
    /// Crisp architectural micro-header (GeistMono Regular, sentence case) — matches yukon1.mp4 card headers.
    static func regentEyebrow(_ size: CGFloat = 13, relativeTo textStyle: TextStyle = .footnote) -> Font {
        .custom("GeistMono-Regular", size: min(size, 13), relativeTo: textStyle)
    }
    /// Precision tabular Swiss numeral (Geist Medium / SemiBold) — matches yukon1.mp4 frontier metrics.
    static func regentNumeral(_ size: CGFloat, relativeTo textStyle: TextStyle = .largeTitle) -> Font {
        .custom(size >= 30 ? "Geist-Medium" : "Geist-SemiBold", size: size, relativeTo: textStyle)
    }
    static func regentBody(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .body) -> Font { .custom("Geist-Regular", size: size, relativeTo: textStyle) }
    static func regentMedium(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .body) -> Font { .custom("Geist-Medium", size: size, relativeTo: textStyle) }
    static func regentSemiBold(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .headline) -> Font { .custom("Geist-SemiBold", size: size, relativeTo: textStyle) }
    static func regentMono(_ size: CGFloat = 13, relativeTo textStyle: TextStyle = .footnote) -> Font { .custom("GeistMono-Regular", size: size, relativeTo: textStyle) }
    static let regentIconMicro = Font.caption2, regentIconMicroMedium = Font.caption2.weight(.medium), regentIconMicroBold = Font.caption2.weight(.semibold)
    static let regentIconSmall = Font.caption, regentIconSmallMedium = Font.caption.weight(.medium), regentIconSmallBold = Font.caption.weight(.semibold)
    static let regentIconMedium = Font.callout.weight(.medium), regentIconAction = Font.system(size: 17, weight: .semibold), regentIconLarge = Font.title3
    static let regentIconHero = Font.system(size: 30, weight: .semibold)
}

private struct RegentEyebrowStyle: ViewModifier {
    let size: CGFloat
    func body(content: Content) -> some View {
        content
            .font(.regentEyebrow(size))
            .tracking(0.3)
            .textCase(nil)
            .foregroundStyle(Color.regentTextMuted)
    }
}
private struct RegentAccentTintModifier: ViewModifier {
    @Environment(\.regentChapter) private var chapter
    func body(content: Content) -> some View { content.tint(chapter.key) }
}

extension View {
    func regentAccentTint() -> some View { modifier(RegentAccentTintModifier()) }
    func regentEyebrowStyle(_ size: CGFloat = 13) -> some View { modifier(RegentEyebrowStyle(size: size)) }
    func regentTrackCapsule() -> some View {
        background(Color.regentTrack, in: Capsule()).overlay { Capsule().strokeBorder(Color.regentBorder, lineWidth: RegentSpacing.hairline) }
    }
}

// MARK: - Yukon Matte Mineral Card & Vector Telemetry Motifs

enum YukonTelemetryMotif: Equatable, Sendable {
    /// Crisp white stepped/polyline frontier curve with translucent vertical fade & #F27D52 end pip.
    case steppedCurve([Double])
    /// Crisp radar circle with orbital sweep & #F27D52 center pip (ECDSA.fail / CurveSmash / ShorECDLP).
    case radarRing
    /// 3-node geometric triangle with #F27D52 frontier apex (consensus.fast / SNARK.fast / labinius.fast).
    case triangleNodes
    /// 3x3 precision dot matrix with active count & #F27D52 frontier pips (HashSmash / commit.golf / precompile.fast).
    case matrixGrid(active: Int, spark: Int)
    /// 3 crisp vertical signal bars with #F27D52 accent bar (shrincspl-us / Proximity Prize / sig.golf).
    case signalBars([Double])
}

struct YukonTelemetryGraphic: View {
    let motif: YukonTelemetryMotif
    var width: CGFloat? = 44
    var height: CGFloat = 32

    init(motif: YukonTelemetryMotif, size: CGSize = CGSize(width: 44, height: 32)) {
        self.motif = motif
        self.width = size.width
        self.height = size.height
    }

    init(motif: YukonTelemetryMotif, height: CGFloat) {
        self.motif = motif
        self.width = nil
        self.height = height
    }

    var body: some View {
        Canvas { ctx, canvasSize in
            let w = canvasSize.width, h = canvasSize.height
            guard w > 4, h > 4 else { return }
            switch motif {
            case .steppedCurve(let raw):
                let values = raw.count >= 2 ? raw : [0.22, 0.22, 0.44, 0.44, 0.62, 0.78, 0.88]
                let minV = (values.min() ?? 0), maxV = max(minV + 0.05, values.max() ?? 1)
                let padX: CGFloat = 3, padTop: CGFloat = 5, padBottom: CGFloat = 4
                let uw = max(1, w - padX * 2), uh = max(1, h - padTop - padBottom)
                let pts = values.enumerated().map { idx, val in
                    CGPoint(
                        x: padX + uw * CGFloat(idx) / CGFloat(values.count - 1),
                        y: padTop + uh * CGFloat(1.0 - (val - minV) / (maxV - minV))
                    )
                }
                // Baseline hairline
                var axis = Path()
                axis.move(to: CGPoint(x: padX, y: h - padBottom))
                axis.addLine(to: CGPoint(x: w - padX, y: h - padBottom))
                ctx.stroke(axis, with: .color(.white.opacity(0.20)), lineWidth: 0.75)

                var line = Path()
                line.move(to: pts[0])
                for pt in pts.dropFirst() { line.addLine(to: pt) }

                var fill = line
                if let last = pts.last, let first = pts.first {
                    fill.addLine(to: CGPoint(x: last.x, y: h - padBottom))
                    fill.addLine(to: CGPoint(x: first.x, y: h - padBottom))
                    fill.closeSubpath()
                    ctx.fill(
                        fill,
                        with: .linearGradient(
                            Gradient(colors: [.white.opacity(0.16), .white.opacity(0.0)]),
                            startPoint: CGPoint(x: 0, y: padTop),
                            endPoint: CGPoint(x: 0, y: h - padBottom)
                        )
                    )
                }
                ctx.stroke(line, with: .color(.white.opacity(0.90)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                if let last = pts.last {
                    let ring = CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)
                    ctx.fill(Path(ellipseIn: ring), with: .color(Color.yukonSpark))
                    ctx.stroke(Path(ellipseIn: ring), with: .color(.white), lineWidth: 1.1)
                }

            case .radarRing:
                let side = min(w, h) - 6
                let cx = w * 0.5, cy = h * 0.5, r = side * 0.5
                let outer = CGRect(x: cx - r, y: cy - r, width: side, height: side)
                ctx.stroke(Path(ellipseIn: outer), with: .color(.white.opacity(0.85)), lineWidth: 1.3)
                let innerR = r * 0.48
                ctx.stroke(Path(ellipseIn: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2)),
                           with: .color(.white.opacity(0.24)), lineWidth: 0.9)
                // Crisp frontier pip on the rim + center dot
                let dotR: CGFloat = 2.6
                ctx.fill(Path(ellipseIn: CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2)), with: .color(Color.yukonSpark))
                let rimX = cx + r * 0.72, rimY = cy - r * 0.69
                ctx.fill(Path(ellipseIn: CGRect(x: rimX - 2.3, y: rimY - 2.3, width: 4.6, height: 4.6)), with: .color(.white))

            case .triangleNodes:
                let side = min(w, h) - 6
                let cx = w * 0.5, topY = (h - side) * 0.5 + 1, botY = topY + side - 2
                let halfBase = side * 0.52
                let pTop = CGPoint(x: cx, y: topY)
                let pLeft = CGPoint(x: cx - halfBase, y: botY)
                let pRight = CGPoint(x: cx + halfBase, y: botY)
                var tri = Path()
                tri.move(to: pTop); tri.addLine(to: pRight); tri.addLine(to: pLeft); tri.closeSubpath()
                ctx.stroke(tri, with: .color(.white.opacity(0.82)), style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
                for pt in [pLeft, pRight] {
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 2.6, y: pt.y - 2.6, width: 5.2, height: 5.2)), with: .color(.white))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: pTop.x - 3.2, y: pTop.y - 3.2, width: 6.4, height: 6.4)), with: .color(Color.yukonSpark))
                ctx.stroke(Path(ellipseIn: CGRect(x: pTop.x - 3.2, y: pTop.y - 3.2, width: 6.4, height: 6.4)), with: .color(.white), lineWidth: 1.0)

            case .matrixGrid(let active, let spark):
                let side = min(w, h) - 4
                let step = side / 2.6
                let startX = (w - step * 2) * 0.5, startY = (h - step * 2) * 0.5
                let litTotal = max(0, min(9, active))
                let sparkTotal = max(0, min(litTotal, spark))
                for idx in 0..<9 {
                    let row = idx / 3, col = idx % 3
                    let x = startX + CGFloat(col) * step, y = startY + CGFloat(row) * step
                    let dotColor: Color
                    if idx < sparkTotal {
                        dotColor = Color.yukonSpark
                    } else if idx < litTotal {
                        dotColor = .white
                    } else {
                        dotColor = .white.opacity(0.24)
                    }
                    let r: CGFloat = idx < litTotal ? 2.4 : 1.9
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(dotColor))
                }

            case .signalBars(let levels):
                let bars = levels.isEmpty ? [0.95, 0.68, 0.42] : Array(levels.prefix(4))
                let barW: CGFloat = 5.5, gap: CGFloat = 4.5
                let totalW = CGFloat(bars.count) * barW + CGFloat(max(0, bars.count - 1)) * gap
                let startX = (w - totalW) * 0.5, maxH = h - 6, baseY = h - 3
                for (i, lvl) in bars.enumerated() {
                    let clamped = min(max(lvl, 0.18), 1.0)
                    let bh = maxH * CGFloat(clamped)
                    let rect = CGRect(x: startX + CGFloat(i) * (barW + gap), y: baseY - bh, width: barW, height: bh)
                    let color: Color = i == bars.count - 1 ? Color.yukonSpark : (i == 0 ? .white : .white.opacity(0.76))
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 2.2), with: .color(color))
                }
            }
        }
        .frame(maxWidth: width == nil ? .infinity : width, minHeight: height, maxHeight: height)
        .frame(width: width)
        .accessibilityHidden(true)
    }
}

/// Signature Yukon matte mineral color-block card (inspired directly by yukon1.mp4).
struct YukonMineralCardModifier: ViewModifier {
    let tone: YukonTileTone
    var padding: CGFloat = RegentSpacing.md
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.mineral, style: .continuous)
        content
            .padding(padding)
            .background(tone.gradient, in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.11), radius: 12, x: 0, y: 5)
    }
}

extension View {
    func yukonMineralCard(_ tone: YukonTileTone, padding: CGFloat = RegentSpacing.md) -> some View {
        modifier(YukonMineralCardModifier(tone: tone, padding: padding))
    }
}

// MARK: - Geometry & Motion

enum RegentRadius { static let outer: CGFloat = 14, card: CGFloat = 14, mineral: CGFloat = 16, chip: CGFloat = 10 }
enum RegentSpacing {
    static let hairline: CGFloat = 1, xxxs: CGFloat = 2, pillInset: CGFloat = 3, xxs: CGFloat = 4
    static let tight: CGFloat = 5, xs: CGFloat = 6, compact: CGFloat = 8, sm: CGFloat = 10
    static let cardInset: CGFloat = 12, content: CGFloat = 14, md: CGFloat = 16, section: CGFloat = 18
    static let stack: CGFloat = 20, lg: CGFloat = 24, bottomClearance: CGFloat = 28, slideThumb: CGFloat = 48, slideTrackHeight: CGFloat = 56
}
enum RegentListInsets {
    static let standard = EdgeInsets(top: 0, leading: RegentSpacing.md, bottom: 0, trailing: RegentSpacing.md)
    static let padded = EdgeInsets(top: RegentSpacing.xs, leading: RegentSpacing.md, bottom: RegentSpacing.xs, trailing: RegentSpacing.md)
    static let compact = EdgeInsets(top: RegentSpacing.xxs, leading: RegentSpacing.md, bottom: RegentSpacing.xxs, trailing: RegentSpacing.md)
    static let sectionEnd = EdgeInsets(top: RegentSpacing.xs, leading: RegentSpacing.md, bottom: RegentSpacing.md, trailing: RegentSpacing.md)
    static let trailingAction = EdgeInsets(top: 0, leading: RegentSpacing.md, bottom: 0, trailing: RegentSpacing.compact)
    static let buttonRow = EdgeInsets(top: RegentSpacing.xs, leading: 0, bottom: RegentSpacing.xs, trailing: 0)
}
enum RegentMotion {
    static let snappy: Animation = .spring(duration: 0.11, bounce: 0.04)
    static let standard: Animation = .spring(duration: 0.14, bounce: 0.04)
    static let enter: Animation = .spring(duration: 0.14, bounce: 0.04)
    static let exit: Animation = .easeOut(duration: 0.10)
    static let momentum: Animation = .spring(duration: 0.18, bounce: 0.04)
    static let fade: Animation = .easeOut(duration: 0.11)
    static let reduceMotionCrossfade: Animation = .easeOut(duration: 0.10)
    static let bodyDelay: Double = 0.035
    private static let nonUniformDelays: [Double] = [0.0, 0.04, 0.07, 0.095]

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation { reduceMotion ? reduceMotionCrossfade : animation }
    static func transition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .scale(scale: 0.97).combined(with: .offset(y: 6)).combined(with: .opacity), removal: .opacity)
    }
    static func entranceDelay(_ index: Int) -> Double { nonUniformDelays[min(max(index, 0), nonUniformDelays.count - 1)] }
}

private struct RegentEntranceModifier: ViewModifier {
    let baseAnimation: Animation, delay: Double, scales: Bool
    func body(content: Content) -> some View { content }
}

private struct RegentTransitionAccelerator: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {}
    final class Controller: UIViewController {
        private weak var acceleratedContainer: UIView?
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); accelerate(animated) }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); accelerate(animated) }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); resetSpeed() }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); resetSpeed() }
        private func accelerate(_ animated: Bool) {
            guard animated, let coord = sequence(first: self as UIViewController, next: \.parent)
                .compactMap({ $0.navigationController?.transitionCoordinator ?? $0.transitionCoordinator }).first,
                  coord.isAnimated, !coord.isInteractive else { return }
            let container = coord.containerView; acceleratedContainer = container; container.layer.speed = 3.0
            coord.notifyWhenInteractionChanges { ctx in if ctx.isInteractive { ctx.containerView.layer.speed = 1.0 } }
            coord.animate(alongsideTransition: nil) { ctx in ctx.containerView.layer.speed = 1.0 }
        }
        private func resetSpeed() { acceleratedContainer?.layer.speed = 1.0; acceleratedContainer = nil }
    }
}

private struct RegentSheet: ViewModifier {
    let detents: Set<PresentationDetent>
    func body(content: Content) -> some View {
        content.presentationDetents(detents).presentationDragIndicator(.visible).presentationCornerRadius(24).presentationBackground(Color.regentBg)
    }
}

private struct RegentFastBoolSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let heightFraction: CGFloat, onDismiss: (() -> Void)?, sheetContent: () -> SheetContent
    @Environment(\.regentChapter) private var chapter
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
            sheetContent()
                .regentFastNavigation()
                .environment(\.regentChapter, chapter)
                .preferredColorScheme(colorScheme)
                .tint(Color.regentChrome)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(24)
                .presentationBackground(Color.regentBg)
                .modifier(RegentOptionalFractionDetentModifier(heightFraction: heightFraction))
        }
    }
}

private struct RegentFastSheetModifier<Item: Identifiable, SheetContent: View>: ViewModifier {
    @Binding var item: Item?
    let heightFraction: CGFloat, onDismiss: (() -> Void)?, sheetContent: (Item) -> SheetContent
    @Environment(\.regentChapter) private var chapter
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.sheet(item: $item, onDismiss: onDismiss) { current in
            sheetContent(current)
                .regentFastNavigation()
                .environment(\.regentChapter, chapter)
                .preferredColorScheme(colorScheme)
                .tint(Color.regentChrome)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(24)
                .presentationBackground(Color.regentBg)
                .modifier(RegentOptionalFractionDetentModifier(heightFraction: heightFraction))
        }
    }
}

private struct RegentOptionalFractionDetentModifier: ViewModifier {
    let heightFraction: CGFloat
    func body(content: Content) -> some View {
        if heightFraction < 0.99 {
            content.presentationDetents([.fraction(max(0.35, min(0.95, heightFraction))), .large])
        } else {
            content
        }
    }
}

extension View {
    func bodyFadeEntrance(after headlineIndex: Int = 0) -> some View {
        modifier(RegentEntranceModifier(baseAnimation: RegentMotion.fade, delay: RegentMotion.entranceDelay(headlineIndex) + RegentMotion.bodyDelay, scales: false))
    }
    func controlEntrance(delay: Double) -> some View {
        modifier(RegentEntranceModifier(baseAnimation: RegentMotion.enter, delay: min(max(delay, 0), 0.095), scales: true))
    }
    func regentSheet(detents: Set<PresentationDetent> = [.large]) -> some View { modifier(RegentSheet(detents: detents)) }
    func regentFastNavigation() -> some View {
        background { RegentTransitionAccelerator().allowsHitTesting(false).accessibilityHidden(true) }
    }
    func regentFastSheet<Item: Identifiable, SheetContent: View>(item: Binding<Item?>, heightFraction: CGFloat = 1.0, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> SheetContent) -> some View {
        modifier(RegentFastSheetModifier(item: item, heightFraction: heightFraction, onDismiss: onDismiss, sheetContent: content))
    }
    func regentFastSheet<SheetContent: View>(isPresented: Binding<Bool>, heightFraction: CGFloat = 1.0, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> SheetContent) -> some View {
        modifier(RegentFastBoolSheetModifier(isPresented: isPresented, heightFraction: heightFraction, onDismiss: onDismiss, sheetContent: content))
    }
}

struct RegentEmblem: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width / 5, rect.height / 3), origin = CGPoint(x: rect.midX - unit * 2.5, y: rect.midY - unit * 1.5)
        var path = Path()
        for row in 0..<3 {
            for col in 0..<5 where row > 0 || col.isMultiple(of: 2) {
                path.addRect(CGRect(x: origin.x + CGFloat(col) * unit, y: origin.y + CGFloat(row) * unit, width: unit, height: unit).insetBy(dx: unit * 0.025, dy: unit * 0.025))
            }
        }
        return path
    }
}

/// Editorial Yukon statement card for empty states (inspired by yukon1.mp4's white hero statement block).
struct RegentEmptyState: View {
    let title, detail, actionTitle: String
    let action: () -> Void
    @Environment(\.regentChapter) private var chapter

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            HStack {
                RegentEmblem().fill(chapter.key).frame(width: 30, height: 18).accessibilityHidden(true)
                Spacer()
                Circle().fill(Color.yukonSpark).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            Text(title)
                .font(.regentDisplay(24))
                .tracking(-0.5)
                .foregroundStyle(Color.regentChrome)
                .multilineTextAlignment(.leading)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.regentBody(15))
                .lineSpacing(2)
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
                .bodyFadeEntrance()
            Button(actionTitle, action: action)
                .buttonStyle(RegentPrimaryButtonStyle(fillsWidth: true))
                .padding(.top, RegentSpacing.xs)
                .controlEntrance(delay: 0.07)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.lg)
    }
}

// MARK: - Grouped Lists & Surfaces

struct RegentSection<Content: View, Header: View, Footer: View>: View {
    private let content: Content, header: Header, footer: Footer
    private var boxed = true
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) { self.content = content(); self.header = header(); self.footer = footer() }
    func unboxed() -> Self { var copy = self; copy.boxed = false; return copy }
    var body: some View {
        Section { content } header: { header.regentEyebrowStyle(12) } footer: { footer.font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted) }
            .listRowBackground(boxed ? Color.regentSurface : Color.clear).listRowSeparatorTint(Color.regentBorder).listSectionSeparator(.hidden)
    }
}
extension RegentSection where Header == EmptyView, Footer == EmptyView { init(@ViewBuilder content: () -> Content) { self.init(content: content, header: { EmptyView() }, footer: { EmptyView() }) } }
extension RegentSection where Footer == EmptyView { init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) { self.init(content: content, header: header, footer: { EmptyView() }) } }
extension RegentSection where Header == EmptyView { init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) { self.init(content: content, header: { EmptyView() }, footer: footer) } }
extension RegentSection where Header == Text, Footer == EmptyView {
    init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) { self.init(content: content, header: { Text(titleKey) }, footer: { EmptyView() }) }
    @_disfavoredOverload init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) { self.init(content: content, header: { Text(title) }, footer: { EmptyView() }) }
}
extension View {
    func regentGroupedList(_ backdrop: RegentBackdropStyle = .plain) -> some View { scrollContentBackground(.hidden).font(.regentBody(16)).foregroundStyle(Color.regentChrome).regentBackdrop(backdrop) }
    func regentCard(padding: CGFloat = 16) -> some View { modifier(RegentCardModifier(padding: padding)) }
    func regentDisc(_ diameter: CGFloat) -> some View {
        font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.regentChrome)
            .frame(width: diameter, height: diameter)
            .background(Color.regentSurface, in: Circle())
            .overlay(Circle().strokeBorder(Color.regentBorder, lineWidth: 1))
    }
}
struct RegentCardModifier: ViewModifier {
    var padding: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
        content
            .padding(padding)
            .background(Color.regentSurface, in: shape)
            .overlay(shape.strokeBorder(Color.regentBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.045), radius: 8, x: 0, y: 2)
    }
}
struct RegentDivider: View {
    enum Tone: Sendable { case rule, border }
    var tone: Tone = .rule
    var body: some View { Rectangle().fill(Color.regentBorder).frame(height: RegentSpacing.hairline) }
}
struct RegentBalanceGlow: View {
    var body: some View { EmptyView() }
}
struct RegentHairlines<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { Group(subviews: content) { rows in VStack(spacing: 0) { ForEach(rows) { row in if row.id != rows.first?.id { RegentDivider(tone: .rule) }; row } } } }
}
struct RegentFactRow<Value: View>: View {
    let label: String; @ViewBuilder let value: Value
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: RegentSpacing.md) { labelText; Spacer(minLength: 0); value.multilineTextAlignment(.trailing) }
            VStack(alignment: .leading, spacing: 4) { labelText; value }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 12).accessibilityElement(children: .combine)
    }
    private var labelText: some View { Text(label).font(.regentBody(14, relativeTo: .subheadline)).foregroundStyle(Color.regentTextMuted) }
}
extension RegentFactRow where Value == RegentFactValue { init(_ label: String, value: String, mono: Bool = false) { self.init(label: label) { RegentFactValue(text: value, mono: mono) } } }
struct RegentFactValue: View {
    let text: String, mono: Bool
    var body: some View { Text(text).font(mono ? .regentMono(13, relativeTo: .footnote) : .regentMedium(15, relativeTo: .subheadline)).foregroundStyle(Color.regentChrome).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
}
struct RegentPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    var fillsWidth = true
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label.font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentOnChrome).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 48).padding(.horizontal, 22).padding(.vertical, RegentSpacing.xs)
            .background(isEnabled ? (pressed ? Color.regentChromePressed : Color.regentChrome) : Color.regentPillDone, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
struct RegentSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
        configuration.label.font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.regentChrome).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 48).padding(.horizontal, 16).padding(.vertical, RegentSpacing.xs)
            .background(Color.regentSurface, in: shape)
            .overlay(shape.strokeBorder(Color.regentBorder, lineWidth: 1))
            .contentShape(shape).opacity(isEnabled ? 1 : 0.45).scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.98 : 1).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
struct RegentPressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.98 : 1).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - Privacy Boundary Pill

struct PrivacyBoundaryPill: View {
    let route: InferenceRoute
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showExplanation = false
    private var boundary: PrivacyBoundary { route.privacyBoundary }
    private var compactLabel: String {
        switch route { case .hybridAuto: "Auto · Hybrid"; case .onDeviceNanbeige, .onDeviceInkling: "On-Device"; case .cloakMac: "Cloak Desktop"; case .venice(_, _, let t): "Venice \(t.label)"; case .boundless: "Boundless MPP" }
    }
    private var pillSymbol: String {
        switch route {
        case .hybridAuto: "sparkles.rectangle.stack.fill"
        case .cloakMac: "laptopcomputer.and.iphone"
        default: boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill"
        }
    }
    private var tone: Color { boundary.leavesDevice ? chapter.key : Color.regentSuccess }

    var body: some View {
        Button { showExplanation = true } label: {
            HStack(spacing: 6) {
                Circle().fill(boundary.leavesDevice ? Color.yukonSpark : Color.regentSuccess).frame(width: 6, height: 6)
                Image(systemName: pillSymbol).font(.caption.weight(.semibold)).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(compactLabel).font(.regentMono(11, relativeTo: .caption)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(tone)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Color.regentSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(tone.opacity(0.28), lineWidth: 1))
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityLabel("Privacy boundary: \(boundary.badge)")
        .accessibilityHint("Shows what data stays on your iPhone and what crosses the network.")
        .regentFastSheet(isPresented: $showExplanation, heightFraction: 0.55) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(boundary.badge, systemImage: pillSymbol).font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(tone)
                        Text(boundary.detail).font(.regentBody(15)).lineSpacing(2).foregroundStyle(Color.regentProse)
                        if boundary.leavesDevice {
                            Text("Regents Mobile uses ephemeral direct HTTPS (no cookies or cache). To mask your IP address, route this app through a VPN such as WireGuard or Orbot in iOS Settings. iCloud Private Relay does not cover these HTTPS requests.").font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted)
                        }
                    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding()
                }.regentBackdrop(.plain).navigationTitle("Chat privacy").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .chat) }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showExplanation = false } }
                }
            }
        }
    }
}

struct RegentCopyButton: View {
    enum Style { case icon, compactPill, labeled(String) }
    let text: String, style: Style, haptic: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var copyCount = 0
    init(_ text: String, style: Style = .icon, haptic: Bool = true) { self.text = text; self.style = style; self.haptic = haptic }
    var body: some View {
        Button { UIPasteboard.general.string = text; copied = true; copyCount += 1 } label: { labelContent }
            .buttonStyle(RegentPressScaleButtonStyle()).animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: copied)
            .sensoryFeedback(.success, trigger: haptic ? copyCount : 0)
            .task(id: copyCount) { guard copyCount > 0 else { return }; do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }; copied = false }
    }
    @ViewBuilder private var labelContent: some View {
        let symbol = copied ? "checkmark" : "doc.on.doc", fg = copied ? Color.regentSuccess : Color.regentChrome
        switch style {
        case .icon: Image(systemName: symbol).font(.regentIconSmallMedium).foregroundStyle(fg).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        case .compactPill: HStack(spacing: RegentSpacing.tight) { Image(systemName: symbol).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)); Text(copied ? "Copied" : "Copy") }.font(.regentSemiBold(12, relativeTo: .caption)).foregroundStyle(fg).padding(.horizontal, RegentSpacing.sm).frame(minHeight: 34).background(Color.regentTrack, in: Capsule())
        case .labeled(let title): HStack(spacing: RegentSpacing.xs) { Text(copied ? "Copied" : title).font(.regentMono(13, relativeTo: .footnote)).lineLimit(1); Image(systemName: symbol).font(.regentIconSmallMedium).contentTransition(reduceMotion ? .identity : .symbolEffect(.replace)) }.foregroundStyle(fg)
        }
    }
}

struct RegentPillPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    var equalWidth: Bool = true, symbol: ((Option) -> String?)? = nil
    let label: (Option) -> String
    @Namespace private var indicator
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectionTicks = 0
    init(_ options: [Option], selection: Binding<Option>, equalWidth: Bool = true, symbol: ((Option) -> String?)? = nil, label: @escaping (Option) -> String) {
        self.options = options; self._selection = selection; self.equalWidth = equalWidth; self.symbol = symbol; self.label = label
    }
    var body: some View {
        Group {
            if typeSize.isAccessibilitySize && options.count > 2 { LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: RegentSpacing.compact) { ForEach(options) { pillButton(for: $0) } } }
            else { HStack(spacing: RegentSpacing.compact) { ForEach(options) { pillButton(for: $0) } } }
        }.sensoryFeedback(.selection, trigger: selectionTicks)
    }
    private func pillButton(for option: Option) -> some View {
        let isSelected = selection == option
        return Button { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { selection = option }; selectionTicks += 1 } label: {
            HStack(spacing: RegentSpacing.xs) { if let icon = symbol?(option) { Image(systemName: icon).font(.regentIconSmallMedium) }; Text(label(option)).font(.regentMedium(13, relativeTo: .footnote)).lineLimit(1).minimumScaleFactor(0.85) }
            .foregroundStyle(isSelected ? Color.regentOnChrome : Color.regentChrome).padding(.horizontal, equalWidth ? RegentSpacing.xs : RegentSpacing.content)
            .frame(maxWidth: (equalWidth || (typeSize.isAccessibilitySize && options.count > 2)) ? .infinity : nil, minHeight: 36)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous).fill(chapter.key).matchedGeometryEffect(id: "regent-pill-picker", in: indicator)
                } else {
                    RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous).fill(Color.regentSurface)
                        .overlay(RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous).strokeBorder(Color.regentBorder, lineWidth: 1))
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(RegentPressScaleButtonStyle()).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct RegentAdaptiveRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var alignment: VerticalAlignment = .center, horizontalSpacing: CGFloat = RegentSpacing.md, verticalSpacing: CGFloat = RegentSpacing.xs
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: verticalSpacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: horizontalSpacing))
        layout { leading().frame(maxWidth: .infinity, alignment: .leading); trailing() }
    }
}

// MARK: - CoreImage QR & Formatting

struct QRCodeView: View {
    let payload: String
    @Environment(\.displayScale) private var displayScale
    @State private var qrImage: UIImage?
    @State private var failedPayload: String?
    private final class Store: @unchecked Sendable {
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 16; return c }()
    }
    nonisolated private static let store = Store()
    nonisolated static func clearCache() { store.cache.removeAllObjects() }
    nonisolated private static func cacheKey(payload: String, pixelSize: Int) -> NSString { "\(pixelSize):\(payload)" as NSString }
    nonisolated private static func generateImage(payload: String, pixelSize: Int) -> UIImage? {
        let key = cacheKey(payload: payload, pixelSize: pixelSize)
        if let cached = store.cache.object(forKey: key) { return cached }
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(payload.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(CGFloat(pixelSize) / max(1, output.extent.width))), scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = store.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = UIImage(cgImage: cg); store.cache.setObject(image, forKey: key); return image
    }
    var body: some View {
        GeometryReader { proxy in
            let pixelSize = max(120, Int((max(120, min(proxy.size.width, proxy.size.height)) * displayScale).rounded()))
            let key = Self.cacheKey(payload: payload, pixelSize: pixelSize), displayed = qrImage ?? Self.store.cache.object(forKey: key)
            Group {
                if let displayed {
                    Image(uiImage: displayed).interpolation(.none).resizable().scaledToFit()
                        .padding(RegentSpacing.cardInset)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous).strokeBorder(Color.regentBorder, lineWidth: 1))
                }
                else if failedPayload == payload { ContentUnavailableView("QR Unavailable", systemImage: "qrcode") }
                else { RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous).fill(Color.regentSurface).overlay { ProgressView().regentAccentTint() } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).task(id: "\(pixelSize):\(payload)") {
                if let cached = Self.store.cache.object(forKey: key) { qrImage = cached; failedPayload = nil; return }
                let generated = await Task.detached(priority: .userInitiated) { Self.generateImage(payload: payload, pixelSize: pixelSize) }.value
                if !Task.isCancelled { qrImage = generated; failedPayload = generated == nil ? payload : nil }
            }
        }
    }
}
enum ByteFormatters {
    static func formatBytes(_ bytes: Int64) -> String {
        let c = max(0, bytes); if c >= 1_000_000_000 { return String(format: "%.2f GB", ((Double(c) / 1_000_000_000) * 100).rounded() / 100) }
        let mb = Double(c) / 1_000_000; return mb >= 10 ? String(format: "%.0f MB", mb.rounded()) : String(format: "%.1f MB", (mb * 10).rounded() / 10)
    }
}
