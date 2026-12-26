import SwiftUI

struct LotteryPrize: Identifiable {
    let id: String
    let name: String
    let image: String
    let typeText: String
    let timeText: String
    let statusText: String
}

struct LotteryView: View {
    @EnvironmentObject var store: AppStore
    @State private var info: JSONValue?
    @State private var myPrizes: [LotteryPrize] = []
    @State private var loading = false
    @State private var drawing = false
    @State private var showConfirm = false
    @State private var resultText: String?
    @State private var errorText: String?

    private var data: JSONValue {
        guard let info else { return .null }
        return info.dict["data"] ?? info
    }
    private var activityName: String {
        let v = data.str(["activityName", "name", "title"])
        return v.isEmpty ? "积分抽奖" : v
    }
    private var statusText: String {
        var v = data.str(["activityStatusText"])
        if v.isEmpty, let s = data.dict["status"] { v = s.str(["message", "code"]) }
        return v
    }
    private var timeText: String {
        let b = data.str(["beginTime", "startTime"])
        let e = data.str(["endTime", "finishTime"])
        if b.isEmpty && e.isEmpty { return "" }
        return "\(b) 至 \(e)"
    }
    private var drawPointText: String { data.str(["drawPoint", "point", "costPoint"]) }
    private var availablePointText: String { data.str(["availablePoint"]) }
    private var availableTimesText: String { data.str(["availableTimes", "remainTimes", "leftTimes"]) }
    private var drawTypeText: String { data.str(["drawTypeText"]) }
    private var decision: JSONValue? { data.dict["drawDecision"] }
    private var nextConsumptionText: String {
        decision?.dict["nextConsumption"]?.str(["text"]) ?? ""
    }
    private var eligible: Bool? {
        guard let v = decision?.dict["resourceEligible"] else { return nil }
        if case .bool(let b) = v { return b }
        return nil
    }
    private var ineligibleReason: String { decision?.str(["reason"]) ?? "" }
    private var pool: [LotteryPrize] { parsePrizes(data.dict["prizes"]?.list ?? []) }

    func parsePrizes(_ list: [JSONValue]) -> [LotteryPrize] {
        list.enumerated().map { i, p in
            LotteryPrize(
                id: p.str(["id", "prizeId"]).isEmpty ? "p\(i)-\(p.str(["name", "prizeName"]))" : p.str(["id", "prizeId"]),
                name: p.str(["name", "prizeName", "title"]),
                image: p.str(["imageUrl", "image", "imgUrl", "picUrl"]),
                typeText: p.str(["typeText", "prizeTypeText", "prizeType"]),
                timeText: p.str(["recordTime", "createTime", "winTime", "timeRemindText"]),
                statusText: p.str(["statusText", "status"])
            )
        }.filter { !$0.name.isEmpty }
    }

    func load() {
        guard !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                info = try await store.client.callTool(token: store.token, name: "query-lottery-info", arguments: [:])
                let r = try await store.client.callTool(token: store.token, name: "query-my-prizes",
                                                        arguments: ["pageNum": .number(1), "pageSize": .number(50)])
                let d = r.dict["data"] ?? r
                myPrizes = parsePrizes(d.dict["prizes"]?.list ?? [])
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func draw() {
        guard !drawing else { return }
        drawing = true
        Task {
            defer { drawing = false }
            do {
                let r = try await store.client.callTool(token: store.token, name: "draw-lottery", arguments: [:])
                let d = r.dict["data"] ?? r
                var win: Bool? = nil
                if let w = d.dict["win"], case .bool(let b) = w { win = b }
                let prizeName = findField(d, keys: ["prizeName", "name", "title"])
                let msg = d.str(["message", "msg"]) .isEmpty ? r.str(["message", "msg"]) : d.str(["message", "msg"])
                if win == false {
                    resultText = msg.isEmpty ? "没抽中，再接再厉" : msg
                } else if !prizeName.isEmpty {
                    resultText = "抽中了：\(prizeName)"
                } else {
                    resultText = msg.isEmpty ? "抽奖完成，去我的奖品里看看" : msg
                }
                load()
                store.loadMine()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(activityName).font(.title3.bold())
                    if !statusText.isEmpty { Text(statusText).foregroundStyle(.secondary) }
                    if !timeText.isEmpty { Text(timeText).font(.footnote).foregroundStyle(.secondary) }
                    if !drawTypeText.isEmpty { Text(drawTypeText).font(.footnote) }
                    HStack(spacing: 16) {
                        if !availablePointText.isEmpty {
                            Label("积分 \(availablePointText)", systemImage: "circle.circle")
                        }
                        if !availableTimesText.isEmpty {
                            Label("剩余 \(availableTimesText) 次", systemImage: "ticket")
                        }
                        if !drawPointText.isEmpty {
                            Label("每次 \(drawPointText) 积分", systemImage: "minus.circle")
                        }
                    }
                    .font(.subheadline)
                    if !nextConsumptionText.isEmpty {
                        Text(nextConsumptionText).font(.subheadline.bold())
                    }
                    if eligible == false && !ineligibleReason.isEmpty {
                        Text(ineligibleReason).font(.footnote).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 4)
                Button {
                    if !drawing { showConfirm = true }
                } label: {
                    HStack {
                        Spacer()
                        if drawing { ProgressView() }
                        Text(drawing ? "抽奖中…" : "抽一次").bold()
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 1, green: 0.78, blue: 0))
                .foregroundStyle(.black)
                .disabled(drawing || loading || eligible == false)
            }
            if !pool.isEmpty {
                Section("奖池") {
                    ForEach(pool) { p in prizeRow(p) }
                }
            }
            Section("我的奖品") {
                if myPrizes.isEmpty {
                    Text(loading ? "加载中…" : "还没有奖品").foregroundStyle(.secondary)
                } else {
                    ForEach(myPrizes) { p in prizeRow(p) }
                }
            }
        }
        .navigationTitle("积分抽奖")
        .toolbar {
            Button("刷新") { load() }.disabled(loading || drawing)
        }
        .onAppear { if info == nil { load() } }
        .confirmationDialog("确认抽奖", isPresented: $showConfirm, titleVisibility: .visible) {
            Button("确认抽一次") { draw() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(nextConsumptionText.isEmpty
                 ? (drawPointText.isEmpty ? "抽奖会消耗积分或次数，确认抽一次？" : "本次将消耗 \(drawPointText) 积分，确认抽一次？")
                 : "\(nextConsumptionText)，确认抽一次？")
        }
        .alert("抽奖结果", isPresented: Binding(get: { resultText != nil }, set: { if !$0 { resultText = nil } })) {
            Button("好") { resultText = nil }
        } message: {
            Text(resultText ?? "")
        }
        .alert("出错了", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    @ViewBuilder
    func prizeRow(_ p: LotteryPrize) -> some View {
        HStack(spacing: 12) {
            if let url = URL(string: p.image), p.image.hasPrefix("http") {
                AsyncImage(url: url) { img in
                    img.resizable().scaledToFit()
                } placeholder: {
                    Image(systemName: "gift").foregroundStyle(.gray)
                }
                .frame(width: 48, height: 48)
            } else {
                Image(systemName: "gift")
                    .frame(width: 48, height: 48)
                    .foregroundStyle(.gray)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name)
                let sub = [p.typeText, p.statusText, p.timeText].filter { !$0.isEmpty }.joined(separator: " · ")
                if !sub.isEmpty {
                    Text(sub).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}
