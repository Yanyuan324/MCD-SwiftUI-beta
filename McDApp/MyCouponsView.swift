import SwiftUI

struct MyCoupon: Identifiable {
    let id: String
    let name: String
    let desc: String
    let usableTime: String
    let expireTime: String
    let image: String
    let statusText: String
    var groupKey: String { [name, desc, usableTime, expireTime, image, statusText].joined(separator: "|") }
}

struct MyCouponsView: View {
    @EnvironmentObject var store: AppStore
    @State private var coupons: [MyCoupon] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var expanded: Set<String> = []
    @State private var previewImage: String?

    var groups: [(key: String, items: [MyCoupon])] {
        var order: [String] = []
        var map: [String: [MyCoupon]] = [:]
        for c in coupons {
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
                out.append(MyCoupon(
                    id: uid,
                    name: name,
                    desc: item.str(["description", "desc", "subTitle", "subtitle", "ruleText", "useRule", "remark", "couponDesc"]),
                    usableTime: usable,
                    expireTime: end,
                    image: item.str(["imageUrl", "image", "imgUrl", "picUrl", "icon", "cover", "couponImage"]),
                    statusText: item.str(["statusText", "status", "useStatusText"])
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

    @ViewBuilder
    func couponRow(_ c: MyCoupon, count: Int, isGroup: Bool, isExpanded: Bool) -> some View {
        HStack(spacing: 12) {
            if !c.image.isEmpty {
                Button { previewImage = c.image } label: {
                    ProductImageView(image: c.image, size: 56)
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(c.name).font(.subheadline.bold())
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
            if loading && coupons.isEmpty {
                HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
            } else if coupons.isEmpty {
                Text("暂无优惠券").foregroundStyle(.secondary)
            } else {
                ForEach(groups, id: \.key) { group in
                    if group.items.count == 1, let c = group.items.first {
                        couponRow(c, count: 1, isGroup: false, isExpanded: false)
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
