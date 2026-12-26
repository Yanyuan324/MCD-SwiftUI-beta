import SwiftUI

struct MyCoupon: Identifiable {
    let id: String
    let name: String
    let desc: String
    let usableTime: String
    let expireTime: String
    let image: String
    let statusText: String
    let typeText: String
    var groupKey: String { [name, desc, usableTime, expireTime, image, statusText, typeText].joined(separator: "|") }
}

struct MyCouponsView: View {
    @EnvironmentObject var store: AppStore
    @State private var coupons: [MyCoupon] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var expanded: Set<String> = []
    @State private var previewImage: String?
    @State private var typeFilter = "全部"
    @State private var detailCoupon: MyCoupon?

    var groups: [(key: String, items: [MyCoupon])] {
        let filtered = typeFilter == "全部" ? coupons : coupons.filter { $0.typeText == typeFilter }
        var order: [String] = []
        var map: [String: [MyCoupon]] = [:]
        for c in filtered {
            if map[c.groupKey] == nil { order.append(c.groupKey) }
            map[c.groupKey, default: []].append(c)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    func timeText(_ item: JSONValue, keys: [String]) -> String {
        let v = item.str(keys)
        if let n = Double(v), n > 1_000_000_000 {
            let seconds = n > 10_000_000_000 ? n / 1000 : n
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.string(from: Date(timeIntervalSince1970: seconds))
        }
        return v
    }

    func parse(_ r: JSONValue) -> [MyCoupon] {
        var out: [MyCoupon] = []
        var seenIds = Set<String>()
        for arr in findArrays(r) {
            for (i, item) in arr.enumerated() {
                let name = item.str(["couponName", "name", "title", "prizeName"])
                guard !name.isEmpty else { continue }
                let rawId = item.str(["couponId", "id", "userCouponId", "couponCode", "code", "serialNo"])
                let uid = rawId.isEmpty ? "\(name)-\(arr.count)-\(i)-\(out.count)" : rawId
                guard !seenIds.contains(uid) else { continue }
                seenIds.insert(uid)
                let begin = timeText(item, keys: ["validStartTime", "beginTime", "startTime", "usableStartTime", "effectiveTime", "startDate"])
                let end = timeText(item, keys: ["validEndTime", "endTime", "expireTime", "expiryTime", "usableEndTime", "invalidTime", "endDate", "deadline"])
                var usable = item.str(["usableTimeText", "validText", "timeText", "useTimeText"])
                if usable.isEmpty && (!begin.isEmpty || !end.isEmpty) {
                    usable = begin.isEmpty ? "至 \(end)" : (end.isEmpty ? "\(begin) 起" : "\(begin) 至 \(end)")
                }
                let typeRaw = item.str(["couponTypeText", "couponType", "typeText", "type", "useTypeText", "channelText", "sceneText"])
                let joined = name + item.str(["description", "desc", "subTitle", "subtitle", "ruleText", "useRule", "remark", "couponDesc"]) + typeRaw
                let couponType: String
                if joined.contains("麦乐送") || joined.contains("外卖") || joined.contains("配送") {
                    couponType = "外卖券"
                } else if joined.contains("到店") || joined.contains("堂食") || joined.contains("自取") || joined.contains("取餐") {
                    couponType = "到店券"
                } else if joined.contains("立减") || joined.contains("满减") || joined.contains("减") {
                    couponType = "立减券"
                } else {
                    couponType = "通用券"
                }
                out.append(MyCoupon(
                    id: uid,
                    name: name,
                    desc: item.str(["description", "desc", "subTitle", "subtitle", "ruleText", "useRule", "remark", "couponDesc"]),
                    usableTime: usable,
                    expireTime: end,
                    image: {
                        let direct = item.str(["imageUrl", "image", "imageURL", "imgUrl", "imgURL", "picUrl", "picURL",
                                               "picture", "pictureUrl", "photo", "photoUrl", "thumbnail", "thumbnailUrl",
                                               "icon", "iconUrl", "cover", "coverUrl", "couponImage", "couponImageUrl",
                                               "mainImage", "mainImageUrl"])
                        return direct.isEmpty ? findImageURL(item) : direct
                    }(),
                    statusText: item.str(["statusText", "status", "useStatusText"]),
                    typeText: couponType
                ))
            }
        }
        return out
    }

    func load() {
        guard !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let r = try await store.client.callTool(token: store.token, name: "query-my-coupons", arguments: [:])
                coupons = parse(r)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func displayImage(_ c: MyCoupon) -> String {
        c.image.isEmpty ? store.menuImage(forCoupon: c.name, desc: c.desc) : c.image
    }

    @ViewBuilder
    func couponRow(_ c: MyCoupon, count: Int, isGroup: Bool, isExpanded: Bool) -> some View {
        HStack(spacing: 12) {
            if !displayImage(c).isEmpty {
                Button { previewImage = displayImage(c) } label: {
                    ProductImageView(image: displayImage(c), size: 56)
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(c.name).font(.subheadline.bold())
                    Text(c.typeText)
                        .font(.caption.bold())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                    if isGroup {
                        Text("×\(count)")
                            .font(.caption.bold())
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color(red: 1, green: 0.78, blue: 0), in: Capsule())
                    }
                }
                if !c.desc.isEmpty {
                    Text(c.desc).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !c.usableTime.isEmpty {
                    Text("可用时间：\(c.usableTime)").font(.caption).foregroundStyle(.secondary)
                }
                if !c.expireTime.isEmpty {
                    Text("到期时间：\(c.expireTime)").font(.caption).foregroundStyle(.orange)
                }
                if !c.statusText.isEmpty && c.statusText != "请求成功" {
                    Text(c.statusText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isGroup {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    var body: some View {
        List {
            Section {
                Picker("类型", selection: $typeFilter) {
                    ForEach(["全部", "立减券", "到店券", "外卖券"], id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            if loading && coupons.isEmpty {
                HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
            } else if coupons.isEmpty {
                Text(typeFilter == "全部" ? "暂无优惠券" : "暂无\(typeFilter)").foregroundStyle(.secondary)
            } else {
                ForEach(groups, id: \.key) { group in
                    if group.items.count == 1, let c = group.items.first {
                        couponRow(c, count: 1, isGroup: false, isExpanded: false)
                            .onTapGesture { detailCoupon = c }
                    } else if let first = group.items.first {
                        couponRow(first, count: group.items.count, isGroup: true, isExpanded: expanded.contains(group.key))
                            .onTapGesture {
                                if expanded.contains(group.key) {
                                    expanded.remove(group.key)
                                } else {
                                    expanded.insert(group.key)
                                }
                            }
                        if expanded.contains(group.key) {
                            ForEach(Array(group.items.enumerated()), id: \.offset) { i, c in
                                HStack(spacing: 8) {
                                    Text("第 \(i + 1) 张").font(.caption).foregroundStyle(.secondary)
                                    couponRow(c, count: 1, isGroup: false, isExpanded: false)
                                }
                                .padding(.leading, 16)
                                .contentShape(Rectangle())
                                .onTapGesture { detailCoupon = c }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("我的优惠券")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { load() }
        }
        .onAppear { load() }
        .sheet(item: $detailCoupon) { c in
            CouponDetailView(coupon: c)
                .environmentObject(store)
        }
        .sheet(isPresented: Binding(
            get: { previewImage != nil },
            set: { if !$0 { previewImage = nil } }
        )) {
            VStack(spacing: 16) {
                if let img = previewImage {
                    ProductImageView(image: img, size: 320)
                }
                Button("关闭") { previewImage = nil }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1, green: 0.78, blue: 0))
                    .foregroundStyle(.black)
            }
            .padding()
            .presentationDetents([.medium, .large])
        }
        .alert("提示", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }
}

struct CouponDetailView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    let coupon: MyCoupon

    var useTitle: String {
        switch coupon.typeText {
        case "到店券": return "去堂食点餐用券"
        case "外卖券": return "去麦乐送用券"
        default: return "去点餐用券"
        }
    }

    func useCoupon() {
        switch coupon.typeText {
        case "到店券":
            if store.isDelivery { store.switchToPickup() }
            store.selectedTab = 0
        case "外卖券":
            store.selectedTab = 0
            if let addr = store.selectedAddress {
                Task { _ = await store.selectDeliveryAddress(addr) }
            }
        default:
            store.selectedTab = 0
        }
        dismiss()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let img = coupon.image.isEmpty
                        ? store.menuImage(forCoupon: coupon.name, desc: coupon.desc) : coupon.image
                    if !img.isEmpty {
                        HStack {
                            Spacer()
                            ProductImageView(image: img, size: 220)
                            Spacer()
                        }
                    }
                    HStack(spacing: 8) {
                        Text(coupon.name).font(.title3.bold())
                        Text(coupon.typeText)
                            .font(.caption.bold())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    if !coupon.desc.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("使用说明").font(.headline)
                            Text(coupon.desc).foregroundStyle(.secondary)
                        }
                    }
                    if !coupon.usableTime.isEmpty {
                        Text("可用时间：\(coupon.usableTime)").foregroundStyle(.secondary)
                    }
                    if !coupon.expireTime.isEmpty {
                        Text("到期时间：\(coupon.expireTime)").foregroundStyle(.orange)
                    }
                    if !coupon.statusText.isEmpty && coupon.statusText != "请求成功" {
                        Text(coupon.statusText).foregroundStyle(.secondary)
                    }
                    if coupon.typeText == "外卖券" && store.selectedAddress == nil {
                        Text("还没选配送地址，点使用后在点餐页选外卖和地址。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            Button {
                useCoupon()
            } label: {
                Text(useTitle).bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 1, green: 0.78, blue: 0))
            .foregroundStyle(.black)
            .padding()
        }
        .presentationDetents([.medium, .large])
    }
}
