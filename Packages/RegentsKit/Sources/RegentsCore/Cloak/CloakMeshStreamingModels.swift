import CryptoKit
import Foundation

// MARK: - Cloak Mesh Remote Models (`GET /v1/models`) & SSE Streaming (`POST /v1/chat/stream`)

internal enum CloakMeshRedactionGuard {
    static func validateSafeText(_ value: String, fieldName: String? = nil) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        let lower = value.lowercased()
        if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("\\users\\") || lower.contains("file://") || lower.contains("..") {
            throw CloakCompanionValidationError.redactionViolation(fieldName ?? "Local filesystem path")
        }
    }

    static func isLowerHex(_ value: String, expectedCount: Int) -> Bool {
        guard value.utf8.count == expectedCount else { return false }
        return value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func validateMirrorHost(_ host: String) throws {
        guard !host.isEmpty else { return }
        try validateSafeText(host, fieldName: "Invalid mirror host")
        let forbidden: [Character] = [":", "@", "/", "?", "#", "\\"]
        if host.contains(where: { $0.isWhitespace || forbidden.contains($0) }) ||
            host.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw CloakCompanionValidationError.redactionViolation("Invalid mirror host")
        }
    }

    static func validateRelativePath(_ value: String, fieldName: String) throws {
        guard !value.isEmpty else { return }
        try validateSafeText(value, fieldName: fieldName)
        if value.hasPrefix("/") || value.hasPrefix("\\") || value.hasPrefix("~") ||
            value.contains("\\") || value.contains(":") ||
            value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw CloakCompanionValidationError.redactionViolation(fieldName)
        }
    }

    static func validateRevisionHex(_ value: String, fieldName: String) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        guard isLowerHex(value, expectedCount: 40) else {
            throw CloakCompanionValidationError.redactionViolation(fieldName)
        }
    }

    static func validateArtifactID(_ value: String) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        guard value.hasPrefix("sha256:"), isLowerHex(String(value.dropFirst(7)), expectedCount: 64) else {
            throw CloakCompanionValidationError.redactionViolation("Invalid artifactId digest")
        }
    }

    static func validateInfohashV2(_ value: String) throws {
        guard !value.isEmpty else { return }
        if let first = SecretTripwire.scan(value).first {
            throw CloakCompanionValidationError.redactionViolation(first.kind)
        }
        guard isLowerHex(value, expectedCount: 64) else {
            throw CloakCompanionValidationError.redactionViolation("Invalid infohashV2 digest")
        }
    }
}

/// Desktop-verified provenance for OpenFace v0.3.7 / ModelTorrent / HF models.
/// Always computed locally by paired Cloak Desktop; never trusted from an unverified mirror.
public struct CloakOpenFaceProvenance: Codable, Sendable, Equatable, Hashable {
    public enum TrustState: String, Codable, Sendable, Equatable, Hashable {
        case verifiedWitness = "verified_witness"
        case publisherSigned = "publisher_signed"
        case regentsCurated = "regents_curated"
        case validUnapprovedSigner = "valid_unapproved_signer"
        case customMirror = "custom_mirror"
        case unsigned = "unsigned"
        case unknown = "unknown"

        public init(from decoder: any Decoder) throws {
            let single = try decoder.singleValueContainer()
            let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = TrustState(rawValue: raw) ?? .unknown
        }

        public var isVerifiedTrust: Bool {
            switch self {
            case .verifiedWitness, .publisherSigned, .regentsCurated: true
            case .validUnapprovedSigner, .customMirror, .unsigned, .unknown: false
            }
        }

        public var displayLabel: String {
            switch self {
            case .verifiedWitness: "OpenFace Verified"
            case .publisherSigned: "Publisher Signed"
            case .regentsCurated: "Curated"
            case .validUnapprovedSigner: "Unapproved · HTTPS"
            case .customMirror: "Custom Mirror"
            case .unsigned: "Unsigned"
            case .unknown: "Unverified"
            }
        }
    }

    public let mirrorHost: String
    public let repoId: String
    public let revision: String
    public let trustState: TrustState
    public let verifiedWitnessCount: Int
    public let validSignatureCount: Int
    public let signatureVersion: String
    public let transport: String
    public let swarmHealth: String?
    public let seedCount: Int?
    public let securityAuditStatus: String?
    public let licenseSpdx: String?
    public let sharingState: String?
    public let artifactId: String?
    public let infohashV2: String?

    public init(
        mirrorHost: String,
        repoId: String,
        revision: String,
        trustState: TrustState = .unknown,
        verifiedWitnessCount: Int = 0,
        validSignatureCount: Int = 0,
        signatureVersion: String = "v2",
        transport: String = "https",
        swarmHealth: String? = nil,
        seedCount: Int? = nil,
        securityAuditStatus: String? = nil,
        licenseSpdx: String? = nil,
        sharingState: String? = nil,
        artifactId: String? = nil,
        infohashV2: String? = nil
    ) {
        self.mirrorHost = mirrorHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.repoId = repoId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.revision = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trustState = trustState
        self.verifiedWitnessCount = max(0, verifiedWitnessCount)
        self.validSignatureCount = max(0, validSignatureCount)
        self.signatureVersion = signatureVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport.trimmingCharacters(in: .whitespacesAndNewlines)
        self.swarmHealth = swarmHealth?.trimmedOrNil
        self.seedCount = seedCount.map { max(0, $0) }
        self.securityAuditStatus = securityAuditStatus?.trimmedOrNil
        self.licenseSpdx = licenseSpdx?.trimmedOrNil
        self.sharingState = sharingState?.trimmedOrNil
        self.artifactId = artifactId?.trimmedOrNil
        self.infohashV2 = infohashV2?.trimmedOrNil
    }

    enum CodingKeys: String, CodingKey {
        case mirrorHost, mirror_host
        case repoId, repo_id
        case revision
        case trustState, trust_state
        case verifiedWitnessCount, verified_witness_count
        case validSignatureCount, valid_signature_count
        case signatureVersion, signature_version
        case transport
        case swarmHealth, swarm_health
        case seedCount, seed_count
        case securityAuditStatus, security_audit_status
        case licenseSpdx, license_spdx
        case sharingState, sharing_state
        case artifactId, artifact_id
        case infohashV2, infohash_v2
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mirrorHost = (try c.decodeIfPresent(String.self, forKey: .mirrorHost) ?? c.decodeIfPresent(String.self, forKey: .mirror_host) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        repoId = (try c.decodeIfPresent(String.self, forKey: .repoId) ?? c.decodeIfPresent(String.self, forKey: .repo_id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        revision = (try c.decodeIfPresent(String.self, forKey: .revision) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        trustState = try c.decodeIfPresent(TrustState.self, forKey: .trustState) ?? c.decodeIfPresent(TrustState.self, forKey: .trust_state) ?? .unknown
        verifiedWitnessCount = max(0, try c.decodeIfPresent(Int.self, forKey: .verifiedWitnessCount) ?? c.decodeIfPresent(Int.self, forKey: .verified_witness_count) ?? 0)
        validSignatureCount = max(0, try c.decodeIfPresent(Int.self, forKey: .validSignatureCount) ?? c.decodeIfPresent(Int.self, forKey: .valid_signature_count) ?? 0)
        signatureVersion = (try c.decodeIfPresent(String.self, forKey: .signatureVersion) ?? c.decodeIfPresent(String.self, forKey: .signature_version) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        transport = (try c.decodeIfPresent(String.self, forKey: .transport) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        swarmHealth = (try c.decodeIfPresent(String.self, forKey: .swarmHealth) ?? c.decodeIfPresent(String.self, forKey: .swarm_health))?.trimmedOrNil
        let rawSeedCount = try c.decodeIfPresent(Int.self, forKey: .seedCount) ?? c.decodeIfPresent(Int.self, forKey: .seed_count)
        seedCount = rawSeedCount.map { max(0, $0) }
        securityAuditStatus = (try c.decodeIfPresent(String.self, forKey: .securityAuditStatus) ?? c.decodeIfPresent(String.self, forKey: .security_audit_status))?.trimmedOrNil
        licenseSpdx = (try c.decodeIfPresent(String.self, forKey: .licenseSpdx) ?? c.decodeIfPresent(String.self, forKey: .license_spdx))?.trimmedOrNil
        sharingState = (try c.decodeIfPresent(String.self, forKey: .sharingState) ?? c.decodeIfPresent(String.self, forKey: .sharing_state))?.trimmedOrNil
        artifactId = (try c.decodeIfPresent(String.self, forKey: .artifactId) ?? c.decodeIfPresent(String.self, forKey: .artifact_id))?.trimmedOrNil
        infohashV2 = (try c.decodeIfPresent(String.self, forKey: .infohashV2) ?? c.decodeIfPresent(String.self, forKey: .infohash_v2))?.trimmedOrNil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mirrorHost, forKey: .mirrorHost)
        try c.encode(repoId, forKey: .repoId)
        try c.encode(revision, forKey: .revision)
        try c.encode(trustState, forKey: .trustState)
        try c.encode(verifiedWitnessCount, forKey: .verifiedWitnessCount)
        try c.encode(validSignatureCount, forKey: .validSignatureCount)
        try c.encode(signatureVersion, forKey: .signatureVersion)
        try c.encode(transport, forKey: .transport)
        try c.encodeIfPresent(swarmHealth, forKey: .swarmHealth)
        try c.encodeIfPresent(seedCount, forKey: .seedCount)
        try c.encodeIfPresent(securityAuditStatus, forKey: .securityAuditStatus)
        try c.encodeIfPresent(licenseSpdx, forKey: .licenseSpdx)
        try c.encodeIfPresent(sharingState, forKey: .sharingState)
        try c.encodeIfPresent(artifactId, forKey: .artifactId)
        try c.encodeIfPresent(infohashV2, forKey: .infohashV2)
    }

    public var isSecurityCaution: Bool {
        guard let status = securityAuditStatus?.lowercased(), !status.isEmpty else { return false }
        return status != "safe"
    }

    public var securityCautionBadgeLabel: String? {
        guard let status = securityAuditStatus?.lowercased(), !status.isEmpty, status != "safe" else { return nil }
        switch status {
        case "caution_pickle": return "Caution: Pickle"
        case "caution_python_code": return "Caution: Python"
        case "caution_pickle_and_code": return "Caution: Pickle + Code"
        default: return "Caution: Audit"
        }
    }

    public func validateRedaction() throws {
        try CloakMeshRedactionGuard.validateMirrorHost(mirrorHost)
        try CloakMeshRedactionGuard.validateRelativePath(repoId, fieldName: "Invalid repository identifier")
        try CloakMeshRedactionGuard.validateRevisionHex(revision, fieldName: "Invalid revision SHA")
        if let artifactId { try CloakMeshRedactionGuard.validateArtifactID(artifactId) }
        if let infohashV2 { try CloakMeshRedactionGuard.validateInfohashV2(infohashV2) }
        for field in [signatureVersion, transport, swarmHealth ?? "", securityAuditStatus ?? "", licenseSpdx ?? "", sharingState ?? ""] {
            try CloakMeshRedactionGuard.validateSafeText(field)
        }
    }
}

/// Hardware-fit assessment scoped strictly to the paired desktop's RAM/VRAM (never iPhone RAM).
public struct CloakDesktopHardwareFit: Codable, Sendable, Equatable, Hashable {
    public enum Status: String, Codable, Sendable, Equatable, Hashable {
        case optimal, fits, tight, tooLarge = "too_large", unknown

        public init(from decoder: any Decoder) throws {
            let single = try decoder.singleValueContainer()
            let raw = (try? single.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = Status(rawValue: raw) ?? .unknown
        }

        public var displayLabel: String {
            switch self {
            case .optimal: "Optimal"
            case .fits: "Fits"
            case .tight: "Tight"
            case .tooLarge: "Too large"
            case .unknown: "Unknown"
            }
        }
    }

    public let status: Status
    public let recommendedQuant: String?
    public let estimatedMemoryBytes: Int64?
    public let desktopHardwareLabel: String?
    public let selectiveQuantInclude: String?

    public init(
        status: Status = .unknown,
        recommendedQuant: String? = nil,
        estimatedMemoryBytes: Int64? = nil,
        desktopHardwareLabel: String? = nil,
        selectiveQuantInclude: String? = nil
    ) {
        self.status = status
        self.recommendedQuant = recommendedQuant?.trimmedOrNil
        self.estimatedMemoryBytes = estimatedMemoryBytes.map { max(0, $0) }
        self.desktopHardwareLabel = desktopHardwareLabel?.trimmedOrNil
        self.selectiveQuantInclude = selectiveQuantInclude?.trimmedOrNil
    }

    enum CodingKeys: String, CodingKey {
        case status
        case recommendedQuant, recommended_quant
        case estimatedMemoryBytes, estimated_memory_bytes
        case desktopHardwareLabel, desktop_hardware_label
        case selectiveQuantInclude, selective_quant_include
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .unknown
        recommendedQuant = (try c.decodeIfPresent(String.self, forKey: .recommendedQuant) ?? c.decodeIfPresent(String.self, forKey: .recommended_quant))?.trimmedOrNil
        let rawBytes = try c.decodeIfPresent(Int64.self, forKey: .estimatedMemoryBytes) ?? c.decodeIfPresent(Int64.self, forKey: .estimated_memory_bytes)
        estimatedMemoryBytes = rawBytes.map { max(0, $0) }
        desktopHardwareLabel = (try c.decodeIfPresent(String.self, forKey: .desktopHardwareLabel) ?? c.decodeIfPresent(String.self, forKey: .desktop_hardware_label))?.trimmedOrNil
        selectiveQuantInclude = (try c.decodeIfPresent(String.self, forKey: .selectiveQuantInclude) ?? c.decodeIfPresent(String.self, forKey: .selective_quant_include))?.trimmedOrNil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(recommendedQuant, forKey: .recommendedQuant)
        try c.encodeIfPresent(estimatedMemoryBytes, forKey: .estimatedMemoryBytes)
        try c.encodeIfPresent(desktopHardwareLabel, forKey: .desktopHardwareLabel)
        try c.encodeIfPresent(selectiveQuantInclude, forKey: .selectiveQuantInclude)
    }

    public func validateRedaction() throws {
        if let recommendedQuant { try CloakMeshRedactionGuard.validateSafeText(recommendedQuant) }
        if let desktopHardwareLabel { try CloakMeshRedactionGuard.validateSafeText(desktopHardwareLabel) }
        if let selectiveQuantInclude { try CloakMeshRedactionGuard.validateRelativePath(selectiveQuantInclude, fieldName: "Invalid selectiveQuantInclude path") }
    }
}

/// Primary badge presentation for a paired Cloak Desktop model, enforcing safety-first precedence.
public struct CloakMeshModelBadge: Sendable, Equatable, Hashable {
    public enum Tone: String, Sendable, Equatable, Hashable {
        case warning, success, muted, accent
    }

    public let priority: Int
    public let symbol: String?
    public let label: String
    public let tone: Tone

    public init(priority: Int, symbol: String?, label: String, tone: Tone) {
        self.priority = priority
        self.symbol = symbol
        self.label = label
        self.tone = tone
    }
}

public struct CloakMeshModel: Codable, Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let family: String
    public let sizeBytes: Int64
    public let loaded: Bool
    public let pinned: Bool
    public let capabilities: [String]
    public let quant: String?
    public let contextWindow: Int?
    public let commitSha: String?
    public let verifiedChecks: [String]
    public let measuredTokPerSec: Double?
    public let sourceKind: String?
    public let openface: CloakOpenFaceProvenance?
    public let hardwareFit: CloakDesktopHardwareFit?

    public init(
        id: String,
        name: String,
        family: String = "",
        sizeBytes: Int64 = 0,
        loaded: Bool = false,
        pinned: Bool = false,
        capabilities: [String] = [],
        quant: String? = nil,
        contextWindow: Int? = nil,
        commitSha: String? = nil,
        verifiedChecks: [String] = [],
        measuredTokPerSec: Double? = nil,
        sourceKind: String? = nil,
        openface: CloakOpenFaceProvenance? = nil,
        hardwareFit: CloakDesktopHardwareFit? = nil
    ) {
        self.id = id
        self.name = name
        self.family = family
        self.sizeBytes = max(0, sizeBytes)
        self.loaded = loaded
        self.pinned = pinned
        self.capabilities = capabilities
        self.quant = quant?.trimmedOrNil
        self.contextWindow = contextWindow.flatMap { $0 > 0 ? $0 : nil }
        self.commitSha = commitSha?.trimmedOrNil
        self.verifiedChecks = verifiedChecks
        self.measuredTokPerSec = measuredTokPerSec.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.sourceKind = sourceKind?.trimmedOrNil
        self.openface = openface
        self.hardwareFit = hardwareFit
    }

    enum CodingKeys: String, CodingKey {
        case id, name, family, sizeBytes, size_bytes, loaded, pinned, capabilities, quant
        case contextWindow, context_window
        case commitSha, commit_sha
        case verifiedChecks, verified_checks
        case measuredTokPerSec, measured_tok_per_sec
        case sourceKind, source_kind
        case openface
        case hardwareFit, hardware_fit
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)?.trimmedOrNil ?? id
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? ""
        sizeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? c.decodeIfPresent(Int64.self, forKey: .size_bytes) ?? 0)
        loaded = try c.decodeIfPresent(Bool.self, forKey: .loaded) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        quant = try c.decodeIfPresent(String.self, forKey: .quant)?.trimmedOrNil
        let rawContext = try c.decodeIfPresent(Int.self, forKey: .contextWindow) ?? c.decodeIfPresent(Int.self, forKey: .context_window)
        contextWindow = rawContext.flatMap { $0 > 0 ? $0 : nil }
        commitSha = (try c.decodeIfPresent(String.self, forKey: .commitSha) ?? c.decodeIfPresent(String.self, forKey: .commit_sha))?.trimmedOrNil
        verifiedChecks = try c.decodeIfPresent([String].self, forKey: .verifiedChecks) ?? c.decodeIfPresent([String].self, forKey: .verified_checks) ?? []
        let rawTokPerSec = try c.decodeIfPresent(Double.self, forKey: .measuredTokPerSec) ?? c.decodeIfPresent(Double.self, forKey: .measured_tok_per_sec)
        measuredTokPerSec = rawTokPerSec.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        sourceKind = (try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? c.decodeIfPresent(String.self, forKey: .source_kind))?.trimmedOrNil
        openface = try c.decodeIfPresent(CloakOpenFaceProvenance.self, forKey: .openface)
        hardwareFit = try c.decodeIfPresent(CloakDesktopHardwareFit.self, forKey: .hardwareFit) ?? c.decodeIfPresent(CloakDesktopHardwareFit.self, forKey: .hardware_fit)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(family, forKey: .family)
        try c.encode(sizeBytes, forKey: .sizeBytes)
        try c.encode(loaded, forKey: .loaded)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(capabilities, forKey: .capabilities)
        try c.encodeIfPresent(quant, forKey: .quant)
        try c.encodeIfPresent(contextWindow, forKey: .contextWindow)
        try c.encodeIfPresent(commitSha, forKey: .commitSha)
        if !verifiedChecks.isEmpty { try c.encode(verifiedChecks, forKey: .verifiedChecks) }
        try c.encodeIfPresent(measuredTokPerSec, forKey: .measuredTokPerSec)
        try c.encodeIfPresent(sourceKind, forKey: .sourceKind)
        try c.encodeIfPresent(openface, forKey: .openface)
        try c.encodeIfPresent(hardwareFit, forKey: .hardwareFit)
    }

    public var primaryBadge: CloakMeshModelBadge {
        if let cautionLabel = openface?.securityCautionBadgeLabel {
            return CloakMeshModelBadge(priority: 1, symbol: "exclamationmark.triangle.fill", label: cautionLabel, tone: .warning)
        }
        if openface?.trustState == .validUnapprovedSigner {
            return CloakMeshModelBadge(priority: 2, symbol: "exclamationmark.shield", label: "Unapproved · HTTPS", tone: .warning)
        }
        if loaded {
            return CloakMeshModelBadge(priority: 3, symbol: "checkmark.circle.fill", label: "Loaded", tone: .success)
        }
        if let trust = openface?.trustState, trust.isVerifiedTrust {
            return CloakMeshModelBadge(priority: 4, symbol: "checkmark.seal.fill", label: trust.displayLabel, tone: .success)
        }
        if openface?.trustState == .customMirror {
            return CloakMeshModelBadge(priority: 5, symbol: "globe", label: "Custom Mirror", tone: .muted)
        }
        let fallback = family.trimmedOrNil ?? "Mesh"
        return CloakMeshModelBadge(priority: 6, symbol: nil, label: fallback, tone: .accent)
    }

    public func metadataParts(formattedSize: String? = nil, desktopShortLabel: String? = nil) -> [String] {
        var parts: [String] = []
        let badge = primaryBadge
        if loaded, badge.priority <= 2 {
            parts.append("Loaded")
        } else if badge.priority == 3, let of = openface, of.trustState.isVerifiedTrust {
            let prefix = of.signatureVersion.lowercased() == "v2" ? "OpenFace v2" : "OpenFace"
            parts.append(prefix)
        }
        if let quant = quant ?? hardwareFit?.recommendedQuant {
            parts.append(quant)
        }
        if let formattedSize = formattedSize?.trimmedOrNil {
            parts.append(formattedSize)
        }
        if let tps = measuredTokPerSec {
            parts.append(String(format: "%.1f tok/s", tps))
        }
        if let ctx = contextWindow {
            parts.append(ctx >= 1024 ? "\(ctx / 1024)K ctx" : "\(ctx) ctx")
        }
        if let fit = hardwareFit, fit.status != .unknown {
            let target = desktopShortLabel?.trimmedOrNil ?? "Desktop"
            let ramSuffix: String = {
                guard let hw = fit.desktopHardwareLabel else { return "" }
                if let range = hw.range(of: #"\b\d+(?:\.\d+)?\s*(?:GB|TB)\b"#, options: .regularExpression) {
                    return " (\(hw[range]))"
                }
                return ""
            }()
            switch fit.status {
            case .optimal, .fits: parts.append("Fits \(target)\(ramSuffix)")
            case .tight: parts.append("Tight on \(target)\(ramSuffix)")
            case .tooLarge: parts.append("Too large for \(target)\(ramSuffix)")
            case .unknown: break
            }
        }
        if openface?.sharingState?.lowercased() == "active" {
            parts.append("Seeding")
        }
        if openface?.swarmHealth?.lowercased() == "endangered" {
            if let seeds = openface?.seedCount {
                parts.append("Endangered (\(seeds) \(seeds == 1 ? "seed" : "seeds"))")
            } else {
                parts.append("Endangered")
            }
        }
        if openface == nil && hardwareFit == nil && measuredTokPerSec == nil && contextWindow == nil && !capabilities.isEmpty {
            parts.append(capabilities.prefix(3).joined(separator: " · "))
        }
        return parts
    }

    public func metadataSummary(formattedSize: String? = nil, desktopShortLabel: String? = nil) -> String {
        let parts = metadataParts(formattedSize: formattedSize, desktopShortLabel: desktopShortLabel)
        return parts.isEmpty ? id : parts.joined(separator: " · ")
    }

    public func validateRedaction() throws {
        for field in [id, name, family, quant ?? "", sourceKind ?? ""] + capabilities + verifiedChecks {
            try CloakMeshRedactionGuard.validateSafeText(field)
        }
        if let commitSha {
            try CloakMeshRedactionGuard.validateRevisionHex(commitSha, fieldName: "Invalid commitSha")
        }
        try openface?.validateRedaction()
        try hardwareFit?.validateRedaction()
    }

    public static func sortedCatalog(_ models: [CloakMeshModel]) -> [CloakMeshModel] {
        models.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.loaded != rhs.loaded { return lhs.loaded }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

public struct CloakMeshModelsResponse: Codable, Sendable, Equatable {
    public let models: [CloakMeshModel]

    public init(models: [CloakMeshModel]) {
        self.models = models
    }

    enum CodingKeys: String, CodingKey { case models, data }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let array = try? single.decode([CloakMeshModel].self) {
            models = array
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let list = try c.decodeIfPresent([CloakMeshModel].self, forKey: .models) {
            models = list
        } else if let list = try c.decodeIfPresent([CloakMeshModel].self, forKey: .data) {
            models = list
        } else {
            models = []
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(models, forKey: .models)
    }

    public func validateRedaction() throws {
        for model in models { try model.validateRedaction() }
    }
}

public struct CloakStreamMeta: Codable, Sendable, Equatable {
    public let route: String
    public let model: String
    public let darkbloomYielded: Bool

    public init(route: String, model: String, darkbloomYielded: Bool = false) {
        self.route = route
        self.model = model
        self.darkbloomYielded = darkbloomYielded
    }

    enum CodingKeys: String, CodingKey { case route, model, darkbloomYielded }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        darkbloomYielded = try c.decodeIfPresent(Bool.self, forKey: .darkbloomYielded) ?? false
    }
}

public struct CloakStreamDelta: Codable, Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    enum CodingKeys: String, CodingKey { case text }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

public struct CloakStreamDone: Codable, Sendable, Equatable {
    public let reply: String
    public let route: String
    public let model: String
    public let usedFolderIDs: [String]
    public let latencyMs: Int
    public let signature: String?

    public init(
        reply: String,
        route: String,
        model: String,
        usedFolderIDs: [String] = [],
        latencyMs: Int = 0,
        signature: String? = nil
    ) {
        self.reply = reply
        self.route = route
        self.model = model
        self.usedFolderIDs = usedFolderIDs
        self.latencyMs = latencyMs
        self.signature = signature
    }

    enum CodingKeys: String, CodingKey {
        case reply, route, model, usedFolderIDs, latencyMs, signature
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reply = try c.decodeIfPresent(String.self, forKey: .reply) ?? ""
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        usedFolderIDs = try c.decodeIfPresent([String].self, forKey: .usedFolderIDs) ?? []
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0
        signature = try c.decodeIfPresent(String.self, forKey: .signature)
    }
}

public struct CloakStreamErrorPayload: Codable, Sendable, Equatable {
    public let message: String
    public let code: String?

    public init(message: String, code: String? = nil) {
        self.message = message
        self.code = code
    }

    enum CodingKeys: String, CodingKey { case error, message, code }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decodeIfPresent(String.self, forKey: .message)?.trimmedOrNil
            ?? c.decodeIfPresent(String.self, forKey: .error)?.trimmedOrNil
            ?? "Cloak Desktop stream failed."
        code = try c.decodeIfPresent(String.self, forKey: .code)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(message, forKey: .message)
        try c.encodeIfPresent(code, forKey: .code)
    }
}

public enum CloakStreamEvent: Sendable, Equatable {
    case meta(CloakStreamMeta)
    case delta(CloakStreamDelta)
    case done(CloakStreamDone)
    case error(CloakStreamErrorPayload)
}

/// Incremental SSE parser for Cloak Mesh `/v1/chat/stream` (`event: meta|delta|done|error`).
public struct CloakSSEParser: Sendable {
    private var lineBuffer = Data()
    private var currentEventName: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func append(_ chunk: Data) -> [CloakStreamEvent] {
        var events: [CloakStreamEvent] = []
        for byte in chunk {
            if byte != UInt8(ascii: "\n") {
                lineBuffer.append(byte)
                continue
            }
            if lineBuffer.last == UInt8(ascii: "\r") {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            if let parsed = processLine(line) {
                events.append(parsed)
            }
        }
        return events
    }

    public mutating func finish() -> [CloakStreamEvent] {
        var events: [CloakStreamEvent] = []
        if !lineBuffer.isEmpty {
            if lineBuffer.last == UInt8(ascii: "\r") { lineBuffer.removeLast() }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            if let parsed = processLine(line) { events.append(parsed) }
        }
        if let flushed = flushFrame() {
            events.append(flushed)
        }
        return events
    }

    private mutating func processLine(_ line: String) -> CloakStreamEvent? {
        if line.isEmpty {
            return flushFrame()
        }
        if line.hasPrefix(":") {
            return nil
        }
        if line.hasPrefix("event:") {
            let value = line.dropFirst(6)
            currentEventName = String(value.hasPrefix(" ") ? value.dropFirst() : value)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return nil
        }
        if line.hasPrefix("data:") {
            let value = line.dropFirst(5)
            dataLines.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
            return nil
        }
        return nil
    }

    private mutating func flushFrame() -> CloakStreamEvent? {
        defer {
            currentEventName = nil
            dataLines.removeAll(keepingCapacity: true)
        }
        guard !dataLines.isEmpty else { return nil }
        let payloadString = dataLines.joined(separator: "\n")
        let payloadData = Data(payloadString.utf8)
        let eventName = currentEventName ?? "delta"
        switch eventName {
        case "meta":
            guard let meta = try? RegentsJSON.decode(CloakStreamMeta.self, from: payloadData) else { return nil }
            return .meta(meta)
        case "delta":
            guard let delta = try? RegentsJSON.decode(CloakStreamDelta.self, from: payloadData) else { return nil }
            return .delta(delta)
        case "done":
            guard let done = try? RegentsJSON.decode(CloakStreamDone.self, from: payloadData) else { return nil }
            return .done(done)
        case "error":
            if let err = try? RegentsJSON.decode(CloakStreamErrorPayload.self, from: payloadData) {
                return .error(err)
            }
            return .error(CloakStreamErrorPayload(message: payloadString.trimmedOrNil ?? "Cloak Desktop stream failed."))
        default:
            return nil
        }
    }
}

public enum CloakMeshStreamError: Error, LocalizedError, Sendable, Equatable {
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case serverError(Int, String?)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Cloak Desktop disconnected this iPhone. Scan a fresh pairing QR to reconnect."
        case .forbidden(let msg), .notFound(let msg): msg
        case .serverError(_, let detail): detail ?? "Cloak Desktop could not complete this streaming turn."
        }
    }
}

/// Shared SSE stream runner (`POST /v1/chat/stream`) with automatic transparent `404` fallback to `POST /v1/chat/turn`.
public enum CloakMeshStreamClient {
    public static func streamFromOrigin(
        origin: URL,
        bearerToken: String,
        request: CloakChatTurnRequest,
        session: URLSession,
        timeoutInterval: TimeInterval = 120,
        onEvent: @Sendable (CloakStreamEvent) -> Void
    ) async throws {
        let encodedBody = try RegentsJSON.encode(request)
        var streamReq = URLRequest(url: origin.appendingPathComponent("v1").appendingPathComponent("chat").appendingPathComponent("stream"))
        streamReq.httpMethod = "POST"
        streamReq.httpBody = encodedBody
        streamReq.timeoutInterval = timeoutInterval
        streamReq.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        streamReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: streamReq)
        defer { bytes.task.cancel() }

        guard let http = response as? HTTPURLResponse, response.url == streamReq.url else {
            throw CloakMeshStreamError.serverError(0, "Unexpected response from Cloak Desktop.")
        }

        if http.statusCode == 404 {
            bytes.task.cancel()
            try await fallbackTurnFromOrigin(
                origin: origin,
                bearerToken: bearerToken,
                encodedBody: encodedBody,
                session: session,
                timeoutInterval: min(timeoutInterval, 80),
                onEvent: onEvent
            )
            return
        }

        guard (200...299).contains(http.statusCode) else {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 16_384 { break }
            }
            throw mapHTTPError(statusCode: http.statusCode, data: errData)
        }

        var parser = CloakSSEParser()
        var lineBatch = Data()
        lineBatch.reserveCapacity(512)
        for try await byte in bytes {
            try Task.checkCancellation()
            lineBatch.append(byte)
            if byte == UInt8(ascii: "\n") || lineBatch.count >= 512 {
                let events = parser.append(lineBatch)
                lineBatch.removeAll(keepingCapacity: true)
                for event in events { onEvent(event) }
            }
        }
        if !lineBatch.isEmpty {
            for event in parser.append(lineBatch) { onEvent(event) }
        }
        for event in parser.finish() { onEvent(event) }
    }

    private static func fallbackTurnFromOrigin(
        origin: URL,
        bearerToken: String,
        encodedBody: Data,
        session: URLSession,
        timeoutInterval: TimeInterval,
        onEvent: @Sendable (CloakStreamEvent) -> Void
    ) async throws {
        var turnReq = URLRequest(url: origin.appendingPathComponent("v1").appendingPathComponent("chat").appendingPathComponent("turn"))
        turnReq.httpMethod = "POST"
        turnReq.httpBody = encodedBody
        turnReq.timeoutInterval = timeoutInterval
        turnReq.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        turnReq.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: turnReq)
        guard let http = response as? HTTPURLResponse, response.url == turnReq.url else {
            throw CloakMeshStreamError.serverError(0, "Unexpected response from Cloak Desktop.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw mapHTTPError(statusCode: http.statusCode, data: data)
        }
        let decoded = try RegentsJSON.decode(CloakChatTurnResponse.self, from: data)
        onEvent(.meta(CloakStreamMeta(route: decoded.route, model: decoded.model, darkbloomYielded: false)))
        if !decoded.answer.isEmpty {
            onEvent(.delta(CloakStreamDelta(text: decoded.answer)))
        }
        onEvent(.done(CloakStreamDone(
            reply: decoded.answer,
            route: decoded.route,
            model: decoded.model,
            usedFolderIDs: decoded.groundedFolderNames,
            latencyMs: decoded.latencyMs,
            signature: nil
        )))
    }

    private static func mapHTTPError(statusCode: Int, data: Data) -> CloakMeshStreamError {
        struct ErrorPayload: Decodable { let error, message: String? }
        let payload = try? RegentsJSON.decode(ErrorPayload.self, from: data)
        let detail = payload?.error ?? payload?.message
        switch statusCode {
        case 401: return .unauthorized
        case 403: return .forbidden(detail ?? "Cloak rejected this request due to security checks.")
        case 404: return .notFound(detail ?? "Chat endpoint not available on paired Cloak Desktop.")
        default: return .serverError(statusCode, detail)
        }
    }
}

// MARK: - Automatic Hybrid Inference Cascade

public struct CloakHybridCascadeContext: Sendable, Equatable {
    public let allowedConnections: AllowedConnectionsPolicy
    public let isPairedDesktopConfirmed: Bool
    public let desktopActiveRoute: CloakTransportRoute
    public let hasLANOrigin: Bool
    public let hasTailscaleOrigin: Bool
    public let preferredDesktopModel: String?
    public let isOnDeviceInklingInstalled: Bool
    public let onDeviceEffort: ReasoningEffort
    public let fallbackCloudRoute: InferenceRoute?
    public let isInternetOnline: Bool
    public let isLocalWiFiAvailable: Bool

    public init(
        allowedConnections: AllowedConnectionsPolicy,
        isPairedDesktopConfirmed: Bool,
        desktopActiveRoute: CloakTransportRoute,
        hasLANOrigin: Bool,
        hasTailscaleOrigin: Bool,
        preferredDesktopModel: String? = nil,
        isOnDeviceInklingInstalled: Bool,
        onDeviceEffort: ReasoningEffort = .medium,
        fallbackCloudRoute: InferenceRoute? = nil,
        isInternetOnline: Bool = true,
        isLocalWiFiAvailable: Bool = true
    ) {
        self.allowedConnections = allowedConnections
        self.isPairedDesktopConfirmed = isPairedDesktopConfirmed
        self.desktopActiveRoute = desktopActiveRoute
        self.hasLANOrigin = hasLANOrigin
        self.hasTailscaleOrigin = hasTailscaleOrigin
        self.preferredDesktopModel = preferredDesktopModel?.trimmedOrNil
        self.isOnDeviceInklingInstalled = isOnDeviceInklingInstalled
        self.onDeviceEffort = onDeviceEffort
        self.fallbackCloudRoute = fallbackCloudRoute
        self.isInternetOnline = isInternetOnline
        self.isLocalWiFiAvailable = isLocalWiFiAvailable
    }
}

public enum CloakHybridCascadeDecision: Sendable, Equatable {
    case cloakDesktop(
        modelID: String?,
        transportRoute: CloakTransportRoute,
        fallbackToLocalInkling: Bool,
        fallbackCloudRoute: InferenceRoute?
    )
    case onDeviceInkling(effort: ReasoningEffort)
    case privateCloud(InferenceRoute)
    case unavailable(String)
}

public enum CloakHybridCascadePlanner {
    /// Selects the deterministic local-first inference route for Auto / Hybrid mode:
    /// 1. Paired Cloak Desktop / GPU Rig when reachable (LAN-only under `.localOnly` or when internet is offline; LAN -> Tailscale when online).
    /// 2. On-Device Inkling (MLX) when installed (zero-network, Airplane-Mode ready).
    /// 3. Privacy-Shielded Cloud (Venice TEE / Boundless) ONLY when online, `allowedConnections != .localOnly`, and neither local option is available.
    public static func plan(_ ctx: CloakHybridCascadeContext) -> CloakHybridCascadeDecision {
        let allowedCloudFallback: InferenceRoute? = {
            guard ctx.isInternetOnline,
                  ctx.allowedConnections.allowsRemoteAI,
                  let route = ctx.fallbackCloudRoute,
                  route.privacyBoundary.leavesDevice else { return nil }
            return route
        }()

        let canUseLAN = ctx.isLocalWiFiAvailable && ctx.hasLANOrigin
        let canUseTailscale = ctx.isInternetOnline && ctx.allowedConnections != .localOnly && ctx.hasTailscaleOrigin

        if ctx.isPairedDesktopConfirmed {
            let desktopRoute: CloakTransportRoute? = switch ctx.desktopActiveRoute {
            case .lan:
                canUseLAN ? .lan : (canUseTailscale ? .tailscale : nil)
            case .tailscale:
                canUseTailscale ? .tailscale : (canUseLAN ? .lan : nil)
            case .offline:
                nil
            }
            if let desktopRoute {
                return .cloakDesktop(
                    modelID: ctx.preferredDesktopModel,
                    transportRoute: desktopRoute,
                    fallbackToLocalInkling: ctx.isOnDeviceInklingInstalled,
                    fallbackCloudRoute: allowedCloudFallback
                )
            }
        }

        if ctx.isOnDeviceInklingInstalled {
            return .onDeviceInkling(effort: ctx.onDeviceEffort)
        }

        if let cloud = allowedCloudFallback {
            return .privateCloud(cloud)
        }

        if !ctx.isInternetOnline {
            return .unavailable("You’re offline. Install an on-device model for Airplane Mode chat, or reconnect to use Private Cloud.")
        }
        if ctx.allowedConnections == .localOnly {
            return .unavailable("No local model is ready. Install an on-device model or connect to your paired Cloak Desktop over local Wi-Fi.")
        }
        return .unavailable("No inference backend is available. Install an on-device model, connect Cloak Desktop, or configure Venice / Boundless in Settings.")
    }
}
