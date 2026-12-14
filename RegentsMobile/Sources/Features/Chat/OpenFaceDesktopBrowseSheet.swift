import RegentsCore
import SwiftUI

struct OpenFaceDesktopBrowseSheet: View {
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(NavigationRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    @State private var query = ""
    @State private var verifiedOnly = true
    @State private var fitsDesktopOnly = false
    @State private var response: OpenFaceDiscoverResponse?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedQuantByModel: [String: String] = [:]
    @State private var stagingModelID: String?
    @State private var stagedBanner: String?

    private var isLocalOnlyBlocked: Bool {
        preferences.allowedConnections == .localOnly
    }

    private var filteredModels: [OpenFaceDiscoverModel] {
        guard let models = response?.models else { return [] }
        return models.filter { model in
            if fitsDesktopOnly {
                let anyFits = model.availableQuants.contains { q in
                    guard let fit = q.hardwareFit?.status else { return true }
                    return fit == .optimal || fit == .fits
                }
                if !anyFits && !model.availableQuants.isEmpty { return false }
            }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLocalOnlyBlocked {
                    Section {
                        Label("OpenFace browsing is blocked while iPhone is in Local-Only mode. Switch Allowed Connections in Settings or Control Deck to browse via Cloak Desktop.", systemImage: "lock.iphone")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentWarning)
                    }
                } else {
                    Section {
                        Toggle("Verified witnesses only", isOn: $verifiedOnly)
                            .regentAccentTint()
                            .onChange(of: verifiedOnly) { _, _ in
                                Task { await loadCatalog() }
                            }
                        Toggle("Fits desktop RAM only", isOn: $fitsDesktopOnly)
                            .regentAccentTint()
                        if let res = response {
                            HStack(spacing: RegentSpacing.sm) {
                                Label(res.desktopHardwareLabel ?? cloak.pairedDeviceName, systemImage: cloak.pairedPlatform.systemSymbol)
                                    .font(.regentMono(11, relativeTo: .caption2))
                                    .foregroundStyle(Color.regentTextMuted)
                                Spacer(minLength: 0)
                                HStack(spacing: RegentSpacing.xxs) {
                                    Circle()
                                        .fill(res.desktopTorActive ? Color.regentSuccess : Color.regentWarning)
                                        .frame(width: 6, height: 6)
                                    Text(res.desktopTorActive ? "Tor Active" : res.mirrorHost)
                                        .font(.regentMono(11, relativeTo: .caption2))
                                        .foregroundStyle(res.desktopTorActive ? Color.regentSuccess : Color.regentTextMuted)
                                }
                            }
                        }
                    } header: {
                        Text("Discovery guardrails").regentEyebrowStyle(12)
                    } footer: {
                        Text("Staging sends a review-only request to \(cloak.pairedDeviceName). Downloads never start automatically without desktop confirmation.")
                    }

                    if let stagedBanner {
                        Section {
                            Label(stagedBanner, systemImage: "checkmark.seal.fill")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentSuccess)
                        }
                    }

                    if let errorMessage {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentError)
                        }
                    }

                    Section {
                        if isLoading && response == nil {
                            HStack(spacing: RegentSpacing.sm) {
                                ProgressView().controlSize(.small)
                                Text("Searching OpenFace via \(cloak.pairedDeviceName)…")
                                    .font(.regentBody(13, relativeTo: .footnote))
                                    .foregroundStyle(Color.regentTextMuted)
                            }
                        } else if filteredModels.isEmpty {
                            Text("No matching OpenFace models found. Try broadening your search or disabling a filter.")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentTextMuted)
                        } else {
                            ForEach(filteredModels) { model in
                                discoverModelRow(model)
                            }
                        }
                    } header: {
                        Text("OpenFace catalog (\(filteredModels.count))").regentEyebrowStyle(12)
                    }
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Browse OpenFace")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search verified OpenFace models")
            .onSubmit(of: .search) {
                Task { await loadCatalog() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadCatalog() }
                    } label: {
                        if isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoading || isLocalOnlyBlocked || !preferences.allowsLiveActions)
                    .accessibilityLabel("Refresh OpenFace catalog")
                }
            }
            .task {
                guard !isLocalOnlyBlocked else { return }
                if response == nil {
                    await loadCatalog()
                }
            }
        }
        .regentSheet(detents: [.large])
    }

    private func discoverModelRow(_ model: OpenFaceDiscoverModel) -> some View {
        let trust = model.openface.trustState
        let trustTone: Color = trust.isVerifiedTrust ? .regentSuccess : .regentWarning
        let activeQuantName = selectedQuantByModel[model.id] ?? model.recommendedQuant ?? model.availableQuants.first?.quant
        let activeQuant = model.availableQuants.first { $0.quant == activeQuantName } ?? model.availableQuants.first
        let isStagingThis = stagingModelID == model.id

        return VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            HStack(alignment: .top, spacing: RegentSpacing.xs) {
                VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                    Text(model.name)
                        .font(.regentDisplay(17, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                    Text(model.repoId)
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: RegentSpacing.xs)
                Text(trust.displayLabel)
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(trustTone)
                    .padding(.horizontal, RegentSpacing.xs)
                    .padding(.vertical, RegentSpacing.xxxs)
                    .background(Color.regentTintFill(trustTone), in: Capsule())
            }

            HStack(spacing: RegentSpacing.sm) {
                Text("rev \(model.revision.prefix(10))")
                    .font(.regentMono(10, relativeTo: .caption2))
                    .foregroundStyle(Color.regentTextMuted)
                if model.openface.verifiedWitnessCount > 0 {
                    Text("· \(model.openface.verifiedWitnessCount) witness\(model.openface.verifiedWitnessCount == 1 ? "" : "es")")
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.regentSuccess)
                }
                if let license = model.openface.licenseSpdx {
                    Text("· \(license)")
                        .font(.regentMono(10, relativeTo: .caption2))
                        .foregroundStyle(Color.regentTextMuted)
                }
            }

            if !model.availableQuants.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RegentSpacing.xs) {
                        ForEach(model.availableQuants) { option in
                            let selected = option.quant == activeQuant?.quant
                            let fitTone: Color = switch option.hardwareFit?.status {
                            case .optimal, .fits: .regentSuccess
                            case .tight: .regentWarning
                            case .tooLarge: .regentError
                            default: .regentTextMuted
                            }
                            Button {
                                selectedQuantByModel[model.id] = option.quant
                            } label: {
                                HStack(spacing: RegentSpacing.xxs) {
                                    Circle().fill(fitTone).frame(width: 6, height: 6)
                                    Text(option.quant)
                                        .font(.regentMono(11, relativeTo: .caption2))
                                    if option.sizeBytes > 0 {
                                        Text(ByteFormatters.formatBytes(option.sizeBytes))
                                            .font(.regentMono(10, relativeTo: .caption2))
                                            .foregroundStyle(selected ? Color.regentOnChrome.opacity(0.8) : Color.regentTextMuted)
                                    }
                                }
                                .foregroundStyle(selected ? Color.regentOnChrome : Color.regentChrome)
                                .padding(.horizontal, RegentSpacing.compact)
                                .padding(.vertical, RegentSpacing.xxs)
                                .background(selected ? Color.regentChrome : Color.regentTrack, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if model.installedOnDesktop {
                Label("Already installed on \(cloak.pairedDeviceName)", systemImage: "checkmark.circle.fill")
                    .font(.regentMono(11, relativeTo: .caption2))
                    .foregroundStyle(Color.regentSuccess)
            } else {
                Button {
                    Task { await stage(model: model, quant: activeQuant) }
                } label: {
                    HStack(spacing: RegentSpacing.xs) {
                        if isStagingThis {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "tray.and.arrow.down.fill")
                        }
                        Text(isStagingThis ? "Staging on Desktop…" : "Stage for Desktop Review")
                    }
                    .font(.regentSemiBold(13, relativeTo: .footnote))
                    .foregroundStyle(Color.regentOnChrome)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(chapter.key, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .disabled(stagingModelID != nil || !preferences.allowsLiveActions || isLocalOnlyBlocked)
            }
        }
        .padding(.vertical, RegentSpacing.xs)
    }

    private func loadCatalog() async {
        guard !isLocalOnlyBlocked else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let res = try await cloak.discoverOpenFaceModels(query: query, verifiedOnly: verifiedOnly, limit: 20)
            response = res
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func stage(model: OpenFaceDiscoverModel, quant: OpenFaceDiscoverQuantOption?) async {
        guard !isLocalOnlyBlocked else { return }
        stagingModelID = model.id
        errorMessage = nil
        defer { stagingModelID = nil }
        let req = OpenFaceStageRequest(
            sourceHost: model.openface.mirrorHost,
            repoId: model.repoId,
            revision: model.revision,
            manifestDigest: model.manifestDigest,
            quant: quant?.quant ?? model.recommendedQuant,
            includePattern: quant?.includePattern,
            preferTransport: model.openface.transport
        )
        do {
            let res = try await cloak.stageOpenFaceModel(req)
            let msg = res.message ?? "Staged \(model.name) for review on \(cloak.pairedDeviceName)."
            stagedBanner = msg
            router.showToast(msg)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
