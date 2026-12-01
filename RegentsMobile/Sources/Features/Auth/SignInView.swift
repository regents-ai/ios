import RegentsWallet
import SwiftUI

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
    @FocusState private var focusedField: Field?
    @ScaledMetric(relativeTo: .title3) private var cellHeight: CGFloat = 50

    private enum Field { case identifier, code }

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
                    VStack(alignment: .leading, spacing: RegentSpacing.md) {
                        RegentEmblem()
                            .fill(Color.regentAccent)
                            .frame(width: 50, height: 30)
                            .accessibilityHidden(true)
                        Text(stepTitle)
                            .font(.regentDisplay(30, relativeTo: .largeTitle))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(instructions)
                            .font(.regentBody(16))
                            .foregroundStyle(Color.regentTextMuted)
                    }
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
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Wallet sign-in unavailable", systemImage: "wrench.and.screwdriver")
                                .font(.regentSemiBold(15))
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
            .background(Color.regentBg)
            .foregroundStyle(Color.regentText)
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
                            .font(.regentMedium(15, relativeTo: .callout))
                            .foregroundStyle(item == method ? Color.regentOnAccent : Color.regentText)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                if item == method {
                                    if reduceMotion {
                                        Capsule().fill(Color.regentAccent)
                                    } else {
                                        Capsule().fill(Color.regentAccent)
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
            .padding(3)
            .background(.thinMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.regentBorder, lineWidth: 1) }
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
                    .accessibilityLabel(method == .email ? "Email address" : "Phone number with country code")
                    .focused($focusedField, equals: .identifier)
                    .disabled(isSubmitting)
            }
            .regentCard()
            Button {
                Task { await sendCode() }
            } label: {
                if isSubmitting { ProgressView().tint(Color.regentOnAccent) } else { Text("Send Code") }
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
                ZStack {
                    HStack(spacing: 5) {
                        let digits = Array(code)
                        ForEach(0..<6, id: \.self) { index in
                            Text(index < digits.count ? String(digits[index]) : " ")
                                .font(.regentMono(22, relativeTo: .title3))
                                .monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: cellHeight)
                                .background(Color.regentSurfaceElevated, in: RoundedRectangle(cornerRadius: RegentRadius.chip))
                                .overlay {
                                    RoundedRectangle(cornerRadius: RegentRadius.chip)
                                        .strokeBorder(focusedField == .code && index == digits.count ? Color.regentAccent : Color.regentBorder)
                                }
                        }
                    }
                    .accessibilityHidden(true)
                    TextField("", text: Binding(get: { code }, set: { input in
                        code = String(input.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    }))
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focusedField, equals: .code)
                        .foregroundStyle(.clear)
                        .tint(.clear)
                        .frame(maxWidth: .infinity, minHeight: cellHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { focusedField = .code }
                        .disabled(isSubmitting)
                        .accessibilityLabel("Six-digit verification code")
                }
                .onAppear { focusedField = .code }
            }
            .regentCard()
            Button {
                Task { await verifyCode() }
            } label: {
                if isSubmitting { ProgressView().tint(Color.regentOnAccent) } else { Text("Verify & Open Wallet") }
            }
            .buttonStyle(RegentPrimaryButtonStyle())
            .disabled(isSubmitting || code.count != 6)

            Button("Use a different \(method == .email ? "email address" : "number")") {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    codeSent = false
                    code = ""
                    localError = nil
                }
                focusedField = .identifier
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
