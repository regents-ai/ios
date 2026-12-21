import CryptoKit
import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

// MARK: - POIDH Scrubbed Proof Staging & Offline Receipt Verification (Wave 2)

public enum CloakPOIDHStagePolicy {
    public static let localOnlyBlockedMessage = "POIDH draft staging to desktop is blocked while iPhone is in Local-Only mode. Export the scrubbed JPEG locally or switch Allowed Connections."
    public static let maxBase64PayloadBytes = 8_000_000

    public static func isDesktopStagingAllowed(policy: AllowedConnectionsPolicy) -> Bool {
        policy != .localOnly
    }
}

#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
/// On-device clean-room image scrubber shared by iOS POIDH capture and RegentsKit tests.
/// Bakes EXIF orientation into upright pixels via `CGImageSourceCreateThumbnailAtIndex`
/// (with `kCGImageSourceCreateThumbnailWithTransform = true`), re-renders into a fresh pixel-only
/// `CGContext`, encodes clean JPEG, and verifies GPS/EXIF/ExifAux/IPTC/MakerNote removal.
public enum CloakImageMetadataScrubber {
    public struct ScrubbedJPEGResult: @unchecked Sendable {
        public let jpegData: Data
        public let cleanImage: CGImage
        public let strippedMetadataKeys: [String]
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let sha256Digest: String
    }

    public static func scrubJPEG(
        imageData: Data,
        maxPixelSize: Int = 2048,
        compressionQuality: Double = 0.84
    ) throws -> ScrubbedJPEGResult {
        guard imageData.count <= 30_000_000 else {
            throw CloakCompanionValidationError.invalidPairingPayload("Selected image exceeds the 30 MB clean-room preflight limit.")
        }
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not decode the selected image.")
        }

        var stripped: [String] = []
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            let sensitiveKeys: [(CFString, String)] = [
                (kCGImagePropertyGPSDictionary, "GPS"),
                (kCGImagePropertyExifDictionary, "EXIF"),
                (kCGImagePropertyTIFFDictionary, "TIFF"),
                (kCGImagePropertyIPTCDictionary, "IPTC"),
                (kCGImagePropertyMakerAppleDictionary, "Apple MakerNote"),
                (kCGImagePropertyExifAuxDictionary, "EXIF Aux"),
            ]
            for (key, label) in sensitiveKeys where props[key as String] != nil {
                stripped.append(label)
            }
        }

        // Decode with EXIF orientation baked into upright pixel orientation and bounded to <= maxPixelSize.
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let orientedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not decode oriented image pixels.")
        }

        let targetW = max(1, orientedImage.width)
        let targetH = max(1, orientedImage.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not allocate clean-room image buffer.")
        }
        ctx.interpolationQuality = .high
        ctx.draw(orientedImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let cleanCGImage = ctx.makeImage() else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not render scrubbed image.")
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not initialize JPEG encoder.")
        }
        let encodeOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: compressionQuality,
        ]
        CGImageDestinationAddImage(dest, cleanCGImage, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CloakCompanionValidationError.invalidPairingPayload("Could not encode clean JPEG proof.")
        }
        let scrubbedData = outData as Data

        // Post-encode verification: output is a valid readable JPEG, zero GPS/ExifAux/IPTC/MakerNote remain,
        // and any ImageIO-synthesized EXIF dictionary contains at most benign pixel dimension/colorspace keys.
        guard let verifySrc = CGImageSourceCreateWithData(scrubbedData as CFData, nil),
              CGImageSourceCreateImageAtIndex(verifySrc, 0, nil) != nil
        else {
            throw CloakCompanionValidationError.invalidPairingPayload("Encoded scrubbed JPEG failed readability verification.")
        }
        if let verifyProps = CGImageSourceCopyPropertiesAtIndex(verifySrc, 0, nil) as? [String: Any] {
            if verifyProps[kCGImagePropertyGPSDictionary as String] != nil
                || verifyProps[kCGImagePropertyExifAuxDictionary as String] != nil
                || verifyProps[kCGImagePropertyIPTCDictionary as String] != nil
                || verifyProps[kCGImagePropertyMakerAppleDictionary as String] != nil
            {
                throw CloakCompanionValidationError.redactionViolation("GPS/ExifAux/IPTC/MakerNote metadata remained after scrub")
            }
            if let exif = verifyProps[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                let benignExifKeys: Set<String> = [
                    kCGImagePropertyExifColorSpace as String,
                    kCGImagePropertyExifPixelXDimension as String,
                    kCGImagePropertyExifPixelYDimension as String,
                ]
                if !Set(exif.keys).isSubset(of: benignExifKeys) {
                    throw CloakCompanionValidationError.redactionViolation("Sensitive EXIF tags remained after scrub")
                }
            }
        }

        let digestHex = SHA256.hash(data: scrubbedData).map { String(format: "%02x", $0) }.joined()
        return ScrubbedJPEGResult(
            jpegData: scrubbedData,
            cleanImage: cleanCGImage,
            strippedMetadataKeys: stripped,
            pixelWidth: targetW,
            pixelHeight: targetH,
            sha256Digest: "sha256:\(digestHex)"
        )
    }
}
#endif

public struct CloakPOIDHPreflightReport: Codable, Sendable, Equatable {
    public let originalByteCount: Int
    public let scrubbedByteCount: Int
    public let strippedMetadataKeys: [String]
    public let ocrLineCount: Int
    public let detectedSecretKinds: [String]
    public let sha256Digest: String

    public init(
        originalByteCount: Int, scrubbedByteCount: Int, strippedMetadataKeys: [String],
        ocrLineCount: Int, detectedSecretKinds: [String], sha256Digest: String
    ) {
        self.originalByteCount = max(0, originalByteCount)
        self.scrubbedByteCount = max(0, scrubbedByteCount)
        self.strippedMetadataKeys = strippedMetadataKeys
        self.ocrLineCount = max(0, ocrLineCount)
        self.detectedSecretKinds = detectedSecretKinds
        self.sha256Digest = sha256Digest
    }

    public var isSafeToStage: Bool {
        scrubbedByteCount > 0
            && detectedSecretKinds.isEmpty
            && CloakApprovalBindingV3.isValidSHA256PrefixedDigest(sha256Digest)
    }
}

public struct CloakPOIDHStageProofRequest: Codable, Sendable, Equatable {
    public let bountyId: String?
    public let title: String
    public let caption: String
    public let sha256Digest: String
    public let mimeType: String
    public let imageBase64: String
    public let ocrLineCount: Int
    public let strippedMetadataCount: Int

    public init(
        bountyId: String? = nil, title: String, caption: String = "",
        sha256Digest: String, mimeType: String = "image/jpeg", imageBase64: String,
        ocrLineCount: Int = 0, strippedMetadataCount: Int = 0
    ) {
        self.bountyId = bountyId?.trimmedOrNil; self.title = title; self.caption = caption
        self.sha256Digest = sha256Digest; self.mimeType = mimeType; self.imageBase64 = imageBase64
        self.ocrLineCount = max(0, ocrLineCount); self.strippedMetadataCount = max(0, strippedMetadataCount)
    }

    public func validate(preflight: CloakPOIDHPreflightReport) throws {
        guard preflight.isSafeToStage else {
            let reason = preflight.detectedSecretKinds.isEmpty
                ? "Scrubbed proof failed preflight integrity checks."
                : "Blocked: OCR detected sensitive \(preflight.detectedSecretKinds.joined(separator: ", "))."
            throw CloakCompanionValidationError.redactionViolation(reason)
        }
        guard sha256Digest == preflight.sha256Digest,
              CloakApprovalBindingV3.isValidSHA256PrefixedDigest(sha256Digest)
        else {
            throw CloakCompanionValidationError.redactionViolation("Proof SHA-256 digest mismatch.")
        }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloakCompanionValidationError.invalidPairingPayload("Proof title is required.")
        }
        guard !imageBase64.isEmpty, imageBase64.utf8.count <= CloakPOIDHStagePolicy.maxBase64PayloadBytes else {
            throw CloakCompanionValidationError.invalidPairingPayload("Scrubbed image exceeds staging size limit.")
        }
        for field in [bountyId ?? "", title, caption] {
            if let first = SecretTripwire.scan(field).first {
                throw CloakCompanionValidationError.redactionViolation(first.kind)
            }
            let lower = field.lowercased()
            if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
            }
        }
    }
}

public struct CloakPOIDHStageProofResponse: Codable, Sendable, Equatable {
    public let staged: Bool
    public let draftId: String?
    public let message: String?

    public init(staged: Bool, draftId: String? = nil, message: String? = nil) {
        self.staged = staged; self.draftId = draftId?.trimmedOrNil; self.message = message?.trimmedOrNil
    }
}

public struct CloakReceiptVerificationReport: Sendable, Equatable {
    public let isVerified: Bool
    public let signatureVerified: Bool
    public let digestVerified: Bool
    public let redactionClean: Bool
    public let formatLabel: String
    public let opId: String?
    public let signerKeyId: String?
    public let policyEpoch: UInt64?
    public let payloadDigest: String?
    public let enclaveSummary: String?
    public let recordedAt: String?
    public let issues: [String]
}

/// 100% offline Ed25519 + SHA-256 verifier for Cloak ExecutionReceiptRecords and CloudReceiptBundles.
public enum CloakOfflineReceiptVerifier {
    private struct Envelope: Decodable {
        let payload: RawJSONValue?
        let payloadDigest: String?
        let bundleSHA256: String?
        let signerKeyId: String?
        let publicKeyB64: String?
        let signatureB64: String?
        let enclaveProvider: String?
        let enclaveMeasurement: String?
        let opId: String?
        let policyEpoch: UInt64?
        let recordedAt: String?
    }

    private struct RawJSONValue: Codable {
        let canonicalData: Data
        let opId: String?
        let policyEpoch: UInt64?
        let recordedAt: String?
        let stringValues: [String]

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let dict = try container.decode([String: AnyCodableScalar].self)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            canonicalData = try enc.encode(dict)
            opId = dict["opId"]?.stringValue
            policyEpoch = dict["policyEpoch"]?.uint64Value
            recordedAt = dict["recordedAt"]?.stringValue
            stringValues = dict.values.flatMap(\.allStringValues)
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(String(decoding: canonicalData, as: UTF8.self))
        }
    }

    private enum AnyCodableScalar: Codable {
        case string(String), int(Int64), uint(UInt64), double(Double), bool(Bool), array([AnyCodableScalar]), object([String: AnyCodableScalar]), null

        var stringValue: String? { if case .string(let s) = self { s } else { nil } }
        var allStringValues: [String] {
            switch self {
            case .string(let s): [s]
            case .array(let arr): arr.flatMap(\.allStringValues)
            case .object(let obj): obj.values.flatMap(\.allStringValues)
            default: []
            }
        }
        var uint64Value: UInt64? {
            switch self {
            case .uint(let u): u
            case .int(let i) where i >= 0: UInt64(i)
            default: nil
            }
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let u = try? c.decode(UInt64.self) { self = .uint(u) }
            else if let i = try? c.decode(Int64.self) { self = .int(i) }
            else if let d = try? c.decode(Double.self) { self = .double(d) }
            else if let s = try? c.decode(String.self) { self = .string(s) }
            else if let a = try? c.decode([AnyCodableScalar].self) { self = .array(a) }
            else if let o = try? c.decode([String: AnyCodableScalar].self) { self = .object(o) }
            else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
        }

        func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .null: try c.encodeNil()
            case .bool(let b): try c.encode(b)
            case .uint(let u): try c.encode(u)
            case .int(let i): try c.encode(i)
            case .double(let d): try c.encode(d)
            case .string(let s): try c.encode(s)
            case .array(let a): try c.encode(a)
            case .object(let o): try c.encode(o)
            }
        }
    }

    public static func verify(jsonString: String) -> CloakReceiptVerificationReport {
        let trimmed = jsonString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 262_144 else {
            return CloakReceiptVerificationReport(
                isVerified: false, signatureVerified: false, digestVerified: false, redactionClean: true,
                formatLabel: "Oversized JSON", opId: nil, signerKeyId: nil, policyEpoch: nil,
                payloadDigest: nil, enclaveSummary: nil, recordedAt: nil,
                issues: ["Receipt JSON exceeds the 256 KB offline verification limit."]
            )
        }
        guard let data = trimmed.data(using: .utf8),
              let env = try? JSONDecoder().decode(Envelope.self, from: data)
        else {
            return CloakReceiptVerificationReport(
                isVerified: false, signatureVerified: false, digestVerified: false, redactionClean: true,
                formatLabel: "Invalid JSON", opId: nil, signerKeyId: nil, policyEpoch: nil,
                payloadDigest: nil, enclaveSummary: nil, recordedAt: nil,
                issues: ["Could not parse JSON receipt or CloudReceiptBundle."]
            )
        }

        var issues: [String] = []
        let isCloudBundle = env.bundleSHA256 != nil || env.enclaveProvider != nil
        let formatLabel = isCloudBundle ? "CloudReceiptBundle · TEE + Ed25519" : "Cloak ExecutionReceipt · Ed25519"

        // 1. Redaction scan on visible receipt strings
        var scanStrings: [String] = [env.opId ?? "", env.signerKeyId ?? "", env.enclaveProvider ?? "", env.enclaveMeasurement ?? ""]
        if let p = env.payload { scanStrings.append(contentsOf: p.stringValues) }
        var redactionClean = true
        for field in scanStrings {
            if let leak = SecretTripwire.scan(field).first {
                redactionClean = false
                issues.append("Redaction violation: detected \(leak.kind) inside receipt.")
            }
        }

        // 2. Digest verification against canonical JCS payload
        let claimedDigest = (env.payloadDigest ?? env.bundleSHA256)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var digestVerified = false
        var computedDigest: String?
        if let payload = env.payload {
            let hex = SHA256.hash(data: payload.canonicalData).map { String(format: "%02x", $0) }.joined()
            computedDigest = "sha256:\(hex)"
            if let claimedDigest {
                let normalizedClaimed = claimedDigest.hasPrefix("sha256:") ? claimedDigest : "sha256:\(claimedDigest)"
                if normalizedClaimed == computedDigest {
                    digestVerified = true
                } else {
                    issues.append("SHA-256 payload digest mismatch (payload was modified).")
                }
            } else {
                issues.append("Receipt is missing payloadDigest / bundleSHA256.")
            }
        } else {
            issues.append("Receipt is missing canonical payload object.")
        }

        // 3. Ed25519 signature verification over canonical payload bytes or digest bytes
        var signatureVerified = false
        if let pubB64 = env.publicKeyB64?.trimmedOrNil,
           let sigB64 = env.signatureB64?.trimmedOrNil,
           let pubBytes = Data(base64Encoded: pubB64),
           let sigBytes = Data(base64Encoded: sigB64),
           let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubBytes)
        {
            if let payload = env.payload, pubKey.isValidSignature(sigBytes, for: payload.canonicalData) {
                signatureVerified = true
            } else if let computedDigest, pubKey.isValidSignature(sigBytes, for: Data(computedDigest.utf8)) {
                signatureVerified = true
            } else {
                issues.append("Ed25519 signature does not match publicKey and payload.")
            }
        } else {
            issues.append("Missing or malformed Ed25519 publicKeyB64 / signatureB64.")
        }

        let enclaveSummary: String? = {
            let parts = [env.enclaveProvider?.trimmedOrNil, env.enclaveMeasurement?.trimmedOrNil.map { String($0.prefix(16)) }].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        return CloakReceiptVerificationReport(
            isVerified: signatureVerified && digestVerified && redactionClean && issues.isEmpty,
            signatureVerified: signatureVerified,
            digestVerified: digestVerified,
            redactionClean: redactionClean,
            formatLabel: formatLabel,
            opId: env.payload?.opId ?? env.opId?.trimmedOrNil,
            signerKeyId: env.signerKeyId?.trimmedOrNil,
            policyEpoch: env.payload?.policyEpoch ?? env.policyEpoch,
            payloadDigest: computedDigest ?? claimedDigest,
            enclaveSummary: enclaveSummary,
            recordedAt: env.payload?.recordedAt ?? env.recordedAt?.trimmedOrNil,
            issues: issues
        )
    }

    public static func sampleSignedReceiptJSON() -> String {
        let key = Curve25519.Signing.PrivateKey()
        let payloadDict: [String: String] = [
            "opId": "agent_home.handoff.commit",
            "postureHash": "sha256:8f4d2e91c6a07b35d2f1e0c9b8a7654321fedcba9876543210abcdef12345678",
            "recordedAt": "2026-12-14T18:30:00Z",
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payloadData = (try? enc.encode(payloadDict)) ?? Data()
        let digest = "sha256:" + SHA256.hash(data: payloadData).map { String(format: "%02x", $0) }.joined()
        let sig = (try? key.signature(for: payloadData))?.base64EncodedString() ?? ""
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let payloadStr = String(decoding: payloadData, as: UTF8.self)
        return """
        {
          "payload": \(payloadStr),
          "payloadDigest": "\(digest)",
          "policyEpoch": 7,
          "signerKeyId": "cloak-local-ed25519-01",
          "publicKeyB64": "\(pub)",
          "signatureB64": "\(sig)"
        }
        """
    }
}

public struct CloakDesktopAllowancesResponse: Codable, Sendable, Equatable {
    public let routedViaTor: Bool
    public let network: String?
    public let chainId: UInt64?
    public let allowances: [CloakDesktopAllowanceEntry]

    public init(routedViaTor: Bool = true, network: String? = nil, chainId: UInt64? = nil, allowances: [CloakDesktopAllowanceEntry] = []) {
        self.routedViaTor = routedViaTor; self.network = network; self.chainId = chainId; self.allowances = allowances
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        routedViaTor = try c.decodeIfPresent(Bool.self, forKey: .routedViaTor) ?? true
        network = try c.decodeIfPresent(String.self, forKey: .network)?.trimmedOrNil
        chainId = try c.decodeIfPresent(UInt64.self, forKey: .chainId)
        allowances = try c.decodeIfPresent([CloakDesktopAllowanceEntry].self, forKey: .allowances) ?? []
    }

    public var unlimitedCount: Int { allowances.filter(\.isUnlimited).count }

    public func validateRedaction() throws {
        for a in allowances {
            for field in [a.token, a.tokenSymbol, a.spender, a.spenderLabel, a.allowanceFormatted] {
                if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
                let lower = field.lowercased()
                if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                    throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
                }
            }
        }
    }
}

public struct CloakLANEmbeddingsRequest: Codable, Sendable, Equatable {
    public let input: [String]
    public init(input: [String]) { self.input = input }
}

public struct CloakLANEmbeddingVector: Codable, Sendable, Equatable {
    public let index: Int
    public let embedding: [Double]
    public init(index: Int, embedding: [Double]) { self.index = index; self.embedding = embedding }
}

public struct CloakLANEmbeddingsResponse: Codable, Sendable, Equatable {
    public let data: [CloakLANEmbeddingVector]
    public let model: String?
    public init(data: [CloakLANEmbeddingVector], model: String? = nil) { self.data = data; self.model = model }
}

public struct CloakSystemOneDecisionRequest: Codable, Sendable, Equatable {
    public let prompt: String
    public init(prompt: String) { self.prompt = prompt }
}

public struct CloakSystemOneDecisionResponse: Codable, Sendable, Equatable {
    public let route: String?
    public let confidence: Double?
    public let reason: String?
    public init(route: String? = nil, confidence: Double? = nil, reason: String? = nil) {
        self.route = route; self.confidence = confidence; self.reason = reason
    }
}

public struct CloakControlAppsRequest: Codable, Sendable, Equatable {
    public let paused: Bool
    public init(paused: Bool) { self.paused = paused }
}

public struct CloakControlEarnRequest: Codable, Sendable, Equatable {
    public let provider, action: String
    public init(provider: String, action: String) { self.provider = provider; self.action = action }
}

public struct CloakControlTaskmarketRequest: Codable, Sendable, Equatable {
    public let action: String?
    public let autoAccept: Bool?
    public init(action: String? = nil, autoAccept: Bool? = nil) { self.action = action; self.autoAccept = autoAccept }
}

public struct CloakControlTaskmarketTaskActionRequest: Codable, Sendable, Equatable {
    public let action: String
    public init(action: String) { self.action = action }
}

public struct CloakTaskmarketTasksPage: Codable, Sendable, Equatable {
    public let tasks: [CloakTaskmarketTask]
    public let nextCursor: String?
    public init(tasks: [CloakTaskmarketTask], nextCursor: String? = nil) { self.tasks = tasks; self.nextCursor = nextCursor }

    public func validateRedaction() throws {
        for t in tasks {
            if let txHash = t.txHash?.trimmedOrNil, !CloakRemoteControlStatus.isValidTransactionHash(txHash) {
                throw CloakCompanionValidationError.redactionViolation("Malformed transaction hash")
            }
            for field in [t.title, t.requester, t.formattedRewardUSD ?? "", t.detail ?? "", t.pendingApprovalId ?? "", t.opKind ?? ""] {
                if let first = SecretTripwire.scan(field).first { throw CloakCompanionValidationError.redactionViolation(first.kind) }
                let lower = field.lowercased()
                if lower.contains("/users/") || lower.contains("/var/") || lower.contains("/home/") || lower.contains("c:\\users\\") || lower.contains("file://") {
                    throw CloakCompanionValidationError.redactionViolation("Local filesystem path")
                }
            }
        }
    }
}

public struct CloakControlSecurityProfileRequest: Codable, Sendable, Equatable {
    public let securityProfile: String
    public init(securityProfile: String) { self.securityProfile = securityProfile }
}

