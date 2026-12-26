import XCTest
@testable import McdPayKit

final class McdSessionRefreshTests: XCTestCase {
    private let original = McdOfficialSession(
        sid: "synthetic-old-session", deviceToken: "synthetic-device",
        meddyId: "synthetic-member", routingId: "synthetic-routing", tid: "synthetic-tid",
        riskDeviceId: "synthetic-risk", ct: "101", v: "7.0.480", language: "cn",
        refreshToken: "synthetic-old-refresh"
    )

    func testAcceptsAtomicRotationForSameMember() throws {
        let payload: [String: Any] = [
            "success": true, "code": 200,
            "data": ["sid": "synthetic-new-session", "refreshToken": "synthetic-new-refresh",
                     "meddyId": "synthetic-member"],
        ]
        let next = try McdSessionRefresher.parse(payload: payload, status: 200, original: original)
        XCTAssertEqual(next.sid, "synthetic-new-session")
        XCTAssertEqual(next.refreshToken, "synthetic-new-refresh")
        XCTAssertEqual(next.deviceToken, original.deviceToken)
        XCTAssertEqual(next.riskDeviceId, original.riskDeviceId)
        XCTAssertEqual(next.v, original.v)
    }

    func testRejectsAnotherMemberAndMalformedCredentials() {
        let wrongMember: [String: Any] = [
            "success": true, "data": ["sid": "new", "refreshToken": "new-refresh", "meddyId": "other"],
        ]
        XCTAssertThrowsError(try McdSessionRefresher.parse(payload: wrongMember, status: 200, original: original))
        for data: [String: Any] in [
            ["sid": "new"], ["refreshToken": "new"], ["sid": "", "refreshToken": "new"],
            ["sid": "new\nHeader", "refreshToken": "new"],
        ] {
            XCTAssertThrowsError(try McdSessionRefresher.parse(
                payload: ["success": true, "data": data], status: 200, original: original
            ))
        }
    }

    func testRejectedHTTPDoesNotProduceCandidate() {
        XCTAssertThrowsError(try McdSessionRefresher.parse(
            payload: ["success": false, "code": "401", "message": "expired"], status: 401, original: original
        ))
    }
}
