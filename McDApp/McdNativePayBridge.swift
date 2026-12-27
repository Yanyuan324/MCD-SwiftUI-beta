import CryptoKit
import Foundation
import McdPayKit
import SwiftUI
import UIKit

/// Bootstrap data is either imported manually or decrypted from an optional
/// sealed resource that exists only in a personal build. No value from this
/// structure is logged or written to UserDefaults.
private struct McdProvisioningBundle: Codable {
    let session: McdOfficialSession?
    let material: McdSigningMaterial
    let loginKeyHex: String?
    let device: McdLoginDeviceContext?
}

private struct McdSealedBootstrap: Codable {
    let v: Int
    let sealed: String
}

/// Shared UI state for the official account and in-app payment paths.
///
/// Keychain records (service is owned by McdKeychain):
///   "official-session" -> McdOfficialSession
///   "signing-material" -> McdSigningMaterial
///   "login-key"        -> McdLoginKeyMaterial
///   "login-device"     -> McdLoginDeviceContext
@MainActor
final class McdNativeWalletBridge: ObservableObject {
    static let shared = McdNativeWalletBridge()

    @Published var configured = false
    @Published var isLoggedIn = false
    @Published var loginAvailable = false
    @Published var activationAvailable = false
    @Published var smsRequested = false
    @Published var isRequestingSMS = false
    @Published var isLoggingIn = false
    @Published var isRefreshing = false
    @Published var isPaying = false
    @Published var isReconcilingExternal = false
    @Published var isCheckingBalance = false
    @Published var walletBalanceCents: Int?
    @Published var statusText: String?
    @Published var loginStatus: String?
    @Published var refreshToken = 0
    @Published var provisioningMessage: String?

    // Cloud (official login) display data. Each is filled only when the
    // matching login-mode switch is on; clearing the account clears all.
    @Published var cloudProfile: McdCloudProfile?
    @Published var cloudOrders: [McdCloudOrder] = []
    @Published var cloudOrderHasNext = false
    @Published var cloudOrderLoading = false
    @Published var cloudOrderLoaded = false
    @Published var cloudAddresses: [McdCloudAddress] = []
    @Published var cloudBadges: McdCloudBadgeSummary?
    @Published var cloudCoupons: [McdCloudCoupon] = []
    @Published var cloudMenuCategories: [McdCloudMenuCategory] = []
    @Published var cloudStatus: String?
    private var cloudGeneration = 0
    private var cloudOrderCursor = ""

    private var client: McdNativePayClient?
    private var session: McdOfficialSession?
    private var material: McdSigningMaterial?
    private var loginClient: McdLoginClient?
    private var pendingExternalOrder: (orderId: String, payId: String)?
    private var accountGeneration = 0
    private static let pendingExternalKey = "mcdPendingExternalOrderV1"

    private init() {
        activationAvailable = Bundle.main.url(forResource: "McdBootstrap", withExtension: "json") != nil
        if let saved = UserDefaults.standard.dictionary(forKey: Self.pendingExternalKey) as? [String: String],
           let orderId = saved["orderId"], let payId = saved["payId"],
           !orderId.isEmpty, !payId.isEmpty {
            pendingExternalOrder = (orderId, payId)
        }
    }

    private func persistPendingExternal(orderId: String, payId: String) {
        pendingExternalOrder = (orderId, payId)
        UserDefaults.standard.set(["orderId": orderId, "payId": payId], forKey: Self.pendingExternalKey)
    }

    private func clearPendingExternal() {
        pendingExternalOrder = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingExternalKey)
    }

    func loadConfiguration() async {
        do {
            guard let loadedMaterial = try McdKeychain.load(
                McdSigningMaterial.self, account: "signing-material"
            ) else {
                material = nil
                session = nil
                client = nil
                loginClient = nil
                configured = false
                isLoggedIn = false
                loginAvailable = false
                walletBalanceCents = nil
                clearCloudData()
                return
            }
            material = loadedMaterial
            let key = try? McdKeychain.load(McdLoginKeyMaterial.self, account: "login-key")
            let device = try? McdKeychain.load(McdLoginDeviceContext.self, account: "login-device")
            if let key, let device {
                do {
                    loginClient = try McdLoginClient(material: loadedMaterial, loginKey: key, device: device)
                    loginAvailable = true
                } catch {
                    loginClient = nil
                    loginAvailable = false
                    loginStatus = error.localizedDescription
                }
            } else {
                loginClient = nil
                loginAvailable = false
            }
            if let loadedSession = try McdKeychain.load(McdOfficialSession.self, account: "official-session") {
                session = loadedSession
                client = try McdNativePayClient(session: loadedSession, material: loadedMaterial)
                configured = true
                isLoggedIn = true
            } else {
                session = nil
                client = nil
                configured = false
                isLoggedIn = false
                walletBalanceCents = nil
                clearCloudData()
            }
        } catch {
            client = nil
            loginClient = nil
            configured = false
            isLoggedIn = false
            loginAvailable = false
            statusText = error.localizedDescription
        }
    }

    // MARK: - Provisioning

    func importProvisioning(_ json: String) async -> Bool {
        do {
            accountGeneration += 1
            clearCloudData()
            clearCloudCache()
            clearPendingExternal()
            guard let data = json.data(using: .utf8), !data.isEmpty else {
                provisioningMessage = "配置内容为空"
                return false
            }
            let bundle = try JSONDecoder().decode(McdProvisioningBundle.self, from: data)
            try McdKeychain.save(bundle.material, account: "signing-material")
            if let newSession = bundle.session {
                try McdKeychain.save(newSession, account: "official-session")
            }
            if let loginKeyHex = bundle.loginKeyHex {
                _ = try McdLoginCipher.key(fromHex: loginKeyHex)
                try McdKeychain.save(McdLoginKeyMaterial(keyHex: loginKeyHex), account: "login-key")
            }
            if let device = bundle.device {
                try McdKeychain.save(device, account: "login-device")
            }
            try? McdKeychain.delete(account: "mcd-native-refresh-claimed")
            await loadConfiguration()
            if configured || loginAvailable {
                provisioningMessage = configured
                    ? "已保存到本机 Keychain，官方账号已就绪"
                    : "已保存到本机 Keychain，官方账号登录已就绪"
                return true
            }
            provisioningMessage = "配置已写入，但仍缺少可用的支付或登录参数"
            return false
        } catch {
            provisioningMessage = "导入失败：配置格式不正确或字段不完整"
            return false
        }
    }

    /// Personal builds may carry AES-GCM sealed bootstrap data. The passphrase
    /// is never persisted; a successful activation writes only to Keychain.
    func activateBootstrap(passphrase: String) async -> Bool {
        let normalized = passphrase.uppercased().filter { $0.isLetter || $0.isNumber }
        guard !normalized.isEmpty else {
            provisioningMessage = "请输入激活码"
            return false
        }
        guard let url = Bundle.main.url(forResource: "McdBootstrap", withExtension: "json"),
              let raw = try? Data(contentsOf: url),
              let sealed = try? JSONDecoder().decode(McdSealedBootstrap.self, from: raw),
              sealed.v == 1, let combined = Data(base64Encoded: sealed.sealed) else {
            provisioningMessage = "此安装包不含激活数据"
            return false
        }
        do {
            let digest = SHA256.hash(data: Data(normalized.utf8))
            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: digest))
            guard let json = String(data: plain, encoding: .utf8) else {
                provisioningMessage = "激活数据格式不正确"
                return false
            }
            let ok = await importProvisioning(json)
            if ok {
                provisioningMessage = configured
                    ? "激活成功，官方账号已登录"
                    : "激活成功，官方账号登录已就绪"
            }
            return ok
        } catch {
            provisioningMessage = "激活码不正确或激活数据损坏"
            return false
        }
    }

    func clearProvisioning() async {
        accountGeneration += 1
        clearCloudCache()
        for account in ["signing-material", "official-session", "login-key", "login-device"] {
            try? McdKeychain.delete(account: account)
        }
        client = nil
        loginClient = nil
        session = nil
        material = nil
        clearPendingExternal()
        configured = false
        isLoggedIn = false
        loginAvailable = false
        smsRequested = false
        walletBalanceCents = nil
        clearCloudData()
        statusText = nil
        loginStatus = nil
        provisioningMessage = "本机配置已清除"
    }

    // MARK: - Official SMS account login

    func requestNativeSMS(phone: String) async -> Bool {
        guard !isRequestingSMS, !isLoggingIn else { return false }
        guard let loginClient else {
            loginStatus = "此安装包尚未就绪官方登录组件"
            return false
        }
        isRequestingSMS = true
        defer { isRequestingSMS = false }
        do {
            _ = try await loginClient.requestSMS(phone: phone)
            smsRequested = true
            loginStatus = "验证码短信已发送，请查看本人手机；验证码只提交一次"
            return true
        } catch {
            // A transport-unknown send may have reached the phone; the login
            // client deliberately retained it, so keep OTP entry available.
            if case McdLoginError.transportUnknown = error {
                smsRequested = true
            }
            loginStatus = error.localizedDescription
            return false
        }
    }

    func submitNativeSMS(phone: String, code: String) async -> Bool {
        guard !isLoggingIn else { return false }
        guard let loginClient else {
            loginStatus = "此安装包尚未就绪官方登录组件"
            return false
        }
        isLoggingIn = true
        defer { isLoggingIn = false }
        do {
            let result = try await loginClient.submitCode(code)
            accountGeneration += 1
            clearCloudData()
            clearCloudCache()
            try McdKeychain.save(result.session, account: "official-session")
            try? McdKeychain.delete(account: "mcd-native-refresh-claimed")
            await loadConfiguration()
            guard configured else {
                loginStatus = statusText ?? "登录已返回，但本机配置保存失败"
                return false
            }
            smsRequested = false
            loginStatus = "登录成功，官方账号会话已保存到本机 Keychain"
            return true
        } catch {
            loginStatus = error.localizedDescription
            return false
        }
    }

    /// Rotates the refresh credential at most once. A durable claim is written
    /// before the POST so an interrupted/ambiguous response cannot resend it.
    func refreshSession() async -> Bool {
        guard !isRefreshing else { return false }
        guard let current = session, let material else {
            loginStatus = "当前没有可刷新的官方会话"
            return false
        }
        guard let refresh = current.refreshToken, !refresh.isEmpty else {
            loginStatus = McdSessionRefreshError.refreshTokenMissing.localizedDescription
            return false
        }
        let defaults = UserDefaults.standard
        let claimKey = "mcd-native-refresh-claimed"
        let fingerprint = Self.digestHex(current.sid + "\n" + refresh)
        if defaults.string(forKey: claimKey) == fingerprint {
            loginStatus = "上次刷新结果不确定，旧刷新凭据不会再次提交；请用短信重新登录"
            return false
        }
        defaults.set(fingerprint, forKey: claimKey)
        let generation = accountGeneration
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let next = try await McdSessionRefresher(material: material).refresh(current)
            // A newer import/SMS login/clear wins over this older in-flight refresh.
            guard generation == accountGeneration else {
                defaults.removeObject(forKey: claimKey)
                return false
            }
            // Commit the rotated candidate before doing any other work.
            try McdKeychain.save(next, account: "official-session")
            session = next
            client = try McdNativePayClient(session: next, material: material)
            configured = true
            isLoggedIn = true
            defaults.removeObject(forKey: claimKey)
            loginStatus = "登录会话已安全续期"
            return true
        } catch {
            if generation == accountGeneration { loginStatus = error.localizedDescription }
            return false
        }
    }

    func refreshWalletBalance() async {
        guard !isCheckingBalance else { return }
        isCheckingBalance = true
        defer { isCheckingBalance = false }
        await fetchWalletBalance(allowRefresh: true)
    }

    private func fetchWalletBalance(allowRefresh: Bool) async {
        guard let client else { return }
        do {
            let cents = try await client.walletBalanceCents()
            walletBalanceCents = cents
            loginStatus = "官方账号在线，麦钱包余额 \(yuan(cents))"
        } catch McdNativePayError.sessionExpired where allowRefresh {
            loginStatus = "官方登录已过期，正在尝试刷新…"
            if await refreshSession() { await fetchWalletBalance(allowRefresh: false) }
        } catch {
            loginStatus = error.localizedDescription
        }
    }


    // MARK: - Cloud display data (login mode)

    func clearCloudData() {
        cloudGeneration += 1
        walletBalanceCents = nil
        cloudProfile = nil
        cloudOrders = []
        cloudOrderCursor = ""
        cloudOrderHasNext = false
        cloudOrderLoading = false
        cloudOrderLoaded = false
        cloudAddresses = []
        cloudBadges = nil
        cloudCoupons = []
        cloudMenuCategories = []
        cloudStatus = nil
    }

    /// Runs one read-only cloud call, refreshing an expired session once.
    /// Returns nil when not logged in or the call failed; the failure reason
    /// lands in cloudStatus and never clears already shown data.
    private func cloudCall<T>(_ operation: (McdNativePayClient) async throws -> T) async -> T? {
        guard let client else { return nil }
        let generation = accountGeneration
        let cloudGen = cloudGeneration
        do {
            let value = try await operation(client)
            return generation == accountGeneration && cloudGen == cloudGeneration ? value : nil
        } catch McdNativePayError.sessionExpired {
            guard await refreshSession(), generation == accountGeneration,
                  let refreshed = self.client else {
                if generation == accountGeneration {
                    cloudStatus = "官方登录已过期，请在登录模式里重新短信登录"
                    AppLog.log("cloud", "官方登录已过期")
                }
                return nil
            }
            do {
                let value = try await operation(refreshed)
                return generation == accountGeneration && cloudGen == cloudGeneration ? value : nil
            } catch {
                if generation == accountGeneration { cloudStatus = error.localizedDescription }
                AppLog.log("cloud", "云端请求失败：\(error.localizedDescription)")
                return nil
            }
        } catch {
            if generation == accountGeneration { cloudStatus = error.localizedDescription }
                AppLog.log("cloud", "云端请求失败：\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Cloud local cache
    //
    // 本 App 与官方 App 是单会话，登录会把官方 App 挤下线，所以云端展示
    // 数据尽量走本地缓存、少发请求。TTL 按实时性分档：
    // 资料 6 小时、徽章 24 小时（变化慢）；
    // 地址 6 小时（下单要用，不能太旧，改地址后靠强制刷新）；
    // 优惠券 30 分钟、订单第一页 30 分钟（状态会变）；
    // 菜单补全 30 分钟且按餐厅+日期+时段+堂食外卖分开存（价格/售罄实时性高）。
    // 缓存只存展示数据，不存会话/Token；退出登录/换账号清缓存，
    // 关开关只清内存不清缓存。钱包余额是钱，不缓存。

    private struct CloudCacheEntry<T: Codable>: Codable {
        let savedAt: Date
        let value: T
    }

    private var cloudCacheDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudCache", isDirectory: true)
    }

    private func cloudCacheRead<T: Codable>(_ type: T.Type, key: String, ttl: TimeInterval, label: String) -> T? {
        // 没登录时不读缓存，避免退出后旧账号数据又冒出来
        guard client != nil else { return nil }
        let file = cloudCacheDirectory.appendingPathComponent(key + ".json")
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(CloudCacheEntry<T>.self, from: data) else {
            return nil
        }
        let age = Date().timeIntervalSince(entry.savedAt)
        if age <= ttl {
            AppLog.log("cloud", "\(label)缓存命中，\(Int(age / 60)) 分钟前")
            return entry.value
        }
        AppLog.log("cloud", "\(label)缓存过期，重新读取")
        return nil
    }

    private func cloudCacheWrite<T: Codable>(_ value: T, key: String) {
        let dir = cloudCacheDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(CloudCacheEntry(savedAt: Date(), value: value)) {
            try? data.write(to: dir.appendingPathComponent(key + ".json"), options: .atomic)
        }
    }

    func clearCloudCache() {
        try? FileManager.default.removeItem(at: cloudCacheDirectory)
        AppLog.log("cloud", "云端缓存已清除")
    }

    func loadCloudProfile(force: Bool = false) async {
        if !force, let cached = cloudCacheRead(
            McdCloudProfile.self, key: "profile", ttl: 6 * 3600, label: "资料") {
            cloudProfile = cached
            return
        }
        if let profile = await cloudCall({ try await $0.cloudProfile() }) {
            cloudProfile = profile
            cloudCacheWrite(profile, key: "profile")
            AppLog.log("cloud", "资料读取成功")
        }
    }

    func loadCloudOrders(reset: Bool, force: Bool = false) async {
        guard !cloudOrderLoading else { return }
        if reset {
            cloudOrderCursor = ""
            cloudOrderHasNext = false
            cloudOrderLoaded = false
        } else if cloudOrderLoaded && !cloudOrderHasNext {
            return
        }
        // 只缓存第一页；翻页永远走网络
        if reset, !force, let cached = cloudCacheRead(
            McdCloudOrderPage.self, key: "orders-first-page", ttl: 30 * 60, label: "订单") {
            cloudOrders = cached.orders
            cloudOrderCursor = cached.nextCursor
            cloudOrderHasNext = cached.hasNext && !cached.nextCursor.isEmpty && !cached.orders.isEmpty
            cloudOrderLoaded = true
            return
        }
        cloudOrderLoading = true
        defer { cloudOrderLoading = false }
        let cursor = cloudOrderCursor
        guard let page = await cloudCall({ try await $0.cloudOrderPage(cursor: cursor) }) else { return }
        if reset || cursor.isEmpty {
            cloudOrders = page.orders
            cloudCacheWrite(page, key: "orders-first-page")
        } else {
            let known = Set(cloudOrders.map(\.orderId))
            cloudOrders += page.orders.filter { !known.contains($0.orderId) }
        }
        cloudOrderCursor = page.nextCursor
        cloudOrderHasNext = page.hasNext && !page.nextCursor.isEmpty && page.nextCursor != cursor && !page.orders.isEmpty
        cloudOrderLoaded = true
        AppLog.log("cloud", "订单读取成功，本页 \(page.orders.count) 单，还有下一页 \(cloudOrderHasNext)")
    }

    func loadCloudAddresses(force: Bool = false) async {
        if !force, let cached = cloudCacheRead(
            [McdCloudAddress].self, key: "addresses", ttl: 6 * 3600, label: "地址") {
            cloudAddresses = cached
            return
        }
        if let addresses = await cloudCall({ try await $0.cloudAddresses() }) {
            cloudAddresses = addresses
            cloudCacheWrite(addresses, key: "addresses")
            AppLog.log("cloud", "地址读取成功，\(addresses.count) 个")
        }
    }

    /// 真修改云端地址。成功返回 nil 并强制刷新地址缓存；
    /// 失败返回错误文案，不假装成功。日志只记成败，不记地址内容。
    func updateCloudAddress(
        original: McdCloudAddress,
        fullName: String,
        gender: Int,
        detail: String,
        tags: String
    ) async -> String? {
        guard configured else { return "官方账号未登录" }
        cloudStatus = nil
        let done = await cloudCall { client -> Bool in
            try await client.updateCloudAddress(
                original: original, fullName: fullName,
                gender: gender, detail: detail, tags: tags)
            return true
        }
        guard done == true else {
            AppLog.log("cloud", "地址修改失败")
            return cloudStatus ?? "修改地址失败，请稍后再试"
        }
        AppLog.log("cloud", "地址修改成功")
        await loadCloudAddresses(force: true)
        return nil
    }

    /// 真删除云端地址。成功返回 nil 并强制刷新地址缓存；失败返回错误文案。
    func deleteCloudAddress(id: String) async -> String? {
        guard configured else { return "官方账号未登录" }
        cloudStatus = nil
        let done = await cloudCall { client -> Bool in
            try await client.deleteCloudAddress(id: id)
            return true
        }
        guard done == true else {
            AppLog.log("cloud", "地址删除失败")
            return cloudStatus ?? "删除地址失败，请稍后再试"
        }
        AppLog.log("cloud", "地址删除成功")
        await loadCloudAddresses(force: true)
        return nil
    }

    func loadCloudBadges(force: Bool = false) async {
        if !force, let cached = cloudCacheRead(
            McdCloudBadgeSummary.self, key: "badges", ttl: 24 * 3600, label: "徽章") {
            cloudBadges = cached
            return
        }
        if let badges = await cloudCall({ try await $0.cloudBadges() }) {
            cloudBadges = badges
            cloudCacheWrite(badges, key: "badges")
            AppLog.log("cloud", "徽章读取成功，已点亮 \(badges.activatedCount)/\(badges.totalCount)")
        }
    }

    func loadCloudCoupons(force: Bool = false) async {
        if !force, let cached = cloudCacheRead(
            [McdCloudCoupon].self, key: "coupons", ttl: 30 * 60, label: "优惠券") {
            cloudCoupons = cached
            return
        }
        if let coupons = await cloudCall({ try await $0.cloudCoupons() }) {
            cloudCoupons = coupons
            cloudCacheWrite(coupons, key: "coupons")
            AppLog.log("cloud", "优惠券读取成功，\(coupons.count) 张")
        }
    }


    func loadCloudMenu(storeCode: String, date: String, time: String, dayPartCode: Int, orderType: Int, force: Bool = false) async {
        // 菜单实时性高：30 分钟，且按餐厅+日期+时段+堂食外卖分开缓存
        let key = "menu-\(storeCode)-\(date)-\(dayPartCode)-\(orderType)"
        if !force, let cached = cloudCacheRead(
            [McdCloudMenuCategory].self, key: key, ttl: 30 * 60, label: "菜单补全") {
            cloudMenuCategories = cached
            return
        }
        cloudMenuCategories = []
        if let categories = await cloudCall({
            try await $0.cloudMenu(
                storeCode: storeCode, date: date, time: time,
                dayPartCode: dayPartCode, orderType: orderType
            )
        }) {
            cloudMenuCategories = categories
            cloudCacheWrite(categories, key: key)
            AppLog.log("cloud", "菜单补全读取成功，\(categories.count) 个分类")
        }
    }

    // MARK: - Stored-value McWallet payment

    func pay(orderId: String, payId: String, expectedAmountCents: Int? = nil) async {
        guard !isPaying else { return }
        guard client != nil else {
            statusText = "请先登录麦当劳官方账号"
            return
        }
        isPaying = true
        defer { isPaying = false }
        await performWalletPay(orderId: orderId, payId: payId, expectedAmountCents: expectedAmountCents, allowRefresh: true)
    }

    private func performWalletPay(orderId: String, payId: String, expectedAmountCents: Int?, allowRefresh: Bool) async {
        guard let client else { return }
        var resolvedPayId = payId
        if resolvedPayId.isEmpty {
            statusText = "正在从官方订单读取收银台编号…"
            do {
                resolvedPayId = try await client.resolvePayId(orderId: orderId)
            } catch McdNativePayError.sessionExpired where allowRefresh {
                if await refreshSession() {
                    await performWalletPay(orderId: orderId, payId: payId, expectedAmountCents: expectedAmountCents, allowRefresh: false)
                } else {
                    statusText = loginStatus ?? "登录已过期，请重新登录"
                }
                return
            } catch {
                statusText = error.localizedDescription
                return
            }
        }
        statusText = "正在核对订单、收银台和麦钱包余额…"
        do {
            let outcome = try await client.pay(
                orderId: orderId, payId: resolvedPayId, expectedAmountCents: expectedAmountCents
            )
            showOutcome(outcome)
        } catch McdNativePayError.sessionExpired where allowRefresh {
            statusText = "登录已过期，正在刷新会话…"
            if await refreshSession() {
                await performWalletPay(orderId: orderId, payId: resolvedPayId, expectedAmountCents: expectedAmountCents, allowRefresh: false)
            } else {
                statusText = loginStatus ?? "登录已过期，请重新登录"
            }
        } catch {
            statusText = error.localizedDescription
        }
    }

    private func showOutcome(_ outcome: McdNativePaymentOutcome) {
        switch outcome {
        case .paid(let amountCents, let walletDeltaCents):
            statusText = "麦钱包支付成功：\(yuan(amountCents))，余额减少 \(yuan(walletDeltaCents))"
            walletBalanceCents = max(0, (walletBalanceCents ?? (walletDeltaCents + amountCents)) - walletDeltaCents)
            refreshToken += 1
        case .officialPaidButNotReconciled:
            statusText = "官方收银台显示已支付；请刷新官方订单确认，不要重复支付"
            refreshToken += 1
        case .pending(let orderStatus, let cashierStatus, let cents):
            statusText = "支付结果确认中（订单：\(orderStatus ?? "-")，收银台：\(cashierStatus ?? "-")）。不要重复支付，稍后刷新订单。"
            if let cents { walletBalanceCents = cents }
            refreshToken += 1
        case .officialVerificationRequired:
            statusText = "官方要求支付密码或风险验证，本次未发起扣款。请用下方官方 App 完成。"
        case .unknown(let reason):
            statusText = "结果未知：\(reason)"
            refreshToken += 1
        }
    }

    // MARK: - External Alipay prepared by the official cashier

    func payWithAlipay(orderId: String, payId: String) async {
        guard !isPaying else { return }
        guard client != nil else {
            statusText = "请先登录麦当劳官方账号"
            return
        }
        isPaying = true
        defer { isPaying = false }
        await performExternal(orderId: orderId, payId: payId, allowRefresh: true)
    }

    private func performExternal(orderId: String, payId: String, allowRefresh: Bool) async {
        guard let client else { return }
        var resolvedPayId = payId
        if resolvedPayId.isEmpty {
            statusText = "正在从官方订单读取收银台编号…"
            do {
                resolvedPayId = try await client.resolvePayId(orderId: orderId)
            } catch McdNativePayError.sessionExpired where allowRefresh {
                if await refreshSession() {
                    await performExternal(orderId: orderId, payId: payId, allowRefresh: false)
                } else {
                    statusText = loginStatus ?? "登录已过期，请重新登录"
                }
                return
            } catch {
                statusText = error.localizedDescription
                return
            }
        }
        statusText = "正在向官方收银台准备支付宝订单…"
        do {
            let instruction = try await client.beginExternalPayment(
                orderId: orderId, payId: resolvedPayId, channel: .alipay
            )
            switch instruction {
            case .alipay(let payload):
                // Persist before leaving the app so a cold return can still
                // reconcile the original order and never prepare a second one.
                persistPendingExternal(orderId: orderId, payId: resolvedPayId)
                statusText = "正在打开支付宝，请在支付宝中确认付款…"
                McdAlipayLauncher.pay(orderInfo: payload.orderInfo)
            case .wechat:
                statusText = "当前版本未启用微信支付，请使用支付宝或官方 App"
            case .officialVerificationRequired:
                statusText = "官方要求支付密码或风险验证，本次未启动支付宝付款。请用下方官方 App 完成。"
            case .alreadyAttempted(let outcome):
                showExternalOutcome(outcome, sdkStatus: nil)
            case .unknown(let reason):
                statusText = "结果未知：\(reason)。请只读查询官方订单，不要重复付款。"
            }
        } catch McdNativePayError.sessionExpired where allowRefresh {
            statusText = "登录已过期，正在刷新会话…"
            if await refreshSession() {
                await performExternal(orderId: orderId, payId: resolvedPayId, allowRefresh: false)
            } else {
                statusText = loginStatus ?? "登录已过期，请重新登录"
            }
        } catch {
            statusText = error.localizedDescription
        }
    }

    func receiveAlipayResult(status: String, memo: String?) {
        guard let pending = pendingExternalOrder else { return }
        clearPendingExternal()
        Task { await reconcileExternal(orderId: pending.orderId, payId: pending.payId, sdkStatus: status) }
    }

    private func reconcileExternal(orderId: String, payId: String, sdkStatus: String) async {
        guard let client else {
            statusText = "支付宝已返回（状态 \(sdkStatus)），请刷新官方订单核对，不要重复付款"
            return
        }
        isReconcilingExternal = true
        defer { isReconcilingExternal = false }
        statusText = sdkStatus == "9000" ? "支付宝返回成功，正在向官方收银台核对…" : "正在核对官方订单状态…"
        var outcome = await client.reconcileRemembered(orderId: orderId, payId: payId)
        for delay in [0.8, 1.5, 2.5] {
            guard let current = outcome else { break }
            if case .pending = current {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                outcome = await client.reconcileRemembered(orderId: orderId, payId: payId)
            } else {
                break
            }
        }
        guard let outcome else {
            statusText = "没有找到本机支付记录，请直接查看官方订单，不要重复付款"
            return
        }
        showExternalOutcome(outcome, sdkStatus: sdkStatus)
    }

    private func showExternalOutcome(_ outcome: McdNativePaymentOutcome, sdkStatus: String?) {
        switch outcome {
        case .paid(let amount, let delta):
            statusText = "支付成功：\(yuan(amount))，钱包余额减少 \(yuan(delta))"
            refreshToken += 1
        case .officialPaidButNotReconciled:
            statusText = "付款成功：官方收银台已确认订单已支付。"
            refreshToken += 1
        case .pending(let orderStatus, let cashierStatus, let cents):
            if let cents { walletBalanceCents = cents }
            switch sdkStatus {
            case "9000":
                statusText = "支付宝提示支付成功，但官方收银台尚未确认（\(cashierStatus ?? "-")）。请勿重复付款，稍后刷新官方订单。"
                refreshToken += 1
            case "6001":
                statusText = "已取消支付宝付款，本应用没有完成扣款。订单仍可在官方 App 继续支付。"
            case "8000", "6004", "8003":
                statusText = "支付宝正在处理付款，官方状态确认中（\(cashierStatus ?? "-")）。请勿重复付款，稍后刷新订单。"
                refreshToken += 1
            default:
                statusText = "付款未完成或结果待确认（支付宝状态 \(sdkStatus ?? "-")，收银台 \(cashierStatus ?? "-")）。请到官方订单核对，不要重复付款。"
                refreshToken += 1
            }
        case .officialVerificationRequired:
            statusText = "官方要求额外安全验证，请打开下方官方 App 继续。"
        case .unknown(let reason):
            statusText = "结果待确认：\(reason)"
            refreshToken += 1
        }
    }

    // MARK: - Formatting

    private static func digestHex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func yuan(_ cents: Int) -> String {
        String(format: "¥%.2f", Double(cents) / 100.0)
    }
}

/// Owner-only manual fallback. Normal personal installs use the sealed
/// bootstrap and official SMS login screens instead.
struct McdNativePayProvisioningView: View {
    @ObservedObject var wallet: McdNativeWalletBridge
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("仅用于本人设备。配置只写入 App 自己的 Keychain，不上传、不打印。请勿分享配置文件。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("本机配置 JSON") {
                    Button("从剪贴板粘贴") {
                        if let value = UIPasteboard.general.string, !value.isEmpty {
                            text = value
                            message = "已读取剪贴板内容"
                        } else {
                            message = "剪贴板里没有文本"
                        }
                    }
                    TextEditor(text: $text)
                        .font(.system(.caption, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 190)
                }
                Section {
                    Button("保存到本机 Keychain") {
                        Task {
                            let ok = await wallet.importProvisioning(text)
                            message = wallet.provisioningMessage
                            if ok { text = "" }
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("清除本机配置", role: .destructive) {
                        Task {
                            await wallet.clearProvisioning()
                            text = ""
                            message = wallet.provisioningMessage
                        }
                    }
                }
                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(wallet.configured ? Color.green : Color.secondary)
                    }
                }
            }
            .navigationTitle("本机支付配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
