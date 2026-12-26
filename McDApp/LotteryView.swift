import SwiftUI

struct LotteryPrize: Identifiable {
    let id: String
    let name: String
    let image: String
    let typeText: String
    let timeText: String
    let statusText: String
}

struct TenDrawResult: Identifiable {
    let id: Int
    let win: Bool
    let text: String
}

struct LotteryView: View {
    @EnvironmentObject var store: AppStore
    @State private var info: JSONValue?
    @State private var myPrizes: [LotteryPrize] = []
    @State private var loading = false
    @State private var drawing = false
    @State private var drawProgress = 0
    @State private var drawingTen = false
    @State private var tenResults: [TenDrawResult] = []
    @State private var showTenResults = false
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

    func drawOnce() async throws -> TenDrawResult {
        let r = try await store.client.callTool(token: store.token, name: "draw-lottery", arguments: [:])
        let d = r.dict["data"] ?? r
        let msg = d.str(["message", "msg"]).isEmpty ? r.str(["message", "msg"]) : d.str(["message", "msg"])
        if case .bool(false) = r.dict["success"] ?? .null {
            throw MCPError.message(msg.isEmpty ? "抽奖失败" : msg)
        }
        var win: Bool? = nil
        if let w = d.dict["win"], case .bool(let b) = w { win = b }
        let prizeName = findField(d, keys: ["prizeName", "name", "title"])
        if win == false {
            return TenDrawResult(id: 0, win: false, text: msg.isEmpty ? "没抽中" : msg)
        } else if !prizeName.isEmpty {
            return TenDrawResult(id: 0, win: true, text: prizeName)
        } else {
            return TenDrawResult(id: 0, win: win == true, text: msg.isEmpty ? "抽奖完成，去我的奖品里看看" : msg)
        }
    }

    func draw() {
        guard !drawing else { return }
        drawing = true
        drawProgress = 0
        Task {
            defer { drawing = false }
            do {
                let r = try await drawOnce()
                resultText = r.win ? "抽中了：\(r.text)" : r.text
                load()
                store.loadMine()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func drawTen() {
        guard !drawing else { return }
        drawing = true
        drawingTen = true
        drawProgress = 0
        tenResults = []
        Task {
            defer { drawing = false; drawingTen = false }
            var stopReason = ""
            for i in 1...10 {
                do {
                    let r = try await drawOnce()
                    tenResults.append(TenDrawResult(id: i, win: r.win, text: r.text))
                    drawProgress = i
                } catch {
                    stopReason = error.localizedDescription
                    break
                }
                if i < 10 {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
            }
            load()
            store.loadMine()
            if tenResults.isEmpty {
                errorText = stopReason.isEmpty ? "十连抽失败" : stopReason
            } else {
                if !stopReason.isEmpty {
                    tenResults.append(TenDrawResult(id: 99, win: false, text: "第 \(tenResults.count + 1) 次停下：\(stopReason)"))
                }
                showTenResults = true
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
                HStack(spacing: 12) {
                    Button {
                        draw()
                    } label: {
                        HStack {
                            Spacer()
                            if drawing && !drawingTen { ProgressView() }
                            Text(drawing && !drawingTen ? "抽奖中…" : "抽一次").bold()
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 1, green: 0.78, blue: 0))
                    .foregroundStyle(.black)
                    Button {
                        drawTen()
                    } label: {
                        HStack {
                            Spacer()
                            if drawing && drawingTen { ProgressView() }
                            Text(drawing && drawingTen ? "十连抽 \(drawProgress)/10" : "十连抽").bold()
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .foregroundStyle(.white)
                }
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
        .sheet(isPresented: $showTenResults) {
            NavigationStack {
                List {
                    Section("共抽 \(tenResults.filter { $0.id != 99 }.count) 次，中奖 \(tenResults.filter { $0.win }.count) 次") {
                        ForEach(tenResults) { r in
                            HStack(spacing: 10) {
                                if r.id == 99 {
                                    Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                                    Text(r.text).foregroundStyle(.red)
                                } else {
                                    Text("第\(r.id)次").foregroundStyle(.secondary)
                                    if r.win {
                                        Image(systemName: "gift.fill").foregroundStyle(.red)
                                        Text(r.text).bold().foregroundStyle(.red)
                                    } else {
                                        Text(r.text).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .navigationTitle("十连抽结果")
                .toolbar {
                    Button("好") { showTenResults = false }
                }
            }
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
