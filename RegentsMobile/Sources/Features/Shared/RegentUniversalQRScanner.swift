@preconcurrency import AVFoundation
import CoreImage
import PhotosUI
import RegentsCore
import SwiftUI
import UIKit
import VisionKit

struct RegentUniversalQRScannerSheet: View {
    let title: String
    let subtitle: String
    let autoConfirm: Bool
    let onScan: (RegentUniversalQR) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.regentChapter) private var chapter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var cameraAuthorization: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var torchEnabled = false
    @State private var showingManualEntry = false
    @State private var manualInput = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isDecodingPhoto = false
    @State private var detectedQR: RegentUniversalQR?
    @State private var hasConfirmed = false
    @State private var scanError: String?
    @State private var scanTicks = 0

    init(
        title: String = "Scan QR Code",
        subtitle: String = "Sign in to regents.sh, pair Cloak Desktop, connect an agent, or send Base USDC.",
        autoConfirm: Bool = false,
        onScan: @escaping (RegentUniversalQR) -> Void
    ) {
        self.title = title; self.subtitle = subtitle; self.autoConfirm = autoConfirm; self.onScan = onScan
    }

    private var hasCameraHardware: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return AVCaptureDevice.default(for: .video) != nil
        #endif
    }

    private var supportsVisionKitScanner: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        #endif
    }

    private var canScanLive: Bool { hasCameraHardware && supportsVisionKitScanner && cameraAuthorization == .authorized }

    private var supportsTorch: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return AVCaptureDevice.default(for: .video)?.hasTorch ?? false
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.regentBg.ignoresSafeArea()
                if canScanLive { liveCameraSurface } else { fallbackSurface }

                VStack(spacing: RegentSpacing.md) {
                    if canScanLive { supportedKindsStrip.padding(.top, RegentSpacing.sm) }
                    Spacer(minLength: 0)
                    if let detectedQR {
                        detectedConfirmationCard(detectedQR).transition(RegentMotion.transition(reduceMotion: reduceMotion))
                    } else {
                        if let scanError { errorBanner(scanError).transition(RegentMotion.transition(reduceMotion: reduceMotion)) }
                        if canScanLive { cameraActionDock }
                    }
                }
                .padding(.horizontal, RegentSpacing.md).padding(.bottom, RegentSpacing.lg)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Close") { setTorch(false); dismiss() }
                    RegentHelpButton(topic: .trioSetup)
                }
                if canScanLive && supportsTorch {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { setTorch(!torchEnabled) } label: {
                            Image(systemName: torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                                .foregroundStyle(torchEnabled ? chapter.key : Color.regentChrome)
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(torchEnabled ? "Turn off flashlight" : "Turn on flashlight")
                    }
                }
            }
            .task { await requestCameraAccessIfNeeded() }
            .onChange(of: scenePhase) { _, next in
                if next == .active {
                    cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
                } else {
                    setTorch(false)
                }
            }
            .onDisappear { setTorch(false) }
            .onChange(of: selectedPhoto) { _, item in guard let item else { return }; Task { await decodePhotoItem(item) } }
            .regentFastSheet(isPresented: $showingManualEntry, heightFraction: 0.65) { manualEntrySheet }
            .sensoryFeedback(.success, trigger: scanTicks)
        }.regentSheet()
    }

    private var liveCameraSurface: some View {
        let shouldPauseCamera = detectedQR != nil || showingManualEntry || isDecodingPhoto || hasConfirmed
        return ZStack {
            VisionKitQRScannerView(isPaused: shouldPauseCamera) { handleRawPayload($0, fromLiveCamera: true) }.ignoresSafeArea()
            if detectedQR == nil {
                QRViewfinderReticle(accent: chapter.key, reduceMotion: reduceMotion).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private var fallbackSurface: some View {
        let decoding = isDecodingPhoto
        return ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                VStack(spacing: RegentSpacing.sm) {
                    Image(systemName: hasCameraHardware ? "camera.fill" : "qrcode.viewfinder").font(.regentIconLarge).foregroundStyle(chapter.key)
                        .frame(width: 56, height: 56).background(Color.regentTintFill(chapter.key), in: Circle()).accessibilityHidden(true)
                    Text(fallbackHeadline).font(.regentDisplay(22, relativeTo: .title2)).foregroundStyle(.regentText)
                        .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    Text(fallbackDescription).font(.regentBody(15, relativeTo: .body)).foregroundStyle(Color.regentTextMuted)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity).padding(.top, RegentSpacing.lg)

                VStack(alignment: .leading, spacing: RegentSpacing.sm) {
                    Text("Works with").regentEyebrowStyle(13)
                    RegentHairlines {
                        RegentFactRow("regents.sh", value: "Web sign-in & device link")
                        RegentFactRow("Cloak Desktop", value: "macOS, Windows & Linux pairing invite")
                        RegentFactRow("Aztec · zk.money", value: "Revolut zkTLS preview handoff")
                        RegentFactRow("Agents", value: "One-time SIWA pairing code")
                        RegentFactRow("Base Wallet", value: "0x address or EIP-681 USDC request")
                    }
                }.regentCard()

                VStack(spacing: RegentSpacing.sm) {
                    if hasCameraHardware && (cameraAuthorization == .denied || cameraAuthorization == .restricted) {
                        Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: {
                            Label("Open Camera Settings", systemImage: "gearshape")
                        }.buttonStyle(RegentPrimaryButtonStyle())
                    }
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        HStack(spacing: RegentSpacing.compact) {
                            if decoding { ProgressView().tint(Color.regentOnChrome) }
                            else { Image(systemName: "photo.on.rectangle").font(.regentIconMedium) }
                            Text(decoding ? "Reading QR from Photo…" : "Choose QR from Photos")
                        }
                    }.buttonStyle(RegentPrimaryButtonStyle()).disabled(decoding)
                    Button { pasteFromClipboard() } label: { Label("Paste QR Link or Address", systemImage: "doc.on.clipboard") }.buttonStyle(RegentSecondaryButtonStyle())
                    Button { showingManualEntry = true } label: { Label("Enter Code or URI Manually", systemImage: "keyboard") }.buttonStyle(RegentSecondaryButtonStyle())
                }
            }.padding(.horizontal, RegentSpacing.md).padding(.bottom, RegentSpacing.bottomClearance)
        }.regentBackdrop(.glows)
    }

    private var fallbackHeadline: String {
        if !hasCameraHardware || !supportsVisionKitScanner { return "Import or paste a QR code" }
        return (cameraAuthorization == .denied || cameraAuthorization == .restricted) ? "Camera access is turned off" : "Preparing camera"
    }

    private var fallbackDescription: String {
        if !hasCameraHardware || !supportsVisionKitScanner {
            return "Live camera scanning is available on supported iPhone hardware. You can pick a QR screenshot from Photos or paste any Regents, Cloak, agent, or Base payment link."
        }
        return (cameraAuthorization == .denied || cameraAuthorization == .restricted)
            ? "Enable Camera access in Settings to scan live QR codes, or import a screenshot from Photos below." : subtitle
    }

    private var supportedKindsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.compact) {
                kindPill("regents.sh", symbol: "person.badge.key"); kindPill("Cloak Desktop", symbol: "desktopcomputer")
                kindPill("Aztec", symbol: "lock.shield")
                kindPill("Agent", symbol: "cpu"); kindPill("Base USDC", symbol: "arrow.up.right.circle")
            }.padding(.horizontal, RegentSpacing.xxs)
        }.accessibilityElement(children: .ignore).accessibilityLabel("Supports regents.sh sign-in, Cloak Desktop, Aztec zk.money handoffs, agent pairing, and Base USDC payments.")
    }

    private func kindPill(_ title: String, symbol: String) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: symbol).font(.regentIconSmallMedium).foregroundStyle(chapter.key)
            Text(title).font(.regentMedium(12, relativeTo: .caption)).foregroundStyle(Color.regentChrome)
        }.padding(.horizontal, RegentSpacing.sm).padding(.vertical, RegentSpacing.xs).background(Color.regentScrim, in: Capsule())
    }

    private var cameraActionDock: some View {
        let decoding = isDecodingPhoto
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: RegentSpacing.compact)) : AnyLayout(HStackLayout(spacing: RegentSpacing.compact))
        return VStack(spacing: RegentSpacing.sm) {
            Text(subtitle).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentProse).multilineTextAlignment(.center)
                .padding(.horizontal, RegentSpacing.cardInset).padding(.vertical, RegentSpacing.compact)
                .background(Color.regentScrim, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
            layout {
                PhotosPicker(selection: $selectedPhoto, matching: .images) { QRDockPill(title: decoding ? "Reading…" : "Photos", symbol: "photo.on.rectangle") }
                    .buttonStyle(RegentPressScaleButtonStyle()).disabled(decoding)
                Button { pasteFromClipboard() } label: { QRDockPill(title: "Paste", symbol: "doc.on.clipboard") }.buttonStyle(RegentPressScaleButtonStyle())
                Button { showingManualEntry = true } label: { QRDockPill(title: "Enter", symbol: "keyboard") }.buttonStyle(RegentPressScaleButtonStyle())
            }
        }
    }

    private func detectedConfirmationCard(_ qr: RegentUniversalQR) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            HStack(alignment: .top, spacing: RegentSpacing.cardInset) {
                Image(systemName: qr.systemSymbol).font(.regentIconLarge).foregroundStyle(chapter.key)
                    .frame(width: 44, height: 44).background(Color.regentTintFill(chapter.key), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    Text(qr.kindLabel).regentEyebrowStyle(12)
                    Text(qr.summaryTitle).font(.regentDisplay(18, relativeTo: .headline)).foregroundStyle(Color.regentChrome).fixedSize(horizontal: false, vertical: true)
                    Text(qr.summarySubtitle).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentTextMuted).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: RegentSpacing.compact) {
                Button("Continue") { confirmAndDismiss(qr) }.buttonStyle(RegentPrimaryButtonStyle())
                Button("Scan Again") { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { detectedQR = nil; scanError = nil } }
                    .buttonStyle(RegentSecondaryButtonStyle())
            }
        }.regentCard()
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill").font(.regentIconMedium).foregroundStyle(Color.regentWarning).accessibilityHidden(true)
            Text(message).font(.regentBody(13, relativeTo: .footnote)).foregroundStyle(Color.regentProse).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { scanError = nil } } label: {
                Image(systemName: "xmark").font(.regentIconSmallBold).foregroundStyle(Color.regentTextMuted).frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("Dismiss scan error")
        }
        .padding(.leading, RegentSpacing.md).padding(.trailing, RegentSpacing.xxs).padding(.vertical, RegentSpacing.compact)
        .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
    }

    private var manualEntrySheet: some View {
        NavigationStack {
            Form {
                RegentSection("Paste or Type Payload") {
                    TextField("regents.sh link, Cloak invite, SIWA code, or 0x…", text: $manualInput, axis: .vertical)
                        .font(.regentMono(13, relativeTo: .footnote)).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().lineLimit(3...6).accessibilityLabel("QR link, pairing code, or Base address")
                }
                RegentSection {
                    Button("Parse & Continue") { let c = manualInput; showingManualEntry = false; handleRawPayload(c) }
                        .buttonStyle(RegentPrimaryButtonStyle()).listRowInsets(RegentListInsets.buttonRow)
                        .listRowBackground(Color.clear).disabled(manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.regentGroupedList(.plain).navigationTitle("Enter QR Payload").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("Cancel") { showingManualEntry = false }
                        RegentHelpButton(topic: .trioSetup)
                    }
                }
        }.regentSheet(detents: [.medium, .large])
    }

    // MARK: - Actions (AVCaptureDevice Permissions, Torch, Photo & Payload Handling)

    private func requestCameraAccessIfNeeded() async {
        guard hasCameraHardware else { return }
        let current = AVCaptureDevice.authorizationStatus(for: .video); cameraAuthorization = current
        if current == .notDetermined { cameraAuthorization = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied }
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                scanError = "Your clipboard is empty. Copy a link, code, or Base address first."
            }
            return
        }
        handleRawPayload(text)
    }

    private func decodePhotoItem(_ item: PhotosPickerItem) async {
        isDecodingPhoto = true; defer { isDecodingPhoto = false; selectedPhoto = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { scanError = "Couldn’t read the selected photo."; return }
            guard let payload = await Self.detectQRPayloadOffMain(from: data) else {
                withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { scanError = "No QR code was found in that photo." }
                return
            }
            handleRawPayload(payload)
        } catch { scanError = error.localizedDescription }
    }

    @concurrent
    private static func detectQRPayloadOffMain(from imageData: Data) async -> String? {
        guard let ciImage = CIImage(data: imageData) else { return nil }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        for case let qr as CIQRCodeFeature in detector?.features(in: ciImage) ?? [] {
            if let message = qr.messageString?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty { return message }
        }
        return nil
    }

    private func handleRawPayload(_ raw: String, fromLiveCamera: Bool = false) {
        guard !hasConfirmed else { return }
        if fromLiveCamera && (detectedQR != nil || showingManualEntry || isDecodingPhoto) { return }
        guard detectedQR == nil else { return }
        do {
            let parsed = try RegentUniversalQR.parse(raw); scanTicks += 1; RegentHapticEngine.shared.playSignatureLock()
            if autoConfirm { confirmAndDismiss(parsed) } else {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) { scanError = nil; detectedQR = parsed }
            }
        } catch { withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) { scanError = error.localizedDescription } }
    }

    private func confirmAndDismiss(_ qr: RegentUniversalQR) {
        guard !hasConfirmed else { return }
        hasConfirmed = true
        detectedQR = qr
        setTorch(false)
        onScan(qr)
        dismiss()
    }

    private func setTorch(_ on: Bool) {
        #if !targetEnvironment(simulator)
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { torchEnabled = false; return }
        do { try device.lockForConfiguration(); device.torchMode = on ? .on : .off; device.unlockForConfiguration(); torchEnabled = on }
        catch { torchEnabled = false }
        #else
        torchEnabled = false
        #endif
    }
}

private struct QRDockPill: View {
    let title, symbol: String
    var body: some View {
        Label(title, systemImage: symbol).font(.regentSemiBold(14, relativeTo: .callout))
            .foregroundStyle(Color.regentChrome).frame(maxWidth: .infinity, minHeight: 48).background(Color.regentScrim, in: Capsule())
    }
}

private struct QRViewfinderReticle: View {
    let accent: Color; let reduceMotion: Bool
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width * 0.68, 260)
            ZStack {
                ReticleCornersShape().stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)).frame(width: side, height: side)
                if !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { context in
                        let phase = 0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2.2)
                        Capsule().fill(accent).frame(width: side - RegentSpacing.lg, height: RegentSpacing.xxxs)
                            .opacity(RegentOpacity.edgeFlare).offset(y: (phase - 0.5) * (side - RegentSpacing.lg))
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ReticleCornersShape: Shape {
    func path(in rect: CGRect) -> Path {
        let arm = min(rect.width, rect.height) * 0.16; var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + arm)); p.addLine(to: CGPoint(x: rect.minX, y: rect.minY)); p.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))
        p.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))
        p.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY)); p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - arm))
        return p
    }
}

private struct VisionKitQRScannerView: UIViewControllerRepresentable {
    let isPaused: Bool; let onDetect: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onDetect: onDetect) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                           isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: true)
        vc.delegate = context.coordinator; try? vc.startScanning(); return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        context.coordinator.onDetect = onDetect
        if isPaused { if vc.isScanning { vc.stopScanning() } } else if !vc.isScanning { try? vc.startScanning() }
    }

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        if vc.isScanning { vc.stopScanning() }; vc.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onDetect: (String) -> Void
        init(onDetect: @escaping (String) -> Void) { self.onDetect = onDetect }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) { emitFirstQR(from: addedItems) }
        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) { emitFirstQR(from: [item]) }
        private func emitFirstQR(from items: [RecognizedItem]) {
            for case .barcode(let barcode) in items {
                if let payload = barcode.payloadStringValue, !payload.isEmpty { onDetect(payload); return }
            }
        }
    }
}
