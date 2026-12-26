import SwiftUI

/// Login-mode switches. Each one decides whether the matching official
/// account data is read and shown in the existing pages; turning a switch
/// off keeps the original MCP/local behaviour and layout untouched.
enum LoginMode {
    static let ordersKey = "loginModeCloudOrders"
    static let profileKey = "loginModeCloudProfile"
    static let addressesKey = "loginModeCloudAddresses"
    static let menuKey = "loginModeCloudMenu"
    static let couponsKey = "loginModeCloudCoupons"
    static let badgesKey = "loginModeCloudBadges"
    static let favoritesKey = "loginModeCloudFavorites"
    static let walletKey = "loginModeCloudWallet"

    static func enabled(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? false
    }
}

struct LoginModeView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var wallet = McdNativeWalletBridge.shared
    @AppStorage(LoginMode.ordersKey) private var cloudOrders = false
    @AppStorage(LoginMode.profileKey) private var cloudProfile = false
    @AppStorage(LoginMode.addressesKey) private var cloudAddresses = false
    @AppStorage(LoginMode.menuKey) private var cloudMenu = false
    @AppStorage(LoginMode.couponsKey) private var cloudCoupons = false
    @AppStorage(LoginMode.badgesKey) private var cloudBadges = false
    @AppStorage(LoginMode.favoritesKey) private var cloudFavorites = false
    @AppStorage(LoginMode.walletKey) private var cloudWallet = false
    @State private var refreshing = false

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    McdNativeAccountView(wallet: wallet)
                } label: {
                    Label("官方账号登录", systemImage: "person.badge.key")
                }
                Text(wallet.configured ? "官方账号已登录，会话保存在本机。" : wallet.loginAvailable ? "官方登录组件已就绪，点上方进入登录。" : wallet.activationAvailable ? "点上方输入一次激活码即可启用官方登录。" : "点上方查看官方账号状态。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("麦当劳官方账号")
            }

            Section {
                Toggle("云端订单", isOn: $cloudOrders)
                    .onChange(of: cloudOrders) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("头像、昵称和积分", isOn: $cloudProfile)
                    .onChange(of: cloudProfile) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("收货地址", isOn: $cloudAddresses)
                    .onChange(of: cloudAddresses) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("菜单补全", isOn: $cloudMenu)
                    .onChange(of: cloudMenu) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("优惠券", isOn: $cloudCoupons)
                    .onChange(of: cloudCoupons) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("徽章", isOn: $cloudBadges)
                    .onChange(of: cloudBadges) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("收藏餐厅", isOn: $cloudFavorites)
                    .onChange(of: cloudFavorites) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
                Toggle("麦钱包余额", isOn: $cloudWallet)
                    .onChange(of: cloudWallet) { _, on in if on { Task { await refreshCloudData() } } else { clearCloud() } }
            } header: {
                Text("读取登录数据")
            } footer: {
                Text("登录模式还在测试中，开关默认关闭，不影响原来的 MCP 模式。想试哪项就打开哪项；关掉就走原来的 MCP 和本地数据，页面布局不变。云端订单能看到最近一年的订单，不再只限最近十单；菜单补全用官方菜单补 MCP 里没有的餐品和图片。")
            }

            if wallet.configured {
                Section("已读取的数据") {
                    if cloudProfile, let profile = wallet.cloudProfile {
                        LabeledContent("昵称", value: profile.nickname.isEmpty ? "--" : profile.nickname)
                        LabeledContent("积分", value: profile.pointsText.isEmpty ? "--" : profile.pointsText)
                        if !profile.identityName.isEmpty {
                            LabeledContent("会员身份", value: profile.identityName)
                        }
                    }
                    if cloudWallet, let cents = wallet.walletBalanceCents {
                        LabeledContent("麦钱包余额", value: String(format: "¥%.2f", Double(cents) / 100.0))
                    }
                    if cloudOrders {
                        LabeledContent("云端订单", value: wallet.cloudOrderLoaded ? "已加载 \(wallet.cloudOrders.count) 单" : "打开订单页加载")
                    }
                    if cloudAddresses {
                        LabeledContent("收货地址", value: "\(wallet.cloudAddresses.count) 个")
                    }
                    if cloudCoupons {
                        LabeledContent("优惠券", value: "\(wallet.cloudCoupons.count) 张")
                    }
                    if cloudFavorites {
                        LabeledContent("收藏餐厅", value: "\(wallet.cloudFavorites.count) 家")
                    }
                    if cloudBadges, let badges = wallet.cloudBadges {
                        LabeledContent("徽章", value: "已点亮 \(badges.activatedCount)/\(badges.totalCount)")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(badges.badges.filter(\.unlocked).prefix(12)) { badge in
                                    VStack(spacing: 4) {
                                        AsyncImage(url: URL(string: badge.imageURL)) { image in
                                            image.resizable().scaledToFit()
                                        } placeholder: {
                                            Image(systemName: "rosette").foregroundStyle(.secondary)
                                        }
                                        .frame(width: 52, height: 52)
                                        Text(badge.name)
                                            .font(.caption2)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 64)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    Button {
                        refreshing = true
                        Task {
                            await refreshCloudData(force: true)
                            refreshing = false
                        }
                    } label: {
                        HStack {
                            if refreshing { ProgressView() }
                            Text(refreshing ? "读取中…" : "重新读取")
                        }
                    }
                    .disabled(refreshing)
                    if let status = wallet.cloudStatus {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("登录模式")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await wallet.loadConfiguration()
            await refreshCloudData()
        }
    }

    private func refreshCloudData(force: Bool = false) async {
        guard wallet.configured else { return }
        if cloudProfile { await wallet.loadCloudProfile(force: force) }
        if cloudWallet { await wallet.refreshWalletBalance() }
        if cloudAddresses { await wallet.loadCloudAddresses(force: force) }
        if cloudCoupons { await wallet.loadCloudCoupons(force: force) }
        if cloudBadges { await wallet.loadCloudBadges(force: force) }
        if cloudFavorites { await wallet.loadCloudFavorites(latitude: nil, longitude: nil, force: force) }
    }

    /// 关掉任一开关立刻清掉已读的云端数据并按原路径刷新，不留旧显示。
    private func clearCloud() {
        wallet.clearCloudData()
        store.loadOrders()
        Task { await store.loadAddresses() }
        store.loadMenu()
        store.stores = store.stores.map { var s = $0; s.isFavorite = false; return s }
    }
}
