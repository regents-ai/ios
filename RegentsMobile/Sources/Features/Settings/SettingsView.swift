import RegentsCore
import RegentsInkling
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(RegentPreferences.self) private var preferences
    @Environment(WalletStore.self) private var wallet
    @Environment(ChatStore.self) private var chat
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmDeleteWeights = false
    @State private var confirmCellularDownload = false
    @State private var showingFolderImporter = false
    @State private var showingLocalMemoryEditor = false
    @State private var isSigningOut = false

    var body: some View {
        @Bindable var prefs = preferences
        NavigationStack {
            Form {
                RegentSection {
                    RegentsAccountCard(summary: wallet.accountSummary, isLoading: wallet.isRefreshingAccount) { router.presentAfterDismiss(.qrScanner) }
                        .listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
                }

                RegentSection {
                    VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                        RegentPillPicker(RegentAppearanceMode.allCases, selection: $prefs.appearanceMode) { $0.label }
                        Text(preferences.appearanceMode.summary)
                            .font(.regentBody(12, relativeTo: .caption))
                            .foregroundStyle(Color.regentTextMuted)
                    }
                    .padding(.vertical, RegentSpacing.xxs)
                } header: {
                    Label("Appearance", systemImage: "square.grid.2x2")
                }

                RegentSection {
                    RegentUniversalPrivacyToggleCard(controller: model.universalPrivacy).listRowInsets(RegentListInsets.buttonRow).listRowBackground(Color.clear)
                    Toggle(isOn: $prefs.requireBiometricForSigning) {
                        Label("Require \(RegentBiometricGate.hardwareLabel) to sign", systemImage: RegentBiometricGate.hardwareSymbol)
                    }.regentAccentTint().sensoryFeedback(.selection, trigger: preferences.requireBiometricForSigning)
                    Toggle(isOn: $prefs.requireBiometricAppLock) {
                        Label("Require \(RegentBiometricGate.hardwareLabel) App Lock", systemImage: "lock.app.dashed")
                    }.regentAccentTint().sensoryFeedback(.selection, trigger: preferences.requireBiometricAppLock)
                } header: { Label("Security & Privacy", systemImage: "faceid") } footer: {
                    Text("Privacy Mode synchronizes Balance Shield, App Switcher Curtain, Widget masking, and Cloak Local-Only routing without altering your Biometric App Lock setting.")
                }

                RegentSection("Cloak Desktop") {
                    statusButton("Connect Phone, Desktop & Web", symbol: "laptopcomputer.and.iphone", badge: cloak.isPairedAndConfirmed ? cloak.pairedDeviceName : "Guide", active: cloak.isPairedAndConfirmed) {
                        router.presentAfterDismiss(.trioSetup)
                    }
                    statusButton("Vault Guardian (.cloakvault)", symbol: "lock.shield", badge: cloak.isPairedAndConfirmed ? "\(cloak.pairedPlatform.shortLabel) · \(cloak.activeRoute.shortLabel)" : "Not Paired", active: cloak.isPairedAndConfirmed) {
                        router.presentAfterDismiss(.vaultGuardian)
                    }
                }

                RegentSection("Diagnostics") {
                    if #available(iOS 27, *) { NavigationLink { MemoryReportsView() } label: { Label("Memory-limit reports", systemImage: "waveform.path.ecg") } }
                    else { Text("Memory-limit reports require iOS 27 or later.").foregroundStyle(Color.regentTextMuted) }
                }

                RegentSection {
                    Picker("Allowed connections", selection: $prefs.allowedConnections) {
                        ForEach(AllowedConnectionsPolicy.allCases) { Text($0.shortTitle).tag($0) }
                    }.pickerStyle(.menu).sensoryFeedback(.selection, trigger: preferences.allowedConnections)
                    Text(preferences.allowedConnections.summary).font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                    Toggle("Block keys and seed phrases", isOn: $prefs.privacyShieldPolicy.blockSecrets).regentAccentTint().sensoryFeedback(.selection, trigger: preferences.privacyShieldPolicy.blockSecrets)
                    Toggle("Mask identifying details", isOn: $prefs.privacyShieldPolicy.maskEntities).regentAccentTint()
                        .accessibilityHint("Replaces emails, wallet addresses, ENS names, and IP addresses before sending.").sensoryFeedback(.selection, trigger: preferences.privacyShieldPolicy.maskEntities)
                    Toggle("Review before sending to cloud", isOn: $prefs.reviewBeforeCloudSend).regentAccentTint().disabled(!preferences.allowedConnections.allowsRemoteAI)
                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        Text("Private terms, separated by commas").font(.regentMedium(12, relativeTo: .caption)).foregroundStyle(Color.regentTextMuted)
                        TextField("Organization, name, project", text: $prefs.privateTermsText).font(.regentBody(14))
                    }
                } header: { Label("Cloak Privacy Shield", systemImage: "lock.shield") } footer: {
                    Text("Cloak can mask email, wallet and IP addresses, ENS names, and your private terms. Originals are restored on this iPhone when a reply arrives.")
                }

                RegentSection {
                    statusButton("Edit local memory", symbol: "memorychip", badge: chat.localMemory.isEmpty ? "Empty" : "Active", active: !chat.localMemory.isEmpty) { showingLocalMemoryEditor = true }
                } header: { Label("Local memory", systemImage: "memorychip") } footer: {
                    Text("Inkling uses USER.md and MEMORY.md on this iPhone. These files stay out of cloud requests and iCloud Backup.")
                }

                RegentSection {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        Text("Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB").font(.regentDisplay(17, relativeTo: .headline)).lineLimit(1).truncationMode(.tail)
                        Text(chat.hardwareStatus.summaryText).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                    }
                    Group { checkpointActionControls }.disabled(!router.allowsLiveActions)
                    Button { showingFolderImporter = true } label: { Label("Import checkpoint folder", systemImage: "folder.badge.plus") }.disabled(!router.allowsLiveActions)
                } header: { Text("On-Device Model (Apple Silicon MLX)") } footer: {
                    Text("The 9.45 GB download needs 13 GB free for a first install. Files are stored in Application Support with iCloud Backup disabled and verified via streaming SHA-256.")
                }

                RegentSection {
                    SecureField("Venice API Key (optional if using Base USDC x402)", text: $prefs.veniceAPIKey).font(.regentMono(13)).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("Prefer Base USDC Wallet (x402)", isOn: $prefs.useVeniceWalletX402).regentAccentTint()
                    if let balance = chat.veniceCreditUSD {
                        LabeledContent("Venice credit") { Text(balance.formatted(.currency(code: "USD"))).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText()) }
                    }
                    Button("Refresh Venice Balance & Models") { Task { await chat.refreshPrivateCloudCatalogs() } }
                        .disabled(!router.allowsLiveActions || !preferences.allowedConnections.allowsRemoteAI)
                } header: { Text("Venice AI · Private & TEE") } footer: { Text("Keys are stored exclusively in the device-only iOS Keychain (never synced to iCloud).") }

                RegentSection {
                    TextField("Cloak / Boundless Gateway URL (HTTPS)", text: $prefs.boundlessGatewayURL).font(.regentMono(13)).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Gateway Bearer Key", text: $prefs.boundlessGatewayKey).font(.regentMono(13)).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Boundless · Tempo USDC.e MPP") } footer: {
                    Text("Boundless public catalog loads directly from api.inference.boundless.network/mpp/v1/models. Configure a Cloak HTTPS gateway or build the optional Rust Tempo MPP XCFramework.")
                }

                RegentSection("Privacy & Network") {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        Label("Direct HTTPS · Ephemeral Sessions", systemImage: "network.badge.shield.half.filled").font(.regentDisplay(17, relativeTo: .headline)).foregroundStyle(.regentText)
                        Text("On-device Inkling sends 0 bytes over the network. Remote calls to Venice and Boundless use ephemeral direct HTTPS with no cookies or disk cache. To mask your IP address, route Regents through a VPN such as WireGuard or Orbot. iCloud Private Relay does not cover these HTTPS requests.")
                            .font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                    }.padding(.vertical, RegentSpacing.xxs)
                }

                RegentSection("Regents Account") {
                    if let session = wallet.session {
                        if let email = session.linkedEmail { LabeledContent("Email", value: email) }
                        if let phone = session.linkedPhone { LabeledContent("Phone", value: phone) }
                        if let addr = session.smartAccountAddress { LabeledContent("Base Wallet", value: addr.shortDisplay) }
                        Button(role: .destructive) {
                            guard !isSigningOut else { return }
                            isSigningOut = true
                            Task {
                                defer { isSigningOut = false }
                                await wallet.signOut()
                                dismiss()
                            }
                        } label: {
                            if isSigningOut { HStack(spacing: RegentSpacing.xs) { ProgressView().controlSize(.small); Text("Signing Out…") } }
                            else { Text("Sign Out") }
                        }.disabled(!router.allowsLiveActions || isSigningOut)
                    } else {
                        Button("Sign In with Privy") { router.presentAfterDismiss(.signIn) }
                    }
                }
            }
            .regentGroupedList(.glows).navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .settings).disabled(isSigningOut) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(isSigningOut) }
            }
            .interactiveDismissDisabled(isSigningOut)
            .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) {
                if case .success(let urls) = $0, let folder = urls.first { Task { await chat.importLocalCheckpointFolder(folder) } }
            }
            .regentFastSheet(isPresented: $showingLocalMemoryEditor) {
                LocalMemoryEditorSheet(initial: chat.localMemory, onSave: { chat.saveLocalMemory($0); showingLocalMemoryEditor = false }, onCancel: { showingLocalMemoryEditor = false })
            }
            .confirmationDialog("Delete Inkling 2 Mini Weights?", isPresented: $confirmDeleteWeights, titleVisibility: .visible) {
                Button("Delete 9.45 GB Checkpoint", role: .destructive) { Task { await chat.inklingEngine.unload(); try? await chat.modelManager.deleteModel() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This frees local disk space. You can re-download or import the checkpoint anytime.") }
            .confirmationDialog("Download 9.45 GB over cellular?", isPresented: $confirmCellularDownload, titleVisibility: .visible) {
                Button("Download Anyway") { Task { await chat.modelManager.startDownload(networkPolicy: .allowMetered) } }
                Button("Wait for Wi-Fi", role: .cancel) { Task { await chat.modelManager.waitForWiFi() } }
            } message: { Text("Inkling 2 Mini weights are 9.45 GB and may use significant cellular data or Low Data Mode allowance.") }
        }.regentSheet()
    }

    private func statusButton(_ title: String, symbol: String, badge: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Label(title, systemImage: symbol); Spacer(); Text(badge).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(active ? Color.regentSuccess : Color.regentTextMuted) }
        }
    }

    @ViewBuilder private var checkpointActionControls: some View {
        switch chat.modelInstallState {
        case .installed(let totalBytes, let fileCount):
            LabeledContent("Installed", value: "\(ByteFormatters.formatBytes(totalBytes)) (\(fileCount == 1 ? "1 file" : "\(fileCount) files"))").monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
            InklingWarmUpControl()
            if chat.engineSnapshot.phase.hasLoadedWeights { Button("Eject From RAM") { Task { await chat.ejectLocalModel() } } }
            Button("Verify SHA-256 Integrity") { Task { await chat.verifyInstalledCheckpoint() } }
            Button("Delete Weights", role: .destructive) { confirmDeleteWeights = true }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                ProgressView(value: progress.fractionCompleted).regentAccentTint()
                Text("\(ByteFormatters.formatBytes(progress.downloadedBytes)) / \(ByteFormatters.formatBytes(progress.totalBytes)) · \(progress.currentFile)")
                    .font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
            }
            Button("Pause Download") { Task { await chat.modelManager.pauseDownload() } }
        case .checkingManifest: HStack(spacing: RegentSpacing.compact) { ProgressView().controlSize(.small); Text("Fetching checkpoint manifest…") }
        case .verifying(let file, let completed, let total):
            HStack(spacing: RegentSpacing.compact) {
                ProgressView().controlSize(.small)
                Text("Verifying (\(completed)/\(total)): \(file)").font(.regentMono(11, relativeTo: .caption2)).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
            }
        case .paused(let downloaded, _):
            LabeledContent("Partial Download", value: ByteFormatters.formatBytes(downloaded)).monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
            Button("Resume Download") { requestInklingDownload() }
            Button("Delete Partial Files", role: .destructive) { confirmDeleteWeights = true }
        case .waitingForWiFi:
            Text("Waiting for Wi-Fi. Download paused until an unconstrained Wi-Fi network is available.").font(.regentBody(12)).foregroundStyle(Color.regentWarning)
            Button("Download on Cellular Anyway") { confirmCellularDownload = true }
        case .failed(let message):
            Text(message).font(.regentBody(12)).foregroundStyle(Color.regentError); Button("Retry Download") { requestInklingDownload() }
        case .notInstalled:
            Button("Download Inkling for offline chat") { requestInklingDownload() }.disabled(!chat.hardwareStatus.canRunOnDevice)
        }
    }

    private func requestInklingDownload() {
        if model.networkMonitor.posture.shouldWarnBeforeLargeDownload {
            confirmCellularDownload = true
        } else {
            Task { await chat.modelManager.startDownload(networkPolicy: .wifiOnly) }
        }
    }
}

private struct MemoryReportsView: View {
    @Environment(MemoryTerminationHistory.self) private var history
    var body: some View {
        List {
            if let error = history.storageError { Text(error).foregroundStyle(Color.regentError) }
            if history.reports.isEmpty && history.storageError == nil { Text("iOS hasn’t delivered any memory-limit reports for Regents.") }
            else if !history.reports.isEmpty { RegentSection { Text("iOS recorded these memory-limit terminations. The 10 most recent reports are kept on this device.").font(.regentBody(16)) } }
            ForEach(history.reports, id: \.self) { report in
                RegentSection {
                    LabeledContent("App build", value: "\(report.appVersion) (\(report.appBuild))")
                    LabeledContent("Device", value: "\(report.deviceModel), iOS \(report.systemVersion)")
                    ShareLink(item: report.shareText) { Label("Share report", systemImage: "square.and.arrow.up") }.accessibilityLabel("Share memory report from \(report.end.formatted())")
                } header: { Text((report.start..<report.end).formatted(.interval.year().month(.abbreviated).day().hour().minute().second())) }
            }
        }.regentGroupedList(.plain).navigationTitle("Memory-limit reports").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(false)
        .toolbar { ToolbarItem(placement: .topBarLeading) { RegentHelpButton(topic: .settings) } }
    }
}

private struct LocalMemoryEditorSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var userProfile: String
    @State private var memoryNotes: String
    let onSave: (LocalMemoryStore.Contents) -> Void, onCancel: () -> Void

    init(initial: LocalMemoryStore.Contents, onSave: @escaping (LocalMemoryStore.Contents) -> Void, onCancel: @escaping () -> Void) {
        _userProfile = State(initialValue: initial.userProfile); _memoryNotes = State(initialValue: initial.memoryNotes); self.onSave = onSave; self.onCancel = onCancel
    }
    var body: some View {
        NavigationStack {
            Form {
                RegentSection { TextEditor(text: $userProfile).font(.regentBody(14)).foregroundStyle(Color.regentProse).frame(minHeight: 110).accessibilityLabel("Your local user profile") } header: {
                    Text("USER.md (\(userProfile.count)/\(LocalMemoryStore.userLimit))").monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
                } footer: { Text("Your role, preferences, and style notes. Strictly local to this iPhone.") }
                RegentSection { TextEditor(text: $memoryNotes).font(.regentBody(14)).foregroundStyle(Color.regentProse).frame(minHeight: 140).accessibilityLabel("Local memory notes") } header: {
                    Text("MEMORY.md (\(memoryNotes.count)/\(LocalMemoryStore.memoryLimit))").monospacedDigit().contentTransition(reduceMotion ? .identity : .numericText())
                } footer: { Text("Persistent working notes injected ONLY into On-Device Inkling 2 Mini turns — never transmitted to Venice or Boundless.") }
            }
            .regentGroupedList(.plain).navigationTitle("Local-Only Memory").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Cancel", action: onCancel)
                    RegentHelpButton(topic: .settings)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(LocalMemoryStore.Contents(userProfile: LocalMemoryStore.clamped(userProfile, limit: LocalMemoryStore.userLimit),
                                                         memoryNotes: LocalMemoryStore.clamped(memoryNotes, limit: LocalMemoryStore.memoryLimit)))
                    }
                }
            }
        }.regentSheet()
    }
}
