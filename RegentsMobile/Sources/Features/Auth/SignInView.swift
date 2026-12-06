import AuthenticationServices
import RegentsCore
import RegentsWallet
import SwiftUI
import UIKit

struct SignInView: View {
    enum AuthMethod: String, CaseIterable, Identifiable {
        case email = "Email"
        case sms = "SMS"
        var id: String { rawValue }
    }

    private enum SubmittingKind: Equatable {
        case apple
        case passkey
        case otp
    }

    @Bindable var model: AppModel
    var onScannedQR: ((RegentUniversalQR) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var method: AuthMethod = .email
    @State private var identifier = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var submitting: SubmittingKind?
    @State private var localError: String?
    @State private var showingQRScanner = false
    @State private var showingExpressFunding = false

    @Namespace private var selector
    @FocusState private var identifierFocused: Bool
    @ScaledMetric(relativeTo: .title3) private var codeFieldHeight: CGFloat = 50

    private var isSubmitting: Bool { submitting != nil }

    private var showsForm: Bool {
        #if DEBUG
        if model.previewMode != nil { return true }
        #endif
        return model.walletConfig != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                    VStack(spacing: RegentSpacing.sm) {
                        RegentEmblem()
                            .fill(.regentAccent)
                            .frame(width: 40, height: 24)
                            .padding(.bottom, RegentSpacing.xs)
                            .accessibilityHidden(true)
                        Text(stepTitle)
                            .font(.regentDisplay(24))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(instructions)
                            .font(.regentBody(16))
                            .lineSpacing(1.2)
                            .foregroundStyle(.regentKeyMuted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)

                    if showsForm {
                        if codeSent {
                            verificationEntry
                                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                        } else {
                            instantAuthActions
                                .transition(RegentMotion.transition(reduceMotion: reduceMotion))

                            orDivider

                            accountEntry
                                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                            Label("Wallet sign-in unavailable", systemImage: "wrench.and.screwdriver")
                                .font(.regentDisplay(17, relativeTo: .headline))
                                .foregroundStyle(Color.regentWarning)
                            Text("This build needs Privy and Coinbase project settings to open a wallet. You can still use chat or scan a Cloak QR.")
                                .font(.regentBody(14))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .regentCard()

                        scanQRButton
                    }

                    if let localError {
                        Text(localError)
                            .font(.regentBody(14))
                            .foregroundStyle(Color.regentError)
                            .accessibilityLabel("Sign-in error, \(localError)")
                    }
                }
                .padding(RegentSpacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .regentBackdrop(.glows)
            .foregroundStyle(.regentText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: method)
        .sheet(isPresented: $showingQRScanner) {
            RegentUniversalQRScannerSheet(
                title: "Scan QR Code",
                subtitle: "Pair Cloak on Mac, approve a regents.sh sign-in, connect an agent, or scan a Base address."
            ) { qr in
                handleScannedQR(qr)
            }
            .environment(\.regentChapter, chapter)
        }
        .sheet(isPresented: $showingExpressFunding, onDismiss: {
            dismiss()
        }) {
            ExpressFundingOnboardingSheet(model: model) {
                showingExpressFunding = false
            }
            .environment(\.regentChapter, chapter)
        }
        .regentSheet()
    }

    private var stepTitle: String {
        guard codeSent else { return "Sign in to Regents" }
        #if DEBUG
        if model.previewMode != nil { return "Verification preview" }
        #endif
        return method == .email ? "Check your email" : "Check your messages"
    }

    private var instructions: String {
        guard codeSent else { return "Open your Base smart account in seconds with Apple, Passkey, QR, or a one-time code." }
        #if DEBUG
        if model.previewMode != nil { return "Try entering a six-digit code. No code was sent." }
        #endif
        return "Enter the six-digit code sent to \(identifier)."
    }

    // MARK: - Instant 1-Tap Onboarding (Apple / Passkey / Universal QR)

    private var instantAuthActions: some View {
        VStack(spacing: RegentSpacing.sm) {
            Button {
                Task { await signInWithApple() }
            } label: {
                HStack(spacing: RegentSpacing.compact) {
                    if submitting == .apple {
                        ProgressView()
                            .tint(Color.regentOnChrome)
                    } else {
                        Image(systemName: "apple.logo")
                            .font(.regentIconAction)
                    }
                    Text(submitting == .apple ? "Opening Apple Sign-In…" : "Continue with Apple")
                }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(isSubmitting)
            .accessibilityHint("Signs in with your Apple Account and opens your Base smart account.")

            Button {
                Task { await signInWithPasskey() }
            } label: {
                HStack(spacing: RegentSpacing.compact) {
                    if submitting == .passkey {
                        ProgressView()
                            .tint(Color.regentChrome)
                    } else {
                        Image(systemName: "person.badge.key.fill")
                            .font(.regentIconMedium)
                    }
                    Text(submitting == .passkey ? "Verifying Passkey…" : "Continue with Passkey")
                }
            }
            .buttonStyle(RegentSecondaryButtonStyle())
            .disabled(isSubmitting)
            .accessibilityHint("Uses Face ID or iCloud Keychain passkey for regents.sh.")

            scanQRButton
        }
    }

    private var scanQRButton: some View {
        Button {
            localError = nil
            showingQRScanner = true
        } label: {
            HStack(spacing: RegentSpacing.cardInset) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.regentIconAction)
                    .foregroundStyle(chapter.key)
                    .frame(width: 44, height: 44)
                    .background(Color.regentTintFill(chapter.key), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Scan QR from Cloak or regents.sh")
                        .font(.regentSemiBold(15, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Link a desktop session, Cloak Mac, or agent instantly")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
                    .accessibilityHidden(true)
            }
            .regentCard(padding: RegentSpacing.cardInset)
        }
        .buttonStyle(RegentPressScaleButtonStyle())
        .disabled(isSubmitting)
        .accessibilityHint("Opens the camera to scan a Cloak Mac invite or regents.sh sign-in QR code.")
    }

    private var orDivider: some View {
        HStack(spacing: RegentSpacing.sm) {
            RegentDivider(tone: .border)
            Text("or use a one-time code")
                .font(.regentBody(12, relativeTo: .caption))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize()
            RegentDivider(tone: .border)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Email / SMS OTP Fallback

    private var accountEntry: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            HStack(spacing: 0) {
                ForEach(AuthMethod.allCases) { item in
                    Button {
                        withAnimation(RegentMotion.animation(RegentMotion.momentum, reduceMotion: reduceMotion)) {
                            guard method != item else { return }
                            method = item
                            identifier = ""
                            localError = nil
                        }
                    } label: {
                        Label(item.rawValue, systemImage: item == .email ? "envelope" : "message")
                            .font(.regentSemiBold(15, relativeTo: .callout))
                            .foregroundStyle(item == method ? Color.regentOnChrome : Color.regentChrome)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                if item == method {
                                    if reduceMotion {
                                        Capsule().fill(Color.regentChrome)
                                    } else {
                                        Capsule().fill(Color.regentChrome)
                                            .matchedGeometryEffect(id: "method", in: selector)
                                    }
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(method == item ? .isSelected : [])
                }
            }
            .padding(RegentSpacing.pillInset)
            .background(Color.regentTrack, in: Capsule())
            .disabled(isSubmitting)

            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text(method == .email ? "Email address" : "Phone number with country code")
                    .font(.regentMedium(14, relativeTo: .subheadline))
                TextField(method == .email ? "you@example.com" : "+15551234567", text: $identifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(method == .email ? .emailAddress : .phonePad)
                    .textContentType(method == .email ? .emailAddress : .telephoneNumber)
                    .font(.regentBody(16))
                    .foregroundStyle(Color.regentProse)
                    .accessibilityLabel(method == .email ? "Email address" : "Phone number with country code")
                    .focused($identifierFocused)
                    .disabled(isSubmitting)
            }
            .regentCard()
            Button {
                Task { await sendCode() }
            } label: {
                if submitting == .otp { ProgressView().tint(Color.regentOnChrome) } else { Text("Send Code") }
            }
            .buttonStyle(RegentSecondaryButtonStyle())
            .accessibilityHint("Sends a six-digit sign-in code.")
            .disabled(isSubmitting || identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var verificationEntry: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text("Verification code").font(.regentMedium(14, relativeTo: .subheadline))
                VerificationCodeField(code: $code)
                    .frame(height: codeFieldHeight)
                    .padding(.horizontal, RegentSpacing.sm)
                    .background(Color.regentBg, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    .disabled(isSubmitting)
            }
            .regentCard()
            Button {
                Task { await verifyCode() }
            } label: {
                if submitting == .otp { ProgressView().tint(Color.regentOnChrome) } else { Text("Verify & Open Wallet") }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(isSubmitting || code.count != 6)

            Button("Use a different \(method == .email ? "email address" : "number")") {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    codeSent = false
                    code = ""
                    localError = nil
                }
                identifierFocused = true
            }
            .buttonStyle(RegentSecondaryButtonStyle())
            .disabled(isSubmitting)
        }
    }

    // MARK: - Auth Actions

    private func signInWithApple() async {
        #if DEBUG
        if model.previewMode != nil {
            showingExpressFunding = true
            return
        }
        #endif
        localError = nil
        submitting = .apple
        defer { submitting = nil }
        do {
            try await model.signInWithApple()
            completeSignIn()
        } catch let authError as ASAuthorizationError where authError.code == .canceled {
            // Silent dismiss when the user cancels Apple Sign-In.
        } catch let webError as ASWebAuthenticationSessionError where webError.code == .canceledLogin {
            // Silent dismiss when the user cancels the Apple OAuth prompt.
        } catch {
            localError = error.localizedDescription
        }
    }

    private func signInWithPasskey() async {
        #if DEBUG
        if model.previewMode != nil {
            showingExpressFunding = true
            return
        }
        #endif
        localError = nil
        submitting = .passkey
        defer { submitting = nil }
        do {
            try await model.signInWithPasskey(createIfNeeded: true)
            completeSignIn()
        } catch let authError as ASAuthorizationError where authError.code == .canceled {
            // User dismissed the passkey sheet.
        } catch {
            let desc = String(describing: error).lowercased()
            if desc.contains("passkeyusercancelled") || desc.contains("canceled") {
                return
            }
            localError = error.localizedDescription
        }
    }

    private func sendCode() async {
        #if DEBUG
        if model.previewMode != nil {
            localError = nil
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                codeSent = true
            }
            return
        }
        #endif
        localError = nil
        submitting = .otp
        defer { submitting = nil }
        do {
            switch method {
            case .email:
                try await model.sendEmailOTP(to: identifier)
            case .sms:
                try await model.sendSMSOTP(to: identifier)
            }
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                codeSent = true
            }
        } catch {
            localError = error.localizedDescription
        }
    }

    private func verifyCode() async {
        #if DEBUG
        if model.previewMode != nil {
            showingExpressFunding = true
            return
        }
        #endif
        localError = nil
        submitting = .otp
        defer { submitting = nil }
        do {
            switch method {
            case .email:
                try await model.verifyEmailOTP(code, email: identifier)
            case .sms:
                try await model.verifySMSOTP(code, phone: identifier)
            }
            completeSignIn()
        } catch {
            localError = error.localizedDescription
        }
    }

    private func completeSignIn() {
        if model.needsFirstDollarFunding {
            showingExpressFunding = true
        } else {
            dismiss()
        }
    }

    private func handleScannedQR(_ qr: RegentUniversalQR) {
        if let onScannedQR {
            dismiss()
            onScannedQR(qr)
        } else {
            dismiss()
            model.handleScannedQR(qr)
        }
    }
}

private struct VerificationCodeField: UIViewRepresentable {
    @Binding var code: String

    func makeUIView(context: Context) -> CodeField {
        let field = CodeField()
        field.delegate = field
        field.keyboardType = .numberPad
        field.textContentType = .oneTimeCode
        field.accessibilityLabel = "Six-digit verification code"
        let font = UIFont(name: "GeistMono-Regular", size: 22) ?? .monospacedDigitSystemFont(ofSize: 22, weight: .regular)
        field.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: font)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(.regentProse)
        field.tintColor = UIColor(context.environment.regentChapter.key)
        field.addAction(UIAction { [binding = $code, weak field] _ in
            binding.wrappedValue = field?.text ?? ""
        }, for: .editingChanged)
        return field
    }

    func updateUIView(_ field: CodeField, context: Context) {
        field.isEnabled = context.environment.isEnabled
        if field.text != code { field.text = code }
    }

    final class CodeField: UITextField, UITextFieldDelegate {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            let current = (text ?? "") as NSString
            let digits = string.filter { $0.isASCII && $0.isNumber }
            // A full code from AutoFill or Paste replaces any digits already in the field.
            let edited = digits.count >= 6 ? digits : current.replacingCharacters(in: range, with: digits)
            let next = String(edited.prefix(6))
            if next == current.replacingCharacters(in: range, with: string) { return true }
            if next != text {
                text = next
                sendActions(for: .editingChanged)
            }
            if digits.count >= 6 {
                // UIKit restores the original insertion range as it finishes the paste.
                DispatchQueue.main.async { [weak self] in
                    guard let self, isFirstResponder, text == next else { return }
                    let end = endOfDocument
                    selectedTextRange = textRange(from: end, to: end)
                }
            }
            return false
        }
    }
}
