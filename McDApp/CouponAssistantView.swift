import SwiftUI

struct ClaimableCouponItem: Identifiable {
    let id: String
    let name: String
    let desc: String
    let timeText: String
    let image: String
    let statusText: String
}

struct CouponAssistantView: View {
    @EnvironmentObject var store: AppStore
    @State private var coupons: [ClaimableCouponItem] = []
    @State private var loading = false
    @State private var claiming = false
    @State private var resultText: String?
    @State private var errorText: String?
    @State private var detailItem: ClaimableCouponItem?
    @AppStorage("couponBigCard") private var couponBigCard = true

    func parseItems(_ r: JSONValue) -> [ClaimableCouponItem] {
        var seen = Set<String>()
        var out: [ClaimableCouponItem] = []
        for arr in findArrays(r) {
            for (i, item) in arr.enumerated() {
                let name = item.str(["couponName", "name", "title", "prizeName"])
                guard !name.isEmpty else { continue }
                let rawId = item.str(["couponId", "id", "code", "couponCode"])
                let key = rawId.isEmpty ? name : rawId
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                let desc = item.str(["description", "desc", "subTitle", "subtitle", "ruleText", "useRule", "remark"])
                let couponTimes = CouponFieldSupport.times(item, desc: desc)
                let time = couponTimes.usable
                out.append(ClaimableCouponItem(
                    id: "\(key)-\(i)",
                    name: name,
                    desc: desc,
                    timeText: time,
                    image: {
                        let direct = item.str(["imageUrl", "image", "imageURL", "imgUrl", "imgURL", "picUrl", "picURL",
                                               "picture", "pictureUrl", "photo", "photoUrl", "thumbnail", "thumbnailUrl",
                                               "icon", "iconUrl", "cover", "coverUrl", "couponImage", "couponImageUrl",
                                               "mainImage", "mainImageUrl"])
                        return direct.isEmpty ? findImageURL(item) : direct
                    }(),
                    statusText: item.str(["statusText", "status", "remainText", "leftText", "stockText"])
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
                let r = try await store.client.callTool(token: store.token, name: "available-coupons", arguments: [:])
                coupons = parseItems(r)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func claimAll() {
        guard !claiming else { return }
        claiming = true
        Task {
            resultText = await store.claimAllCoupons()
            claiming = false
            load()
        }
    }

    func displayImage(_ item: ClaimableCouponItem) -> String {
        item.image.isEmpty ? store.menuImage(forCoupon: item.name, desc: item.desc) : item.image
    }

    @ViewBuilder
    func row(_ item: ClaimableCouponItem) -> some View {
        HStack(spacing: 12) {
            if !displayImage(item).isEmpty {
                ProductImageView(image: displayImage(item), size: 52)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.subheadline.bold())
                if !item.desc.isEmpty {
                    Text(item.desc).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !item.timeText.isEmpty {
                    Text(item.timeText).font(.caption).foregroundStyle(.secondary)
                }
                if !item.statusText.isEmpty && item.statusText != "请求成功" {
                    Text(item.statusText).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }


    @ViewBuilder
    func card(_ item: ClaimableCouponItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if !displayImage(item).isEmpty {
                ProductImageView(image: displayImage(item), size: 108)
            } else {
                Image(systemName: "ticket.fill").font(.largeTitle).foregroundStyle(.orange)
                    .frame(width: 108, height: 108)
                    .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(.headline).lineLimit(2)
                if !item.desc.isEmpty {
                    Text(item.desc).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !item.timeText.isEmpty {
                    Text(item.timeText).font(.caption).foregroundStyle(.secondary)
                }
                if !item.statusText.isEmpty && item.statusText != "请求成功" {
                    Text(item.statusText).font(.caption).foregroundStyle(.orange)
                }
                Spacer(minLength: 4)
                HStack {
                    Spacer()
                    Text("查看").font(.subheadline).fontWeight(.medium).foregroundStyle(.black)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Color.yellow, in: Capsule())
                }
            }
            .frame(minHeight: 108)
        }
        .padding(12)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        .contentShape(Rectangle())
    }

    var body: some View {
        Group {
        if couponBigCard {
            ScrollView {
                LazyVStack(spacing: 12) {
                    Button { claimAll() } label: {
                        HStack { Spacer(); if claiming { ProgressView() }; Text(claiming ? "领券中…" : "领券助手：一键领全部").bold(); Spacer() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1, green: 0.78, blue: 0))
                    .foregroundStyle(.black)
                    .disabled(claiming)
                    if loading && coupons.isEmpty {
                        HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
                    } else if coupons.isEmpty {
                        Text("暂无可领优惠券").foregroundStyle(.secondary)
                    } else {
                        ForEach(coupons) { item in card(item).onTapGesture { detailItem = item } }
                    }
                }
                .padding(12)
            }
            .background(Color.gray.opacity(0.06))
        } else {
        List {
            Section {
                Button {
                    claimAll()
                } label: {
                    HStack {
                        Spacer()
                        if claiming { ProgressView() }
                        Text(claiming ? "领券中…" : "领券助手：一键领全部").bold()
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 1, green: 0.78, blue: 0))
                .foregroundStyle(.black)
                .disabled(claiming)
                .listRowBackground(Color.clear)
            }
            Section("可领优惠券") {
                if loading && coupons.isEmpty {
                    HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
                } else if coupons.isEmpty {
                    Text("暂无可领优惠券").foregroundStyle(.secondary)
                } else {
                    ForEach(coupons) { item in row(item).contentShape(Rectangle()).onTapGesture { detailItem = item } }
                }
            }
        }
        }
        }
        .navigationTitle("领券助手")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { load() }
        }
        .onAppear { load() }
        .sheet(item: $detailItem) { item in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !displayImage(item).isEmpty {
                        HStack {
                            Spacer()
                            ProductImageView(image: displayImage(item), size: 300)
                            Spacer()
                        }
                    }
                    Text(item.name).font(.title3.bold())
                    if !item.desc.isEmpty {
                        Text(item.desc).foregroundStyle(.secondary)
                    }
                    if !item.timeText.isEmpty {
                        Text(item.timeText).foregroundStyle(.secondary)
                    }
                    if !item.statusText.isEmpty && item.statusText != "请求成功" {
                        Text(item.statusText).foregroundStyle(.orange)
                    }
                }
                .padding()
            }
            .presentationDetents([.medium, .large])
        }
        .alert("领券结果", isPresented: Binding(
            get: { resultText != nil },
            set: { if !$0 { resultText = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(resultText ?? "")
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
