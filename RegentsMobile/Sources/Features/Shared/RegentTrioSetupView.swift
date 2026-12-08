import RegentsCore
import SwiftUI

/// Optional, dismissible onboarding card guiding users to connect all 3 surfaces:
/// iPhone (Regents Mobile), Cloak Desktop (Mac/Windows/Linux), and regents.sh Web.
/// Never blocks or forces — can be dismissed in 1 tap and reopened anytime from Control Deck, Settings, or `?` Help.
struct RegentTrioSetupCard: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.regentChapter) private var chapter

    var compact: Bool = false

    private var phoneReady: Bool {
        wallet.isSignedIn || chat.modelInstallState.isInstalled
    }

    private var desktopPaired: Bool {
        cloak.isPairedAndConfirmed
    }

    private var webLinked: Bool {
        wallet.accountSummary?.pairedDevices.contains(where: { $0.kind == .web }) == true
    }

    private var connectedCount: Int {
        (phoneReady ? 1 : 0) + (desktopPaired ? 1 : 0) + (webLinked ? 1 : 0)
    }

    var shouldShow: Bool {
        !preferences.dismissedTrioSetupGuide && (!desktopPaired || !webLinked || !wallet.isSignedIn)
    }

    private var primaryCTATitle: String {
        if !desktopPaired {
            if let nearby = cloak.discoveredMacs.first {
                return "Pair \(nearby.serviceName)"
            }
            return "Pair Cloak Desktop"
        }
        if !wallet.isSignedIn {
            return "Sign In on iPhone"
        }
        return "Connect regents.sh Web"
    }

    private var primaryCTASymbol: String {
        if !desktopPaired { return "laptopcomputer.and.iphone" }
        if !wallet.isSignedIn { return "person.crop.circle.badge.checkmark" }
        return "qrcode.viewfinder"
    }

    var body: some View {
        if shouldShow {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                HStack(alignment: .top, spacing: RegentSpacing.xs) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.regentIconMedium)
                        .foregroundStyle(chapter.key)
                        .frame(width: 30, height: 30)
                        .background(Color.regentTintFill(chapter.key), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                        HStack(spacing: RegentSpacing.xs) {
                            Text("Connect Phone, Desktop & Web")
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentChrome)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(connectedCount)/3")
                                .font(.regentMono(10, relativeTo: .caption2))
                                .foregroundStyle(chapter.key)
                                .padding(.horizontal, RegentSpacing.xs)
                                .padding(.vertical, RegentSpacing.xxxs)
                                .background(Color.regentTintFill(chapter.key), in: Capsule())
                        }
                        Text(compact
                             ? "Pair Cloak Desktop and regents.sh to share local models, chats, and Face ID approvals. Optional."
                             : "Pair Cloak Desktop (Mac, Windows, or Linux) and regents.sh so your local models, private chats, and Face ID approvals work across all three. Optional — skip anytime.")
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)

                    Button {
                        preferences.dismissedTrioSetupGuide = true
                        router.showToast("Setup guide hidden. Reopen anytime from Control Deck or ? Help.")
                    } label: {
                        Image(systemName: "xmark")
                            .font(.regentIconMicroBold)
                            .foregroundStyle(Color.regentTextMuted)
                            .frame(width: 28, height: 28)
                            .background(Color.regentTrack, in: Circle())
                            .frame(minWidth: 36, minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityLabel("Dismiss setup guide")
                }

                HStack(spacing: RegentSpacing.xs) {
                    stepPill(title: "iPhone", connected: phoneReady)
                    stepPill(title: "Cloak", connected: desktopPaired)
                    stepPill(title: "Web", connected: webLinked)
                }

                HStack(spacing: RegentSpacing.sm) {
                    Button {
                        router.present(.trioSetup)
                    } label: {
                        Label(primaryCTATitle, systemImage: primaryCTASymbol)
                            .font(.regentSemiBold(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentOnChrome)
                            .padding(.horizontal, RegentSpacing.content)
                            .frame(minHeight: 38)
                            .frame(maxWidth: .infinity)
                            .background(Color.regentChrome, in: Capsule())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())

                    Button {
                        router.present(.qrScanner)
                    } label: {
                        Label("Scan QR", systemImage: "qrcode.viewfinder")
                            .font(.regentSemiBold(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                            .padding(.horizontal, RegentSpacing.content)
                            .frame(minHeight: 38)
                            .background(Color.regentTrack, in: Capsule())
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                    .accessibilityLabel("Scan pairing or sign-in QR code")
                }
            }
            .regentCard(padding: RegentSpacing.cardInset)
            .accessibilityElement(children: .contain)
        }
    }

    private func stepPill(title: String, connected: Bool) -> some View {
        HStack(spacing: RegentSpacing.xxs) {
            Image(systemName: connected ? "checkmark.circle.fill" : "circle")
                .font(.regentIconMicroBold)
                .foregroundStyle(connected ? Color.regentSuccess : Color.regentTextMuted)
            Text(title)
                .font(.regentMono(11, relativeTo: .caption2))
                .foregroundStyle(connected ? Color.regentChrome : Color.regentTextMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, RegentSpacing.compact)
        .padding(.vertical, RegentSpacing.xxs)
        .background(connected ? Color.regentTintFill(Color.regentSuccess) : Color.regentTrack, in: Capsule())
    }
}

/// Guided, optional 3-step setup sheet connecting iPhone + Cloak Desktop + regents.sh Web.
struct RegentTrioConnectSheet: View {
    @Environment(NavigationRouter.self) private var router
    @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    private var phoneReady: Bool {
        wallet.isSignedIn || chat.modelInstallState.isInstalled
    }

    private var desktopPaired: Bool {
        cloak.isPairedAndConfirmed
    }

    private var webLinked: Bool {
        wallet.accountSummary?.pairedDevices.contains(where: { $0.kind == .web }) == true
    }

    private var connectedCount: Int {
        (phoneReady ? 1 : 0) + (desktopPaired ? 1 : 0) + (webLinked ? 1 : 0)
    }

    var body: some View {
        NavigationStack {
            List {
                RegentSection {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(.regentIconLarge)
                                .foregroundStyle(chapter.key)
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text("Your Private AI Trio")
                                    .font(.regentDisplay(18, relativeTo: .headline))
                                    .foregroundStyle(Color.regentChrome)
                                Text("\(connectedCount) of 3 connected · Everything here is optional")
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                        }
                        Text("Use Regents Mobile on its own, or link Cloak Desktop and regents.sh Web so chats, local models, and Face ID approvals stay in sync without cloud lock-in.")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, RegentSpacing.xxs)
                }

                cloakDesktopSection
                regentsWebSection
                thisPhoneSection
                footerSection
            }
            .regentGroupedList(.plain)
            .navigationTitle("Connect Devices")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .trioSetup) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                if preferences.allowsLiveActions {
                    cloak.startLANDiscovery()
                }
            }
        }
        .regentSheet(detents: [.large])
    }

    private var cloakDesktopSection: some View {
        RegentSection("1 · Pair Cloak Desktop (Mac, Windows & Linux)") {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                statusHeader(
                    title: desktopPaired ? "Paired with \(cloak.pairedDeviceName)" : "Not paired yet",
                    detail: desktopPaired
                        ? "Connected via \(cloak.pairedPlatform.shortLabel) · \(cloak.activeRoute.shortLabel). Stream larger desktop models, hand off chats, and co-sign with Face ID."
                        : "Run larger local models on your computer from this iPhone over Wi-Fi or Tailscale, share approved folders, and back up your .cloakvault.",
                    connected: desktopPaired
                )

                if !desktopPaired {
                    ForEach(cloak.discoveredMacs.prefix(3)) { peer in
                        HStack(spacing: RegentSpacing.xs) {
                            Image(systemName: "wifi")
                                .font(.regentIconSmallBold)
                                .foregroundStyle(Color.regentSuccess)
                            Text("Found on Wi-Fi: \(peer.serviceName)")
                                .font(.regentMedium(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentChrome)
                            Spacer()
                        }
                        .padding(RegentSpacing.compact)
                        .background(Color.regentTintFill(Color.regentSuccess), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        numberedStep(1, "Open Cloak on your Mac, Windows PC, or Linux desktop (regents.sh/cloak).")
                        numberedStep(2, "Click Pair iPhone in Cloak’s top bar (or Settings → iPhone Companion) to show the QR code.")
                        numberedStep(3, "Tap Scan Cloak QR below, then click Allow iPhone on your desktop.")
                    }

                    Button {
                        dismiss()
                        router.present(.qrScanner)
                    } label: {
                        Label("Scan Cloak Desktop QR", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())

                    HStack(spacing: RegentSpacing.sm) {
                        Button {
                            dismiss()
                            router.present(.controlDeck)
                        } label: {
                            Text("Paste Link in Control Deck")
                                .font(.regentMedium(13, relativeTo: .footnote))
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        if let url = URL(string: "https://regents.sh/cloak") {
                            Link(destination: url) {
                                Label("Get Cloak", systemImage: "arrow.up.right.square")
                                    .font(.regentMedium(13, relativeTo: .footnote))
                            }
                        }
                    }
                } else {
                    Button {
                        dismiss()
                        router.present(.controlDeck)
                    } label: {
                        Label("Open Control Deck", systemImage: "cpu")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                }
            }
            .padding(.vertical, RegentSpacing.xxs)
        }
    }

    private var regentsWebSection: some View {
        RegentSection("2 · Link regents.sh Web App") {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                statusHeader(
                    title: webLinked ? "Web session linked" : "Passwordless QR sign-in",
                    detail: webLinked
                        ? "Your regents.sh web app is linked to this account."
                        : "Sign in to regents.sh on any browser by scanning a QR code with this iPhone — your wallet keys never leave your device.",
                    connected: webLinked
                )

                VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                    numberedStep(1, "Open regents.sh/account in your desktop browser and choose Sign in with iPhone QR.")
                    numberedStep(2, "Scan the QR code below and confirm with \(RegentBiometricGate.hardwareLabel).")
                }

                if wallet.isSignedIn {
                    Button {
                        dismiss()
                        router.present(.qrScanner)
                    } label: {
                        Label("Scan regents.sh Sign-In QR", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                } else {
                    Button {
                        dismiss()
                        router.present(.signIn)
                    } label: {
                        Label("Sign In on iPhone First", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                }

                if let url = URL(string: "https://regents.sh/account") {
                    Link(destination: url) {
                        Label("Open regents.sh/account", systemImage: "globe")
                            .font(.regentMedium(13, relativeTo: .footnote))
                    }
                }
            }
            .padding(.vertical, RegentSpacing.xxs)
        }
    }

    private var thisPhoneSection: some View {
        RegentSection("3 · This iPhone (Regents Mobile)") {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                statusHeader(
                    title: wallet.isSignedIn
                        ? "Signed in · \(wallet.session?.smartAccountAddress?.shortDisplay ?? "Base Ready")"
                        : "Using offline / guest mode",
                    detail: chat.modelInstallState.isInstalled
                        ? "Inkling 2 Mini is installed on-device for 100% offline Airplane Mode chat."
                        : "You can chat offline anytime by downloading Inkling 2 Mini in Control Deck (8 GB+ iPhone, 13 GB free).",
                    connected: phoneReady
                )
                HStack(spacing: RegentSpacing.sm) {
                    if !wallet.isSignedIn {
                        Button("Sign In") {
                            dismiss()
                            router.present(.signIn)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(chapter.key)
                    }
                    if !chat.modelInstallState.isInstalled {
                        Button("Download Inkling") {
                            dismiss()
                            router.present(.controlDeck)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.vertical, RegentSpacing.xxs)
        }
    }

    private var footerSection: some View {
        RegentSection {
            if preferences.dismissedTrioSetupGuide {
                Button("Show setup card on Chat again") {
                    preferences.dismissedTrioSetupGuide = false
                    router.showToast("Setup card restored on Chat.")
                }
            } else {
                Button("Skip for now — hide onboarding card") {
                    preferences.dismissedTrioSetupGuide = true
                    dismiss()
                }
                .foregroundStyle(Color.regentTextMuted)
            }
        } footer: {
            Text("None of these connections are required. You can reopen this guide anytime from Control Deck, Settings, or the ? Help menu.")
        }
    }

    private func statusHeader(title: String, detail: String, connected: Bool) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
            HStack(spacing: RegentSpacing.xs) {
                Image(systemName: connected ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(connected ? Color.regentSuccess : chapter.key)
                Text(title)
                    .font(.regentSemiBold(14, relativeTo: .callout))
                    .foregroundStyle(Color.regentChrome)
            }
            Text(detail)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentTextMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func numberedStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.xs) {
            Text("\(number).")
                .font(.regentMono(12, relativeTo: .caption))
                .foregroundStyle(chapter.key)
                .frame(width: 18, alignment: .leading)
            Text(text)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentProse)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
