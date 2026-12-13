import RegentsCore
import SwiftUI

struct CloakMeshModelDetailSheet: View {
    let model: CloakMeshModel
    let desktopName: String
    let desktopPlatformLabel: String
    let isSelected: Bool
    let onSelect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    private var badge: CloakMeshModelBadge { model.primaryBadge }
    private var openface: CloakOpenFaceProvenance? { model.openface }
    private var hardwareFit: CloakDesktopHardwareFit? { model.hardwareFit }
    private var effectiveRevision: String? {
        if let rev = openface?.revision, !rev.isEmpty { return rev }
        return model.commitSha
    }

    var body: some View {
        NavigationStack {
            List {
                summarySection
                if hasProvenanceDetails { provenanceSection }
                if hasDigestDetails { digestsSection }
                quantAndFitSection
                if hasSharingOrSwarmDetails { sharingSection }
            }
            .regentGroupedList(.plain)
            .navigationTitle(model.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    RegentHelpButton(topic: .modelPicker)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .regentSheet(detents: [.fraction(0.85), .large])
    }

    private var summarySection: some View {
        RegentSection {
            VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RegentSpacing.xs) {
                        Text(model.pinned ? "★ \(model.name)" : model.name)
                            .font(.regentDisplay(20, relativeTo: .title3))
                            .foregroundStyle(.regentText)
                        badgePill
                    }
                    VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                        Text(model.pinned ? "★ \(model.name)" : model.name)
                            .font(.regentDisplay(20, relativeTo: .title3))
                            .foregroundStyle(.regentText)
                        badgePill
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                if model.loaded && badge.priority <= 2 {
                    Label("Currently loaded in \(desktopName) RAM", systemImage: "checkmark.circle.fill")
                        .font(.regentMono(11, relativeTo: .caption2))
                        .foregroundStyle(Color.regentSuccess)
                }

                if let warning = securityWarningMessage {
                    HStack(alignment: .top, spacing: RegentSpacing.xs) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(Color.regentWarning)
                            .accessibilityHidden(true)
                        Text(warning)
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(RegentSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.regentTintFill(.regentWarning), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    .accessibilityElement(children: .combine)
                }

                if openface?.trustState == .validUnapprovedSigner {
                    HStack(alignment: .top, spacing: RegentSpacing.xs) {
                        Image(systemName: "exclamationmark.shield")
                            .font(.regentIconSmallBold)
                            .foregroundStyle(Color.regentWarning)
                            .accessibilityHidden(true)
                        Text("Ed25519 signature verified, but the signer is not in Cloak’s approved witness list. Desktop enforces HTTPS-only transfer.")
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(RegentSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.regentTintFill(.regentWarning), in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                    .accessibilityElement(children: .combine)
                }

                Button(isSelected ? "Selected on \(desktopName)" : "Use on \(desktopName)") {
                    onSelect()
                    dismiss()
                }
                .buttonStyle(RegentPrimaryButtonStyle())
                .disabled(isSelected)
            }
            .padding(.vertical, RegentSpacing.xxs)
        }
    }

    private var hasProvenanceDetails: Bool {
        openface != nil || effectiveRevision != nil || model.sourceKind != nil || !model.verifiedChecks.isEmpty
    }

    private var provenanceSection: some View {
        RegentSection("Provenance & Audit") {
            RegentHairlines {
                if let sourceLabel = formattedSourceLabel {
                    RegentFactRow("Source", value: sourceLabel)
                }
                if let host = openface?.mirrorHost, !host.isEmpty {
                    RegentFactRow("Mirror", value: host, mono: true)
                }
                if let repo = openface?.repoId, !repo.isEmpty {
                    RegentFactRow(label: "Repository") {
                        Text(verbatim: repo)
                            .font(.regentMono(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
                if let sha = effectiveRevision {
                    copyableDigestRow(
                        label: "Revision SHA",
                        displayValue: String(sha.prefix(12)),
                        copyValue: sha,
                        accessibilityLabel: "Copy revision SHA"
                    )
                }
                if let of = openface {
                    RegentFactRow("Trust State", value: of.trustState.displayLabel)
                    if let sigSummary = signatureSummary(for: of) {
                        RegentFactRow("Signature", value: sigSummary)
                    }
                    if let audit = formattedSecurityAudit(of.securityAuditStatus) {
                        RegentFactRow(label: "Security Audit") {
                            Label(audit.label, systemImage: audit.symbol)
                                .font(.regentMedium(14, relativeTo: .subheadline))
                                .foregroundStyle(audit.isSafe ? Color.regentSuccess : Color.regentWarning)
                        }
                    }
                    if let license = of.licenseSpdx {
                        RegentFactRow("License", value: license, mono: true)
                    }
                }
                if !model.verifiedChecks.isEmpty {
                    RegentFactRow("Verified Checks", value: model.verifiedChecks.joined(separator: ", "))
                }
            }
        }
    }

    private var hasDigestDetails: Bool {
        openface?.artifactId != nil || openface?.infohashV2 != nil
    }

    private var digestsSection: some View {
        RegentSection("Cryptographic Digests") {
            RegentHairlines {
                if let artifactId = openface?.artifactId {
                    copyableDigestRow(
                        label: "Artifact SHA-256",
                        displayValue: compactDigest(artifactId),
                        copyValue: artifactId,
                        accessibilityLabel: "Copy artifact SHA-256"
                    )
                }
                if let infohash = openface?.infohashV2 {
                    copyableDigestRow(
                        label: "BEP-52 Infohash v2",
                        displayValue: compactDigest(infohash),
                        copyValue: infohash,
                        accessibilityLabel: "Copy BEP-52 infohash v2"
                    )
                }
            }
        }
    }

    private var quantAndFitSection: some View {
        RegentSection("Quantization & Desktop Fit") {
            RegentHairlines {
                RegentFactRow(label: "Model ID") {
                    Text(verbatim: model.id)
                        .font(.regentMono(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentChrome)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                }
                if let quant = model.quant ?? hardwareFit?.recommendedQuant {
                    RegentFactRow("Quantization", value: quant, mono: true)
                }
                if let include = hardwareFit?.selectiveQuantInclude {
                    RegentFactRow(label: "Selective Include") {
                        Text(verbatim: include)
                            .font(.regentMono(12, relativeTo: .footnote))
                            .foregroundStyle(Color.regentChrome)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
                if model.sizeBytes > 0 {
                    RegentFactRow("Disk Size", value: ByteFormatters.formatBytes(model.sizeBytes), mono: true)
                }
                if let ctx = model.contextWindow {
                    RegentFactRow("Context Window", value: "\(ctx.formatted()) tok", mono: true)
                }
                if let tps = model.measuredTokPerSec {
                    RegentFactRow("Measured Speed", value: String(format: "%.1f tok/s", tps), mono: true)
                }
                if let fitSummary = desktopFitSummary {
                    RegentFactRow("Desktop Fit", value: fitSummary)
                }
                if !model.capabilities.isEmpty {
                    RegentFactRow("Capabilities", value: model.capabilities.joined(separator: " · "))
                }
            }
        }
    }

    private var hasSharingOrSwarmDetails: Bool {
        guard let of = openface else { return false }
        return !of.transport.isEmpty || of.sharingState != nil || of.swarmHealth != nil || of.seedCount != nil
    }

    private var sharingSection: some View {
        RegentSection {
            RegentHairlines {
                if let transport = formattedTransport(openface?.transport) {
                    RegentFactRow("Desktop Transport", value: transport)
                }
                if let sharing = formattedSharingState(openface?.sharingState) {
                    RegentFactRow("Desktop Sharing", value: sharing)
                }
                if let swarm = formattedSwarmHealth(health: openface?.swarmHealth, seedCount: openface?.seedCount, transport: openface?.transport) {
                    RegentFactRow("Swarm Health", value: swarm)
                }
            }
        } header: {
            Text("Desktop Transfer & Swarm")
        } footer: {
            Text("All cryptographic verification, selective downloads, and P2P sharing run exclusively on your paired \(desktopPlatformLabel). Zero P2P traffic runs on this iPhone.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var badgePill: some View {
        let tone = badgeColor(for: badge.tone)
        return HStack(spacing: RegentSpacing.xxxs) {
            if let symbol = badge.symbol {
                Image(systemName: symbol)
                    .font(.regentIconMicroBold)
                    .accessibilityHidden(true)
            }
            Text(badge.label)
                .font(.regentMono(10, relativeTo: .caption2))
        }
        .foregroundStyle(tone)
        .padding(.horizontal, RegentSpacing.xs)
        .padding(.vertical, RegentSpacing.xxxs)
        .background(Color.regentTintFill(tone), in: Capsule())
    }

    private func badgeColor(for tone: CloakMeshModelBadge.Tone) -> Color {
        switch tone {
        case .warning: .regentWarning
        case .success: .regentSuccess
        case .muted: .regentTextMuted
        case .accent: chapter.key
        }
    }

    private func copyableDigestRow(label: String, displayValue: String, copyValue: String, accessibilityLabel: String) -> some View {
        HStack(alignment: .center, spacing: RegentSpacing.xs) {
            VStack(alignment: .leading, spacing: RegentSpacing.xxxs) {
                Text(label)
                    .font(.regentBody(14, relativeTo: .subheadline))
                    .foregroundStyle(Color.regentTextMuted)
                Text(verbatim: displayValue)
                    .font(.regentMono(12, relativeTo: .footnote))
                    .foregroundStyle(Color.regentChrome)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Spacer(minLength: RegentSpacing.xs)
            RegentCopyButton(copyValue, style: .compactPill)
                .accessibilityLabel(accessibilityLabel)
        }
        .padding(.vertical, RegentSpacing.xs)
    }

    private func compactDigest(_ value: String) -> String {
        guard value.count > 22 else { return value }
        return "\(value.prefix(14))…\(value.suffix(8))"
    }

    private var securityWarningMessage: String? {
        guard let status = openface?.securityAuditStatus?.lowercased(), !status.isEmpty, status != "safe" else { return nil }
        switch status {
        case "caution_pickle":
            return "Caution: Cloak Desktop detected Pickle weight files in this model. Review the audit on \(desktopName) before trusting untrusted checkpoints."
        case "caution_python_code":
            return "Caution: Cloak Desktop detected custom Python code files in this repository. Review files on \(desktopName) before enabling."
        case "caution_pickle_and_code":
            return "Caution: Cloak Desktop detected both Pickle weight files and custom Python code. Review the full audit on \(desktopName) before use."
        default:
            return "Caution: Cloak Desktop flagged this model’s security audit (\(status)). Review on \(desktopName) before use."
        }
    }

    private var formattedSourceLabel: String? {
        switch model.sourceKind?.lowercased() {
        case "openface": return "OpenFace"
        case "huggingface": return "Hugging Face"
        case "modeltorrent": return "ModelTorrent"
        case "studio_pinned": return "Cloak Studio Pinned"
        case "local_file": return "Local Desktop File"
        case "catalog": return "Desktop Catalog"
        case let other?: return other
        case nil: return openface != nil ? "OpenFace" : nil
        }
    }

    private func signatureSummary(for of: CloakOpenFaceProvenance) -> String? {
        var segments: [String] = []
        if !of.signatureVersion.isEmpty {
            segments.append("Ed25519 \(of.signatureVersion)")
        }
        if of.verifiedWitnessCount > 0 {
            segments.append("\(of.verifiedWitnessCount) approved \(of.verifiedWitnessCount == 1 ? "witness" : "witnesses")")
        } else if of.validSignatureCount > 0 {
            segments.append("\(of.validSignatureCount) valid \(of.validSignatureCount == 1 ? "signature" : "signatures")")
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    private func formattedSecurityAudit(_ raw: String?) -> (label: String, symbol: String, isSafe: Bool)? {
        guard let status = raw?.lowercased(), !status.isEmpty else { return nil }
        switch status {
        case "safe": return ("Safe (safetensors / GGUF)", "checkmark.shield.fill", true)
        case "caution_pickle": return ("Caution: Pickle weights", "exclamationmark.triangle.fill", false)
        case "caution_python_code": return ("Caution: Custom Python code", "exclamationmark.triangle.fill", false)
        case "caution_pickle_and_code": return ("Caution: Pickle + Python code", "exclamationmark.triangle.fill", false)
        default: return ("Caution: \(status)", "exclamationmark.triangle.fill", false)
        }
    }

    private var desktopFitSummary: String? {
        guard let fit = hardwareFit else { return nil }
        var parts: [String] = []
        if fit.status != .unknown { parts.append(fit.status.displayLabel) }
        if let bytes = fit.estimatedMemoryBytes, bytes > 0 {
            parts.append("~\(ByteFormatters.formatBytes(bytes))")
        }
        if let hw = fit.desktopHardwareLabel {
            parts.append("on \(hw)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func formattedTransport(_ raw: String?) -> String? {
        guard let value = raw?.lowercased(), !value.isEmpty else { return nil }
        switch value {
        case "p2p_hybrid": return "Hybrid P2P + HTTPS"
        case "https": return "HTTPS"
        case "tor_onion": return "Tor .onion"
        case "hf_cache_cross_seed": return "HF Cache Cross-Seed"
        default: return value
        }
    }

    private func formattedSharingState(_ raw: String?) -> String? {
        guard let value = raw, !value.isEmpty else { return nil }
        switch value {
        case "active": return "Seeding on desktop"
        case "off": return "Off"
        case "pausedByPolicy": return "Paused by desktop policy"
        case "stopping": return "Stopping"
        case "stopped": return "Stopped"
        default: return value
        }
    }

    private func formattedSwarmHealth(health: String?, seedCount: Int?, transport: String?) -> String? {
        var parts: [String] = []
        if let health {
            switch health.lowercased() {
            case "immortal": parts.append("Immortal")
            case "healthy": parts.append("Healthy")
            case "vulnerable": parts.append("Vulnerable")
            case "endangered": parts.append("Endangered")
            default: parts.append(health.capitalized)
            }
        }
        if let seedCount {
            parts.append("\(seedCount) \(seedCount == 1 ? "seed" : "seeds")")
        } else if transport?.lowercased() == "tor_onion", !parts.isEmpty {
            parts.append("seed count hidden under Tor")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
