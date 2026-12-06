import Foundation
import RegentsCore
import Testing

@Suite("RegentsExtensions")
struct RegentsExtensionsTests {
    @Test("RegentsWidgetSnapshot round-trips atomically and honors Balance Privacy Shield")
    func widgetSnapshotRoundTripAndPrivacy() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "RegentsWidgetSnapshotTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(RegentsWidgetSnapshot.load(in: dir).isSignedIn == false)
        #expect(RegentsWidgetSnapshot.signedOut.displayBalanceText == "Sign in")

        let visible = RegentsWidgetSnapshot(
            updatedAt: Date(timeIntervalSince1970: 1_765_000_000),
            isSignedIn: true,
            hideBalances: false,
            smartAccountUSDC: "1,248.50",
            totalEcosystemUSDC: "$1,904.00",
            waitingPaymentRequestCount: 2,
            latestRequestSummary: "Treasury Sentinel · $45.00",
            inklingInstalled: true,
            inklingStatusLabel: "On-Device Ready"
        )
        RegentsWidgetSnapshot.save(visible, in: dir)
        let loaded = RegentsWidgetSnapshot.load(in: dir)
        #expect(loaded == visible)
        #expect(loaded.displayBalanceText == "$1,248.50")
        #expect(loaded.displayTotalLine == "Total (with Agents): $1,904.00")
        #expect(loaded.primaryDeepLinkURL.absoluteString == "regentsmobile://requests")

        var shielded = visible
        shielded.hideBalances = true
        shielded.waitingPaymentRequestCount = 0
        RegentsWidgetSnapshot.save(shielded, in: dir)
        let reloaded = RegentsWidgetSnapshot.load(in: dir)
        #expect(reloaded.displayBalanceText == "••••")
        #expect(reloaded.displayTotalLine == "Total (with Agents): ••••")
        #expect(reloaded.primaryDeepLinkURL.absoluteString == "regentsmobile://wallet")
    }

    @Test("RegentsSharedInboxItem persists payload + attachment and cleans up completely")
    func sharedInboxLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "RegentsSharedInboxTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let id = UUID()
        let attachmentName = "\(id.uuidString).pdf"
        let attachmentURL = try #require(RegentsSharedInboxItem.attachmentURL(filename: attachmentName, in: dir))
        try Data("PDF-BYTES".utf8).write(to: attachmentURL)

        let item = RegentsSharedInboxItem(
            id: id,
            createdAt: Date(timeIntervalSince1970: 1_765_000_123),
            promptText: "Summarize privately",
            sharedText: "Quarterly treasury memo",
            sharedURL: "https://regents.sh/docs",
            attachmentFilename: attachmentName,
            attachmentDisplayName: "memo.pdf",
            attachmentKind: .pdf
        )
        try RegentsSharedInboxItem.save(item, in: dir)

        #expect(RegentsSharedInboxItem.pendingIDs(in: dir) == [id])
        let loaded = try #require(RegentsSharedInboxItem.load(id: id, in: dir))
        #expect(loaded == item)
        #expect(FileManager.default.fileExists(atPath: attachmentURL.path))

        RegentsSharedInboxItem.remove(item: loaded, in: dir)
        #expect(RegentsSharedInboxItem.pendingIDs(in: dir).isEmpty)
        #expect(RegentsSharedInboxItem.load(id: id, in: dir) == nil)
        #expect(!FileManager.default.fileExists(atPath: attachmentURL.path))
    }

    @Test("RegentsSharedInboxItem strictly blocks path traversal and hidden filenames")
    func sharedInboxBlocksTraversal() {
        let dir = FileManager.default.temporaryDirectory
        #expect(RegentsSharedInboxItem.attachmentURL(filename: "../secret.txt", in: dir) == nil)
        #expect(RegentsSharedInboxItem.attachmentURL(filename: "/etc/passwd", in: dir) == nil)
        #expect(RegentsSharedInboxItem.attachmentURL(filename: "sub/file.png", in: dir) == nil)
        #expect(RegentsSharedInboxItem.attachmentURL(filename: "a\\b.png", in: dir) == nil)
        #expect(RegentsSharedInboxItem.attachmentURL(filename: ".env", in: dir) == nil)
        #expect(RegentsSharedInboxItem.attachmentURL(filename: "   ", in: dir) == nil)
        #expect(RegentsSharedInboxItem.attachmentURL(filename: "valid-file.jpg", in: dir)?.lastPathComponent == "valid-file.jpg")
    }

    @Test("RegentsDeepLinkRoute parses custom scheme & Universal Links while rejecting spoofed URLs")
    func deepLinkRouteParsing() throws {
        let rampUUID = UUID()
        let shareUUID = UUID()

        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://chat?new=1")!) == .chat(newThread: true))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://chat")!) == .chat(newThread: false))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://requests/req_42")!) == .requests(requestID: "req_42"))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://wallet?rampId=\(rampUUID.uuidString)")!) == .wallet(rampID: rampUUID, openSend: false))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://wallet?action=send")!) == .wallet(rampID: nil, openSend: true))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "regentsmobile://share-inbox/\(shareUUID.uuidString)")!) == .shareInbox(itemID: shareUUID))

        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://regents.sh/techtree/writing/orders/99")!) == .agents(openScreenshots: false))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://regents.sh/mobile/requests/req_99")!) == .requests(requestID: "req_99"))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://regents.sh/onramp-return?rampId=\(rampUUID.uuidString)")!) == .wallet(rampID: rampUUID, openSend: false))
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://regents-mobile-server.fly.dev/onramp-return")!) == .wallet(rampID: nil, openSend: false))

        // Security rejections: spoofed hosts, userinfo, non-443 ports, unallowlisted paths/schemes
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://evil.com/mobile/wallet")!) == nil)
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://user@regents.sh/mobile/wallet")!) == nil)
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://regents.sh:8443/mobile/wallet")!) == nil)
        #expect(RegentsDeepLinkRoute.parse(URL(string: "http://regents.sh/mobile/wallet")!) == nil)
        #expect(RegentsDeepLinkRoute.parse(URL(string: "https://regents.sh/unknown/path")!) == nil)
        #expect(RegentsDeepLinkRoute.parse(URL(string: "javascript://alert(1)")!) == nil)
    }
}
