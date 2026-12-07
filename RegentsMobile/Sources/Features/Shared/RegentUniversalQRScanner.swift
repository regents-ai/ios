@preconcurrency import AVFoundation
import CoreImage
import PhotosUI
import RegentsCore
import SwiftUI
import UIKit
import VisionKit

/// Native Universal QR Scanner supporting all four Regents QR families:
/// regents.sh sign-in/link, Cloak Mac pairing (LAN + Tailscale), Agent pairing, and Base USDC payments.
/// Uses VisionKit `DataScannerViewController` when supported, falls back to AVFoundation camera capture,
/// and provides Simulator/preview, Photos library, and clipboard/manual entry fallbacks.
struct RegentUniversalQRScannerSheet: View {
    let title: String
    let subtitle: String
    let autoConfirm: Bool
    let onScan: (RegentUniversalQR) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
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
    @State private var scanError: String?
    @State private var scanTicks = 0

    init(
        title: String = "Scan QR Code",
        subtitle: String = "Sign in to regents.sh, pair Cloak on Mac, connect an agent, or send Base USDC.",
        autoConfirm: Bool = false,
        onScan: @escaping (RegentUniversalQR) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.autoConfirm = autoConfirm
        self.onScan = onScan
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

    private var supportsTorch: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard let device = AVCaptureDevice.default(for: .video) else { return false }
        return device.hasTorch
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.regentBg.ignoresSafeArea()

                if hasCameraHardware && cameraAuthorization == .authorized {
                    liveCameraSurface
                } else {
                    fallbackSurface
                }

                VStack(spacing: RegentSpacing.md) {
                    if hasCameraHardware && cameraAuthorization == .authorized {
                        supportedKindsStrip
                            .padding(.top, RegentSpacing.sm)
                    }

                    Spacer(minLength: 0)

                    if let detectedQR {
                        detectedConfirmationCard(detectedQR)
                            .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                    } else {
                        if let scanError {
                            errorBanner(scanError)
                                .transition(RegentMotion.transition(reduceMotion: reduceMotion))
                        }
                        if hasCameraHardware && cameraAuthorization == .authorized {
                            cameraActionDock
                        }
                    }
                }
                .padding(.horizontal, RegentSpacing.md)
                .padding(.bottom, RegentSpacing.lg)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        setTorch(false)
                        dismiss()
                    }
                }
                if hasCameraHardware && cameraAuthorization == .authorized && supportsTorch {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            toggleTorch()
                        } label: {
                            Image(systemName: torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                                .foregroundStyle(torchEnabled ? chapter.key : Color.regentChrome)
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(torchEnabled ? "Turn off flashlight" : "Turn on flashlight")
                    }
                }
            }
            .task {
                await requestCameraAccessIfNeeded()
            }
            .onDisappear {
                setTorch(false)
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                Task { await decodePhotoItem(item) }
            }
            .sheet(isPresented: $showingManualEntry) {
                manualEntrySheet
            }
            .sensoryFeedback(.success, trigger: scanTicks)
        }
        .regentSheet()
    }

    // MARK: - Live Camera Surface

    private var liveCameraSurface: some View {
        ZStack {
            if supportsVisionKitScanner {
                VisionKitQRScannerView(isPaused: detectedQR != nil) { payload in
                    handleRawPayload(payload)
                }
                .ignoresSafeArea()
            } else {
                AVFoundationQRScannerView(isPaused: detectedQR != nil) { payload in
                    handleRawPayload(payload)
                }
                .ignoresSafeArea()
            }

            if detectedQR == nil {
                QRViewfinderReticle(accent: chapter.key, reduceMotion: reduceMotion)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Simulator / Permission Fallback Surface

    private var fallbackSurface: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RegentSpacing.lg) {
                VStack(spacing: RegentSpacing.sm) {
                    Image(systemName: hasCameraHardware ? "camera.fill" : "qrcode.viewfinder")
                        .font(.regentIconLarge)
                        .foregroundStyle(chapter.key)
                        .frame(width: 56, height: 56)
                        .background(Color.regentTintFill(chapter.key), in: Circle())
                        .accessibilityHidden(true)

                    Text(fallbackHeadline)
                        .font(.regentDisplay(22, relativeTo: .title2))
                        .foregroundStyle(.regentText)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text(fallbackDescription)
                        .font(.regentBody(15, relativeTo: .body))
                        .foregroundStyle(Color.regentTextMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, RegentSpacing.lg)

                supportedKindsGrid

                VStack(spacing: RegentSpacing.sm) {
                    if hasCameraHardware && (cameraAuthorization == .denied || cameraAuthorization == .restricted) {
                        Button {
                            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                openURL(settingsURL)
                            }
                        } label: {
                            Label("Open Camera Settings", systemImage: "gearshape")
                        }
                        .buttonStyle(RegentPrimaryButtonStyle())
                    }

                    let decoding = isDecodingPhoto
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        HStack(spacing: RegentSpacing.compact) {
                            if decoding {
                                ProgressView()
                                    .tint(Color.regentOnChrome)
                            } else {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.regentIconMedium)
                            }
                            Text(decoding ? "Reading QR from Photo…" : "Choose QR from Photos")
                        }
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .disabled(decoding)

                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label("Paste QR Link or Address", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())

                    Button {
                        showingManualEntry = true
                    } label: {
                        Label("Enter Code or URI Manually", systemImage: "keyboard")
                    }
                    .buttonStyle(RegentSecondaryButtonStyle())
                }
            }
            .padding(.horizontal, RegentSpacing.md)
            .padding(.bottom, RegentSpacing.bottomClearance)
        }
        .regentBackdrop(.glows)
    }

    private var fallbackHeadline: String {
        if !hasCameraHardware {
            return "Import or paste a QR code"
        }
        switch cameraAuthorization {
        case .denied, .restricted:
            return "Camera access is turned off"
        default:
            return "Preparing camera"
        }
    }

    private var fallbackDescription: String {
        if !hasCameraHardware {
            return "Live camera scanning is available on iPhone. You can pick a QR screenshot from Photos or paste any Regents, Cloak, agent, or Base payment link."
        }
        switch cameraAuthorization {
        case .denied, .restricted:
            return "Enable Camera access in Settings to scan live QR codes, or import a screenshot from Photos below."
        default:
            return subtitle
        }
    }

    // MARK: - Camera Dock & Supported Kinds

    private var supportedKindsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: RegentSpacing.compact) {
                kindPill("regents.sh", symbol: "person.badge.key")
                kindPill("Cloak Mac", symbol: "desktopcomputer")
                kindPill("Agent", symbol: "cpu")
                kindPill("Base USDC", symbol: "arrow.up.right.circle")
            }
            .padding(.horizontal, RegentSpacing.xxs)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Supports regents.sh sign-in, Cloak on Mac, agent pairing, and Base USDC payments.")
    }

    private var supportedKindsGrid: some View {
        VStack(alignment: .leading, spacing: RegentSpacing.sm) {
            Text("Works with")
                .regentEyebrowStyle(13)
            RegentHairlines {
                RegentFactRow("regents.sh", value: "Web sign-in & device link")
                RegentFactRow("Cloak on Mac", value: "LAN + Tailscale pairing invite")
                RegentFactRow("Agents", value: "One-time SIWA pairing code")
                RegentFactRow("Base Wallet", value: "0x address or EIP-681 USDC request")
            }
        }
        .regentCard()
    }

    private func kindPill(_ title: String, symbol: String) -> some View {
        HStack(spacing: RegentSpacing.xs) {
            Image(systemName: symbol)
                .font(.regentIconSmallMedium)
                .foregroundStyle(chapter.key)
            Text(title)
                .font(.regentMedium(12, relativeTo: .caption))
                .foregroundStyle(Color.regentChrome)
        }
        .padding(.horizontal, RegentSpacing.sm)
        .padding(.vertical, RegentSpacing.xs)
        .background(Color.regentScrim, in: Capsule())
    }

    private var cameraActionDock: some View {
        VStack(spacing: RegentSpacing.sm) {
            Text(subtitle)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentProse)
                .multilineTextAlignment(.center)
                .padding(.horizontal, RegentSpacing.cardInset)
                .padding(.vertical, RegentSpacing.compact)
                .background(Color.regentScrim, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))

            let stacked = typeSize.isAccessibilitySize
            let dockLayout = stacked
                ? AnyLayout(VStackLayout(spacing: RegentSpacing.compact))
                : AnyLayout(HStackLayout(spacing: RegentSpacing.compact))

            let decoding = isDecodingPhoto
            dockLayout {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(decoding ? "Reading…" : "Photos", systemImage: "photo.on.rectangle")
                        .font(.regentSemiBold(14, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.regentScrim, in: Capsule())
                }
                .buttonStyle(RegentPressScaleButtonStyle())
                .disabled(decoding)

                Button {
                    pasteFromClipboard()
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(.regentSemiBold(14, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.regentScrim, in: Capsule())
                }
                .buttonStyle(RegentPressScaleButtonStyle())

                Button {
                    showingManualEntry = true
                } label: {
                    Label("Enter", systemImage: "keyboard")
                        .font(.regentSemiBold(14, relativeTo: .callout))
                        .foregroundStyle(Color.regentChrome)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.regentScrim, in: Capsule())
                }
                .buttonStyle(RegentPressScaleButtonStyle())
            }
        }
    }

    // MARK: - Confirmation Card & Error Banner

    private func detectedConfirmationCard(_ qr: RegentUniversalQR) -> some View {
        VStack(alignment: .leading, spacing: RegentSpacing.md) {
            HStack(alignment: .top, spacing: RegentSpacing.cardInset) {
                Image(systemName: qr.systemSymbol)
                    .font(.regentIconLarge)
                    .foregroundStyle(chapter.key)
                    .frame(width: 44, height: 44)
                    .background(Color.regentTintFill(chapter.key), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: RegentSpacing.xxs) {
                    Text(qr.kindLabel)
                        .regentEyebrowStyle(12)
                    Text(qr.summaryTitle)
                        .font(.regentDisplay(18, relativeTo: .headline))
                        .foregroundStyle(Color.regentChrome)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(qr.summarySubtitle)
                        .font(.regentBody(13, relativeTo: .footnote))
                        .foregroundStyle(Color.regentTextMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: RegentSpacing.compact) {
                Button("Continue") {
                    confirmAndDismiss(qr)
                }
                .buttonStyle(RegentPrimaryButtonStyle())

                Button("Scan Again") {
                    withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                        detectedQR = nil
                        scanError = nil
                    }
                }
                .buttonStyle(RegentSecondaryButtonStyle())
            }
        }
        .regentCard()
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: RegentSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.regentIconMedium)
                .foregroundStyle(Color.regentWarning)
                .accessibilityHidden(true)
            Text(message)
                .font(.regentBody(13, relativeTo: .footnote))
                .foregroundStyle(Color.regentProse)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                    scanError = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.regentIconSmallBold)
                    .foregroundStyle(Color.regentTextMuted)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Dismiss scan error")
        }
        .padding(.leading, RegentSpacing.md)
        .padding(.trailing, RegentSpacing.xxs)
        .padding(.vertical, RegentSpacing.compact)
        .background(Color.regentSurface, in: RoundedRectangle(cornerRadius: RegentRadius.card, style: .continuous))
    }

    // MARK: - Manual Entry Sheet

    private var manualEntrySheet: some View {
        NavigationStack {
            Form {
                RegentSection("Paste or Type Payload") {
                    TextField("regents.sh link, Cloak invite, SIWA code, or 0x…", text: $manualInput, axis: .vertical)
                        .font(.regentMono(13, relativeTo: .footnote))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(3...6)
                        .accessibilityLabel("QR link, pairing code, or Base address")
                }

                RegentSection {
                    Button("Parse & Continue") {
                        let candidate = manualInput
                        showingManualEntry = false
                        handleRawPayload(candidate)
                    }
                    .buttonStyle(RegentPrimaryButtonStyle())
                    .listRowInsets(RegentListInsets.buttonRow)
                    .listRowBackground(Color.clear)
                    .disabled(manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .regentGroupedList(.plain)
            .navigationTitle("Enter QR Payload")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingManualEntry = false }
                }
            }
        }
        .regentSheet(detents: [.medium, .large])
    }

    // MARK: - Actions

    private func requestCameraAccessIfNeeded() async {
        guard hasCameraHardware else { return }
        let current = AVCaptureDevice.authorizationStatus(for: .video)
        cameraAuthorization = current
        if current == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthorization = granted ? .authorized : .denied
        }
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else {
            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                scanError = "Your clipboard is empty. Copy a link, code, or Base address first."
            }
            return
        }
        handleRawPayload(text)
    }

    private func decodePhotoItem(_ item: PhotosPickerItem) async {
        isDecodingPhoto = true
        defer {
            isDecodingPhoto = false
            selectedPhoto = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                scanError = "Couldn’t read the selected photo."
                return
            }
            guard let payload = await Self.detectQRPayloadOffMain(from: data) else {
                withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                    scanError = "No QR code was found in that photo."
                }
                return
            }
            handleRawPayload(payload)
        } catch {
            scanError = error.localizedDescription
        }
    }

    @concurrent
    private static func detectQRPayloadOffMain(from imageData: Data) async -> String? {
        guard let ciImage = CIImage(data: imageData) else { return nil }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) ?? []
        for feature in features {
            if let qr = feature as? CIQRCodeFeature,
               let message = qr.messageString?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty
            {
                return message
            }
        }
        return nil
    }

    private func handleRawPayload(_ raw: String) {
        guard detectedQR == nil else { return }
        do {
            let parsed = try RegentUniversalQR.parse(raw)
            scanTicks += 1
            RegentHapticEngine.shared.playSignatureLock()
            if autoConfirm {
                confirmAndDismiss(parsed)
            } else {
                withAnimation(RegentMotion.animation(RegentMotion.standard, reduceMotion: reduceMotion)) {
                    scanError = nil
                    detectedQR = parsed
                }
            }
        } catch {
            withAnimation(RegentMotion.animation(RegentMotion.snappy, reduceMotion: reduceMotion)) {
                scanError = error.localizedDescription
            }
        }
    }

    private func confirmAndDismiss(_ qr: RegentUniversalQR) {
        setTorch(false)
        onScan(qr)
        dismiss()
    }

    private func toggleTorch() {
        setTorch(!torchEnabled)
    }

    private func setTorch(_ on: Bool) {
        #if !targetEnvironment(simulator)
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            torchEnabled = false
            return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            torchEnabled = on
        } catch {
            torchEnabled = false
        }
        #else
        torchEnabled = false
        #endif
    }
}

// MARK: - Viewfinder Reticle (Reduce Motion Safe)

private struct QRViewfinderReticle: View {
    let accent: Color
    let reduceMotion: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width * 0.68, 260)
            ZStack {
                ReticleCornersShape()
                    .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(width: side, height: side)

                if !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { context in
                        let phase = 0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2.2)
                        let yOffset = (phase - 0.5) * (side - RegentSpacing.lg)
                        Capsule()
                            .fill(accent)
                            .frame(width: side - RegentSpacing.lg, height: RegentSpacing.xxxs)
                            .opacity(RegentOpacity.edgeFlare)
                            .offset(y: yOffset)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ReticleCornersShape: Shape {
    func path(in rect: CGRect) -> Path {
        let arm = min(rect.width, rect.height) * 0.16
        var path = Path()

        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        // Top-right
        path.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))

        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - arm))

        return path
    }
}

// MARK: - VisionKit DataScanner Bridge

private struct VisionKitQRScannerView: UIViewControllerRepresentable {
    let isPaused: Bool
    let onDetect: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetect: onDetect)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.onDetect = onDetect
        if isPaused {
            if controller.isScanning { controller.stopScanning() }
        } else {
            if !controller.isScanning { try? controller.startScanning() }
        }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        if controller.isScanning { controller.stopScanning() }
        controller.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onDetect: (String) -> Void

        init(onDetect: @escaping (String) -> Void) {
            self.onDetect = onDetect
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            emitFirstQR(from: addedItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            emitFirstQR(from: [item])
        }

        private func emitFirstQR(from items: [RecognizedItem]) {
            for item in items {
                if case .barcode(let barcode) = item,
                   let payload = barcode.payloadStringValue,
                   !payload.isEmpty
                {
                    onDetect(payload)
                    return
                }
            }
        }
    }
}

// MARK: - AVFoundation Camera Fallback Bridge

private struct AVFoundationQRScannerView: UIViewControllerRepresentable {
    let isPaused: Bool
    let onDetect: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDetect: onDetect)
    }

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onDetect = { payload in
            context.coordinator.onDetect(payload)
        }
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        context.coordinator.onDetect = onDetect
        controller.setPaused(isPaused)
    }

    @MainActor
    final class Coordinator {
        var onDetect: (String) -> Void
        init(onDetect: @escaping (String) -> Void) {
            self.onDetect = onDetect
        }
    }

    @MainActor
    final class ScannerController: UIViewController {
        var onDetect: ((String) -> Void)?

        private let session = AVCaptureSession()
        private let metadataRelay = MetadataRelay()
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var configured = false
        private var paused = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = UIColor(Color.regentBg)
            metadataRelay.onPayload = { [weak self] payload in
                Task { @MainActor [weak self] in
                    guard let self, !self.paused else { return }
                    self.onDetect?(payload)
                }
            }
            configureSessionIfNeeded()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            startSessionIfReady()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            stopSession()
        }

        func setPaused(_ isPaused: Bool) {
            paused = isPaused
            if isPaused {
                stopSession()
            } else {
                startSessionIfReady()
            }
        }

        private func configureSessionIfNeeded() {
            guard !configured else { return }
            configured = true

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input)
            else { return }

            session.beginConfiguration()
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(metadataRelay, queue: DispatchQueue.global(qos: .userInitiated))
                if output.availableMetadataObjectTypes.contains(.qr) {
                    output.metadataObjectTypes = [.qr]
                }
            }
            session.commitConfiguration()

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            previewLayer = layer
        }

        private func startSessionIfReady() {
            guard !paused, !session.isRunning else { return }
            let captureSession = session
            DispatchQueue.global(qos: .userInitiated).async {
                captureSession.startRunning()
            }
        }

        private func stopSession() {
            guard session.isRunning else { return }
            let captureSession = session
            DispatchQueue.global(qos: .userInitiated).async {
                captureSession.stopRunning()
            }
        }
    }

    private final class MetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        var onPayload: (@Sendable (String) -> Void)?

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  readable.type == .qr,
                  let payload = readable.stringValue,
                  !payload.isEmpty
            else { return }
            onPayload?(payload)
        }
    }
}
