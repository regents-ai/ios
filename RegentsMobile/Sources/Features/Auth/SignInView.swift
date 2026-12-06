import RegentsWallet
import SwiftUI
import UIKit

struct SignInView: View {
    enum AuthMethod: String, CaseIterable, Identifiable {
        case email = "Email"
        case sms = "SMS"
        var id: String { rawValue }
    }

    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var method: AuthMethod = .email
    @State private var identifier = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var isSubmitting = false
    @State private var localError: String?

    @Namespace private var selector
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var identifierFocused: Bool
    @ScaledMetric(relativeTo: .title3) private var codeFieldHeight: CGFloat = 50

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
                    .staggeredEntrance(0)

                    if showsForm {
                        if codeSent {
                            verificationEntry
                                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                        } else {
                            accountEntry
                                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                            Label("Wallet sign-in unavailable", systemImage: "wrench.and.screwdriver")
                                .font(.regentDisplay(17, relativeTo: .headline))
                                .foregroundStyle(Color.regentWarning)
                            Text("This build needs Privy and Coinbase project settings to open a wallet. You can still use chat.")
                                .font(.regentBody(14))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .regentCard()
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
            .defaultScrollAnchor(.center, for: .alignment)
            .regentBackdrop(.glows)
            .foregroundStyle(.regentText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: method)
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
        guard codeSent else { return "Access your Base wallet, pair agents, and review their payment requests." }
        #if DEBUG
        if model.previewMode != nil { return "Try entering a six-digit code. No code was sent." }
        #endif
        return "Enter the six-digit code sent to \(identifier)."
    }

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
                if isSubmitting { ProgressView().tint(Color.regentOnChrome) } else { Text("Send Code") }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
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
                if isSubmitting { ProgressView().tint(Color.regentOnChrome) } else { Text("Verify & Open Wallet") }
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
        isSubmitting = true
        defer { isSubmitting = false }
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
            localError = "Sign-in is unavailable in this preview."
            return
        }
        #endif
        localError = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            switch method {
            case .email:
                try await model.verifyEmailOTP(code, email: identifier)
            case .sms:
                try await model.verifySMSOTP(code, phone: identifier)
            }
            dismiss()
        } catch {
            localError = error.localizedDescription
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
