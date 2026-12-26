import XCTest
@testable import McdPayKit

final class McdSignerTests: XCTestCase {
    private let material = McdSigningMaterial(
        hmacKeyID: "test-ak", hmacSecret: "test-secret",
        walletAppID: "test-app", walletVersion: "1.2.3", walletSignKey: "test-sign-key"
    )

    /// Same fixed synthetic vectors as EzMcDonalds
    /// `test_v4_matches_previously_verified_implementation_with_synthetic_keys`.
    func testV4SyntheticVectors() throws {
        let headers = ["sid": "synthetic-session", "token": "synthetic-device",
                       "sv": "v4", "v": "test", "ct": "101"]
        let moment = ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!
        let expected: [(String, String)] = [
            ("GET", "f0QciLQ+jMxJW9GBjeJRH1zZopwJTwKnDfW4Di0cBYk="),
            ("POST", "oRxwClwvKFURndFxzKwiBKqAjgRhWq48NN6iOivJBcg="),
            ("PUT", "q6VQYgNpjKVU6+pnuYnDU/xk/v2eS6ma2R1zXsr8sVs="),
        ]
        for (method, signature) in expected {
            let actual = McdV4Signer.sign(
                headers: headers, material: material, moment: moment,
                method: method, path: "/test", query: "a=1", body: Data("{}".utf8)
            )
            XCTAssertEqual(actual.authorization, "hmac-auth-v1#test-ak#\(signature)#hmac-sha256#Thu, 01 Jan 2026 00:00:00 GMT#ct;sid;sv;token;v")
            XCTAssertEqual(actual.hmacDigest, "L1kEC2O3IAWYREI52iyaTzq8XENCWbIxJtclFNq4zQk=")
        }
    }

    func testWalletConsumeVector() {
        let signature = McdV4Signer.walletSignature(
            material: material, timestampMilliseconds: "1700000000000",
            asciiBody: "{\"bizSeqNo\":\"abc-123\"}"
        )
        XCTAssertEqual(signature, "d22aa946e4bfa7e9970ba076ebfa136b2e3079ee12001d69a2b75afcbc02fab6")
    }

    func testQueryEncodingKeepsSortedKeysAndSpacesAsPercent20() {
        let encoded = McdV4Signer.encodedQuery([
            ("source", "0"), ("mcdId", "a b"), ("payId", "p"), ("orderId", "o"),
        ])
        XCTAssertEqual(encoded, "mcdId=a%20b&orderId=o&payId=p&source=0")
    }
}
