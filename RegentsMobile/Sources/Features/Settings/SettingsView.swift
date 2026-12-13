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
    @State private var deleteWeightsTarget: OnDeviceModelID?
    @State private var showingFolderImporter = false
    @State private var showingLocalMemoryEditor = false
    @State private var isSigningOut = false
    @State private var confirmingSignOut = false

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
                    Text("On-device models and paired Cloak Desktop turns use USER.md and MEMORY.md on this iPhone. These files stay out of cloud requests and iCloud Backup.")
                }

                RegentSection {
                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: RegentSpacing.xs) {
                                Text(OnDeviceModelID.nanbeige43_3B.displayName).font(.regentDisplay(17, relativeTo: .headline))
                                Text("Recommended").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess)
                                    .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
                                    .background(Color.regentTintFill(.regentSuccess), in: Capsule())
                            }
                            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                                Text(OnDeviceModelID.nanbeige43_3B.displayName).font(.regentDisplay(17, relativeTo: .headline))
                                Text("Recommended").font(.regentMono(10, relativeTo: .caption2)).foregroundStyle(Color.regentSuccess)
                                    .padding(.horizontal, RegentSpacing.xs).padding(.vertical, RegentSpacing.xxxs)
                                    .background(Color.regentTintFill(.regentSuccess), in: Capsule())
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Text(chat.hardwareStatus.summaryText).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    checkpointActionControls(for: .nanbeige43_3B)

                    VStack(alignment: .leading, spacing: RegentSpacing.xs) {
                        Text(OnDeviceModelID.inkling2Mini.displayName).font(.regentDisplay(17, relativeTo: .headline)).fixedSize(horizontal: false, vertical: true)
                        Text("Optional 9.45 GB split-quant MoE checkpoint").font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(Color.regentTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    checkpointActionControls(for: .inkling2Mini)

                    ModelFolderImportButton(isPresented: $showingFolderImporter)
                } header: { Text("On-Device Models (Apple Silicon MLX)") } footer: {
                    Text("Nanbeige 4.3 3B (3.20 GB, Apache-2.0) needs 5 GB free; Inkling 2 Mini (9.45 GB) needs 13 GB free. Files are stored in Application Support with iCloud Backup disabled and verified via streaming SHA-256.")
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
                        Text("On-device models send 0 bytes over the network. Remote calls to Venice and Boundless use ephemeral direct HTTPS with no cookies or disk cache. To mask your IP address, route Regents through a VPN such as WireGuard or Orbot. iCloud Private Relay does not cover these HTTPS requests.")
                            .font(.regentBody(12)).foregroundStyle(Color.regentTextMuted)
                    }.padding(.vertical, RegentSpacing.xxs)
                }

                RegentSection("Regents Account") {
                    if let session = wallet.session {
                        if let email = session.linkedEmail { LabeledContent("Email", value: email) }
                        if let phone = session.linkedPhone { LabeledContent("Phone", value: phone) }
                        if let addr = session.smartAccountAddress { LabeledContent("Base Wallet", value: addr.shortDisplay) }
                        Button(role: .destructive) { confirmingSignOut = true } label: {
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
            .modelFolderImporter(isPresented: $showingFolderImporter, chat: chat)
            .regentFastSheet(isPresented: $showingLocalMemoryEditor) {
                LocalMemoryEditorSheet(initial: chat.localMemory, onSave: { chat.saveLocalMemory($0); showingLocalMemoryEditor = false }, onCancel: { showingLocalMemoryEditor = false })
            }
            .confirmationDialog("Sign Out?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    guard !isSigningOut else { return }
                    isSigningOut = true
                    Task {
                        defer { isSigningOut = false }
                        await wallet.signOut()
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .modelDeleteConfirmation(target: $deleteWeightsTarget, chat: chat, includeInstalled: true)
        }.regentSheet()
    }

    private func statusButton(_ title: String, symbol: String, badge: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Label(title, systemImage: symbol); Spacer(); Text(badge).font(.regentMono(11, relativeTo: .caption2)).foregroundStyle(active ? Color.regentSuccess : Color.regentTextMuted) }
        }
    }

    @ViewBuilder private func checkpointActionControls(for modelID: OnDeviceModelID) -> some View {
        let state = chat.installState(for: modelID)
        ModelTransferControls(modelID: modelID)
        if state.isInstalled {
            InklingWarmUpControl(modelID: modelID)
                .disabled(!router.allowsLiveActions)
            if chat.engineSnapshot.isLoaded(modelID) {
                Button("Eject From RAM") { Task { await chat.ejectLocalModel() } }
                    .disabled(!router.allowsLiveActions)
                    .accessibilityLabel("Eject From RAM, \(modelID.displayName)")
            }
            Button("Check files") { Task { await chat.verifyInstalledCheckpoint(for: modelID) } }
                .disabled(!router.allowsLiveActions)
                .accessibilityLabel("Check files for \(modelID.displayName)")
            Button("Delete Weights", role: .destructive) { deleteWeightsTarget = modelID }
                .disabled(!router.allowsLiveActions)
                .accessibilityLabel("Delete Weights for \(modelID.displayName)")
        } else if let deletePrompt = LocalModelDeletePrompt.forModel(
            modelID,
            state: state,
            hasStoredFiles: chat.hasStoredLocalFiles(for: modelID),
            includeInstalled: false
        ) {
            Button(deletePrompt.buttonTitle, role: .destructive) { deleteWeightsTarget = modelID }
                .disabled(!router.allowsLiveActions)
                .accessibilityLabel("\(deletePrompt.buttonTitle) for \(modelID.displayName)")
        }
    }
}

struct ModelFolderImportButton: View {
    @Environment(ChatStore.self) private var chat
    @Environment(RegentPreferences.self) private var preferences
    @Binding var isPresented: Bool

    var body: some View {
        if let error = chat.lastModelOpError,
           chat.modelInstallState != .failed(error), chat.nanbeigeInstallState != .failed(error) {
            Text(verbatim: error).font(.regentBody(12)).foregroundStyle(Color.regentError)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button {
            chat.lastModelOpError = nil
            isPresented = true
        } label: {
            Label("Import from Files", systemImage: "folder.badge.plus")
        }
        .disabled(!preferences.allowsLiveActions || chat.modelInstallState.isActive || chat.nanbeigeInstallState.isActive)
    }
}

extension View {
    func modelFolderImporter(isPresented: Binding<Bool>, chat: ChatStore) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                Task { await chat.importLocalCheckpointFolder(url) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    chat.lastModelOpError = error.localizedDescription
                }
            }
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
                } footer: { Text("Persistent working notes injected only into local on-device and paired Cloak Desktop turns — never transmitted to Venice or Boundless.") }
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
