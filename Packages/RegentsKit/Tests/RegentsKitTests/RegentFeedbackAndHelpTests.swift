import CoreGraphics
import Foundation
import ImageIO
import RegentsCore
import Testing
import UniformTypeIdentifiers

@Suite("RegentHelpTopic & Direct Feedback Submitter")
struct RegentFeedbackAndHelpTests {
    private static func makeSamplePNG(width: Int = 32, height: Int = 32) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw RegentFeedbackError.invalidImage(name: "fixture")
        }
        ctx.setFillColor(red: 0.59, green: 0.56, blue: 0.95, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw RegentFeedbackError.invalidImage(name: "fixture")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw RegentFeedbackError.invalidImage(name: "fixture")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw RegentFeedbackError.invalidImage(name: "fixture")
        }
        return out as Data
    }

    @Test("Every RegentHelpTopic provides non-empty contextual guidance and bounded Sentinel active_view tag")
    func helpTopicsCompleteness() {
        #expect(RegentHelpTopic.allCases.count == 18)
        for topic in RegentHelpTopic.allCases {
            #expect(!topic.shortTitle.isEmpty)
            #expect(!topic.title.isEmpty)
            #expect(!topic.subtitle.isEmpty)
            #expect(topic.activeViewTag.hasPrefix("iOS · "))
            #expect(topic.activeViewTag.count <= 80)
            #expect(topic.tips.count >= 2, "Topic \(topic.rawValue) should have at least 2 tips")
            #expect(!topic.offlineNote.isEmpty)
        }
    }

    @Test("RegentFeedbackSubmitter enforces Local-Only, offline, empty, secret tripwire, and max image guards")
    func feedbackValidationGuards() throws {
        let valid = RegentFeedbackSubmission(kind: .feedback, message: "Love the new offline mode!", appVersion: "2.0.0 (23)", activeView: RegentHelpTopic.chat.activeViewTag)

        // 1. Local-Only blocks send
        #expect(throws: RegentFeedbackError.blockedByLocalOnly) {
            _ = try RegentFeedbackSubmitter.buildRequest(valid, allowedConnections: .localOnly, isOnline: true)
        }

        // 2. Airplane Mode fails fast offline
        #expect(throws: RegentFeedbackError.offline) {
            _ = try RegentFeedbackSubmitter.buildRequest(valid, allowedConnections: .cloudAllowed, isOnline: false)
        }

        // 3. Empty message with no screenshot rejected
        let empty = RegentFeedbackSubmission(kind: .feedback, message: "   \n  ", appVersion: "2.0.0 (23)")
        #expect(throws: RegentFeedbackError.emptySubmission) {
            _ = try RegentFeedbackSubmitter.buildRequest(empty, allowedConnections: .cloudAllowed, isOnline: true)
        }

        // 4. Secret tripwire blocks leaked keys and SecretTripwire.scrub cleans them
        let secretMsg = "Hit an error using sk-proj-abcdefghijklmnopqrstuvwxyz123456 on Chat"
        let withSecret = RegentFeedbackSubmission(kind: .bugReport, message: secretMsg, appVersion: "2.0.0 (23)")
        do {
            _ = try RegentFeedbackSubmitter.buildRequest(withSecret, allowedConnections: .cloudAllowed, isOnline: true)
            Issue.record("Expected secretsDetected error")
        } catch let error {
            if case .secretsDetected(let kinds) = error {
                #expect(!kinds.isEmpty)
            } else {
                Issue.record("Expected .secretsDetected, got \(error)")
            }
        }
        let (scrubbed, count) = SecretTripwire.scrub(secretMsg)
        #expect(count == 1)
        #expect(!scrubbed.contains("sk-proj-"))
        let cleanReq = try RegentFeedbackSubmitter.buildRequest(
            RegentFeedbackSubmission(kind: .bugReport, message: scrubbed, appVersion: "2.0.0 (23)"),
            allowedConnections: .cloudAllowed,
            isOnline: true
        )
        #expect(cleanReq.httpMethod == "POST")

        // 5. > 4 images rejected
        let png = try Self.makeSamplePNG()
        let fiveImages = (1...5).map { RegentFeedbackAttachment(filename: "s\($0).png", data: png) }
        #expect(throws: RegentFeedbackError.tooManyImages(max: 4)) {
            _ = try RegentFeedbackSubmitter.buildRequest(
                RegentFeedbackSubmission(kind: .screenshot, message: "", appVersion: "2.0.0 (23)", attachments: fiveImages),
                allowedConnections: .cloudAllowed,
                isOnline: true
            )
        }
    }

    @Test("RegentFeedbackSubmitter builds Sentinel multipart payload with screenshot metadata and decodes receipt / 429")
    func feedbackMultipartAndSubmitLifecycle() async throws {
        let png = try Self.makeSamplePNG()
        let attachment = RegentFeedbackAttachment(filename: "../wallet screen.png", data: png, isCurrentScreen: true)
        let submission = RegentFeedbackSubmission(
            kind: .bugReport,
            message: "Balance banner looks great offline!",
            appVersion: "2.0.0 (23)",
            activeView: RegentHelpTopic.wallet.activeViewTag,
            attachments: [attachment]
        )

        let req = try RegentFeedbackSubmitter.buildRequest(
            submission,
            allowedConnections: .cloudAllowed,
            isOnline: true,
            boundary: "TestBoundary123"
        )
        #expect(req.url == RegentFeedbackSubmitter.productionEndpoint)
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=TestBoundary123")
        #expect(req.value(forHTTPHeaderField: "User-Agent") == "RegentsMobile/2.0.0 (23) (iOS)")

        let bodyString = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
        #expect(bodyString.contains("name=\"kind\"\r\n\r\nbug_report"))
        #expect(bodyString.contains("name=\"platform\"\r\n\r\nios"))
        #expect(bodyString.contains("name=\"active_view\"\r\n\r\niOS · Base Wallet"))
        #expect(bodyString.contains("name=\"image_meta\"\r\n\r\n[{\"is_current_screen\":true}]"))
        #expect(bodyString.contains("name=\"images[]\"; filename=\"wallet_screen.png\""))
        #expect(bodyString.contains("Content-Type: image/png"))

        // Successful 201 receipt decode
        let receipt = try await RegentFeedbackSubmitter.submit(
            submission,
            allowedConnections: .cloudAllowed,
            networkPosture: .onlineWiFi
        ) { request in
            let json = Data(#"{"ok":true,"id":"fb_1234567890abcdef","risk_level":"clean","attachment_count":1,"secrets_redacted":false,"message":"Received"}"#.utf8)
            let resp = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (json, resp)
        }
        #expect(receipt.ok)
        #expect(receipt.id == "fb_1234567890abcdef")
        #expect(receipt.attachmentCount == 1)

        // HTTP 429 rate-limit honors Retry-After
        do {
            _ = try await RegentFeedbackSubmitter.submit(
                submission,
                allowedConnections: .cloudAllowed,
                networkPosture: .onlineWiFi
            ) { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "42"])!
                return (Data(), resp)
            }
            Issue.record("Expected rateLimited error")
        } catch let error {
            #expect(error == .rateLimited(retryAfterSeconds: 42))
        }
    }
}
