import XCTest
@testable import McdPayKit

final class McdCloudDataTests: XCTestCase {
    func testProfileParser() throws {
        let profile = try McdNativePayClient.parseCloudProfile([
            "portalUserInfo": [
                "fullName": "测试昵称", "headImg": "https://example.com/a.png",
                "availablePoints": "100.5", "pointToExpire": "10",
                "identityName": "积分会员", "badgeImage": "https://example.com/b.png",
            ],
        ])
        XCTAssertEqual(profile.nickname, "测试昵称")
        XCTAssertEqual(profile.pointsText, "100.5")
    }

    func testOrderPageParserDedupesAndKeepsCursor() throws {
        let order: [String: Any] = ["omsOrder": [
            "orderId": "ORDER1", "storeCode": "10001", "storeName": "测试餐厅",
            "beType": "2", "orderType": "2", "orderStatus": "已完成",
            "createTime": "2026-01-01 12:00:00", "realTotalAmount": "29.9",
            "orderProductList": [[
                "productCode": "9900000001", "productName": "测试套餐", "quantity": 1,
                "realSubtotal": "29.9", "productImage": "https://example.com/p.png",
                "comboItemList": [["name": "测试汉堡"]],
            ]],
        ]]
        let page = try McdNativePayClient.parseCloudOrderPage([
            "list": [order, order], "hasNext": true, "nextCursor": "CURSOR",
        ])
        XCTAssertEqual(page.orders.count, 1)
        XCTAssertEqual(page.orders[0].beType, 2)
        XCTAssertEqual(page.orders[0].products[0].comboNames, ["测试汉堡"])
        XCTAssertTrue(page.hasNext)
        XCTAssertEqual(page.nextCursor, "CURSOR")
    }

    func testAddressBadgeCouponFavoriteParsers() throws {
        let addresses = try McdNativePayClient.parseCloudAddresses([[
            "id": "A1", "fullName": "测试", "phone": "13800000000",
            "cityName": "测试市", "address": "测试路", "detail": "1号",
            "latitude": 1.5, "longitude": 2.5, "defaultAddress": 1,
        ]])
        XCTAssertEqual(addresses.count, 1)
        XCTAssertTrue(addresses[0].isDefault)

        let badges = try McdNativePayClient.parseCloudBadges([
            "totalBadgeCount": 2, "activatedBadgeCount": 1,
            "badgeInfoList": [[
                "badgeCode": "B1", "badgeName": "徽章", "picUrl": "https://example.com/b.png",
                "unlocked": true, "subTitle": "2026.01.01点亮", "badgeTypeCode": "T1",
            ]],
        ])
        XCTAssertEqual(badges.activatedCount, 1)
        XCTAssertTrue(badges.badges[0].unlocked)

        let coupons = try McdNativePayClient.parseCloudCoupons([
            "productCouponType": ["coupons": [["coupons": [[
                "id": "C1", "code": "CODE", "title": "测试券",
                "image": "https://example.com/c.png", "enable": 1,
                "orderTypes": [1, 2], "beTypes": [1],
                "discountInfo": ["discountDesc": "9.9元"],
            ]]]]],
        ])
        XCTAssertEqual(coupons.count, 1)
        XCTAssertEqual(coupons[0].discountDesc, "9.9元")

        let stores = try McdNativePayClient.parseCloudFavoriteStores([
            "tabs": [["beType": 1, "list": [[
                "storeCode": "10001", "name": "测试餐厅", "address": "测试路1号",
                "beCode": "BE1", "beType": 1, "mainPic": "https://example.com/s.png",
            ]]]],
        ])
        XCTAssertEqual(stores.count, 1)
        XCTAssertEqual(stores[0].storeCode, "10001")
    }

    func testMenuParserFlattensSubcategories() throws {
        let categories = try McdNativePayClient.parseCloudMenu([
            "menu": [[
                "categoryCode": "1", "categoryName": "系列",
                "categories": [[
                    "categoryCode": "2", "categoryName": "单品",
                    "productList": [[
                        "productCode": "521000", "productName": "测试堡",
                        "productImage": "https://example.com/m.png",
                        "priceInfo": ["eatInPrice": 1300, "separatePrice": 1500],
                        "sellout": false, "needDetail": true,
                    ]],
                ]],
            ]],
        ])
        XCTAssertEqual(categories.count, 1)
        XCTAssertEqual(categories[0].name, "系列")
        XCTAssertEqual(categories[0].products[0].priceCents, 1300)
    }
}
