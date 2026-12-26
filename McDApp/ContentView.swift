import SwiftUI
import CoreLocation
import UIKit
import PhotosUI
import McdPayKit

struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct StorePeriodOption {
    let date: String
    let text: String
    var today: Bool = false
}

// 门店可预约窗口：reservationTimeOptions 原文时间，不做时段还原
struct ReservationWindow: Identifiable {
    let id: String
    let dateText: String
    let periodName: String
    let start: Date
    let end: Date
    var slots: [Date] {
        let cal = Calendar.current
        var first = start
        let minute = cal.component(.minute, from: first)
        let add = (15 - minute % 15) % 15
        if add > 0 { first = cal.date(byAdding: .minute, value: add, to: first) ?? first }
        var out: [Date] = []
        var slot = first
        while slot <= end {
            if slot > Date() { out.append(slot) }
            guard let next = cal.date(byAdding: .minute, value: 15, to: slot) else { break }
            slot = next
        }
        return out
    }
}

struct ReservationSelection {
    let date: Date
    let storeCode: String
    var addressID: String? = nil
}

struct Store: Identifiable {
    let id: String
    let name: String
    let address: String
    let storeCode: String
    let beCode: String
    let distance: Double?
    var latitude: Double? = nil
    var longitude: Double? = nil
    // 门店接口 reservationTimeOptions：如「早餐(05:14至10:15),午餐(10:44至14:15)」，各店时间不同
    var periodOptions: [StorePeriodOption] = []
    var reservation: Bool = false
    var isFavorite: Bool = false
    // MCP businessStatus/businessStartTime/businessEndTime：不是所有餐厅都 24 小时营业
    var businessStatus: Bool? = nil
    var businessStartTime: String = ""
    var businessEndTime: String = ""
    var isOpen: Bool { businessStatus ?? true }
    var businessHoursText: String {
        if businessStartTime.isEmpty && businessEndTime.isEmpty { return "" }
        return "\(businessStartTime)-\(businessEndTime)"
    }
    var businessStatusText: String {
        guard let businessStatus else { return "" }
        if businessStatus { return businessHoursText.isEmpty ? "营业中" : "营业中 \(businessHoursText)" }
        return businessHoursText.isEmpty ? "暂不营业" : "暂不营业 \(businessHoursText)"
    }
    var distanceText: String {
        guard let d = distance, d > 0 else { return "" }
        return d < 1000 ? "距你 \(Int(d)) 米" : String(format: "距你 %.1f 公里", d / 1000)
    }
}

// 当前餐厅的一个用餐时段（早餐/午餐/下午茶/夜市/宵夜）
struct MealPeriod: Equatable {
    let name: String
    let start: Date
    let end: Date
    var icon: String {
        switch name {
        case "早餐": return "sunrise.fill"
        case "午餐": return "sun.max.fill"
        case "下午茶": return "cup.and.saucer.fill"
        case "夜市": return "fork.knife"
        case "宵夜": return "moon.stars.fill"
        default: return "clock.fill"
        }
    }
    var endText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f.string(from: end)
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

struct Meal: Identifiable, Codable {
    let id: String
    let code: String
    let name: String
    let price: Double?
    let image: String
    let category: String
    var tags: [String] = []
    var originalPrice: Double? = nil
}

// 绑在购物车餐品上的优惠券：算价/下单时按 coveredQuantity 拆成单独商品项传 couponId + couponCode。
// 实测一张普通券的商品项 quantity=2 时服务端只认 1 件，剩余件数必须拆开按原价算；
// 买一送一这类券 coveredQuantity=2，整组传给服务端。
struct CouponBinding: Codable, Equatable {
    let couponId: String
    let couponCode: String
    let name: String
    var coveredQuantity: Int
}

struct CartItem: Identifiable, Codable {
    let id: String
    let meal: Meal
    var quantity: Int
    let roundList: JSONValue?
    var modification: JSONValue? = nil
    let specText: String
    let extraPrice: Double
    // 可选是为了兼容旧版购物车缓存（没有这个字段也能解码）
    var coupons: [CouponBinding]? = nil
    var boundCoupons: [CouponBinding] { coupons ?? [] }
    var couponCoveredQuantity: Int {
        min(quantity, boundCoupons.reduce(0) { $0 + max(0, $1.coveredQuantity) })
    }
    var couponNamesText: String {
        boundCoupons.map { $0.name }.joined(separator: "、")
    }
}

// calculate-price 返回的真实算价（金额已从分换成元）
struct CartQuote {
    let key: String
    let productPayable: Double
    let payable: Double
    let original: Double
    let discount: Double
    let deliveryFee: Double
    let packingFee: Double
    let enjoyedText: String
}

struct PayRequest: Identifiable {
    let id = UUID()
    let url: URL
}

// 堂食切外卖时，特制/规格没匹配上先攒在这里，弹窗确认后再加进外卖购物车
struct PendingDeliverySync: Identifiable {
    let id = UUID()
    let items: [CartItem]
    let issues: [String]
    let matchedCount: Int
    let oldTotal: Double
    let newTotal: Double
}

// 二选一券的虚拟套餐不在菜单里，点券后先选口味，再用虚拟商品编码 + roundList + 券码真实算价
struct VirtualCouponChoiceOption: Identifiable {
    let id: String
    let roundIndex: Int
    let choiceIndex: Int
    let name: String
}

struct PendingVirtualCouponChoice: Identifiable {
    let id = UUID()
    let coupon: MyCoupon
    let meal: Meal
    let rounds: [JSONValue]
    let options: [VirtualCouponChoiceOption]
}

// 当前门店可用券（query-store-coupons）：同一 couponId 可有多张券码，按券分组计数
struct StoreCoupon: Identifiable {
    let id: String
    let title: String
    var count: Int
    var productCodes: [String] = []
    var productNames: [String] = []
    var tradeDateTime: String = ""
    // 同一 couponId 的每一张券码都要留着，绑定算价时挑一张还没用过的
    var couponCodes: [String] = []
    var image: String = ""
    var discountOverride: String = ""
    // query-store-coupons 不返回订单立减券，这类券从 query-my-coupons 合并进来
    var isOrderCoupon: Bool = false
    var canUseInStore: Bool = true
    var canUseDelivery: Bool = true

    var expireText: String {
        CouponFieldSupport.datesInText(tradeDateTime).last ?? ""
    }
    var discountText: String {
        if !discountOverride.isEmpty { return discountOverride }
        if let r = title.range(of: #"[0-9]+(?:\.[0-9]+)?折"#, options: .regularExpression) {
            return String(title[r])
        }
        if let r = title.range(of: #"立减\s*[0-9]+(?:\.[0-9]+)?\s*元"#, options: .regularExpression) {
            return String(title[r]).replacingOccurrences(of: " ", with: "")
        }
        if let r = title.range(of: #"[0-9]+(?:\.[0-9]+)?\s*元"#, options: .regularExpression) {
            return "¥" + String(title[r]).filter { $0.isNumber || $0 == "." }
        }
        if title.contains("买一送一") || title.contains("买一赠一") { return "买一送一" }
        if title.contains("免费") { return "免费" }
        return ""
    }
    var asMyCoupon: MyCoupon { asMyCoupon(code: couponCodes.first ?? "") }
    func asMyCoupon(code: String) -> MyCoupon {
        MyCoupon(id: id, name: title, desc: productNames.joined(separator: "、"),
                 usableTime: tradeDateTime, expireTime: expireText, image: image,
                 statusText: "", productCodes: productCodes, productNames: productNames,
                 canUseInStore: canUseInStore, canUseDelivery: canUseDelivery,
                 couponId: id, couponCode: code, isOrderCoupon: isOrderCoupon)
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var token: String {
        didSet {
            UserDefaults.standard.set(token, forKey: "mcpToken")
            client.reset()
            cartQuote = nil
            scheduleCartQuoteRefresh()
        }
    }
    @Published var stores: [Store] = []
    @Published var selectedStore: Store? {
        didSet {
            if oldValue?.storeCode != selectedStore?.storeCode {
                scheduleMealPeriodMonitoring()
            } else {
                updateCurrentMealPeriod()
            }
            // 换餐厅后旧算价作废，券绑定重新校验（用不了会自动解绑并提示）
            scheduleCartQuoteRefresh()
        }
    }
    @Published var pickupReservation: ReservationSelection?
    @Published var deliveryReservation: ReservationSelection?
    var reservationDate: Date? {
        let selection = isDelivery ? deliveryReservation : pickupReservation
        guard let selection, selection.date > Date(),
              selection.storeCode == selectedStore?.storeCode else { return nil }
        if isDelivery, let addressID = selection.addressID,
           addressID != selectedAddress?.id { return nil }
        return selection.date
    }
    var reservationText: String {
        guard let date = reservationDate else { return "立即" }
        return Self.reservationDisplayText(date)
    }
    static func reservationDisplayText(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "今天 \(time)" }
        if cal.isDateInTomorrow(date) { return "明天 \(time)" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }
    static func reservationArgumentText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
    func setReservation(_ date: Date?) {
        if let date, let store = selectedStore {
            let selection = ReservationSelection(
                date: date, storeCode: store.storeCode,
                addressID: isDelivery ? selectedAddress?.id : nil)
            if isDelivery { deliveryReservation = selection } else { pickupReservation = selection }
        } else if isDelivery {
            deliveryReservation = nil
        } else {
            pickupReservation = nil
        }
        priceText = nil
        payURL = nil
        lastOrderedFingerprint = nil
        scheduleMealPeriodMonitoring()
        scheduleCartQuoteRefresh()
        loadMenu()
    }
    func reservationWindows() -> [ReservationWindow] {
        guard let store = selectedStore else { return [] }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        func minutes(_ text: String) -> Int? {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            return parts[0] * 60 + parts[1]
        }
        var out: [ReservationWindow] = []
        for option in store.periodOptions.sorted(by: { $0.date < $1.date }) {
            guard let day = dateFormatter.date(from: option.date),
                  let regex = try? NSRegularExpression(pattern: "([^,，()]+)\\(([^)]+)\\)")
            else { continue }
            let text = option.text as NSString
            for match in regex.matches(in: option.text,
                                       range: NSRange(location: 0, length: text.length)) {
                let name = text.substring(with: match.range(at: 1))
                    .trimmingCharacters(in: .whitespaces)
                for range in text.substring(with: match.range(at: 2)).split(separator: ",") {
                    let ends = range.split(separator: "至").map(String.init)
                    guard ends.count == 2, let startMin = minutes(ends[0]),
                          let endMin = minutes(ends[1]) else { continue }
                    let start = day.addingTimeInterval(TimeInterval(startMin * 60))
                    let end = day.addingTimeInterval(TimeInterval(endMin * 60 + 59))
                    guard end > Date() else { continue }
                    out.append(ReservationWindow(
                        id: "\(option.date)|\(name)|\(startMin)|\(endMin)",
                        dateText: option.date, periodName: name, start: start, end: end))
                }
            }
        }
        return out.sorted { $0.start < $1.start }
    }
    @Published var currentMealPeriod: MealPeriod?
    @Published var nextMealPeriod: MealPeriod?
    @Published var mealPeriodWarning: String?
    @Published var mealPeriodFinalWarning: String?
    var mealPeriodTask: Task<Void, Never>?
    var warnedMealPeriodKeys: Set<String> = []
    var warnedFinalMealPeriodKeys: Set<String> = []
    @Published var meals: [Meal] = []
    @Published var categoryImages: [String: String] = [:]
    @Published var pickupCartItems: [CartItem] = [] {
        didSet {
            Self.saveCart(pickupCartItems, key: "pickupCartCacheV1")
            if !isDelivery { scheduleCartQuoteRefresh() }
        }
    }
    @Published var deliveryCartItems: [CartItem] = [] {
        didSet {
            Self.saveCart(deliveryCartItems, key: "deliveryCartCacheV1")
            if isDelivery { scheduleCartQuoteRefresh() }
        }
    }
    @Published var cartQuote: CartQuote?
    @Published var cartQuoteLoading = false
    var cartQuoteTask: Task<Void, Never>?
    var cartQuoteGeneration = 0
    var cartItems: [CartItem] {
        get { isDelivery ? deliveryCartItems : pickupCartItems }
        set {
            if isDelivery { deliveryCartItems = newValue } else { pickupCartItems = newValue }
        }
    }
    @Published var busy = false
    @Published var errorText: String? {
        didSet { if let errorText { AppLog.log("error", errorText) } }
    }
    @Published var priceText: String?
    @Published var payURL: URL?
    @Published var payRequest: PayRequest?
    @Published var takeWayCode = "eat-in"
    @Published var takeWays: [(String, String)] = [("eat-in", "堂食"), ("take-in-store", "打包带走")]
    @Published var payExpireText: String?
    @Published var coupons: [JSONValue] = []
    @Published var storeCoupons: [StoreCoupon] = []
    var storeCouponsLoadedKey: String?
    var storeCouponsLoadingKey: String?
    @Published var account: JSONValue?
    @Published var orders: [JSONValue] = AppStore.cachedOrderHistory()

    @Published var selectedTab = 0
    @Published var mineResetToken = 0
    var lastMineTabTapAt: Date?
    func noteTabTap(_ tab: Int) {
        guard tab == 1 else { lastMineTabTapAt = nil; return }
        let now = Date()
        if let last = lastMineTabTapAt, now.timeIntervalSince(last) < 0.45 {
            lastMineTabTapAt = nil
            showSettings = false
            mineResetToken += 1
        } else {
            lastMineTabTapAt = now
        }
    }
    @Published var showSettings = false
    @Published var isDelivery = false {
        didSet {
            if oldValue != isDelivery {
                scheduleMealPeriodMonitoring()
                scheduleCartQuoteRefresh()
            }
        }
    }
    @Published var creatingOrder = false
    @Published var payReturnRefreshToken = 0
    @Published var autoClaimText: String?
    @Published var pendingVirtualCouponChoice: PendingVirtualCouponChoice?
    // 虚拟二选一券算价被服务端拒绝时，按餐厅/方式/预约记住不可用原因，浮窗和我的优惠券都不再显示可用
    @Published var virtualCouponUnavailableReasons: [String: String] = [:]
    @Published var pendingDeliverySync: PendingDeliverySync?
    @Published var priceChangeBadge: String?
    @Published var priceChangeUp = true
    @Published var priceChangeToken = 0
    @Published var menuLoadError: String?
    @Published var cloudMenuSupplementText: String?
    @Published var showPayReturnPrompt = false
    var didAutoClaim = false
    var pendingCoupon: MyCoupon?
    var applyingCoupon = false
    var awaitingPayReturn = false
    var lastOrderedFingerprint: String?
    @Published var addresses: [DeliveryAddress] = []
    @Published var allAddresses: [DeliveryAddress] = []
    var hiddenAddressIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "hiddenAddressIDs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "hiddenAddressIDs") }
    }
    func hideAddress(_ id: String) {
        var h = hiddenAddressIDs; h.insert(id); hiddenAddressIDs = h
        addresses = allAddresses.filter { !h.contains($0.id) }
        if selectedAddress?.id == id { clearPersistedDeliveryAddress() }
    }
    func restoreAddress(_ id: String) {
        var h = hiddenAddressIDs; h.remove(id); hiddenAddressIDs = h
        addresses = allAddresses.filter { !h.contains($0.id) }
    }
    @Published var selectedAddress: DeliveryAddress?
    @Published var matchedDeliveryAddressIDs: [String]?
    var persistedDeliveryStoreCode: String? {
        get { UserDefaults.standard.string(forKey: "deliveryAddressStoreCodeV1") }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: "deliveryAddressStoreCodeV1") }
            else { UserDefaults.standard.removeObject(forKey: "deliveryAddressStoreCodeV1") }
        }
    }
    func persistDeliveryAddress(_ addr: DeliveryAddress?, storeCode: String?) {
        if let addr, let data = try? JSONEncoder().encode(addr) {
            UserDefaults.standard.set(data, forKey: "deliveryAddressCacheV1")
        } else {
            UserDefaults.standard.removeObject(forKey: "deliveryAddressCacheV1")
        }
        persistedDeliveryStoreCode = storeCode
    }
    func clearPersistedDeliveryAddress() {
        selectedAddress = nil
        matchedDeliveryAddressIDs = nil
        persistDeliveryAddress(nil, storeCode: nil)
    }
    // 更换堂食餐厅后，之前匹配的配送地址作废，下次切外卖重新匹配
    func notePickupStoreChanged(to storeCode: String) {
        if let base = persistedDeliveryStoreCode, base != storeCode {
            clearPersistedDeliveryAddress()
        }
    }
    @Published var mealSpecCache: [String: Bool] = [:]
    @Published var checkingSpecCodes: Set<String> = []
    var mealRoundsCache: [String: [JSONValue]] = [:]
    var mealDescriptionCache: [String: String] = [:]
    var mealDetailImageCache: [String: String] = [:]
    // 预览图补图：参考餐厅图库 + exact 子项图缓存，版本号变化让各页重绘借到的图
    @Published var mealImageCacheVersion = 0
    var referenceImageTask: Task<Void, Never>?
    var exactImagePrefetchTask: Task<Void, Never>?
    var exactImagePrefetchQueue: [(code: String, name: String)] = []
    var exactImagePrefetchQueuedCodes: Set<String> = []
    // 2026-12-26 MCP 实测抽查 39 家餐厅晚餐菜单：武汉宝利金 130 个餐品最齐（15 分类含麦咖啡），
    // 南京新百 125、武汉江汉路大汉口 124 作备选；参考店拉不到/太少时依次换备选
    static let referenceImageStoreCodes = ["1960073", "1990346", "1960138"]
    var mealModificationCache: [String: JSONValue] = [:]
    var pickupStore: Store?
    @Published var currentLocation: CLLocation?

    let client = MCPClient()

    init() {
        token = UserDefaults.standard.string(forKey: "mcpToken") ?? ""
        pickupCartItems = Self.cachedCart(key: "pickupCartCacheV1")
        deliveryCartItems = Self.cachedCart(key: "deliveryCartCacheV1")
        if let data = UserDefaults.standard.data(forKey: "deliveryAddressCacheV1") {
            selectedAddress = try? JSONDecoder().decode(DeliveryAddress.self, from: data)
        }
    }

    static func cachedCart(key: String) -> [CartItem] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([CartItem].self, from: data) else { return [] }
        return list.filter { $0.quantity > 0 }
    }

    static func saveCart(_ items: [CartItem], key: String) {
        if items.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func cachedOrderHistory() -> [JSONValue] {
        guard let data = UserDefaults.standard.data(forKey: "orderHistoryCacheV1"),
              let list = try? JSONDecoder().decode([JSONValue].self, from: data) else { return [] }
        return list
    }

    // MARK: - 用餐时段
    // 菜单接口不带时段；时段来自门店 reservationTimeOptions（实测各店不同，如早餐 05:14-10:15 / 07:14-10:15）。
    // 那是可预约下单窗口，比真实时段各缩了约 14 分钟（早餐真实 05:00-10:29、午餐 10:30-14:29），
    // 解析时把 :14/:44 的开始往前推 14 分钟、:15/:45 的结束往后推 14 分钟还原。
    // 门店没给时段（再来一单等）时用全国常见时段兜底。
    static func mealPeriodTemplate(_ store: Store?) -> [(name: String, startMin: Int, endMin: Int)] {
        func minutes(_ text: String) -> Int? {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            return parts[0] * 60 + parts[1]
        }
        // 取日期最晚的一份（通常是明天全天），当作每天的模板
        if let option = store?.periodOptions.max(by: { $0.date < $1.date }),
           let regex = try? NSRegularExpression(pattern: "([^,，()]+)\\(([^)]+)\\)") {
            let text = option.text as NSString
            var result: [(String, Int, Int)] = []
            for match in regex.matches(in: option.text, range: NSRange(location: 0, length: text.length)) {
                let name = text.substring(with: match.range(at: 1))
                    .trimmingCharacters(in: .whitespaces)
                for range in text.substring(with: match.range(at: 2)).split(separator: ",") {
                    let ends = range.split(separator: "至").map(String.init)
                    guard ends.count == 2, var start = minutes(ends[0]), var end = minutes(ends[1])
                    else { continue }
                    if start % 60 == 14 || start % 60 == 44 { start -= 14 }
                    if end % 60 == 15 || end % 60 == 45 { end += 14 }
                    result.append((name, start, end))
                }
            }
            if !result.isEmpty { return result }
        }
        return [("宵夜", 0, 299), ("早餐", 300, 629), ("午餐", 630, 869),
                ("下午茶", 870, 1019), ("夜市", 1020, 1319), ("宵夜", 1320, 1439)]
    }

    func mealPeriods(around now: Date = Date()) -> [MealPeriod] {
        let cal = Calendar.current
        let template = Self.mealPeriodTemplate(selectedStore)
        var periods: [MealPeriod] = []
        for dayOffset in -1...2 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now))
            else { continue }
            for item in template {
                let start = day.addingTimeInterval(TimeInterval(item.startMin * 60))
                // 结束分钟含当分钟，如 10:29 指到 10:29:59
                let end = day.addingTimeInterval(TimeInterval(item.endMin * 60 + 59))
                periods.append(MealPeriod(name: item.name, start: start, end: end))
            }
        }
        periods.sort { $0.start < $1.start }
        // 宵夜跨零点被拆成两段，合并成一段
        var merged: [MealPeriod] = []
        for period in periods {
            if let last = merged.last, last.name == period.name,
               period.start.timeIntervalSince(last.end) <= 120 {
                merged[merged.count - 1] = MealPeriod(name: last.name, start: last.start, end: period.end)
            } else {
                merged.append(period)
            }
        }
        return merged
    }

    func updateCurrentMealPeriod(now: Date = Date()) {
        let periods = mealPeriods(around: now)
        currentMealPeriod = periods.first { $0.start <= now && now <= $0.end }
        nextMealPeriod = periods.first { $0.start > now }
    }

    func mealPeriodKey(_ period: MealPeriod) -> String {
        "\(selectedStore?.storeCode ?? "")|\(isDelivery ? "delivery" : "pickup")|\(period.name)|\(Int(period.start.timeIntervalSince1970))"
    }

    // 菜单是在哪个时段加载的，记下来；下次加载发现时段变了就清失效餐品
    // （含退出重进、后台回来跨时段的情况）
    var lastMenuPeriodKeys: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "lastMenuPeriodKeysV1") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "lastMenuPeriodKeysV1") }
    }

    func scheduleMealPeriodMonitoring() {
        mealPeriodTask?.cancel()
        mealPeriodTask = nil
        updateCurrentMealPeriod()
        guard let storeCode = selectedStore?.storeCode,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        mealPeriodTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.selectedStore?.storeCode == storeCode else { return }
                let now = Date()
                self.updateCurrentMealPeriod(now: now)
                if let reservation = self.reservationDate {
                    if now >= reservation {
                        self.setReservation(nil)
                        return
                    }
                    let sleep = min(max(reservation.timeIntervalSince(now), 1), 3600)
                    try? await Task.sleep(nanoseconds: UInt64(sleep * 1_000_000_000))
                    continue
                }
                if let current = self.currentMealPeriod {
                    let remain = current.end.timeIntervalSince(now)
                    if remain <= 60 {
                        self.warnMealPeriodEndingInOneMinute(current)
                    } else if remain <= 300 {
                        self.warnMealPeriodEndingSoon(current)
                    }
                    // 睡到「剩 5 分钟」「剩 1 分钟」或时段结束，哪个先到；最多睡 1 小时防系统时钟变化
                    let wake = remain > 300 ? current.end.addingTimeInterval(-300)
                               : remain > 60 ? current.end.addingTimeInterval(-60)
                                            : current.end.addingTimeInterval(1)
                    let sleep = min(max(wake.timeIntervalSince(now), 1), 3600)
                    try? await Task.sleep(nanoseconds: UInt64(sleep * 1_000_000_000))
                    if Task.isCancelled { return }
                    if Date() > current.end {
                        // 到点：刷新菜单并清失效餐品；失败 1 分钟后重试
                        if !(await self.handleMealPeriodTransition(from: current)) {
                            try? await Task.sleep(nanoseconds: 60_000_000_000)
                        }
                    }
                } else if let next = self.nextMealPeriod {
                    // 时段间隙（还没开餐）：等下一个时段开始再刷新
                    let sleep = min(max(next.start.timeIntervalSince(now), 1), 3600)
                    try? await Task.sleep(nanoseconds: UInt64(sleep * 1_000_000_000))
                    if Task.isCancelled { return }
                    if Date() >= next.start, !self.meals.isEmpty {
                        _ = await self.handleMealPeriodTransition(from: next)
                    }
                } else {
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                }
            }
        }
    }

    func warnMealPeriodEndingSoon(_ period: MealPeriod) {
        let key = mealPeriodKey(period)
        guard !warnedMealPeriodKeys.contains(key) else { return }
        warnedMealPeriodKeys.insert(key)
        let nextName = nextMealPeriod?.name ?? "下一时段"
        mealPeriodWarning = "\(period.name)时段还剩约 5 分钟，\(period.endText) 后切到\(nextName)，菜单会自动刷新，\(period.name)餐品可能失效。想吃这时段的尽快下单哦"
    }

    func warnMealPeriodEndingInOneMinute(_ period: MealPeriod) {
        let key = mealPeriodKey(period)
        guard !warnedFinalMealPeriodKeys.contains(key) else { return }
        warnedFinalMealPeriodKeys.insert(key)
        warnedMealPeriodKeys.insert(key)
        mealPeriodWarning = nil
        let nextName = nextMealPeriod?.name ?? "下一时段"
        mealPeriodFinalWarning = "\(period.name)时段仅剩 1 分钟，\(period.endText) 后切到\(nextName)，菜单会自动刷新，\(period.name)餐品可能失效。想吃这时段的现在就下单哦"
    }

    // 回前台时检查：后台期间跨了时段就刷新；正好剩 5 分钟/1 分钟内也提醒
    func checkMealPeriodOnActive() {
        guard selectedStore != nil else { return }
        updateCurrentMealPeriod()
        if let current = currentMealPeriod, current.end.timeIntervalSinceNow > 0 {
            if current.end.timeIntervalSinceNow <= 60 {
                warnMealPeriodEndingInOneMinute(current)
            } else if current.end.timeIntervalSinceNow <= 300 {
                warnMealPeriodEndingSoon(current)
            }
        }
        scheduleMealPeriodMonitoring()
        if reservationDate == nil, !meals.isEmpty, let current = currentMealPeriod {
            let modeKey = "\(selectedStore?.storeCode ?? "")|\(isDelivery ? "delivery" : "pickup")"
            if let last = lastMenuPeriodKeys[modeKey], last != mealPeriodKey(current) {
                loadMenu()
            }
        }
    }

    func refreshSelectedStorePeriodOptions() async {
        guard let current = selectedStore else { return }
        var found: [Store] = []
        if isDelivery, let addr = selectedAddress {
            found = (try? await deliveryStores(for: addr)) ?? []
        }
        if found.first(where: { $0.storeCode == current.storeCode })?.periodOptions.isEmpty ?? true {
            if let r = try? await client.callTool(token: token, name: "query-nearby-stores",
                                                  arguments: ["beType": .number(1), "searchType": .number(1)]) {
                found = Self.parseStores(r)
            }
        }
        if let fresh = found.first(where: { $0.storeCode == current.storeCode }),
           !fresh.periodOptions.isEmpty {
            var updated = current
            updated.periodOptions = fresh.periodOptions
            updated.reservation = fresh.reservation
            selectedStore = updated
            if !isDelivery { pickupStore = updated }
        }
    }

    func handleMealPeriodTransition(from old: MealPeriod) async -> Bool {
        await refreshSelectedStorePeriodOptions()
        updateCurrentMealPeriod()
        busy = true
        defer { busy = false }
        do {
            try await loadMenuAsync()
        } catch {
            menuLoadError = "时段切换后菜单刷新失败，先看旧菜单：\(error.localizedDescription)"
            return false
        }
        if let current = currentMealPeriod {
            var text = "已进入\(current.name)时段，菜单已刷新"
            if let removed = lastPeriodRemovedNames, !removed.isEmpty {
                text += "，失效餐品已移出购物车：\(removed.joined(separator: "、"))"
            }
            autoClaimText = text
        }
        lastPeriodRemovedNames = nil
        return true
    }

    var lastPeriodRemovedNames: [String]?

    // 时段变了以后，购物车里新菜单没有的餐品、规格选项没了的套餐，移出去
    func pruneCartForNewPeriod() async {
        guard !cartItems.isEmpty, !meals.isEmpty else { return }
        var kept: [CartItem] = []
        var removed: [String] = []
        for item in cartItems {
            guard let meal = meals.first(where: { $0.code == item.meal.code }) else {
                removed.append(item.meal.name)
                continue
            }
            var valid = true
            let comboCodes = (item.roundList?.list ?? []).flatMap {
                ($0.dict["comboItemList"]?.list ?? []).map { $0.str(["code", "productCode"]) }
            }.filter { !$0.isEmpty }
            if !comboCodes.isEmpty || item.modification != nil {
                if let rounds = try? await fetchMealRounds(meal) {
                    let choiceCodes = Set(rounds.flatMap {
                        MealDetailView.choices($0).map { $0.str(["code", "productCode"]) }
                    })
                    if !comboCodes.allSatisfy({ choiceCodes.contains($0) }) { valid = false }
                    if item.modification != nil && mealModificationCache[meal.code] == nil { valid = false }
                }
            }
            if valid {
                kept.append(CartItem(id: item.id, meal: meal, quantity: item.quantity,
                                     roundList: item.roundList, modification: item.modification,
                                     specText: item.specText, extraPrice: item.extraPrice,
                                     coupons: item.boundCoupons))
            } else {
                removed.append(item.meal.name)
            }
        }
        if !removed.isEmpty {
            cartItems = kept
            lastPeriodRemovedNames = removed
            autoClaimText = "菜单时段变了，失效餐品已移出购物车：\(removed.joined(separator: "、"))"
        }
    }

    func validateAndSaveToken(_ raw: String) async throws {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw MCPError.message("先填 Token") }
        let probe = MCPClient()
        let r = try await probe.callTool(token: t, name: "query-my-account", arguments: [:])
        if case .bool(false) = r.dict["success"] ?? .null {
            let msg = r.str(["message", "msg"])
            throw MCPError.message(msg.isEmpty ? "Token 验证失败，检查一下再保存" : msg)
        }
        if let code = r.dict["code"]?.number, code != 200 {
            let msg = r.str(["message", "msg"])
            throw MCPError.message(msg.isEmpty ? "Token 验证失败（\(Int(code))）" : msg)
        }
        token = t
    }

    var cartCount: Int { cartItems.reduce(0) { $0 + $1.quantity } }
    var cartHasMissingPrice: Bool {
        cartItems.contains {
            $0.meal.price == nil && !($0.meal.category == "优惠券" && !$0.boundCoupons.isEmpty)
        }
    }
    var cartLocalTotal: Double {
        let total = cartItems.reduce(Decimal(0)) { sum, item in
            sum + ((Decimal(string: String(item.meal.price ?? 0)) ?? 0) + (Decimal(string: String(item.extraPrice)) ?? 0)) * Decimal(item.quantity)
        }
        return NSDecimalNumber(decimal: total).doubleValue
    }
    // 底部/结算显示真实算价的商品应付（不含配送/打包费，结算页另行列出）；
    // 算价还没回来或购物车已变时先显示本地菜单价合计
    var freshCartQuote: CartQuote? {
        guard let cartQuote, cartQuote.key == cartQuoteKey else { return nil }
        return cartQuote
    }
    var cartTotal: Double { freshCartQuote?.productPayable ?? cartLocalTotal }
    var cartBoundCouponCodes: Set<String> {
        Set((pickupCartItems + deliveryCartItems).flatMap { $0.boundCoupons.map { $0.couponCode } })
    }
    // 数量变少时先砍掉超出件数的券绑定（从最后一张开始），避免一张券罩住不存在的件数
    static func prunedCoupons(_ coupons: [CouponBinding], quantity: Int) -> [CouponBinding] {
        var remaining = quantity
        var out: [CouponBinding] = []
        for var binding in coupons {
            guard remaining > 0 else { break }
            binding.coveredQuantity = min(binding.coveredQuantity, remaining)
            if binding.coveredQuantity > 0 {
                out.append(binding)
                remaining -= binding.coveredQuantity
            }
        }
        return out
    }
    func setCartQuantity(itemID: String, quantity: Int) {
        guard let i = cartItems.firstIndex(where: { $0.id == itemID }) else { return }
        if quantity <= 0 {
            cartItems.remove(at: i)
        } else {
            var cappedQuantity = min(20, quantity)
            // 虚拟券商品不能脱离券单独买，数量最多只能等于绑券覆盖件数
            if cartItems[i].meal.category == "优惠券", cartItems[i].couponCoveredQuantity > 0 {
                cappedQuantity = min(cappedQuantity, cartItems[i].couponCoveredQuantity)
            }
            cartItems[i].quantity = cappedQuantity
            cartItems[i].coupons = Self.prunedCoupons(cartItems[i].boundCoupons,
                                                     quantity: cartItems[i].quantity)
        }
    }
    static func itemsTotal(_ items: [CartItem]) -> Double {
        let total = items.reduce(Decimal(0)) { sum, item in
            sum + ((Decimal(string: String(item.meal.price ?? 0)) ?? 0) + (Decimal(string: String(item.extraPrice)) ?? 0)) * Decimal(item.quantity)
        }
        return NSDecimalNumber(decimal: total).doubleValue
    }
    func plainQuantity(_ meal: Meal) -> Int {
        cartItems.first(where: { $0.id == meal.code })?.quantity ?? 0
    }
    func setPlainQuantity(_ meal: Meal, _ qty: Int) {
        if qty > plainQuantity(meal), meal.price == nil {
            errorText = "「\(meal.name)」没拿到价格，先不加入，刷新菜单再试"
            return
        }
        if qty <= 0 {
            cartItems.removeAll { $0.id == meal.code }
        } else if let i = cartItems.firstIndex(where: { $0.id == meal.code }) {
            cartItems[i].quantity = qty
            cartItems[i].coupons = Self.prunedCoupons(cartItems[i].boundCoupons, quantity: qty)
        } else {
            cartItems.append(CartItem(id: meal.code, meal: meal, quantity: qty, roundList: nil, specText: "", extraPrice: 0))
        }
    }
    func fetchMealRounds(_ meal: Meal) async throws -> [JSONValue] {
        if let cached = mealRoundsCache[meal.code] { return cached }
        checkingSpecCodes.insert(meal.code)
        defer { checkingSpecCodes.remove(meal.code) }
        var detailArgs = toolArgs()
        detailArgs["code"] = .string(meal.code)
        let r = try await client.callTool(token: token, name: "query-meal-detail", arguments: detailArgs)
        let data = r.dict["data"] ?? r
        let rounds = data.dict["rounds"]?.list ?? []
        let detailObjects = [data, data.dict["meal"] ?? .null, data.dict["product"] ?? .null, data.dict["detail"] ?? .null]
        for obj in detailObjects {
            let desc = obj.str(["description", "desc", "detailDesc", "productDesc", "mealDesc", "introduction", "intro"])
            if !desc.isEmpty { mealDescriptionCache[meal.code] = desc; break }
        }
        for obj in detailObjects {
            let img = normalizeImageURL(obj.str(["image", "imageUrl", "mainImage", "mainImageUrl", "productImage", "cover", "coverUrl"]))
            if !img.isEmpty { mealDetailImageCache[meal.code] = img; break }
        }
        for obj in detailObjects {
            if let mod = ModificationSupport.modification(in: obj) {
                mealModificationCache[meal.code] = mod
                break
            }
        }
        mealRoundsCache[meal.code] = rounds
        mealSpecCache[meal.code] = !rounds.isEmpty || mealModificationCache[meal.code] != nil
        // 规格子项本身不带图，但子项编码查详情能拿到 exact 预览图，后台逐个补进缓存
        let choiceItems = rounds.flatMap { MealDetailView.choices($0) }.map {
            (code: $0.str(["code", "productCode", "mealCode", "itemCode"]),
             name: $0.str(["name", "productName", "mealName", "title"]))
        }
        prefetchExactMealImages(choiceItems)
        return rounds
    }
    func addSpecItem(meal: Meal, quantity: Int, roundList: JSONValue?, modification: JSONValue? = nil,
                     specText: String, extraPrice: Double, coupon: CouponBinding? = nil) {
        let id = meal.code + "|" + specText
        if let i = cartItems.firstIndex(where: { $0.id == id }) {
            cartItems[i].quantity = min(20, cartItems[i].quantity + quantity)
            if let coupon, !cartItems[i].boundCoupons.contains(where: { $0.couponCode == coupon.couponCode }) {
                cartItems[i].coupons = cartItems[i].boundCoupons + [coupon]
            }
            cartItems[i].coupons = Self.prunedCoupons(cartItems[i].boundCoupons,
                                                     quantity: cartItems[i].quantity)
        } else {
            cartItems.append(CartItem(id: id, meal: meal, quantity: quantity, roundList: roundList,
                                      modification: modification, specText: specText, extraPrice: extraPrice,
                                      coupons: coupon.map { [$0] }))
        }
    }
    // 购物车里改规格：替换原项（位置不变）；改成和已有项同规格时合并数量
    func replaceSpecItem(oldID: String, meal: Meal, quantity: Int, roundList: JSONValue?,
                         modification: JSONValue? = nil, specText: String, extraPrice: Double) {
        let id = specText.isEmpty && roundList == nil && modification == nil ? meal.code : meal.code + "|" + specText
        guard let oldIdx = cartItems.firstIndex(where: { $0.id == oldID }) else {
            addSpecItem(meal: meal, quantity: quantity, roundList: roundList,
                        modification: modification, specText: specText, extraPrice: extraPrice)
            return
        }
        let oldCoupons = cartItems[oldIdx].boundCoupons
        if id != oldID, let dupIdx = cartItems.firstIndex(where: { $0.id == id }) {
            cartItems[dupIdx].quantity = min(20, cartItems[dupIdx].quantity + quantity)
            var merged = cartItems[dupIdx].boundCoupons
            for binding in oldCoupons where !merged.contains(where: { $0.couponCode == binding.couponCode }) {
                merged.append(binding)
            }
            cartItems[dupIdx].coupons = Self.prunedCoupons(merged, quantity: cartItems[dupIdx].quantity)
            cartItems.remove(at: oldIdx)
            return
        }
        cartItems[oldIdx] = CartItem(id: id, meal: meal, quantity: quantity, roundList: roundList,
                                     modification: modification, specText: specText, extraPrice: extraPrice,
                                     coupons: Self.prunedCoupons(oldCoupons, quantity: quantity))
    }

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
                    distance: item.field(["distance"])?.number,
                    latitude: item.field(["latitude", "lat", "storeLatitude", "poiLatitude", "y"])?.number,
                    longitude: item.field(["longitude", "lng", "lon", "storeLongitude", "poiLongitude", "x"])?.number,
                    periodOptions: (item.dict["reservationTimeOptions"]?.list ?? []).compactMap { option in
                        let text = option.str(["reservationOptionText"])
                        return text.isEmpty ? nil : StorePeriodOption(
                            date: option.str(["date"]), text: text,
                            today: option.dict["today"]?.text == "是")
                    },
                    reservation: item.dict["reservation"]?.text == "是",
                    businessStatus: item.dict["businessStatus"].map { $0.text == "是" || $0.text == "true" || $0.text == "1" },
                    businessStartTime: item.str(["businessStartTime"]),
                    businessEndTime: item.str(["businessEndTime"])
                ))
            }
        }
        return found.sorted { ($0.distance ?? .greatestFiniteMagnitude) < ($1.distance ?? .greatestFiniteMagnitude) }
    }

    /// 登录模式收藏餐厅：官方收藏的店在选餐厅列表里排前面并标星，
    /// 只标记 MCP 列表里已有的店，不拿云端数据直接下单。
    func markFavoriteStores() {
        guard LoginMode.enabled(LoginMode.favoritesKey) else { return }
        Task {
            let wallet = McdNativeWalletBridge.shared
            await wallet.loadConfiguration()
            guard wallet.configured else { return }
            await wallet.loadCloudFavorites(
                latitude: currentLocation?.coordinate.latitude,
                longitude: currentLocation?.coordinate.longitude)
            guard LoginMode.enabled(LoginMode.favoritesKey) else { return }
            let codes = Set(wallet.cloudFavorites.filter { $0.beType == 1 }.map(\.storeCode))
            stores = stores.map { store in
                var copy = store
                copy.isFavorite = codes.contains(store.storeCode)
                return copy
            }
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
            self.stores = Self.parseStores(r)
            self.markFavoriteStores()
            if self.stores.isEmpty { self.errorText = "没找到门店，换个城市或关键词试试" }
        }
    }

    func searchNearby(location: CLLocation, autoSelect: Bool) async -> Bool {
        currentLocation = location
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
            markFavoriteStores()
            if found.isEmpty {
                errorText = "附近没找到餐厅，点右上角放大镜手动搜"
                return false
            } else if autoSelect, let first = found.first(where: { $0.isOpen }) ?? found.first {
                if let previous = selectedStore, previous.id != first.id {
                    cartItems = []
                }
                notePickupStoreChanged(to: first.storeCode)
                selectedStore = first
                loadMenu()
                return true
            }
            return false
        } catch {
            errorText = error.localizedDescription
            return false
        }
    }

    func toolArgs() -> [String: JSONValue] {
        var args: [String: JSONValue] = [
            "storeCode": .string(selectedStore?.storeCode ?? ""),
            "orderType": .number(isDelivery ? 2 : 1),
            "beType": .number(isDelivery ? 2 : 1)
        ]
        if isDelivery, let be = selectedStore?.beCode, !be.isEmpty {
            args["beCode"] = .string(be)
        }
        if let reservationDate {
            args["reservationDate"] = .string(Self.reservationArgumentText(reservationDate))
        }
        return args
    }

    var storeCouponsKey: String? {
        guard let store = selectedStore else { return nil }
        return "\(token.hashValue)|\(store.storeCode)|\(isDelivery ? 2 : 1)|\(isDelivery ? store.beCode : "")|\(reservationDate.map(Self.reservationArgumentText) ?? "")"
    }

    // 门店可用券只作左下角浮窗提醒：静默加载，失败不弹窗、不挡点餐
    func loadStoreCoupons(force: Bool = false) {
        guard let key = storeCouponsKey,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            storeCoupons = []
            storeCouponsLoadedKey = nil
            return
        }
        if storeCouponsLoadingKey == key { return }
        if !force && storeCouponsLoadedKey == key { return }
        if storeCouponsLoadedKey != key { storeCoupons = [] }
        storeCouponsLoadingKey = key
        let args = toolArgs()
        let delivery = isDelivery
        let effectiveDate = reservationDate ?? Date()
        let hasReservation = reservationDate != nil
        Task {
            defer { if storeCouponsLoadingKey == key { storeCouponsLoadingKey = nil } }
            var merged: [StoreCoupon] = []
            var loadedAny = false
            do {
                let r = try await client.callTool(token: token, name: "query-store-coupons", arguments: args)
                guard storeCouponsKey == key else { return }
                merged = Self.parseStoreCoupons(r)
                loadedAny = true
            } catch {
                // 门店券查不到时仍继续查订单立减券
            }
            do {
                // 实测 query-store-coupons 只给品项券，下单立减/满减等订单券不在里面，
                // 必须再查我的优惠券，把当前渠道可用的订单券合并进来，浮窗张数才对得上
                let r = try await client.callTool(token: token, name: "query-my-coupons", arguments: [:])
                guard storeCouponsKey == key else { return }
                merged = Self.parseOrderCoupons(r, into: merged, isDelivery: delivery,
                                                effectiveDate: effectiveDate,
                                                hasReservation: hasReservation)
                loadedAny = true
            } catch {
                // 订单券查不到时保留已查到的门店券
            }
            guard storeCouponsKey == key, loadedAny else { return }
            merged = await validateVirtualChoiceCoupons(merged, key: key)
            guard storeCouponsKey == key else { return }
            storeCoupons = merged
            storeCouponsLoadedKey = key
            prefetchExactMealImages(storeCoupons.flatMap { coupon in
                coupon.productCodes.map { (code: $0, name: coupon.productNames.first ?? "") }
            })
        }
    }

    static func parseStoreCoupons(_ r: JSONValue) -> [StoreCoupon] {
        let direct = r.dict["data"]?.list ?? []
        let arrays = direct.contains(where: { !$0.str(["title", "couponName", "name"]).isEmpty })
            ? [direct]
            : findArrays(r).filter { arr in arr.contains(where: { !$0.str(["title", "couponName", "name"]).isEmpty && !$0.str(["couponId", "couponCode"]).isEmpty }) }
        var out: [StoreCoupon] = []
        var indexByID: [String: Int] = [:]
        for arr in arrays {
            for item in arr {
                let title = item.str(["title", "couponName", "name"])
                guard !title.isEmpty else { continue }
                let couponID = item.str(["couponId", "id"])
                let id = couponID.isEmpty ? "\(title)|\(item.str(["promotionId"]))" : couponID
                var codes: [String] = []
                var names: [String] = []
                for product in item.dict["products"]?.list ?? [] {
                    let code = product.str(["productCode", "code"])
                    let name = product.str(["productName", "name"])
                    if !code.isEmpty && !codes.contains(code) { codes.append(code) }
                    if !name.isEmpty && !names.contains(name) { names.append(name) }
                }
                let couponCode = item.str(["couponCode", "code"])
                if let i = indexByID[id] {
                    out[i].count += 1
                    for code in codes where !out[i].productCodes.contains(code) { out[i].productCodes.append(code) }
                    for name in names where !out[i].productNames.contains(name) { out[i].productNames.append(name) }
                    if !couponCode.isEmpty && !out[i].couponCodes.contains(couponCode) {
                        out[i].couponCodes.append(couponCode)
                    }
                } else {
                    indexByID[id] = out.count
                    out.append(StoreCoupon(id: id, title: title, count: 1,
                                           productCodes: codes, productNames: names,
                                           tradeDateTime: item.str(["tradeDateTime"]),
                                           couponCodes: couponCode.isEmpty ? [] : [couponCode],
                                           isOrderCoupon: codes.isEmpty && names.isEmpty
                                               && (title.contains("立减") || title.contains("满")
                                                   || title.contains("优惠券"))))
                }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    // 把 query-my-coupons 里的订单立减券（couponPromotionType=2 / promotionChildrenType=31）
    // 合并进门店券列表：只收当前渠道、当前时间（或预约时间）可用的，券码与门店券去重。
    static func parseOrderCoupons(_ r: JSONValue, into existing: [StoreCoupon],
                                  isDelivery: Bool, effectiveDate: Date,
                                  hasReservation: Bool) -> [StoreCoupon] {
        var out = existing
        var indexByID: [String: Int] = [:]
        for (i, coupon) in out.enumerated() where coupon.isOrderCoupon {
            indexByID[coupon.id] = i
        }
        var seenCodes = Set(out.flatMap { $0.couponCodes })
        let direct = r.dict["data"]?.dict["coupons"]?.list ?? []
        let arrays = direct.isEmpty
            ? findArrays(r).filter { arr in
                arr.contains(where: {
                    $0.field(["couponPromotionType"])?.number == 2
                        || $0.field(["promotionChildrenType"])?.number == 31
                })
            }
            : [direct]
        for arr in arrays {
            for item in arr {
                let title = item.str(["title", "couponName", "name"])
                guard !title.isEmpty else { continue }
                let promotionType = item.field(["couponPromotionType"])?.number ?? 0
                let childrenType = item.field(["promotionChildrenType"])?.number ?? 0
                let tagText = (item.field(["tags"])?.list ?? [])
                    .map { $0.str(["value", "label", "name"]) }.joined(separator: " ")
                guard promotionType == 2 || childrenType == 31
                        || tagText.contains("order coupon") || tagText.contains("订单券") else { continue }
                let channels = CouponFieldSupport.channels(item)
                guard isDelivery ? channels.delivery : channels.inStore else { continue }
                guard CouponFieldSupport.availability(item, now: effectiveDate).available else { continue }
                if hasReservation,
                   let support = item.field(["supportReservation"]),
                   support.number == 0 || support.text == "否" || support.text.lowercased() == "false" {
                    continue
                }
                let couponCode = item.str(["couponCode", "code", "serialNo"])
                if !couponCode.isEmpty {
                    guard !seenCodes.contains(couponCode) else { continue }
                    seenCodes.insert(couponCode)
                }
                let couponID = item.str(["couponId", "id", "userCouponId"])
                let id = couponID.isEmpty
                    ? "order|\(title)|\(channels.inStore)|\(channels.delivery)"
                    : couponID
                if let i = indexByID[id] {
                    out[i].count += 1
                    if !couponCode.isEmpty && !out[i].couponCodes.contains(couponCode) {
                        out[i].couponCodes.append(couponCode)
                    }
                    continue
                }
                let discount = item.dict["discountInfo"] ?? .null
                let discountDesc = discount.str(["discountDesc"])
                let discountValue = discount.str(["discountValue"])
                let discountText = discountValue.isEmpty
                    ? ""
                    : (discountDesc.contains("立减") ? "立减¥\(discountValue)" : "¥\(discountValue)")
                let times = CouponFieldSupport.times(item)
                let image = item.str(["imageUrl", "image", "imageURL", "imgUrl", "bigImage",
                                      "couponImage", "couponImageUrl"])
                indexByID[id] = out.count
                out.append(StoreCoupon(
                    id: id, title: title, count: 1,
                    tradeDateTime: times.usable.isEmpty ? times.expire : times.usable,
                    couponCodes: couponCode.isEmpty ? [] : [couponCode],
                    image: image.isEmpty ? findImageURL(item) : image,
                    discountOverride: discountText,
                    isOrderCoupon: true,
                    canUseInStore: channels.inStore,
                    canUseDelivery: channels.delivery))
            }
            if !direct.isEmpty { break }
        }
        return out
    }

    func useStoreCoupon(_ coupon: StoreCoupon) async {
        // 订单立减券不绑商品：点它只提示/刷新真实算价，靠服务端结算时自动立减
        if coupon.isOrderCoupon {
            await addCouponProduct(coupon.asMyCoupon)
            return
        }
        // 同组多张券挑一张还没绑进购物车的券码，避免同一张券重复绑定
        guard let code = coupon.couponCodes.first(where: { !cartBoundCouponCodes.contains($0) }) else {
            autoClaimText = coupon.couponCodes.isEmpty
                ? "这张券没拿到券码，先不加啦"
                : "「\(coupon.title)」已经用在购物车里啦"
            return
        }
        let myCoupon = coupon.asMyCoupon(code: code)
        if meals.isEmpty {
            await useCoupon(myCoupon)
        } else if mealForCoupon(myCoupon) == nil && !isChoiceCoupon(myCoupon) {
            autoClaimText = "这张券对应的餐品当前菜单没有，先不加啦"
        } else {
            await addCouponProduct(myCoupon)
        }
    }

    func loadAddresses() async {
        do {
            let r = try await client.callTool(token: token, name: "delivery-query-addresses",
                                              arguments: ["beType": .number(2)])
            var found: [DeliveryAddress] = []
            for arr in findArrays(r) {
                for item in arr {
                    let id = item.str(["addressId", "id"])
                    let fullField = item.str(["fullAddress"])
                    let addressField = item.str(["address"])
                    let detailField = item.str(["detailAddress", "addressDetail", "detailedAddress"])
                    let full = [fullField, addressField, detailField].first(where: { !$0.isEmpty }) ?? ""
                    if id.isEmpty || full.isEmpty { continue }
                    if found.contains(where: { $0.id == id }) { continue }
                    var rawDetail: String? = nil
                    if !addressField.isEmpty && !detailField.isEmpty && addressField != detailField {
                        if addressField.contains(detailField) {
                            rawDetail = (addressField == fullField) ? detailField : addressField
                        } else {
                            rawDetail = addressField + detailField
                        }
                    } else if !detailField.isEmpty && detailField != full {
                        rawDetail = detailField
                    }
                    found.append(DeliveryAddress(
                        id: id, fullAddress: full,
                        contactName: item.str(["contactName", "name", "receiverName"]),
                        phone: item.str(["phone", "mobile", "contactPhone"]),
                        latitude: item.field(["latitude", "lat", "addressLatitude", "poiLatitude", "y"])?.number,
                        longitude: item.field(["longitude", "lng", "lon", "addressLongitude", "poiLongitude", "x"])?.number,
                        detailAddress: rawDetail))
                }
            }
            // 登录模式开着时合并官方账号地址：同 id 用 MCP 的下单 id，
            // 云端补坐标；云端独有的也显示，坐标让距离排序真正生效。
            if LoginMode.enabled(LoginMode.addressesKey) {
                let wallet = McdNativeWalletBridge.shared
                await wallet.loadConfiguration()
                if wallet.configured {
                    await wallet.loadCloudAddresses()
                    for cloud in wallet.cloudAddresses {
                        if let index = found.firstIndex(where: { $0.id == cloud.id }) {
                            if found[index].latitude == nil { found[index].latitude = cloud.latitude }
                            if found[index].longitude == nil { found[index].longitude = cloud.longitude }
                        } else if !found.contains(where: {
                            $0.phone == cloud.phone && !$0.phone.isEmpty
                                && ((!cloud.address.isEmpty && $0.fullAddress.contains(cloud.address)) || (!cloud.displayText.isEmpty && cloud.displayText.contains($0.fullAddress)))
                        }) {
                            found.append(DeliveryAddress(
                                id: cloud.id,
                                fullAddress: cloud.displayText.isEmpty
                                    ? [cloud.cityName, cloud.address, cloud.detail].filter { !$0.isEmpty }.joined()
                                    : cloud.displayText,
                                contactName: cloud.name,
                                phone: cloud.phone,
                                latitude: cloud.latitude,
                                longitude: cloud.longitude,
                                detailAddress: cloud.detail.isEmpty ? nil : cloud.detail))
                        }
                    }
                }
            }
            allAddresses = found
            addresses = found.filter { !hiddenAddressIDs.contains($0.id) }
        } catch {
            errorText = "配送地址加载失败：\(error.localizedDescription)"
        }
    }

    func createAddress(city: String, contactName: String, gender: String, phone: String,
                       address: String, addressDetail: String) async -> Bool {
        do {
            let r = try await client.callTool(token: token, name: "delivery-create-address", arguments: [
                "beType": .number(2),
                "city": .string(city),
                "contactName": .string(contactName),
                "gender": .string(gender),
                "phone": .string(phone),
                "address": .string(address),
                "addressDetail": .string(addressDetail)
            ])
            let msg = r.str(["message"])
            if !msg.isEmpty && msg != "请求成功" && r.dict["data"] == nil {
                errorText = "新增地址失败：\(msg)"
                return false
            }
            await loadAddresses()
            return true
        } catch {
            errorText = "新增地址失败：\(error.localizedDescription)"
            return false
        }
    }

    func deliveryStores(for addr: DeliveryAddress) async throws -> [Store] {
        let r = try await client.callTool(token: token, name: "delivery-query-stores", arguments: [
            "addressId": .string(addr.id),
            "beType": .number(2)
        ])
        return Self.parseStores(r)
    }

    func selectDeliveryAddress(_ addr: DeliveryAddress, preferredStoreCode: String? = nil) async -> Bool {
        busy = true
        defer { busy = false }
        do {
            let found = try await deliveryStores(for: addr)
            let preferred = preferredStoreCode ?? (isDelivery ? persistedDeliveryStoreCode : selectedStore?.storeCode)
            guard let first = found.first(where: { $0.storeCode == preferred }) ?? found.first else {
                errorText = "这个地址没有可配送的餐厅，换个地址试试"
                return false
            }
            let wasDelivery = isDelivery
            if !isDelivery { pickupStore = selectedStore }
            selectedAddress = addr
            matchedDeliveryAddressIDs = nil
            // 记住这个地址是配哪家堂食餐厅的，退出重进还用它；换餐厅才作废
            persistDeliveryAddress(addr, storeCode: preferred ?? first.storeCode)
            selectedStore = first
            isDelivery = true
            if wasDelivery { cartItems = [] }
            do { try await loadMenuAsync() } catch {
                errorText = "菜单加载失败：\(error.localizedDescription)"
            }
            if !wasDelivery { await syncPickupCartToDelivery() }
            return true
        } catch {
            errorText = "查可配送餐厅失败：\(error.localizedDescription)"
            return false
        }
    }


    // 堂食切外卖：自动匹配当前餐厅可配送的地址；只有一个可用就直接用，
    // 多个可用把列表收窄到这几个让用户选；没有可用返回 false 走手动选。
    func autoSelectDeliveryAddress() async -> Bool {
        guard let current = selectedStore else { return false }
        // 之前配好的地址（退出重进恢复的也算）且餐厅没换，直接用
        if let addr = selectedAddress, persistedDeliveryStoreCode == current.storeCode,
           !hiddenAddressIDs.contains(addr.id) {
            if await selectDeliveryAddress(addr, preferredStoreCode: current.storeCode) {
                return true
            }
            clearPersistedDeliveryAddress()
            errorText = nil
        }
        busy = true
        await loadAddresses()
        busy = false
        // 先按距离粗筛（5 公里内或没坐标的），再逐个问麦当劳当前餐厅能不能送
        let candidates = addresses.filter { addr in
            guard let lat = addr.latitude, let lng = addr.longitude, lat != 0, lng != 0,
                  let slat = current.latitude, let slng = current.longitude, slat != 0, slng != 0
            else { return true }
            return CLLocation(latitude: slat, longitude: slng)
                .distance(from: CLLocation(latitude: lat, longitude: lng)) <= 5000
        }
        var matched: [DeliveryAddress] = []
        busy = true
        for addr in candidates {
            if let stores = try? await deliveryStores(for: addr),
               stores.contains(where: { $0.storeCode == current.storeCode }) {
                matched.append(addr)
            }
        }
        busy = false
        if matched.count == 1, let only = matched.first {
            return await selectDeliveryAddress(only, preferredStoreCode: current.storeCode)
        }
        matchedDeliveryAddressIDs = matched.count > 1 ? matched.map { $0.id } : nil
        return false
    }

    func mappedModification(_ payload: JSONValue?, hint: String, to mod: JSONValue)
        -> (payload: JSONValue?, text: String, extra: Double) {
        var selection = ModificationSupport.defaultSelection(mod)
        let entries = payload?.dict["values"]?.list ?? []
        if !entries.isEmpty {
            for entry in entries {
                let code = entry.str(["code", "valueCode", "id"])
                let key = entry.str(["key", "selectedKey", "valueKey", "unselectedKey"])
                for group in ModificationSupport.groups(mod) {
                    for v in ModificationSupport.values(group) {
                        guard !code.isEmpty,
                              [v.str(["code"]), v.str(["valueCode"]), v.str(["id"])].contains(code)
                        else { continue }
                        let id = ModificationSupport.valueID(v)
                        if key.isEmpty || [v.str(["selectedKey"]), v.str(["key"]), v.str(["valueKey"])].contains(key) {
                            if ModificationSupport.maxValues(group) == 1 {
                                selection.subtract(ModificationSupport.values(group).map { ModificationSupport.valueID($0) })
                            }
                            selection.insert(id)
                        } else if v.str(["unselectedKey"]) == key {
                            selection.remove(id)
                        }
                    }
                }
            }
        } else if !hint.isEmpty {
            let tokens = hint.split(whereSeparator: { "、,，/ ".contains($0) }).map(String.init)
            for group in ModificationSupport.groups(mod) {
                for v in ModificationSupport.values(group) {
                    let name = ModificationSupport.valueName(v)
                    let id = ModificationSupport.valueID(v)
                    if tokens.contains(name) {
                        if ModificationSupport.maxValues(group) == 1 {
                            selection.subtract(ModificationSupport.values(group).map { ModificationSupport.valueID($0) })
                        }
                        selection.insert(id)
                    } else if tokens.contains("去\(name)") || tokens.contains("不要\(name)") {
                        selection.remove(id)
                    }
                }
            }
        }
        return (ModificationSupport.payload(mod, selection: selection),
                ModificationSupport.changedText(mod, selection: selection).joined(separator: "、"),
                ModificationSupport.extraPrice(mod, selection: selection))
    }

    // 原规格文字里的特制词，如 "可乐（特制：少冰）" / "特制：多芝士、去吉士"
    static func modificationTokens(in specText: String) -> [String] {
        var tokens: [String] = []
        var rest = specText[...]
        while let range = rest.range(of: "特制：") {
            let after = rest[range.upperBound...]
            let segment = after.prefix { $0 != "）" }
            for token in segment.split(separator: "、").map(String.init) where !token.isEmpty {
                if !tokens.contains(token) { tokens.append(token) }
            }
            rest = after.dropFirst(segment.count)
        }
        return tokens
    }

    func applyDeliverySyncItems(_ items: [CartItem], matched: Int, unmatched: [String],
                                oldTotal: Double, newTotal: Double) {
        for item in items {
            if let i = deliveryCartItems.firstIndex(where: { $0.id == item.id }) {
                deliveryCartItems[i].quantity = min(20, deliveryCartItems[i].quantity + item.quantity)
                var merged = deliveryCartItems[i].boundCoupons
                for binding in item.boundCoupons where !merged.contains(where: { $0.couponCode == binding.couponCode }) {
                    merged.append(binding)
                }
                deliveryCartItems[i].coupons = Self.prunedCoupons(merged, quantity: deliveryCartItems[i].quantity)
            } else {
                deliveryCartItems.append(item)
            }
        }
        scheduleCartQuoteRefresh()
        let diff = newTotal - oldTotal
        if abs(diff) >= 0.01 {
            // 价格变动不弹窗，用底部金额动画 + 差价徽标表现
            priceChangeUp = diff > 0
            priceChangeBadge = "外卖价 \(diff > 0 ? "+" : "-")\(formatPrice(abs(diff)))"
            priceChangeToken += 1
        }
        var text = "已匹配堂食餐品到外卖购物车：\(matched) 件"
        if !unmatched.isEmpty { text += "，没匹配上：\(unmatched.joined(separator: "、"))" }
        autoClaimText = text
    }

    func confirmPendingDeliverySync() {
        guard let pending = pendingDeliverySync else { return }
        pendingDeliverySync = nil
        applyDeliverySyncItems(pending.items, matched: pending.matchedCount, unmatched: [],
                               oldTotal: pending.oldTotal, newTotal: pending.newTotal)
    }

    func cancelPendingDeliverySync() {
        guard pendingDeliverySync != nil else { return }
        pendingDeliverySync = nil
        autoClaimText = "没把堂食餐品加到外卖购物车，自己选吧"
    }

    func syncPickupCartToDelivery() async {
        guard isDelivery, deliveryCartItems.isEmpty, !pickupCartItems.isEmpty, !meals.isEmpty else { return }
        var matched = 0
        var unmatched: [String] = []
        var issues: [String] = []
        var candidate: [CartItem] = []
        func addCandidate(_ item: CartItem) {
            if let i = candidate.firstIndex(where: { $0.id == item.id }) {
                candidate[i].quantity = min(20, candidate[i].quantity + item.quantity)
                var merged = candidate[i].boundCoupons
                for binding in item.boundCoupons where !merged.contains(where: { $0.couponCode == binding.couponCode }) {
                    merged.append(binding)
                }
                candidate[i].coupons = Self.prunedCoupons(merged, quantity: candidate[i].quantity)
            } else {
                candidate.append(item)
            }
        }
        for item in pickupCartItems {
            let meal = meals.first(where: { $0.code == item.meal.code })
                ?? meals.first(where: { $0.name == item.meal.name })
                ?? meals.first(where: { couponClean($0.name) == couponClean(item.meal.name) && couponClean($0.name).count >= 2 })
            guard let meal else {
                unmatched.append(item.meal.name)
                issues.append("「\(item.meal.name)」外卖菜单里没有，不会加入")
                continue
            }
            if meal.price == nil {
                unmatched.append(item.meal.name)
                issues.append("「\(meal.name)」没拿到外卖价格，不会加入")
                continue
            }
            let originalTokens = Self.modificationTokens(in: item.specText)
            let rounds = (try? await fetchMealRounds(meal)) ?? []
            let pickupCombos: [JSONValue] = (item.roundList?.list ?? []).flatMap {
                $0.dict["comboItemList"]?.list ?? []
            }
            let specParts = item.specText.split(separator: "、").map(String.init)
            if rounds.isEmpty && mealModificationCache[meal.code] == nil {
                if !originalTokens.isEmpty {
                    issues.append("「\(meal.name)」外卖这边没有特制（\(originalTokens.joined(separator: "、"))），会按普通款加入")
                }
                addCandidate(CartItem(id: meal.code, meal: meal, quantity: item.quantity,
                                      roundList: nil, specText: "", extraPrice: 0,
                                      coupons: item.boundCoupons))
                matched += item.quantity
                continue
            }
            var arr: [JSONValue] = []
            var parts: [String] = []
            var extra = 0.0
            var mappedTokens: [String] = []
            let defaults = MealDetailView.defaultPicks(rounds)
            for (ri, round) in rounds.enumerated() {
                let cs = MealDetailView.choices(round)
                guard !cs.isEmpty else { continue }
                var pickIdx: Int?
                var pickupCombo: JSONValue?
                for combo in pickupCombos {
                    let code = combo.str(["code", "productCode"])
                    if let idx = cs.firstIndex(where: { $0.str(["code", "productCode"]) == code && !code.isEmpty }) {
                        pickIdx = idx; pickupCombo = combo; break
                    }
                }
                if pickIdx == nil {
                    for part in specParts {
                        let base = part.components(separatedBy: "（特制：").first ?? part
                        if let idx = cs.firstIndex(where: { $0.str(["name", "productName"]) == base }) {
                            pickIdx = idx; break
                        }
                    }
                }
                if pickIdx == nil, !pickupCombos.isEmpty || specParts.count > 1 {
                    let fallbackName = cs[defaults[ri] ?? 0].str(["name", "productName"])
                    issues.append("「\(meal.name)」有一项规格没匹配上，会用默认的「\(fallbackName)」")
                }
                let idx = pickIdx ?? defaults[ri] ?? 0
                let choice = cs[idx]
                let choiceName = choice.str(["name", "productName"])
                var comboItem: [String: JSONValue] = [
                    "code": .string(choice.str(["code", "productCode"])),
                    "quantity": .number(1)
                ]
                var part = choiceName
                if let mod = ModificationSupport.modification(in: choice) {
                    let hintPart = specParts.first(where: { $0.hasPrefix(choiceName) }) ?? ""
                    let hint = hintPart.components(separatedBy: "（特制：").last?
                        .replacingOccurrences(of: "）", with: "") ?? ""
                    let mapped = mappedModification(pickupCombo?.dict["modification"],
                                                    hint: pickupCombo == nil ? hint : "", to: mod)
                    if let payload = mapped.payload { comboItem["modification"] = payload }
                    if !mapped.text.isEmpty {
                        part += "（特制：\(mapped.text)）"
                        mappedTokens += mapped.text.split(separator: "、").map(String.init)
                    }
                    extra += mapped.extra
                }
                let diffRaw = choice.field(["diffPrice"])?.number
                    ?? Double(choice.str(["diffPrice"]).filter { $0.isNumber || $0 == "." || $0 == "-" }) ?? 0
                extra += diffRaw
                let roundId = round.str(["round", "roundId", "id"])
                arr.append(.object([
                    "round": .string(roundId.isEmpty ? "\(ri + 1)" : roundId),
                    "comboItemList": .array([.object(comboItem)])
                ]))
                if !part.isEmpty { parts.append(part) }
            }
            var topPayload: JSONValue?
            if let mod = mealModificationCache[meal.code] {
                let hint = specParts.last(where: { $0.hasPrefix("特制：") })?
                    .replacingOccurrences(of: "特制：", with: "") ?? ""
                let mapped = mappedModification(item.modification,
                                                hint: item.modification == nil ? hint : "", to: mod)
                topPayload = mapped.payload
                if !mapped.text.isEmpty {
                    parts.append("特制：\(mapped.text)")
                    mappedTokens += mapped.text.split(separator: "、").map(String.init)
                }
                extra += mapped.extra
            }
            let missingTokens = originalTokens.filter { token in
                !mappedTokens.contains(token)
                    && !mappedTokens.contains("去\(token)")
                    && !(token.hasPrefix("去") && mappedTokens.contains(String(token.dropFirst())))
            }
            if !missingTokens.isEmpty {
                issues.append("「\(meal.name)」的特制 \(missingTokens.joined(separator: "、")) 外卖这边没有，会去掉后加入")
            }
            let specText = parts.joined(separator: "、")
            addCandidate(CartItem(id: meal.code + "|" + specText,
                                  meal: meal, quantity: item.quantity,
                                  roundList: arr.isEmpty ? nil : .array(arr),
                                  modification: topPayload,
                                  specText: specText, extraPrice: extra,
                                  coupons: item.boundCoupons))
            matched += item.quantity
        }
        let oldTotal = Self.itemsTotal(pickupCartItems.filter { !unmatched.contains($0.meal.name) })
        let newTotal = Self.itemsTotal(candidate)
        if !issues.isEmpty {
            // 特制/规格有缺失：先弹窗列清楚，确认后再加入；价格变动不在这里拦，靠动画提示
            pendingDeliverySync = PendingDeliverySync(items: candidate, issues: issues,
                                                      matchedCount: matched,
                                                      oldTotal: oldTotal, newTotal: newTotal)
        } else if matched > 0 {
            applyDeliverySyncItems(candidate, matched: matched, unmatched: unmatched,
                                   oldTotal: oldTotal, newTotal: newTotal)
        } else if !unmatched.isEmpty {
            autoClaimText = "堂食餐品在外卖菜单没匹配上：\(unmatched.joined(separator: "、"))"
        }
    }

    func switchToPickup() {
        isDelivery = false
        if let s = pickupStore ?? stores.first {
            selectedStore = s
        }
        loadMenu()
    }

    func loadMenu() {
        guard selectedStore != nil else { return }
        busy = true
        errorText = nil
        Task {
            do {
                try await loadMenuAsync()
            } catch {
                // 刷新失败保留旧菜单，只在菜单上方给重试条，不弹错打断点餐
                menuLoadError = meals.isEmpty
                    ? "菜单加载失败：\(error.localizedDescription)"
                    : "菜单刷新失败，先看旧菜单：\(error.localizedDescription)"
                if meals.isEmpty { errorText = menuLoadError }
            }
            busy = false
        }
    }

    func loadMenuAsync() async throws {
        guard selectedStore != nil else { return }
        mealSpecCache = [:]
        mealRoundsCache = [:]
        mealDescriptionCache = [:]
        mealDetailImageCache = [:]
        mealModificationCache = [:]
        checkingSpecCodes = []
        let r = try await client.callTool(token: token, name: "query-meals", arguments: toolArgs())
        let parsed = Self.parseMeals(r)
        if !parsed.isEmpty {
            meals = parsed
            menuLoadError = nil
        }
        var imgCache = UserDefaults.standard.dictionary(forKey: "mealImageCache") as? [String: String] ?? [:]
        var nameImgCache = UserDefaults.standard.dictionary(forKey: "mealImageNameCache") as? [String: String] ?? [:]
        for m in meals where !m.image.isEmpty {
            imgCache[m.code] = normalizeImageURL(m.image)
            nameImgCache[m.name] = normalizeImageURL(m.image)
        }
        let detailMap = (r.dict["data"] ?? r).dict["meals"]?.dict ?? [:]
        for (code, d) in detailMap {
            var img = normalizeImageURL(d.str(["image", "imageUrl", "imageURL", "productImage",
                                               "pic", "picUrl", "picture", "pictureUrl",
                                               "img", "imgUrl", "photo", "thumbnail", "icon", "cover"]))
            if img.isEmpty { img = findImageURL(d) }
            guard !img.isEmpty else { continue }
            if imgCache[code] == nil { imgCache[code] = img }
            let n = d.str(["name", "productName", "mealName", "title"])
            if !n.isEmpty && nameImgCache[n] == nil { nameImgCache[n] = img }
            let innerCode = d.str(["code", "productCode", "mealCode", "itemCode"])
            if !innerCode.isEmpty && imgCache[innerCode] == nil { imgCache[innerCode] = img }
        }
        UserDefaults.standard.set(imgCache, forKey: "mealImageCache")
        UserDefaults.standard.set(nameImgCache, forKey: "mealImageNameCache")
        // 当前餐厅菜单没图的餐品，先借本地 exact 缓存/参考餐厅图库
        fillMissingMealImages()
        // 再来一单的订单商品不带价格，菜单到了就把购物车价格对回当前菜单，
        // 不用再进规格详情保存一次才有价格
        if !parsed.isEmpty { reconcileCartPricesWithMenu() }
        refreshReferenceMealImagesIfNeeded(force: meals.contains { $0.image.isEmpty })
        prefetchExactMealImages(meals.filter { $0.image.isEmpty }.map { (code: $0.code, name: $0.name) })
        var catImgs: [String: String] = [:]
        let data = r.dict["data"] ?? r
        for cat in data.dict["categories"]?.list ?? [] {
            let catName = cat.str(["name", "categoryName", "title"])
            var img = normalizeImageURL(cat.str(["image", "imageUrl", "picUrl", "icon", "iconUrl", "categoryImage"]))
            if img.isEmpty, let first = meals.first(where: { $0.category == catName && !$0.image.isEmpty }) {
                img = normalizeImageURL(first.image)
            }
            if !catName.isEmpty && !img.isEmpty { catImgs[catName] = img }
        }
        for m in meals where catImgs[m.category] == nil && !m.image.isEmpty {
            catImgs[m.category] = normalizeImageURL(m.image)
        }
        categoryImages = catImgs
        if parsed.isEmpty {
            if let selected = selectedStore, !selected.isOpen, reservationDate == nil {
                // 打烊时 MCP 菜单接口不给菜单，这不是解析失败
                menuLoadError = nil
                errorText = nil
                AppLog.log("menu", "餐厅暂不营业，MCP 菜单为空")
                supplementCloudMenu()
            } else {
                let msg = r.str(["message"])
                let raw = r.dict["_text"]?.text ?? ""
                menuLoadError = meals.isEmpty
                    ? "菜单没解析出来。" + (msg.isEmpty ? "" : "服务器说：\(msg)。") + (raw.isEmpty ? "" : "返回摘要：\(raw.prefix(300))")
                    : "菜单刷新没解析出来，先看旧菜单"
                if meals.isEmpty { errorText = menuLoadError }
            }
        } else {
            // 时段和上次加载菜单时不一样了（到点刷新/后台回来/重进 App），清掉失效餐品
            updateCurrentMealPeriod()
            let modeKey = "\(selectedStore?.storeCode ?? "")|\(isDelivery ? "delivery" : "pickup")"
            let key: String?
            if let reservationDate {
                key = "reservation|\(Self.reservationArgumentText(reservationDate))"
            } else if let current = currentMealPeriod {
                key = mealPeriodKey(current)
            } else {
                key = nil
            }
            if let key {
                if let last = lastMenuPeriodKeys[modeKey], last != key {
                    await pruneCartForNewPeriod()
                }
                var keys = lastMenuPeriodKeys
                keys[modeKey] = key
                lastMenuPeriodKeys = keys
            }
            loadStoreCoupons(force: true)
            await applyPendingCouponIfNeeded()
            scheduleCartQuoteRefresh()
            supplementCloudMenu()
        }
    }


    /// 登录模式菜单补全：MCP 菜单先上屏，官方菜单异步合并。
    /// 已有餐品只补图片/价格/原价，不覆盖 MCP 价格；云端独有且未售罄的
    /// 餐品追加到同名分类。失败静默，不影响点餐。
    func supplementCloudMenu() {
        cloudMenuSupplementText = nil
        guard LoginMode.enabled(LoginMode.menuKey), let store = selectedStore else { return }
        let storeCode = store.storeCode
        let delivery = isDelivery
        let effective = reservationDate ?? Date()
        let periodName = currentMealPeriod?.name ?? ""
        let dayPart: Int
        switch periodName {
        case "早餐": dayPart = 1
        case "午餐": dayPart = 2
        case "下午茶": dayPart = 3
        case "夜市", "晚餐": dayPart = 4
        case "宵夜": dayPart = 5
        default:
            let hour = Calendar.current.component(.hour, from: effective)
            dayPart = hour < 10 ? 1 : hour < 14 ? 2 : hour < 17 ? 3 : hour < 22 ? 4 : 5
        }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "zh_CN")
        timeFormatter.dateFormat = "HH:mm"
        let dateText = dateFormatter.string(from: effective)
        let timeText = timeFormatter.string(from: effective)
        Task {
            let wallet = McdNativeWalletBridge.shared
            await wallet.loadConfiguration()
            guard wallet.configured else { return }
            await wallet.loadCloudMenu(
                storeCode: storeCode, date: dateText, time: timeText,
                dayPartCode: dayPart, orderType: delivery ? 2 : 1)
            guard LoginMode.enabled(LoginMode.menuKey),
                  selectedStore?.storeCode == storeCode, isDelivery == delivery,
                  !wallet.cloudMenuCategories.isEmpty else { return }
            var merged = meals
            var indexByCode: [String: Int] = [:]
            for (index, meal) in merged.enumerated() where indexByCode[meal.code] == nil {
                indexByCode[meal.code] = index
            }
            var changed = false
            var addedCount = 0
            var filledCount = 0
            for category in wallet.cloudMenuCategories {
                let categoryName = category.name.replacingOccurrences(of: "\n", with: "")
                for product in category.products {
                    if let index = indexByCode[product.code] {
                        let meal = merged[index]
                        let image = meal.image.isEmpty ? product.imageURL : meal.image
                        let price = meal.price ?? product.priceCents.map { Double($0) / 100 }
                        let original = meal.originalPrice
                            ?? product.separatePriceCents.map { Double($0) / 100 }
                        if image != meal.image || price != meal.price || original != meal.originalPrice {
                            merged[index] = Meal(
                                id: meal.id, code: meal.code, name: meal.name, price: price,
                                image: image, category: meal.category, tags: meal.tags,
                                originalPrice: original)
                            changed = true
                            filledCount += 1
                        }
                    } else if !product.sellout, let cents = product.priceCents {
                        merged.append(Meal(
                            id: categoryName + "|" + product.code,
                            code: product.code, name: product.name,
                            price: Double(cents) / 100,
                            image: product.imageURL,
                            category: categoryName,
                            tags: [],
                            originalPrice: product.separatePriceCents.map { Double($0) / 100 }))
                        indexByCode[product.code] = merged.count - 1
                        changed = true
                        addedCount += 1
                    }
                }
            }
            if changed { meals = merged }
            cloudMenuSupplementText = addedCount + filledCount > 0
                ? "登录模式菜单已补全：新增 \(addedCount) 个餐品，补齐 \(filledCount) 个餐品的图片/价格"
                : "登录模式菜单已读取，MCP 菜单已完整，无需补全"
            AppLog.log("cloud", cloudMenuSupplementText ?? "")
            var catImgs = categoryImages
            for category in wallet.cloudMenuCategories {
                let name = category.name.replacingOccurrences(of: "\n", with: "")
                if catImgs[name] == nil, !category.imageURL.isEmpty {
                    catImgs[name] = normalizeImageURL(category.imageURL)
                }
            }
            categoryImages = catImgs
        }
    }

    // MARK: - 预览图补图（参考餐厅图库 + exact 子项图）

    func fillMissingMealImages() {
        var changed = false
        let filled = meals.map { meal -> Meal in
            guard meal.image.isEmpty else { return meal }
            let img = exactMealImage(code: meal.code, name: meal.name)
            guard !img.isEmpty else { return meal }
            changed = true
            return Meal(id: meal.id, code: meal.code, name: meal.name, price: meal.price,
                        image: img, category: meal.category, tags: meal.tags,
                        originalPrice: meal.originalPrice)
        }
        guard changed else { return }
        meals = filled
        var catImgs = categoryImages
        for meal in meals where catImgs[meal.category] == nil && !meal.image.isEmpty {
            catImgs[meal.category] = normalizeImageURL(meal.image)
        }
        categoryImages = catImgs
        mealImageCacheVersion += 1
    }

    // 购物车餐品价格对回当前菜单：历史订单商品只有编码/名称/数量、没有价格字段，
    // 再来一单加进购物车时 price 是 nil；菜单加载完按编码补上当前餐厅价格/图/分类，
    // 数量、规格、特制、绑券都保留。虚拟券商品不在菜单里，不动它。
    func reconcileCartPricesWithMenu() {
        guard !meals.isEmpty, !cartItems.isEmpty else { return }
        var changed = false
        let updated = cartItems.map { item -> CartItem in
            guard item.meal.category != "优惠券",
                  let menuMeal = meals.first(where: { $0.code == item.meal.code }),
                  let price = menuMeal.price else { return item }
            if item.meal.price == price, !item.meal.image.isEmpty,
               item.meal.category == menuMeal.category { return item }
            changed = true
            let meal = Meal(id: item.meal.id, code: item.meal.code, name: menuMeal.name,
                            price: price,
                            image: menuMeal.image.isEmpty ? item.meal.image : menuMeal.image,
                            category: menuMeal.category, tags: menuMeal.tags,
                            originalPrice: menuMeal.originalPrice)
            return CartItem(id: item.id, meal: meal, quantity: item.quantity,
                            roundList: item.roundList, modification: item.modification,
                            specText: item.specText, extraPrice: item.extraPrice,
                            coupons: item.boundCoupons)
        }
        if changed { cartItems = updated }
    }

    // 算价成功后，用 productList 的 originalSubtotal 回填购物车里缺失的单价：
    // 菜单里找不到（隐藏/下架边缘）但服务端能算价的餐品，也不用一直卡在价格待确认。
    func applyQuoteProductPrices(_ data: JSONValue) {
        guard cartItems.contains(where: { $0.meal.price == nil && $0.meal.category != "优惠券" })
        else { return }
        var totals: [String: (fen: Double, quantity: Int)] = [:]
        for entry in data.dict["productList"]?.list ?? [] {
            let code = entry.str(["productCode", "code"])
            let quantity = max(1, Int(entry.field(["quantity", "count"])?.number ?? 1))
            guard !code.isEmpty,
                  let fen = entry.field(["originalSubtotal"])?.number, fen >= 0 else { continue }
            let old = totals[code] ?? (fen: 0, quantity: 0)
            totals[code] = (fen: old.fen + fen, quantity: old.quantity + quantity)
        }
        guard !totals.isEmpty else { return }
        var changed = false
        let updated = cartItems.map { item -> CartItem in
            guard item.meal.price == nil, item.meal.category != "优惠券",
                  let total = totals[item.meal.code], total.quantity > 0 else { return item }
            changed = true
            // originalSubtotal 是含规格差价的整行原价，扣掉已记录的差价才是基础单价
            let unit = max(0, total.fen / 100 / Double(total.quantity) - item.extraPrice)
            let meal = Meal(id: item.meal.id, code: item.meal.code, name: item.meal.name,
                            price: unit, image: item.meal.image, category: item.meal.category,
                            tags: item.meal.tags, originalPrice: item.meal.originalPrice)
            return CartItem(id: item.id, meal: meal, quantity: item.quantity,
                            roundList: item.roundList, modification: item.modification,
                            specText: item.specText, extraPrice: item.extraPrice,
                            coupons: item.boundCoupons)
        }
        if changed { cartItems = updated }
    }

    // 参考餐厅图库：拉商品最齐全餐厅的当前菜单 + 明天早餐/午餐/下午茶/夜市/宵夜菜单，
    // 攒 code/name -> 预览图存本地，3 天刷新一次；当前餐厅匹配不到的图去他那找
    func refreshReferenceMealImagesIfNeeded(force: Bool = false) {
        guard referenceImageTask == nil,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let defaults = UserDefaults.standard
        let count = (defaults.dictionary(forKey: "referenceMealImageCodeCacheV1") as? [String: String])?.count ?? 0
        let updatedAt = defaults.double(forKey: "referenceMealImageUpdatedAtV1")
        let stale = Date().timeIntervalSince1970 - updatedAt > 3 * 24 * 3600
        guard force || stale || count < 150 else { return }
        // 拉失败也别每次刷菜单都重试，至少隔 6 小时
        let lastAttempt = defaults.double(forKey: "referenceMealImageAttemptAtV1")
        guard Date().timeIntervalSince1970 - lastAttempt > 6 * 3600 else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: "referenceMealImageAttemptAtV1")
        referenceImageTask = Task { [weak self] in
            guard let self else { return }
            await self.fetchReferenceMealImages()
            self.referenceImageTask = nil
        }
    }

    func fetchReferenceMealImages() async {
        while busy || creatingOrder {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
        let periodTimes: [(hour: Int, minute: Int)] = [(8, 0), (12, 0), (15, 30), (19, 0), (23, 0)]
        var best: (storeCode: String, byCode: [String: String], byName: [String: String])?
        for storeCode in Self.referenceImageStoreCodes {
            var byCode: [String: String] = [:]
            var byName: [String: String] = [:]
            var reservations: [Date?] = [nil]
            for time in periodTimes {
                reservations.append(cal.date(bySettingHour: time.hour, minute: time.minute,
                                             second: 0, of: tomorrow))
            }
            for reservation in reservations {
                var args: [String: JSONValue] = [
                    "storeCode": .string(storeCode),
                    "orderType": .number(1),
                    "beType": .number(1)
                ]
                if let reservation {
                    args["reservationDate"] = .string(Self.reservationArgumentText(reservation))
                }
                guard let r = try? await client.callTool(token: token, name: "query-meals",
                                                         arguments: args) else { continue }
                let detailMap = (r.dict["data"] ?? r).dict["meals"]?.dict ?? [:]
                for (code, detail) in detailMap {
                    var img = normalizeImageURL(detail.str(["image", "imageUrl", "imageURL",
                                                            "productImage", "pic", "picUrl",
                                                            "img", "imgUrl", "photo", "thumbnail",
                                                            "icon", "cover"]))
                    if img.isEmpty { img = findImageURL(detail) }
                    guard !img.isEmpty else { continue }
                    if byCode[code] == nil { byCode[code] = img }
                    let name = detail.str(["name", "productName", "mealName", "title"])
                    if !name.isEmpty && byName[name] == nil { byName[name] = img }
                    let innerCode = detail.str(["code", "productCode", "mealCode", "itemCode"])
                    if !innerCode.isEmpty && byCode[innerCode] == nil { byCode[innerCode] = img }
                }
            }
            if best == nil || byCode.count > (best?.byCode.count ?? 0) {
                best = (storeCode, byCode, byName)
            }
            // 实测最齐的店多时段能攒 190+，够了就不再换备选店
            if byCode.count >= 150 { break }
        }
        guard let best, best.byCode.count >= 80 else { return }
        let defaults = UserDefaults.standard
        let existing = (defaults.dictionary(forKey: "referenceMealImageCodeCacheV1") as? [String: String])?.count ?? 0
        guard best.byCode.count >= existing else { return }
        defaults.set(best.byCode, forKey: "referenceMealImageCodeCacheV1")
        defaults.set(best.byName, forKey: "referenceMealImageNameCacheV1")
        defaults.set(best.storeCode, forKey: "referenceMealImageStoreCodeV1")
        defaults.set(Date().timeIntervalSince1970, forKey: "referenceMealImageUpdatedAtV1")
        mealImageCacheVersion += 1
        fillMissingMealImages()
    }

    // exact 补图：编码查餐品详情拿 exact 预览图（规格子项/券对应餐品/订单餐品都适用），
    // 逐个串行后台拉、存本地缓存，下次直接用；当前餐厅查不到再去参考餐厅查
    func prefetchExactMealImages(_ items: [(code: String, name: String)]) {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let missCache = UserDefaults.standard.dictionary(forKey: "exactMealImageMissCacheV1") as? [String: Double] ?? [:]
        for item in items.prefix(120) {
            if exactImagePrefetchQueue.count >= 160 { break }
            let code = item.code.trimmingCharacters(in: .whitespaces)
            if let missedAt = missCache[code],
               Date().timeIntervalSince1970 - missedAt < 7 * 24 * 3600 { continue }
            guard !code.isEmpty,
                  !item.name.contains("香芋派"), !item.name.contains("菠萝派"),
                  !(item.name.contains("红豆") && item.name.contains("派")),
                  exactMealImage(code: code, name: item.name).isEmpty,
                  !exactImagePrefetchQueuedCodes.contains(code) else { continue }
            exactImagePrefetchQueuedCodes.insert(code)
            exactImagePrefetchQueue.append((code: code, name: item.name))
        }
        guard exactImagePrefetchTask == nil, !exactImagePrefetchQueue.isEmpty else { return }
        exactImagePrefetchTask = Task { [weak self] in
            guard let self else { return }
            while !self.exactImagePrefetchQueue.isEmpty {
                let item = self.exactImagePrefetchQueue.removeFirst()
                await self.fetchExactMealImage(code: item.code, name: item.name)
                self.exactImagePrefetchQueuedCodes.remove(item.code)
            }
            self.exactImagePrefetchTask = nil
        }
    }

    func fetchExactMealImage(code: String, name: String) async {
        while busy || creatingOrder {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        var storeCodes: [String] = []
        if let current = selectedStore?.storeCode, !current.isEmpty { storeCodes.append(current) }
        for reference in Self.referenceImageStoreCodes where !storeCodes.contains(reference) {
            storeCodes.append(reference)
        }
        for storeCode in storeCodes {
            let args: [String: JSONValue] = [
                "storeCode": .string(storeCode),
                "orderType": .number(1),
                "beType": .number(1),
                "code": .string(code)
            ]
            guard let r = try? await client.callTool(token: token, name: "query-meal-detail",
                                                     arguments: args) else { continue }
            let data = r.dict["data"] ?? r
            var img = ""
            var detailName = ""
            for obj in [data, data.dict["meal"] ?? .null, data.dict["product"] ?? .null,
                        data.dict["detail"] ?? .null] {
                if img.isEmpty {
                    img = normalizeImageURL(obj.str(["image", "imageUrl", "mainImage",
                                                     "mainImageUrl", "productImage",
                                                     "cover", "coverUrl"]))
                }
                if detailName.isEmpty {
                    detailName = obj.str(["name", "productName", "mealName", "title"])
                }
            }
            guard !img.isEmpty else { continue }
            let defaults = UserDefaults.standard
            var byCode = defaults.dictionary(forKey: "mealImageCache") as? [String: String] ?? [:]
            var byName = defaults.dictionary(forKey: "mealImageNameCache") as? [String: String] ?? [:]
            byCode[code] = img
            let saveName = detailName.isEmpty ? name : detailName
            if !saveName.isEmpty { byName[saveName] = img }
            if !name.isEmpty && byName[name] == nil { byName[name] = img }
            defaults.set(byCode, forKey: "mealImageCache")
            defaults.set(byName, forKey: "mealImageNameCache")
            mealImageCacheVersion += 1
            fillMissingMealImages()
            return
        }
        // 几个餐厅都查不到就记下来，7 天内不再重复查这个编码
        var missCache = UserDefaults.standard.dictionary(forKey: "exactMealImageMissCacheV1") as? [String: Double] ?? [:]
        missCache[code] = Date().timeIntervalSince1970
        UserDefaults.standard.set(missCache, forKey: "exactMealImageMissCacheV1")
    }

    // 优惠券预览图：先按对应餐品编码/全名 exact 找（含参考餐厅图库），再按券名匹配菜单
    func couponPreviewImage(productCodes: [String] = [], productNames: [String] = [],
                            name: String, desc: String = "") -> String {
        for code in productCodes {
            let img = exactMealImage(code: code)
            if !img.isEmpty { return img }
        }
        for productName in productNames {
            let img = exactMealImage(name: productName)
            if !img.isEmpty { return img }
        }
        let byProductName = productNames.joined(separator: "、")
        let img = menuImage(forCoupon: byProductName.isEmpty ? name : byProductName, desc: desc)
        return img.isEmpty ? menuImage(forCoupon: name, desc: desc) : img
    }

    func couponClean(_ raw: String) -> String {
        var core = raw
        for (from, to) in [("无糖可口可乐", "可乐"), ("可口可乐", "可乐"), ("零度可乐", "可乐")] {
            core = core.replacingOccurrences(of: from, with: to)
        }
        for token in ["买一送一", "买一赠一", "买二送一", "第二件半价", "第二份半价", "半价",
                      "兑换券", "优惠券", "立减券", "到店券", "外卖券", "通用券",
                      "麦乐送", "到店", "堂食", "外卖", "自取", "立减", "满减",
                      "免费", "专享", "会员", "活动", "限时", "指定", "任意", "单品",
                      "超大杯", "特大杯", "大杯", "中杯", "小杯", "大份", "中份", "小份", "标准杯",
                      "券", "满", "减", "赠", "送", "享", "元", "折",
                      "大", "中", "小"] {
            core = core.replacingOccurrences(of: token, with: "")
        }
        return core.filter { !$0.isWhitespace && !$0.isNumber && !"()（）【】-·/¥￥.,，。:：;；!！?？xX×".contains($0) }
    }


    var virtualCouponContextKey: String {
        storeCouponsKey ?? "\(selectedStore?.storeCode ?? "")|\(isDelivery ? 2 : 1)|\(reservationDate.map(Self.reservationArgumentText) ?? "")"
    }

    func virtualCouponUnavailableReason(couponId: String) -> String? {
        guard !couponId.isEmpty else { return nil }
        return virtualCouponUnavailableReasons["\(virtualCouponContextKey)|\(couponId)"]
    }

    func markVirtualCouponUnavailable(couponId: String, reason: String) {
        guard !couponId.isEmpty else { return }
        virtualCouponUnavailableReasons["\(virtualCouponContextKey)|\(couponId)"] = reason
        storeCoupons.removeAll { $0.id == couponId }
    }

    func clearVirtualCouponUnavailable(couponId: String) {
        guard !couponId.isEmpty else { return }
        virtualCouponUnavailableReasons.removeValue(forKey: "\(virtualCouponContextKey)|\(couponId)")
    }

    func hasChoiceText(_ coupon: MyCoupon) -> Bool {
        let text = ([coupon.name] + coupon.productNames).joined(separator: " ")
        return text.range(of: #"([0-9]+|[二三四五])选([0-9]+|[一二三四五])"#,
                          options: .regularExpression) != nil
    }

    func isChoiceCoupon(_ coupon: MyCoupon) -> Bool {
        !coupon.isOrderCoupon && !coupon.productCodes.isEmpty && hasChoiceText(coupon)
    }

    // query-my-coupons 不带适用商品编码，虚拟二选一券要从门店券按 couponId 补商品信息
    func enrichCouponProductInfo(_ coupon: MyCoupon) async -> MyCoupon {
        var enriched = coupon
        func fillFromStoreCoupons() {
            guard enriched.productCodes.isEmpty,
                  let group = storeCoupons.first(where: {
                      $0.id == coupon.couponId || $0.title == coupon.name
                  }) else { return }
            enriched.productCodes = group.productCodes
            enriched.productNames = group.productNames
        }
        fillFromStoreCoupons()
        guard enriched.productCodes.isEmpty, !coupon.isOrderCoupon,
              hasChoiceText(coupon), selectedStore != nil else { return enriched }
        loadStoreCoupons(force: true)
        busy = true
        defer { busy = false }
        for _ in 0..<50 {
            fillFromStoreCoupons()
            if !enriched.productCodes.isEmpty { break }
            if virtualCouponUnavailableReason(couponId: coupon.couponId) != nil { break }
            if let key = storeCouponsKey, storeCouponsLoadedKey == key { break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        fillFromStoreCoupons()
        return enriched
    }

    func isVirtualChoiceCoupon(_ coupon: MyCoupon) -> Bool {
        isChoiceCoupon(coupon) && coupon.productCodes.contains { code in
            !meals.contains { $0.code == code }
        }
    }

    func couponFixedPrice(_ coupon: MyCoupon) -> Double? {
        if coupon.name.contains("免费") { return 0 }
        guard let range = coupon.name.range(
            of: #"^\s*(?:¥|￥)?([0-9]+(?:\.[0-9]+)?)\s*元"#,
            options: .regularExpression) else { return nil }
        let text = String(coupon.name[range]).filter { $0.isNumber || $0 == "." }
        return Double(text)
    }

    func choiceCouponMeal(_ coupon: MyCoupon) -> Meal? {
        for code in coupon.productCodes {
            if let meal = meals.first(where: { $0.code == code }) { return meal }
        }
        guard let code = coupon.productCodes.first else { return nil }
        let name = coupon.productNames.first ?? coupon.name
        let image = coupon.image.isEmpty
            ? couponPreviewImage(productCodes: coupon.productCodes,
                                 productNames: coupon.productNames,
                                 name: coupon.name, desc: coupon.desc)
            : coupon.image
        return Meal(id: "优惠券|\(code)", code: code, name: name,
                    price: couponFixedPrice(coupon), image: image, category: "优惠券")
    }

    func couponRoundList(rounds: [JSONValue], overrideRound: Int? = nil,
                         overrideChoice: Int? = nil) -> (JSONValue?, String, Double) {
        let picks = MealDetailView.defaultPicks(rounds)
        var arr: [JSONValue] = []
        var specParts: [String] = []
        var extra = 0.0
        for (ri, round) in rounds.enumerated() {
            let choices = MealDetailView.choices(round)
            let idx = ri == overrideRound ? overrideChoice : picks[ri]
            guard let idx, choices.indices.contains(idx) else { continue }
            let choice = choices[idx]
            let roundId = round.str(["round", "roundId", "id"])
            var comboItem: [String: JSONValue] = [
                "code": .string(choice.str(["code", "productCode"])),
                "quantity": .number(1)
            ]
            if let mod = ModificationSupport.modification(in: choice),
               let payload = ModificationSupport.payload(
                mod, selection: ModificationSupport.defaultSelection(mod)) {
                comboItem["modification"] = payload
            }
            let diffRaw = choice.field(["diffPrice"])?.number
                ?? Double(choice.str(["diffPrice"]).filter {
                    $0.isNumber || $0 == "." || $0 == "-"
                }) ?? 0
            extra += diffRaw
            arr.append(.object([
                "round": .string(roundId.isEmpty ? "\(ri + 1)" : roundId),
                "comboItemList": .array([.object(comboItem)])
            ]))
            let part = choice.str(["name", "productName"])
            if !part.isEmpty { specParts.append(part) }
        }
        return (arr.isEmpty ? nil : .array(arr), specParts.joined(separator: "、"), extra)
    }

    private enum VirtualCouponAvailability {
        case available
        case unavailable(String)
        case unknown
    }

    private func virtualCouponQuoteAvailability(coupon: MyCoupon,
                                                couponCode: String) async -> VirtualCouponAvailability {
        guard let meal = choiceCouponMeal(coupon),
              !coupon.couponId.isEmpty, !couponCode.isEmpty else { return .unknown }
        let rounds: [JSONValue]
        do {
            rounds = try await fetchMealRounds(meal)
        } catch {
            return .unknown
        }
        guard let roundIndex = rounds.firstIndex(where: {
            MealDetailView.choices($0).count > 1
        }) else {
            return .unavailable("当前餐厅不可用（没拿到可选口味）")
        }
        var sawUnknown = false
        var lastReason = "当前餐厅不可用（服务端算价拒绝）"
        for choiceIndex in MealDetailView.choices(rounds[roundIndex]).indices {
            let roundList = couponRoundList(rounds: rounds, overrideRound: roundIndex,
                                            overrideChoice: choiceIndex).0
            var item: [String: JSONValue] = [
                "productCode": .string(meal.code),
                "quantity": .number(1),
                "couponId": .string(coupon.couponId),
                "couponCode": .string(couponCode)
            ]
            if let roundList { item["roundList"] = roundList }
            var args = toolArgs()
            args["items"] = .array([.object(item)])
            do {
                let r = try await client.callTool(token: token, name: "calculate-price",
                                                  arguments: args)
                let code = r.dict["code"]?.number
                let success: Bool
                if case .bool(let b) = r.dict["success"] ?? .null { success = b }
                else { success = code == nil || code == 200 }
                if success && (code == nil || code == 200) { return .available }
                let message = r.str(["message", "msg"])
                let detail = "\(code.map { String(Int($0)) } ?? "") \(message)"
                if Self.isDefinitiveCouponQuoteFailure(detail) {
                    lastReason = message.isEmpty
                        ? "当前餐厅不可用（服务端算价拒绝）"
                        : "当前餐厅不可用（\(message)）"
                } else {
                    sawUnknown = true
                }
            } catch {
                if Self.isDefinitiveCouponQuoteFailure(error.localizedDescription) {
                    lastReason = "当前餐厅不可用（服务端算价拒绝）"
                } else {
                    sawUnknown = true
                }
            }
        }
        return sawUnknown ? .unknown : .unavailable(lastReason)
    }

    static func isDefinitiveCouponQuoteFailure(_ text: String) -> Bool {
        text.contains("60006") || text.contains("600012")
            || text.contains("不可售") || text.contains("售罄")
            || text.contains("促销规则不支持") || text.contains("当前餐厅不可用")
    }

    // 门店券接口会把虚拟二选一券报成可用，但算价可能拒绝；加载浮窗前逐个口味真实算价，
    // 全都拒绝就从可用计数里剔除并记住原因，网络等不确定失败则保留，避免误杀。
    func validateVirtualChoiceCoupons(_ coupons: [StoreCoupon], key: String) async -> [StoreCoupon] {
        guard !meals.isEmpty else { return coupons }
        var out: [StoreCoupon] = []
        for coupon in coupons {
            let myCoupon = coupon.asMyCoupon
            guard isVirtualChoiceCoupon(myCoupon) else {
                out.append(coupon)
                continue
            }
            let code = coupon.couponCodes.first { !cartBoundCouponCodes.contains($0) }
                ?? coupon.couponCodes.first ?? ""
            let availability = await virtualCouponQuoteAvailability(coupon: myCoupon,
                                                                    couponCode: code)
            guard storeCouponsKey == key else { return coupons }
            switch availability {
            case .available:
                clearVirtualCouponUnavailable(couponId: coupon.id)
                out.append(coupon)
            case .unavailable(let reason):
                markVirtualCouponUnavailable(couponId: coupon.id, reason: reason)
            case .unknown:
                if virtualCouponUnavailableReason(couponId: coupon.id) == nil {
                    out.append(coupon)
                }
            }
        }
        return out
    }

    func prepareVirtualCouponChoice(_ coupon: MyCoupon) async -> Bool {
        guard isChoiceCoupon(coupon), let meal = choiceCouponMeal(coupon) else { return false }
        if pendingVirtualCouponChoice != nil { return true }
        busy = true
        defer { busy = false }
        let rounds: [JSONValue]
        do {
            rounds = try await fetchMealRounds(meal)
        } catch {
            errorText = "可选口味加载失败：\(error.localizedDescription)"
            return true
        }
        guard let roundIndex = rounds.firstIndex(where: {
            MealDetailView.choices($0).count > 1
        }) else { return false }
        let options = MealDetailView.choices(rounds[roundIndex]).enumerated().map { index, choice in
            VirtualCouponChoiceOption(
                id: "\(roundIndex)-\(index)-\(choice.str(["code", "productCode"]))",
                roundIndex: roundIndex, choiceIndex: index,
                name: choice.str(["name", "productName"]))
        }.filter { !$0.name.isEmpty }
        guard options.count > 1 else { return false }
        selectedTab = 0
        pendingVirtualCouponChoice = PendingVirtualCouponChoice(
            coupon: coupon, meal: meal, rounds: rounds, options: options)
        return true
    }

    func cancelVirtualCouponChoice() {
        pendingVirtualCouponChoice = nil
    }

    func confirmVirtualCouponChoice(_ option: VirtualCouponChoiceOption) {
        guard let pending = pendingVirtualCouponChoice else { return }
        pendingVirtualCouponChoice = nil
        Task { await addVirtualCouponChoice(pending, option: option) }
    }

    func addVirtualCouponChoice(_ pending: PendingVirtualCouponChoice,
                                option: VirtualCouponChoiceOption) async {
        guard !applyingCoupon else { return }
        applyingCoupon = true
        defer { applyingCoupon = false }
        let coupon = pending.coupon
        if !coupon.couponCode.isEmpty && cartBoundCouponCodes.contains(coupon.couponCode) {
            autoClaimText = "「\(coupon.name)」已经用在购物车里啦"
            return
        }
        let built = couponRoundList(rounds: pending.rounds,
                                    overrideRound: option.roundIndex,
                                    overrideChoice: option.choiceIndex)
        let binding: CouponBinding? = (!coupon.couponId.isEmpty && !coupon.couponCode.isEmpty)
            ? CouponBinding(couponId: coupon.couponId, couponCode: coupon.couponCode,
                            name: coupon.name, coveredQuantity: 1)
            : nil
        busy = true
        addSpecItem(meal: pending.meal, quantity: 1, roundList: built.0,
                    specText: built.1.isEmpty ? option.name : built.1,
                    extraPrice: built.2, coupon: binding)
        let removed = await refreshCartQuote()
        busy = false
        if let binding, removed.contains(binding.couponCode) {
            autoClaimText = "「\(coupon.name)」当前餐厅不可用，已从可用券去掉"
        } else if binding == nil {
            autoClaimText = "已加购物车：\(option.name)（这张券没拿到券码，价格没变）"
        } else if let quote = freshCartQuote {
            autoClaimText = quote.discount > 0
                ? "已用券加购物车：\(option.name)，已优惠 \(formatPrice(quote.discount))，应付 \(formatPrice(quote.payable))"
                : "已用券加购物车：\(option.name)，应付 \(formatPrice(quote.payable))"
        } else {
            autoClaimText = "已用券加购物车：\(option.name)，结算时按券价算"
        }
    }

    func mealForCoupon(_ coupon: MyCoupon) -> Meal? {
        for code in coupon.productCodes {
            if let meal = meals.first(where: { $0.code == code }) { return meal }
        }
        let generic: Set<String> = ["汉堡", "套餐", "饮料", "小食", "甜品", "咖啡", "餐品", "食品", "商品"]
        func match(_ text: String) -> Meal? {
            let target = couponClean(text)
            guard target.count >= 2, !generic.contains(target) else { return nil }
            let size = ["大杯", "中杯", "小杯", "大份", "中份", "小份", "大", "中", "小"]
                .first { text.contains($0) }
            let scored = meals.compactMap { meal -> (Int, Int, Meal)? in
                let candidate = couponClean(meal.name)
                guard candidate.count >= 2, !generic.contains(candidate) else { return nil }
                var score: Int
                if candidate == target { score = 1000 + candidate.count }
                else if target.contains(candidate) { score = 500 + candidate.count }
                else if candidate.contains(target) { score = target.count }
                else { return nil }
                if let size, meal.name.contains(size) { score += 80 }
                return (score, candidate.count, meal)
            }
            return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.first?.2
        }
        for name in coupon.productNames {
            if let meal = match(name) { return meal }
        }
        return match(coupon.name) ?? match(coupon.desc)
    }

    func useCoupon(_ coupon: MyCoupon) async {
        selectedTab = 0
        pendingCoupon = nil
        guard selectedStore != nil else {
            pendingCoupon = coupon
            autoClaimText = "选好餐厅后自动加对应商品"
            return
        }
        var waits = 0
        while busy && meals.isEmpty && waits < 40 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            waits += 1
        }
        if meals.isEmpty {
            busy = true
            do { try await loadMenuAsync() } catch {
                errorText = "菜单加载失败：\(error.localizedDescription)"
            }
            busy = false
        }
        await addCouponProduct(coupon)
    }

    func applyPendingCouponIfNeeded() async {
        guard let coupon = pendingCoupon, !applyingCoupon else { return }
        pendingCoupon = nil
        selectedTab = 0
        await addCouponProduct(coupon)
    }

    func addCouponProduct(_ coupon: MyCoupon) async {
        guard !applyingCoupon else { return }
        let coupon = await enrichCouponProductInfo(coupon)
        // 订单券不能绑到商品上（实测会把商品吞掉），它靠服务端在算价时自动立减，
        // 这里只刷新真实算价让价格变化看得见
        if coupon.isOrderCoupon {
            if (isDelivery && !coupon.canUseDelivery) || (!isDelivery && !coupon.canUseInStore) {
                autoClaimText = "「\(coupon.name)」是\(coupon.channelText)的，切到对应方式再用"
                return
            }
            if cartItems.isEmpty {
                autoClaimText = "先选餐品，「\(coupon.name)」结算时自动立减"
            } else {
                await refreshCartQuote()
                if let quote = freshCartQuote, quote.discount > 0 {
                    autoClaimText = "已按「\(coupon.name)」算价，已优惠 \(formatPrice(quote.discount))，应付 \(formatPrice(quote.payable))"
                } else {
                    autoClaimText = "「\(coupon.name)」还没达到使用条件，结算时自动立减"
                }
            }
            return
        }
        if !coupon.couponCode.isEmpty && cartBoundCouponCodes.contains(coupon.couponCode) {
            autoClaimText = "「\(coupon.name)」已经用在购物车里啦"
            return
        }
        if (isDelivery && !coupon.canUseDelivery) || (!isDelivery && !coupon.canUseInStore) {
            autoClaimText = "「\(coupon.name)」是\(coupon.channelText)的，切到对应方式再用"
            return
        }
        if let reason = virtualCouponUnavailableReason(couponId: coupon.couponId) {
            autoClaimText = "「\(coupon.name)」\(reason)"
            return
        }
        // 二选一券先选口味；虚拟商品不在菜单里也不能按普通餐品匹配
        if isChoiceCoupon(coupon), await prepareVirtualCouponChoice(coupon) {
            return
        }
        guard let meal = mealForCoupon(coupon) else {
            let target = couponClean(coupon.name)
            if target.count < 2 {
                autoClaimText = "已到点餐页，选好商品结算时用券"
            } else {
                errorText = "没找到「\(coupon.name)」对应的商品，去点餐页手动选吧"
            }
            return
        }
        applyingCoupon = true
        defer { applyingCoupon = false }
        let text = coupon.name + coupon.desc
        var quantity = 1
        if text.contains("买二送一") { quantity = 3 }
        else if text.contains("买一送一") || text.contains("买一赠一")
                    || text.contains("第二件半价") || text.contains("第二份半价")
                    || text.contains("两份") || text.contains("2份") || text.contains("×2") {
            quantity = 2
        }
        busy = true
        defer { busy = false }
        let rounds: [JSONValue]
        do {
            rounds = try await fetchMealRounds(meal)
        } catch {
            errorText = "对应商品规格加载失败：\(error.localizedDescription)"
            return
        }
        // 真正把券绑到这件餐品上，算价/下单时传 couponId + couponCode
        let binding: CouponBinding? = (!coupon.couponId.isEmpty && !coupon.couponCode.isEmpty)
            ? CouponBinding(couponId: coupon.couponId, couponCode: coupon.couponCode,
                            name: coupon.name, coveredQuantity: quantity)
            : nil
        if rounds.isEmpty && mealModificationCache[meal.code] == nil {
            if let i = cartItems.firstIndex(where: { $0.id == meal.code }) {
                cartItems[i].quantity = min(20, cartItems[i].quantity + quantity)
                if let binding {
                    cartItems[i].coupons = cartItems[i].boundCoupons + [binding]
                }
                cartItems[i].coupons = Self.prunedCoupons(cartItems[i].boundCoupons,
                                                         quantity: cartItems[i].quantity)
            } else {
                cartItems.append(CartItem(id: meal.code, meal: meal, quantity: quantity,
                                          roundList: nil, specText: "", extraPrice: 0,
                                          coupons: binding.map { [$0] }))
            }
        } else {
            let picks = MealDetailView.defaultPicks(rounds)
            var arr: [JSONValue] = []
            var specParts: [String] = []
            var extra = 0.0
            for (ri, round) in rounds.enumerated() {
                let cs = MealDetailView.choices(round)
                guard let idx = picks[ri], cs.indices.contains(idx) else { continue }
                let choice = cs[idx]
                let roundId = round.str(["round", "roundId", "id"])
                var comboItem: [String: JSONValue] = [
                    "code": .string(choice.str(["code", "productCode"])),
                    "quantity": .number(1)
                ]
                var part = choice.str(["name", "productName"])
                if let mod = ModificationSupport.modification(in: choice),
                   let payload = ModificationSupport.payload(mod, selection: ModificationSupport.defaultSelection(mod)) {
                    comboItem["modification"] = payload
                }
                let diffRaw = choice.field(["diffPrice"])?.number
                    ?? Double(choice.str(["diffPrice"]).filter { $0.isNumber || $0 == "." || $0 == "-" }) ?? 0
                extra += diffRaw
                arr.append(.object([
                    "round": .string(roundId.isEmpty ? "\(ri + 1)" : roundId),
                    "comboItemList": .array([.object(comboItem)])
                ]))
                if !part.isEmpty { specParts.append(part) }
            }
            var topPayload: JSONValue?
            if let mod = mealModificationCache[meal.code] {
                topPayload = ModificationSupport.payload(mod, selection: ModificationSupport.defaultSelection(mod))
            }
            addSpecItem(meal: meal, quantity: quantity,
                        roundList: arr.isEmpty ? nil : .array(arr),
                        modification: topPayload,
                        specText: specParts.joined(separator: "、"), extraPrice: extra,
                        coupon: binding)
        }
        // 立即真实算价：券在这家店/当前方式用不了会被自动解绑并提示，餐品保留
        let removed = await refreshCartQuote()
        if let binding, removed.contains(binding.couponCode) {
            autoClaimText = "「\(coupon.name)」在这家餐厅用不了，已加购物车按原价：\(meal.name) ×\(quantity)"
        } else if binding == nil {
            autoClaimText = "已加购物车：\(meal.name) ×\(quantity)（这张券没拿到券码，价格没变）"
        } else if let quote = freshCartQuote {
            autoClaimText = quote.discount > 0
                ? "已用券加购物车：\(meal.name) ×\(quantity)，已优惠 \(formatPrice(quote.discount))，应付 \(formatPrice(quote.payable))"
                : "已用券加购物车：\(meal.name) ×\(quantity)，应付 \(formatPrice(quote.payable))"
        } else {
            autoClaimText = "已用券加购物车：\(meal.name) ×\(quantity)，结算时按券价算"
        }
    }

    static func parseMeals(_ root: JSONValue) -> [Meal] {
        let data = root.dict["data"] ?? root
        // 详情表：data.meals 映射表为主，兼容数组/别名键
        var detailMap: [String: JSONValue] = [:]
        for key in ["meals", "mealMap", "products", "productMap", "items", "goods"] {
            guard let v = data.dict[key] else { continue }
            if !v.dict.isEmpty { detailMap = v.dict; break }
            if !v.list.isEmpty {
                for d in v.list {
                    let c = d.str(["code", "productCode", "mealCode", "itemCode", "id"])
                    if !c.isEmpty { detailMap[c] = d }
                }
                if !detailMap.isEmpty { break }
            }
        }
        var out: [Meal] = []
        var seenInCategory = Set<String>()
        var seenCodes = Set<String>()
        func tagsOf(_ v: JSONValue) -> [String] {
            var tags: [String] = []
            for key in ["tags", "tagList", "labels", "labelList", "badges", "features"] {
                for item in v.dict[key]?.list ?? [] {
                    let raw = item.str(["name", "text", "label", "title", "tagName"])
                    let t = raw.isEmpty ? item.text : raw
                    if !t.isEmpty && t.count <= 12 && !tags.contains(t) { tags.append(t) }
                }
            }
            for key in ["tag", "label", "badge"] {
                let t = v.str([key])
                if !t.isEmpty && t.count <= 12 && !tags.contains(t) { tags.append(t) }
            }
            return Array(tags.prefix(3))
        }
        // item 为分类里的条目（可能只有 code+tags，也可能自带名称/价格）；详情表缺失时用条目自身字段兜底，不丢品
        func makeMeal(code rawCode: String, category: String, item: JSONValue? = nil, extraTags: [String] = []) {
            let code = rawCode.trimmingCharacters(in: .whitespaces)
            guard !code.isEmpty else { return }
            let seenKey = category + "|" + code
            guard !seenInCategory.contains(seenKey) else { return }
            let d = detailMap[code] ?? item ?? .null
            var name = d.str(["name", "productName", "mealName", "title", "goodsName"])
            if name.isEmpty, let item { name = item.str(["name", "productName", "mealName", "title", "goodsName"]) }
            guard !name.isEmpty else { return }
            seenInCategory.insert(seenKey)
            seenCodes.insert(code)
            var price = d.field(["currentPrice", "price", "salePrice", "sellPrice"])?.number
            if price == nil, let item { price = item.field(["currentPrice", "price", "salePrice", "sellPrice"])?.number }
            var original = d.field(["originalPrice", "originPrice", "marketPrice", "listPrice"])?.number
            if original == nil, let item { original = item.field(["originalPrice", "originPrice", "marketPrice", "listPrice"])?.number }
            var tags = extraTags
            for t in tagsOf(d) where !tags.contains(t) { tags.append(t) }
            var img = d.str(["image", "imageUrl", "imageURL", "productImage", "productImageUrl",
                             "mealImage", "mainImage", "pic", "picUrl", "picture", "pictureUrl",
                             "img", "imgUrl", "photo", "thumbnail", "icon", "cover"])
            if normalizeImageURL(img).isEmpty { img = findImageURL(d) }
            if normalizeImageURL(img).isEmpty, let item {
                img = item.str(["image", "imageUrl", "productImage", "pic", "picUrl", "img", "imgUrl", "photo", "thumbnail", "icon", "cover"])
                if normalizeImageURL(img).isEmpty { img = findImageURL(item) }
            }
            out.append(Meal(id: seenKey, code: code, name: name, price: price ?? original,
                            image: img, category: category,
                            tags: Array(tags.prefix(3)),
                            originalPrice: (original != nil && price != nil && original! > price!) ? original : nil))
        }
        func codeOf(_ item: JSONValue) -> String {
            if case .string(let s) = item { return s }
            if case .number = item { return item.text }
            return item.str(["code", "productCode", "mealCode", "itemCode", "goodsCode", "id", "productId"])
        }
        // 递归分类：兼容嵌套子分类和多种餐品列表键名
        func walkCategory(_ cat: JSONValue, depth: Int) {
            guard depth < 4 else { return }
            let catName = cat.str(["name", "categoryName", "title", "label"])
            if catName == "我的常点" { return }
            let category = catName.isEmpty ? "全部" : catName
            for key in ["meals", "products", "items", "mealList", "productList", "goodsList", "list"] {
                for item in cat.dict[key]?.list ?? [] {
                    makeMeal(code: codeOf(item), category: category, item: item, extraTags: tagsOf(item))
                }
            }
            for key in ["subCategories", "subcategories", "children", "childCategories", "categories"] {
                for sub in cat.dict[key]?.list ?? [] {
                    // children 里混着餐品时按餐品处理，带餐品列表的按子分类处理
                    let hasMeals = ["meals", "products", "items", "mealList", "productList"].contains { !(sub.dict[$0]?.list ?? []).isEmpty }
                    if hasMeals || sub.dict["subCategories"] != nil {
                        walkCategory(sub, depth: depth + 1)
                    } else {
                        makeMeal(code: codeOf(sub), category: category, item: sub, extraTags: tagsOf(sub))
                    }
                }
            }
        }
        var categoryList: [JSONValue] = []
        for key in ["categories", "categoryList", "menuCategories", "catalogs"] {
            if let list = data.dict[key]?.list, !list.isEmpty { categoryList = list; break }
            if let dict = data.dict[key]?.dict, !dict.isEmpty { categoryList = Array(dict.values); break }
        }
        for cat in categoryList { walkCategory(cat, depth: 0) }
        // 详情表里没被任何分类收录、但有名称和价格的餐品补进「更多餐品」，避免官方有、本 App 没有
        for (code, d) in detailMap where !seenCodes.contains(code) {
            let name = d.str(["name", "productName", "mealName", "title", "goodsName"])
            let price = d.field(["currentPrice", "price", "salePrice", "sellPrice"])?.number
            guard !name.isEmpty, let price, price > 0 else { continue }
            makeMeal(code: code, category: "更多餐品", item: d)
        }
        if out.isEmpty {
            func walk(_ value: JSONValue, depth: Int) {
                guard depth < 7 else { return }
                switch value {
                case .object(let d):
                    let code = value.str(["productCode", "code", "mealCode"])
                    let name = value.str(["productName", "name", "mealName"])
                    if !code.isEmpty && !name.isEmpty && !seenCodes.contains(code) {
                        seenCodes.insert(code)
                        out.append(Meal(id: "全部|" + code, code: code, name: name,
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

    // 算价/下单参数：绑了券的件数拆成单独商品项传 couponId + couponCode，
    // 没绑券的剩余件数按原价。excluding/only 用于校验时隔离出用不了的券。
    private func orderArgs(excludingCouponCodes: Set<String> = [],
                           onlyCouponCode: String? = nil) -> [String: JSONValue] {
        var args = toolArgs()
        var items: [JSONValue] = []
        for item in cartItems {
            func makeItem(quantity: Int, binding: CouponBinding?) -> JSONValue {
                var obj: [String: JSONValue] = [
                    "productCode": .string(item.meal.code),
                    "quantity": .number(Double(quantity))
                ]
                if let rl = item.roundList { obj["roundList"] = rl }
                if let mod = item.modification { obj["modification"] = mod }
                if let binding {
                    obj["couponId"] = .string(binding.couponId)
                    obj["couponCode"] = .string(binding.couponCode)
                }
                return .object(obj)
            }
            var remaining = item.quantity
            for binding in item.boundCoupons {
                guard remaining > 0 else { break }
                if excludingCouponCodes.contains(binding.couponCode) { continue }
                if let onlyCouponCode, binding.couponCode != onlyCouponCode { continue }
                let covered = min(max(0, binding.coveredQuantity), remaining)
                guard covered > 0 else { continue }
                items.append(makeItem(quantity: covered, binding: binding))
                remaining -= covered
            }
            if remaining > 0 {
                items.append(makeItem(quantity: remaining, binding: nil))
            }
        }
        args["items"] = .array(items)
        return args
    }

    // 当前购物车+餐厅+方式+预约的算价指纹，算价结果对不上就不显示旧价格
    var cartQuoteKey: String {
        let items = cartItems.map { item in
            let coupons = item.boundCoupons
                .map { "\($0.couponCode)x\($0.coveredQuantity)" }.joined(separator: "+")
            return "\(item.id)x\(item.quantity)|\(item.specText)|\(coupons)"
        }.joined(separator: ",")
        return [String(token.hashValue), selectedStore?.storeCode ?? "",
                selectedStore?.beCode ?? "", isDelivery ? "delivery" : "pickup",
                reservationDate.map(Self.reservationArgumentText) ?? "", items]
            .joined(separator: "|")
    }

    func scheduleCartQuoteRefresh() {
        cartQuoteTask?.cancel()
        cartQuoteTask = nil
        // 缺失本地价格也要算价：算价成功会回填单价，挡在这里就永远价格待确认
        guard selectedStore != nil, !cartItems.isEmpty,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if cartItems.isEmpty { cartQuote = nil }
            return
        }
        cartQuoteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.refreshCartQuote()
        }
    }

    private struct QuoteAttempt {
        var quote: CartQuote?
        var message: String = ""
    }

    private func calculateQuote(excludingCouponCodes: Set<String> = [],
                                onlyCouponCode: String? = nil,
                                key: String) async -> QuoteAttempt {
        do {
            let r = try await client.callTool(
                token: token, name: "calculate-price",
                arguments: orderArgs(excludingCouponCodes: excludingCouponCodes,
                                     onlyCouponCode: onlyCouponCode))
            applyTakeWays(r)
            let code = r.dict["code"]?.number
            let success: Bool
            if case .bool(let b) = r.dict["success"] ?? .null { success = b }
            else { success = (code == nil || code == 200) }
            guard success, code == nil || code == 200 else {
                let msg = r.str(["message", "msg"])
                return QuoteAttempt(quote: nil,
                                    message: msg.isEmpty ? "算价失败" : msg)
            }
            let data = r.dict["data"] ?? r
            func fen(_ keys: [String]) -> Double? {
                data.field(keys)?.number.map { $0 / 100 }
            }
            guard let payable = fen(["price"]) else {
                return QuoteAttempt(quote: nil, message: "算价完成，但没解析出金额")
            }
            if key == cartQuoteKey { applyQuoteProductPrices(data) }
            let enjoyed = data.dict["enjoyed"] ?? .null
            let enjoyedName = enjoyed.str(["promotionName", "name", "title"])
            let enjoyedDiscount = enjoyed.field(["realDiscount"])?.number ?? 0
            let enjoyedText = enjoyedName.isEmpty ? ""
                : (enjoyedDiscount > 0 ? "\(enjoyedName) -\(formatPrice(enjoyedDiscount))" : enjoyedName)
            return QuoteAttempt(quote: CartQuote(
                key: key,
                productPayable: fen(["productPrice"]) ?? payable,
                payable: payable,
                original: fen(["originalPrice"]) ?? payable,
                discount: fen(["discount"]) ?? 0,
                deliveryFee: fen(["deliveryPrice"]) ?? 0,
                packingFee: fen(["packingPrice"]) ?? 0,
                enjoyedText: enjoyedText))
        } catch {
            return QuoteAttempt(quote: nil, message: error.localizedDescription)
        }
    }

    // 真实算价并校验券绑定。返回被解绑的券码。
    // 算价失败时先试不带券：不带券能算，说明是券的问题，逐张隔离出用不了的解绑并提示，
    // 餐品保留按原价，不让一张坏券堵住整个结算；不带券也失败则保留绑定（多半是网络/门店问题）。
    @discardableResult
    func refreshCartQuote() async -> Set<String> {
        cartQuoteTask?.cancel()
        cartQuoteTask = nil
        guard selectedStore != nil, !cartItems.isEmpty,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if cartItems.isEmpty { cartQuote = nil }
            return []
        }
        cartQuoteGeneration += 1
        let generation = cartQuoteGeneration
        let key = cartQuoteKey
        cartQuoteLoading = true
        defer { if generation == cartQuoteGeneration { cartQuoteLoading = false } }
        let attempt = await calculateQuote(key: key)
        guard generation == cartQuoteGeneration else { return [] }
        if let quote = attempt.quote {
            if cartQuoteKey == key { cartQuote = quote }
            return []
        }
        let bindings = cartItems.flatMap { $0.boundCoupons }
        guard !bindings.isEmpty else {
            if cartQuoteKey == key { cartQuote = nil }
            return []
        }
        let allCodes = Set(bindings.map { $0.couponCode })
        let noCoupon = await calculateQuote(excludingCouponCodes: allCodes, key: key)
        guard generation == cartQuoteGeneration else { return [] }
        guard noCoupon.quote != nil else {
            if cartQuoteKey == key { cartQuote = nil }
            return []
        }
        // 逐张单独试，找出本身就用不了的
        var invalid: Set<String> = []
        for binding in bindings {
            let single = await calculateQuote(onlyCouponCode: binding.couponCode, key: key)
            guard generation == cartQuoteGeneration else { return [] }
            if single.quote == nil { invalid.insert(binding.couponCode) }
        }
        // 单独都能用、合起来不行（叠加冲突）：从最后一张开始逐张解绑直到能算
        var finalQuote: CartQuote? = invalid.count == bindings.count ? noCoupon.quote : nil
        if invalid.count < bindings.count {
            let retry = await calculateQuote(excludingCouponCodes: invalid, key: key)
            guard generation == cartQuoteGeneration else { return [] }
            if let quote = retry.quote {
                finalQuote = quote
            } else {
                var excluded = invalid
                for binding in bindings.reversed() where !excluded.contains(binding.couponCode) {
                    excluded.insert(binding.couponCode)
                    let next = await calculateQuote(excludingCouponCodes: excluded, key: key)
                    guard generation == cartQuoteGeneration else { return [] }
                    if let quote = next.quote { finalQuote = quote; break }
                }
                invalid = excluded
            }
        }
        guard !invalid.isEmpty else { return [] }
        let removedNames = bindings.filter { invalid.contains($0.couponCode) }.map { $0.name }
        var removedVirtualItem = false
        cartItems = cartItems.compactMap { item in
            var copy = item
            let invalidBindings = item.boundCoupons.filter { invalid.contains($0.couponCode) }
            copy.coupons = item.boundCoupons.filter { !invalid.contains($0.couponCode) }
            if item.meal.category == "优惠券", !invalidBindings.isEmpty {
                removedVirtualItem = true
                for binding in invalidBindings {
                    markVirtualCouponUnavailable(
                        couponId: binding.couponId,
                        reason: "当前餐厅不可用（服务端算价拒绝）")
                }
                // 虚拟商品不能脱离券按原价留下，只保留仍有有效券覆盖的件数
                copy.quantity = min(copy.quantity, copy.couponCoveredQuantity)
                if copy.quantity <= 0 { return nil }
                copy.coupons = Self.prunedCoupons(copy.boundCoupons, quantity: copy.quantity)
            }
            return copy
        }
        cartQuoteTask?.cancel()
        cartQuoteTask = nil
        if cartItems.isEmpty {
            cartQuote = nil
        } else if removedVirtualItem {
            cartQuote = nil
            scheduleCartQuoteRefresh()
        } else if let finalQuote {
            // 解绑后购物车指纹变了，把算价结果挂到新指纹上直接显示
            cartQuote = CartQuote(key: cartQuoteKey,
                                  productPayable: finalQuote.productPayable,
                                  payable: finalQuote.payable,
                                  original: finalQuote.original,
                                  discount: finalQuote.discount,
                                  deliveryFee: finalQuote.deliveryFee,
                                  packingFee: finalQuote.packingFee,
                                  enjoyedText: finalQuote.enjoyedText)
        } else {
            scheduleCartQuoteRefresh()
        }
        autoClaimText = removedVirtualItem
            ? "「\(removedNames.joined(separator: "、"))」当前餐厅不可用，已从可用券去掉"
            : "「\(removedNames.joined(separator: "、"))」在当前餐厅/方式用不了，已解除绑定，餐品保留原价"
        return invalid
    }

    func applyTakeWays(_ r: JSONValue) {
        let data = r.dict["data"] ?? r
        let list = data.dict["takeWayList"]?.list ?? []
        let ways = list.compactMap { item -> (String, String)? in
            let code = item.str(["code"])
            if code.isEmpty { return nil }
            let title = item.str(["title", "subtitle", "name"])
            return (code, title.isEmpty ? code : title)
        }
        if !ways.isEmpty {
            takeWays = ways
            if !ways.contains(where: { $0.0 == takeWayCode }) {
                takeWayCode = ways.first!.0
            }
        }
    }

    static func amountText(_ r: JSONValue) -> String? {
        let data = r.dict["data"] ?? r
        if let fen = data.field(["price"])?.number, fen >= 0 {
            return formatPrice(fen / 100)
        }
        let yuan = data.str(["realTotalAmount", "payAmount", "totalAmount"])
        if !yuan.isEmpty, let v = Double(yuan) { return formatPrice(v) }
        return nil
    }

    func calculate() {
        run {
            await self.refreshCartQuote()
            if let quote = self.freshCartQuote {
                self.priceText = "应付金额：\(formatPrice(quote.payable))"
                    + (quote.discount > 0 ? "（已优惠 \(formatPrice(quote.discount))）" : "")
            } else {
                self.priceText = "算价失败，检查网络或餐厅状态再试"
            }
        }
    }

    var cartFingerprint: String {
        let items = cartItems.map {
            "\($0.id)x\($0.quantity)|\($0.boundCoupons.map { $0.couponCode }.joined(separator: "+"))"
        }.sorted().joined(separator: ",")
        return [selectedStore?.storeCode ?? "", isDelivery ? "delivery" : takeWayCode,
                selectedAddress?.id ?? "",
                reservationDate.map(Self.reservationArgumentText) ?? "", items].joined(separator: "|")
    }

    func createOrder() {
        // 价格缺失先别拦：下面会先真实算价回填单价，仍缺失才在算价后报错
        if creatingOrder {
            errorText = "正在创建订单，请勿重复点击"
            return
        }
        if payURL != nil, lastOrderedFingerprint == cartFingerprint {
            errorText = "已为当前购物车创建订单，请勿重复下单；加了新菜品后可再下单"
            return
        }
        creatingOrder = true
        run {
            defer { self.creatingOrder = false }
            // 下单前真实算价校验券绑定：用不了的券先解绑，算价都过不了就不创建订单
            await self.refreshCartQuote()
            if self.cartHasMissingPrice {
                self.errorText = "购物车里有餐品没拿到价格，刷新菜单或删掉它再下单"
                return
            }
            guard let quote = self.freshCartQuote else {
                self.priceText = "算价没通过，先检查餐厅/网络或购物车餐品再下单"
                return
            }
            var args = self.orderArgs()
            if self.isDelivery {
                if let addr = self.selectedAddress { args["addressId"] = .string(addr.id) }
            } else {
                args["takeWayCode"] = .string(self.takeWayCode)
            }
            let r = try await self.client.callTool(token: self.token, name: "create-order", arguments: args)
            let data = r.dict["data"] ?? r
            let pay = Self.extractPayLink(r)
            let orderId = Self.findField(r, keys: ["orderId", "orderNo"])
            let expire = (data.dict["orderDetail"] ?? data).str(["expirePayTime"])
            if !expire.isEmpty { self.payExpireText = expire }
            if let url = URL(string: pay), pay.hasPrefix("http") {
                let cacheOrderId = orderId.isEmpty ? orderIdFromPayURL(url) : orderId
                if !cacheOrderId.isEmpty {
                    var cache = UserDefaults.standard.dictionary(forKey: "payLinkCache") as? [String: String] ?? [:]
                    cache[cacheOrderId] = pay
                    UserDefaults.standard.set(cache, forKey: "payLinkCache")
                }
                self.lastOrderedFingerprint = self.cartFingerprint
                self.payURL = url
                self.errorText = nil
                let payOrderId = orderId.isEmpty ? orderIdFromPayURL(url) : orderId
                openMcdCashier(orderId: payOrderId, onOpened: { self.markPayJump() }) { self.payRequest = PayRequest(url: url) }
                let amount = Self.amountText(r) ?? formatPrice(quote.payable)
                self.priceText = "订单已创建" + (orderId.isEmpty ? "" : "（订单号 \(orderId)）") + (amount.isEmpty ? "" : "，应付 \(amount)") + "。请在 15 分钟内付款，超时订单失效。"
            } else {
                let msg = r.str(["message"])
                self.priceText = (msg.isEmpty || msg == "请求成功")
                    ? "订单状态未知，请去麦当劳 App 我的订单核对，不要重复下单"
                    : "下单失败：\(msg)"
            }
        }
    }


    func cachedPayLink(orderId: String) -> String {
        let cache = UserDefaults.standard.dictionary(forKey: "payLinkCache") as? [String: String] ?? [:]
        return cache[orderId] ?? ""
    }


    static func findField(_ value: JSONValue, keys: [String], depth: Int = 0) -> String {
        guard depth < 8 else { return "" }
        switch value {
        case .object(let d):
            for k in keys {
                if let v = d[k], !v.text.isEmpty { return v.text }
            }
            for v in d.values {
                let s = findField(v, keys: keys, depth: depth + 1)
                if !s.isEmpty { return s }
            }
            return ""
        case .array(let a):
            for v in a {
                let s = findField(v, keys: keys, depth: depth + 1)
                if !s.isEmpty { return s }
            }
            return ""
        default:
            return ""
        }
    }

    static func extractPayLink(_ value: JSONValue, depth: Int = 0) -> String {
        guard depth < 8 else { return "" }
        switch value {
        case .string(let s):
            if let r = s.range(of: "https://m.mcd.cn/mcp/scanToPay[^\\s\"']*",
                               options: .regularExpression) {
                return String(s[r])
            }
            return ""
        case .object(let d):
            for k in ["payH5Url", "payUrl", "payURL", "payLink"] {
                if let v = d[k]?.text, v.hasPrefix("http") { return v }
            }
            for v in d.values {
                let s = extractPayLink(v, depth: depth + 1)
                if !s.isEmpty { return s }
            }
            return ""
        case .array(let a):
            for v in a {
                let s = extractPayLink(v, depth: depth + 1)
                if !s.isEmpty { return s }
            }
            return ""
        default:
            return ""
        }
    }

    func openPay(orderId: String, detail: JSONValue?) {
        var link = cachedPayLink(orderId: orderId)
        if link.isEmpty, let detail {
            link = Self.extractPayLink(detail)
        }
        if link.isEmpty, !orderId.isEmpty {
            link = "https://m.mcd.cn/mcp/scanToPay?orderId=\(orderId)"
        }
        if let url = URL(string: link), link.hasPrefix("http") {
            let payOrderId = orderId.isEmpty ? orderIdFromPayURL(url) : orderId
            openMcdCashier(orderId: payOrderId, onOpened: { self.markPayJump() }) { self.payRequest = PayRequest(url: url) }
        } else {
            errorText = "没拿到这单的支付链接，去麦当劳 App 我的订单里付款吧"
        }
    }

    func cancelOrder(orderId: String, reasonCode: Int) async -> Bool {
        do {
            let r = try await client.callTool(token: token, name: "cancel-order",
                                              arguments: ["orderId": .string(orderId),
                                                          "cancelReasonCode": .number(Double(reasonCode))])
            let msg = r.str(["message"])
            if r.dict["success"]?.text == "否" || (!msg.isEmpty && msg != "请求成功" && r.dict["data"] == nil) {
                errorText = "取消失败：\(msg.isEmpty ? "接口没返回原因" : msg)"
                return false
            }
            loadOrders()
            return true
        } catch {
            errorText = "取消失败：\(error.localizedDescription)"
            return false
        }
    }

    func reorder(_ order: OrderInfo) {
        let items = order.products.filter { !$0.code.isEmpty }
        guard !order.storeCode.isEmpty, !items.isEmpty else {
            errorText = "这单没拿到餐品编码，没法再来一单，去点餐页手动选吧"
            return
        }
        notePickupStoreChanged(to: order.storeCode)
        selectedStore = Store(id: order.storeCode, name: order.storeName, address: "",
                              storeCode: order.storeCode, beCode: order.beCode, distance: nil)
        cartItems = items.map { p in
            CartItem(id: p.code,
                     meal: Meal(id: p.code, code: p.code, name: p.name, price: p.price,
                                image: p.image, category: ""),
                     quantity: p.quantity, roundList: nil,
                     specText: p.comboLines.joined(separator: "、"), extraPrice: 0)
        }
        priceText = nil
        payURL = nil
        payRequest = nil
        loadMenu()
        selectedTab = 0
    }

    func markPayJump() {
        awaitingPayReturn = true
    }

    func refreshAfterPayReturnIfNeeded() {
        guard awaitingPayReturn else { return }
        awaitingPayReturn = false
        payReturnRefreshToken += 1
        loadOrders()
        showPayReturnPrompt = true
    }

    // order-list 没有分页参数，官方固定只返回最近 10 单，传 pageNum/pageSize 会被忽略。
    // 更早的订单靠本地历史慢慢攒：每次刷新把最近 10 单合并进本地记录去重保存。
    func fetchRecentOrders() async throws -> [JSONValue] {
        let o = try await client.callTool(token: token, name: "order-list", arguments: [:])
        return findArrays(o).max(by: { $0.count < $1.count }) ?? []
    }

    func mergeOrderHistory(_ fresh: [JSONValue]) -> [JSONValue] {
        let freshIds = Set(fresh.map { parseOrder($0).orderId }.filter { !$0.isEmpty })
        var merged = fresh
        var seen = freshIds
        for item in Self.cachedOrderHistory() {
            let oid = parseOrder(item).orderId
            guard !oid.isEmpty, !seen.contains(oid) else { continue }
            seen.insert(oid)
            merged.append(item)
        }
        merged = Array(merged.prefix(200))
        if let data = try? JSONEncoder().encode(merged) {
            UserDefaults.standard.set(data, forKey: "orderHistoryCacheV1")
            UserDefaults.standard.set(1, forKey: "orderHistoryCacheVersion")
        }
        return merged
    }

    func menuImage(forCoupon name: String, desc: String = "") -> String {
        if name.contains("香芋派") || desc.contains("香芋派") { return "asset:TaroPie" }
        if name.contains("菠萝派") || desc.contains("菠萝派") { return "asset:PineapplePie" }
        if name.contains("红豆派") || desc.contains("红豆派")
            || (name.contains("红豆") && name.contains("派")) { return "asset:RedBeanPie" }
        var candidates: [(String, String)] = meals.filter { !$0.image.isEmpty }
            .map { ($0.name, normalizeImageURL($0.image)) }
        let nameCache = UserDefaults.standard.dictionary(forKey: "mealImageNameCache") as? [String: String] ?? [:]
        for (n, img) in nameCache where !img.isEmpty && !candidates.contains(where: { $0.0 == n }) {
            candidates.append((n, img))
        }
        for (n, img) in referenceMealImageCache().byName
        where !img.isEmpty && !candidates.contains(where: { $0.0 == n }) {
            candidates.append((n, img))
        }
        guard !candidates.isEmpty else { return "" }
        func clean(_ raw: String) -> String {
            var core = raw
            for (from, to) in [("无糖可口可乐", "可乐"), ("可口可乐", "可乐"), ("零度可乐", "可乐")] {
                core = core.replacingOccurrences(of: from, with: to)
            }
            for token in ["买一送一", "买一赠一", "第二件半价", "第二份半价", "半价",
                          "兑换券", "优惠券", "立减券", "到店券", "外卖券", "通用券",
                          "麦乐送", "到店", "堂食", "外卖", "自取", "立减", "满减",
                          "免费", "专享", "会员", "活动", "限时", "超大杯", "特大杯",
                          "大杯", "中杯", "小杯", "大份", "中份", "小份", "标准杯",
                          "券", "满", "减", "赠", "送", "享", "元", "折",
                          "大", "中", "小"] {
                core = core.replacingOccurrences(of: token, with: "")
            }
            return core.filter { !$0.isWhitespace && !$0.isNumber && !"()（）【】-·/¥￥.,，。:：;；!！?？".contains($0) }
        }
        let generic: Set<String> = ["汉堡", "套餐", "饮料", "小食", "甜品", "咖啡", "餐品", "食品"]
        func match(_ text: String) -> String {
            let target = clean(text)
            guard target.count >= 2, !generic.contains(target) else { return "" }
            let scored = candidates.compactMap { pair -> (Int, Int, String)? in
                let candidate = clean(pair.0)
                guard candidate.count >= 2, !generic.contains(candidate) else { return nil }
                if candidate == target { return (1000 + candidate.count, candidate.count, pair.1) }
                if target.contains(candidate) { return (500 + candidate.count, candidate.count, pair.1) }
                if candidate.contains(target) { return (target.count, candidate.count, pair.1) }
                return nil
            }
            return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.first?.2 ?? ""
        }
        let byName = match(name)
        return byName.isEmpty ? match(desc) : byName
    }

    func claimAllCoupons() async -> String {
        do {
            let r = try await client.callTool(token: token, name: "auto-bind-coupons", arguments: [:])
            let d = r.dict["data"] ?? r
            let msg = d.str(["message", "msg"]).isEmpty ? r.str(["message", "msg"]) : d.str(["message", "msg"])
            if case .bool(false) = r.dict["success"] ?? .null {
                return msg.isEmpty ? "领券失败" : "领券失败：\(msg)"
            }
            let count = Self.findField(d, keys: ["bindCount", "successCount", "count", "couponCount", "total"])
            if !count.isEmpty && count != "0" {
                return "领券完成，领到 \(count) 张"
            }
            if !msg.isEmpty && msg != "请求成功" { return msg }
            return "领券完成，可领的都领了"
        } catch {
            return "领券失败：\(error.localizedDescription)"
        }
    }

    func autoClaimCouponsIfEnabled() {
        guard !didAutoClaim else { return }
        let enabled = UserDefaults.standard.object(forKey: "autoClaimCoupons") as? Bool ?? true
        guard enabled, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        guard UserDefaults.standard.string(forKey: "lastAutoClaimDate") != today else { return }
        UserDefaults.standard.set(today, forKey: "lastAutoClaimDate")
        didAutoClaim = true
        Task {
            guard let r = try? await client.callTool(token: token, name: "auto-bind-coupons", arguments: [:]) else { return }
            if case .bool(false) = r.dict["success"] ?? .null { return }
            let d = r.dict["data"] ?? r
            let countText = Self.findField(d, keys: ["bindCount", "successCount", "couponCount", "count", "total"])
            let count = Int(countText) ?? 0
            let showTip = UserDefaults.standard.object(forKey: "autoClaimTip") as? Bool ?? true
            guard showTip else { return }
            if count > 0 {
                autoClaimText = "自动领券：领到 \(count) 张优惠券"
                return
            }
            let names = findArrays(d).flatMap { $0 }.map {
                $0.str(["couponName", "name", "title"])
            }.filter { !$0.isEmpty }
            let unique = Array(NSOrderedSet(array: names)) as? [String] ?? []
            if !unique.isEmpty {
                autoClaimText = "自动领券：领到 \(unique.count) 张优惠券（\(unique.prefix(3).joined(separator: "、"))）"
            }
        }
    }

    func loadPoints() {
        run {
            self.account = try await self.client.callTool(token: self.token, name: "query-my-account", arguments: [:])
        }
    }

    static func cloudOrderJSON(_ order: McdCloudOrder) -> JSONValue {
        .object([
            "orderId": .string(order.orderId),
            "storeName": .string(order.storeName),
            "storeCode": .string(order.storeCode),
            "beCode": .string(order.beCode),
            "beType": .number(Double(order.beType)),
            "orderType": .number(Double(order.orderType)),
            "categoryName": .string(order.categoryName),
            "orderStatus": .string(order.statusText),
            "createTime": .string(order.createTime),
            "realTotalAmount": .number(Double(order.amountYuanText) ?? 0),
            "_source": .string("cloud"),
            "orderProductList": .array(order.products.map { product in
                .object([
                    "productCode": .string(product.code),
                    "productName": .string(product.name),
                    "quantity": .number(Double(product.quantity)),
                    "price": .number(Double(product.priceYuanText) ?? 0),
                    "realSubtotal": .number(Double(product.priceYuanText) ?? 0),
                    "productImage": .string(product.imageURL),
                    "comboItemList": .array(product.comboNames.map {
                        .object(["name": .string($0)])
                    }),
                ])
            }),
        ])
    }

    /// MCP recent orders win field-for-field; cloud pages fill the history.
    /// Cloud summaries stay in memory only, never in the local cache.
    func mergeCloudOrders(fresh: [JSONValue]) -> [JSONValue] {
        var seen = Set<String>()
        var merged: [JSONValue] = []
        for item in fresh {
            let oid = parseOrder(item).orderId
            guard !oid.isEmpty, seen.insert(oid).inserted else { continue }
            merged.append(item)
        }
        for order in McdNativeWalletBridge.shared.cloudOrders where seen.insert(order.orderId).inserted {
            merged.append(Self.cloudOrderJSON(order))
        }
        for item in Self.cachedOrderHistory() {
            let oid = parseOrder(item).orderId
            guard !oid.isEmpty, seen.insert(oid).inserted else { continue }
            merged.append(item)
        }
        return merged.sorted { parseOrder($0).createTime > parseOrder($1).createTime }
    }

    func loadOrders() {
        run {
            var fresh: [JSONValue] = []
            if !self.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fresh = (try? await self.fetchRecentOrders()) ?? []
                if !fresh.isEmpty { _ = self.mergeOrderHistory(fresh) }
            }
            if LoginMode.enabled(LoginMode.ordersKey) {
                let wallet = McdNativeWalletBridge.shared
                await wallet.loadConfiguration()
                if wallet.configured {
                    await wallet.loadCloudOrders(reset: !wallet.cloudOrderLoaded)
                    if wallet.cloudOrderLoaded && LoginMode.enabled(LoginMode.ordersKey) {
                        self.orders = self.mergeCloudOrders(fresh: fresh)
                        return
                    }
                }
            }
            if !fresh.isEmpty {
                self.orders = self.mergeOrderHistory(fresh)
            }
            let missing = self.orders.flatMap { parseOrder($0).products }
                .filter { $0.image.isEmpty && !$0.code.isEmpty }
                .map { (code: $0.code, name: $0.name) }
            self.prefetchExactMealImages(missing)
        }
    }

    func loadMoreCloudOrders() {
        guard LoginMode.enabled(LoginMode.ordersKey) else { return }
        Task {
            let wallet = McdNativeWalletBridge.shared
            await wallet.loadCloudOrders(reset: false)
            if wallet.cloudOrderLoaded && LoginMode.enabled(LoginMode.ordersKey) {
                let fresh = self.orders.filter { $0.dict["_source"]?.text != "cloud" }
                self.orders = self.mergeCloudOrders(fresh: fresh)
            }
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

struct MealPeriodWarningToastView: View {
    let text: String
    let isFinal: Bool
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var jumped = false
    @State private var reddened = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isFinal ? "alarm.fill" : "clock.fill")
                .font(.system(size: isFinal ? 34 : 28, weight: .semibold))
                .foregroundStyle(isFinal && reddened ? Color.red : Color.orange)
                .scaleEffect(jumped ? 1.12 : 1)
                .rotationEffect(.degrees(jumped ? -6 : 6))
                .offset(y: jumped ? -6 : 0)
                .frame(width: 40, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(isFinal ? "仅剩 1 分钟" : "时段快结束了")
                    .font(.subheadline.bold())
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Design.card.opacity(0.97), in: RoundedRectangle(cornerRadius: Design.cardRadius))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
        .allowsHitTesting(false)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .onAppear {
            if isFinal {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                if reduceMotion {
                    reddened = true
                } else {
                    withAnimation(.easeInOut(duration: 2.4)) { reddened = true }
                    withAnimation(.easeInOut(duration: 0.32).repeatForever(autoreverses: true)) {
                        jumped = true
                    }
                }
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: isFinal ? 12_000_000_000 : 8_000_000_000)
            if !Task.isCancelled { dismiss() }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.scenePhase) var scenePhase
    @AppStorage("autoCheckUpdate") private var autoCheckUpdate = true
    @AppStorage("skippedUpdateVersion") private var skippedUpdateVersion = ""
    @AppStorage("defaultSigner") private var defaultSigner = ""
    @State private var didAutoCheckUpdate = false
    @State private var updateVersion = ""
    @State private var updateChangelog = ""
    @State private var updateIPA = ""
    @State private var showUpdatePrompt = false
    @State private var showUpdateSignerChoice = false
    @State private var updateShareURL: URL?

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @ViewBuilder
    private var padBottomTabBar: some View {
        if isPad {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 0) {
                    padTabButton(tab: 0, title: "点餐", systemImage: "bag")
                    padTabButton(tab: 1, title: "我的", systemImage: "person")
                }
                .frame(height: 56)
            }
            .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
        }
    }

    private func padTabButton(tab: Int, title: String, systemImage: String) -> some View {
        Button {
            store.noteTabTap(tab)
            store.selectedTab = tab
        } label: {
            VStack(spacing: 2) {
                Image(systemName: systemImage)
                    .font(.system(size: 22))
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(store.selectedTab == tab ? Design.brandRed : Color.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(store.selectedTab == tab ? .isSelected : [])
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.5"
    }
    func isNewer(_ latest: String, than current: String) -> Bool {
        let a = latest.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
    func checkUpdateOnLaunch() {
        guard autoCheckUpdate, !didAutoCheckUpdate,
              !store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        didAutoCheckUpdate = true
        Task {
            do {
                let url = URL(string: "https://raw.githubusercontent.com/Yanyuan324/MCD-SwiftUI-beta/main/version.json")!
                var req = URLRequest(url: url)
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, _) = try await URLSession.shared.data(for: req)
                let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let latest = obj?["version"] as? String ?? ""
                guard isNewer(latest, than: currentVersion), latest != skippedUpdateVersion else { return }
                updateVersion = latest
                updateChangelog = obj?["changelog"] as? String ?? ""
                updateIPA = obj?["ipa"] as? String ?? ""
                showUpdatePrompt = true
            } catch {}
        }
    }
    func downloadUpdate() {
        let signers: [(id: String, name: String, scheme: String)] = [
            ("lcsign", "LCsign", "loadcontroller"),
            ("altstore", "AltStore", "altstore"),
            ("sidestore", "SideStore", "sidestore")
        ]
        let installed = signers.filter { signer in
            URL(string: "\(signer.scheme)://").map { UIApplication.shared.canOpenURL($0) } ?? false
        }
        if let def = installed.first(where: { $0.id == defaultSigner }) {
            openUpdateSigner(def.id)
        } else if installed.count == 1 {
            openUpdateSigner(installed[0].id)
        } else if !installed.isEmpty {
            showUpdateSignerChoice = true
        } else {
            Task { await downloadUpdateAndShare() }
        }
    }
    func openUpdateSigner(_ id: String) {
        defaultSigner = id
        let enc = updateIPA.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? updateIPA
        let text: String
        switch id {
        case "lcsign": text = "loadcontroller://import?url=\(enc)&name=McDApp-unsigned.ipa"
        case "altstore": text = "altstore://install?url=\(enc)"
        default: text = "sidestore://install?url=\(enc)"
        }
        guard let url = URL(string: text) else { return }
        UIApplication.shared.open(url) { ok in
            if !ok { Task { await downloadUpdateAndShare() } }
        }
    }
    func downloadUpdateAndShare() async {
        guard let remote = URL(string: updateIPA) else { return }
        do {
            let (tmp, _) = try await URLSession.shared.download(from: remote)
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("McDApp-\(updateVersion).ipa")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            updateShareURL = dest
        } catch {}
    }
    var body: some View {
        TabView(selection: Binding(
            get: { store.selectedTab },
            set: { newValue in
                store.noteTabTap(newValue)
                store.selectedTab = newValue
            }
        )) {
            OrderView()
                .tabItem { Label("点餐", systemImage: "bag") }
                .tag(0)
                .toolbar(isPad ? .hidden : .visible, for: .tabBar)
            MineView()
                .id(store.mineResetToken)
                .tabItem { Label("我的", systemImage: "person") }
                .tag(1)
                .toolbar(isPad ? .hidden : .visible, for: .tabBar)
        }
        .toolbar(isPad ? .hidden : .visible, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            padBottomTabBar
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.refreshAfterPayReturnIfNeeded()
                store.checkMealPeriodOnActive()
            }
        }
        .onAppear {
            store.autoClaimCouponsIfEnabled(); checkUpdateOnLaunch()
            store.scheduleMealPeriodMonitoring()
        }
        .onChange(of: store.token) { _, _ in
            store.autoClaimCouponsIfEnabled(); checkUpdateOnLaunch()
            store.scheduleMealPeriodMonitoring()
        }
        .overlay(alignment: .bottomTrailing) {
            if let text = store.autoClaimText {
                Text(text)
                    .font(.caption.bold())
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(.trailing, 12)
                    .padding(.bottom, 76)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        withAnimation { store.autoClaimText = nil }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.autoClaimText)
        .fullScreenCover(isPresented: Binding(
            get: { store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            set: { _ in }
        )) {
            TokenSetupView()
                .environmentObject(store)
                .interactiveDismissDisabled(true)
        }
        .overlay {
            if store.busy && !(store.selectedTab == 0 && store.selectedStore == nil) {
                ProgressView().scaleEffect(1.4)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { store.errorText != nil && store.payRequest == nil },
            set: { if !$0 { store.errorText = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "")
        }
        .alert("外卖这边有点不一样", isPresented: Binding(
            get: { store.pendingDeliverySync != nil },
            set: { if !$0 { store.cancelPendingDeliverySync() } }
        )) {
            Button("就这样加入") { store.confirmPendingDeliverySync() }
            Button("不加入", role: .cancel) { store.cancelPendingDeliverySync() }
        } message: {
            Text((store.pendingDeliverySync?.issues ?? []).joined(separator: "\n"))
        }
        .confirmationDialog(
            store.pendingVirtualCouponChoice?.coupon.name ?? "选一个",
            isPresented: Binding(
                get: { store.pendingVirtualCouponChoice != nil },
                set: { if !$0 { store.cancelVirtualCouponChoice() } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = store.pendingVirtualCouponChoice {
                ForEach(pending.options) { option in
                    Button(option.name) { store.confirmVirtualCouponChoice(option) }
                }
            }
            Button("取消", role: .cancel) { store.cancelVirtualCouponChoice() }
        } message: {
            Text("选好口味后会用券真实算价；当前餐厅用不了会提示，并从可用券里去掉。")
        }
        .overlay(alignment: .bottomLeading) {
            if let text = store.mealPeriodFinalWarning {
                MealPeriodWarningToastView(text: text, isFinal: true) {
                    store.mealPeriodFinalWarning = nil
                }
                .id(text)
                .padding(.leading, 12)
                .padding(.bottom, 148)
                .allowsHitTesting(false)
            } else if let text = store.mealPeriodWarning {
                MealPeriodWarningToastView(text: text, isFinal: false) {
                    store.mealPeriodWarning = nil
                }
                .id(text)
                .padding(.leading, 12)
                .padding(.bottom, 148)
                .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: store.mealPeriodFinalWarning)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: store.mealPeriodWarning)
        .alert("付好了吗？", isPresented: $store.showPayReturnPrompt) {
            Button("去看订单") {
                store.selectedTab = 1
                store.loadOrders()
            }
            Button("还没付", role: .cancel) {}
        } message: {
            Text("已帮你刷新订单。没付的话在 15 分钟内去订单里继续付款，别重复下单。")
        }
        .alert("发现新版 \(updateVersion)", isPresented: $showUpdatePrompt) {
            Button("下载") { downloadUpdate() }
            Button("暂不更新", role: .cancel) { skippedUpdateVersion = updateVersion }
        } message: {
            Text(updateChangelog.isEmpty ? "有新版本可以更新" : updateChangelog)
        }
        .confirmationDialog("选个签名软件打开新版", isPresented: $showUpdateSignerChoice, titleVisibility: .visible) {
            if URL(string: "loadcontroller://").map({ UIApplication.shared.canOpenURL($0) }) ?? false {
                Button("LCsign") { openUpdateSigner("lcsign") }
            }
            if URL(string: "altstore://").map({ UIApplication.shared.canOpenURL($0) }) ?? false {
                Button("AltStore") { openUpdateSigner("altstore") }
            }
            if URL(string: "sidestore://").map({ UIApplication.shared.canOpenURL($0) }) ?? false {
                Button("SideStore") { openUpdateSigner("sidestore") }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: Binding(
            get: { updateShareURL.map { ShareItem(url: $0) } },
            set: { updateShareURL = $0?.url }
        ), onDismiss: {
            if let u = updateShareURL { try? FileManager.default.removeItem(at: u); updateShareURL = nil }
        }) { item in
            ShareSheet(url: item.url) { _ in }
        }
    }
}

struct TokenSetupView: View {
    @EnvironmentObject var store: AppStore
    @State private var draft = ""
    @State private var showToken = true
    @State private var validating = false
    @State private var errorText: String?
    @State private var showMcpLogin = false

    private var trimmed: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        if showToken {
                            TextField("粘贴你的 Token", text: $draft)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField("粘贴你的 Token", text: $draft)
                        }
                        Button {
                            showToken.toggle()
                        } label: {
                            Image(systemName: showToken ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    Button {
                        validating = true
                        errorText = nil
                        Task {
                            defer { validating = false }
                            do { try await store.validateAndSaveToken(trimmed) }
                            catch { errorText = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            if validating { ProgressView() }
                            Text(validating ? "验证中…" : "保存并开始使用")
                        }
                    }
                    .disabled(trimmed.isEmpty || validating)
                    if let errorText {
                        Text(errorText).font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("MCP Token")
                } footer: {
                    Text("首次使用先填 Token，填好才能正常使用。")
                }
                Section {
                    Button {
                        showMcpLogin = true
                    } label: {
                        Label("微信扫码登录获取 Token", systemImage: "qrcode.viewfinder")
                    }
                    Text("1. 点上面按钮，自动提取二维码跳微信登录")
                    Text("2. 微信里点同意登录，回来进控制台")
                    Text("3. 点激活申请，复制 Token")
                    Text("4. 粘贴到上面输入框")
                } header: {
                    Text("怎么获取 Token")
                } footer: {
                    Text("Token 代表你的会员身份，不要分享给任何人，只存在手机本地。")
                }
            }
            .navigationTitle("欢迎使用麦当当")
            .sheet(isPresented: $showMcpLogin) {
                McpLoginView()
            }
        }
    }
}

struct OrderView: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var locationManager = LocationManager()
    @State private var locating = false
    @State private var attempted = false
    @State private var showPicker = false

    func locate() {
        locating = true
        Task {
            defer { locating = false }
            if let loc = await locationManager.requestOnce() {
                _ = await store.searchNearby(location: loc, autoSelect: true)
            } else {
                store.errorText = locationManager.denied ? "定位权限没开，去系统设置里打开，或手动搜索餐厅" : "定位失败，手动搜索餐厅吧"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.selectedStore != nil {
                    MenuView(onSwitch: { showPicker = true })
                } else if store.token.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "key").font(.largeTitle).foregroundStyle(.orange)
                        Text("先去「我的」-「设置」填 MCP Token").font(.headline)
                        Button("去设置") { store.selectedTab = 1; store.showSettings = true }
                            .buttonStyle(.borderedProminent).tint(.orange)
                    }
                } else {
                    VStack(spacing: 16) {
                        if locating || !attempted {
                            ProgressView().scaleEffect(1.4)
                            Text("正在定位最近的餐厅…").foregroundStyle(.secondary)
                                .padding(.top, 8)
                        } else {
                            Image(systemName: "location.slash").font(.largeTitle).foregroundStyle(.orange)
                            Text("没定位到餐厅").font(.headline)
                            Button("重新获取定位") { locate() }
                                .buttonStyle(.borderedProminent).tint(.orange)
                                .disabled(locating)
                            NavigationLink {
                                SearchStoresView()
                            } label: {
                                Label("手动搜索餐厅", systemImage: "magnifyingglass")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
                }
            }
            .toolbar {
                NavigationLink {
                    if store.selectedStore != nil {
                        SearchMealsView()
                    } else {
                        SearchStoresView()
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel(store.selectedStore != nil ? "搜索菜品" : "搜索餐厅")
            }
            .sheet(isPresented: $showPicker) {
                StorePickerView(locationManager: locationManager)
            }
            .task(id: store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                guard !attempted, store.selectedStore == nil,
                      !store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                attempted = true
                locate()
            }
        }
    }
}

struct StorePickerView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var locationManager: LocationManager
    @State private var locating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        locating = true
                        Task {
                            defer { locating = false }
                            if let loc = await locationManager.requestOnce() {
                                if await store.searchNearby(location: loc, autoSelect: true) {
                                    dismiss()
                                }
                            } else {
                                store.errorText = "定位失败，手动搜索餐厅吧"
                            }
                        }
                    } label: {
                        Label(locating ? "定位中…" : "获取定位，选最近餐厅", systemImage: "location")
                    }
                    .disabled(locating)
                    NavigationLink {
                        SearchStoresView()
                    } label: {
                        Label("搜索餐厅", systemImage: "magnifyingglass")
                    }
                }
                if !store.stores.isEmpty {
                    Section("附近餐厅") {
                        ForEach(store.stores.sorted { ($0.isFavorite ? 0 : 1) < ($1.isFavorite ? 0 : 1) }) { s in
                            Button {
                                store.notePickupStoreChanged(to: s.storeCode)
                                store.selectedStore = s
                                store.cartItems = []
                                store.loadMenu()
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading) {
                                        HStack(spacing: 4) {
                                            Text(s.name).foregroundStyle(.primary)
                                            if s.isFavorite {
                                                Image(systemName: "star.fill")
                                                    .font(.caption).foregroundStyle(.orange)
                                            }
                                        }
                                        if !s.address.isEmpty {
                                            Text(s.address).font(.caption).foregroundStyle(.secondary)
                                        }
                                        if !s.distanceText.isEmpty {
                                            Text(s.distanceText).font(.caption).foregroundStyle(.orange)
                                        }
                                        if !s.businessStatusText.isEmpty {
                                            Text(s.businessStatusText).font(.caption.bold())
                                                .foregroundStyle(s.isOpen ? .green : .red)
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
            .navigationTitle("切换餐厅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("关闭") { dismiss() }
            }
            .onChange(of: store.selectedStore?.id) { _, _ in dismiss() }
        }
    }
}

struct SearchStoresView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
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
                    ForEach(store.stores.sorted { ($0.isFavorite ? 0 : 1) < ($1.isFavorite ? 0 : 1) }) { s in
                        Button {
                            store.notePickupStoreChanged(to: s.storeCode)
                            store.selectedStore = s
                            store.cartItems = []
                            store.loadMenu()
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading) {
                                    HStack(spacing: 4) {
                                        Text(s.name).foregroundStyle(.primary)
                                        if s.isFavorite {
                                            Image(systemName: "star.fill")
                                                .font(.caption).foregroundStyle(.orange)
                                        }
                                    }
                                    if !s.address.isEmpty {
                                        Text(s.address).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if !s.distanceText.isEmpty {
                                        Text(s.distanceText).font(.caption).foregroundStyle(.orange)
                                    }
                                    if !s.businessStatusText.isEmpty {
                                        Text(s.businessStatusText).font(.caption.bold())
                                            .foregroundStyle(s.isOpen ? .green : .red)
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

struct SearchMealsView: View {
    @EnvironmentObject var store: AppStore
    @State private var keyword = ""
    @State private var debouncedKeyword = ""
    @State private var detailMeal: Meal?
    @State private var detailRounds: [JSONValue]?

    private var uniqueMeals: [Meal] {
        var seen = Set<String>()
        var out: [Meal] = []
        for meal in store.meals where seen.insert(meal.code).inserted {
            out.append(meal)
        }
        return out
    }

    private func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var index = haystack.startIndex
        for ch in needle {
            var found = false
            while index < haystack.endIndex {
                let current = haystack[index]
                index = haystack.index(after: index)
                if current == ch { found = true; break }
            }
            if !found { return false }
        }
        return true
    }

    private func score(_ meal: Meal, query: String, tokens: [String]) -> Int? {
        let name = normalized(meal.name)
        let category = normalized(meal.category)
        let tags = normalized(meal.tags.joined())
        let all = name + category + tags
        for token in tokens {
            if !all.contains(token) && !isSubsequence(token, in: name) {
                return nil
            }
        }
        var value = 0
        if name == query { value += 200 }
        if name.hasPrefix(query) { value += 120 }
        if name.contains(query) { value += 100 }
        if category.contains(query) { value += 40 }
        if tags.contains(query) { value += 30 }
        for token in tokens {
            if name.contains(token) { value += 25 }
            else if isSubsequence(token, in: name) { value += 10 }
            if category.contains(token) { value += 8 }
            if tags.contains(token) { value += 6 }
        }
        value -= min(name.count, 30)
        return value
    }

    private var results: [Meal] {
        let rawTokens = debouncedKeyword.split(whereSeparator: { $0.isWhitespace }).map { normalized(String($0)) }.filter { !$0.isEmpty }
        let query = normalized(debouncedKeyword)
        guard !query.isEmpty else { return [] }
        let tokens = rawTokens.isEmpty ? [query] : rawTokens
        return uniqueMeals
            .compactMap { meal in score(meal, query: query, tokens: tokens).map { (meal, $0) } }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }

    private func tapPlus(_ meal: Meal) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if meal.price == nil {
            store.errorText = "「\(meal.name)」没拿到价格，刷新菜单再试"
            return
        }
        if store.mealSpecCache[meal.code] == true {
            detailRounds = store.mealRoundsCache[meal.code]
            detailMeal = meal
            return
        }
        if store.mealSpecCache[meal.code] == false {
            store.setPlainQuantity(meal, min(20, store.plainQuantity(meal) + 1))
            return
        }
        guard !store.checkingSpecCodes.contains(meal.code) else { return }
        Task {
            do {
                let rounds = try await store.fetchMealRounds(meal)
                if rounds.isEmpty && store.mealModificationCache[meal.code] == nil {
                    store.setPlainQuantity(meal, min(20, store.plainQuantity(meal) + 1))
                } else {
                    detailRounds = rounds
                    detailMeal = meal
                }
            } catch {
                store.errorText = "规格加载失败：\(error.localizedDescription)"
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if store.meals.isEmpty {
                    Text("菜单还没加载，先回菜单页等一下")
                        .foregroundStyle(.secondary)
                        .padding(.top, 40)
                } else if debouncedKeyword.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("搜菜品，支持模糊搜索", systemImage: "magnifyingglass",
                                           description: Text("比如输入「麦辣 鸡腿」「薯条」「可乐」，不用打全名"))
                        .padding(.top, 40)
                } else if results.isEmpty {
                    ContentUnavailableView("没找到「\(debouncedKeyword)」", systemImage: "magnifyingglass",
                                           description: Text("换个关键词试试，或看看是不是不在当前时段菜单里"))
                        .padding(.top, 40)
                } else {
                    Text("找到 \(results.count) 个菜品")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(results) { meal in
                        HStack(alignment: .top, spacing: 12) {
                            ProductImageView(image: meal.image, size: 84)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(meal.name)
                                    .font(.headline).foregroundStyle(.primary)
                                    .lineLimit(1).truncationMode(.tail)
                                    .minimumScaleFactor(0.8).allowsTightening(true)
                                Text(meal.category)
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                HStack(alignment: .bottom, spacing: 6) {
                                    if let price = meal.price {
                                        Text(formatPrice(price))
                                            .font(.system(size: 20, weight: .bold)).foregroundStyle(.primary)
                                            .monospacedDigit()
                                            .lineLimit(1).minimumScaleFactor(0.75).allowsTightening(true)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .layoutPriority(2)
                                    } else {
                                        Text("价格待确认")
                                            .font(.subheadline.bold()).foregroundStyle(.orange)
                                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                            .layoutPriority(2)
                                    }
                                    Spacer(minLength: 4)
                                    if store.plainQuantity(meal) > 0 {
                                        HStack(spacing: 10) {
                                            Button {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                store.setPlainQuantity(meal, max(0, store.plainQuantity(meal) - 1))
                                            } label: {
                                                Image(systemName: "minus.circle").font(.title3)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                            Text("\(store.plainQuantity(meal))")
                                                .frame(minWidth: 18, minHeight: 22)
                                            Button { tapPlus(meal) } label: {
                                                Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(.orange)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                        }
                                        .fixedSize()
                                    } else {
                                        Button { tapPlus(meal) } label: {
                                            if store.checkingSpecCodes.contains(meal.code) {
                                                ProgressView()
                                                    .frame(width: 68, height: 30)
                                            } else {
                                                Text(store.mealSpecCache[meal.code] == false ? "加入" : "选规格")
                                                    .font(.subheadline).fontWeight(.medium)
                                                    .lineLimit(1).minimumScaleFactor(0.9)
                                                    .fixedSize(horizontal: true, vertical: false)
                                                    .foregroundStyle(.black)
                                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                                    .frame(width: 68, height: 30)
                                            }
                                        }
                                        .background(Design.brandYellow)
                                        .clipShape(Capsule())
                                        .buttonStyle(PressScaleButtonStyle())
                                        .disabled(store.checkingSpecCodes.contains(meal.code))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .layoutPriority(2)
                                    }
                                }
                            }
                            .frame(minHeight: 84)
                        }
                        .padding(12)
                        .background(Design.card)
                        .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
                        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            detailRounds = store.mealRoundsCache[meal.code]
                            detailMeal = meal
                        }
                    }
                }
            }
            .padding(12)
        }
        .background(Design.pageBackground)
        .navigationTitle("搜索菜品")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜菜品，如：麦辣鸡腿")
        .task(id: keyword) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { debouncedKeyword = keyword }
        }
        .sheet(item: $detailMeal) { meal in MealDetailView(meal: meal, initialRounds: detailRounds) }
    }
}

// 门店可用券左下角浮窗：只占左下角一块，不挡菜单其他地方点击
struct StoreCouponFloatingView: View {
    var width: CGFloat = 302
    @EnvironmentObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var totalCount: Int { store.storeCoupons.reduce(0) { $0 + $1.count } }
    var featured: StoreCoupon? {
        store.storeCoupons.first(where: {
            !$0.isOrderCoupon
                && (store.mealForCoupon($0.asMyCoupon) != nil || store.isChoiceCoupon($0.asMyCoupon))
        })
            ?? store.storeCoupons.first(where: { !$0.isOrderCoupon })
            ?? store.storeCoupons.first
    }

    func image(for coupon: StoreCoupon) -> String {
        if !coupon.image.isEmpty { return coupon.image }
        if let meal = store.mealForCoupon(coupon.asMyCoupon), !meal.image.isEmpty {
            return meal.image
        }
        return store.couponPreviewImage(productCodes: coupon.productCodes,
                                        productNames: coupon.productNames,
                                        name: coupon.title,
                                        desc: coupon.productNames.joined(separator: "、"))
    }

    @ViewBuilder
    func addButton(_ coupon: StoreCoupon) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await store.useStoreCoupon(coupon) }
        } label: {
            Image(systemName: "plus")
                .font(.headline.bold())
                .foregroundStyle(.black)
                .frame(width: 34, height: 34)
                .background(Design.brandYellow, in: Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(coupon.isOrderCoupon ? "使用券：\(coupon.title)" : "加购物车：\(coupon.title)")
    }

    @ViewBuilder
    func couponLine(_ coupon: StoreCoupon, compact: Bool) -> some View {
        HStack(spacing: 10) {
            ProductImageView(image: image(for: coupon), size: compact ? 44 : 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(coupon.title)
                    .font(compact ? .subheadline.bold() : .headline)
                    .foregroundStyle(.primary)
                    .lineLimit(compact ? 1 : 2)
                HStack(spacing: 6) {
                    if !coupon.discountText.isEmpty {
                        Text(coupon.discountText)
                            .font(.subheadline.bold())
                            .foregroundStyle(.red)
                    }
                    if !coupon.isOrderCoupon, let price = store.mealForCoupon(coupon.asMyCoupon)?.price {
                        Text(formatPrice(price))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .strikethrough()
                    }
                    if coupon.count > 1 {
                        Text("共\(coupon.count)张")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }
                    if coupon.discountText.isEmpty && !coupon.expireText.isEmpty {
                        Text("至\(coupon.expireText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 2)
            addButton(coupon)
        }
    }

    var body: some View {
        if let featured {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("\(totalCount)张券可用")
                        .font(.headline.bold())
                        .foregroundStyle(.black)
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            expanded.toggle()
                        }
                    } label: {
                        Text(expanded ? "收起" : "更多")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .overlay(Capsule().stroke(Color.black.opacity(0.55)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "收起可用券" : "查看全部可用券")
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)

                if expanded {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(store.storeCoupons) { coupon in
                                couponLine(coupon, compact: true)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                if coupon.id != store.storeCoupons.last?.id {
                                    Divider().padding(.leading, 64)
                                }
                            }
                        }
                    }
                    .frame(height: CGFloat(min(store.storeCoupons.count, 4)) * 62)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                } else {
                    couponLine(featured, compact: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .background(Color(.systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
            }
            .frame(width: width)
            .background(Design.brandYellow)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .bottomLeading) {
                // 官方浮窗同款小尾巴，指向左下角购物车
                Rectangle()
                    .fill(Design.brandYellow)
                    .frame(width: 14, height: 14)
                    .rotationEffect(.degrees(45))
                    .offset(x: 28, y: 6)
            }
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .transition(.move(edge: .leading).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }
}

// 菜单右侧连续滚动时，用餐品卡片在列表里的位置反推当前分类，同步左侧高亮
struct MenuCardPosition: Equatable {
    let category: String
    let minY: CGFloat
    let maxY: CGFloat
}

struct MenuCardPositionKey: PreferenceKey {
    static var defaultValue: [MenuCardPosition] = []
    static func reduce(value: inout [MenuCardPosition], nextValue: () -> [MenuCardPosition]) {
        value.append(contentsOf: nextValue())
    }
}

struct MenuView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var onSwitch: (() -> Void)? = nil
    @State private var selectedCategory: String?
    // 点左侧分类定位右侧时记下目标，定位途中不让滑动反推的高亮来回跳
    @State private var programmaticTarget: String?
    @State private var programmaticToken = UUID()
    @State private var showCart = false
    @State private var detailMeal: Meal?
    @State private var detailRounds: [JSONValue]?
    @State private var showAddress = false
    @State private var showReservation = false
    @State private var showSelected = false
    @State private var editingItem: CartItem?
    @State private var pricePulse = false
    @Namespace private var categoryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func tapPlus(_ meal: Meal) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if meal.price == nil {
            store.errorText = "「\(meal.name)」没拿到价格，刷新菜单再试"
            return
        }
        if store.mealSpecCache[meal.code] == true {
            detailRounds = store.mealRoundsCache[meal.code]
            detailMeal = meal
            return
        }
        if store.mealSpecCache[meal.code] == false {
            store.setPlainQuantity(meal, min(20, store.plainQuantity(meal) + 1))
            return
        }
        guard !store.checkingSpecCodes.contains(meal.code) else { return }
        Task {
            do {
                let rounds = try await store.fetchMealRounds(meal)
                if rounds.isEmpty && store.mealModificationCache[meal.code] == nil {
                    store.setPlainQuantity(meal, min(20, store.plainQuantity(meal) + 1))
                } else {
                    detailRounds = rounds
                    detailMeal = meal
                }
            } catch {
                store.errorText = "规格加载失败：\(error.localizedDescription)"
            }
        }
    }

    var categories: [String] {
        var seen: [String] = []
        for m in store.meals where !seen.contains(m.category) { seen.append(m.category) }
        return seen
    }
    var currentCategory: String { selectedCategory ?? categories.first ?? "" }

    // 换餐厅、切堂食/外卖、换预约或跨时段后菜单是另一份，右侧回到顶部、左侧回到第一个分类
    var menuScrollKey: String {
        [store.selectedStore?.storeCode ?? "",
         store.isDelivery ? "delivery" : "pickup",
         store.reservationDate.map { String($0.timeIntervalSince1970) } ?? "",
         store.reservationDate == nil ? (store.currentMealPeriod?.name ?? "") : ""]
            .joined(separator: "|")
    }

    func jumpToCategory(_ cat: String, proxy: ScrollViewProxy) {
        let token = UUID()
        programmaticToken = token
        programmaticTarget = cat
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            selectedCategory = cat
            proxy.scrollTo("menu-\(cat)", anchor: .top)
        }
        // 目标分类太短滑不到顶时反推不到它，超时解除锁定，之后手动滑动照常同步
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if programmaticToken == token { programmaticTarget = nil }
        }
    }

    var body: some View {
        GeometryReader { geo in
        let compact = geo.size.width < 390
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(store.selectedStore?.name ?? "未选餐厅")
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Button { if let onSwitch { onSwitch() } else { dismiss() } } label: {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                        .accessibilityLabel("切换餐厅")
                    }
                    HStack(spacing: 8) {
                        if let d = store.selectedStore?.distanceText, !d.isEmpty {
                            Text(d).font(.caption).foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                        if let status = store.selectedStore?.businessStatusText, !status.isEmpty {
                            Text(status).font(.caption.bold())
                                .foregroundStyle(store.selectedStore?.isOpen == false ? .red : .green)
                                .lineLimit(1)
                        }
                        if let reservation = store.reservationDate {
                            let window = store.reservationWindows().first {
                                $0.start <= reservation && reservation <= $0.end
                            }
                            Label("\(window?.periodName ?? "预约") · \(AppStore.reservationDisplayText(reservation))",
                                  systemImage: MealPeriod(name: window?.periodName ?? "",
                                                          start: reservation, end: reservation).icon)
                                .font(.caption.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Design.brandYellow, in: Capsule())
                                .lineLimit(1)
                        } else if let period = store.currentMealPeriod {
                            Label("\(period.name) · 至\(period.endText)", systemImage: period.icon)
                                .font(.caption.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Design.brandYellow, in: Capsule())
                                .lineLimit(1)
                                .accessibilityLabel("当前时段 \(period.name)，到 \(period.endText)")
                        } else if let next = store.nextMealPeriod {
                            Label("\(next.name) \(next.start.formatted(date: .omitted, time: .shortened))开始",
                                  systemImage: next.icon)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color.gray.opacity(0.12), in: Capsule())
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                if store.selectedStore?.reservation == true || !store.reservationWindows().isEmpty {
                    ReservationTagView(text: store.reservationDate == nil
                                       ? "预约" : store.reservationText) {
                        showReservation = true
                    }
                    .layoutPriority(1)
                }
            }
            .padding(.horizontal)
            .padding(.top, 2)
            .padding(.bottom, 8)
            Picker("就餐方式", selection: Binding(
                get: { store.isDelivery },
                set: { delivery in
                    if delivery {
                        Task {
                            if !(await store.autoSelectDeliveryAddress()) {
                                showAddress = true
                            }
                        }
                    } else if store.isDelivery {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                            store.switchToPickup()
                        }
                    }
                }
            )) {
                Text("堂食").tag(false)
                Text("外卖").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)
            if store.isDelivery {
                Button { store.matchedDeliveryAddressIDs = nil; showAddress = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "mappin.and.ellipse").foregroundStyle(.orange)
                        Text(store.selectedAddress?.detailOnly ?? "选配送地址")
                            .font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                        Spacer()
                        Text("改地址").font(.caption).foregroundStyle(.orange)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            if let supplement = store.cloudMenuSupplementText {
                HStack(spacing: 8) {
                    Image(systemName: "person.badge.key").foregroundStyle(.orange)
                    Text(supplement).font(.caption).lineLimit(2)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10))
            }
            if let selected = store.selectedStore, !selected.isOpen, store.reservationDate == nil {
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.red)
                    Text("这家餐厅暂不营业\(selected.businessHoursText.isEmpty ? "" : "，营业时间 \(selected.businessHoursText)")。可以先看菜单，预约或换一家再下单。")
                        .font(.caption).lineLimit(2)
                    Spacer(minLength: 4)
                    if selected.reservation || !store.reservationWindows().isEmpty {
                        Button("去预约") { showReservation = true }
                            .font(.caption.bold())
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.10))
            }
            if let menuError = store.menuLoadError {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                    Text(menuError).font(.caption).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("重试") { store.loadMenu() }
                        .font(.caption.bold())
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }
        ScrollViewReader { menuProxy in
        HStack(spacing: 0) {
            ScrollViewReader { categoryProxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(categories, id: \.self) { cat in
                        Button {
                            jumpToCategory(cat, proxy: menuProxy)
                        } label: {
                            VStack(spacing: 6) {
                                if let img = store.categoryImages[cat], !img.isEmpty {
                                    ProductImageView(image: img, size: 48)
                                }
                                Text(cat)
                                    .font(.caption)
                                    .fontWeight(cat == currentCategory ? .bold : .regular)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 4)
                            .background(cat == currentCategory ? Design.card : Color.gray.opacity(0.08))
                            .overlay(alignment: .leading) {
                                if cat == currentCategory {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Color.red)
                                        .frame(width: 3)
                                        .matchedGeometryEffect(id: "categoryIndicator", in: categoryNamespace)
                                }
                            }
                            .foregroundStyle(cat == currentCategory ? .red : .primary)
                        }
                        .id("cat-\(cat)")
                    }
                }
            }
            .onChange(of: currentCategory) { _, cat in
                guard !cat.isEmpty else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    categoryProxy.scrollTo("cat-\(cat)", anchor: .center)
                }
            }
            }
            .frame(width: compact ? 72 : 84)
            .background(Color.gray.opacity(0.08))

            ScrollView {
                LazyVStack(spacing: 12) {
                    // 右侧默认展示该店全部商品、分类连续排下去，左侧只做快速定位
                    ForEach(categories, id: \.self) { cat in
                    Section {
                    ForEach(store.meals.filter { $0.category == cat }) { meal in
                        HStack(alignment: .top, spacing: 12) {
                            ProductImageView(image: meal.image, size: compact ? 84 : 108)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(meal.name)
                                    .font(.headline).foregroundStyle(.primary)
                                    .lineLimit(1).truncationMode(.tail)
                                    .minimumScaleFactor(0.8).allowsTightening(true)
                                if !meal.tags.isEmpty {
                                    HStack(spacing: 6) {
                                        ForEach(meal.tags, id: \.self) { tag in
                                            Text(tag)
                                                .font(.caption2).lineLimit(1)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.5)))
                                        }
                                    }
                                }
                                Spacer(minLength: 4)
                                HStack(alignment: .bottom, spacing: 6) {
                                    if let price = meal.price {
                                        Text(formatPrice(price))
                                            .font(.system(size: 20, weight: .bold)).foregroundStyle(.primary)
                                            .monospacedDigit()
                                            .lineLimit(1).minimumScaleFactor(0.75).allowsTightening(true)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .layoutPriority(2)
                                    } else {
                                        Text("价格待确认")
                                            .font(.subheadline.bold()).foregroundStyle(.orange)
                                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                            .layoutPriority(2)
                                    }
                                    Spacer(minLength: 4)
                                    if store.plainQuantity(meal) > 0 {
                                        HStack(spacing: 10) {
                                            Button {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                store.setPlainQuantity(meal, max(0, store.plainQuantity(meal) - 1))
                                            } label: {
                                                Image(systemName: "minus.circle").font(.title3)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                            Text("\(store.plainQuantity(meal))")
                                                .frame(minWidth: 18, minHeight: 22)
                                                .contentTransition(.numericText())
                                                .animation(.spring(response: 0.25, dampingFraction: 0.5), value: store.plainQuantity(meal))
                                            Button { tapPlus(meal) } label: {
                                                Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(.orange)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                        }
                                        .fixedSize()
                                    } else {
                                        Button { tapPlus(meal) } label: {
                                            if store.checkingSpecCodes.contains(meal.code) {
                                                ProgressView()
                                                    .frame(width: 68, height: 30)
                                            } else {
                                                Text(store.mealSpecCache[meal.code] == false ? "加入" : "选规格")
                                                    .font(.subheadline).fontWeight(.medium)
                                                    .lineLimit(1).minimumScaleFactor(0.9)
                                                    .fixedSize(horizontal: true, vertical: false)
                                                    .foregroundStyle(.black)
                                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                                    .frame(width: 68, height: 30)
                                            }
                                        }
                                        .background(Design.brandYellow)
                                        .clipShape(Capsule())
                                        .buttonStyle(PressScaleButtonStyle())
                                        .disabled(store.checkingSpecCodes.contains(meal.code))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .layoutPriority(2)
                                    }
                                }
                            }
                            .frame(minHeight: compact ? 84 : 108)
                        }
                        .padding(12)
                        .background(Design.card)
                        .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
                        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            detailRounds = store.mealRoundsCache[meal.code]
                            detailMeal = meal
                        }
                        .background {
                            GeometryReader { cardGeo in
                                let frame = cardGeo.frame(in: .named("menuList"))
                                Color.clear.preference(
                                    key: MenuCardPositionKey.self,
                                    value: [MenuCardPosition(category: meal.category,
                                                             minY: frame.minY, maxY: frame.maxY)])
                            }
                        }
                    }
                    } header: {
                        Text(cat.replacingOccurrences(of: "\n", with: " "))
                            .font(.subheadline.bold()).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8).allowsTightening(true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, cat == categories.first ? 0 : 10)
                            .id("menu-\(cat)")
                    }
                    }
                }
                .padding(12)
            }
            .coordinateSpace(name: "menuList")
            .onPreferenceChange(MenuCardPositionKey.self) { positions in
                // 第一个还没滑出顶部的餐品属于哪个分类，左侧就高亮哪个
                let firstVisible = positions
                    .filter { $0.maxY > 8 }
                    .sorted { $0.minY < $1.minY }
                    .first
                guard let cat = firstVisible?.category else { return }
                if let target = programmaticTarget {
                    if cat == target { programmaticTarget = nil }
                    return
                }
                if cat != currentCategory {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        selectedCategory = cat
                    }
                }
            }
            .simultaneousGesture(DragGesture().onChanged { _ in
                // 用户自己滑动就解除定位锁定，高亮立刻跟手
                if programmaticTarget != nil { programmaticTarget = nil }
            })
            .onChange(of: menuScrollKey) { _, _ in
                selectedCategory = nil
                programmaticTarget = nil
                if let first = categories.first {
                    menuProxy.scrollTo("menu-\(first)", anchor: .top)
                }
            }
            .background(Design.pageBackground)
        }
        }
        }
        .navigationTitle("菜单")
        .navigationBarBackButtonHidden(true)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if showSelected {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture { showSelected = false }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !store.storeCoupons.isEmpty && !showSelected && !showCart {
                StoreCouponFloatingView(width: min(302, geo.size.width - 24))
                    .padding(.leading, 12)
                    .padding(.bottom, 18)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: store.storeCoupons.isEmpty)
        .task(id: store.storeCouponsKey ?? "") {
            store.loadStoreCoupons()
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if showSelected {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("已选餐品").font(.headline)
                                Text("\(store.isDelivery ? "外卖" : "堂食") · \(store.selectedStore?.name ?? "")\(store.reservationDate == nil ? "" : " · 预约 \(store.reservationText)")")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button {
                                store.cartItems = []
                                showSelected = false
                            } label: {
                                Label("清空", systemImage: "trash")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(store.cartItems) { item in
                                    HStack(alignment: .top, spacing: 10) {
                                        ProductImageView(image: item.meal.image, size: 52)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.meal.name).font(.subheadline).lineLimit(1)
                                            if !item.specText.isEmpty {
                                                Text(item.specText).font(.caption)
                                                    .foregroundStyle(.secondary).lineLimit(2)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            if !item.boundCoupons.isEmpty {
                                                Text("已用券：\(item.couponNamesText)")
                                                    .font(.caption.bold()).foregroundStyle(.orange)
                                                    .lineLimit(1)
                                            }
                                            HStack(spacing: 8) {
                                                Text(item.meal.price == nil ? "价格待确认"
                                                     : formatPrice((item.meal.price ?? 0) + item.extraPrice))
                                                    .font(.subheadline).foregroundStyle(.orange)
                                                    .monospacedDigit()
                                                Button { editingItem = item } label: {
                                                    Text("改规格")
                                                        .font(.caption).foregroundStyle(.black)
                                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                                        .background(Design.brandYellow)
                                                        .clipShape(Capsule())
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        HStack(spacing: 8) {
                                            Button {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                store.setCartQuantity(itemID: item.id,
                                                                      quantity: item.quantity - 1)
                                                if store.cartItems.isEmpty { showSelected = false }
                                            } label: {
                                                Image(systemName: "minus.circle").font(.title3)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                            Text("\(item.quantity)")
                                                .frame(minWidth: 18, minHeight: 22)
                                            Button {
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                store.setCartQuantity(itemID: item.id,
                                                                      quantity: item.quantity + 1)
                                            } label: {
                                                Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(.orange)
                                                    .frame(width: 22, height: 22)
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                        }
                                        .fixedSize()
                                        .padding(.top, 20)
                                    }
                                    .padding(.horizontal)
                                    .padding(.top, 6)
                                    .padding(.bottom, 8)
                                    .frame(height: 94)
                                    Divider().padding(.leading, 78)
                                }
                                if store.cartItems.isEmpty {
                                    Text("还没选餐品").foregroundStyle(.secondary)
                                        .padding(.vertical, 24)
                                }
                            }
                        }
                        .frame(height: CGFloat(min(max(store.cartItems.count, 1), 3)) * 95)
                        .scrollDisabled(store.cartItems.count <= 3)
                    }
                    .background(Design.card)
                    .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
                    .shadow(radius: 8)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                HStack {
                    Button {
                        withAnimation { showSelected.toggle() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "cart.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(store.cartHasMissingPrice ? "价格待确认" : formatPrice(store.cartTotal))
                                        .font(.headline)
                                        .foregroundStyle(pricePulse ? (store.priceChangeUp ? .red : .green) : .orange)
                                        .monospacedDigit()
                                        .contentTransition(.numericText())
                                        .scaleEffect(pricePulse && !reduceMotion ? 1.18 : 1, anchor: .leading)
                                    if let badge = store.priceChangeBadge {
                                        Text(badge)
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(store.priceChangeUp ? Color.red : Color.green, in: Capsule())
                                            .transition(.move(edge: .bottom).combined(with: .opacity))
                                    }
                                }
                                Text(store.freshCartQuote.map { quote in
                                    quote.discount > 0
                                        ? "已选 \(store.cartCount) 件 · 已优惠 \(formatPrice(quote.discount))"
                                        : "已选 \(store.cartCount) 件"
                                } ?? (store.cartQuoteLoading && store.cartCount > 0
                                      ? "已选 \(store.cartCount) 件 · 算价中…"
                                      : "已选 \(store.cartCount) 件"))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                            }
                            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.55),
                                       value: store.cartTotal)
                            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.55),
                                       value: pricePulse)
                            Image(systemName: showSelected ? "chevron.down" : "chevron.up")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(store.cartCount == 0)
                    Spacer()
                    Button("去结算") { showSelected = false; showCart = true }
                        .buttonStyle(.borderedProminent)
                        .tint(Design.brandYellow)
                        .foregroundStyle(.black)
                        .disabled(store.cartCount == 0 || store.cartHasMissingPrice || store.menuLoadError != nil || (store.selectedStore?.isOpen == false && store.reservationDate == nil))
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .sheet(isPresented: $showCart) { CartView() }
        .sheet(item: $detailMeal) { meal in MealDetailView(meal: meal, initialRounds: detailRounds) }
        .sheet(item: $editingItem) { item in
            MealDetailView(meal: store.meals.first(where: { $0.code == item.meal.code }) ?? item.meal,
                           initialRounds: store.mealRoundsCache[item.meal.code],
                           editingItem: item)
        }
        .sheet(isPresented: $showAddress) { DeliveryAddressView() }
        .sheet(isPresented: $showReservation) { ReservationView() }
        .task(id: store.priceChangeToken) {
            guard store.priceChangeToken > 0 else { return }
            withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.5)) {
                pricePulse = true
            }
            try? await Task.sleep(nanoseconds: 900_000_000)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { pricePulse = false }
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled {
                withAnimation { store.priceChangeBadge = nil }
            }
        }
        }
    }
}


enum ModificationSupport {
    static func modification(in obj: JSONValue) -> JSONValue? {
        for key in ["modification", "modify", "customization", "customisation", "customize", "modifications"] {
            if let mod = obj.dict[key], !groups(mod).isEmpty { return mod }
        }
        return nil
    }
    static func groups(_ mod: JSONValue) -> [JSONValue] {
        let list = mod.dict["items"]?.list ?? mod.dict["groups"]?.list ?? mod.dict["options"]?.list
            ?? mod.dict["list"]?.list ?? mod.list
        return list.filter { !values($0).isEmpty }
    }
    static func values(_ group: JSONValue) -> [JSONValue] {
        group.dict["values"]?.list ?? group.dict["options"]?.list ?? group.dict["choices"]?.list
            ?? group.dict["list"]?.list ?? group.dict["items"]?.list ?? []
    }
    static func groupName(_ group: JSONValue) -> String {
        let n = group.str(["name", "title", "groupName", "label"])
        return n.isEmpty ? "特制" : n
    }
    static func valueName(_ v: JSONValue) -> String {
        let n = v.str(["name", "title", "label", "valueName"])
        return n.isEmpty ? v.str(["code"]) : n
    }
    static func valueID(_ v: JSONValue) -> String {
        [v.str(["code", "valueCode", "id"]), v.str(["selectedKey", "key", "valueKey"]), valueName(v)].joined(separator: "|")
    }
    static func maxValues(_ group: JSONValue) -> Int {
        Int(group.field(["maxValues", "max", "maxCount"])?.number ?? 0)
    }
    static func minValues(_ group: JSONValue) -> Int {
        Int(group.field(["minValues", "min", "minCount"])?.number ?? 0)
    }
    static func isDefault(_ v: JSONValue) -> Bool {
        if !v.str(["unselectedKey"]).isEmpty { return true }
        if (v.field(["isDefault", "defaultSelected", "selected", "isSelected"])?.number ?? 0) == 1 { return true }
        if case .bool(true) = v.field(["isDefault", "defaultSelected", "selected", "isSelected"]) ?? .null { return true }
        if (v.field(["quantity"])?.number ?? 0) > 0 { return true }
        return false
    }
    static func defaultSelection(_ mod: JSONValue) -> Set<String> {
        var result: Set<String> = []
        for group in groups(mod) {
            let vs = values(group)
            var picked = vs.filter { isDefault($0) }
            if picked.isEmpty, maxValues(group) == 1 || minValues(group) >= 1 {
                if let std = vs.first(where: { valueName($0).contains("标准") || valueName($0).contains("正常") }) {
                    picked = [std]
                } else if let first = vs.first {
                    picked = [first]
                }
            }
            for v in picked { result.insert(valueID(v)) }
        }
        return result
    }
    static func image(_ v: JSONValue) -> String {
        let direct = normalizeImageURL(v.str([
            "image", "imageUrl", "imageURL", "valueImage", "valueImageUrl",
            "ingredientImage", "ingredientImageUrl", "materialImage", "materialImageUrl",
            "toppingImage", "toppingImageUrl", "productImage", "productImageUrl",
            "mealImage", "mealImageUrl", "mainImage", "mainImageUrl",
            "pic", "picUrl", "picURL", "picture", "pictureUrl",
            "img", "imgUrl", "imgURL", "photo", "photoUrl",
            "thumbnail", "thumbnailUrl", "icon", "iconUrl", "cover", "coverUrl"
        ]))
        if !direct.isEmpty { return direct }
        for key in ["ingredient", "material", "topping", "product", "value", "detail"] {
            if let nested = v.dict[key] {
                let img = normalizeImageURL(nested.str([
                    "image", "imageUrl", "imageURL", "pic", "picUrl", "img", "imgUrl",
                    "photo", "photoUrl", "thumbnail", "thumbnailUrl", "icon", "iconUrl"
                ]))
                if !img.isEmpty { return img }
            }
        }
        // 特制小料接口不带图；只在全名 exact 对应到餐品时才借图，不乱配
        return exactMealImage(name: valueName(v))
    }
    static func price(_ v: JSONValue) -> Double {
        let n = v.field(["diffPrice", "addPrice", "extraPrice", "price"])?.number ?? 0
        return abs(n) >= 1000 ? n / 100 : n
    }
    static func extraPrice(_ mod: JSONValue, selection: Set<String>) -> Double {
        let defaults = defaultSelection(mod)
        var total = 0.0
        for group in groups(mod) {
            for v in values(group) {
                let id = valueID(v)
                if selection.contains(id) && !defaults.contains(id) { total += price(v) }
                if !selection.contains(id) && defaults.contains(id) && v.str(["unselectedKey"]).isEmpty { total -= price(v) }
            }
        }
        return total
    }
    static func changedText(_ mod: JSONValue, selection: Set<String>) -> [String] {
        let defaults = defaultSelection(mod)
        var out: [String] = []
        for group in groups(mod) {
            for v in values(group) {
                let id = valueID(v)
                let name = valueName(v)
                if selection.contains(id) && !defaults.contains(id) {
                    out.append(name)
                } else if !selection.contains(id) && defaults.contains(id) {
                    out.append(name.hasPrefix("去") || name.hasPrefix("不要") ? name : "去\(name)")
                }
            }
        }
        return out
    }
    // 从已存的特制 payload 还原选择（购物车改规格预填用）
    static func selection(from payload: JSONValue?, mod: JSONValue) -> Set<String> {
        var selection = defaultSelection(mod)
        let entries = payload?.dict["values"]?.list ?? []
        guard !entries.isEmpty else { return selection }
        for entry in entries {
            let code = entry.str(["code", "valueCode", "id"])
            let key = entry.str(["key", "selectedKey", "valueKey", "unselectedKey"])
            for group in groups(mod) {
                for v in values(group) {
                    guard !code.isEmpty,
                          [v.str(["code"]), v.str(["valueCode"]), v.str(["id"])].contains(code)
                    else { continue }
                    let id = valueID(v)
                    if key.isEmpty || [v.str(["selectedKey"]), v.str(["key"]), v.str(["valueKey"])].contains(key) {
                        if maxValues(group) == 1 {
                            selection.subtract(values(group).map { valueID($0) })
                        }
                        selection.insert(id)
                    } else if v.str(["unselectedKey"]) == key {
                        selection.remove(id)
                    }
                }
            }
        }
        return selection
    }
    static func payload(_ mod: JSONValue, selection: Set<String>) -> JSONValue? {
        if selection == defaultSelection(mod) { return nil }
        var out: [JSONValue] = []
        for group in groups(mod) {
            let vs = values(group)
            let hasUnselected = vs.contains { !$0.str(["unselectedKey"]).isEmpty }
            for v in vs {
                let selected = selection.contains(valueID(v))
                if !hasUnselected && !selected { continue }
                var obj: [String: JSONValue] = [
                    "code": .string(v.str(["code", "valueCode", "id"])),
                    "quantity": .number(1)
                ]
                let key = selected
                    ? v.str(["selectedKey", "key", "valueKey"])
                    : v.str(["unselectedKey"])
                if !key.isEmpty { obj["key"] = .string(key) }
                out.append(.object(obj))
            }
        }
        if out.isEmpty { return nil }
        return .object(["values": .array(out)])
    }
}

struct ModificationSheet: View {
    @Environment(\.dismiss) var dismiss
    let title: String
    let modification: JSONValue
    @Binding var selection: Set<String>
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(Array(ModificationSupport.groups(modification).enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(ModificationSupport.groupName(group))
                                .font(.headline)
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                                      alignment: .leading, spacing: 18) {
                                ForEach(Array(ModificationSupport.values(group).enumerated()), id: \.offset) { _, v in
                                    let id = ModificationSupport.valueID(v)
                                    let selected = selection.contains(id)
                                    Button {
                                        toggle(group: group, id: id)
                                    } label: {
                                        let image = ModificationSupport.image(v)
                                        let price = ModificationSupport.price(v)
                                        VStack(spacing: 8) {
                                            if !image.isEmpty {
                                                ZStack(alignment: .topTrailing) {
                                                    modificationImage(image)
                                                        .frame(width: 80, height: 80)
                                                        .clipShape(Circle())
                                                        .overlay {
                                                            Circle().stroke(selected ? Design.brandYellow : Color.gray.opacity(0.25),
                                                                            lineWidth: selected ? 3 : 1)
                                                        }
                                                    if selected {
                                                        Image(systemName: "checkmark")
                                                            .font(.caption.bold())
                                                            .foregroundStyle(.black)
                                                            .frame(width: 24, height: 24)
                                                            .background(Design.brandYellow)
                                                            .clipShape(Circle())
                                                            .offset(x: 4, y: -4)
                                                    }
                                                }
                                                Text(ModificationSupport.valueName(v))
                                                    .font(.subheadline)
                                                    .foregroundStyle(.primary)
                                                    .multilineTextAlignment(.center)
                                                    .lineLimit(2)
                                                if price != 0 && !ModificationSupport.isDefault(v) {
                                                    Text("+ \(formatPrice(price))")
                                                        .font(.subheadline)
                                                        .foregroundStyle(.orange)
                                                }
                                            } else {
                                                ZStack(alignment: .topTrailing) {
                                                    VStack(spacing: 4) {
                                                        Text(ModificationSupport.valueName(v))
                                                            .font(.subheadline)
                                                            .foregroundStyle(.primary)
                                                            .multilineTextAlignment(.center)
                                                            .lineLimit(2)
                                                        if price != 0 && !ModificationSupport.isDefault(v) {
                                                            Text("+ \(formatPrice(price))")
                                                                .font(.subheadline)
                                                                .foregroundStyle(.orange)
                                                        }
                                                    }
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 14)
                                                    .padding(.horizontal, 6)
                                                    .overlay {
                                                        RoundedRectangle(cornerRadius: Design.smallRadius)
                                                            .stroke(selected ? Design.brandYellow : Color.gray.opacity(0.3),
                                                                    lineWidth: selected ? 3 : 1)
                                                    }
                                                    if selected {
                                                        Image(systemName: "checkmark")
                                                            .font(.caption.bold())
                                                            .foregroundStyle(.black)
                                                            .frame(width: 24, height: 24)
                                                            .background(Design.brandYellow)
                                                            .clipShape(Circle())
                                                            .offset(x: 4, y: -8)
                                                    }
                                                }
                                            }
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
            }
            .background(Design.card)
            .navigationTitle("\(title)特制")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button { dismiss() } label: {
                    Text("选好了")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Design.brandYellow)
                        .clipShape(Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Design.card)
            }
        }
    }
    @ViewBuilder
    func modificationImage(_ image: String) -> some View {
        if let url = URL(string: normalizeImageURL(image)), normalizeImageURL(image).hasPrefix("http") {
            AsyncImage(url: url) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFit()
                } else if phase.error != nil {
                    Color.clear
                } else {
                    Color.gray.opacity(0.12)
                }
            }
        } else {
            Color.clear
        }
    }
    func toggle(group: JSONValue, id: String) {
        let maxV = ModificationSupport.maxValues(group)
        let minV = ModificationSupport.minValues(group)
        let groupIDs = Set(ModificationSupport.values(group).map { ModificationSupport.valueID($0) })
        if maxV == 1 {
            selection.subtract(groupIDs)
            selection.insert(id)
            return
        }
        if selection.contains(id) {
            if selection.intersection(groupIDs).count > minV { selection.remove(id) }
        } else {
            if maxV <= 0 || selection.intersection(groupIDs).count < maxV { selection.insert(id) }
        }
    }
}

struct ModificationTarget: Identifiable {
    let id: String
    let title: String
    let modification: JSONValue
}

struct MealDetailView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    let meal: Meal
    var initialRounds: [JSONValue]? = nil
    var editingItem: CartItem? = nil
    @State private var rounds: [JSONValue]
    @State private var picks: [Int: Int]
    @State private var quantity = 1
    @State private var loading: Bool
    @State private var loadError: String?
    @State private var modSelections: [String: Set<String>] = [:]
    @State private var modTarget: ModificationTarget?
    @State private var heroDisplayImage: UIImage?
    @State private var heroDisplayURL = ""
    @State private var heroDisplayTransparent = false
    @State private var heroOverrideURL = ""
    @State private var heroRequestID = 0
    @State private var heroImageCache: [String: UIImage] = [:]
    @State private var didApplyEditing = false

    init(meal: Meal, initialRounds: [JSONValue]? = nil, editingItem: CartItem? = nil) {
        self.meal = meal
        self.initialRounds = initialRounds
        self.editingItem = editingItem
        _rounds = State(initialValue: initialRounds ?? [])
        _picks = State(initialValue: Self.defaultPicks(initialRounds ?? []))
        _quantity = State(initialValue: editingItem?.quantity ?? 1)
        _loading = State(initialValue: initialRounds == nil)
    }
    // 改规格时把购物车里原来的规格/特制预填进来
    func applyEditingItem() {
        guard let item = editingItem, !didApplyEditing else { return }
        if !rounds.isEmpty || topModification != nil { didApplyEditing = true }
        let combos: [(round: String, combo: JSONValue)] = (item.roundList?.list ?? []).flatMap { entry in
            (entry.dict["comboItemList"]?.list ?? []).map { (entry.str(["round", "roundId", "id"]), $0) }
        }
        let specParts = item.specText.split(separator: "、").map(String.init)
        for (ri, round) in rounds.enumerated() {
            let cs = choices(round)
            guard !cs.isEmpty else { continue }
            let roundId = round.str(["round", "roundId", "id"])
            let matched = combos.first { !$0.round.isEmpty && $0.round == roundId }
                ?? (combos.indices.contains(ri) ? combos[ri] : nil)
            var pickIdx: Int?
            if let combo = matched?.combo {
                let code = combo.str(["code", "productCode"])
                pickIdx = cs.firstIndex { !code.isEmpty && $0.str(["code", "productCode"]) == code }
            }
            if pickIdx == nil {
                for part in specParts {
                    let base = part.components(separatedBy: "（特制：").first ?? part
                    if let idx = cs.firstIndex(where: { $0.str(["name", "productName"]) == base }) {
                        pickIdx = idx; break
                    }
                }
            }
            guard let idx = pickIdx else { continue }
            picks[ri] = idx
            if let mod = ModificationSupport.modification(in: cs[idx]),
               let payload = matched?.combo.dict["modification"] {
                modSelections[contextID(ri, idx, cs[idx])] =
                    ModificationSupport.selection(from: payload, mod: mod)
            }
        }
        if let mod = topModification, let payload = item.modification {
            modSelections["top"] = ModificationSupport.selection(from: payload, mod: mod)
        }
    }

    static func choices(_ round: JSONValue) -> [JSONValue] {
        round.dict["choices"]?.list ?? round.dict["choiceList"]?.list ?? []
    }
    static func defaultPicks(_ rounds: [JSONValue]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for (ri, round) in rounds.enumerated() {
            let cs = choices(round)
            if let idx = cs.firstIndex(where: { ($0.field(["quantity"])?.number ?? 0) > 0 }) {
                result[ri] = idx
            } else if let idx = cs.firstIndex(where: { ($0.field(["isDefault"])?.number ?? 0) == 1 }) {
                result[ri] = idx
            } else if !cs.isEmpty {
                result[ri] = 0
            }
        }
        return result
    }
    func choices(_ round: JSONValue) -> [JSONValue] { Self.choices(round) }
    func choiceImage(_ choice: JSONValue) -> String {
        let choiceName = choice.str(["name", "productName", "mealName", "title"])
        if choiceName.contains("香芋派") { return "asset:TaroPie" }
        if choiceName.contains("菠萝派") { return "asset:PineapplePie" }
        if choiceName.contains("红豆") && choiceName.contains("派") { return "asset:RedBeanPie" }
        let direct = normalizeImageURL(choice.str([
            "image", "imageUrl", "imageURL", "productImage", "productImageUrl",
            "mealImage", "mealImageUrl", "mainImage", "mainImageUrl",
            "pic", "picUrl", "picURL", "picture", "pictureUrl",
            "img", "imgUrl", "imgURL", "photo", "photoUrl",
            "thumbnail", "thumbnailUrl", "icon", "iconUrl", "cover", "coverUrl"
        ]))
        if !direct.isEmpty { return direct }
        let nested = findImageURL(choice)
        if !nested.isEmpty { return nested }
        let code = choice.str(["code", "productCode", "mealCode", "itemCode"])
        let cached = cachedMealImage(code: code)
        if !cached.isEmpty { return cached }
        let reference = referenceMealImage(code: code)
        if !reference.isEmpty { return reference }
        if let meal = store.meals.first(where: { $0.code == code }), !meal.image.isEmpty {
            return normalizeImageURL(meal.image)
        }
        let name = choice.str(["name", "productName", "mealName", "title"])
        if !name.isEmpty {
            var nameCache = UserDefaults.standard.dictionary(forKey: "mealImageNameCache") as? [String: String] ?? [:]
            for (n, img) in referenceMealImageCache().byName where nameCache[n] == nil {
                nameCache[n] = img
            }
            if let img = nameCache[name], !img.isEmpty { return img }
            if let meal = store.meals.first(where: { $0.name == name && !$0.image.isEmpty }) {
                return normalizeImageURL(meal.image)
            }
            func normalized(_ s: String) -> String {
                var core = s
                for (from, to) in [("无糖可口可乐", "可乐"), ("可口可乐", "可乐"), ("零度可乐", "可乐")] {
                    core = core.replacingOccurrences(of: from, with: to)
                }
                for token in ["超大杯", "特大杯", "大杯", "中杯", "小杯",
                              "大份", "中份", "小份", "超大", "特大",
                              "标准杯", "标准", "大", "中", "小"] {
                    core = core.replacingOccurrences(of: token, with: "")
                }
                return core.filter { !$0.isWhitespace && !$0.isNumber && !"()（）-·/块根份杯个".contains($0) }
            }
            func score(_ candidate: String, _ target: String) -> Int? {
                guard candidate.count >= 2, target.count >= 2 else { return nil }
                if candidate == target { return 1000 + target.count }
                if candidate.contains(target) || target.contains(candidate) {
                    return 100 + min(candidate.count, target.count)
                }
                let a = Array(candidate), b = Array(target)
                var best = 0
                var shared = ""
                for i in a.indices {
                    for j in b.indices where a[i] == b[j] {
                        var len = 0
                        while i + len < a.count && j + len < b.count && a[i + len] == b[j + len] {
                            len += 1
                        }
                        if len > best {
                            best = len
                            shared = String(b[j..<(j + len)])
                        }
                    }
                }
                guard best >= 2, best * 2 >= min(a.count, b.count) else { return nil }
                let generic: Set<Character> = ["派", "堡", "鸡", "杯", "套", "餐", "饮", "料", "食", "品"]
                if shared.allSatisfy({ generic.contains($0) }) { return nil }
                return best
            }
            let target = normalized(name)
            if target.count >= 2 {
                let siblings = rounds.flatMap { choices($0) }.compactMap { sibling -> (Int, String)? in
                    let siblingName = sibling.str(["name", "productName", "mealName", "title"])
                    guard siblingName != name,
                          let value = score(normalized(siblingName), target) else { return nil }
                    let img = findImageURL(sibling)
                    return img.isEmpty ? nil : (value, img)
                }
                if let best = siblings.max(by: { $0.0 < $1.0 }) {
                    return best.1
                }
                let candidates = store.meals.filter { !$0.image.isEmpty }.compactMap { meal -> (Int, Meal)? in
                    guard let value = score(normalized(meal.name), target) else { return nil }
                    return (value, meal)
                }
                if let best = candidates.max(by: { $0.0 < $1.0 }) {
                    return normalizeImageURL(best.1.image)
                }
                let cached = nameCache.filter { !$0.value.isEmpty }.compactMap { pair -> (Int, String)? in
                    guard let value = score(normalized(pair.key), target) else { return nil }
                    return (value, pair.value)
                }
                if let best = cached.max(by: { $0.0 < $1.0 }) {
                    return best.1
                }
            }
        }
        return ""
    }
    func diff(_ choice: JSONValue) -> Double {
        if let n = choice.field(["diffPrice"])?.number { return n }
        let s = choice.str(["diffPrice"])
        let cleaned = s.filter { $0.isNumber || $0 == "." || $0 == "-" }
        return Double(cleaned) ?? 0
    }
    var extraTotal: Double {
        var total = rounds.enumerated().reduce(0) { sum, pair in
            let cs = choices(pair.element)
            guard let idx = picks[pair.offset], cs.indices.contains(idx) else { return sum }
            return sum + diff(cs[idx])
        }
        if let mod = topModification {
            total += ModificationSupport.extraPrice(mod, selection: selection(for: "top", mod: mod))
        }
        for (ri, round) in rounds.enumerated() {
            let cs = choices(round)
            guard let idx = picks[ri], cs.indices.contains(idx),
                  let mod = ModificationSupport.modification(in: cs[idx]) else { continue }
            total += ModificationSupport.extraPrice(mod, selection: selection(for: contextID(ri, idx, cs[idx]), mod: mod))
        }
        return total
    }
    var topModification: JSONValue? { store.mealModificationCache[meal.code] }
    func contextID(_ ri: Int, _ ci: Int, _ choice: JSONValue) -> String {
        "r\(ri)c\(ci)-" + choice.str(["code", "productCode"])
    }
    func selection(for context: String, mod: JSONValue) -> Set<String> {
        modSelections[context] ?? ModificationSupport.defaultSelection(mod)
    }
    func selectionBinding(for target: ModificationTarget) -> Binding<Set<String>> {
        Binding(
            get: { modSelections[target.id] ?? ModificationSupport.defaultSelection(target.modification) },
            set: { modSelections[target.id] = $0 }
        )
    }
    func modText(context: String, mod: JSONValue) -> String {
        ModificationSupport.changedText(mod, selection: selection(for: context, mod: mod)).joined(separator: "、")
    }

    var detailDescription: String { store.mealDescriptionCache[meal.code] ?? "" }
    var heroImage: String {
        let img = store.mealDetailImageCache[meal.code] ?? ""
        return img.isEmpty ? meal.image : img
    }
    static func hasTransparentBackground(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        let w = 48
        let h = 48
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return false
        }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var transparent = 0
        for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] < 16 {
            transparent += 1
        }
        let ratio = Double(transparent) / Double(w * h)
        let corners = [3, (w - 1) * 4 + 3, (h - 1) * w * 4 + 3, (w * h - 1) * 4 + 3]
        let transparentCorners = corners.filter { pixels[$0] < 128 }.count
        return ratio > 0.03 || (transparentCorners >= 3 && ratio > 0.005)
    }
    @MainActor
    func loadHeroImage(_ raw: String) async -> UIImage? {
        if raw.hasPrefix("asset:") {
            return UIImage(named: String(raw.dropFirst(6)))
        }
        let normalized = normalizeImageURL(raw)
        guard normalized.hasPrefix("http"), let url = URL(string: normalized) else { return nil }
        if let cached = heroImageCache[normalized] { return cached }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data) else { return nil }
        heroImageCache[normalized] = image
        return image
    }
    @MainActor
    func showHero(_ raw: String, request: Int) async {
        let normalized = normalizeImageURL(raw)
        guard !normalized.isEmpty, let image = await loadHeroImage(normalized),
              request == heroRequestID else { return }
        let transparent = Self.hasTransparentBackground(image)
        withAnimation(.easeInOut(duration: 0.35)) {
            heroDisplayImage = image
            heroDisplayURL = normalized
            heroDisplayTransparent = transparent
        }
    }
    @MainActor
    func applySelectedChoiceImage(_ raw: String, request: Int) async {
        let normalized = normalizeImageURL(raw)
        if !normalized.isEmpty, let image = await loadHeroImage(normalized) {
            guard request == heroRequestID else { return }
            if Self.hasTransparentBackground(image) {
                heroOverrideURL = normalized
                withAnimation(.easeInOut(duration: 0.35)) {
                    heroDisplayImage = image
                    heroDisplayURL = normalized
                    heroDisplayTransparent = true
                }
                return
            }
        }
        guard request == heroRequestID else { return }
        heroOverrideURL = ""
        await showHero(heroImage, request: request)
    }
    func selectChoice(round ri: Int, choiceIndex ci: Int, choice: JSONValue) {
        picks[ri] = ci
        heroRequestID += 1
        let request = heroRequestID
        let image = choiceImage(choice)
        Task { await applySelectedChoiceImage(image, request: request) }
    }
    var totalPrice: Double { ((meal.price ?? 0) + extraTotal) * Double(quantity) }
    var priceMissing: Bool { meal.price == nil }
    func diffText(_ choice: JSONValue) -> String {
        let d = diff(choice)
        let v = abs(d) >= 1000 ? abs(d) / 100 : abs(d)
        let amount = v == floor(v) ? String(format: "¥%.0f", v) : String(format: "¥%.1f", v)
        return d < 0 ? "- \(amount)" : "+ \(amount)"
    }
    func originalPrice(_ choice: JSONValue) -> Double? {
        choice.field(["originalPrice", "originPrice", "singlePrice", "unitPrice", "price"])?.number
    }
    func addToCart() {
        if priceMissing {
            store.errorText = "「\(meal.name)」没拿到价格，刷新菜单再试"
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var roundList: JSONValue?
        var specParts: [String] = []
        if !rounds.isEmpty {
            var arr: [JSONValue] = []
            for (ri, round) in rounds.enumerated() {
                let cs = choices(round)
                guard let idx = picks[ri], cs.indices.contains(idx) else { continue }
                let choice = cs[idx]
                let roundId = round.str(["round", "roundId", "id"])
                var comboItem: [String: JSONValue] = [
                    "code": .string(choice.str(["code", "productCode"])),
                    "quantity": .number(1)
                ]
                var part = choice.str(["name", "productName"])
                if let mod = ModificationSupport.modification(in: choice) {
                    let context = contextID(ri, idx, choice)
                    if let payload = ModificationSupport.payload(mod, selection: selection(for: context, mod: mod)) {
                        comboItem["modification"] = payload
                    }
                    let text = modText(context: context, mod: mod)
                    if !text.isEmpty { part += "（特制：\(text)）" }
                }
                arr.append(.object([
                    "round": .string(roundId.isEmpty ? "\(ri + 1)" : roundId),
                    "comboItemList": .array([.object(comboItem)])
                ]))
                specParts.append(part)
            }
            roundList = .array(arr)
        }
        var topPayload: JSONValue?
        if let mod = topModification {
            topPayload = ModificationSupport.payload(mod, selection: selection(for: "top", mod: mod))
            let text = modText(context: "top", mod: mod)
            if !text.isEmpty { specParts.append("特制：\(text)") }
        }
        if let editingItem {
            store.replaceSpecItem(oldID: editingItem.id, meal: meal, quantity: quantity, roundList: roundList,
                                  modification: topPayload, specText: specParts.joined(separator: "、"),
                                  extraPrice: extraTotal)
        } else {
            store.addSpecItem(meal: meal, quantity: quantity, roundList: roundList, modification: topPayload,
                              specText: specParts.joined(separator: "、"), extraPrice: extraTotal)
        }
        dismiss()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        Color.white
                        if let image = heroDisplayImage {
                            Group {
                                if heroDisplayTransparent {
                                    Color.white
                                } else {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 300)
                                        .clipped()
                                        .scaleEffect(1.25)
                                        .blur(radius: 36)
                                        .overlay(Color.white.opacity(0.12))
                                }
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .padding(.horizontal, heroDisplayTransparent ? 32 : 0)
                                    .padding(.vertical, heroDisplayTransparent ? 16 : 0)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 300)
                            }
                            .id(heroDisplayURL)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        } else {
                            Color(.systemGray6)
                            if !normalizeImageURL(heroImage).isEmpty {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 300)
                            }
                        }
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left")
                                .font(.title3.bold())
                                .foregroundStyle(.primary)
                                .frame(width: 40, height: 40)
                                .background(Color.white.opacity(0.9))
                                .clipShape(Circle())
                                .shadow(color: Color.black.opacity(0.12), radius: 4, y: 1)
                        }
                        .padding(.leading, 8)
                        .padding(.top, 8)
                    }
                    .frame(height: 300)
                    .clipped()
                    .animation(.easeInOut(duration: 0.35), value: heroDisplayURL)
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center, spacing: 12) {
                            Text(meal.name)
                                .font(.title3.bold())
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            HStack(spacing: 12) {
                                Button {
                                    quantity = max(1, quantity - 1)
                                } label: {
                                    Image(systemName: "minus")
                                        .frame(width: 30, height: 30)
                                        .overlay(Circle().stroke(Color.gray.opacity(0.35)))
                                }
                                .foregroundStyle(quantity > 1 ? .primary : .secondary)
                                .disabled(quantity <= 1)
                                Text("\(quantity)").font(.headline)
                                    .frame(minWidth: 18)
                                Button {
                                    quantity = min(20, quantity + 1)
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.headline)
                                        .foregroundStyle(.black)
                                        .frame(width: 30, height: 30)
                                        .background(Design.brandYellow)
                                        .clipShape(Circle())
                                }
                                .disabled(quantity >= 20)
                            }
                            .fixedSize()
                        }
                        if !detailDescription.isEmpty {
                            Text(detailDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if loading {
                            HStack { ProgressView(); Text("加载规格…") }
                                .padding(.vertical, 12)
                        } else if rounds.isEmpty && topModification == nil {
                            Text(loadError ?? "这个餐品没有可选规格，直接加入购物车就行")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        }
                        if let mod = topModification {
                            HStack(spacing: 10) {
                                Button {
                                    modTarget = ModificationTarget(id: "top", title: meal.name, modification: mod)
                                } label: {
                                    Text("特制")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 8)
                                        .background(Design.brandYellow)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                let text = modText(context: "top", mod: mod)
                                if !text.isEmpty {
                                    Text(text).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        ForEach(Array(rounds.enumerated()), id: \.offset) { ri, round in
                            let roundName = round.str(["name", "title", "roundName"])
                            VStack(alignment: .leading, spacing: 10) {
                                Text("选择\(roundName.isEmpty ? "一项" : roundName)（单选）")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                                          alignment: .leading, spacing: 12) {
                                    ForEach(Array(choices(round).enumerated()), id: \.offset) { ci, choice in
                                        let selected = picks[ri] == ci
                                        VStack(spacing: 6) {
                                        Button { selectChoice(round: ri, choiceIndex: ci, choice: choice) } label: {
                                            VStack(spacing: 6) {
                                                ProductImageView(image: choiceImage(choice), size: 72)
                                                Text(choice.str(["name", "productName"]))
                                                    .font(.subheadline)
                                                    .foregroundStyle(.primary)
                                                    .multilineTextAlignment(.center)
                                                    .lineLimit(2)
                                                    .frame(minHeight: 40, alignment: .top)
                                                HStack(spacing: 4) {
                                                    Text(diffText(choice))
                                                        .font(.subheadline)
                                                        .foregroundStyle(.primary)
                                                    if let original = originalPrice(choice), original > 0 {
                                                        Text(formatPrice(original))
                                                            .font(.caption)
                                                            .foregroundStyle(.secondary)
                                                            .strikethrough()
                                                    }
                                                }
                                            }
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 10)
                                            .padding(.horizontal, 4)
                                            .background(selected ? Color.gray.opacity(0.08) : Color.clear)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay(alignment: .topTrailing) {
                                                if selected {
                                                    Image(systemName: "checkmark")
                                                        .font(.caption.bold())
                                                        .foregroundStyle(.black)
                                                        .frame(width: 24, height: 24)
                                                        .background(Design.brandYellow)
                                                        .clipShape(Circle())
                                                        .padding(4)
                                                } else {
                                                    Circle()
                                                        .stroke(Color.gray.opacity(0.4))
                                                        .frame(width: 24, height: 24)
                                                        .padding(4)
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        if selected, let mod = ModificationSupport.modification(in: choice) {
                                            Button {
                                                modTarget = ModificationTarget(
                                                    id: contextID(ri, ci, choice),
                                                    title: choice.str(["name", "productName"]),
                                                    modification: mod)
                                            } label: {
                                                Text("特制")
                                                    .font(.subheadline.bold())
                                                    .foregroundStyle(.black)
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 8)
                                                    .background(Design.brandYellow)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                            }
                                            .buttonStyle(.plain)
                                            let text = modText(context: contextID(ri, ci, choice), mod: mod)
                                            if !text.isEmpty {
                                                Text(text)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .multilineTextAlignment(.center)
                                            }
                                        }
                                        }
                                    }
                                }
                            }
                            .padding(.top, 8)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 24)
                    .background(Design.card)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .offset(y: -18)
                    .padding(.bottom, -18)
                }
            }
            .background(Design.card)
            .navigationBarHidden(true)
            .safeAreaInset(edge: .bottom) {
                Button { addToCart() } label: {
                    Text(priceMissing ? "价格待确认，刷新菜单再试"
                         : "\(formatPrice(totalPrice))  \(editingItem == nil ? "加入购物车" : "保存修改")")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: totalPrice)
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Design.brandYellow)
                        .clipShape(Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Design.card)
                .disabled(loading || priceMissing)
                .opacity(loading || priceMissing ? 0.6 : 1)
            }
            .onAppear { applyEditingItem() }
            .task {
                guard initialRounds == nil else { return }
                guard store.selectedStore != nil else { loading = false; return }
                do {
                    rounds = try await store.fetchMealRounds(meal)
                    picks = Self.defaultPicks(rounds)
                    applyEditingItem()
                } catch {
                    loadError = "规格加载失败：\(error.localizedDescription)"
                }
                loading = false
            }
            .task(id: heroImage) {
                guard heroOverrideURL.isEmpty else { return }
                heroRequestID += 1
                await showHero(heroImage, request: heroRequestID)
            }
            .sheet(item: $modTarget) { target in
                ModificationSheet(title: target.title, modification: target.modification,
                                  selection: selectionBinding(for: target))
                    .presentationDetents([.medium, .large])
            }
        }
    }
}


// 官方菜单页右上角的预约挂牌：灰色挂点和吊线、白牌、淡黄色圆
struct ReservationTagView: View {
    let text: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            Circle()
                .fill(Color.gray.opacity(0.55))
                .frame(width: 7, height: 7)
            Rectangle()
                .fill(Color.gray.opacity(0.45))
                .frame(width: 1, height: 8)
            Button(action: action) {
                ZStack {
                    Circle()
                        .fill(Color.yellow.opacity(0.38))
                        .frame(width: 28, height: 28)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 16)
                .frame(minWidth: 76, minHeight: 44)
                .background(Design.card)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.gray.opacity(0.18), lineWidth: 1))
                .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(text == "预约" ? "预约" : "已预约 \(text)，点这里修改")
        }
    }
}

struct ReservationView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @State private var refreshing = false
    @State private var reserveMode = false
    @State private var selectedDay: Date?
    @State private var selectedHour: Int?
    @State private var selectedMinute: Int?
    @State private var initialized = false

    // 官方滚轮是 5 分钟一格；候选时间仍只落在门店可预约窗口内
    private var candidates: [Date] {
        let cal = Calendar.current
        let now = Date()
        var out: [Date] = []
        for window in store.reservationWindows() {
            var t = window.start
            let minute = cal.component(.minute, from: t)
            let add = (5 - minute % 5) % 5
            if add > 0 { t = cal.date(byAdding: .minute, value: add, to: t) ?? t }
            while t <= window.end {
                if t > now { out.append(t) }
                guard let next = cal.date(byAdding: .minute, value: 5, to: t) else { break }
                t = next
            }
        }
        return Array(Set(out)).sorted()
    }

    private var days: [Date] {
        let cal = Calendar.current
        var seen: [Date] = []
        for date in candidates {
            let day = cal.startOfDay(for: date)
            if !seen.contains(day) { seen.append(day) }
        }
        return seen
    }

    private func hours(on day: Date?) -> [Int] {
        guard let day else { return [] }
        let cal = Calendar.current
        var seen: [Int] = []
        for date in candidates where cal.isDate(date, inSameDayAs: day) {
            let hour = cal.component(.hour, from: date)
            if !seen.contains(hour) { seen.append(hour) }
        }
        return seen
    }

    private func minutes(on day: Date?, hour: Int?) -> [Int] {
        guard let day, let hour else { return [] }
        let cal = Calendar.current
        var seen: [Int] = []
        for date in candidates
        where cal.isDate(date, inSameDayAs: day) && cal.component(.hour, from: date) == hour {
            let minute = cal.component(.minute, from: date)
            if !seen.contains(minute) { seen.append(minute) }
        }
        return seen
    }

    private var selectedDate: Date? {
        guard let selectedDay, let selectedHour, let selectedMinute else { return nil }
        let cal = Calendar.current
        guard let date = cal.date(bySettingHour: selectedHour, minute: selectedMinute,
                                  second: 0, of: selectedDay),
              candidates.contains(date) else { return nil }
        return date
    }

    private func syncSelection(preferring preferred: Date?) {
        let cal = Calendar.current
        if let preferred, candidates.contains(preferred) {
            selectedDay = cal.startOfDay(for: preferred)
            selectedHour = cal.component(.hour, from: preferred)
            selectedMinute = cal.component(.minute, from: preferred)
            return
        }
        if selectedDay == nil || !days.contains(selectedDay!) {
            selectedDay = days.first
        }
        let hourOptions = hours(on: selectedDay)
        if selectedHour == nil || !hourOptions.contains(selectedHour!) {
            selectedHour = hourOptions.first
        }
        let minuteOptions = minutes(on: selectedDay, hour: selectedHour)
        if selectedMinute == nil || !minuteOptions.contains(selectedMinute!) {
            selectedMinute = minuteOptions.first
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: day)
    }

    var body: some View {
        VStack(spacing: 18) {
            Text(store.isDelivery ? "请选择您的送达时间" : "请选择您的取餐时间")
                .font(.title3.bold())
                .padding(.top, 22)

            HStack(spacing: 14) {
                modeCard(reserve: false,
                         title: store.isDelivery ? "立即送达" : "立即取餐",
                         subtitle: store.isDelivery ? "尽快送到" : "现在到店取餐")
                modeCard(reserve: true,
                         title: store.isDelivery ? "预约送达" : "预约取餐",
                         subtitle: store.isDelivery ? "预约送达时间" : "预约到店时间")
            }
            .padding(.horizontal, 18)

            if reserveMode {
                if candidates.isEmpty {
                    HStack(spacing: 10) {
                        if refreshing { ProgressView() }
                        Text(refreshing ? "正在查可预约时间…"
                             : "这家餐厅暂时没拿到可预约时间")
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: 216)
                } else {
                    HStack(spacing: 0) {
                        Picker("日期", selection: Binding(
                            get: { selectedDay ?? days.first ?? Date() },
                            set: { selectedDay = $0; syncSelection(preferring: nil) })) {
                            ForEach(days, id: \.self) { day in
                                Text(dayTitle(day)).tag(day)
                            }
                        }
                        .pickerStyle(.wheel)
                        .frame(maxWidth: .infinity)

                        Picker("小时", selection: Binding(
                            get: { selectedHour ?? hours(on: selectedDay).first ?? 0 },
                            set: { selectedHour = $0; syncSelection(preferring: nil) })) {
                            ForEach(hours(on: selectedDay), id: \.self) { hour in
                                Text("\(hour)").monospacedDigit().tag(hour)
                            }
                        }
                        .pickerStyle(.wheel)
                        .frame(maxWidth: .infinity)

                        Picker("分钟", selection: Binding(
                            get: { selectedMinute ?? minutes(on: selectedDay, hour: selectedHour).first ?? 0 },
                            set: { selectedMinute = $0 })) {
                            ForEach(minutes(on: selectedDay, hour: selectedHour), id: \.self) { minute in
                                Text(String(format: "%02d", minute)).monospacedDigit().tag(minute)
                            }
                        }
                        .pickerStyle(.wheel)
                        .frame(maxWidth: .infinity)
                    }
                    .frame(height: 216)
                    .padding(.horizontal, 18)
                    .transition(.opacity)
                }
            }

            Spacer(minLength: 0)

            Button {
                if reserveMode {
                    guard let date = selectedDate else { return }
                    store.setReservation(date)
                } else {
                    store.setReservation(nil)
                }
                dismiss()
            } label: {
                Text("确定")
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(Design.brandYellow)
                    .clipShape(Capsule())
            }
            .disabled(reserveMode && selectedDate == nil)
            .opacity(reserveMode && selectedDate == nil ? 0.45 : 1)
            .padding(.horizontal, 18)
            .padding(.bottom, 22)
        }
        .background(Color(.systemBackground))
        .presentationDetents([.height(reserveMode ? 560 : 300)])
        .presentationDragIndicator(.visible)
        .animation(.easeInOut(duration: 0.25), value: reserveMode)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            reserveMode = store.reservationDate != nil
            syncSelection(preferring: store.reservationDate)
        }
        .task {
            guard store.reservationWindows().isEmpty else { return }
            refreshing = true
            await store.refreshSelectedStorePeriodOptions()
            refreshing = false
            syncSelection(preferring: store.reservationDate)
        }
    }

    private func modeCard(reserve: Bool, title: String, subtitle: String) -> some View {
        let selected = reserveMode == reserve
        return Button {
            withAnimation(.easeInOut(duration: 0.25)) { reserveMode = reserve }
            if reserve { syncSelection(preferring: store.reservationDate) }
        } label: {
            HStack(spacing: 10) {
                if reserve {
                    ReservationBagClockIcon()
                } else {
                    ImmediateMealIcon()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 76)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(selected ? Design.brandYellow : Color.gray.opacity(0.35),
                        lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                        .frame(width: 26, height: 26)
                        .background(Design.brandYellow)
                        .clipShape(Circle())
                        .offset(x: 8, y: -10)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// 官方「立即取餐」图标：饮料杯 + 汉堡
struct ImmediateMealIcon: View {
    var body: some View {
        ZStack {
            // 饮料杯
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.gray.opacity(0.35))
                    .frame(width: 16, height: 3)
                ZStack {
                    Path { path in
                        path.move(to: CGPoint(x: 1, y: 0))
                        path.addLine(to: CGPoint(x: 15, y: 0))
                        path.addLine(to: CGPoint(x: 13, y: 26))
                        path.addLine(to: CGPoint(x: 3, y: 26))
                        path.closeSubpath()
                    }
                    .fill(Color.white)
                    .overlay(
                        Path { path in
                            path.move(to: CGPoint(x: 1, y: 0))
                            path.addLine(to: CGPoint(x: 15, y: 0))
                            path.addLine(to: CGPoint(x: 13, y: 26))
                            path.addLine(to: CGPoint(x: 3, y: 26))
                            path.closeSubpath()
                        }
                        .stroke(Color.gray.opacity(0.3), lineWidth: 1))
                    Text("M")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Design.brandYellow)
                }
                .frame(width: 16, height: 26)
            }
            .offset(x: -15, y: -2)
            // 吸管
            Rectangle()
                .fill(Color.gray.opacity(0.5))
                .frame(width: 2, height: 10)
                .rotationEffect(.degrees(18))
                .offset(x: -19, y: -18)
            // 汉堡
            VStack(spacing: 1.5) {
                UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 2,
                                       bottomTrailingRadius: 2, topTrailingRadius: 11)
                    .fill(Color(red: 0.95, green: 0.62, blue: 0.25))
                    .frame(width: 30, height: 11)
                Capsule()
                    .fill(Color(red: 0.45, green: 0.75, blue: 0.35))
                    .frame(width: 32, height: 4)
                Capsule()
                    .fill(Color(red: 0.45, green: 0.25, blue: 0.12))
                    .frame(width: 30, height: 5)
                UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 8,
                                       bottomTrailingRadius: 8, topTrailingRadius: 2)
                    .fill(Color(red: 0.95, green: 0.68, blue: 0.32))
                    .frame(width: 30, height: 7)
            }
            .offset(x: 9, y: 4)
        }
        .frame(width: 52, height: 42)
    }
}

// 官方「预约取餐」图标：餐袋 + 时钟
struct ReservationBagClockIcon: View {
    var body: some View {
        ZStack {
            // 餐袋
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.82, green: 0.68, blue: 0.52))
                VStack(spacing: 0) {
                    Spacer()
                    Rectangle()
                        .fill(Color.red)
                        .frame(height: 6)
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                Text("M")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(Design.brandYellow)
                    .offset(y: -2)
            }
            .frame(width: 30, height: 36)
            .offset(x: -7)
            // 时钟
            ZStack {
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Design.brandYellow, lineWidth: 3))
                Path { path in
                    path.move(to: CGPoint(x: 12, y: 12))
                    path.addLine(to: CGPoint(x: 12, y: 5))
                    path.move(to: CGPoint(x: 12, y: 12))
                    path.addLine(to: CGPoint(x: 17, y: 14))
                }
                .stroke(Color.red, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle()
                    .fill(Color.red)
                    .frame(width: 3, height: 3)
            }
            .frame(width: 24, height: 24)
            .offset(x: 13, y: 10)
        }
        .frame(width: 52, height: 42)
    }
}

struct CartView: View {
    @EnvironmentObject var store: AppStore
    @State private var showAddress = false
    @State private var showReservation = false
    @State private var editingItem: CartItem?
    // 结算页高度随菜品数量自适应：1件矮、2件中、3件高，上限屏幕85%，多了列表内滚动
    private var sheetHeight: CGFloat {
        let cap = UIScreen.main.bounds.height * 0.85
        var h: CGFloat = 400 + CGFloat(store.cartItems.count) * 76
        if store.isDelivery { h += 70 }
        if store.payURL != nil { h += 110 }
        return min(h, cap)
    }
    var body: some View {
        NavigationStack {
            List {
                ForEach(store.cartItems) { item in
                    HStack(spacing: 12) {
                        ProductImageView(image: item.meal.image, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.meal.name)
                            if !item.specText.isEmpty {
                                Text(item.specText).font(.caption).foregroundStyle(.secondary)
                            }
                            if !item.boundCoupons.isEmpty {
                                Text("已用券：\(item.couponNamesText)")
                                    .font(.caption.bold()).foregroundStyle(.orange)
                            }
                            Button { editingItem = item } label: {
                                Text("改规格")
                                    .font(.caption).foregroundStyle(.black)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Design.brandYellow)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        Text("×\(item.quantity)").monospacedDigit()
                        if let p = item.meal.price {
                            Text(formatPrice((p + item.extraPrice) * Double(item.quantity)))
                                .foregroundStyle(.orange).monospacedDigit()
                        } else {
                            Text("价格待确认").foregroundStyle(.orange)
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            store.cartItems.removeAll { $0.id == item.id }
                        }
                    }
                }
                if store.cartItems.isEmpty {
                    Text("购物车是空的，去点餐页选餐品").foregroundStyle(.secondary)
                }
                Section(store.isDelivery ? "预约送达" : "预约取餐") {
                    Button { showReservation = true } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                Circle().fill(Color.yellow.opacity(0.35))
                                    .frame(width: 30, height: 30)
                                Image(systemName: "clock")
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(store.reservationDate == nil ? "立即" : store.reservationText)
                                    .foregroundStyle(.primary)
                                Text(store.reservationDate == nil
                                     ? "点这里改预约时间" : "菜单和下单都按这个时间")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if store.isDelivery {
                    Section("麦乐送") {
                        if let addr = store.selectedAddress {
                            Text(addr.fullAddress)
                            let sub = [addr.contactName, addr.phone].filter { !$0.isEmpty }.joined(separator: " ")
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                        }
                        if let s = store.selectedStore {
                            Text("配送餐厅：\(s.name)").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("改配送地址") { store.matchedDeliveryAddressIDs = nil; showAddress = true }
                    }
                } else {
                Section("取餐方式") {
                    Picker("取餐方式", selection: $store.takeWayCode) {
                        ForEach(store.takeWays, id: \.0) { code, title in
                            Text(title).tag(code)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                }
                Section {
                    if let quote = store.freshCartQuote {
                        HStack {
                            Text("商品应付")
                            Spacer()
                            Text(formatPrice(quote.productPayable)).monospacedDigit()
                        }
                        if quote.deliveryFee > 0 {
                            HStack {
                                Text("配送费")
                                Spacer()
                                Text(formatPrice(quote.deliveryFee)).monospacedDigit()
                            }
                        }
                        if quote.packingFee > 0 {
                            HStack {
                                Text("打包费")
                                Spacer()
                                Text(formatPrice(quote.packingFee)).monospacedDigit()
                            }
                        }
                        if quote.discount > 0 {
                            HStack {
                                Text("已优惠")
                                Spacer()
                                Text("-\(formatPrice(quote.discount))")
                                    .foregroundStyle(.orange).monospacedDigit()
                            }
                        }
                        if !quote.enjoyedText.isEmpty {
                            Text(quote.enjoyedText).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("合计应付")
                            Spacer()
                            Text(formatPrice(quote.payable))
                                .font(.headline).foregroundStyle(.orange).monospacedDigit()
                        }
                    } else {
                        HStack {
                            Text("合计")
                            Spacer()
                            Text(store.cartHasMissingPrice ? "价格待确认" : formatPrice(store.cartTotal))
                                .font(.headline).foregroundStyle(.orange).monospacedDigit()
                        }
                        if store.cartQuoteLoading && !store.cartItems.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("真实算价中…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let text = store.priceText {
                        Text(text)
                    }
                }
                Section {
                    Button {
                        store.createOrder()
                    } label: {
                        if store.creatingOrder {
                            HStack { ProgressView(); Text("处理中…") }
                        } else {
                            Text("确认下单")
                        }
                    }
                    .disabled(store.cartItems.isEmpty || store.cartHasMissingPrice || store.creatingOrder)
                    .opacity(store.creatingOrder ? 0.6 : 1)
                }
                if let url = store.payURL {
                    Section("付款") {
                        Button("打开支付页") { store.payRequest = PayRequest(url: url) }
                        Text("下单后会自动打开支付页，在页面里选微信或支付宝付款；支付页可能会跳转到麦当劳 App，这是支付链接本身的行为。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let expire = store.payExpireText {
                            Text("支付截止：\(expire)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("结算")
            .presentationDetents([.height(sheetHeight), .fraction(0.85)])
            .presentationDragIndicator(.visible)
            .sheet(isPresented: $showAddress) { DeliveryAddressView() }
            .sheet(isPresented: $showReservation) { ReservationView() }
            .sheet(item: $editingItem) { item in
                MealDetailView(meal: store.meals.first(where: { $0.code == item.meal.code }) ?? item.meal,
                               initialRounds: store.mealRoundsCache[item.meal.code],
                               editingItem: item)
            }
            .sheet(item: $store.payRequest) { req in
                PaySheetView(url: req.url)
            }
            .task { await store.refreshCartQuote() }
        }
    }
}


// 递归找字段（昵称/头像），按 keys 优先级
func findField(_ value: JSONValue, keys: [String], depth: Int = 0) -> String {
    guard depth < 8 else { return "" }
    for k in keys {
        if let v = value.dict[k]?.text, !v.isEmpty { return v }
    }
    switch value {
    case .object(let d):
        for v in d.values {
            let r = findField(v, keys: keys, depth: depth + 1)
            if !r.isEmpty { return r }
        }
    case .array(let a):
        for v in a {
            let r = findField(v, keys: keys, depth: depth + 1)
            if !r.isEmpty { return r }
        }
    default:
        break
    }
    return ""
}

// 官方积分图标样式：金币叠层，自绘近似
struct CoinStackIcon: View {
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Ellipse()
                    .stroke(Color.black, lineWidth: 1.6)
                    .frame(width: 20, height: 7)
                    .offset(y: CGFloat(i) * 4 - 4)
            }
        }
        .frame(width: 22, height: 18)
    }
}

struct MineView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var wallet = McdNativeWalletBridge.shared
    @AppStorage(LoginMode.profileKey) private var cloudProfileEnabled = false
    @AppStorage(LoginMode.badgesKey) private var cloudBadgesEnabled = false
    @AppStorage("customNickname") private var nickname = "麦当当用户"
    @AppStorage("customAvatar") private var avatarData = Data()
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showEditNickname = false
    @State private var draftNickname = ""
    @State private var showLottery = false
    private var pointsText: String {
        if cloudProfileEnabled, let points = wallet.cloudProfile?.pointsText, !points.isEmpty {
            return points
        }
        guard let acc = store.account else { return "--" }
        let d = acc.dict["data"] ?? acc
        let v = d.str(["availablePoint"])
        return v.isEmpty ? "--" : v
    }
    private var displayNickname: String {
        if cloudProfileEnabled, let name = wallet.cloudProfile?.nickname, !name.isEmpty {
            return name
        }
        return nickname.isEmpty ? "麦当当用户" : nickname
    }
    private var cloudAvatarURL: URL? {
        guard cloudProfileEnabled, let raw = wallet.cloudProfile?.avatarURL, !raw.isEmpty else { return nil }
        return URL(string: normalizeImageURL(raw))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        Button { showPhotoPicker = true } label: {
                            ZStack(alignment: .bottomTrailing) {
                                if let cloudAvatarURL {
                                    AsyncImage(url: cloudAvatarURL) { img in
                                        img.resizable().scaledToFill()
                                    } placeholder: {
                                        Image(systemName: "person.crop.circle.fill")
                                            .resizable().foregroundStyle(.gray)
                                    }
                                    .frame(width: 64, height: 64)
                                    .clipShape(Circle())
                                } else if let img = UIImage(data: avatarData) {
                                    Image(uiImage: img)
                                        .resizable().scaledToFill()
                                        .frame(width: 64, height: 64)
                                        .clipShape(Circle())
                                } else {
                                    Image(systemName: "person.crop.circle.fill")
                                        .resizable()
                                        .frame(width: 64, height: 64)
                                        .foregroundStyle(.gray)
                                    Image(systemName: "plus")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.black)
                                        .frame(width: 20, height: 20)
                                        .background(Color.white, in: Circle())
                                        .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 1))
                                }
                            }
                            .frame(width: 64, height: 64)
                        }
                        .buttonStyle(.plain)
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                draftNickname = nickname
                                showEditNickname = true
                            } label: {
                                HStack(spacing: 5) {
                                    Text(displayNickname)
                                        .font(.title2.bold())
                                    Image(systemName: "pencil")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                }
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                            Button { showLottery = true } label: {
                                HStack(spacing: 5) {
                                    CoinStackIcon()
                                    Text(pointsText)
                                        .font(.title3.bold())
                                        .monospacedDigit()
                                        .contentTransition(.numericText())
                                    Image(systemName: "chevron.right")
                                        .font(.caption.bold())
                                        .foregroundStyle(.secondary)
                                }
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding(.top, 10)
                    .padding(.bottom, cloudBadgesEnabled ? 6 : 14)
                    .frame(minHeight: 112)
                    if cloudBadgesEnabled {
                        NavigationLink {
                            BadgesView()
                        } label: {
                            HStack(spacing: 8) {
                                if let summary = wallet.cloudBadges {
                                    ForEach(summary.badges.filter(\.unlocked).prefix(8)) { badge in
                                        AsyncImage(url: URL(string: normalizeImageURL(badge.imageURL))) { img in
                                            img.resizable().scaledToFit()
                                        } placeholder: {
                                            Image(systemName: "rosette").foregroundStyle(.gray)
                                        }
                                        .frame(width: 34, height: 34)
                                    }
                                    Text("已点亮 \(summary.activatedCount)/\(summary.totalCount)")
                                        .font(.caption.bold()).foregroundStyle(.primary)
                                } else {
                                    Image(systemName: "rosette").foregroundStyle(.secondary)
                                    Text("我的徽章").font(.caption.bold()).foregroundStyle(.primary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.bold()).foregroundStyle(.secondary)
                            }
                            .padding(.bottom, 12)
                        }
                        .buttonStyle(.plain)
                    }
                    }
                    .listRowBackground(Design.brandYellow)
                }
                Section {
                    NavigationLink {
                        MyCouponsView()
                    } label: {
                        Label("我的优惠券", systemImage: "ticket")
                    }
                    NavigationLink {
                        OrdersView()
                    } label: {
                        Label("我的订单", systemImage: "list.bullet.rectangle")
                    }
                    NavigationLink {
                        AddressManageView()
                    } label: {
                        Label("地址管理", systemImage: "mappin.and.ellipse")
                    }
                    NavigationLink {
                        CheckUpdateView()
                    } label: {
                        Label("检查更新", systemImage: "arrow.down.circle")
                    }
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    NavigationLink {
                        DeveloperModeView()
                    } label: {
                        Label("开发者模式", systemImage: "hammer")
                    }
                }
            }
            .navigationTitle("我的")
            .navigationDestination(isPresented: $store.showSettings) {
                SettingsView()
            }
            .navigationDestination(isPresented: $showLottery) {
                LotteryView()
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let img = UIImage(data: data),
                       let jpg = img.jpegData(compressionQuality: 0.8) {
                        avatarData = jpg
                        store.autoClaimText = "头像只在本地生效"
                    }
                }
            }
            .alert("修改昵称", isPresented: $showEditNickname) {
                TextField("昵称", text: $draftNickname)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let v = draftNickname.trimmingCharacters(in: .whitespacesAndNewlines)
                    nickname = v.isEmpty ? "麦当当用户" : v
                }
            } message: {
                Text("头像和昵称只在本地生效，不会同步到麦当劳账号")
            }
            .toolbar {
                Button("刷新") { store.loadPoints() }
            }
        }
        .onAppear {
            // 点底栏「我的」进入页面时自动刷新一次账号/积分
            if !store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.busy {
                store.loadPoints()
            }
            if cloudProfileEnabled || cloudBadgesEnabled {
                Task {
                    await wallet.loadConfiguration()
                    if wallet.configured {
                        if cloudProfileEnabled { await wallet.loadCloudProfile() }
                        if cloudBadgesEnabled { await wallet.loadCloudBadges() }
                    }
                }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    var onDone: (Bool) -> Void = { _ in }
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // 分享完成或取消后，删掉下载的临时 IPA，不留残留
        vc.completionWithItemsHandler = { _, completed, _, _ in
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { onDone(completed) }
        }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var draft = ""
    @State private var showToken = true
    @State private var validatingToken = false
    @State private var tokenHint: String?
    @AppStorage("hideMascot") private var hideMascot = false
    @AppStorage("couponBigCard") private var couponBigCard = true
    @AppStorage("autoClaimCoupons") private var autoClaimCoupons = true
    @AppStorage("autoClaimTip") private var autoClaimTip = true
    @State private var claimingCoupons = false
    @State private var claimResultText: String?
    @State private var qqHint: String?
    @State private var showMcpLogin = false
    @ObservedObject var nativeWallet = McdNativeWalletBridge.shared

    var body: some View {
        Form {
                Section {
                    NavigationLink {
                        LoginModeView()
                    } label: {
                        Label("登录模式", systemImage: "person.badge.key")
                    }
                    Text(nativeWallet.configured ? "官方账号已登录，会话保存在本机。" : nativeWallet.loginAvailable ? "官方登录组件已就绪，点上方进入登录。" : nativeWallet.activationAvailable ? "点上方输入一次激活码即可启用官方登录。" : "点上方查看官方账号状态。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("登录模式")
                }
                Section {

                    HStack {
                        if showToken {
                            TextField("粘贴你的 Token", text: $draft)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            SecureField("粘贴你的 Token", text: $draft)
                        }
                        Button {
                            showToken.toggle()
                        } label: {
                            Image(systemName: showToken ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    Button {
                        validatingToken = true
                        tokenHint = nil
                        Task {
                            defer { validatingToken = false }
                            do {
                                try await store.validateAndSaveToken(draft)
                                tokenHint = "验证通过，已保存"
                            } catch {
                                tokenHint = error.localizedDescription
                            }
                        }
                    } label: {
                        HStack {
                            if validatingToken { ProgressView() }
                            Text(validatingToken ? "验证中…" : "保存")
                        }
                    }
                    .disabled(validatingToken || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button {
                        showMcpLogin = true
                    } label: {
                        Label("微信扫码登录获取 Token", systemImage: "qrcode.viewfinder")
                    }
                    if let tokenHint {
                        Text(tokenHint).font(.caption)
                            .foregroundStyle(tokenHint.hasPrefix("验证通过") ? Color.secondary : Color.red)
                    } else {
                        Text(store.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "还没保存 Token" : "已保存，存在手机本地")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("MCP Token")
                } footer: {
                    Text("Token 在 [open.mcd.cn/mcp](https://open.mcd.cn/mcp) 登录激活获取，代表你的会员身份，不要分享给任何人。")
                }
                Section("显示") {
                    Toggle("关闭看板娘显示", isOn: $hideMascot)
                    Toggle("优惠券大卡片显示", isOn: $couponBigCard)
                }
                Section("领券助手") {
                    Toggle("打开 App 自动领券", isOn: $autoClaimCoupons)
                    Toggle("领到优惠券时提示", isOn: $autoClaimTip)
                        .disabled(!autoClaimCoupons)
                    Button {
                        claimingCoupons = true
                        Task {
                            claimResultText = await store.claimAllCoupons()
                            claimingCoupons = false
                        }
                    } label: {
                        HStack {
                            if claimingCoupons { ProgressView() }
                            Text(claimingCoupons ? "领券中…" : "一键领全部优惠券")
                        }
                    }
                    .disabled(claimingCoupons)
                    NavigationLink {
                        CouponAssistantView()
                    } label: {
                        Label("可领优惠券", systemImage: "ticket")
                    }
                }
                Section {
                    Text("作者：衍远").foregroundStyle(.secondary)
                    Button {
                        let qq = "31374019"
                        let urls = [
                            "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=\(qq)&card_type=person&source=sharecard",
                            "mqq://card/show_pslcard?src_type=internal&version=1&uin=\(qq)&card_type=person&source=sharecard"
                        ].compactMap(URL.init(string:))
                        if let url = urls.first(where: { UIApplication.shared.canOpenURL($0) }) {
                            UIApplication.shared.open(url)
                        } else {
                            UIPasteboard.general.string = qq
                            qqHint = "没打开 QQ，号码已复制：\(qq)"
                        }
                    } label: {
                        HStack {
                            Text("QQ：31374019")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let qqHint {
                        Text(qqHint).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showMcpLogin) {
                McpLoginView()
            }
            .task { await nativeWallet.loadConfiguration() }
            .alert("领券结果", isPresented: Binding(
                get: { claimResultText != nil },
                set: { if !$0 { claimResultText = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(claimResultText ?? "")
            }
    }
}


struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
