import Foundation

/// Base mainnet chain constants. Base USDC is the canonical payment rail for Regents Mobile.
public enum BaseChain {
    public static let chainID: UInt64 = 8453
    public static let usdcContract = "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"
    public static let usdcDomainName = "USD Coin"
    public static let usdcDomainVersion = "2"
    public static let usdcDecimals = 6
}

/// Validated 20-byte EVM address (`0x` + 40 ASCII hex characters).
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
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid EVM address: \(raw)"
            )
        }
        self = valid
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var lowercased: String { rawValue.lowercased() }

    public var shortDisplay: String {
        "\(rawValue.prefix(6))…\(rawValue.suffix(4))"
    }

    public var description: String { rawValue }

    public static func isValid(_ value: String) -> Bool {
        guard value.count == 42, value.hasPrefix("0x") || value.hasPrefix("0X") else {
            return false
        }
        return value.dropFirst(2).utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
        }
    }
}

/// Exact 6-decimal Base USDC value stored in integer micro-units (`$1.00 == 1_000_000`)
/// to prevent binary floating-point rounding drift in payment flows.
public struct BaseUSDC: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let microUnits: UInt64

    public static let zero = BaseUSDC(microUnits: 0)
    public static let oneDollar = BaseUSDC(microUnits: 1_000_000)

    public init(microUnits: UInt64) {
        self.microUnits = microUnits
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let raw = try? container.decode(String.self), let units = UInt64(raw) {
            self.microUnits = units
        } else {
            self.microUnits = try container.decode(UInt64.self)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(String(microUnits))
    }

    /// Text entered on the decimal keypad has no grouping separators. Reject pasted
    /// grouping instead of interpreting a decimal in the wrong locale as a larger payment.
    public static func parseUserAmount(_ input: String, locale: Locale) -> BaseUSDC? {
        let separator = locale.decimalSeparator ?? "."
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.components(separatedBy: separator)
        guard parts.count <= 2, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return nil
        }
        return parse(parts.joined(separator: "."))
    }

    /// Parses a human decimal string such as `"5"`, `"$12.50"`, or `"0.000001"`.
    /// Rejects negatives, >6 decimal places, non-ASCII digits, or overflow.
    public static func parse(_ input: String, allowZero: Bool = false) -> BaseUSDC? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("$") { text.removeFirst() }
        if text.contains(",") {
            let decimal = text.components(separatedBy: ".")
            let groups = decimal[0].components(separatedBy: ",")
            guard decimal.count <= 2, groups.count > 1, (1...3).contains(groups[0].count),
                  groups.dropFirst().allSatisfy({ $0.count == 3 }),
                  decimal.dropFirst().allSatisfy({ !$0.contains(",") })
            else { return nil }
            text = text.replacingOccurrences(of: ",", with: "")
        }
        guard !text.isEmpty, !text.hasPrefix("-") else { return nil }

        let parts = text.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }

        let wholePart = parts[0].isEmpty ? "0" : String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : ""
        guard fracPart.count <= 6,
              wholePart.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              fracPart.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
              let whole = UInt64(wholePart)
        else {
            return nil
        }

        let paddedFrac = fracPart + String(repeating: "0", count: 6 - fracPart.count)
        guard let frac = UInt64(paddedFrac) else { return nil }
        let (scaled, multOverflow) = whole.multipliedReportingOverflow(by: 1_000_000)
        guard !multOverflow else { return nil }
        let (total, addOverflow) = scaled.addingReportingOverflow(frac)
        guard !addOverflow else { return nil }
        if !allowZero && total == 0 { return nil }
        return BaseUSDC(microUnits: total)
    }

    public var decimalValue: Decimal {
        Decimal(microUnits) / 1_000_000
    }

    /// Plain decimal string without currency sign (e.g. `"5.00"`, `"0.125"`).
    public var decimalString: String {
        let dollars = microUnits / 1_000_000
        let remainder = microUnits % 1_000_000
        let subCents = remainder % 10_000
        if subCents == 0 {
            let cents = remainder / 10_000
            return String(format: "%llu.%02llu", dollars, cents)
        }
        var frac = String(format: "%06llu", remainder)
        while frac.count > 2 && frac.last == "0" {
            frac.removeLast()
        }
        return "\(dollars).\(frac)"
    }

    public var formattedUSD: String { "$\(decimalString)" }
    public var rawUnitsString: String { String(microUnits) }
    public var description: String { "\(decimalString) USDC" }

    public static func < (lhs: BaseUSDC, rhs: BaseUSDC) -> Bool {
        lhs.microUnits < rhs.microUnits
    }

    /// Sums multiple Base USDC amounts in exact micro-units, saturating cleanly on UInt64 overflow.
    public static func sum<S: Sequence>(_ amounts: S) -> BaseUSDC where S.Element == BaseUSDC {
        var total: UInt64 = 0
        for item in amounts {
            let (next, overflow) = total.addingReportingOverflow(item.microUnits)
            total = overflow ? UInt64.max : next
        }
        return BaseUSDC(microUnits: total)
    }

    /// Returns `self - other` clamped at zero (never underflows).
    public func subtractingClamped(_ other: BaseUSDC) -> BaseUSDC {
        microUnits > other.microUnits ? BaseUSDC(microUnits: microUnits - other.microUnits) : .zero
    }
}
