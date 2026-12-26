import SwiftUI

struct OrderProduct {
    let name: String
    let code: String
    let quantity: Int
    let price: Double?
    let image: String
    let comboLines: [String]
}

struct OrderInfo {
    let raw: JSONValue
    let orderId: String
    let storeName: String
    let storeCode: String
    let beCode: String
    let status: String
    let createTime: String
    let isDelivery: Bool
    let deliveryStatus: String
    let amount: Double?
    let products: [OrderProduct]
    let category: String
    var totalCount: Int { products.reduce(0) { $0 + $1.quantity } }
    var tagText: String { isDelivery ? "麦乐送" : "到店取餐" }
    var isPendingPay: Bool { status.contains("待支付") || status.contains("未支付") || status.contains("待付款") }
}

func yuanText(_ v: Double?) -> String {
    guard let v else { return "" }
    let yuan = v >= 1000 ? v / 100 : v
    if yuan == yuan.rounded() { return String(format: "¥%.0f", yuan) }
    return String(format: "¥%.1f", yuan)
}


func normalizeImageURL(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return "" }
    if s.hasPrefix("//") { s = "https:" + s }
    else if s.hasPrefix("http://") { s = "https://" + String(s.dropFirst(7)) }
    else if s.hasPrefix("/") { s = "https://menu-img.mcd.cn" + s }
    else if !s.hasPrefix("http") && (s.contains("/") || s.hasSuffix(".png") || s.hasSuffix(".jpg") || s.hasSuffix(".jpeg") || s.hasSuffix(".webp")) {
        s = "https://menu-img.mcd.cn/" + s
    }
    return s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
}

func findImageURL(_ value: JSONValue, depth: Int = 0) -> String {
    guard depth < 4 else { return "" }
    switch value {
    case .object(let d):
        for (k, v) in d {
            let key = k.lowercased()
            if key.contains("image") || key.contains("pic") || key.contains("img") || key.contains("photo") || key.contains("thumbnail") {
                if case .string(let s) = v, !s.isEmpty { return normalizeImageURL(s) }
                let nested = findImageURL(v, depth: depth + 1)
                if !nested.isEmpty { return nested }
            }
        }
        for v in d.values {
            let nested = findImageURL(v, depth: depth + 1)
            if !nested.isEmpty { return nested }
        }
        return ""
    case .array(let a):
        for v in a {
            let nested = findImageURL(v, depth: depth + 1)
            if !nested.isEmpty { return nested }
        }
        return ""
    default:
        return ""
    }
}

func cachedMealImage(code: String) -> String {
    guard !code.isEmpty else { return "" }
    let cache = UserDefaults.standard.dictionary(forKey: "mealImageCache") as? [String: String] ?? [:]
    return cache[code] ?? ""
}

func parseOrderProducts(_ d: JSONValue) -> [OrderProduct] {
    let list = d.dict["orderProductList"]?.list
        ?? d.dict["productList"]?.list
        ?? d.dict["items"]?.list
        ?? []
    return list.compactMap { item in
        let name = item.str(["productName", "mealName", "name", "title"])
        guard !name.isEmpty else { return nil }
        var lines: [String] = []
        let combos = item.dict["comboItemList"]?.list ?? []
        for c in combos {
            let cn = c.str(["productName", "mealName", "name", "title"])
            if cn.isEmpty { continue }
            let q = Int(c.field(["quantity", "count", "num"])?.number ?? 1)
            let mod = c.str(["modification", "spec", "remark"])
            lines.append("\(q) x \(cn)" + (mod.isEmpty ? "" : " \(mod)"))
        }
        return OrderProduct(
            name: name,
            code: item.str(["productCode", "code", "mealCode"]),
            quantity: Int(item.field(["quantity", "count", "num"])?.number ?? 1),
            price: item.field(["realPrice", "currentPrice", "salePrice", "productPrice", "price", "amount"])?.number,
            image: {
                let direct = findImageURL(item)
                if !direct.isEmpty { return direct }
                return cachedMealImage(code: item.str(["productCode", "code", "mealCode"]))
            }(),
            comboLines: lines
        )
    }
}


func deliveryNested(_ d: JSONValue) -> [JSONValue] {
    var out = [d]
    for key in ["delivery", "deliveryInfo", "deliveryOrder", "logistics", "logisticsInfo",
                "rider", "riderInfo", "courier", "shipping", "shippingInfo"] {
        if let v = d.dict[key], !v.dict.isEmpty { out.append(v) }
    }
    return out
}

func deliveryFieldText(_ d: JSONValue, _ keys: [String]) -> String {
    for v in deliveryNested(d) {
        let t = v.str(keys).trimmingCharacters(in: .whitespaces)
        if !t.isEmpty && Double(t) == nil { return t }
    }
    return ""
}

func parseDeliveryStatus(_ d: JSONValue, fallback: String) -> String {
    let t = deliveryFieldText(d, ["deliveryStatusName", "deliveryStatusText", "deliveryStateName",
                                  "logisticsStatusName", "shippingStatusName", "deliverStatusName",
                                  "deliveryStatusDesc", "statusDesc", "orderStatusDesc"])
    if !t.isEmpty { return t }
    let raw = deliveryFieldText(d, ["deliveryStatus", "deliveryState", "logisticsStatus",
                                    "shippingStatus", "deliverStatus"])
    if !raw.isEmpty { return raw }
    return fallback
}


func collectDicts(_ value: JSONValue, depth: Int = 0) -> [[String: JSONValue]] {
    guard depth < 7 else { return [] }
    switch value {
    case .object(let d):
        var out = [d]
        for v in d.values { out += collectDicts(v, depth: depth + 1) }
        return out
    case .array(let a):
        return a.flatMap { collectDicts($0, depth: depth + 1) }
    default:
        return []
    }
}

func deepField(_ value: JSONValue, _ keys: [String]) -> JSONValue? {
    let lowered = keys.map { $0.lowercased() }
    for d in collectDicts(value) {
        for (k, v) in d where lowered.contains(k.lowercased()) {
            if !v.text.isEmpty { return v }
        }
    }
    return nil
}

func deepStr(_ value: JSONValue, _ keys: [String]) -> String {
    deepField(value, keys)?.text ?? ""
}

func classifyOrderCategory(_ d: JSONValue, isDelivery: Bool, storeName: String) -> String {
    let channelKeys = ["beTypeName", "businessTypeName", "businessName", "channelName",
                       "orderChannelName", "orderChannel", "orderSourceName", "orderSource",
                       "sourceName", "storeTypeName", "shopTypeName", "serviceTypeName",
                       "orderTypeName", "categoryName", "typeName", "beName", "brandName",
                       "subBrandName", "brand", "channel", "takeWayName"]
    var texts = [storeName]
    for dict in collectDicts(d) {
        for (k, v) in dict where channelKeys.contains(where: { $0.lowercased() == k.lowercased() }) {
            if !v.text.isEmpty { texts.append(v.text) }
        }
        if let tw = dict["takeWay"]?.dict {
            for v in tw.values where !v.text.isEmpty { texts.append(v.text) }
        }
    }
    let joined = texts.joined(separator: " ")
    if isDelivery || joined.contains("麦乐送") { return "麦乐送" }
    return "到店取餐"
}

func parseOrder(_ item: JSONValue) -> OrderInfo {
    let d = item.dict["data"] ?? item
    let orderType = d.field(["orderType"])?.number
    let beType = d.field(["beType"])?.number
    var status = d.str(["orderStatus", "statusName", "orderStatusName"])
    if status.isEmpty || Double(status) != nil {
        status = d.str(["statusName", "orderStatusName"])
    }
    return OrderInfo(
        raw: item,
        orderId: d.str(["orderId", "orderNo", "orderCode"]),
        storeName: d.str(["storeName", "restaurantName", "name"]),
        storeCode: d.str(["storeCode", "storeId"]),
        beCode: d.str(["beCode"]),
        status: status,
        createTime: d.str(["createTime", "orderTime", "time", "createDate"]),
        isDelivery: orderType == 2 || beType == 2,
        deliveryStatus: (orderType == 2 || beType == 2) ? parseDeliveryStatus(d, fallback: status) : "",
        amount: d.field(["realTotalAmount", "payAmount", "totalAmount", "amount"])?.number,
        products: parseOrderProducts(d),
        category: classifyOrderCategory(d, isDelivery: orderType == 2 || beType == 2,
                                        storeName: d.str(["storeName", "restaurantName", "name"]))
    )
}

struct MallOrderInfo {
    let raw: JSONValue
    let orderId: String
    let status: String
    let createTime: String
    let points: Double?
    let amount: Double?
    let products: [OrderProduct]
    var totalCount: Int { products.reduce(0) { $0 + $1.quantity } }
}

func mallMergedDict(_ item: JSONValue) -> [String: JSONValue] {
    var d = (item.dict["data"] ?? item).dict
    if let arr = d["data"]?.list, let first = arr.first { d = first.dict }
    for key in ["order", "orderInfo", "mallOrder", "detail", "orderDetail", "mallOrderDetail", "result", "info"] {
        if let inner = d[key]?.dict {
            for (k, v) in inner where d[k] == nil { d[k] = v }
        }
    }
    return d
}

func extractMallOrderItems(_ r: JSONValue) -> [JSONValue] {
    let data = r.dict["data"] ?? r
    if case .array(let a) = data, !a.isEmpty { return a }
    for key in ["list", "records", "orders", "orderList", "items", "rows"] {
        if let a = data.dict[key]?.list, !a.isEmpty { return a }
    }
    let candidates = findArrays(r).filter { arr in
        arr.contains { item in
            let d = mallMergedDict(item)
            return d["orderId"] != nil || d["orderNo"] != nil || d["mallOrderId"] != nil || d["tradeNo"] != nil
        }
    }
    if let best = candidates.max(by: { $0.count < $1.count }) { return best }
    return []
}

let mallNameKeys = ["spuName", "productName", "goodsName", "skuName", "itemName",
                    "commodityName", "wareName", "couponName", "voucherName",
                    "exchangeName", "prizeName", "giftName", "rightsName", "benefitName",
                    "title", "name"]

func mallProductFromItem(_ item: JSONValue) -> OrderProduct? {
    var name = item.str(mallNameKeys)
    if name.isEmpty { name = deepStr(item, mallNameKeys) }
    guard !name.isEmpty else { return nil }
    var lines: [String] = []
    let spec = item.str(["specName", "skuSpec", "spec", "specification", "attrName",
                         "skuAttr", "propertyName", "variantName"])
    if !spec.isEmpty && spec != name { lines.append(spec) }
    if let pts = item.field(["point", "points", "payPoint", "exchangePoint",
                             "usedPoint", "deductPoint", "totalPoint"])?.number, pts > 0 {
        lines.append("\(pointsText(pts))积分")
    }
    return OrderProduct(
        name: name,
        code: item.str(["spuId", "skuId", "productCode", "code", "goodsId", "itemId"]),
        quantity: max(1, Int(item.field(["quantity", "count", "num", "buyCount",
                                         "exchangeCount", "itemCount", "qty"])?.number ?? 1)),
        price: item.field(["extTradePrice", "payAmount", "realPrice", "price",
                           "amount", "cashAmount", "tradePrice", "salePrice"])?.number,
        image: findImageURL(item),
        comboLines: lines
    )
}

func parseMallProducts(_ d: [String: JSONValue]) -> [OrderProduct] {
    let root = JSONValue.object(d)
    var list: [JSONValue] = []
    for key in ["orderItemList", "orderItems", "itemList", "items", "productList",
                "goodsList", "skuList", "orderProductList", "detailList", "orderDetailList",
                "orderItemDTOList", "itemDTOList", "goods", "products", "skuInfoList",
                "exchangeItemList", "couponList", "voucherList", "rightsList",
                "benefitList", "subOrderList", "children", "details"] {
        if let a = d[key]?.list, !a.isEmpty { list = a; break }
    }
    if list.isEmpty {
        // 详情结构未知时，在整棵树里找带商品名的对象数组
        let arrays = findArrays(root).filter { arr in
            arr.contains { item in !item.str(mallNameKeys).isEmpty }
        }
        if let best = arrays.max(by: { $0.count < $1.count }) { list = best }
    }
    if list.isEmpty, let single = d["orderItem"] ?? d["item"] ?? d["goodsInfo"] { list = [single] }
    var products = list.compactMap(mallProductFromItem)
    if products.isEmpty {
        // 订单本身带商品名/标题时兜底成一件商品
        let name = root.str(mallNameKeys + ["orderTitle", "subject", "description", "remark"])
        let deepName = name.isEmpty ? deepStr(root, mallNameKeys) : name
        if !deepName.isEmpty, let one = mallProductFromItem(.object(["name": .string(deepName)])) {
            products = [OrderProduct(name: one.name, code: one.code, quantity: one.quantity,
                                     price: root.field(["payAmount", "realTotalAmount", "totalAmount",
                                                        "cashAmount", "extTradePrice", "amount"])?.number,
                                     image: findImageURL(root), comboLines: one.comboLines)]
        }
    }
    return products
}

func pointsText(_ v: Double) -> String {
    v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v)
}

func formatMallTime(_ raw: String) -> String {
    let t = raw.trimmingCharacters(in: .whitespaces)
    if let n = Double(t), n > 1_000_000_000 {
        let date = Date(timeIntervalSince1970: n > 10_000_000_000 ? n / 1000 : n)
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
    return t
}

func parseMallOrder(_ item: JSONValue) -> MallOrderInfo {
    let d = mallMergedDict(item)
    let v = JSONValue.object(d)
    var status = v.str(["statusText", "orderStatusText", "statusName", "orderStatusName",
                        "orderItemStatusText", "stateText", "orderStateText", "displayStatus"])
    if status.isEmpty { status = deepStr(item, ["statusText", "orderStatusText", "statusName",
                                                "orderStatusName", "stateText"]) }
    if status.isEmpty {
        let raw = v.str(["orderStatus", "status", "state"])
        if Double(raw) == nil { status = raw }
    }
    var orderId = v.str(["orderId", "orderNo", "mallOrderId", "tradeNo", "orderCode",
                         "orderSn", "bizOrderId", "parentOrderId", "subOrderId", "tradeId"])
    if orderId.isEmpty {
        orderId = deepStr(item, ["orderId", "orderNo", "mallOrderId", "tradeNo",
                                 "orderCode", "orderSn", "bizOrderId", "tradeId"])
    }
    if orderId.isEmpty { orderId = v.str(["id"]) }
    var createTime = v.str(["createTime", "orderTime", "createDate", "payTime",
                            "tradeTime", "gmtCreate", "createdAt", "exchangeTime",
                            "createTimestamp", "orderTimestamp", "time"])
    if createTime.isEmpty {
        createTime = deepStr(item, ["createTime", "orderTime", "createDate", "payTime",
                                    "tradeTime", "gmtCreate", "createdAt", "exchangeTime"])
    }
    return MallOrderInfo(
        raw: item,
        orderId: orderId,
        status: status,
        createTime: formatMallTime(createTime),
        points: v.field(["totalPoint", "payPoint", "usedPoint", "deductPoint",
                         "exchangePoint", "totalPoints", "point", "points",
                         "costPoint", "consumePoint"])?.number
            ?? deepField(item, ["totalPoint", "payPoint", "usedPoint", "deductPoint"])?.number,
        amount: v.field(["payAmount", "realTotalAmount", "totalAmount", "cashAmount",
                         "extTradePrice", "amount", "tradeAmount", "paidAmount",
                         "orderAmount", "money"])?.number
            ?? deepField(item, ["payAmount", "realTotalAmount", "cashAmount", "paidAmount"])?.number,
        products: parseMallProducts(d)
    )
}

func orderTimeValue(_ s: String) -> Double {
    let t = s.trimmingCharacters(in: .whitespaces)
    if let n = Double(t), n > 1_000_000_000 { return n > 10_000_000_000 ? n / 1000 : n }
    let normalized = t.replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ".", with: "-")
        .replacingOccurrences(of: "T", with: " ")
    for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = fmt
        if let date = f.date(from: String(normalized.prefix(fmt.count))) {
            return date.timeIntervalSince1970
        }
    }
    return 0
}

enum OrderEntry {
    case meal(OrderInfo)
    case mall(MallOrderInfo)
    var timeValue: Double {
        switch self {
        case .meal(let o): return orderTimeValue(o.createTime)
        case .mall(let o): return orderTimeValue(o.createTime)
        }
    }
}

struct OrderTagView: View {
    let order: OrderInfo
    var body: some View {
        Text(order.tagText)
            .font(.caption2).bold()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(order.isDelivery ? Color.red : Color.yellow)
            .foregroundStyle(order.isDelivery ? .white : .black)
            .clipShape(Capsule())
    }
}

struct ProductImageView: View {
    let image: String
    var size: CGFloat = 64
    var body: some View {
        if let url = URL(string: normalizeImageURL(image)), normalizeImageURL(image).hasPrefix("http") {
            AsyncImage(url: url) { img in img.resizable().scaledToFill() }
                placeholder: { Color.gray.opacity(0.12) }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.12))
                .frame(width: size, height: size)
                .overlay { Image(systemName: "takeoutbag.and.cup.and.straw").foregroundStyle(.secondary) }
        }
    }
}

struct OrdersView: View {
    @EnvironmentObject var store: AppStore
    @State private var tab = 0
    @State private var categoryFilter: String?

    var orders: [OrderInfo] { store.orders.map(parseOrder) }
    var mallOrders: [MallOrderInfo] {
        store.mallOrders.map(parseMallOrder).filter {
            !$0.products.isEmpty || !$0.status.isEmpty || !$0.createTime.isEmpty
                || ($0.points ?? 0) > 0 || ($0.amount ?? 0) > 0
        }
    }
    var entries: [OrderEntry] {
        let base: [OrderEntry]
        switch tab {
        case 1: base = orders.map(OrderEntry.meal)
        case 2: base = mallOrders.map(OrderEntry.mall)
        default:
            let mealTimes = orders.map { orderTimeValue($0.createTime) }.filter { $0 > 0 }
            var combined: [(entry: OrderEntry, time: Double, offset: Int)] =
                orders.enumerated().map { (OrderEntry.meal($0.element), orderTimeValue($0.element.createTime), $0.offset) }
            combined += mallOrders.enumerated().map { i, o in
                let t = orderTimeValue(o.createTime)
                let effective = t > 0 ? t
                    : (mealTimes.indices.contains(i) ? mealTimes[i] - 1 : (mealTimes.last ?? 0))
                return (OrderEntry.mall(o), effective, orders.count + i)
            }
            base = combined
                .sorted { a, b in a.time != b.time ? a.time > b.time : a.offset < b.offset }
                .map { $0.entry }
        }
        guard let categoryFilter else { return base }
        return base.filter { entry in
            if case .meal(let o) = entry { return o.category == categoryFilter }
            return false
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 28) {
                    ForEach(Array(["全部", "点餐", "商城"].enumerated()), id: \.offset) { i, title in
                        Button { tab = i } label: {
                            VStack(spacing: 4) {
                                Text(title)
                                    .font(tab == i ? .title3.bold() : .title3)
                                    .foregroundStyle(tab == i ? .primary : .secondary)
                                Rectangle()
                                    .fill(tab == i ? Color.yellow : Color.clear)
                                    .frame(width: 28, height: 4)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(["到店取餐", "麦乐送"], id: \.self) { name in
                            Button {
                                categoryFilter = categoryFilter == name ? nil : name
                            } label: {
                                Text(name)
                                    .font(.subheadline)
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(categoryFilter == name ? Color.yellow : Color.white)
                                    .foregroundStyle(.primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(categoryFilter == name ? Color.yellow : Color.gray.opacity(0.35))
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                if entries.isEmpty {
                    Text(categoryFilter != nil ? "已加载订单里没有这类，滑到底加载更多或取消筛选" : (tab == 2 ? "暂无商城订单，点右上角刷新" : "暂无订单，点右上角刷新"))
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        switch entry {
                        case .meal(let order):
                            NavigationLink {
                                OrderDetailView(order: order)
                            } label: {
                                orderCard(order)
                            }
                            .buttonStyle(.plain)
                        case .mall(let order):
                            NavigationLink {
                                MallOrderDetailView(order: order)
                            } label: {
                                mallOrderCard(order)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if store.ordersHasMore || store.mallOrdersHasMore {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("加载更多订单…").foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                        .onAppear { store.loadMoreOrders() }
                    } else if !entries.isEmpty {
                        Text("没有更多了").font(.caption).foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .background(Color.gray.opacity(0.08))
        .navigationTitle("我的订单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { store.loadOrders() }
        }
        .sheet(item: $store.payRequest) { req in PaySheetView(url: req.url) }
        .onAppear { if !store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.busy { store.loadOrders() } }
    }

    @ViewBuilder
    func orderCard(_ order: OrderInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(order.storeName.isEmpty ? "麦当劳餐厅" : order.storeName)
                    .font(.headline).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 4)
                OrderTagView(order: order).padding(.top, 2)
                Spacer()
                let cardStatus = order.isDelivery && !order.deliveryStatus.isEmpty ? order.deliveryStatus : order.status
                if !cardStatus.isEmpty {
                    Text(cardStatus).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(order.products.enumerated()), id: \.offset) { _, p in
                HStack(alignment: .top, spacing: 12) {
                    ProductImageView(image: p.image)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.name).font(.headline).foregroundStyle(.primary)
                        if !p.comboLines.isEmpty {
                            Text(p.comboLines.map { line in
                                line.hasPrefix("1 x ") ? String(line.dropFirst(4)) : line
                            }.joined(separator: "+"))
                                .font(.subheadline).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(yuanText(p.price ?? order.amount))
                            .font(.headline).foregroundStyle(.primary)
                        Text("共\(order.totalCount)件")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if order.products.isEmpty {
                HStack {
                    Text(order.createTime).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text(yuanText(order.amount)).font(.headline).foregroundStyle(.primary)
                }
            }
            Divider()
            HStack {
                Spacer()
                if order.isPendingPay {
                    Button("去支付") { store.openPay(orderId: order.orderId, detail: nil) }
                        .buttonStyle(.borderedProminent)
                        .tint(.yellow)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                }
                Button("再来一单") { store.reorder(order) }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(16)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
    }
    @ViewBuilder
    func mallOrderCard(_ order: MallOrderInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text("麦麦商城")
                    .font(.headline).foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 4)
                Text("商城")
                    .font(.caption2).bold()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.red).foregroundStyle(.white)
                    .clipShape(Capsule())
                    .padding(.top, 2)
                Spacer()
                if !order.status.isEmpty {
                    Text(order.status).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(order.products.enumerated()), id: \.offset) { _, p in
                HStack(alignment: .top, spacing: 12) {
                    ProductImageView(image: p.image)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.name).font(.headline).foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if !p.comboLines.isEmpty {
                            Text(p.comboLines.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        if let amount = order.amount, amount > 0 {
                            Text(yuanText(amount)).font(.headline).foregroundStyle(.primary)
                        } else if let pts = order.points, pts > 0 {
                            Text("\(pointsText(pts))积分").font(.headline).foregroundStyle(.primary)
                        }
                        Text("共\(order.totalCount)件")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if order.products.isEmpty {
                HStack {
                    Text(order.createTime.isEmpty
                         ? (order.orderId.isEmpty ? "商城订单" : "订单号 \(order.orderId)")
                         : order.createTime)
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if let pts = order.points, pts > 0 {
                        Text("\(pointsText(pts))积分").font(.headline).foregroundStyle(.primary)
                    } else if let amount = order.amount, amount > 0 {
                        Text(yuanText(amount)).font(.headline).foregroundStyle(.primary)
                    }
                }
            } else if !order.createTime.isEmpty {
                Text(order.createTime).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
    }
}

struct OrderDetailView: View {
    @EnvironmentObject var store: AppStore
    let order: OrderInfo
    @State private var detail: JSONValue?
    @State private var loading = false
    @State private var showCancelConfirm = false
    @AppStorage("hideMascot") private var hideMascot = false
    @Environment(\.dismiss) var dismiss

    var d: JSONValue {
        if let detail { return detail.dict["data"] ?? detail }
        return order.raw.dict["data"] ?? order.raw
    }
    var products: [OrderProduct] {
        let fromDetail = parseOrderProducts(d)
        return fromDetail.isEmpty ? order.products : fromDetail
    }
    var pickupCode: String {
        d.str(["pickupCode", "takeMealCode", "mealCode", "pickCode", "takeCode", "orderNo", "shortOrderNo"])
    }
    var status: String {
        let s = d.str(["orderStatus", "statusName", "orderStatusName"])
        return (s.isEmpty || Double(s) != nil) ? order.status : s
    }
    var subtotal: Double? { d.field(["totalAmount", "productTotalAmount"])?.number ?? order.amount }
    var discount: Double? { d.field(["totalDiscountAmount", "discountAmount"])?.number }
    var paid: Double? { d.field(["realTotalAmount", "payAmount"])?.number ?? order.amount }
    var storeName: String {
        let s = d.str(["storeName", "restaurantName"])
        return s.isEmpty ? order.storeName : s
    }
    var deliveryStatus: String {
        guard order.isDelivery else { return "" }
        let t = parseDeliveryStatus(d, fallback: "")
        return t.isEmpty ? order.deliveryStatus : t
    }
    var deliveryHeadline: String {
        if !deliveryStatus.isEmpty { return deliveryStatus }
        return status.isEmpty ? "麦乐送订单" : status
    }
    var isCancelled: Bool { status.contains("已取消") || status.contains("取消") }
    var isDelivered: Bool {
        guard order.isDelivery && !isCancelled else { return false }
        let t = deliveryStatus + status
        return t.contains("已送达") || t.contains("已签收")
    }
    var isDeliveryFinished: Bool {
        let t = deliveryStatus + status
        return isCancelled || t.contains("已送达") || t.contains("已完成") || t.contains("已签收") || t.contains("已取餐")
    }
    var cancelReason: String {
        let r = d.str(["cancelReason", "cancelReasonName", "cancelDesc", "cancelDescription",
                       "closeReason", "reason", "statusDesc", "orderStatusDesc"])
        return r.isEmpty ? "订单已取消" : r
    }

    var infoRows: [(String, String)] {
        let takeWay = d.dict["takeWay"]?.str(["title", "name"]) ?? ""
        let fields: [(String, String)] = [
            ("下单时间", d.str(["createTime", "orderTime", "time"]).isEmpty ? order.createTime : d.str(["createTime", "orderTime", "time"])),
            ("订单号", order.orderId),
            ("取餐方式", takeWay.isEmpty ? order.tagText : takeWay),
            ("门店地址", d.str(["storeAddress", "address"])),
            ("支付方式", d.str(["payTypeName", "payMethodName", "paymentName"])),
            ("配送状态", deliveryStatus),
            ("配送地址", deliveryFieldText(d, ["deliveryAddress", "receiverAddress", "address", "detailAddress"])),
            ("收货人", deliveryFieldText(d, ["receiverName", "consignee", "contactName", "receiver"])),
            ("预计送达", deliveryFieldText(d, ["expectedDeliveryTime", "estimateDeliveryTime", "estimatedDeliveryTime",
                                               "expectedArrivalTime", "promiseTime", "deliveryTime"])),
            ("骑手", deliveryFieldText(d, ["riderName", "courierName", "deliverymanName"]))
        ]
        return fields.filter { !$0.1.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isCancelled {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("已取消")
                            .font(.system(size: 34, weight: .bold))
                        Label(cancelReason, systemImage: "checkmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: hideMascot ? .infinity : 170, minHeight: hideMascot ? 0 : 150, alignment: .topLeading)
                    .padding(.horizontal)
                } else if order.isDelivery {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(deliveryHeadline)
                                .font(.system(size: 34, weight: .bold))
                            Text("麦乐送")
                                .font(.caption2).bold()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.red).foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .padding(.top, 8)
                        }
                        if isDelivered {
                            Label("您的餐品已送达，感谢您的支持", systemImage: "checkmark.circle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else if !status.isEmpty && status != deliveryHeadline {
                            Label(status, systemImage: "bicycle")
                                .foregroundStyle(.secondary)
                        } else {
                            Label("配送状态自动刷新中", systemImage: "bicycle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: (isDelivered && !hideMascot) ? 210 : .infinity,
                           minHeight: (isDelivered && !hideMascot) ? 150 : 0,
                           alignment: .topLeading)
                    .padding(.horizontal)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(pickupCode.isEmpty ? "订单详情" : pickupCode)
                                .font(.system(size: 44, weight: .bold))
                            if !pickupCode.isEmpty {
                                Text("取餐号")
                                    .font(.caption2).bold()
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.red).foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    .padding(.top, 8)
                            }
                        }
                        if !status.isEmpty {
                            Label(status, systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: hideMascot ? .infinity : 210, minHeight: hideMascot ? 0 : 150, alignment: .topLeading)
                    .padding(.horizontal)
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        Image(systemName: "mappin.circle.fill").foregroundStyle(.orange)
                        Text(storeName.isEmpty ? "麦当劳餐厅" : storeName)
                            .font(.headline)
                        OrderTagView(order: order).padding(.top, 2)
                    }
                    ForEach(Array(products.enumerated()), id: \.offset) { _, p in
                        HStack(alignment: .top, spacing: 12) {
                            ProductImageView(image: p.image, size: 72)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.name).font(.headline)
                                ForEach(p.comboLines, id: \.self) { line in
                                    Text(line).font(.subheadline).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text("\(p.quantity)份").foregroundStyle(.secondary)
                                    Spacer()
                                    Text(yuanText(p.price ?? paid)).font(.headline)
                                }
                                .padding(.top, 4)
                            }
                        }
                    }
                    if products.isEmpty {
                        Text("暂无餐品明细").foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack {
                        Text("商品小计").font(.headline)
                        Spacer()
                        Text(yuanText(subtotal)).font(.headline)
                    }
                    if let discount, discount > 0 {
                        HStack {
                            Text("优惠").foregroundStyle(.secondary)
                            Spacer()
                            Text("-" + yuanText(discount)).foregroundStyle(.red)
                        }
                    }
                    Divider()
                    HStack {
                        Spacer()
                        Text("实付 ").foregroundStyle(.secondary)
                        Text(yuanText(paid)).font(.title3.bold())
                    }
                }
                .padding(16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 12) {
                    Text("订单信息").font(.headline)
                    ForEach(infoRows, id: \.0) { label, value in
                        HStack(alignment: .top) {
                            Text(label).foregroundStyle(.secondary)
                                .frame(width: 80, alignment: .leading)
                            Text(value)
                            Spacer()
                        }
                    }
                    if loading { ProgressView() }
                }
                .padding(16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)

            }
            .padding(.vertical, 12)
            .background(alignment: .topTrailing) {
                if isCancelled && !hideMascot {
                    Image("CancelledMascot")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 310)
                        .offset(x: 50, y: -28)
                        .allowsHitTesting(false)
                } else if isDelivered && !hideMascot {
                    Image("DeliveredMascot")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 290)
                        .offset(x: 60, y: -20)
                        .allowsHitTesting(false)
                } else if !order.isDelivery && !hideMascot {
                    Image("TrayMascot")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 290)
                        .offset(x: 60, y: -20)
                        .allowsHitTesting(false)
                }
            }
        }
        .background(Color.gray.opacity(0.08))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                if order.isPendingPay || status.contains("待支付") || status.contains("未支付") {
                    Button("取消订单") { showCancelConfirm = true }
                        .buttonStyle(.bordered)
                        .clipShape(Capsule())
                    Button("去支付") { store.openPay(orderId: order.orderId, detail: detail) }
                        .buttonStyle(.borderedProminent)
                        .tint(.yellow)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                } else {
                    Button("再来一单") { store.reorder(order) }
                        .buttonStyle(.borderedProminent)
                        .tint(.yellow)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .sheet(item: $store.payRequest) { req in PaySheetView(url: req.url) }
        .confirmationDialog("选择取消原因", isPresented: $showCancelConfirm, titleVisibility: .visible) {
            ForEach([(1, "不想买了"), (2, "选错餐品"), (3, "选错餐厅"),
                     (4, "等太久了"), (5, "价格不合适"), (-1, "其他原因")], id: \.0) { code, label in
                Button(label, role: .destructive) {
                    Task {
                        if await store.cancelOrder(orderId: order.orderId, reasonCode: code) { dismiss() }
                    }
                }
            }
            Button("不取消了", role: .cancel) {}
        }
        .task {
            await refreshDetail()
            guard order.isDelivery else { return }
            while !Task.isCancelled && !isDeliveryFinished {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled || isDeliveryFinished { break }
                await refreshDetail()
            }
        }
        .onChange(of: store.payReturnRefreshToken) { _, _ in
            Task { await refreshDetail() }
        }
    }

    func refreshDetail() async {
        guard !order.orderId.isEmpty else { return }
        loading = true
        if let fresh = try? await store.client.callTool(token: store.token, name: "query-order", arguments: [
            "orderId": .string(order.orderId)
        ]) {
            detail = fresh
        }
        loading = false
    }
}

struct MallOrderDetailView: View {
    @EnvironmentObject var store: AppStore
    let order: MallOrderInfo
    @State private var detail: JSONValue?
    @State private var loading = false

    var parsed: MallOrderInfo {
        guard let detail else { return order }
        let p = parseMallOrder(detail)
        return MallOrderInfo(
            raw: detail,
            orderId: p.orderId.isEmpty ? order.orderId : p.orderId,
            status: p.status.isEmpty ? order.status : p.status,
            createTime: p.createTime.isEmpty ? order.createTime : p.createTime,
            points: p.points ?? order.points,
            amount: p.amount ?? order.amount,
            products: p.products.isEmpty ? order.products : p.products
        )
    }

    var infoRows: [(String, String)] {
        let src = detail ?? order.raw
        let fields: [(String, String)] = [
            ("下单时间", parsed.createTime),
            ("订单号", parsed.orderId),
            ("订单状态", parsed.status),
            ("支付方式", deepStr(src, ["payTypeName", "payMethodName", "paymentName", "payChannelName"])),
            ("收货地址", deepStr(src, ["receiverAddress", "deliveryAddress", "address", "detailAddress"])),
            ("收货人", deepStr(src, ["receiverName", "consignee", "contactName"])),
            ("物流单号", deepStr(src, ["expressNo", "trackingNo", "logisticsNo", "waybillNo"]))
        ]
        return fields.filter { !$0.1.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("商城订单")
                        .font(.system(size: 34, weight: .bold))
                    if !parsed.status.isEmpty {
                        Label(parsed.status, systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(parsed.products.enumerated()), id: \.offset) { _, p in
                        HStack(alignment: .top, spacing: 12) {
                            ProductImageView(image: p.image, size: 72)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.name).font(.headline)
                                ForEach(p.comboLines, id: \.self) { line in
                                    Text(line).font(.subheadline).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text("\(p.quantity)件").foregroundStyle(.secondary)
                                    Spacer()
                                    if let price = p.price, price > 0 {
                                        Text(yuanText(price)).font(.headline)
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                    }
                    if parsed.products.isEmpty {
                        Text("暂无商品明细").foregroundStyle(.secondary)
                    }
                    Divider()
                    if let pts = parsed.points, pts > 0 {
                        HStack {
                            Text("消耗积分").font(.headline)
                            Spacer()
                            Text("\(pointsText(pts))积分").font(.headline)
                        }
                    }
                    if let amount = parsed.amount, amount > 0 {
                        HStack {
                            Text("实付").font(.headline)
                            Spacer()
                            Text(yuanText(amount)).font(.title3.bold())
                        }
                    }
                }
                .padding(16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 12) {
                    Text("订单信息").font(.headline)
                    ForEach(infoRows, id: \.0) { label, value in
                        HStack(alignment: .top) {
                            Text(label).foregroundStyle(.secondary)
                                .frame(width: 80, alignment: .leading)
                            Text(value)
                            Spacer()
                        }
                    }
                    if loading { ProgressView() }
                    Text("凭证等信息可在麦当劳 App 查看")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)
            }
            .padding(.vertical, 12)
        }
        .background(Color.gray.opacity(0.08))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !order.orderId.isEmpty, detail == nil else { return }
            loading = true
            for key in ["orderId", "id", "tradeNo", "orderNo"] {
                if let r = try? await store.client.callTool(token: store.token, name: "mall-order-detail", arguments: [
                    key: .string(order.orderId)
                ]) {
                    detail = r
                    let p = parseMallOrder(r)
                    if !p.products.isEmpty || !p.createTime.isEmpty || p.amount != nil || p.points != nil {
                        break
                    }
                }
            }
            loading = false
        }
    }
}
