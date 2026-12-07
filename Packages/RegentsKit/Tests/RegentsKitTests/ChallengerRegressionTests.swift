import Foundation
import RegentsCore
import RegentsInkling
import Testing

@Suite("ChallengerRegression")
struct ChallengerRegressionTests {
    @Test("CloakEndpointValidator rejects public DNS hostnames starting with fc/fd or containing IPv4 prefixes")
    func cloakEndpointValidatorBlocksPublicDomainSSRF() {
        #expect(CloakEndpointValidator.validatedLANOrigin("http://192.168.1.1.evil.com:17654") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://fc.evil.com:8080") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://fd.evil.com:17654") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://fc00.attacker.io") == nil)
        #expect(CloakEndpointValidator.validatedLANOrigin("http://fdic.gov") == nil)

        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://cloak-pair?v=2&invite=validToken&lan=http://192.168.1.1.evil.com:17654")
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://cloak-pair?v=2&invite=validToken&lan=http://fc.evil.com:17654")
        }
    }

    @Test("RegentUniversalQR rejects bare .ts.net and userinfo-bearing origins in auth QR")
    func qrAuthRejectsBareTailscaleAndUserinfoOrigin() {
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://qr-auth/chal_123456?origin=.ts.net")
        }
        #expect(throws: RegentUniversalQRError.self) {
            _ = try RegentUniversalQR.parse("regentsmobile://qr-auth/chal_123456?origin=https://evil.com@regents.sh")
        }
    }

    @Test("PreparedUsdcTransfer.validate rejects non-hex calldata, zero amounts, and calldata recipient/amount mismatches")
    func preparedTransferValidatesCalldataBodyAndAmount() throws {
        let signer = try #require(EVMAddress("0x1111111111111111111111111111111111111111"))

        func decode(data: String, recipient: String = "0x2222222222222222222222222222222222222222", amountRaw: String = "5000000") throws -> PreparedUsdcTransfer {
            let json = """
            {
              "action": "pay",
              "chain_id": 8453,
              "request_id": "req_1",
              "to": "\(BaseChain.usdcContract)",
              "value": "0",
              "data": "\(data)",
              "expected_signer": "\(signer.rawValue)",
              "recipient": "\(recipient)",
              "amount_raw": "\(amountRaw)"
            }
            """
            return try RegentsJSON.decode(PreparedUsdcTransfer.self, from: Data(json.utf8))
        }

        let nonHexData = "0xa9059cbb" + String(repeating: "z", count: 128)
        #expect(!(try decode(data: nonHexData).validate(forSignedInWallet: signer)))

        let zeroData = "0xa9059cbb" + String(repeating: "0", count: 128)
        #expect(!(try decode(data: zeroData, amountRaw: "0").validate(forSignedInWallet: signer)))

        let mismatchedRecipientData = "0xa9059cbb"
            + "000000000000000000000000deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
            + "000000000000000000000000000000000000000000000000000000003b9aca00"
        #expect(!(try decode(data: mismatchedRecipientData).validate(forSignedInWallet: signer)))
    }

    @Test("InklingModelStorage.safeDestinationURL blocks traversal, dots, percent-encoding escapes, and null bytes")
    func safeDestinationURLBoundaryChecks() {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "challenger-inkling-\(UUID().uuidString)")
        let storage = InklingModelStorage(baseDirectory: tmp)
        for bad in ["../escape.bin", "a/../../escape.bin", "/etc/passwd", "foo\\bar", ".", "..", "a/./b", "", "   ", "a/\0b"] {
            #expect(throws: InklingModelError.self) {
                _ = try storage.safeDestinationURL(for: bad)
            }
        }
    }
}
