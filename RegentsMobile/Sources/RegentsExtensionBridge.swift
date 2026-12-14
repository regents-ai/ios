import ActivityKit
import Foundation

// MARK: - Dynamic Island & Lock Screen Live Activity Attributes

struct RegentsLiveActivityAttributes: ActivityAttributes, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case modelDownload
        case rampSettlement
        case desktopWork
    }

    struct ContentState: Codable, Hashable, Sendable {
        let subtitle: String
        let progress: Double
        let metricText: String
        let badgeText: String
        let isComplete: Bool
        let isFailed: Bool
    }

    let kind: Kind
    let title: String
    let deepLinkURL: String
}
