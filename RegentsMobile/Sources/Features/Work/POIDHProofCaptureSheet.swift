import CryptoKit
import ImageIO
import PhotosUI
import RegentsCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

/// On-device clean-room image scrubber + Apple Vision OCR + SecretTripwire scanner for POIDH proofs.
/// Zero bytes leave iPhone during scrubbing or OCR; EXIF/GPS/TIFF/IPTC/XMP/MakerNote metadata are stripped
/// by pixel-only re-encoding before SHA-256 hashing.
private enum POIDHOnDeviceScrubber {
    struct ScrubbedArtifact: Sendable {
        let jpegData: Data
        let report: CloakPOIDHPreflightReport
        let previewImage: UIImage
    }

    static func scrubAndInspect(imageData: Data) async throws -> ScrubbedArtifact {
        guard imageData.count <= 30_000_000 else {
            throw CloakCompanionValidationError.invalidPairingPayload("Selected image exceeds the 30 MB clean-room preflight limit.")
        }
        return try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                throw CloakCompanionValidationError.invalidPairingPayload("Could not decode the selected image.")
            }

            // Record which sensitive metadata dictionaries were present before stripping.
            var stripped: [String] = []
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                let sensitiveKeys: [(CFString, String)] = [
                    (kCGImagePropertyGPSDictionary, "GPS"),
                    (kCGImagePropertyExifDictionary, "EXIF"),
                    (kCGImagePropertyTIFFDictionary, "TIFF"),
                    (kCGImagePropertyIPTCDictionary, "IPTC"),
                    (kCGImagePropertyMakerAppleDictionary, "Apple MakerNote"),
                    (kCGImagePropertyExifAuxDictionary, "EXIF Aux"),
                ]
                for (key, label) in sensitiveKeys where props[key] != nil {
                    stripped.append(label)
                }
            }

            // Downscale very large photos to keep proof payloads bounded (<= 2048px long edge) while
            // re-rendering pixels into a fresh CGContext with zero inherited image metadata.
            let maxEdge: CGFloat = 2048
            let origW = CGFloat(cgImage.width)
            let origH = CGFloat(cgImage.height)
            let scale = min(1.0, maxEdge / max(origW, origH, 1))
            let targetW = max(1, Int((origW * scale).rounded()))
            let targetH = max(1, Int((origH * scale).rounded()))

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
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            guard let cleanCGImage = ctx.makeImage() else {
                throw CloakCompanionValidationError.invalidPairingPayload("Could not render scrubbed image.")
            }

            let outData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw CloakCompanionValidationError.invalidPairingPayload("Could not initialize JPEG encoder.")
            }
            let encodeOptions: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.84,
                kCGImageDestinationOptimizeColorForSharing: true,
            ]
            CGImageDestinationAddImage(dest, cleanCGImage, encodeOptions as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw CloakCompanionValidationError.invalidPairingPayload("Could not encode clean JPEG proof.")
            }
            let scrubbedData = outData as Data

            // Verify clean output contains zero GPS, EXIF, IPTC, or Apple MakerNote dictionaries.
            if let verifySrc = CGImageSourceCreateWithData(scrubbedData as CFData, nil),
               let verifyProps = CGImageSourceCopyPropertiesAtIndex(verifySrc, 0, nil) as? [CFString: Any],
               verifyProps[kCGImagePropertyGPSDictionary] != nil
                   || verifyProps[kCGImagePropertyExifDictionary] != nil
                   || verifyProps[kCGImagePropertyIPTCDictionary] != nil
                   || verifyProps[kCGImagePropertyMakerAppleDictionary] != nil
            {
                throw CloakCompanionValidationError.redactionViolation("EXIF/GPS metadata remained after scrub")
            }

            // Run 100% on-device Apple Vision OCR and scan every recognized line with SecretTripwire.
            let ocrLines = try recognizeTextOnDevice(cgImage: cleanCGImage)
            var secretKinds: [String] = []
            var seen = Set<String>()
            for line in ocrLines {
                for match in SecretTripwire.scan(line) where seen.insert(match.kind).inserted {
                    secretKinds.append(match.kind)
                }
            }

            let digestHex = SHA256.hash(data: scrubbedData).map { String(format: "%02x", $0) }.joined()
            let report = CloakPOIDHPreflightReport(
                originalByteCount: imageData.count,
                scrubbedByteCount: scrubbedData.count,
                strippedMetadataKeys: stripped,
                ocrLineCount: ocrLines.count,
                detectedSecretKinds: secretKinds,
                sha256Digest: "sha256:\(digestHex)"
            )
            let preview = UIImage(cgImage: cleanCGImage)
            return ScrubbedArtifact(jpegData: scrubbedData, report: report, previewImage: preview)
        }.value
    }

    private static func recognizeTextOnDevice(cgImage: CGImage) throws -> [String] {
        var lines: [String] = []
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        for obs in request.results ?? [] {
            if let candidate = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines), !candidate.isEmpty {
                lines.append(candidate)
            }
        }
        return lines
    }
}

private struct POIDHCameraPicker: UIViewControllerRepresentable {
    let onImagePicked: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: POIDHCameraPicker
        init(parent: POIDHCameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.92) {
                parent.onImagePicked(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

struct POIDHProofCaptureSheet: View {
    @Environment(CloakCompanionStore.self) private var cloak
    @Environment(RegentPreferences.self) private var preferences
    @Environment(NavigationRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.regentChapter) private var chapter

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var isScrubbing = false
    @State private var scrubbed: POIDHOnDeviceScrubber.ScrubbedArtifact?
    @State private var title = ""
    @State private var bountyID = ""
    @State private var caption = ""
    @State private var isStaging = false
    @State private var errorMessage: String?
    @State private var stagedMessage: String?

    private var isLocalOnlyBlocked: Bool {
        !CloakPOIDHStagePolicy.isDesktopStagingAllowed(policy: preferences.allowedConnections)
    }

    private var textSecretLeakKind: String? {
        SecretTripwire.scan(title).first?.kind
            ?? SecretTripwire.scan(caption).first?.kind
            ?? SecretTripwire.scan(bountyID).first?.kind
    }

    private var canStageToDesktop: Bool {
        guard let scrubbed, scrubbed.report.isSafeToStage else { return false }
        guard textSecretLeakKind == nil else { return false }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard cloak.isPairedAndConfirmed, cloak.supportsWorkOps, !isLocalOnlyBlocked else { return false }
        return !isStaging && router.allowsLiveActions
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: RegentSpacing.sm) {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                            Label("Choose Photo", systemImage: "photo.on.rectangle")
                                .font(.regentSemiBold(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentOnChrome)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(Color.regentChrome, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(isScrubbing || isStaging)

                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                showingCamera = true
                            } label: {
                                Label("Camera", systemImage: "camera.fill")
                                    .font(.regentSemiBold(13, relativeTo: .footnote))
                                    .foregroundStyle(Color.regentChrome)
                                    .frame(maxWidth: .infinity, minHeight: 42)
                                    .background(Color.regentTrack, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isScrubbing || isStaging)
                        }
                    }

                    if isScrubbing {
                        HStack(spacing: RegentSpacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Stripping EXIF/GPS & scanning OCR on-device…")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentTextMuted)
                        }
                    }
                } header: {
                    Text("1. Capture photo (100% on-device)").regentEyebrowStyle(12)
                } footer: {
                    Text("Pixels are re-encoded on your iPhone with all GPS, EXIF, TIFF, IPTC, and camera tags stripped, then scanned offline via Apple Vision OCR for leaked secrets.")
                }

                if let scrubbed {
                    Section {
                        Image(uiImage: scrubbed.previewImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 220)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))

                        RegentHairlines {
                            RegentFactRow(
                                "Metadata stripped",
                                value: scrubbed.report.strippedMetadataKeys.isEmpty ? "Verified clean" : scrubbed.report.strippedMetadataKeys.joined(separator: ", "),
                                mono: true
                            )
                            RegentFactRow(
                                "Payload size",
                                value: "\(ByteFormatters.formatBytes(Int64(scrubbed.report.scrubbedByteCount))) (was \(ByteFormatters.formatBytes(Int64(scrubbed.report.originalByteCount))))",
                                mono: true
                            )
                            RegentFactRow("Vision OCR scan", value: "\(scrubbed.report.ocrLineCount) text lines checked", mono: true)
                            HStack {
                                RegentFactRow("Proof SHA-256", value: "\(scrubbed.report.sha256Digest.prefix(18))…\(scrubbed.report.sha256Digest.suffix(6))", mono: true)
                                RegentCopyButton(scrubbed.report.sha256Digest, style: .icon)
                                    .accessibilityLabel("Copy scrubbed proof SHA-256 digest")
                            }
                        }
                        .textSelection(.enabled)

                        if !scrubbed.report.detectedSecretKinds.isEmpty {
                            Label(
                                "Blocked: OCR detected sensitive content (\(scrubbed.report.detectedSecretKinds.joined(separator: ", "))). Crop or retake the photo before staging.",
                                systemImage: "hand.raised.shield.fill"
                            )
                            .font(.regentBody(13, relativeTo: .footnote))
                            .foregroundStyle(Color.regentError)
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Label("Clean-room preflight verified: 0 secrets detected, 0 GPS/EXIF tags.", systemImage: "checkmark.shield.fill")
                                .font(.regentBody(13, relativeTo: .footnote))
                                .foregroundStyle(Color.regentSuccess)
                        }
                    } header: {
                        Text("2. Clean-room preflight").regentEyebrowStyle(12)
                    }

                    Section {
                        TextField("Proof title (required)", text: Binding(
                            get: { title },
                            set: { title = String($0.prefix(120)) }
                        ))
                        TextField("POIDH bounty ID (optional)", text: Binding(
                            get: { bountyID },
                            set: { bountyID = String($0.prefix(64)) }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        TextField("Short caption (optional)", text: Binding(
                            get: { caption },
                            set: { caption = String($0.prefix(400)) }
                        ), axis: .vertical)
                        .lineLimit(2...4)

                        if let leak = textSecretLeakKind {
                            Label("Blocked: detected sensitive \(leak) in proof text.", systemImage: "hand.raised.shield.fill")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentError)
                        }
                    } header: {
                        Text("3. Proof details").regentEyebrowStyle(12)
                    }

                    Section {
                        if isLocalOnlyBlocked {
                            Label(CloakPOIDHStagePolicy.localOnlyBlockedMessage, systemImage: "lock.iphone")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentWarning)
                        } else if !cloak.isPairedAndConfirmed {
                            Label("Pair Cloak Desktop to stage POIDH drafts directly, or export the scrubbed proof below.", systemImage: "laptopcomputer")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                        } else if !cloak.supportsWorkOps {
                            Label("Update Cloak Desktop to stage POIDH drafts directly. You can still export the scrubbed proof below.", systemImage: "arrow.triangle.2.circlepath")
                                .font(.regentBody(12, relativeTo: .caption))
                                .foregroundStyle(Color.regentTextMuted)
                        }

                        if cloak.isPairedAndConfirmed && cloak.supportsWorkOps {
                            Button {
                                Task { await stageDraft(scrubbed) }
                            } label: {
                                HStack(spacing: RegentSpacing.xs) {
                                    if isStaging { ProgressView().controlSize(.small) }
                                    Image(systemName: "tray.and.arrow.down.fill")
                                    Text(isStaging ? "Staging Draft on Desktop…" : "Stage POIDH Draft on \(cloak.pairedDeviceName)")
                                }
                                .font(.regentSemiBold(14, relativeTo: .callout))
                                .foregroundStyle(Color.regentOnChrome)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(canStageToDesktop ? chapter.key : Color.regentTrack, in: RoundedRectangle(cornerRadius: RegentRadius.chip, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(!canStageToDesktop)
                        }

                        if scrubbed.report.isSafeToStage {
                            ShareLink(
                                item: scrubbed.jpegData,
                                preview: SharePreview(
                                    title.isEmpty ? "Scrubbed POIDH Proof" : title,
                                    image: Image(uiImage: scrubbed.previewImage)
                                )
                            ) {
                                Label("Export Clean Scrubbed JPEG", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }

                if let stagedMessage {
                    Section {
                        Label(stagedMessage, systemImage: "checkmark.seal.fill")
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
            }
            .regentGroupedList(.plain)
            .navigationTitle("POIDH Proof Scrubber")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }.disabled(isStaging)
                }
            }
            .onChange(of: selectedPhotoItem) { _, item in
                guard let item else { return }
                Task { await loadPhotoItem(item) }
            }
            .sheet(isPresented: $showingCamera) {
                POIDHCameraPicker { data in
                    Task { await processRawImageData(data) }
                }
                .ignoresSafeArea()
            }
        }
        .regentSheet(detents: [.large])
    }

    private func loadPhotoItem(_ item: PhotosPickerItem) async {
        errorMessage = nil
        stagedMessage = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = "Could not load selected photo data."
                return
            }
            await processRawImageData(data)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func processRawImageData(_ data: Data) async {
        isScrubbing = true
        errorMessage = nil
        stagedMessage = nil
        defer { isScrubbing = false }
        do {
            scrubbed = try await POIDHOnDeviceScrubber.scrubAndInspect(imageData: data)
        } catch {
            scrubbed = nil
            errorMessage = error.localizedDescription
        }
    }

    private func stageDraft(_ artifact: POIDHOnDeviceScrubber.ScrubbedArtifact) async {
        guard canStageToDesktop else { return }
        isStaging = true
        errorMessage = nil
        stagedMessage = nil
        defer { isStaging = false }
        let req = CloakPOIDHStageProofRequest(
            bountyId: bountyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : bountyID.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            caption: caption.trimmingCharacters(in: .whitespacesAndNewlines),
            sha256Digest: artifact.report.sha256Digest,
            mimeType: "image/jpeg",
            imageBase64: artifact.jpegData.base64EncodedString(),
            ocrLineCount: artifact.report.ocrLineCount,
            strippedMetadataCount: artifact.report.strippedMetadataKeys.count
        )
        do {
            let res = try await cloak.stagePOIDHProof(req, preflight: artifact.report)
            let msg = res.message ?? "Staged scrubbed proof draft on \(cloak.pairedDeviceName)."
            stagedMessage = msg
            router.showToast(msg)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
