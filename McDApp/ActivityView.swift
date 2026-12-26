import SwiftUI

struct ActivityItem: Identifiable {
    let id: String
    let name: String
    let desc: String
    let timeText: String
    let image: String
    let statusText: String
}

struct ActivityView: View {
    @EnvironmentObject var store: AppStore
    @State private var coupons: [ActivityItem] = []
    @State private var campaigns: [ActivityItem] = []
    @State private var loading = false
    @State private var claiming = false
    @State private var resultText: String?
    @State private var errorText: String?
    @State private var detailItem: ActivityItem?

    func parseItems(_ r: JSONValue) -> [ActivityItem] {
        var seen = Set<String>()
        var out: [ActivityItem] = []
        for arr in findArrays(r) {
            for (i, item) in arr.enumerated() {
                let name = item.str(["couponName", "name", "title", "activityName", "campaignName", "prizeName"])
                guard !name.isEmpty else { continue }
                let rawId = item.str(["couponId", "id", "activityId", "campaignId", "code", "couponCode"])
                let key = rawId.isEmpty ? name : rawId
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                let begin = item.str(["beginTime", "startTime", "validStartTime", "startDate"])
                let end = item.str(["endTime", "finishTime", "validEndTime", "endDate", "expireTime", "validityText"])
                var time = item.str(["timeText", "dateText", "validText"])
                if time.isEmpty && (!begin.isEmpty || !end.isEmpty) {
                    time = begin.isEmpty ? end : (end.isEmpty ? begin : "\(begin) 至 \(end)")
                }
                out.append(ActivityItem(
                    id: "\(key)-\(i)",
                    name: name,
                    desc: item.str(["description", "desc", "subTitle", "subtitle", "ruleText", "useRule", "remark"]),
                    timeText: time,
                    image: item.str(["imageUrl", "image", "imgUrl", "picUrl", "icon", "cover"]),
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
            if let r = try? await store.client.callTool(token: store.token, name: "campaign-calendar", arguments: [:]) {
                campaigns = parseItems(r)
            }
        }
    }

    func claimAll() {
        guard !claiming else { return }
        claiming = true
        Task {
            defer { claiming = false }
            do {
                let r = try await store.client.callTool(token: store.token, name: "auto-bind-coupons", arguments: [:])
                let d = r.dict["data"] ?? r
                let msg = d.str(["message", "msg"]).isEmpty ? r.str(["message", "msg"]) : d.str(["message", "msg"])
                if case .bool(false) = r.dict["success"] ?? .null {
                    resultText = msg.isEmpty ? "领券失败" : "领券失败：\(msg)"
                } else {
                    let count = findField(d, keys: ["bindCount", "successCount", "count", "couponCount", "total"])
                    if !count.isEmpty && count != "0" {
                        resultText = "领券完成，领到 \(count) 张"
                    } else if !msg.isEmpty && msg != "请求成功" {
                        resultText = msg
                    } else {
                        resultText = "领券完成，可领的都领了"
                    }
                }
                load()
            } catch {
                resultText = "领券失败：\(error.localizedDescription)"
            }
        }
    }

    @ViewBuilder
    func row(_ item: ActivityItem) -> some View {
        HStack(spacing: 12) {
            if !item.image.isEmpty {
                ProductImageView(image: item.image, size: 52)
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

    var body: some View {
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
            if !campaigns.isEmpty {
                Section("活动") {
                    ForEach(campaigns) { item in row(item).contentShape(Rectangle()).onTapGesture { detailItem = item } }
                }
            }
        }
        .navigationTitle("活动")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { load() }
        }
        .onAppear { load() }
        .sheet(item: $detailItem) { item in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !item.image.isEmpty {
                        HStack {
                            Spacer()
                            ProductImageView(image: item.image, size: 300)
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
