import AuthenticationServices
import RegentsCore
import RegentsWallet
import SwiftUI
import UIKit

struct SignInView: View {
    enum AuthMethod: String, CaseIterable, Identifiable {
        case email = "Email", sms = "SMS"
        var id: String { rawValue }
    }
    private enum SubmittingKind: Equatable { case apple, passkey, otp }
    private enum ActiveSheet: Identifiable {
        case qrScanner, expressFunding
        var id: Int { hashValue }
    }

    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(CloakCompanionStore.self) private var cloak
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
    @State private var activeSheet: ActiveSheet?
    @State private var pendingQRFromScanner: RegentUniversalQR?
    @FocusState private var identifierFocused: Bool
    @ScaledMetric(relativeTo: .title3) private var codeFieldHeight: CGFloat = 50

    private var isSubmitting: Bool { submitting != nil }
    private var showsForm: Bool {
        #if DEBUG
        if router.previewMode != nil { return true }
        #endif
        return wallet.walletConfig != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                    VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                        HStack {
                            RegentEmblem().fill(YukonTileTone.indigo.topColor).frame(width: 32, height: 19).accessibilityHidden(true)
                            Spacer()
                            Circle().fill(Color.yukonSpark).frame(width: 7, height: 7).accessibilityHidden(true)
                        }
                        Text(stepTitle).font(.regentDisplay(24)).tracking(-0.5).foregroundStyle(Color.regentChrome).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        Text(instructions).font(.regentBody(15)).lineSpacing(2).foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .regentCard(padding: RegentSpacing.md)

                    if showsForm {
                        if codeSent { verificationEntry.transition(RegentMotion.transition(reduceMotion: reduceMotion)) }
                        else {
                            instantAuthActions.transition(RegentMotion.transition(reduceMotion: reduceMotion))
                            orDivider
                            accountEntry.transition(RegentMotion.transition(reduceMotion: reduceMotion))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: RegentSpacing.compact) {
                            Label("Wallet sign-in unavailable", systemImage: "wrench.and.screwdriver").font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(Color.regentWarning)
                            Text("This build needs Privy and Coinbase project settings to open a wallet. You can still use chat or scan a Cloak QR.")
                                .font(.regentBody(14)).foregroundStyle(Color.regentTextMuted)
                        }.regentCard()
                        scanQRButton
                    }

                    if let localError { Text(localError).font(.regentBody(14)).foregroundStyle(Color.regentError).accessibilityLabel("Sign-in error, \(localError)") }
                }.padding(RegentSpacing.lg).frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.top, for: .alignment).regentBackdrop(.glows).foregroundStyle(.regentText).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Close") { dismiss() }.disabled(isSubmitting)
                    RegentHelpButton(topic: .signIn).disabled(isSubmitting)
                }
            }
        }
        .interactiveDismissDisabled(isSubmitting)
        .onChange(of: wallet.isSignedIn) { _, signedIn in
            if signedIn && !isSubmitting && activeSheet == nil { dismiss() }
        }
        .regentFastSheet(item: $activeSheet, onDismiss: {
            if let qr = pendingQRFromScanner {
                pendingQRFromScanner = nil
                routeScannedQR(qr)
                return
            }
            if wallet.isSignedIn { dismiss() }
        }) { sheet in
            switch sheet {
            case .qrScanner:
                RegentUniversalQRScannerSheet(title: "Scan QR Code", subtitle: "Pair Cloak Desktop, approve a regents.sh sign-in, connect an agent, or scan a Base address.") {
                    pendingQRFromScanner = $0
                    activeSheet = nil
                }.environment(\.regentChapter, chapter)
            case .expressFunding:
                RegentFundingSheet(mode: .onboarding) { activeSheet = nil }.environment(\.regentChapter, chapter)
            }
        }.regentSheet()
    }

    private var stepTitle: String {
        guard codeSent else { return "Sign in to Regents" }
        #if DEBUG
        if router.previewMode != nil { return "Verification preview" }
        #endif
        return method == .email ? "Check your email" : "Check your messages"
    }
    private var instructions: String {
        guard codeSent else { return "Open your Base smart account in seconds with Apple, Passkey, QR, or a one-time code." }
        #if DEBUG
        if router.previewMode != nil { return "Try entering a six-digit code. No code was sent." }
        #endif
        return "Enter the six-digit code sent to \(identifier)."
    }

    private var instantAuthActions: some View {
        VStack(spacing: RegentSpacing.sm) {
            Button { beginAuth(.apple) { try await wallet.signInWithApple(); completeSignIn() } } label: {
                HStack(spacing: RegentSpacing.compact) {
                    if submitting == .apple { ProgressView().tint(Color.regentOnChrome) } else { Image(systemName: "apple.logo").font(.regentIconAction) }
                    Text(submitting == .apple ? "Opening Apple Sign-In…" : "Continue with Apple")
                }
            }.buttonStyle(RegentPrimaryButtonStyle()).disabled(isSubmitting).accessibilityHint("Signs in with your Apple Account and opens your Base smart account.")

            Button { beginAuth(.passkey) { try await wallet.signInWithPasskey(createIfNeeded: true); completeSignIn() } } label: {
                HStack(spacing: RegentSpacing.compact) {
                    if submitting == .passkey { ProgressView().tint(Color.regentChrome) } else { Image(systemName: "person.badge.key.fill").font(.regentIconMedium) }
                    Text(submitting == .passkey ? "Verifying Passkey…" : "Continue with Passkey")
                }
            }.buttonStyle(RegentSecondaryButtonStyle()).disabled(isSubmitting).accessibilityHint("Uses Face ID or iCloud Keychain passkey for regents.sh.")

            scanQRButton
        }
    }

    private var scanQRButton: some View {
        Button { localError = nil; activeSheet = .qrScanner } label: {
            HStack(spacing: RegentSpacing.cardInset) {
                YukonTelemetryGraphic(motif: .triangleNodes, size: CGSize(width: 34, height: 28))
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text("Scan QR from Cloak or regents.sh").font(.regentSemiBold(15, relativeTo: .callout)).foregroundStyle(Color.yukonOnMineral).fixedSize(horizontal: false, vertical: true)
                    Text("Link a desktop session, Cloak Desktop, or agent instantly").font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.yukonOnMineralMuted).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right").font(.regentIconSmallBold).foregroundStyle(Color.yukonOnMineralMuted).accessibilityHidden(true)
            }.yukonMineralCard(.cerulean, padding: RegentSpacing.content)
        }.buttonStyle(RegentPressScaleButtonStyle()).disabled(isSubmitting)
            .accessibilityHint("Opens the camera to scan a Cloak Desktop invite or regents.sh sign-in QR code.")
    }

    private var orDivider: some View {
        HStack(spacing: RegentSpacing.sm) {
            RegentDivider(tone: .border)
            Text("or use a one-time code").font(.regentBody(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted).fixedSize()
            RegentDivider(tone: .border)
        }.accessibilityHidden(true)
    }

    private var accountEntry: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            RegentPillPicker(AuthMethod.allCases, selection: $method, symbol: { $0 == .email ? "envelope" : "message" }) { $0.rawValue }
                .disabled(isSubmitting).onChange(of: method) { _, _ in identifier = ""; localError = nil }
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text(method == .email ? "Email address" : "Phone number with country code").font(.regentMedium(14, relativeTo: .subheadline))
                TextField(method == .email ? "you@example.com" : "+15551234567", text: $identifier)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(method == .email ? .emailAddress : .phonePad).textContentType(method == .email ? .emailAddress : .telephoneNumber)
                    .font(.regentBody(16)).foregroundStyle(Color.regentProse)
                    .accessibilityLabel(method == .email ? "Email address" : "Phone number with country code").focused($identifierFocused).disabled(isSubmitting)
            }.regentCard()
            Button { Task { await sendCode() } } label: { if submitting == .otp { ProgressView().tint(Color.regentOnChrome) } else { Text("Send Code") } }
                .buttonStyle(RegentSecondaryButtonStyle()).accessibilityHint("Sends a six-digit sign-in code.")
                .disabled(isSubmitting || identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var verificationEntry: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text("Verification code").font(.regentMedium(14, relativeTo: .subheadline))
                VerificationCodeField(code: $code).frame(height: codeFieldHeight).padding(.horizontal, RegentSpacing.sm)
                    .background(Color.regentBg, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)).disabled(isSubmitting)
            }.regentCard()
            Button {
                beginAuth(.otp) {
                    if method == .email { try await wallet.verifyEmailOTP(code, email: identifier) } else { try await wallet.verifySMSOTP(code, phone: identifier) }
                    completeSignIn()
                }
            } label: { if submitting == .otp { ProgressView().tint(Color.regentOnChrome) } else { Text("Verify & Open Wallet") } }
                .buttonStyle(RegentPrimaryButtonStyle()).disabled(isSubmitting || code.count != 6)
            Button("Use a different \(method == .email ? "email address" : "number")") {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { codeSent = false; code = ""; localError = nil }
                identifierFocused = true
            }.buttonStyle(RegentSecondaryButtonStyle()).disabled(isSubmitting)
        }
    }

    private func sendCode() async {
        #if DEBUG
        if router.previewMode != nil { localError = nil; withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { codeSent = true }; return }
        #endif
        guard submitting == nil else { return }
        submitting = .otp
        await runAuth(.otp, alreadyLatched: true) {
            if method == .email { try await wallet.sendEmailOTP(to: identifier) } else { try await wallet.sendSMSOTP(to: identifier) }
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { codeSent = true }
        }
    }

    private func beginAuth(_ kind: SubmittingKind, action: @escaping () async throws -> Void) {
        #if DEBUG
        if router.previewMode != nil { activeSheet = .expressFunding; return }
        #endif
        guard submitting == nil else { return }
        submitting = kind
        Task { await runAuth(kind, alreadyLatched: true, action: action) }
    }

    private func runAuth(_ kind: SubmittingKind, alreadyLatched: Bool = false, action: () async throws -> Void) async {
        #if DEBUG
        if router.previewMode != nil { activeSheet = .expressFunding; return }
        #endif
        if !alreadyLatched {
            guard submitting == nil else { return }
            submitting = kind
        }
        localError = nil; defer { submitting = nil }
        do { try await action() }
        catch let e as ASAuthorizationError where e.code == .canceled { }
        catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin { }
        catch {
            let desc = String(describing: error).lowercased()
            if kind == .passkey && (desc.contains("passkeyusercancelled") || desc.contains("canceled")) { return }
            localError = error.localizedDescription
        }
    }

    private func completeSignIn() { if wallet.needsFirstDollarFunding { activeSheet = .expressFunding } else { dismiss() } }
    private func routeScannedQR(_ qr: RegentUniversalQR) {
        if let onScannedQR { dismiss(); onScannedQR(qr); return }
        switch qr {
        case .regentsAuth(let auth) where !wallet.isSignedIn:
            // Stay inside SignInView so the user can sign in first instead of being dismissed out.
            router.showToast("Sign in on iPhone first to approve \(auth.originHost).")
        case .basePayment(let payment) where !wallet.isSignedIn:
            router.pendingScannedPaymentQR = payment
            router.showToast("Sign in on iPhone first to send Base USDC.")
        default:
            dismiss()
            router.handleScannedQR(qr, wallet: wallet, cloak: cloak)
        }
    }
}

private struct VerificationCodeField: UIViewRepresentable {
    @Binding var code: String
    func makeUIView(context: Context) -> CodeField {
        let field = CodeField()
        field.delegate = field; field.keyboardType = .numberPad; field.textContentType = .oneTimeCode; field.accessibilityLabel = "Six-digit verification code"
        let font = UIFont(name: "GeistMono-Regular", size: 22) ?? .monospacedDigitSystemFont(ofSize: 22, weight: .regular)
        field.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: font); field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(.regentProse); field.tintColor = UIColor(context.environment.regentChapter.key)
        field.addAction(UIAction { [binding = $code, weak field] _ in binding.wrappedValue = field?.text ?? "" }, for: .editingChanged)
        return field
    }
    func updateUIView(_ field: CodeField, context: Context) { field.isEnabled = context.environment.isEnabled; if field.text != code { field.text = code } }
    final class CodeField: UITextField, UITextFieldDelegate {
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { becomeFirstResponder() } }
        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            let current = (text ?? "") as NSString, digits = string.filter { $0.isASCII && $0.isNumber }
            let next = String((digits.count >= 6 ? digits : current.replacingCharacters(in: range, with: digits)).prefix(6))
            if next == current.replacingCharacters(in: range, with: string) { return true }
            if next != text { text = next; sendActions(for: .editingChanged) }
            if digits.count >= 6 {
                DispatchQueue.main.async { [weak self] in
                    guard let self, isFirstResponder, text == next else { return }
                    let end = endOfDocument; selectedTextRange = textRange(from: end, to: end)
                }
            }
            return false
        }
    }
}
