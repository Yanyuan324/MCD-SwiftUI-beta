import SwiftUI
import CoreLocation

struct Store: Identifiable {
    let id: String
    let name: String
    let address: String
    let storeCode: String
    let beCode: String
    let distance: Double?
    var distanceText: String {
        guard let d = distance, d > 0 else { return "" }
        return d < 1000 ? "距你 \(Int(d)) 米" : String(format: "距你 %.1f 公里", d / 1000)
    }
}

@MainActor
final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: CLLocation?
    @Published var denied = false
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestOnce() async -> CLLocation? {
        if let loc = location { return loc }
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted { denied = true; return nil }
        return await withCheckedContinuation { cont in
            continuation = cont
            if status == .notDetermined { manager.requestWhenInUseAuthorization() }
            manager.requestLocation()
            Task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if let c = self.continuation { self.continuation = nil; c.resume(returning: self.location) }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.location = locations.last
            if let c = self.continuation { self.continuation = nil; c.resume(returning: locations.last) }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if let c = self.continuation { self.continuation = nil; c.resume(returning: nil) }
        }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let s = manager.authorizationStatus
            if s == .authorizedWhenInUse || s == .authorizedAlways { manager.requestLocation() }
            if s == .denied || s == .restricted { self.denied = true }
        }
    }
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
    var cartTotal: Double { cartMeals.reduce(0) { $0 + ($1.0.price ?? 0) * Double($1.1) } }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        errorText = nil
        Task {
            do { try await work() }
            catch { errorText = error.localizedDescription }
            busy = false
        }
    }

    static func parseStores(_ r: JSONValue) -> [Store] {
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
                    beCode: item.str(["beCode"]),
                    distance: item.field(["distance"])?.number
                ))
            }
        }
        return found.sorted { ($0.distance ?? .greatestFiniteMagnitude) < ($1.distance ?? .greatestFiniteMagnitude) }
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
            self.stores = Self.parseStores(r)
            if self.stores.isEmpty { self.errorText = "没找到门店，换个城市或关键词试试" }
        }
    }

    func searchNearby(location: CLLocation, autoSelect: Bool) async -> Bool {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            let args: [String: JSONValue] = [
                "searchType": .number(3),
                "beType": .number(1),
                "latitude": .number(location.coordinate.latitude),
                "longitude": .number(location.coordinate.longitude)
            ]
            let r = try await client.callTool(token: token, name: "query-nearby-stores", arguments: args)
            var found = Self.parseStores(r)
            if found.isEmpty {
                let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
                let pm = placemarks?.first
                let city = pm?.locality ?? pm?.administrativeArea ?? ""
                let keyword = pm?.subLocality ?? pm?.thoroughfare ?? pm?.name ?? ""
                if !city.isEmpty && !keyword.isEmpty {
                    let r2 = try await client.callTool(token: token, name: "query-nearby-stores", arguments: [
                        "searchType": .number(2), "beType": .number(1),
                        "city": .string(city), "keyword": .string(keyword)
                    ])
                    found = Self.parseStores(r2)
                }
            }
            stores = found
            if found.isEmpty {
                errorText = "附近没找到餐厅，点右上角放大镜手动搜"
                return false
            } else if autoSelect, let first = found.first {
                selectedStore = first
                cart = [:]
                loadMenu()
                return true
            }
            return false
        } catch {
            errorText = error.localizedDescription
            return false
        }
    }

    func loadMenu() {
        guard let store = selectedStore else { return }
        run {
            let args: [String: JSONValue] = [
                "storeCode": .string(store.storeCode),
                "orderType": .number(1),
                "beType": .number(1)
            ]
            let r = try await self.client.callTool(token: self.token, name: "query-meals", arguments: args)
            self.meals = Self.parseMeals(r)
            if self.meals.isEmpty {
                let msg = r.str(["message"])
                let raw = r.dict["_text"]?.text ?? ""
                self.errorText = "菜单没解析出来。" + (msg.isEmpty ? "" : "服务器说：\(msg)。") + (raw.isEmpty ? "" : "返回摘要：\(raw.prefix(300))")
            }
        }
    }

    static func parseMeals(_ root: JSONValue) -> [Meal] {
        let data = root.dict["data"] ?? root
        let detailMap = data.dict["meals"]?.dict ?? [:]
        var out: [Meal] = []
        var seen = Set<String>()
        func makeMeal(code: String, category: String) {
            guard !code.isEmpty, !seen.contains(code), let d = detailMap[code] else { return }
            let name = d.str(["name", "productName", "mealName", "title"])
            guard !name.isEmpty else { return }
            seen.insert(code)
            let price = d.field(["currentPrice", "price", "salePrice", "originalPrice"])?.number
            out.append(Meal(id: code, code: code, name: name, price: price,
                            image: d.str(["image", "imageUrl", "picUrl", "pictureUrl"]), category: category))
        }
        for cat in data.dict["categories"]?.list ?? [] {
            let catName = cat.str(["name", "categoryName", "title"])
            for item in cat.dict["meals"]?.list ?? [] {
                makeMeal(code: item.str(["code", "productCode"]), category: catName.isEmpty ? "全部" : catName)
            }
        }
        if out.isEmpty {
            for (code, _) in detailMap { makeMeal(code: code, category: "全部") }
        }
        if out.isEmpty {
            func walk(_ value: JSONValue, depth: Int) {
                guard depth < 7 else { return }
                switch value {
                case .object(let d):
                    let code = value.str(["productCode", "code", "mealCode"])
                    let name = value.str(["productName", "name", "mealName"])
                    if !code.isEmpty && !name.isEmpty && !seen.contains(code) {
                        seen.insert(code)
                        out.append(Meal(id: code, code: code, name: name,
                                        price: value.field(["currentPrice", "price", "salePrice"])?.number,
                                        image: value.str(["image", "imageUrl", "picUrl"]), category: "全部"))
                    }
                    for v in d.values { walk(v, depth: depth + 1) }
                case .array(let a):
                    for v in a { walk(v, depth: depth + 1) }
                default: break
                }
            }
            walk(root, depth: 0)
        }
        return out
    }

    private func orderArgs() -> [String: JSONValue] {
        let args: [String: JSONValue] = [
            "storeCode": .string(selectedStore?.storeCode ?? ""),
            "orderType": .number(1),
            "beType": .number(1),
            "items": .array(cartMeals.map { meal, qty in
                .object(["productCode": .string(meal.code), "quantity": .number(Double(qty))])
            })
        ]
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
            CartView()
                .tabItem { Label("购物车", systemImage: "cart") }
                .badge(store.cartCount)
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
    @StateObject private var locationManager = LocationManager()
    @State private var showMenu = false
    @State private var locating = false

    func locate() {
        locating = true
        Task {
            defer { locating = false }
            if let loc = await locationManager.requestOnce() {
                if await store.searchNearby(location: loc, autoSelect: true) {
                    showMenu = true
                }
            } else {
                store.errorText = locationManager.denied ? "定位权限没开，去系统设置里打开，或点右上角放大镜手动搜" : "定位失败，点右上角放大镜手动搜"
            }
        }
    }

    func pick(_ s: Store) {
        store.selectedStore = s
        store.cart = [:]
        store.loadMenu()
        showMenu = true
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { locate() } label: {
                        Label(locating ? "定位中…" : "获取定位", systemImage: "location")
                    }
                    .disabled(locating)
                    if let s = store.selectedStore {
                        Button { showMenu = true } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("当前餐厅：\(s.name)").foregroundStyle(.primary)
                                    if !s.distanceText.isEmpty {
                                        Text(s.distanceText).font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                Text("去点餐").foregroundStyle(.orange)
                            }
                        }
                    }
                }
                if !store.stores.isEmpty {
                    Section("附近餐厅") {
                        ForEach(store.stores) { s in
                            Button { pick(s) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(s.name).foregroundStyle(.primary)
                                        if !s.address.isEmpty {
                                            Text(s.address).font(.caption).foregroundStyle(.secondary)
                                        }
                                        if !s.distanceText.isEmpty {
                                            Text(s.distanceText).font(.caption).foregroundStyle(.orange)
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
                }
            }
            .navigationTitle("麦当劳")
            .toolbar {
                NavigationLink {
                    SearchStoresView(showMenu: $showMenu)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
            }
            .navigationDestination(isPresented: $showMenu) {
                MenuView()
            }
        }
    }
}

struct SearchStoresView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @Binding var showMenu: Bool
    @State private var city = ""
    @State private var keyword = ""

    var body: some View {
        List {
            Section("搜餐厅") {
                TextField("城市，如：深圳", text: $city)
                TextField("关键词，如：海岸城", text: $keyword)
                Button("搜门店") { store.searchStores(city: city, keyword: keyword) }
            }
            if !store.stores.isEmpty {
                Section("餐厅") {
                    ForEach(store.stores) { s in
                        Button {
                            store.selectedStore = s
                            store.cart = [:]
                            store.loadMenu()
                            dismiss()
                            showMenu = true
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.name).foregroundStyle(.primary)
                                    if !s.address.isEmpty {
                                        Text(s.address).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if !s.distanceText.isEmpty {
                                        Text(s.distanceText).font(.caption).foregroundStyle(.orange)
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
            }
        }
        .navigationTitle("搜索餐厅")
    }
}

struct MenuView: View {
    @EnvironmentObject var store: AppStore
    @State private var selectedCategory: String?
    @State private var showCart = false

    var categories: [String] {
        var seen: [String] = []
        for m in store.meals where !seen.contains(m.category) { seen.append(m.category) }
        return seen
    }
    var currentCategory: String { selectedCategory ?? categories.first ?? "" }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(categories, id: \.self) { cat in
                        Button {
                            selectedCategory = cat
                        } label: {
                            Text(cat)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .padding(.horizontal, 4)
                                .background(cat == currentCategory ? Color.white : Color.gray.opacity(0.12))
                                .foregroundStyle(cat == currentCategory ? .orange : .primary)
                        }
                    }
                }
            }
            .frame(width: 92)
            .background(Color.gray.opacity(0.12))

            List(store.meals.filter { $0.category == currentCategory }) { meal in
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
            .listStyle(.plain)
        }
        .navigationTitle(store.selectedStore?.name ?? "菜单")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(formatPrice(store.cartTotal))
                        .font(.headline).foregroundStyle(.orange)
                    Text("已选 \(store.cartCount) 件")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("结算") { showCart = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(store.cartCount == 0)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .sheet(isPresented: $showCart) { CartView() }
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
                        let d = acc.dict["data"] ?? acc
                        LabeledContent("可用积分", value: d.str(["availablePoint"]))
                        LabeledContent("本月到期", value: d.str(["currentMouthExpirePoint", "currentMonthExpirePoint"]))
                        LabeledContent("累计积分", value: d.str(["accumulativePoint"]))
                        LabeledContent("已用积分", value: d.str(["usedPoint"]))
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
                        NavigationLink {
                            OrderDetailView(item: item)
                        } label: {
                            VStack(alignment: .leading) {
                                let title = item.str(["storeName", "name"])
                                Text(title.isEmpty ? "订单" : title)
                                let sub = [item.str(["orderTime", "createTime", "time"]), item.str(["statusName", "status", "orderStatus"])]
                                    .filter { !$0.isEmpty }.joined(separator: " · ")
                                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                            }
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

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var draft = ""
    @State private var updateText: String?
    @State private var shareURL: URL?
    @State private var checking = false

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    func checkUpdate() {
        checking = true
        updateText = nil
        Task {
            defer { checking = false }
            do {
                let url = URL(string: "https://raw.githubusercontent.com/Yanyuan324/MCD-SwiftUI-beta/main/version.json")!
                var req = URLRequest(url: url)
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, _) = try await URLSession.shared.data(for: req)
                let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let latest = obj?["version"] as? String ?? ""
                let ipa = obj?["ipa"] as? String ?? ""
                if latest.isEmpty || latest == currentVersion {
                    updateText = "已是最新版（\(currentVersion)）"
                    return
                }
                updateText = "发现新版 \(latest)，正在下载…"
                let (tmp, _) = try await URLSession.shared.download(from: URL(string: ipa)!)
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("McDApp-\(latest).ipa")
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                updateText = "新版 \(latest) 已下载，选个签名软件打开"
                shareURL = dest
            } catch {
                updateText = "检查更新失败：\(error.localizedDescription)"
            }
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("MCP Token") {
                    SecureField("粘贴你的 Token", text: $draft)
                    Button("保存") { store.token = draft }
                    Text(store.token.isEmpty ? "还没保存 Token" : "已保存，存在手机本地")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("版本") {
                    Text("当前版本 \(currentVersion)")
                    Button(checking ? "检查中…" : "检查更新") { checkUpdate() }
                        .disabled(checking)
                    if let updateText {
                        Text(updateText).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("说明") {
                    Text("Token 在 open.mcd.cn/mcp 登录激活获取，代表你的会员身份，不要分享给任何人。")
                    Text("作者：衍远")
                }
            }
            .navigationTitle("设置")
            .onAppear { draft = store.token }
            .sheet(item: Binding(
                get: { shareURL.map { ShareItem(url: $0) } },
                set: { shareURL = $0?.url }
            )) { item in
                ShareSheet(url: item.url)
            }
        }
    }
}


struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}


struct OrderDetailView: View {
    @EnvironmentObject var store: AppStore
    let item: JSONValue
    @State private var detail: JSONValue?
    @State private var loading = false

    var source: JSONValue { detail ?? item }

    var rows: [(String, String)] {
        let d = source.dict["data"] ?? source
        let fields: [(String, [String])] = [
            ("门店", ["storeName"]),
            ("下单时间", ["orderTime", "createTime", "time"]),
            ("状态", ["statusName", "status", "orderStatus"]),
            ("订单号", ["orderNo", "orderId", "orderCode"]),
            ("取餐号", ["pickupCode", "takeMealCode", "mealCode", "pickCode"]),
            ("实付金额", ["realTotalAmount", "payAmount", "totalAmount", "amount"]),
            ("就餐方式", ["orderTypeName", "diningType", "takeWayName"])
        ]
        return fields.compactMap { label, keys in
            let v = d.str(keys)
            return v.isEmpty ? nil : (label, v)
        }
    }

    var mealLines: [String] {
        let d = source.dict["data"] ?? source
        var lines: [String] = []
        for arr in findArrays(d) {
            for it in arr {
                let name = it.str(["productName", "mealName", "name"])
                if name.isEmpty { continue }
                let qty = it.str(["quantity", "count", "num"])
                lines.append(qty.isEmpty ? name : "\(name) ×\(qty)")
            }
            if !lines.isEmpty { break }
        }
        return lines
    }

    var body: some View {
        List {
            Section("订单信息") {
                ForEach(rows, id: \.0) { label, value in
                    LabeledContent(label, value: value)
                }
                if rows.isEmpty { Text("暂无详情").foregroundStyle(.secondary) }
            }
            if !mealLines.isEmpty {
                Section("餐品") {
                    ForEach(mealLines, id: \.self) { Text($0) }
                }
            }
            if loading { ProgressView() }
        }
        .navigationTitle("订单详情")
        .task {
            let orderId = item.str(["orderId", "orderNo", "orderCode"])
            guard !orderId.isEmpty, detail == nil else { return }
            loading = true
            detail = try? await store.client.callTool(token: store.token, name: "query-order", arguments: [
                "orderId": .string(orderId)
            ])
            loading = false
        }
    }
}
