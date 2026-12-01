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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sign in to Regents")
                            .font(.regentDisplay(26, relativeTo: .title))
                            .foregroundStyle(Color.regentText)

                        Text("Connect your Privy account to open your Coinbase CDP Base Smart Account, pair agents, and sign Base USDC requests.")
                            .font(.regentBody(14, relativeTo: .subheadline))
                            .foregroundStyle(Color.regentTextMuted)
                    }

                    if model.walletConfig == nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Build Configuration Missing", systemImage: "wrench.and.screwdriver")
                                .font(.regentSemiBold(14))
                                .foregroundStyle(Color.regentWarning)
                            Text("Set REGENTS_PRIVY_APP_ID, REGENTS_PRIVY_CLIENT_ID, and REGENTS_CDP_PROJECT_ID in RegentsMobile/Config/RegentsMobile.local.xcconfig to enable wallet sign-in. On-device Inkling, Venice, and Boundless chat remain available without signing in.")
                                .font(.regentBody(13))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .regentCard()
                    } else {
                        Picker("Sign-in method", selection: $method) {
                            ForEach(AuthMethod.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(codeSent || isSubmitting)

                        VStack(alignment: .leading, spacing: 12) {
                            Text(method == .email ? "Email address" : "Phone number (E.164, e.g. +15551234567)")
                                .font(.regentMedium(13, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)

                            TextField(
                                method == .email ? "you@example.com" : "+15551234567",
                                text: $identifier
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(method == .email ? .emailAddress : .phonePad)
                            .textContentType(method == .email ? .emailAddress : .telephoneNumber)
                            .font(.regentBody(16))
                            .padding(12)
                            .background(Color.regentSurfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.regentBorder, lineWidth: 1)
                            )
                            .disabled(codeSent || isSubmitting)

                            if codeSent {
                                Text("6-digit verification code")
                                    .font(.regentMedium(13, relativeTo: .caption))
                                    .foregroundStyle(Color.regentTextMuted)

                                TextField("123456", text: $code)
                                    .keyboardType(.numberPad)
                                    .textContentType(.oneTimeCode)
                                    .font(.regentMono(20, relativeTo: .title3))
                                    .padding(12)
                                    .background(Color.regentSurfaceElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.regentBorder, lineWidth: 1)
                                    )
                            }
                        }
                        .regentCard()

                        if let localError {
                            Text(localError)
                                .font(.regentBody(13))
                                .foregroundStyle(Color.regentError)
                        }

                        if !codeSent {
                            Button {
                                Task { await sendCode() }
                            } label: {
                                if isSubmitting {
                                    ProgressView().tint(Color.regentOnAccent)
                                } else {
                                    Text("Send Code")
                                }
                            }
                            .buttonStyle(RegentPrimaryButtonStyle())
                            .disabled(identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)
                        } else {
                            Button {
                                Task { await verifyCode() }
                            } label: {
                                if isSubmitting {
                                    ProgressView().tint(Color.regentOnAccent)
                                } else {
                                    Text("Verify & Open Base Wallet")
                                }
                            }
                            .buttonStyle(RegentPrimaryButtonStyle())
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).count < 4 || isSubmitting)

                            Button("Use a different \(method.rawValue.lowercased())") {
                                codeSent = false
                                code = ""
                                localError = nil
                            }
                            .buttonStyle(RegentSecondaryButtonStyle())
                            .disabled(isSubmitting)
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.regentBg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func sendCode() async {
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
            codeSent = true
        } catch {
            localError = error.localizedDescription
        }
    }

    private func verifyCode() async {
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
