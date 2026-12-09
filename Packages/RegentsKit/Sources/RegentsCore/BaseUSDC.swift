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
    public var isZeroAddress: Bool { lowercased == "0x0000000000000000000000000000000000000000" }
    public var isUSDCContract: Bool { lowercased == BaseChain.usdcContract.lowercased() }

    public static func isValid(_ value: String) -> Bool {
        value.count == 42 && (value.hasPrefix("0x") || value.hasPrefix("0X")) && String(value.dropFirst(2)).isASCIIHex
    }

    /// Validates EIP-55 mixed-case checksum when the address contains both uppercase and lowercase hex letters.
    /// All-lowercase and all-uppercase hex addresses pass (no checksum asserted).
    public var hasValidEIP55Checksum: Bool {
        let hex = String(rawValue.dropFirst(2))
        let hasUpper = hex.contains { ("A"..."F").contains($0) }
        let hasLower = hex.contains { ("a"..."f").contains($0) }
        guard hasUpper && hasLower else { return true }
        return Self.eip55Checksummed(hex.lowercased()) == hex
    }

    private static func eip55Checksummed(_ lowercaseHex: String) -> String {
        let hashHex = Keccak256.hash(Data(lowercaseHex.utf8)).map { String(format: "%02x", $0) }.joined()
        var out = ""
        out.reserveCapacity(40)
        for (ch, hashChar) in zip(lowercaseHex, hashHex) {
            if ("a"..."f").contains(ch), let nibble = Int(String(hashChar), radix: 16), nibble >= 8 {
                out.append(ch.uppercased())
            } else {
                out.append(ch)
            }
        }
        return out
    }
}

/// Minimal pure-Swift Keccak-256 (Ethereum / EIP-55, 0x01 domain padding) with zero external dependencies.
enum Keccak256 {
    private static let rc: [UInt64] = [
        0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
        0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
        0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
        0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
        0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
        0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
    ]
    private static let rot: [Int] = [
        0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14,
    ]

    static func hash(_ input: Data) -> [UInt8] {
        let rate = 136
        var state = [UInt64](repeating: 0, count: 25)
        var padded = Array(input)
        padded.append(0x01)
        while (padded.count % rate) != rate - 1 { padded.append(0x00) }
        padded.append(0x80)

        for blockStart in stride(from: 0, to: padded.count, by: rate) {
            for i in 0 ..< (rate / 8) {
                var lane: UInt64 = 0
                let base = blockStart + i * 8
                for b in 0 ..< 8 { lane |= UInt64(padded[base + b]) << (UInt64(b) * 8) }
                state[i] ^= lane
            }
            keccakF1600(&state)
        }
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0 ..< 4 {
            let lane = state[i]
            for b in 0 ..< 8 { out[i * 8 + b] = UInt8((lane >> (UInt64(b) * 8)) & 0xFF) }
        }
        return out
    }

    private static func keccakF1600(_ s: inout [UInt64]) {
        var c = [UInt64](repeating: 0, count: 5)
        var b = [UInt64](repeating: 0, count: 25)
        for round in 0 ..< 24 {
            for x in 0 ..< 5 { c[x] = s[x] ^ s[x + 5] ^ s[x + 10] ^ s[x + 15] ^ s[x + 20] }
            for x in 0 ..< 5 {
                let t = c[(x + 4) % 5] ^ rol(c[(x + 1) % 5], 1)
                for y in stride(from: 0, to: 25, by: 5) { s[x + y] ^= t }
            }
            for x in 0 ..< 5 {
                for y in 0 ..< 5 {
                    let idx = x + 5 * y
                    b[y + 5 * ((2 * x + 3 * y) % 5)] = rol(s[idx], rot[idx])
                }
            }
            for y in stride(from: 0, to: 25, by: 5) {
                for x in 0 ..< 5 {
                    s[x + y] = b[x + y] ^ ((~b[((x + 1) % 5) + y]) & b[((x + 2) % 5) + y])
                }
            }
            s[0] ^= rc[round]
        }
    }

    private static func rol(_ v: UInt64, _ n: Int) -> UInt64 {
        n == 0 ? v : ((v << UInt64(n)) | (v >> UInt64(64 - n)))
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

    public static func parseUserAmount(_ input: String, locale: Locale = .current, allowZero: Bool = false) -> BaseUSDC? {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$") { trimmed.removeFirst() }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let separator = locale.decimalSeparator ?? "."
        let parts = trimmed.components(separatedBy: separator)
        guard parts.count <= 2, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return parse(parts.joined(separator: "."), allowZero: allowZero)
    }

    public func formattedUserInput(locale: Locale = .current) -> String {
        let separator = locale.decimalSeparator ?? "."
        return separator == "." ? decimalString : decimalString.replacingOccurrences(of: ".", with: separator)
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
