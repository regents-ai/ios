import CryptoKit
import Foundation

/// Constant-time X.509 SubjectPublicKeyInfo (SPKI) SHA-256 pin parser and verifier
/// matching Cloak Desktop's `handoff/companion.go` (`computeCertSPKIPin` / `validSPKIPin`).
///
/// Format: `"sha256/" + base64(SHA256(cert.RawSubjectPublicKeyInfo))`
/// (also accepts `"sha256/" + lowercase-64-hex`).
public enum CloakSPKIPinVerifier {
    public static func isValidPin(_ raw: String) -> Bool {
        decodePinDigest(raw) != nil
    }

    public static func normalizedPin(_ raw: String?) -> String? {
        guard let raw, let digest = decodePinDigest(raw) else { return nil }
        return "sha256/" + digest.base64EncodedString()
    }

    public static func decodePinDigest(_ raw: String) -> Data? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 128 else { return nil }
        if trimmed.lowercased().hasPrefix("sha256/") {
            trimmed = String(trimmed.dropFirst("sha256/".count))
        }
        if trimmed.count == 64, let hexData = Data(hexString: trimmed.lowercased()), hexData.count == 32 {
            return hexData
        }
        if let b64 = Data(base64Encoded: trimmed), b64.count == 32 {
            return b64
        }
        return nil
    }

    /// Computes `"sha256/" + base64(SHA256(RawSubjectPublicKeyInfo))` from a DER-encoded X.509 certificate.
    public static func computeSPKIPin(fromX509CertificateDER certDER: Data) -> String? {
        guard let spkiDER = extractSPKIDER(fromX509CertificateDER: certDER) else { return nil }
        let digest = Data(SHA256.hash(data: spkiDER))
        return "sha256/" + digest.base64EncodedString()
    }

    /// Verifies a DER-encoded X.509 leaf certificate against an expected SPKI pin in constant time.
    public static func verify(certificateDER certDER: Data, expectedPin: String) -> Bool {
        guard let expectedDigest = decodePinDigest(expectedPin),
              let spkiDER = extractSPKIDER(fromX509CertificateDER: certDER)
        else {
            return false
        }
        let actualDigest = Data(SHA256.hash(data: spkiDER))
        guard actualDigest.count == 32, expectedDigest.count == 32 else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(actualDigest, expectedDigest) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    /// Extracts the exact DER-encoded `SubjectPublicKeyInfo` TLV (including tag & length)
    /// from an RFC 5280 X.509 DER certificate (`Certificate -> TBSCertificate -> subjectPublicKeyInfo`).
    public static func extractSPKIDER(fromX509CertificateDER certDER: Data) -> Data? {
        var outer = DERReader(data: certDER)
        guard let certSeq = outer.readElement(expectedTag: 0x30), outer.isAtEnd else { return nil }

        var certBody = DERReader(data: certSeq.content)
        guard let tbsSeq = certBody.readElement(expectedTag: 0x30) else { return nil }

        var tbs = DERReader(data: tbsSeq.content)
        // Optional explicit [0] version tag (0xA0)
        if tbs.peekTag() == 0xA0 {
            guard tbs.readElement(expectedTag: 0xA0) != nil else { return nil }
        }
        // 1. serialNumber (INTEGER 0x02)
        guard tbs.readElement(expectedTag: 0x02) != nil else { return nil }
        // 2. signature (AlgorithmIdentifier SEQUENCE 0x30)
        guard tbs.readElement(expectedTag: 0x30) != nil else { return nil }
        // 3. issuer (Name SEQUENCE 0x30)
        guard tbs.readElement(expectedTag: 0x30) != nil else { return nil }
        // 4. validity (Validity SEQUENCE 0x30)
        guard tbs.readElement(expectedTag: 0x30) != nil else { return nil }
        // 5. subject (Name SEQUENCE 0x30)
        guard tbs.readElement(expectedTag: 0x30) != nil else { return nil }
        // 6. subjectPublicKeyInfo (SEQUENCE 0x30)
        guard let spki = tbs.readElement(expectedTag: 0x30) else { return nil }
        return spki.rawTLV
    }

    private struct DERElement {
        let tag: UInt8
        let rawTLV: Data
        let content: Data
    }

    private struct DERReader {
        private let data: Data
        private var offset: Int

        init(data: Data) {
            self.data = data
            self.offset = data.startIndex
        }

        var isAtEnd: Bool { offset == data.endIndex }

        func peekTag() -> UInt8? {
            guard offset < data.endIndex else { return nil }
            return data[offset]
        }

        mutating func readElement(expectedTag: UInt8) -> DERElement? {
            let start = offset
            guard offset < data.endIndex else { return nil }
            let tag = data[offset]
            guard tag == expectedTag else { return nil }
            offset += 1

            guard offset < data.endIndex else { return nil }
            let firstLen = data[offset]
            offset += 1

            let contentLength: Int
            if firstLen & 0x80 == 0 {
                contentLength = Int(firstLen)
            } else {
                let lenByteCount = Int(firstLen & 0x7F)
                // Reject indefinite length (0) and unreasonably wide lengths (> 4 bytes)
                guard lenByteCount >= 1, lenByteCount <= 4, offset + lenByteCount <= data.endIndex else {
                    return nil
                }
                var length = 0
                for _ in 0 ..< lenByteCount {
                    length = (length << 8) | Int(data[offset])
                    offset += 1
                }
                // Enforce minimal DER length encoding
                guard length >= 128 else { return nil }
                contentLength = length
            }

            guard contentLength >= 0, offset + contentLength <= data.endIndex else { return nil }
            let contentStart = offset
            let contentEnd = offset + contentLength
            offset = contentEnd
            return DERElement(
                tag: tag,
                rawTLV: data[start ..< contentEnd],
                content: data[contentStart ..< contentEnd]
            )
        }
    }
}
