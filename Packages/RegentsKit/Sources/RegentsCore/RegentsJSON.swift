import CryptoKit
import Foundation
import os

/// Shared, Swift 6 Sendable JSON codec cache backed by `OSAllocatedUnfairLock`.
/// Eliminates repeated `JSONEncoder` / `JSONDecoder` heap allocations across hot paths.
public enum RegentsJSON {
    private final class State {
        let encoder = JSONEncoder()
        let sortedEncoder: JSONEncoder = {
            let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e
        }()
        let prettySortedEncoder: JSONEncoder = {
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; return e
        }()
        let decoder = JSONDecoder()
        let isoDecoder: JSONDecoder = {
            let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
        }()
        let rfc3339Decoder: JSONDecoder = {
            let d = JSONDecoder()
            d.dateDecodingStrategy = .custom { source in
                let c = try source.singleValueContainer()
                if let date = RegentsTimestamp.parse(try c.decode(String.self)) { return date }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Expected an RFC 3339 date.")
            }
            return d
        }()
    }

    private struct Box<Value>: @unchecked Sendable { let value: Value }
    private static let lock = OSAllocatedUnfairLock()
    private static let state = Box(value: State())

    private static func withState<R>(_ body: (State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(state.value)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try withState { try $0.encoder.encode(value) }
    }

    public static func encodeSortedKeys<T: Encodable>(_ value: T) throws -> Data {
        try withState { try $0.sortedEncoder.encode(value) }
    }

    public static func encodePrettySortedKeys<T: Encodable>(_ value: T) throws -> Data {
        try withState { try $0.prettySortedEncoder.encode(value) }
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try withState { try $0.decoder.decode(type, from: data) }
    }

    public static func decodeISO8601<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try withState { try $0.isoDecoder.decode(type, from: data) }
    }

    public static func decodeRFC3339<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try withState { try $0.rfc3339Decoder.decode(type, from: data) }
    }

    public static func encodeFoundation(_ object: Any, fallback: String = "{}") -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return fallback }
        return text
    }

    public static func decodeFoundationDict(_ text: String) -> [String: Any]? {
        text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

public enum RegentsTimestamp {
    public static func parse(_ value: String?) -> Date? {
        guard let trimmed = value?.trimmedOrNil else { return nil }
        return (try? Date(trimmed, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(trimmed, strategy: .iso8601))
    }

    public static func format(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }
}

public protocol FallbackRawDecodable: RawRepresentable, Decodable where RawValue == String {
    static var fallbackCase: Self { get }
}

public extension FallbackRawDecodable {
    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? Self.fallbackCase
    }
}

extension String {
    var trimmedOrNil: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var isASCIIHex: Bool {
        utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) }
    }

    var isValidTxHashHex: Bool {
        count == 66 && (hasPrefix("0x") || hasPrefix("0X")) && String(dropFirst(2)).isASCIIHex
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    init?(hexString: String) {
        let chars = Array(hexString.utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        for idx in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = Self.hexNibble(chars[idx]), let lo = Self.hexNibble(chars[idx + 1]) else { return nil }
            bytes.append((hi << 4) | lo)
        }
        self.init(bytes)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}

extension SHA256 {
    static func hexDigest(of string: String) -> String { Data(hash(data: Data(string.utf8))).hexString }
}
