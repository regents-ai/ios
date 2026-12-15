import Foundation

public struct TechtreeUpliftOrder: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let lane: String
    public let offer: String?
    public let state: String
    public let active: Bool
    public let paymentRail: String?
    public let payerWallet: String?
    public let paymentTransactionHash: String?
    public let preferredModel: String?
    public let stage: String?
    public let progressPercent: Int?
    public let verdict: String?
    public let requestedAt: String?
    public let deliveredAt: String?
    public let packageReady: Bool
    public let packageFilename: String?
    public let packageSha256: String?
    public let downloadURL: String?
    public let webDownloadPath: String?
    public let orderURL: String?
    public let fileverseInputURL: String?
    public let fileverseOutputURL: String?

    enum CodingKeys: String, CodingKey {
        case id, title, lane, offer, state, active, stage, verdict
        case paymentRail = "payment_rail"
        case payerWallet = "payer_wallet"
        case paymentTransactionHash = "payment_transaction_hash"
        case preferredModel = "preferred_model"
        case progressPercent = "progress_percent"
        case requestedAt = "requested_at"
        case deliveredAt = "delivered_at"
        case packageReady = "package_ready"
        case packageFilename = "package_filename"
        case packageSha256 = "package_sha256"
        case downloadURL = "download_url"
        case webDownloadPath = "web_download_path"
        case orderURL = "order_url"
        case fileverseInputURL = "fileverse_input_url"
        case fileverseOutputURL = "fileverse_output_url"
    }

    public init(
        id: String,
        title: String,
        lane: String = "skills",
        offer: String? = nil,
        state: String,
        active: Bool = false,
        paymentRail: String? = nil,
        payerWallet: String? = nil,
        paymentTransactionHash: String? = nil,
        preferredModel: String? = nil,
        stage: String? = nil,
        progressPercent: Int? = nil,
        verdict: String? = nil,
        requestedAt: String? = nil,
        deliveredAt: String? = nil,
        packageReady: Bool = false,
        packageFilename: String? = nil,
        packageSha256: String? = nil,
        downloadURL: String? = nil,
        webDownloadPath: String? = nil,
        orderURL: String? = nil,
        fileverseInputURL: String? = nil,
        fileverseOutputURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.lane = lane
        self.offer = offer
        self.state = state
        self.active = active
        self.paymentRail = paymentRail
        self.payerWallet = payerWallet
        self.paymentTransactionHash = paymentTransactionHash
        self.preferredModel = preferredModel
        self.stage = stage
        self.progressPercent = progressPercent
        self.verdict = verdict
        self.requestedAt = requestedAt
        self.deliveredAt = deliveredAt
        self.packageReady = packageReady
        self.packageFilename = packageFilename
        self.packageSha256 = packageSha256
        self.downloadURL = downloadURL
        self.webDownloadPath = webDownloadPath
        self.orderURL = orderURL
        self.fileverseInputURL = fileverseInputURL
        self.fileverseOutputURL = fileverseOutputURL
    }

    public var paymentRailLabel: String {
        switch paymentRail {
        case "base_x402": return "Base x402"
        case "tempo_mpp": return "Tempo MPP"
        case "arc_direct": return "Arc USDC"
        case "stripe_checkout": return "Card"
        case let other? where !other.isEmpty: return other
        default: return "Techtree"
        }
    }

    public var statusSummary: String {
        if let stage, !stage.isEmpty {
            if let verdict, !verdict.isEmpty, state == "delivered" {
                return "\(stage) · \(verdict)"
            }
            return stage
        }
        return state.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

public struct TechtreeUpliftDownloadedPackage: Equatable, Sendable {
    public let orderId: String
    public let fileURL: URL
    public let filename: String
    public let sha256: String
    public let sizeBytes: Int

    public init(orderId: String, fileURL: URL, filename: String, sha256: String, sizeBytes: Int) {
        self.orderId = orderId
        self.fileURL = fileURL
        self.filename = filename
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
    }
}

public struct TechtreeUpliftOrders: Sendable {
    public let list: @Sendable () async throws -> [TechtreeUpliftOrder]
    private let downloadImpl: @Sendable (String, String?, String?, URL?) async throws -> TechtreeUpliftDownloadedPackage
    private let site: WritingModelOrders.Site

    public init(
        site: WritingModelOrders.Site = .production,
        list: @escaping @Sendable () async throws -> [TechtreeUpliftOrder],
        download: @escaping @Sendable (String, String?, String?, URL?) async throws -> TechtreeUpliftDownloadedPackage
    ) {
        self.site = site
        self.list = list
        self.downloadImpl = download
    }

    public func downloadPackage(
        orderId: String,
        expectedSha256: String? = nil,
        preferredFilename: String? = nil,
        destinationDirectory: URL? = nil
    ) async throws -> TechtreeUpliftDownloadedPackage {
        try await downloadImpl(orderId, expectedSha256, preferredFilename, destinationDirectory)
    }

    public var accountURL: URL {
        URL(string: "https://\(site.rawValue)/account")!
    }
}
