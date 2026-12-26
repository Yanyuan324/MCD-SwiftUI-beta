import SwiftUI

struct Store: Identifiable {
    let id: String
    let name: String
    let address: String
    let storeCode: String
    let beCode: String
}

struct Meal: Identifiable {
    let id: String
    let code: String
    let name: String
    let price: Double?
    let image: String
    let category: String
}

@MainActor
final class AppStore: ObservableObject {
    @Published var token: String {
        didSet { UserDefaults.standard.set(token, forKey: "mcpToken"); client.reset() }
    }
    @Published var stores: [Store] = []
    @Published var selectedStore: Store?
    @Published var meals: [Meal] = []
    @Published var cart: [String: Int] = [:]
    @Published var busy = false
    @Published var errorText: String?
    @Published var priceText: String?
    @Published var payURL: URL?
    @Published var coupons: [JSONValue] = []
    @Published var account: JSONValue?
    @Published var orders: [JSONValue] = []

    let client = MCPClient()

    init() {
        token = UserDefaults.standard.string(forKey: "mcpToken") ?? ""
    }

    var cartMeals: [(Meal, Int)] {
        meals.compactMap { m in
            if let q = cart[m.code], q > 0 { return (m, q) }
            return nil
        }
    }
    var cartCount: Int { cart.values.reduce(0, +) }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        errorText = nil
        Task {
            do { try await work() }
            catch { errorText = error.localizedDescription }
            busy = false
        }
    }

    func searchStores(city: String, keyword: String) {
        run {
            var args: [String: JSONValue] = [
                "searchType": .number(2),
                "beType": .number(1)
            ]
            if !city.isEmpty { args["city"] = .string(city) }
            if !keyword.isEmpty { args["keyword"] = .string(keyword) }
            let r = try await self.client.callTool(token: self.token, name: "query-nearby-stores", arguments: args)
            var found: [Store] = []
            for arr in findArrays(r) {
                for item in arr {
                    let code = item.str(["storeCode", "storeId", "code"])
                    let name = item.str(["storeName", "name", "restaurantName"])
                    if code.isEmpty || name.isEmpty { continue }
                    if found.contains(where: { $0.storeCode == code }) { continue }
                    found.append(Store(
                        id: code,
                        name: name,
                        address: item.str(["address", "storeAddress", "addr"]),
                        storeCode: code,
                        beCode: item.str(["beCode"])
                    ))
                }
            }
            self.stores = found
            if found.isEmpty { self.errorText = "没找到门店，换个城市或关键词试试" }
        }
    }

    func loadMenu() {
        guard let store = selectedStore else { return }
        run {
            var args: [String: JSONValue] = [
                "storeCode": .string(store.storeCode),
                "orderType": .number(1)
            ]
            if !store.beCode.isEmpty { args["beCode"] = .string(store.beCode) }
            let r = try await self.client.callTool(token: self.token, name: "query-meals", arguments: args)
            self.meals = Self.parseMeals(r)
            if self.meals.isEmpty { self.errorText = "菜单没解析出来，可能接口结构变了" }
        }
    }

    static func parseMeals(_ root: JSONValue) -> [Meal] {
        var out: [Meal] = []
        var seen = Set<String>()
        func addMeal(_ item: JSONValue, category: String) {
            let code = item.str(["productCode", "code", "mealCode", "itemCode", "id"])
            let name = item.str(["productName", "name", "mealName", "title"])
            if code.isEmpty || name.isEmpty || seen.contains(code) { return }
            seen.insert(code)
            let price = item.field(["price", "salePrice", "productPrice", "amount", "discountPrice"])?.number
            let image = item.str(["imageUrl", "image", "picUrl", "pictureUrl", "imgUrl", "icon"])
            out.append(Meal(id: code, code: code, name: name, price: price, image: image, category: category))
        }
        func walk(_ value: JSONValue, category: String, depth: Int) {
            guard depth < 7 else { return }
            switch value {
            case .object(let d):
                let catName = value.str(["categoryName", "cateName", "groupName"])
                let name = value.str(["name", "title"])
                var nextCat = category
                if !catName.isEmpty { nextCat = catName }
                else if !name.isEmpty, d.values.contains(where: { if case .array = $0 { return true }; return false }),
                        value.str(["productCode", "code"]).isEmpty {
                    nextCat = name
                }
                addMeal(value, category: nextCat)
                for v in d.values { walk(v, category: nextCat, depth: depth + 1) }
            case .array(let a):
                for v in a { walk(v, category: category, depth: depth + 1) }
            default:
                break
            }
        }
        walk(root, category: "全部", depth: 0)
        return out
    }

    private func orderArgs() -> [String: JSONValue] {
        var args: [String: JSONValue] = [
            "storeCode": .string(selectedStore?.storeCode ?? ""),
            "orderType": .number(1),
            "items": .array(cartMeals.map { meal, qty in
                .object(["productCode": .string(meal.code), "quantity": .number(Double(qty))])
            })
        ]
        if let be = selectedStore?.beCode, !be.isEmpty { args["beCode"] = .string(be) }
        return args
    }

    func calculate() {
        run {
            let r = try await self.client.callTool(token: self.token, name: "calculate-price", arguments: self.orderArgs())
            self.priceText = Self.summarize(r)
        }
    }

    func createOrder() {
        run {
            let r = try await self.client.callTool(token: self.token, name: "create-order", arguments: self.orderArgs())
            if let s = findString(r, keyContains: "pay"), let url = URL(string: s) {
                self.payURL = url
            } else if let s = findString(r, keyContains: "url"), let url = URL(string: s) {
                self.payURL = url
            } else {
                self.priceText = "订单已创建，但没找到支付链接。返回：" + Self.summarize(r)
            }
        }
    }

    func loadMine() {
        run {
            let c = try await self.client.callTool(token: self.token, name: "query-my-coupons", arguments: [:])
            self.coupons = findArrays(c).max(by: { $0.count < $1.count }) ?? []
            self.account = try await self.client.callTool(token: self.token, name: "query-my-account", arguments: [:])
            let o = try await self.client.callTool(token: self.token, name: "order-list", arguments: [:])
            self.orders = findArrays(o).max(by: { $0.count < $1.count }) ?? []
        }
    }

    static func summarize(_ v: JSONValue) -> String {
        if let t = v.dict["_text"]?.text, !t.isEmpty { return t }
        var parts: [String] = []
        func walk(_ value: JSONValue, depth: Int) {
            guard depth < 4 else { return }
            if case .object(let d) = value {
                for (k, val) in d.sorted(by: { $0.key < $1.key }) {
                    switch val {
                    case .number(let n):
                        if k.lowercased().contains("price") || k.lowercased().contains("amount") || k.lowercased().contains("total") || k.lowercased().contains("pay") {
                            parts.append("\(k)：\(formatPrice(n))")
                        }
                    case .string(let s):
                        if !s.isEmpty && s.count < 60 && !s.hasPrefix("http") {
                            parts.append("\(k)：\(s)")
                        }
                    default:
                        walk(val, depth: depth + 1)
                    }
                }
            } else if case .array(let a) = value {
                for item in a.prefix(5) { walk(item, depth: depth + 1) }
            }
        }
        walk(v, depth: 0)
        return parts.isEmpty ? "已返回，但没解析出金额" : parts.joined(separator: "\n")
    }
}

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        TabView {
            OrderView()
                .tabItem { Label("点餐", systemImage: "bag") }
            MineView()
                .tabItem { Label("我的", systemImage: "person") }
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .overlay {
            if store.busy { ProgressView().scaleEffect(1.4) }
        }
        .alert("提示", isPresented: Binding(
            get: { store.errorText != nil },
            set: { if !$0 { store.errorText = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "")
        }
    }
}

struct OrderView: View {
    @EnvironmentObject var store: AppStore
    @State private var city = ""
    @State private var keyword = ""
    @State private var showCart = false

    var categories: [String] {
        var seen: [String] = []
        for m in store.meals where !seen.contains(m.category) { seen.append(m.category) }
        return seen
    }

    var body: some View {
        NavigationStack {
            List {
                Section("选门店（到店取餐）") {
                    TextField("城市，如：深圳", text: $city)
                    TextField("关键词，如：海岸城", text: $keyword)
                    Button("搜门店") { store.searchStores(city: city, keyword: keyword) }
                    ForEach(store.stores) { s in
                        Button {
                            store.selectedStore = s
                            store.cart = [:]
                            store.loadMenu()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.name).foregroundStyle(.primary)
                                    if !s.address.isEmpty {
                                        Text(s.address).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if store.selectedStore?.id == s.id {
                                    Image(systemName: "checkmark").foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                }
                ForEach(categories, id: \.self) { cat in
                    Section(cat) {
                        ForEach(store.meals.filter { $0.category == cat }) { meal in
                            HStack(spacing: 12) {
                                if let url = URL(string: meal.image), meal.image.hasPrefix("http") {
                                    AsyncImage(url: url) { img in
                                        img.resizable().scaledToFill()
                                    } placeholder: {
                                        Color.gray.opacity(0.15)
                                    }
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                VStack(alignment: .leading) {
                                    Text(meal.name)
                                    if let p = meal.price {
                                        Text(formatPrice(p)).font(.subheadline).foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                Stepper(value: Binding(
                                    get: { store.cart[meal.code] ?? 0 },
                                    set: { store.cart[meal.code] = $0 }
                                ), in: 0...20) {
                                    Text("\(store.cart[meal.code] ?? 0)")
                                }
                                .fixedSize()
                            }
                        }
                    }
                }
            }
            .navigationTitle("麦当劳")
            .toolbar {
                Button("购物车（\(store.cartCount)）") { showCart = true }
                    .disabled(store.cartCount == 0)
            }
            .sheet(isPresented: $showCart) { CartView() }
        }
    }
}

struct CartView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.openURL) var openURL
    var body: some View {
        NavigationStack {
            List {
                ForEach(store.cartMeals, id: \.0.id) { meal, qty in
                    HStack {
                        Text(meal.name)
                        Spacer()
                        Text("×\(qty)")
                        if let p = meal.price {
                            Text(formatPrice(p * Double(qty))).foregroundStyle(.orange)
                        }
                    }
                }
                if let text = store.priceText {
                    Section("算价结果") { Text(text) }
                }
                Section {
                    Button("算价") { store.calculate() }
                    Button("下单") { store.createOrder() }
                    if let url = store.payURL {
                        Button("打开支付链接") { openURL(url) }
                    }
                }
            }
            .navigationTitle("购物车")
        }
    }
}

struct MineView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        NavigationStack {
            List {
                Section("积分") {
                    if let acc = store.account {
                        Text(AppStore.summarize(acc))
                    } else {
                        Text("点右上角刷新").foregroundStyle(.secondary)
                    }
                }
                Section("我的优惠券") {
                    ForEach(Array(store.coupons.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading) {
                            Text(item.str(["couponName", "name", "title"]).isEmpty ? "优惠券" : item.str(["couponName", "name", "title"]))
                            let sub = item.str(["expireTime", "endTime", "validEndTime", "description", "desc"])
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                Section("历史订单") {
                    ForEach(Array(store.orders.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading) {
                            let title = item.str(["storeName", "orderNo", "orderId", "name"])
                            Text(title.isEmpty ? "订单" : title)
                            let sub = [item.str(["orderTime", "createTime", "time"]), item.str(["status", "orderStatus", "statusName"])]
                                .filter { !$0.isEmpty }.joined(separator: " · ")
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle("我的")
            .toolbar {
                Button("刷新") { store.loadMine() }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var draft = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("MCP Token") {
                    SecureField("粘贴你的 Token", text: $draft)
                    Button("保存") { store.token = draft }
                    Text(store.token.isEmpty ? "还没保存 Token" : "已保存，存在手机本地")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("说明") {
                    Text("Token 在 open.mcd.cn/mcp 登录激活获取，代表你的会员身份，不要分享给任何人。")
                    Text("作者：衍远")
                }
            }
            .navigationTitle("设置")
            .onAppear { draft = store.token }
        }
    }
}
