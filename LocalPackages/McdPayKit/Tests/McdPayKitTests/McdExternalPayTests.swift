import XCTest
@testable import McdPayKit

final class McdExternalPayTests: XCTestCase {
    func testWeChatChannelPayDataDecoding() throws {
        let json = """
        {"appid":"wx-test","partnerid":"123","prepayid":"wx-prepay","package":"Sign=WXPay","noncestr":"nonce","timestamp":"1700000000","sign":"ABCDEF"}
        """
        let value = try JSONDecoder().decode(McdWeChatPayRequest.self, from: Data(json.utf8))
        XCTAssertEqual(value.appID, "wx-test")
        XCTAssertEqual(value.partnerID, "123")
        XCTAssertEqual(value.prepayID, "wx-prepay")
        XCTAssertEqual(value.packageValue, "Sign=WXPay")
        XCTAssertEqual(value.nonceStr, "nonce")
        XCTAssertEqual(value.timestamp, "1700000000")
        XCTAssertEqual(value.sign, "ABCDEF")
    }

    /// Synthetic fields only. Confirms sorted keys and RFC3986 encoding of the
    /// signed Alipay parameters, including URL and base64 characters.
    func testAlipayOrderInfoEncoding() {
        let payload = McdAlipayAppPayPayload(
            appID: "2021000000000000", bizContent: "{\"out_trade_no\":\"x y\"}",
            charset: "UTF-8", format: "json", method: "alipay.trade.app.pay",
            notifyURL: "https://example.test/n?x=1", sign: "ab+cd/==",
            signType: "RSA2", timestamp: "2026-01-01 00:00:00", version: "1.0"
        )
        XCTAssertEqual(
            payload.orderInfo,
            "app_id=2021000000000000&biz_content=%7B%22out_trade_no%22%3A%22x%20y%22%7D&charset=UTF-8&format=json&method=alipay.trade.app.pay&notify_url=https%3A%2F%2Fexample.test%2Fn%3Fx%3D1&sign=ab%2Bcd%2F%3D%3D&sign_type=RSA2&timestamp=2026-01-01%2000%3A00%3A00&version=1.0"
        )
    }

    func testOfficialChannelRawValues() {
        XCTAssertEqual(McdExternalChannel.alipay.rawValue, "ALI")
        XCTAssertEqual(McdExternalChannel.wechat.rawValue, "WX")
    }
}
