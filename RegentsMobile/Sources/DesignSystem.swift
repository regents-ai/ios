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

// MARK: - Reusable Surfaces & Controls (44pt+ Targets, Reduce Motion Safe)

struct RegentCardModifier: ViewModifier {
    var elevated: Bool = false
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(elevated ? Color.regentSurfaceElevated : Color.regentSurface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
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
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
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
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.regentBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

// MARK: - Honest Cloak-Style Privacy Boundary Pill

struct PrivacyBoundaryPill: View {
    let boundary: PrivacyBoundary
    @State private var showExplanation = false

    var body: some View {
        Button {
            showExplanation = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill")
                    .font(.caption.weight(.semibold))
                Text(boundary.badge)
                    .font(.regentMono(11, relativeTo: .caption2))
                    .lineLimit(1)
            }
            .foregroundStyle(boundary.leavesDevice ? Color.regentAccent : Color.regentSuccess)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                (boundary.leavesDevice ? Color.regentAccent : Color.regentSuccess)
                    .opacity(0.12)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 32)
        .accessibilityLabel("Privacy boundary: \(boundary.badge)")
        .accessibilityHint("Shows what data stays on your iPhone and what crosses the network.")
        .popover(isPresented: $showExplanation) {
            VStack(alignment: .leading, spacing: 10) {
                Label(boundary.badge, systemImage: boundary.leavesDevice ? "network.badge.shield.half.filled" : "lock.shield.fill")
                    .font(.regentSemiBold(15))
                    .foregroundStyle(boundary.leavesDevice ? Color.regentAccent : Color.regentSuccess)
                Text(boundary.detail)
                    .font(.regentBody(14))
                    .foregroundStyle(Color.regentText)
                if boundary.leavesDevice {
                    Text("Tip: Regents Mobile uses ephemeral direct HTTPS (no cookies or cache). Enable Apple iCloud Private Relay, WireGuard, or Orbot VPN in iOS Settings to mask your IP address.")
                        .font(.regentBody(13))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }
            .padding(16)
            .frame(maxWidth: 320, alignment: .leading)
            .presentationCompactAdaptation(.popover)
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
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
