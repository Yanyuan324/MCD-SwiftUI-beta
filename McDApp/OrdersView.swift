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
        .replacingOccurrences(of: "\\/", with: "/")
    s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'[]()<>"))
    if s.hasPrefix("asset:") { return s }
    if s.isEmpty || ["null", "none", "default", "false", "0"].contains(s.lowercased()) { return "" }
    let lower = s.lowercased()
    let storeLike = lower.contains("store") || lower.contains("restaurant") || lower.contains("shop")
        || lower.contains("facade") || lower.contains("/cms/")
    let relativeHost = storeLike ? "https://img.mcd.cn" : "https://menu-img.mcd.cn"
    if s.hasPrefix("//") { s = "https:" + s }
    else if lower.hasPrefix("http://") { s = "https://" + String(s.dropFirst(7)) }
    else if lower.hasPrefix("www.") { s = "https://" + s }
    else if s.hasPrefix("/") { s = relativeHost + s }
    else if !lower.hasPrefix("http") {
        let first = s.split(separator: "/").first.map(String.init) ?? ""
        if first.contains(".") && (first.hasSuffix(".cn") || first.hasSuffix(".com") || first.hasSuffix(".net")) {
            s = "https://" + s
        } else if s.contains("/") || [".png", ".jpg", ".jpeg", ".webp", ".gif"].contains(where: { lower.contains($0) }) {
            s = relativeHost + "/" + s
        } else {
            return ""
        }
    }
    let allowed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "%:@"))
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

private func imageKeyScore(_ rawKey: String) -> Int? {
    let key = rawKey.lowercased().filter { $0.isLetter || $0.isNumber }
    if key.contains("qrcode") || key.contains("barcode") || key.contains("video") { return nil }
    if key.contains("pickup") && !key.contains("image") && !key.contains("photo") { return nil }
    let patterns = [
        "storefront", "facade", "storeimage", "storepic", "storephoto",
        "restaurantimage", "restaurantpic", "restaurantphoto",
        "shopimage", "shoppic", "shopphoto", "mainimage", "coverimage",
        "bannerimage", "productimage", "mealimage", "imageurl", "image",
        "photo", "picture", "picurl", "pic", "imgurl", "img",
        "thumbnail", "thumb", "cover", "banner", "gallery", "media",
        "avatar", "headimg", "logo", "icon"
    ]
    return patterns.firstIndex(where: { key.contains($0) })
}

private func looksLikeImageString(_ raw: String) -> Bool {
    let s = raw.lowercased()
    if [".jpg", ".jpeg", ".png", ".webp", ".gif"].contains(where: { s.contains($0) }) { return true }
    return s.contains("img.mcd.cn") || s.contains("menu-img.mcd.cn")
        || s.contains("/image") || s.contains("/images/") || s.contains("/pic/")
        || s.contains("/photo") || s.contains("storeimage") || s.contains("facade")
}

private func extractImageString(_ raw: String, strongHint: Bool) -> String {
    let parts = raw.split(whereSeparator: { ",;|\n".contains($0) }).map(String.init)
    for part in parts {
        let candidate = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.isEmpty { continue }
        if strongHint || looksLikeImageString(candidate) {
            let url = normalizeImageURL(candidate)
            if url.hasPrefix("http") { return url }
        }
    }
    return ""
}

private func collectImageCandidates(_ value: JSONValue, inheritedScore: Int?, depth: Int,
                                    into out: inout [(score: Int, depth: Int, url: String)]) {
    guard depth < 8 else { return }
    switch value {
    case .string(let s):
        let url = extractImageString(s, strongHint: inheritedScore != nil)
        if !url.isEmpty { out.append((inheritedScore ?? 50, depth, url)) }
    case .array(let a):
        for v in a { collectImageCandidates(v, inheritedScore: inheritedScore, depth: depth + 1, into: &out) }
    case .object(let d):
        for (k, v) in d {
            let key = k.lowercased().filter { $0.isLetter || $0.isNumber }
            if key.contains("qrcode") || key.contains("barcode") || key.contains("pay") || key.contains("video") {
                continue
            }
            var score = imageKeyScore(k)
            if score == nil, inheritedScore != nil,
               ["url", "src", "path", "filepath", "fileurl", "link", "href", "value", "content"].contains(key) {
                score = inheritedScore
            }
            collectImageCandidates(v, inheritedScore: score, depth: depth + 1, into: &out)
        }
    default:
        break
    }
}

func findImageURL(_ value: JSONValue, depth: Int = 0) -> String {
    var candidates: [(score: Int, depth: Int, url: String)] = []
    collectImageCandidates(value, inheritedScore: nil, depth: depth, into: &candidates)
    return candidates.sorted { ($0.score, $0.depth) < ($1.score, $1.depth) }.first?.url ?? ""
}

func cachedMealImage(code: String, name: String = "") -> String {
    let defaults = UserDefaults.standard
    if !code.isEmpty {
        let cache = defaults.dictionary(forKey: "mealImageCache") as? [String: String] ?? [:]
        if let img = cache[code], !img.isEmpty { return img }
    }
    if !name.isEmpty {
        let cache = defaults.dictionary(forKey: "mealImageNameCache") as? [String: String] ?? [:]
        if let img = cache[name], !img.isEmpty { return img }
    }
    return ""
}

// 参考餐厅图库：商品最齐全的餐厅多时段菜单攒的 code/name -> 预览图，当前餐厅匹配不到时借图
func referenceMealImageCache() -> (byCode: [String: String], byName: [String: String]) {
    let defaults = UserDefaults.standard
    return (defaults.dictionary(forKey: "referenceMealImageCodeCacheV1") as? [String: String] ?? [:],
            defaults.dictionary(forKey: "referenceMealImageNameCacheV1") as? [String: String] ?? [:])
}

func referenceMealImage(code: String = "", name: String = "") -> String {
    let cache = referenceMealImageCache()
    if !code.isEmpty, let img = cache.byCode[code], !img.isEmpty { return img }
    if !name.isEmpty, let img = cache.byName[name], !img.isEmpty { return img }
    return ""
}

// exact 对应才借：派用内置抠图，其次本地 exact 缓存，再参考餐厅图库（按编码、按全名）
func exactMealImage(code: String = "", name: String = "") -> String {
    if name.contains("香芋派") { return "asset:TaroPie" }
    if name.contains("菠萝派") { return "asset:PineapplePie" }
    if name.contains("红豆") && name.contains("派") { return "asset:RedBeanPie" }
    let cached = cachedMealImage(code: code, name: name)
    if !cached.isEmpty { return cached }
    return referenceMealImage(code: code, name: name)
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
                return exactMealImage(code: item.str(["productCode", "code", "mealCode"]), name: name)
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

struct OrderTagView: View {
    let order: OrderInfo
    var body: some View {
        Text(order.tagText)
            .font(.caption2).bold()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(order.isDelivery ? Color.red : Design.brandYellow)
            .foregroundStyle(order.isDelivery ? .white : .black)
            .clipShape(Capsule())
    }
}

struct ProductImageView: View {
    let image: String
    var size: CGFloat = 64
    var body: some View {
        if image.hasPrefix("asset:") {
            Image(String(image.dropFirst(6)))
                .resizable().scaledToFit()
                .frame(width: size, height: size)
        } else if let url = URL(string: normalizeImageURL(image)), normalizeImageURL(image).hasPrefix("http") {
            AsyncImage(url: url) { img in img.resizable().scaledToFit() }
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
    @ObservedObject var wallet = McdNativeWalletBridge.shared
    @State private var categoryFilter: String?
    @State private var reorderCandidate: OrderInfo?

    var orders: [OrderInfo] {
        let all = store.orders.map(parseOrder)
        guard let categoryFilter else { return all }
        return all.filter { $0.category == categoryFilter }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(["到店取餐", "麦乐送"], id: \.self) { name in
                            Button {
                                categoryFilter = categoryFilter == name ? nil : name
                            } label: {
                                Text(name)
                                    .font(.subheadline)
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(categoryFilter == name ? Design.brandYellow : Design.card)
                                    .foregroundStyle(.primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(categoryFilter == name ? Design.brandYellow : Color.gray.opacity(0.35))
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                if orders.isEmpty {
                    Text(categoryFilter != nil ? "已记录订单里没有这类，取消筛选看看" : "暂无订单，点右上角刷新")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else {
                    ForEach(Array(orders.enumerated()), id: \.offset) { index, order in
                        NavigationLink {
                            OrderDetailView(order: order)
                        } label: {
                            orderCard(order)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if index >= orders.count - 3,
                               LoginMode.enabled(LoginMode.ordersKey),
                               wallet.configured, wallet.cloudOrderHasNext,
                               !wallet.cloudOrderLoading {
                                store.loadMoreCloudOrders()
                            }
                        }
                    }
                }
                if LoginMode.enabled(LoginMode.ordersKey) && wallet.configured && wallet.cloudOrderHasNext {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("加载更早订单…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                    .onAppear {
                        if !wallet.cloudOrderLoading { store.loadMoreCloudOrders() }
                    }
                }
                Text(LoginMode.enabled(LoginMode.ordersKey) && wallet.configured && wallet.cloudOrderLoaded
                     ? "云端订单显示最近一年，往下滑自动加载更早的"
                     : "官方限制只能获取最近十单，更早的是本地快照，靠本地记录慢慢攒")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
            .padding(.vertical, 12)
        }
        .background(Design.pageBackground)
        .navigationTitle("我的订单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { store.loadOrders() }
        }
        .sheet(item: $store.payRequest) { req in PaySheetView(url: req.url) }
        .alert("再来一单？", isPresented: Binding(
            get: { reorderCandidate != nil },
            set: { if !$0 { reorderCandidate = nil } }
        )) {
            Button("取消", role: .cancel) { reorderCandidate = nil }
            Button("加入购物车") {
                if let candidate = reorderCandidate { store.reorder(candidate) }
                reorderCandidate = nil
            }
        } message: {
            Text("会切到「\(reorderCandidate?.storeName ?? "")」，并用这单的餐品替换当前购物车。规格按默认，价格以当前菜单为准。")
        }
        .onAppear { if !store.busy { store.loadOrders() } }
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
                Button("再来一单") { reorderCandidate = order }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(16)
        .background(Design.card)
        .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
        .padding(.horizontal, 12)
    }
}

struct OrderDetailView: View {
    @EnvironmentObject var store: AppStore
    let order: OrderInfo
    @State private var detail: JSONValue?
    @State private var loading = false
    @State private var showCancelConfirm = false
    @State private var showReorderConfirm = false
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
                .background(Design.card)
                .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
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
                .background(Design.card)
                .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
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
        .background(Design.pageBackground)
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
                    Button("再来一单") { showReorderConfirm = true }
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
        .alert("再来一单？", isPresented: $showReorderConfirm) {
            Button("取消", role: .cancel) {}
            Button("加入购物车") { store.reorder(order) }
        } message: {
            Text("会切到「\(order.storeName)」，并用这单的餐品替换当前购物车。规格按默认，价格以当前菜单为准。")
        }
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
