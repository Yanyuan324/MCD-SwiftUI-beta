import XCTest
@testable import McdPayKit

final class McdLoginTests: XCTestCase {
    /// AES-128-ECB/PKCS7 values independently produced with Python cryptography.
    func testLoginFieldEncryptionVectors() throws {
        let key = try McdLoginCipher.key(fromHex: "30313233343536373839616263646566")
        XCTAssertEqual(try McdLoginCipher.encryptField("13800138000", key: key),
                       "f1f22b193600433151fad3765add320d")
        XCTAssertEqual(try McdLoginCipher.encryptField("123456", key: key),
                       "0fcf43fcebc5ac8b66c48f5cb7c25b02")
    }

    func testPhoneNormalization() {
        XCTAssertEqual(McdLoginClient.normalizePhone("13800138000"), "13800138000")
        XCTAssertEqual(McdLoginClient.normalizePhone("+86 138 0013 8000"), "13800138000")
        XCTAssertNil(McdLoginClient.normalizePhone("12800138000"))
        XCTAssertNil(McdLoginClient.normalizePhone("1380013800"))
    }

    func testInvalidLoginKeyRejected() {
        XCTAssertThrowsError(try McdLoginCipher.key(fromHex: "00"))
        XCTAssertThrowsError(try McdLoginCipher.key(fromHex: "zz"))
    }
}
