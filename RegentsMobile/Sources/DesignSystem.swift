import CoreImage.CIFilterBuiltins
import RegentsCore
import SwiftUI
import UIKit

// MARK: - Regent Color System (Adaptive Light/Dark via Assets.xcassets)

extension Color {
    static let regentBg = Color("RegentBg")
    static let regentSurface = Color("RegentSurface")
    static let regentSurfaceElevated = Color("RegentSurfaceElevated")
    static let regentBorder = Color("RegentBorder")
    static let regentText = Color("RegentText")
    static let regentTextMuted = Color("RegentTextMuted")
    static let regentAccent = Color("RegentAccent")
    static let regentOnAccent = Color("RegentOnAccent")
    static let regentSuccess = Color("RegentSuccess")
    static let regentError = Color("RegentError")
    static let regentWarning = Color("RegentWarning")
}

// MARK: - Geist Typography with Dynamic Type Scaling

extension Font {
    static func regentDisplay(_ size: CGFloat = 24, relativeTo textStyle: TextStyle = .title2) -> Font {
        .custom("GeistPixel-Circle", size: size, relativeTo: textStyle)
    }

    static func regentBody(_ size: CGFloat = 15, relativeTo textStyle: TextStyle = .body) -> Font {
        .custom("Geist-Regular", size: size, relativeTo: textStyle)
    }

    static func regentMedium(_ size: CGFloat = 15, relativeTo textStyle: TextStyle = .body) -> Font {
        .custom("Geist-Medium", size: size, relativeTo: textStyle)
    }

    static func regentSemiBold(_ size: CGFloat = 16, relativeTo textStyle: TextStyle = .headline) -> Font {
        .custom("Geist-SemiBold", size: size, relativeTo: textStyle)
    }

    static func regentMono(_ size: CGFloat = 13, relativeTo textStyle: TextStyle = .footnote) -> Font {
        .custom("GeistMono-Regular", size: size, relativeTo: textStyle)
    }
}

// MARK: - Appearance Preference

enum RegentAppearance: String, CaseIterable, Identifiable {
    case system
    case dark
    case light

    static var preferenceKey: String {
        #if DEBUG
        if UIPreviewMode.current != nil { return "regents.showcase.appearance" }
        #endif
        return "regents.appearance"
    }

    @MainActor static let preferenceStore: UserDefaults = {
        #if DEBUG
        if UIPreviewMode.current != nil {
            guard let store = UserDefaults(suiteName: "RegentsShowcaseAppearance") else {
                preconditionFailure("Could not open showcase preferences")
            }
            // Launch arguments take precedence over subsequent changes to the same key.
            let arguments = store.volatileDomain(forName: UserDefaults.argumentDomain)
            let theme = (arguments["regents.appearance"] as? String).flatMap(RegentAppearance.init(rawValue:))
            store.set((theme ?? .system).rawValue, forKey: preferenceKey)
            return store
        }
        #endif
        return .standard
    }()

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

// MARK: - Geometry & Motion

enum RegentRadius {
    static let outer: CGFloat = 20
    static let card: CGFloat = 16
    static let control: CGFloat = 12
    static let chip: CGFloat = 10
}

enum RegentSpacing {
    static let xs: CGFloat = 6
    static let sm: CGFloat = 10
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
}

enum RegentMotion {
    static let standard = Animation.spring(duration: 0.35, bounce: 0)
    static let momentum = Animation.spring(duration: 0.32, bounce: 0.18)
    static let snappy = Animation.snappy(duration: 0.18)
    static let reduceMotionCrossfade = Animation.easeOut(duration: 0.14)

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduceMotionCrossfade : animation
    }

    static func transition(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.94, anchor: .top).combined(with: .opacity),
            removal: .opacity
        )
    }
}

private struct StaggeredEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let index: Int

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 6)
            .onAppear {
                // Four beats fit within 260 ms, including the final settle.
                let delay = Double(min(max(index, 0), 3)) * 0.04
                let settle = Animation.spring(duration: 0.14, bounce: 0).delay(delay)
                let animation = RegentMotion.animation(settle, reduceMotion: reduceMotion)
                withAnimation(animation) { appeared = true }
            }
    }
}

extension View {
    func staggeredEntrance(_ index: Int) -> some View {
        modifier(StaggeredEntrance(index: index))
    }

    func regentSheet(detents: Set<PresentationDetent> = [.large]) -> some View {
        presentationDetents(detents)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(24)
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

struct RegentEmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            Image(systemName: symbol)
                .font(.title2.weight(.medium))
                .foregroundStyle(Color.regentAccent)
                .frame(width: 48, height: 48)
                .background(Color.regentAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: RegentRadius.control))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                Text(title)
                    .font(.regentSemiBold(23, relativeTo: .title2))
                    .foregroundStyle(Color.regentText)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(.regentBody(15))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(actionTitle, action: action)
                .buttonStyle(RegentPrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(RegentSpacing.lg)
        .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.outer))
        .overlay {
            RoundedRectangle(cornerRadius: RegentRadius.outer)
                .strokeBorder(Color.regentBorder, lineWidth: 0.5)
        }
        .staggeredEntrance(0)
    }
}

// MARK: - Reusable Surfaces & Controls (44pt+ Targets, Reduce Motion Safe)

struct RegentCardModifier: ViewModifier {
    var elevated: Bool = false
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(elevated ? Color.regentSurfaceElevated : Color.regentSurface)
            .clipShape(RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous)
                    .strokeBorder(Color.regentBorder.opacity(0.65), lineWidth: 1)
            )
    }
}

extension View {
    func regentCard(elevated: Bool = false, padding: CGFloat = 16) -> some View {
        modifier(RegentCardModifier(elevated: elevated, padding: padding))
    }
}

struct RegentPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.regentSemiBold(15, relativeTo: .callout))
            .foregroundStyle(Color.regentOnAccent)
            .frame(maxWidth: .infinity, minHeight: 46)
            .padding(.horizontal, 16)
            .background(Color.regentAccent.opacity(isEnabled ? 1 : 0.45))
            .clipShape(RoundedRectangle(cornerRadius: RegentRadius.control, style: .continuous))
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct RegentSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.regentMedium(15, relativeTo: .callout))
            .foregroundStyle(Color.regentText.opacity(isEnabled ? 1 : 0.45))
            .frame(maxWidth: .infinity, minHeight: 46)
            .padding(.horizontal, 16)
            .background(Color.regentSurfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: RegentRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: RegentRadius.control, style: .continuous)
                    .strokeBorder(Color.regentBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.97 : 1)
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
    private var boundary: PrivacyBoundary { route.privacyBoundary }
    private var compactLabel: String {
        switch route {
        case .onDeviceInkling: boundary.badge
        case .venice(_, _, let tier): "Venice \(tier.label)"
        case .boundless: "Boundless MPP"
        }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showExplanation = false

    var body: some View {
        Button {
            showExplanation = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill")
                    .font(.caption.weight(.semibold))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                if boundary.leavesDevice {
                    Text(compactLabel)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(boundary.leavesDevice ? Color.regentAccent : Color.regentSuccess)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                (boundary.leavesDevice ? Color.regentAccent : Color.regentSuccess)
                    .opacity(0.12)
            )
            .clipShape(Capsule())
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
                        Label(boundary.badge, systemImage: boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill")
                            .font(.regentSemiBold(15))
                            .foregroundStyle(boundary.leavesDevice ? Color.regentAccent : Color.regentSuccess)
                        Text(boundary.detail)
                            .font(.regentBody(14))
                            .foregroundStyle(Color.regentText)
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
                .navigationTitle("Chat privacy")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showExplanation = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

// MARK: - Native CoreImage QR Code Renderer

struct QRCodeView: View {
    let payload: String

    private var qrImage: UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    var body: some View {
        if let qrImage {
            Image(uiImage: qrImage)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: RegentRadius.control, style: .continuous))
        } else {
            ContentUnavailableView("QR Unavailable", systemImage: "qrcode")
        }
    }
}

// MARK: - Formatting Helpers

enum ByteFormatters {
    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
