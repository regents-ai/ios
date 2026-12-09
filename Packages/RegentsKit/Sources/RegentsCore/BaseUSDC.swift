import Foundation

public enum BaseChain {
    public static let chainID: UInt64 = 8453
    public static let usdcContract = "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"
    public static let usdcDomainName = "USD Coin"
    public static let usdcDomainVersion = "2"
    public static let usdcDecimals = 6
}

public struct EVMAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init?(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValid(trimmed) else { return nil }
        self.rawValue = trimmed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let valid = Self(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid EVM address: \(raw)")
        }
        self = valid
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var lowercased: String { rawValue.lowercased() }
    public var shortDisplay: String { "\(rawValue.prefix(6))…\(rawValue.suffix(4))" }
    public var description: String { rawValue }

    public static func isValid(_ value: String) -> Bool {
        value.count == 42 && (value.hasPrefix("0x") || value.hasPrefix("0X")) && String(value.dropFirst(2)).isASCIIHex
    }
}

public struct BaseUSDC: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let microUnits: UInt64
    public static let zero = BaseUSDC(microUnits: 0)
    public static let oneDollar = BaseUSDC(microUnits: 1_000_000)

    public init(microUnits: UInt64) { self.microUnits = microUnits }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let raw = try? container.decode(String.self), let units = UInt64(raw) { self.microUnits = units }
        else { self.microUnits = try container.decode(UInt64.self) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(String(microUnits))
    }

    public static func parseUserAmount(_ input: String, locale: Locale) -> BaseUSDC? {
        let separator = locale.decimalSeparator ?? "."
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: separator)
        guard parts.count <= 2, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return parse(parts.joined(separator: "."))
    }

    public static func parse(_ input: String, allowZero: Bool = false) -> BaseUSDC? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("$") { text.removeFirst() }
        if text.contains(",") {
            let decimal = text.components(separatedBy: ".")
            let groups = decimal[0].components(separatedBy: ",")
            guard decimal.count <= 2, groups.count > 1, (1...3).contains(groups[0].count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }),
                  decimal.dropFirst().allSatisfy({ !$0.contains(",") }) else { return nil }
            text = text.replacingOccurrences(of: ",", with: "")
        }
        guard !text.isEmpty, !text.hasPrefix("-") else { return nil }
        let parts = text.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let wholePart = parts[0].isEmpty ? "0" : String(parts[0]), fracPart = parts.count == 2 ? String(parts[1]) : ""
        guard fracPart.count <= 6, wholePart.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              fracPart.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let whole = UInt64(wholePart),
              let frac = UInt64(fracPart + String(repeating: "0", count: 6 - fracPart.count)) else { return nil }
        let (scaled, multOverflow) = whole.multipliedReportingOverflow(by: 1_000_000)
        guard !multOverflow else { return nil }
        let (total, addOverflow) = scaled.addingReportingOverflow(frac)
        guard !addOverflow, allowZero || total > 0 else { return nil }
        return BaseUSDC(microUnits: total)
    }

    public var decimalValue: Decimal { Decimal(microUnits) / 1_000_000 }

    public var decimalString: String {
        let dollars = microUnits / 1_000_000, remainder = microUnits % 1_000_000
        if remainder % 10_000 == 0 { return String(format: "%llu.%02llu", dollars, remainder / 10_000) }
        var frac = String(format: "%06llu", remainder)
        while frac.count > 2 && frac.last == "0" { frac.removeLast() }
        return "\(dollars).\(frac)"
    }

    public var formattedUSD: String {
        "$\(decimalValue.formatted(.number.precision(.fractionLength(2...6))))"
    }
    public static func formatUSD(_ raw: String) -> String {
        parse(raw, allowZero: true)?.formattedUSD ?? "$\(raw)"
    }
    public var rawUnitsString: String { String(microUnits) }
    public var description: String { "\(decimalString) USDC" }
    public static func < (lhs: BaseUSDC, rhs: BaseUSDC) -> Bool { lhs.microUnits < rhs.microUnits }

    public static func sum<S: Sequence>(_ amounts: S) -> BaseUSDC where S.Element == BaseUSDC {
        BaseUSDC(microUnits: amounts.reduce(UInt64(0)) { acc, item in
            let (next, overflow) = acc.addingReportingOverflow(item.microUnits)
            return overflow ? UInt64.max : next
        })
    }

    public func subtractingClamped(_ other: BaseUSDC) -> BaseUSDC {
        microUnits > other.microUnits ? BaseUSDC(microUnits: microUnits - other.microUnits) : .zero
    }
}
