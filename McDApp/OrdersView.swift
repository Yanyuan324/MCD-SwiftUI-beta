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
    let amount: Double?
    let products: [OrderProduct]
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
        amount: d.field(["realTotalAmount", "payAmount", "totalAmount", "amount"])?.number,
        products: parseOrderProducts(d)
    )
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

    var orders: [OrderInfo] { store.orders.map(parseOrder) }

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

                if tab == 2 {
                    Text("商城订单暂未接入")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else if orders.isEmpty {
                    Text("暂无订单，点右上角刷新")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                } else {
                    ForEach(Array(orders.enumerated()), id: \.offset) { _, order in
                        NavigationLink {
                            OrderDetailView(order: order)
                        } label: {
                            orderCard(order)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .background(Color.gray.opacity(0.08))
        .navigationTitle("我的订单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { store.loadMine() }
        }
        .sheet(item: $store.payRequest) { req in PaySheetView(url: req.url) }
        .task { if store.orders.isEmpty { store.loadMine() } }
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
                if !order.status.isEmpty {
                    Text(order.status).foregroundStyle(.secondary)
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
}

struct OrderDetailView: View {
    @EnvironmentObject var store: AppStore
    let order: OrderInfo
    @State private var detail: JSONValue?
    @State private var loading = false
    @State private var showCancelConfirm = false
    @State private var showH5Pay = false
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

    var infoRows: [(String, String)] {
        let takeWay = d.dict["takeWay"]?.str(["title", "name"]) ?? ""
        let fields: [(String, String)] = [
            ("下单时间", d.str(["createTime", "orderTime", "time"]).isEmpty ? order.createTime : d.str(["createTime", "orderTime", "time"])),
            ("订单号", order.orderId),
            ("取餐方式", takeWay.isEmpty ? order.tagText : takeWay),
            ("门店地址", d.str(["storeAddress", "address"])),
            ("支付方式", d.str(["payTypeName", "payMethodName", "paymentName"]))
        ]
        return fields.filter { !$0.1.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(pickupCode.isEmpty ? "订单详情" : pickupCode)
                            .font(.system(size: 44, weight: .bold))
                        if !pickupCode.isEmpty {
                            Text("订单号")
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
                .padding(.horizontal)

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

                if order.isPendingPay || status.contains("待支付") || status.contains("未支付") {
                    Button("H5支付（测试）") { showH5Pay = true }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 12)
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
        .sheet(isPresented: $showH5Pay) {
            if let u = store.h5PayURL(orderId: order.orderId, detail: detail) {
                H5PaySheetView(url: u)
            }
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
            guard !order.orderId.isEmpty, detail == nil else { return }
            loading = true
            detail = try? await store.client.callTool(token: store.token, name: "query-order", arguments: [
                "orderId": .string(order.orderId)
            ])
            loading = false
        }
    }
}
