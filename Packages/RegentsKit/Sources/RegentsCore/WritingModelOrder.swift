import Foundation

/// A Techtree order. Payment and training state are supplied by the service.
public struct WritingModelOrder: Codable, Equatable, Identifiable, Sendable {
    public enum Stage: String, Codable, Sendable {
        case needsExamples, awaitingPayment, paymentPending
        case queued, training, evaluating, ready, failed, refunded, expired
        case unavailable

        public init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: value) ?? .unavailable
        }
    }

    public struct Quote: Codable, Equatable, Sendable {
        /// Total in USD cents, including any applicable fees and tax.
        public let totalMinor: Int
        public let currency: String
        public let expiresAt: Date

        public init(totalMinor: Int, currency: String, expiresAt: Date) {
            self.totalMinor = totalMinor
            self.currency = currency
            self.expiresAt = expiresAt
        }
    }

    public let id: UUID
    public let handle: String
    public let stage: Stage
    public let quote: Quote?
    private let websiteURL: URL?

    public init(id: UUID, handle: String, stage: Stage, quote: Quote? = nil, websiteURL: URL? = nil) {
        self.id = id
        self.handle = handle
        self.stage = stage
        self.quote = quote
        self.websiteURL = websiteURL
    }

    /// The order can open only its own canonical Techtree page.
    public func verifiedWebsiteURL(on site: WritingModelOrders.Site) -> URL? {
        let prefix = "/techtree/account/orders/"
        if let websiteURL,
           let parts = URLComponents(url: websiteURL, resolvingAgainstBaseURL: false),
           parts.scheme == "https", parts.host == site.rawValue, parts.port == nil,
           parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
           parts.percentEncodedPath.hasPrefix(prefix),
           parts.percentEncodedPath.dropFirst(prefix.count).lowercased() == id.uuidString.lowercased() {
            return websiteURL
        }
        return nil
    }

    public static func normalizedHandle(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        let bytes = handle.utf8
        guard (1...15).contains(bytes.count),
              bytes.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                (97...122).contains($0) || $0 == 95 })
        else { return nil }
        return handle.lowercased()
    }
}

/// The view asks one account-scoped service for drafts and current order state.
public struct WritingModelOrders: Sendable {
    public enum Site: String, Sendable {
        case production = "regents.sh"
        case staging = "regents-staging.fly.dev"
    }

    public let list: @Sendable () async throws -> [WritingModelOrder]
    private let createDraft: @Sendable (String, UUID) async throws -> WritingModelOrder
    private let site: Site

    public init(
        site: Site = .production,
        list: @escaping @Sendable () async throws -> [WritingModelOrder],
        create: @escaping @Sendable (String, UUID) async throws -> WritingModelOrder
    ) {
        self.site = site
        self.list = list
        createDraft = create
    }

    public func create(handle: String, requestID: UUID) async throws -> WritingModelOrder {
        try await createDraft(handle, requestID)
    }

    public func verifiedWebsiteURL(for order: WritingModelOrder) -> URL? {
        order.verifiedWebsiteURL(on: site)
    }
}
