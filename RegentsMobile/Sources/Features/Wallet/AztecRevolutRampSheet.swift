import RegentsCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Step-by-step Revolut -> zkTLS / Peer proof -> Aztec / zk.money private on-ramp & shielded balance flow.
/// Enforces strict Sandbox/Testnet preview boundaries, 100% on-device proof & banking-PII verification,
/// and hardware Face ID `ApprovalBindingV3` co-signing with paired Cloak Desktop.
struct AztecRevolutRampSheet: View {
    private enum FlowStep: Int, CaseIterable, Identifiable {
        case prepare = 1
        case revolutPay = 2
        case verifyProof = 3
        case settle = 4

        var id: Int { rawValue }

        var shortTitle: String {
            switch self {
            case .prepare: "Intent"
            case .revolutPay: "Revolut"
            case .verifyProof: "zkTLS"
            case .settle: "Co-Sign"
            }
        }
    }

    let initialHandoffQR: AztecHandoffQR?

    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(NavigationRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var step: FlowStep = .prepare
    @State private var selectedNetwork: CloakAztecNetwork = .sandbox
    @State private var selectedAction: CloakAztecHandoffAction = .fund
    @State private var selectedCurrency: CloakAztecFiatCurrency = .eur
    @State private var selectedAsset: CloakAztecTargetAsset = .oxdai
    @State private var selectedScheme: CloakAztecZkTlsScheme = .tlsNotaryV1
    @State private var amountText = "25.00"
    @State private var memoTag = ""

    @State private var activeSession: CloakAztecHandoffSession?
    @State private var proofInputJSON = ""
    @State private var verifiedProofRequest: CloakAztecSubmitProofRequest?
    @State private var verificationReport: CloakAztecLocalVerificationReport?
    @State private var pendingApprovalSheet: CloakRemoteApprovalRequest?

    @State private var showingProofImporter = false
    @State private var isWorking = false
    @State private var isRefreshingList = false
    @State private var errorMessage: String?
    @State private var statusBanner: String?
    @State private var flowGeneration: UInt64 = 0

    init(initialHandoffQR: AztecHandoffQR? = nil) {
        self.initialHandoffQR = initialHandoffQR
    }

    private var aztecSummary: CloakAztecWalletSummary? {
        cloak.walletsSummary?.aztec
    }

    private var isLocalOnlyBlocked: Bool {
        !CloakAztecHandoffPolicy.isDesktopHandoffAllowed(policy: preferences.allowedConnections)
    }

    private var canUseLiveDesktopRail: Bool {
        cloak.isPairedAndConfirmed && cloak.supportsAztecZkTls && !isLocalOnlyBlocked
    }

    private var parsedAmountMinor: UInt64? {
        CloakAztecFiatCurrency.parseMajorToMinor(amountText)
    }

    private var memoLeakKind: String? {
        let trimmed = memoTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return CloakBankingPIIGuard.scan(trimmed).first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RegentSpacing.section) {
                    heroCard
                    privacyBoundaryCard
                    stepRail
                    if let errorMessage {
                        calloutCard("exclamationmark.triangle.fill", color: .regentError, text: errorMessage)
                    }
                    if let statusBanner {
                        calloutCard("checkmark.shield.fill", color: .regentSuccess, text: statusBanner)
                    }
                    activeStepContent
                    if !cloak.aztecHandoffs.isEmpty {
                        recentHandoffsSection
                    }
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.top, RegentSpacing.sm)
                .padding(.bottom, RegentSpacing.bottomClearance)
            }
            .scrollDismissesKeyboard(.interactively)
            .regentBackdrop(.plain)
            .navigationTitle("Aztec · zk.money")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                        .disabled(isWorking)
                    RegentHelpButton(topic: .aztecPrivateRamp)
                        .disabled(isWorking)
                }
                if cloak.isPairedAndConfirmed {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await refreshDesktopState() }
                        } label: {
                            if isRefreshingList {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(isWorking || isRefreshingList || isLocalOnlyBlocked)
                        .accessibilityLabel("Refresh Aztec handoffs")
                    }
                }
            }
        }
        .task {
            await hydrateOnAppear()
        }
        .task(id: pollTaskKey) {
            await pollActiveSessionIfNeeded()
        }
        .onChange(of: preferences.allowedConnections) { _, next in
            if next == .localOnly {
                teardownRemoteSessionState(reason: CloakAztecHandoffPolicy.localOnlyBlockedMessage)
            }
        }
        .onChange(of: cloak.isPairedAndConfirmed) { _, isPaired in
            if !isPaired {
                teardownRemoteSessionState(reason: "Cloak Desktop disconnected. Re-pair to resume remote handoffs.")
            }
        }
        .fileImporter(
            isPresented: $showingProofImporter,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleImportedProofFile(result)
        }
        .regentFastSheet(item: $pendingApprovalSheet) { approval in
            RegentApprovalSheet(target: .cloakRemote(approval)) {
                Task { await refreshActiveSessionFromDesktop() }
            }
            .environment(\.regentChapter, .lilac)
        }
        .regentSheet(detents: [.large])
    }

    private var pollTaskKey: String {
        guard let session = activeSession, !session.isLocalSimulation, !session.status.isTerminal else {
            return "idle"
        }
        return "\(session.sessionId)-\(session.status.rawValue)-\(session.revision)"
    }

    // MARK: - Hero & Boundary

    private var heroCard: some View {
        let balanceText: String = {
            if preferences.hideBalances { return "••••" }
            if let text = aztecSummary?.shieldedBalanceText, !text.isEmpty { return text }
            return "Sandbox Preview"
        }()
        let networkLabel = activeSession?.parsedNetwork.label
            ?? aztecSummary?.parsedNetwork.label
            ?? selectedNetwork.label
        let noteSummary: String = {
            if let aztec = aztecSummary {
                let notes = aztec.noteCount == 1 ? "1 note" : "\(aztec.noteCount) notes"
                let pxe = aztec.pxeReady ? "PXE ready" : aztec.status.displayLabel
                return "\(networkLabel) · \(pxe) · \(notes)"
            }
            return "\(networkLabel) · Revolut zkTLS private on-ramp"
        }()
        let bridgeFooterLeft: String = {
            if canUseLiveDesktopRail {
                return "\(cloak.pairedDeviceName) · \(cloak.activeRoute.label)"
            }
            if isLocalOnlyBlocked {
                return "Local-Only mode · desktop relay paused"
            }
            if cloak.isPairedAndConfirmed {
                return "Update Cloak Desktop for live relay"
            }
            return "Local Sandbox Walkthrough · pair Desktop to settle"
        }()

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .center) {
                Text("AZTEC · ZK.MONEY PREVIEW")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .tracking(0.6)
                    .foregroundStyle(Color.yukonOnMineralMuted)
                Spacer(minLength: RegentSpacing.xs)
                YukonTelemetryGraphic(motif: .radarRing, size: CGSize(width: 28, height: 28))
            }

            Text(balanceText)
                .font(.regentNumeral(34, relativeTo: .largeTitle))
                .tracking(-0.8)
                .monospacedDigit()
                .foregroundStyle(Color.yukonOnMineral)
                .lineLimit(1)
                .minimumScaleFactor(0.45)

            Text(noteSummary)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.yukonOnMineralMuted)
                .fixedSize(horizontal: false, vertical: true)

            Rectangle()
                .fill(Color.yukonMineralRule)
                .frame(height: RegentSpacing.hairline)

            RegentAdaptiveRow(alignment: .firstTextBaseline, horizontalSpacing: RegentSpacing.xs, verticalSpacing: RegentSpacing.xxxs) {
                Text(bridgeFooterLeft)
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.yukonOnMineralMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                if let shortAddr = aztecSummary?.aztecAddressShort ?? activeSession?.aztecRecipientShort {
                    Text(shortAddr)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.yukonOnMineralSubtle)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yukonMineralCard(.amethyst, padding: RegentSpacing.md)
    }

    private var privacyBoundaryCard: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Verification boundary").regentEyebrowStyle(12)
            RegentHairlines {
                RegentFactRow("Stays on iPhone", value: "Revolut login, cookies, IBAN & statements")
                RegentFactRow("Relayed to Desktop", value: "Checked zkTLS proof commitment & signals")
                RegentFactRow("Network safety gate", value: "Sandbox & Testnet only · Mainnet disabled")
            }
        }
        .regentCard(padding: RegentSpacing.md)
    }

    private var stepRail: some View {
        HStack(spacing: RegentSpacing.xs) {
            ForEach(FlowStep.allCases) { item in
                let isCurrent = item == step
                let isCompleted = item.rawValue < step.rawValue
                let canJumpBack = item.rawValue < step.rawValue && !isWorking
                Button {
                    if canJumpBack {
                        withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                            step = item
                            errorMessage = nil
                        }
                    }
                } label: {
                    VStack(spacing: RegentSpacing.xxs) {
                        ZStack {
                            Circle()
                                .fill(isCurrent ? Color.regentChrome : (isCompleted ? Color.regentTintFill(.regentSuccess) : Color.regentTrack))
                                .frame(width: 26, height: 26)
                            if isCompleted {
                                Image(systemName: "checkmark")
                                    .font(.regentIconMicroBold)
                                    .foregroundStyle(Color.regentSuccess)
                            } else {
                                Text("\(item.rawValue)")
                                    .font(.regentMono(12, relativeTo: .caption2))
                                    .foregroundStyle(isCurrent ? Color.regentOnChrome : Color.regentTextMuted)
                            }
                        }
                        Text(item.shortTitle)
                            .font(.regentMedium(11, relativeTo: .caption2))
                            .foregroundStyle(isCurrent ? Color.regentChrome : Color.regentTextMuted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canJumpBack)
                .accessibilityLabel("Step \(item.rawValue): \(item.shortTitle)")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .padding(.vertical, RegentSpacing.xs)
        .padding(.horizontal, RegentSpacing.sm)
        .regentCard(padding: RegentSpacing.xs)
    }

    // MARK: - Active Step

    @ViewBuilder
    private var activeStepContent: some View {
        switch step {
        case .prepare:
            prepareIntentStep
        case .revolutPay:
            revolutPaymentStep
        case .verifyProof:
            verifyProofStep
        case .settle:
            settleAndCoSignStep
        }
    }

    // MARK: Step 1 — Prepare Intent

    private var prepareIntentStep: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text("Step 1 · Prepare deposit intent").regentEyebrowStyle(12)

                Picker("Network", selection: $selectedNetwork) {
                    ForEach(CloakAztecNetwork.previewSelectableCases) { net in
                        Text(net.label).tag(net)
                    }
                }
                .pickerStyle(.segmented)

                if selectedNetwork == .testnet {
                    Label(
                        "Aztec Testnet requires Cloak Desktop’s isolated Tor circuit before approving.",
                        systemImage: "network.badge.shield.half.filled"
                    )
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Picker("Action", selection: $selectedAction) {
                    Text("Private Deposit").tag(CloakAztecHandoffAction.fund)
                    Text("Claim Shielded").tag(CloakAztecHandoffAction.claim)
                }
                .pickerStyle(.segmented)

                RegentDivider(tone: .rule)

                HStack(spacing: RegentSpacing.sm) {
                    Picker("Currency", selection: $selectedCurrency) {
                        ForEach(CloakAztecFiatCurrency.allCases) { curr in
                            Text("\(curr.symbol) \(curr.rawValue)").tag(curr)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 44)

                    TextField("25.00", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.regentNumeral(24, relativeTo: .title3))
                        .monospacedDigit()
                        .foregroundStyle(Color.regentChrome)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Revolut amount in \(selectedCurrency.rawValue)")
                }
                .padding(.horizontal, RegentSpacing.sm)
                .padding(.vertical, RegentSpacing.xs)
                .background(Color.regentSurfaceMuted, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                HStack(spacing: RegentSpacing.xs) {
                    ForEach(["10.00", "25.00", "50.00", "100.00"], id: \.self) { preset in
                        Button {
                            amountText = preset
                            RegentHapticEngine.shared.playPrivacyToggle()
                        } label: {
                            Text("\(selectedCurrency.symbol)\(preset.replacingOccurrences(of: ".00", with: ""))")
                                .font(.regentMono(12, relativeTo: .caption))
                                .foregroundStyle(amountText == preset ? Color.regentOnChrome : Color.regentChrome)
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .background(
                                    amountText == preset ? Color.regentChrome : Color.regentTrack,
                                    in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                                )
                        }
                        .buttonStyle(RegentPressScaleButtonStyle())
                    }
                }

                RegentHairlines {
                    HStack {
                        Text("Shielded asset")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                        Spacer()
                        Picker("Shielded asset", selection: $selectedAsset) {
                            ForEach(CloakAztecTargetAsset.allCases) { asset in
                                Text(asset.rawValue).tag(asset)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                    HStack {
                        Text("zkTLS proof scheme")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                        Spacer()
                        Picker("zkTLS proof scheme", selection: $selectedScheme) {
                            ForEach(CloakAztecZkTlsScheme.allCases) { scheme in
                                Text(scheme.label).tag(scheme)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                }

                TextField("Optional memo tag (max 48 chars, no personal info)", text: $memoTag)
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(RegentSpacing.cardInset)
                    .background(Color.regentSurfaceMuted, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                if let memoLeakKind {
                    Label("Remove sensitive info (\(memoLeakKind)) from the memo tag.", systemImage: "exclamationmark.shield.fill")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentError)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if isLocalOnlyBlocked {
                    Label(CloakAztecHandoffPolicy.localOnlyBlockedMessage, systemImage: "lock.iphone")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .regentCard(padding: RegentSpacing.md)

            VStack(spacing: RegentSpacing.compact) {
                Button {
                    Task { await prepareIntent(forceLocalSandbox: false) }
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if isWorking { ProgressView().tint(Color.regentOnChrome) }
                        Text(canUseLiveDesktopRail
                             ? "Prepare Intent on \(cloak.pairedDeviceName)"
                             : "Start Local Sandbox Walkthrough")
                    }
                }
                .buttonStyle(RegentPrimaryButtonStyle())
                .disabled(isWorking || parsedAmountMinor == nil || memoLeakKind != nil || (!canUseLiveDesktopRail && selectedNetwork != .sandbox))

                if !canUseLiveDesktopRail && selectedNetwork == .testnet {
                    Text("Pair Cloak Desktop with Aztec support enabled to run live Testnet intents. Switch to Aztec Sandbox above for a local walkthrough.")
                        .font(.regentBody(12, relativeTo: .caption))
                        .foregroundStyle(Color.regentTextMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !cloak.isPairedAndConfirmed {
                    Button {
                        router.presentAfterDismiss(.trioSetup)
                    } label: {
                        Label("Pair Cloak Desktop to Settle", systemImage: "laptopcomputer.and.iphone")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                }
            }
        }
    }

    // MARK: Step 2 — Revolut Payment

    @ViewBuilder
    private var revolutPaymentStep: some View {
        if let session = activeSession {
            VStack(alignment: .leading, spacing: RegentSpacing.md) {
                if session.isLocalSimulation {
                    calloutCard(
                        "testtube.2",
                        color: .regentWarning,
                        text: "Local Sandbox Walkthrough: this simulated intent runs 100% on your iPhone so you can test zkTLS verification without sending real money."
                    )
                }

                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    HStack {
                        Text("Step 2 · Initiate Revolut payment").regentEyebrowStyle(12)
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let rem = session.remainingSeconds(at: ctx.date)
                            Text(rem <= 0 ? "Expired" : "\(rem / 60)m \(String(format: "%02d", rem % 60))s")
                                .font(.regentMono(11, relativeTo: .caption2))
                                .monospacedDigit()
                                .foregroundStyle(rem <= 30 ? Color.regentWarning : Color.regentTextMuted)
                        }
                    }

                    RegentHairlines {
                        RegentFactRow("Amount", value: session.verifiedAmountDisplay, mono: true)
                        RegentFactRow("Target rail", value: "\(session.targetAsset) · \(session.parsedNetwork.label)")
                        if let tag = session.sanitizedRevtag {
                            RegentFactRow(label: "Revolut Revtag") {
                                RegentCopyButton(tag, style: .labeled(tag))
                                    .accessibilityLabel("Copy Revolut Revtag \(tag)")
                            }
                        }
                        if let memo = session.memoTag, !memo.isEmpty {
                            RegentFactRow(label: "Memo") {
                                RegentCopyButton(memo, style: .labeled(memo))
                            }
                        }
                        RegentFactRow("zkTLS scheme", value: session.parsedScheme.label)
                        RegentFactRow("Intent SHA-256", value: shortDigest(session.intentHash), mono: true)
                    }

                    Label(
                        "Complete your transfer directly inside Revolut. Never enter your Revolut password, cookies, or IBAN inside Regents.",
                        systemImage: "lock.shield"
                    )
                    .font(.regentBody(12, relativeTo: .caption))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .textSelection(.enabled)
                .regentCard(padding: RegentSpacing.md)

                VStack(spacing: RegentSpacing.compact) {
                    let canOpenExternalRevolut = !session.isLocalSimulation
                        && !isLocalOnlyBlocked
                        && session.isPreviewNetwork
                        && session.parsedNetwork.isPreviewSafe
                    if let revolutURL = session.validatedRevolutPayURL, canOpenExternalRevolut {
                        Button {
                            guard !isLocalOnlyBlocked,
                                  session.isPreviewNetwork,
                                  session.parsedNetwork.isPreviewSafe else {
                                errorMessage = CloakAztecHandoffPolicy.localOnlyBlockedMessage
                                return
                            }
                            openURL(revolutURL)
                            RegentHapticEngine.shared.playPrivacyToggle()
                            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                                step = .verifyProof
                            }
                        } label: {
                            Label("Open Revolut Pay Link", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                    }

                    Button {
                        RegentHapticEngine.shared.playPrivacyToggle()
                        withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                            step = .verifyProof
                        }
                    } label: {
                        Text(session.isLocalSimulation
                             ? "Continue to Local zkTLS Proof"
                             : "I Sent Payment · Continue to Proof")
                    }
                    .buttonStyle(session.isLocalSimulation || session.validatedRevolutPayURL == nil || !canOpenExternalRevolut
                                 ? AnyButtonStyle(RegentPrimaryButtonStyle())
                                 : AnyButtonStyle(RegentSecondaryButtonStyle()))
                }
            }
        }
    }

    // MARK: Step 3 — Capture & Locally Verify Proof

    @ViewBuilder
    private var verifyProofStep: some View {
        if let session = activeSession {
            VStack(alignment: .leading, spacing: RegentSpacing.md) {
                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    Text("Step 3 · Verify zero-knowledge proof locally").regentEyebrowStyle(12)
                    Text("Paste or import the zkTLS / Peer attestation JSON for \(session.verifiedAmountDisplay). Regents checks the SHA-256 payload commitment, exact amount, and blocks any leaked banking data before anything leaves your iPhone.")
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)

                    TextEditor(text: $proofInputJSON)
                        .font(.regentMono(12, relativeTo: .caption))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 128, maxHeight: 200)
                        .padding(RegentSpacing.xs)
                        .scrollContentBackground(.hidden)
                        .background(Color.regentSurfaceMuted, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous)
                                .stroke(Color.regentBorder, lineWidth: RegentSpacing.hairline)
                        )
                        .accessibilityLabel("zkTLS proof JSON input")
                        .onChange(of: proofInputJSON) { _, _ in
                            verifiedProofRequest = nil
                            verificationReport = nil
                            errorMessage = nil
                        }

                    let actionRowLayout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: RegentSpacing.xs))
                        : AnyLayout(HStackLayout(spacing: RegentSpacing.xs))
                    actionRowLayout {
                        Button {
                            if let pasted = UIPasteboard.general.string {
                                proofInputJSON = pasted
                                errorMessage = nil
                            } else {
                                errorMessage = "Clipboard is empty."
                            }
                        } label: {
                            Label("Paste", systemImage: "doc.on.clipboard")
                                .font(.regentMedium(13, relativeTo: .footnote))
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .buttonStyle(RegentSecondaryButtonStyle())

                        Button {
                            showingProofImporter = true
                        } label: {
                            Label("Import JSON", systemImage: "folder")
                                .font(.regentMedium(13, relativeTo: .footnote))
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .buttonStyle(RegentSecondaryButtonStyle())
                    }

                    if session.parsedNetwork == .sandbox {
                        Button {
                            loadSandboxSampleProof(for: session)
                        } label: {
                            Label("Load Sandbox Sample Proof", systemImage: "testtube.2")
                        }
                        .buttonStyle(RegentSecondaryButtonStyle())
                    }
                }
                .regentCard(padding: RegentSpacing.md)

                if let report = verificationReport {
                    localVerificationAuditCard(report)
                }

                VStack(spacing: RegentSpacing.compact) {
                    if verificationReport == nil {
                        Button {
                            runLocalProofVerification(against: session)
                        } label: {
                            Label("Verify Proof On-Device", systemImage: "checkmark.shield")
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                        .disabled(proofInputJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button {
                            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                                step = .settle
                            }
                        } label: {
                            Label(
                                session.isLocalSimulation
                                    ? "Inspect ApprovalBindingV3 Preview"
                                    : "Continue to Desktop Co-Sign",
                                systemImage: "arrow.right.circle.fill"
                            )
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                    }
                }
            }
        }
    }

    private func localVerificationAuditCard(_ report: CloakAztecLocalVerificationReport) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack {
                Label("Verified On-Device", systemImage: "checkmark.seal.fill")
                    .font(.regentSemiBold(14, relativeTo: .callout))
                    .foregroundStyle(Color.regentSuccess)
                Spacer()
                Text("\(report.payloadBytes) B")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
            }

            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ForEach(report.checks) { check in
                    HStack(alignment: .top, spacing: RegentSpacing.xs) {
                        Image(systemName: check.isVerified ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(check.isVerified ? Color.regentSuccess : Color.regentError)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.label)
                                .font(.regentMedium(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentChrome)
                            Text(check.detail)
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            RegentDivider(tone: .rule)

            RegentHairlines {
                RegentFactRow("Scheme", value: report.proofScheme.label)
                RegentFactRow("Notary", value: report.notaryLabel)
                RegentFactRow(label: "Proof SHA-256") {
                    RegentCopyButton(report.proofCommitment, style: .labeled(report.shortProofCommitment))
                }
                RegentFactRow(label: "Nullifier") {
                    RegentCopyButton(report.nullifierHash, style: .labeled(report.shortNullifierHash))
                }
            }
        }
        .textSelection(.enabled)
        .regentCard(padding: RegentSpacing.md)
    }

    // MARK: Step 4 — Relay to Cloak Desktop & Face ID Co-Sign

    @ViewBuilder
    private var settleAndCoSignStep: some View {
        if let session = activeSession {
            VStack(alignment: .leading, spacing: RegentSpacing.md) {
                if session.isLocalSimulation {
                    localSimulationSummaryCard(session)
                } else {
                    liveDesktopSettlementCard(session)
                }
            }
        }
    }

    private func localSimulationSummaryCard(_ session: CloakAztecHandoffSession) -> some View {
        let bindingDigest: String? = {
            guard let req = verifiedProofRequest else { return nil }
            return try? CloakAztecProtocol.canonicalApprovalArtifactSha256(
                action: session.action,
                intentHash: session.intentHash,
                network: session.parsedNetwork,
                nullifierHash: req.nullifierHash,
                proofCommitment: req.proofCommitment,
                sessionId: session.sessionId,
                targetAsset: session.parsedTargetAsset
            )
        }()

        return VStack(alignment: .leading, spacing: RegentSpacing.md) {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                Text("Step 4 · Local Sandbox Verification Complete").regentEyebrowStyle(12)
                Text("Your zkTLS proof passed every on-device check. Because Cloak Desktop is not currently paired with live Aztec support, nothing was relayed or settled.")
                    .font(.regentBody(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentTextMuted)
                    .fixedSize(horizontal: false, vertical: true)

                RegentHairlines {
                    RegentFactRow("Approval kind", value: session.action == .claim ? "aztec_zktls_claim" : "aztec_zktls_fund", mono: true)
                    RegentFactRow("Binding stage", value: session.action == .claim ? "execute" : "claimOrFund", mono: true)
                    RegentFactRow("Network mode", value: session.parsedNetwork.wireNetworkMode, mono: true)
                    if let bindingDigest {
                        RegentFactRow(label: "JCS Artifact SHA-256") {
                            RegentCopyButton(bindingDigest, style: .labeled(shortDigest(bindingDigest)))
                        }
                    }
                    RegentFactRow("Desktop settlement", value: "Not submitted (local walkthrough)")
                }
            }
            .textSelection(.enabled)
            .regentCard(padding: RegentSpacing.md)

            VStack(spacing: RegentSpacing.compact) {
                if !cloak.isPairedAndConfirmed {
                    Button {
                        router.presentAfterDismiss(.trioSetup)
                    } label: {
                        Label("Pair Cloak Desktop to Settle Live", systemImage: "laptopcomputer.and.iphone")
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                }
                Button("Start Another Preview Intent") {
                    resetFlowForNewIntent()
                }
                .buttonStyle(RegentSecondaryButtonStyle())
            }
        }
    }

    private func liveDesktopSettlementCard(_ session: CloakAztecHandoffSession) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                HStack {
                    Text("Step 4 · Desktop co-sign & settlement").regentEyebrowStyle(12)
                    Spacer()
                    Text(session.status.label)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(statusTone(session.status))
                }

                RegentHairlines {
                    RegentFactRow("Desktop", value: "\(cloak.pairedDeviceName) (\(cloak.activeRoute.shortLabel))")
                    RegentFactRow("Amount", value: session.verifiedAmountDisplay, mono: true)
                    RegentFactRow("Asset", value: "\(session.targetAsset) · \(session.parsedNetwork.label)")
                    RegentFactRow("Network path", value: session.torRouted ? "Tor circuit" : session.parsedNetwork.wireNetworkMode)
                    if let commitment = session.proofCommitment ?? verifiedProofRequest?.proofCommitment {
                        RegentFactRow("Proof SHA-256", value: shortDigest(commitment), mono: true)
                    }
                    if let note = session.noteCommitment {
                        RegentFactRow(label: "Shielded note") {
                            RegentCopyButton(note, style: .labeled(shortDigest(note)))
                        }
                    }
                    if let tx = session.txHash {
                        RegentFactRow(label: "Aztec tx") {
                            RegentCopyButton(tx, style: .labeled(shortDigest(tx)))
                        }
                    }
                }

                if let err = session.errorMessage, !err.isEmpty {
                    calloutCard("exclamationmark.octagon.fill", color: .regentError, text: err)
                }
            }
            .textSelection(.enabled)
            .regentCard(padding: RegentSpacing.md)

            VStack(spacing: RegentSpacing.compact) {
                if session.status == .settledShielded {
                    calloutCard(
                        "checkmark.seal.fill",
                        color: .regentSuccess,
                        text: "Shielded \(session.targetAsset) settled on \(session.parsedNetwork.label). Your shielded balance on \(cloak.pairedDeviceName) has been updated."
                    )
                    Button("Done") { dismiss() }
                        .buttonStyle(RegentPrimaryButtonStyle())
                } else if let approvalId = session.approvalId, session.status == .awaitingDesktopApproval {
                    Button {
                        Task { await openFaceIDApproval(approvalId: approvalId) }
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            if isWorking { ProgressView().tint(Color.regentOnChrome) }
                            Image(systemName: RegentBiometricGate.hardwareSymbol)
                            Text("Review & Co-Sign with \(RegentBiometricGate.hardwareLabel)")
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(isWorking || isLocalOnlyBlocked)
                } else if session.status == .provingAztecNote {
                    HStack(spacing: RegentSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Cloak Desktop PXE is generating your shielded Aztec note proof…")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .regentCard(padding: RegentSpacing.cardInset)
                } else if let req = verifiedProofRequest, req.sessionId == session.sessionId, !session.status.isTerminal {
                    Button {
                        Task { await submitVerifiedProofToDesktop(req) }
                    } label: {
                        HStack(spacing: RegentSpacing.xs) {
                            if isWorking { ProgressView().tint(Color.regentOnChrome) }
                            Text("Send Verified Proof to \(cloak.pairedDeviceName)")
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(isWorking || isLocalOnlyBlocked)
                }

                if !session.status.isTerminal {
                    Button {
                        Task { await refreshActiveSessionFromDesktop() }
                    } label: {
                        Label("Refresh Desktop Status", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                    .disabled(isWorking || isLocalOnlyBlocked)
                } else if session.status != .settledShielded {
                    Button("Start Fresh Intent") {
                        resetFlowForNewIntent()
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                }
            }
        }
    }

    // MARK: - Virtualized Recent Handoffs

    private var recentHandoffsSection: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.xs) {
            Text("Recent Desktop Handoffs").regentEyebrowStyle(12)
            LazyVStack(spacing: RegentSpacing.xs) {
                ForEach(cloak.aztecHandoffs) { item in
                    Button {
                        resumeExistingSession(item)
                    } label: {
                        HStack(spacing: RegentSpacing.sm) {
                            Circle()
                                .fill(statusTone(item.status))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.verifiedAmountDisplay) → \(item.targetAsset)")
                                    .font(.regentSemiBold(14, relativeTo: .callout))
                                    .foregroundStyle(Color.regentChrome)
                                    .monospacedDigit()
                                Text("\(item.parsedNetwork.shortLabel) · \(item.status.label)")
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                            Spacer(minLength: RegentSpacing.xs)
                            Image(systemName: "chevron.right")
                                .font(.regentIconMicroBold)
                                .foregroundStyle(Color.regentTextMuted)
                        }
                        .frame(minHeight: 44)
                        .regentCard(padding: RegentSpacing.cardInset)
                    }
                    .buttonStyle(RegentPressScaleButtonStyle())
                }
            }
        }
    }

    private func calloutCard(_ symbol: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: symbol)
                .font(.regentIconMedium)
                .foregroundStyle(color)
            Text(text)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .regentCard(padding: RegentSpacing.cardInset)
    }

    private func statusTone(_ status: CloakAztecHandoffStatus) -> Color {
        switch status {
        case .settledShielded: .regentSuccess
        case .awaitingDesktopApproval, .provingAztecNote, .proofVerifiedLocally: .regentWarning
        case .rejected, .expired: .regentError
        case .intentReady, .paymentInitiated, .unknown: .regentTextMuted
        }
    }

    private func shortDigest(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 18 else { return trimmed }
        return "\(trimmed.prefix(12))…\(trimmed.suffix(6))"
    }

    // MARK: - Async Actions (Monotonic Generation Guarded)

    private func hydrateOnAppear() async {
        flowGeneration &+= 1
        let gen = flowGeneration
        errorMessage = nil

        if let qr = initialHandoffQR {
            selectedNetwork = qr.network
            selectedAction = qr.action
            if qr.isExpired() {
                errorMessage = "This Aztec handoff QR has expired. Generate a fresh handoff in Cloak Desktop."
                return
            }
            guard cloak.isPairedAndConfirmed else {
                errorMessage = "Pair Cloak Desktop first so Regents Mobile can securely load handoff \(qr.sessionId.prefix(8))… over encrypted LAN or Tailscale."
                return
            }
            guard qr.matchesPairedDesktop(fingerprint: cloak.pairedEndpoint?.fingerprint) else {
                errorMessage = "This Aztec handoff QR belongs to a different Cloak Desktop device."
                return
            }
            guard !isLocalOnlyBlocked else {
                errorMessage = CloakAztecHandoffPolicy.localOnlyBlockedMessage
                return
            }
            isWorking = true
            defer { if flowGeneration == gen { isWorking = false } }
            do {
                let fetched = try await cloak.fetchAztecHandoff(sessionId: qr.sessionId)
                guard flowGeneration == gen else { return }
                resumeExistingSession(fetched)
            } catch {
                guard flowGeneration == gen else { return }
                errorMessage = error.localizedDescription
            }
            return
        }

        if canUseLiveDesktopRail {
            await refreshDesktopState()
        }
    }

    private func refreshDesktopState() async {
        guard canUseLiveDesktopRail else { return }
        flowGeneration &+= 1
        let gen = flowGeneration
        isRefreshingList = true
        defer { if flowGeneration == gen { isRefreshingList = false } }
        do {
            _ = try await cloak.fetchAztecHandoffs()
        } catch {
            guard flowGeneration == gen else { return }
            if activeSession == nil {
                errorMessage = nil // Quiet fallback when Desktop hasn't enabled Aztec yet.
            }
        }
    }

    private func prepareIntent(forceLocalSandbox: Bool) async {
        errorMessage = nil
        statusBanner = nil
        guard let minorUnits = parsedAmountMinor else {
            errorMessage = "Enter a valid preview amount between \(selectedCurrency.formatMinor(CloakAztecProtocol.minPreviewFiatMinorUnits, includeCode: false)) and \(selectedCurrency.formatMinor(CloakAztecProtocol.maxPreviewFiatMinorUnits))."
            return
        }
        let trimmedMemo = memoTag.trimmingCharacters(in: .whitespacesAndNewlines)

        if !forceLocalSandbox && canUseLiveDesktopRail {
            flowGeneration &+= 1
            let gen = flowGeneration
            isWorking = true
            defer { if flowGeneration == gen { isWorking = false } }
            do {
                let req = try CloakAztecCreateHandoffRequest(
                    action: selectedAction,
                    fiatCurrency: selectedCurrency,
                    fiatAmountMinor: minorUnits,
                    targetAsset: selectedAsset,
                    network: selectedNetwork,
                    zkTlsScheme: selectedScheme,
                    revolutRevtag: nil,
                    memoTag: trimmedMemo.isEmpty ? nil : trimmedMemo
                )
                let created = try await cloak.createAztecHandoff(req)
                guard flowGeneration == gen else { return }
                activeSession = created
                proofInputJSON = ""
                verifiedProofRequest = nil
                verificationReport = nil
                RegentHapticEngine.shared.playSignatureLock()
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    step = .revolutPay
                }
            } catch {
                guard flowGeneration == gen else { return }
                errorMessage = error.localizedDescription
                RegentHapticEngine.shared.playCancelSnapBack()
            }
            return
        }

        guard selectedNetwork == .sandbox else {
            errorMessage = "Switch to Aztec Sandbox for a local walkthrough, or pair Cloak Desktop for live Testnet handoffs."
            return
        }
        do {
            _ = try CloakAztecCreateHandoffRequest(
                action: selectedAction,
                fiatCurrency: selectedCurrency,
                fiatAmountMinor: minorUnits,
                targetAsset: selectedAsset,
                network: .sandbox,
                zkTlsScheme: selectedScheme,
                memoTag: trimmedMemo.isEmpty ? nil : trimmedMemo
            )
            let local = CloakAztecHandoffSession.makeLocalSandboxSimulation(
                action: selectedAction,
                fiatCurrency: selectedCurrency,
                fiatAmountMinor: minorUnits,
                targetAsset: selectedAsset,
                zkTlsScheme: selectedScheme,
                memoTag: trimmedMemo.isEmpty ? nil : trimmedMemo
            )
            activeSession = local
            proofInputJSON = ""
            verifiedProofRequest = nil
            verificationReport = nil
            RegentHapticEngine.shared.playSignatureLock()
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                step = .revolutPay
            }
        } catch {
            errorMessage = error.localizedDescription
            RegentHapticEngine.shared.playCancelSnapBack()
        }
    }

    private func loadSandboxSampleProof(for session: CloakAztecHandoffSession) {
        errorMessage = nil
        do {
            proofInputJSON = try CloakAztecLocalProofVerifier.makeSandboxDemoProofJSON(for: session)
            verifiedProofRequest = nil
            verificationReport = nil
            RegentHapticEngine.shared.playPrivacyToggle()
        } catch {
            errorMessage = error.localizedDescription
            RegentHapticEngine.shared.playCancelSnapBack()
        }
    }

    private func handleImportedProofFile(_ result: Result<[URL], any Error>) {
        errorMessage = nil
        switch result {
        case .failure(let err):
            errorMessage = "Could not import proof file: \(err.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                if let size = attrs[.size] as? Int, size > CloakAztecProtocol.maxProofPayloadBytes {
                    errorMessage = CloakAztecProofVerificationError.proofTooLarge(
                        maxBytes: CloakAztecProtocol.maxProofPayloadBytes
                    ).localizedDescription
                    return
                }
                let data = try Data(contentsOf: url)
                guard data.count <= CloakAztecProtocol.maxProofPayloadBytes else {
                    errorMessage = CloakAztecProofVerificationError.proofTooLarge(
                        maxBytes: CloakAztecProtocol.maxProofPayloadBytes
                    ).localizedDescription
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    errorMessage = "Proof file must be UTF-8 JSON."
                    return
                }
                proofInputJSON = text
                verifiedProofRequest = nil
                verificationReport = nil
            } catch {
                errorMessage = "Could not read proof file: \(error.localizedDescription)"
            }
        }
    }

    private func runLocalProofVerification(against session: CloakAztecHandoffSession) {
        errorMessage = nil
        statusBanner = nil
        do {
            let (request, report) = try CloakAztecLocalProofVerifier.verify(
                rawJSON: proofInputJSON,
                against: session
            )
            verifiedProofRequest = request
            verificationReport = report
            RegentHapticEngine.shared.playTransactionConfirmed()
        } catch {
            verifiedProofRequest = nil
            verificationReport = nil
            errorMessage = error.localizedDescription
            RegentHapticEngine.shared.playCancelSnapBack()
        }
    }

    private func submitVerifiedProofToDesktop(_ request: CloakAztecSubmitProofRequest) async {
        errorMessage = nil
        statusBanner = nil
        guard activeSession?.sessionId == request.sessionId else {
            errorMessage = "Verified proof does not match the active handoff session. Re-verify the proof for this session."
            return
        }
        guard canUseLiveDesktopRail else {
            errorMessage = isLocalOnlyBlocked
                ? CloakAztecHandoffPolicy.localOnlyBlockedMessage
                : "Pair Cloak Desktop before relaying this proof."
            return
        }
        flowGeneration &+= 1
        let gen = flowGeneration
        isWorking = true
        defer { if flowGeneration == gen { isWorking = false } }
        do {
            let updated = try await cloak.submitAztecProof(request)
            guard flowGeneration == gen else { return }
            activeSession = updated
            RegentHapticEngine.shared.playSignatureLock()
            if let approvalId = updated.approvalId, updated.status == .awaitingDesktopApproval {
                statusBanner = "Proof accepted by \(cloak.pairedDeviceName). Review and co-sign with \(RegentBiometricGate.hardwareLabel)."
                await openFaceIDApproval(approvalId: approvalId, generationOverride: gen)
            } else {
                statusBanner = "Proof relayed to \(cloak.pairedDeviceName) (\(updated.status.label))."
            }
        } catch {
            guard flowGeneration == gen else { return }
            errorMessage = error.localizedDescription
            RegentHapticEngine.shared.playCancelSnapBack()
        }
    }

    private func openFaceIDApproval(approvalId: UUID, generationOverride: UInt64? = nil) async {
        guard !isLocalOnlyBlocked, canUseLiveDesktopRail else {
            errorMessage = isLocalOnlyBlocked
                ? CloakAztecHandoffPolicy.localOnlyBlockedMessage
                : "Pair Cloak Desktop before opening Face ID approval."
            return
        }
        let gen: UInt64
        if let override = generationOverride {
            gen = override
        } else {
            flowGeneration &+= 1
            gen = flowGeneration
            isWorking = true
        }
        defer { if generationOverride == nil && flowGeneration == gen { isWorking = false } }
        do {
            let approval = try await cloak.fetchAztecApproval(id: approvalId)
            guard flowGeneration == gen, !isLocalOnlyBlocked else { return }
            pendingApprovalSheet = approval
        } catch {
            guard flowGeneration == gen else { return }
            errorMessage = "Could not load Face ID approval from Desktop: \(error.localizedDescription)"
        }
    }

    private func refreshActiveSessionFromDesktop() async {
        guard let current = activeSession, !current.isLocalSimulation, canUseLiveDesktopRail else { return }
        flowGeneration &+= 1
        let gen = flowGeneration
        do {
            let latest = try await cloak.fetchAztecHandoff(sessionId: current.sessionId)
            guard flowGeneration == gen else { return }
            activeSession = latest
            if latest.status == .settledShielded {
                RegentHapticEngine.shared.playTransactionConfirmed()
                await cloak.refreshCompanionState(force: true)
            }
        } catch {
            guard flowGeneration == gen else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func pollActiveSessionIfNeeded() async {
        guard let session = activeSession,
              !session.isLocalSimulation,
              canUseLiveDesktopRail,
              session.status == .awaitingDesktopApproval || session.status == .provingAztecNote else {
            return
        }
        let sessionID = session.sessionId
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, canUseLiveDesktopRail, activeSession?.sessionId == sessionID else { return }
            let gen = flowGeneration
            if let latest = try? await cloak.fetchAztecHandoff(sessionId: sessionID),
               flowGeneration == gen,
               activeSession?.sessionId == sessionID {
                if latest.revision >= (activeSession?.revision ?? 0) {
                    activeSession = latest
                }
                if latest.status.isTerminal {
                    if latest.status == .settledShielded {
                        RegentHapticEngine.shared.playTransactionConfirmed()
                        await cloak.refreshCompanionState(force: true)
                    }
                    return
                }
            }
        }
    }

    private func resumeExistingSession(_ session: CloakAztecHandoffSession) {
        let isSwitchingSession = activeSession?.sessionId != session.sessionId
        flowGeneration &+= 1
        isWorking = false
        if isSwitchingSession {
            proofInputJSON = ""
            verifiedProofRequest = nil
            verificationReport = nil
            pendingApprovalSheet = nil
        }
        activeSession = session
        selectedNetwork = session.parsedNetwork
        selectedAction = session.action
        selectedCurrency = session.fiatCurrency
        selectedAsset = session.parsedTargetAsset
        selectedScheme = session.parsedScheme
        errorMessage = nil
        statusBanner = nil
        let targetStep: FlowStep = switch session.status {
        case .intentReady, .paymentInitiated:
            .revolutPay
        case .proofVerifiedLocally:
            .verifyProof
        case .awaitingDesktopApproval, .provingAztecNote, .settledShielded, .rejected, .expired, .unknown:
            .settle
        }
        withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
            step = targetStep
        }
    }

    private func teardownRemoteSessionState(reason: String) {
        flowGeneration &+= 1
        isWorking = false
        isRefreshingList = false
        pendingApprovalSheet = nil
        if let session = activeSession, !session.isLocalSimulation {
            activeSession = nil
            proofInputJSON = ""
            verifiedProofRequest = nil
            verificationReport = nil
            statusBanner = nil
            errorMessage = reason
            withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                step = .prepare
            }
        }
    }

    private func resetFlowForNewIntent() {
        flowGeneration &+= 1
        activeSession = nil
        proofInputJSON = ""
        verifiedProofRequest = nil
        verificationReport = nil
        errorMessage = nil
        statusBanner = nil
        withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
            step = .prepare
        }
    }
}

private struct AnyButtonStyle: ButtonStyle {
    private let makeBodyClosure: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        makeBodyClosure = { configuration in AnyView(style.makeBody(configuration: configuration)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        makeBodyClosure(configuration)
    }
}
