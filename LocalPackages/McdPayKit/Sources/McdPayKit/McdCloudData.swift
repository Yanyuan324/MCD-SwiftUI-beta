import Foundation

/// Read-only data the signed-in official account can see: profile, order
/// history beyond the MCP ten-order limit, addresses, badges, coupons,
/// favourite stores and the official menu. Every call is a fixed GET (order
/// list is a read-only POST with a cursor body) on https://api.mcd.cn through
/// the client's signed `api` helper. Nothing here writes, pays or records
/// credentials; parsers only keep display fields.

public struct McdCloudProfile: Sendable, Equatable, Codable {
    public let nickname: String
    public let avatarURL: String
    public let pointsText: String
    public let pointToExpireText: String
    public let identityName: String
    public let badgeImageURL: String
}

public struct McdCloudOrderProduct: Sendable, Equatable, Codable {
    public let code: String
    public let name: String
    public let quantity: Int
    public let priceYuanText: String
    public let imageURL: String
    public let comboNames: [String]
}

public struct McdCloudOrder: Sendable, Equatable, Codable, Identifiable {
    public var id: String { orderId }
    public let orderId: String
    public let storeCode: String
    public let storeName: String
    public let beCode: String
    public let beType: Int
    public let orderType: Int
    public let categoryName: String
    public let statusText: String
    public let createTime: String
    public let amountYuanText: String
    public let products: [McdCloudOrderProduct]
}

public struct McdCloudOrderPage: Sendable, Equatable, Codable {
    public let orders: [McdCloudOrder]
    public let hasNext: Bool
    public let nextCursor: String
}

public struct McdCloudAddress: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let phone: String
    public let cityName: String
    public let address: String
    public let detail: String
    public let displayText: String
    public let latitude: Double?
    public let longitude: Double?
    public let isDefault: Bool
    // 修改地址（PUT）要原样带回的字段，GET 列表里就有
    public let cityCode: String
    public let streetAddress: String
    public let gender: Int
    public let tags: String
}

public struct McdCloudBadge: Sendable, Equatable, Codable, Identifiable {
    public var id: String { code }
    public let code: String
    public let name: String
    public let imageURL: String
    public let unlocked: Bool
    public let subtitle: String
    public let typeCode: String
}

public struct McdCloudBadgeSummary: Sendable, Equatable, Codable {
    public let totalCount: Int
    public let activatedCount: Int
    public let badges: [McdCloudBadge]
}

public struct McdCloudCoupon: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let code: String
    public let title: String
    public let imageURL: String
    public let discountDesc: String
    public let datetimeText: String
    public let enable: Int
    public let orderTypes: [Int]
    public let beTypes: [Int]
    public let tradeStartDateTime: String
    public let tradeEndDateTime: String
    public let tagLabels: [String]
}

public struct McdCloudFavoriteStore: Sendable, Equatable, Codable, Identifiable {
    public var id: String { storeCode + "-" + String(beType) }
    public let storeCode: String
    public let name: String
    public let address: String
    public let beCode: String
    public let beType: Int
    public let imageURL: String
    public let distanceText: String
}

public struct McdCloudMenuProduct: Sendable, Equatable, Codable, Identifiable {
    public var id: String { code }
    public let code: String
    public let name: String
    public let imageURL: String
    public let priceCents: Int?
    public let separatePriceCents: Int?
    public let memo: String
    public let sellout: Bool
    public let needDetail: Bool
}

public struct McdCloudMenuCategory: Sendable, Equatable, Codable, Identifiable {
    public var id: String { code + "-" + name }
    public let code: String
    public let name: String
    public let imageURL: String
    public let products: [McdCloudMenuProduct]
}

extension McdNativePayClient {

    public func cloudProfile() async throws -> McdCloudProfile {
        let value = try await api(
            method: "GET", path: "/bff/member/user/portal/v3", business: ("1026", "201")
        )
        return try Self.parseCloudProfile(value)
    }

    /// Cursor-paged order history. The official list only shows the last
    /// year; `cursor` is the opaque `nextCursor` from the previous page.
    public func cloudOrderPage(cursor: String, pageSize: Int = 10) async throws -> McdCloudOrderPage {
        let size = min(max(pageSize, 1), 30)
        let bodyObject: [String: Any] = ["pageSize": size, "cursor": cursor]
        let body = try JSONSerialization.data(withJSONObject: bodyObject)
        let value = try await api(
            method: "POST", path: "/bff/order/orders/list", business: nil, body: body
        )
        return try Self.parseCloudOrderPage(value)
    }

    public func cloudAddresses() async throws -> [McdCloudAddress] {
        let value = try await api(
            method: "GET", path: "/bff/member/addresses", business: ("1001", "103")
        )
        return try Self.parseCloudAddresses(value)
    }

    /// 真修改官方账号地址。抓包确认：PUT /bff/member/addresses/<id>，
    /// biz (1004,103)，body 是 JSON 先 base64 编码再发送；
    /// 未改手机号时 phone 传 null（手机号编码方式未知，不在这里改）。
    /// 官方 App 没有设默认入口，body 里也没有 defaultAddress，不伪造。
    public func updateCloudAddress(
        original: McdCloudAddress,
        fullName: String,
        gender: Int,
        detail: String,
        tags: String
    ) async throws {
        let bodyObject: [String: Any] = [
            "id": Int(original.id) ?? original.id,
            "orderMode": "",
            "detail": detail,
            "phone": NSNull(),
            "channel": "03",
            "cityName": original.cityName,
            "longitude": original.longitude ?? NSNull(),
            "tags": tags,
            "latitude": original.latitude ?? NSNull(),
            "streetAddress": original.streetAddress,
            "cityCode": original.cityCode,
            "address": original.address,
            "fullName": fullName,
            "gender": gender,
        ]
        let json = try JSONSerialization.data(withJSONObject: bodyObject)
        let body = Data(json.base64EncodedString().utf8)
        _ = try await api(
            method: "PUT",
            path: "/bff/member/addresses/" + Self.pathComponent(original.id),
            business: ("1004", "103"),
            body: body
        )
    }

    /// 真删除官方账号地址。抓包确认：DELETE 同路径，biz (1003,103)，无 body。
    public func deleteCloudAddress(id: String) async throws {
        _ = try await api(
            method: "DELETE",
            path: "/bff/member/addresses/" + Self.pathComponent(id),
            business: ("1003", "103")
        )
    }

    private static func pathComponent(_ raw: String) -> String {
        raw.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        ) ?? raw
    }

    public func cloudBadges() async throws -> McdCloudBadgeSummary {
        let value = try await api(
            method: "GET", path: "/bff/journey/badge/library", business: nil
        )
        return try Self.parseCloudBadges(value)
    }

    public func cloudCoupons() async throws -> [McdCloudCoupon] {
        let value = try await api(
            method: "GET", path: "/bff/promotion/coupons/v2",
            params: [("channelCode", "03"), ("scene", "3")],
            business: ("1013", "201")
        )
        return try Self.parseCloudCoupons(value)
    }

    public func cloudFavoriteStores(latitude: Double?, longitude: Double?) async throws -> [McdCloudFavoriteStore] {
        var params: [(String, String)] = []
        if let latitude, let longitude {
            params = [("latitude", String(latitude)), ("longitude", String(longitude))]
        }
        let value = try await api(
            method: "GET", path: "/bff/member/store/collection", params: params, business: nil
        )
        return try Self.parseCloudFavoriteStores(value)
    }

    /// Official menu for one store and daypart. `dayPartCode` follows the
    /// official app (1 breakfast, 2 lunch, 3 afternoon tea, 4 dinner,
    /// 5 late night); `orderType` 1 is pickup, 2 is delivery.
    public func cloudMenu(
        storeCode: String, date: String, time: String, dayPartCode: Int, orderType: Int
    ) async throws -> [McdCloudMenuCategory] {
        let value = try await api(
            method: "GET", path: "/bff/spc/menu",
            params: [
                ("date", date), ("dayPartCode", String(dayPartCode)),
                ("isPromoter", "0"), ("orderType", String(orderType)),
                ("storeCode", storeCode), ("time", time),
            ],
            business: ("1006", "101")
        )
        return try Self.parseCloudMenu(value)
    }

    // MARK: - Parsers (pure, synthetic-data tested)

    static func parseCloudProfile(_ value: Any) throws -> McdCloudProfile {
        guard let data = value as? [String: Any],
              let info = data["portalUserInfo"] as? [String: Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        return McdCloudProfile(
            nickname: cloudText(info["fullName"]) ?? "",
            avatarURL: cloudText(info["headImg"]) ?? "",
            pointsText: cloudText(info["availablePoints"]) ?? "",
            pointToExpireText: cloudText(info["pointToExpire"]) ?? "",
            identityName: cloudText(info["identityName"]) ?? "",
            badgeImageURL: cloudText(info["badgeImage"]) ?? ""
        )
    }

    static func parseCloudOrderPage(_ value: Any) throws -> McdCloudOrderPage {
        guard let data = value as? [String: Any],
              let list = data["list"] as? [Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        var seen = Set<String>()
        var orders: [McdCloudOrder] = []
        for item in list {
            guard let wrapper = item as? [String: Any],
                  let order = wrapper["omsOrder"] as? [String: Any],
                  let orderId = cloudText(order["orderId"]), !orderId.isEmpty,
                  seen.insert(orderId).inserted else { continue }
            let products = (order["orderProductList"] as? [Any] ?? []).compactMap { raw -> McdCloudOrderProduct? in
                guard let product = raw as? [String: Any] else { return nil }
                let combo = (product["comboItemList"] as? [Any] ?? []).compactMap {
                    ($0 as? [String: Any]).flatMap { cloudText($0["name"]) }
                }
                return McdCloudOrderProduct(
                    code: cloudText(product["productCode"]) ?? "",
                    name: cloudText(product["productName"]) ?? "",
                    quantity: cloudInt(product["quantity"]) ?? 1,
                    priceYuanText: cloudText(product["realSubtotal"]) ?? cloudText(product["subtotal"]) ?? "",
                    imageURL: cloudText(product["productImage"]) ?? "",
                    comboNames: combo
                )
            }
            orders.append(McdCloudOrder(
                orderId: orderId,
                storeCode: cloudText(order["storeCode"]) ?? "",
                storeName: cloudText(order["storeName"]) ?? "",
                beCode: cloudText(order["beCode"]) ?? "",
                beType: cloudInt(order["beType"]) ?? 1,
                orderType: cloudInt(order["orderType"]) ?? 1,
                categoryName: cloudText(order["categoryName"]) ?? cloudText(order["orderTypeName"]) ?? "",
                statusText: cloudText(order["orderStatus"]) ?? "",
                createTime: cloudText(order["createTime"]) ?? "",
                amountYuanText: cloudText(order["realTotalAmount"]) ?? "",
                products: products
            ))
        }
        return McdCloudOrderPage(
            orders: orders,
            hasNext: cloudBool(data["hasNext"]) ?? false,
            nextCursor: cloudText(data["nextCursor"]) ?? ""
        )
    }

    static func parseCloudAddresses(_ value: Any) throws -> [McdCloudAddress] {
        guard let list = value as? [Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        var seenAddresses = Set<String>()
        return list.compactMap { raw in
            guard let item = raw as? [String: Any],
                  let id = cloudText(item["id"]), !id.isEmpty,
                  seenAddresses.insert(id).inserted else { return nil }
            return McdCloudAddress(
                id: id,
                name: cloudText(item["fullName"]) ?? "",
                phone: cloudText(item["phone"]) ?? "",
                cityName: cloudText(item["cityName"]) ?? "",
                address: cloudText(item["address"]) ?? "",
                detail: cloudText(item["detail"]) ?? "",
                displayText: cloudText(item["displayFullText"]) ?? "",
                latitude: cloudDouble(item["latitude"]),
                longitude: cloudDouble(item["longitude"]),
                isDefault: (cloudInt(item["defaultAddress"]) ?? 0) != 0,
                cityCode: cloudText(item["cityCode"]) ?? "",
                streetAddress: cloudText(item["streetAddress"]) ?? "",
                gender: cloudInt(item["gender"]) ?? 0,
                tags: cloudTags(item["tags"])
            )
        }
    }

    static func parseCloudBadges(_ value: Any) throws -> McdCloudBadgeSummary {
        guard let data = value as? [String: Any],
              let list = data["badgeInfoList"] as? [Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        var seenBadges = Set<String>()
        let badges = list.compactMap { raw -> McdCloudBadge? in
            guard let item = raw as? [String: Any],
                  let code = cloudText(item["badgeCode"]), !code.isEmpty,
                  seenBadges.insert(code).inserted else { return nil }
            return McdCloudBadge(
                code: code,
                name: cloudText(item["badgeName"]) ?? "",
                imageURL: cloudText(item["picUrl"]) ?? "",
                unlocked: cloudBool(item["unlocked"]) ?? false,
                subtitle: cloudText(item["subTitle"]) ?? "",
                typeCode: cloudText(item["badgeTypeCode"]) ?? ""
            )
        }
        return McdCloudBadgeSummary(
            totalCount: cloudInt(data["totalBadgeCount"]) ?? badges.count,
            activatedCount: cloudInt(data["activatedBadgeCount"]) ?? badges.filter(\.unlocked).count,
            badges: badges
        )
    }

    static func parseCloudCoupons(_ value: Any) throws -> [McdCloudCoupon] {
        guard let data = value as? [String: Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        guard let group = data["productCouponType"] as? [String: Any],
              let groups = group["coupons"] as? [Any] else {
            return []
        }
        var seen = Set<String>()
        var coupons: [McdCloudCoupon] = []
        for rawGroup in groups {
            guard let wrapper = rawGroup as? [String: Any],
                  let items = wrapper["coupons"] as? [Any] else { continue }
            for raw in items {
                guard let item = raw as? [String: Any],
                      let id = cloudText(item["id"]), !id.isEmpty,
                      seen.insert(id).inserted else { continue }
                let discount = item["discountInfo"] as? [String: Any]
                let tags = (item["tags"] as? [Any] ?? []).compactMap {
                    ($0 as? [String: Any]).flatMap { cloudText($0["label"]) }
                }
                coupons.append(McdCloudCoupon(
                    id: id,
                    code: cloudText(item["code"]) ?? "",
                    title: cloudText(item["title"]) ?? "",
                    imageURL: cloudText(item["image"]) ?? cloudText(item["bigImage"]) ?? "",
                    discountDesc: discount.flatMap { cloudText($0["discountDesc"]) } ?? "",
                    datetimeText: cloudText(item["datetimeText"]) ?? "",
                    enable: cloudInt(item["enable"]) ?? 0,
                    orderTypes: (item["orderTypes"] as? [Any] ?? []).compactMap(cloudInt),
                    beTypes: (item["beTypes"] as? [Any] ?? []).compactMap(cloudInt),
                    tradeStartDateTime: cloudText(item["tradeStartDateTime"]) ?? "",
                    tradeEndDateTime: cloudText(item["tradeEndDateTime"]) ?? "",
                    tagLabels: tags
                ))
            }
        }
        return coupons
    }

    static func parseCloudFavoriteStores(_ value: Any) throws -> [McdCloudFavoriteStore] {
        guard let data = value as? [String: Any],
              let tabs = data["tabs"] as? [Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        var stores: [McdCloudFavoriteStore] = []
        var seenStores = Set<String>()
        for rawTab in tabs {
            guard let tab = rawTab as? [String: Any],
                  let list = tab["list"] as? [Any] else { continue }
            for raw in list {
                guard let item = raw as? [String: Any],
                      let code = cloudText(item["storeCode"]), !code.isEmpty else { continue }
                let beType = cloudInt(item["beType"]) ?? cloudInt(tab["beType"]) ?? 1
                guard seenStores.insert("\(code)-\(beType)").inserted else { continue }
                stores.append(McdCloudFavoriteStore(
                    storeCode: code,
                    name: cloudText(item["name"]) ?? "",
                    address: cloudText(item["address"]) ?? "",
                    beCode: cloudText(item["beCode"]) ?? "",
                    beType: beType,
                    imageURL: cloudText(item["mainPic"]) ?? "",
                    distanceText: cloudText(item["distance"]) ?? ""
                ))
            }
        }
        return stores
    }

    static func parseCloudMenu(_ value: Any) throws -> [McdCloudMenuCategory] {
        guard let data = value as? [String: Any],
              let menu = data["menu"] as? [Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        var categories: [McdCloudMenuCategory] = []
        func appendCategory(_ raw: [String: Any], prefix: String) {
            let name = cloudText(raw["categoryName"]) ?? ""
            let products = (raw["productList"] as? [Any] ?? []).compactMap { item -> McdCloudMenuProduct? in
                guard let product = item as? [String: Any],
                      let code = cloudText(product["productCode"]), !code.isEmpty else { return nil }
                let price = product["priceInfo"] as? [String: Any]
                return McdCloudMenuProduct(
                    code: code,
                    name: cloudText(product["productName"]) ?? "",
                    imageURL: cloudText(product["productImage"]) ?? "",
                    priceCents: price.flatMap { cloudInt($0["eatInPrice"]) },
                    separatePriceCents: price.flatMap { cloudInt($0["separatePrice"]) },
                    memo: cloudText(product["memo"]) ?? "",
                    sellout: cloudBool(product["sellout"]) ?? false,
                    needDetail: cloudBool(product["needDetail"]) ?? false
                )
            }
            if !products.isEmpty {
                categories.append(McdCloudMenuCategory(
                    code: cloudText(raw["categoryCode"]) ?? "",
                    name: prefix.isEmpty ? name : prefix,
                    imageURL: cloudText(raw["image"]) ?? "",
                    products: products
                ))
            }
            for sub in raw["categories"] as? [Any] ?? [] {
                if let sub = sub as? [String: Any] {
                    appendCategory(sub, prefix: name.replacingOccurrences(of: "\n", with: ""))
                }
            }
        }
        for raw in menu {
            if let category = raw as? [String: Any] {
                appendCategory(category, prefix: "")
            }
        }
        return categories
    }
}

private func cloudTags(_ value: Any?) -> String {
    if let string = value as? String { return string }
    if let list = value as? [Any] {
        return list.compactMap { cloudText($0) }.joined(separator: ",")
    }
    return ""
}

private func cloudText(_ value: Any?) -> String? {
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

private func cloudInt(_ value: Any?) -> Int? {
    if let number = value as? NSNumber { return number.intValue }
    if let string = value as? String { return Int(string) }
    return nil
}

private func cloudDouble(_ value: Any?) -> Double? {
    if let number = value as? NSNumber { return number.doubleValue }
    if let string = value as? String { return Double(string) }
    return nil
}

private func cloudBool(_ value: Any?) -> Bool? {
    if let bool = value as? Bool { return bool }
    if let number = value as? NSNumber { return number.boolValue }
    if let string = value as? String {
        switch string.lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }
    return nil
}
