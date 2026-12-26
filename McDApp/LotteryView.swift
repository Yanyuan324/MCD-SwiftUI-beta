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
    var image: String = ""
}

struct DrawRecord: Identifiable, Codable {
    let id: String
    let time: Double
    let win: Bool
    let text: String
    let image: String
    var timeText: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: time))
    }
}

struct GroupedDrawRecord: Identifiable {
    let id: String
    let win: Bool
    let text: String
    let image: String
    let count: Int
    let latestTime: Double
    let score: Double
    var timeText: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: latestTime))
    }
}

struct LotteryView: View {
    @EnvironmentObject var store: AppStore
    @State private var info: JSONValue?
    @State private var myPrizes: [LotteryPrize] = []
    @State private var loading = false
    @State private var drawing = false
    @State private var drawProgress = 0
    @State private var drawingTen = false
    @State private var drawingConcurrent = false
    @State private var tenResults: [TenDrawResult] = []
    @State private var showTenResults = false
    @State private var resultText: String?
    @State private var errorText: String?
    @State private var drawRecords: [DrawRecord] = []
    @State private var showRecords = false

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

    private var groupedWinRecords: [GroupedDrawRecord] {
        groupedRecords.filter { $0.win }
    }

    private var groupedMissRecords: [GroupedDrawRecord] {
        groupedRecords.filter { !$0.win }
    }

    private var groupedRecords: [GroupedDrawRecord] {
        var groups: [String: [DrawRecord]] = [:]
        for record in drawRecords {
            let text = normalizedRecordText(record)
            let key = "\(record.win ? "win" : "miss")|\(text)"
            groups[key, default: []].append(record)
        }
        return groups.values.map { records in
            let latest = records.max { $0.time < $1.time } ?? records[0]
            let text = normalizedRecordText(latest)
            let image = records.sorted { $0.time > $1.time }.first { !$0.image.isEmpty }?.image ?? ""
            return GroupedDrawRecord(
                id: "\(latest.win ? "win" : "miss")|\(text)",
                win: latest.win,
                text: text,
                image: image,
                count: records.count,
                latestTime: latest.time,
                score: latest.win ? prizeScore(text) : -1
            )
        }.sorted {
            if $0.win != $1.win { return $0.win && !$1.win }
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.latestTime > $1.latestTime
        }
    }

    func normalizedRecordText(_ record: DrawRecord) -> String {
        let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !record.win && (text.isEmpty || text == "请求成功" || text.lowercased() == "success" || text.lowercased() == "ok") {
            return "没抽中"
        }
        return text.isEmpty ? "没抽中" : text
    }

    func prizeScore(_ text: String) -> Double {
        var score = 0.0
        if let index = pool.firstIndex(where: { text.contains($0.name) || $0.name.contains(text) }) {
            score += Double(pool.count - index)
        }
        let numbers = text.matches(of: /[0-9]+(?:\.[0-9]+)?/).compactMap { Double($0.output) }
        if text.contains("免费") {
            score += 100
        }
        if text.contains("买一送一") || text.contains("买1送1") {
            score += 60
        }
        if text.contains("第二份半价") || text.contains("第2份半价") {
            score += 35
        }
        if text.contains("立减") || text.contains("代金") || text.contains("红包") || text.contains("抵扣") || text.contains("优惠券") {
            score += (numbers.first ?? 0) * 4
        } else if text.contains("元") {
            score += max(0, 40 - (numbers.first ?? 40))
        }
        if text.contains("积分") {
            score += (numbers.first ?? 0) / 10
        }
        if text.contains("折"), let discount = numbers.first, discount > 0, discount < 10 {
            score += (10 - discount) * 12
        }
        let keywords: [(String, Double)] = [
            ("套餐", 45), ("安格斯", 40), ("巨无霸", 35), ("汉堡", 30),
            ("鸡腿堡", 28), ("麦乐鸡", 25), ("鸡翅", 22), ("薯条", 16),
            ("咖啡", 15), ("美式", 15), ("拿铁", 16), ("可乐", 10),
            ("饮料", 10), ("派", 10), ("冰淇淋", 9), ("甜筒", 8)
        ]
        for (keyword, value) in keywords where text.contains(keyword) {
            score += value
            break
        }
        return score
    }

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

    func loadRecords() {
        if let data = UserDefaults.standard.data(forKey: "lotteryDrawRecords"),
           let list = try? JSONDecoder().decode([DrawRecord].self, from: data) {
            drawRecords = list
        }
        if myPrizes.isEmpty,
           let data = UserDefaults.standard.data(forKey: "lotteryMyPrizes"),
           let list = try? JSONDecoder().decode([DrawRecord].self, from: data) {
            myPrizes = list.map { LotteryPrize(id: $0.id, name: $0.text, image: $0.image, typeText: "", timeText: $0.timeText, statusText: "") }
        }
    }

    func saveRecord(win: Bool, text: String, image: String) {
        let record = DrawRecord(id: UUID().uuidString, time: Date().timeIntervalSince1970, win: win, text: text, image: image)
        drawRecords = Array(([record] + drawRecords).prefix(200))
        if let data = try? JSONEncoder().encode(drawRecords) {
            UserDefaults.standard.set(data, forKey: "lotteryDrawRecords")
        }
    }

    func saveMyPrizes() {
        let list = myPrizes.map { DrawRecord(id: $0.id, time: Date().timeIntervalSince1970, win: true, text: $0.name, image: $0.image) }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: "lotteryMyPrizes")
        }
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
                saveMyPrizes()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    func drawOnce(save: Bool = true) async throws -> TenDrawResult {
        let r = try await store.client.callTool(token: store.token, name: "draw-lottery", arguments: [:])
        let d = r.dict["data"] ?? r
        let msg = d.str(["message", "msg"]).isEmpty ? r.str(["message", "msg"]) : d.str(["message", "msg"])
        if case .bool(false) = r.dict["success"] ?? .null {
            throw MCPError.message(msg.isEmpty ? "抽奖失败" : msg)
        }
        var win: Bool? = nil
        if let w = d.dict["win"], case .bool(let b) = w { win = b }
        let prizeName = findField(d, keys: ["prizeName", "name", "title"])
        let prizeImage = findImageURL(d)
        let genericMsg = msg.isEmpty || msg == "请求成功" || msg.lowercased() == "success" || msg.lowercased() == "ok"
        let result: TenDrawResult
        if win == false {
            result = TenDrawResult(id: 0, win: false, text: genericMsg ? "没抽中" : msg)
        } else if !prizeName.isEmpty {
            result = TenDrawResult(id: 0, win: true, text: prizeName, image: prizeImage)
        } else if win == true {
            result = TenDrawResult(id: 0, win: true, text: genericMsg ? "抽奖完成，去我的奖品里看看" : msg, image: prizeImage)
        } else {
            result = TenDrawResult(id: 0, win: false, text: genericMsg ? "没抽中" : msg)
        }
        if save { saveRecord(win: result.win, text: result.text, image: result.image) }
        return result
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
                store.loadPoints()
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
                    tenResults.append(TenDrawResult(id: i, win: r.win, text: r.text, image: r.image))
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
            store.loadPoints()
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

    func drawTenConcurrent() {
        guard !drawing else { return }
        drawing = true
        drawingTen = true
        drawingConcurrent = true
        drawProgress = 0
        tenResults = []
        Task {
            defer { drawing = false; drawingTen = false; drawingConcurrent = false }
            var collected: [TenDrawResult] = []
            var failures: [String] = []
            var succeeded: Set<Int> = []
            await withTaskGroup(of: (Int, TenDrawResult?, String?).self) { group in
                for i in 1...10 {
                    group.addTask {
                        do {
                            let r = try await drawOnce(save: false)
                            return (i, r, nil)
                        } catch {
                            return (i, nil, error.localizedDescription)
                        }
                    }
                }
                for await (i, r, failure) in group {
                    drawProgress += 1
                    if let r {
                        succeeded.insert(i)
                        collected.append(TenDrawResult(id: i, win: r.win, text: r.text, image: r.image))
                    } else {
                        let reason = failure ?? "抽奖失败"
                        failures.append(reason)
                        collected.append(TenDrawResult(id: i, win: false, text: "失败：\(reason)"))
                    }
                }
            }
            collected.sort { $0.id < $1.id }
            for r in collected where succeeded.contains(r.id) {
                saveRecord(win: r.win, text: r.text, image: r.image)
            }
            tenResults = collected
            load()
            store.loadPoints()
            if failures.count == 10 {
                errorText = failures.first ?? "十连抽并发失败"
            } else {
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
                            if drawing && drawingTen && !drawingConcurrent { ProgressView() }
                            Text(drawing && drawingTen && !drawingConcurrent ? "十连抽 \(drawProgress)/10" : "十连抽").bold()
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .foregroundStyle(.white)
                }
                .disabled(drawing || loading || eligible == false)
                Button {
                    drawTenConcurrent()
                } label: {
                    HStack {
                        Spacer()
                        if drawingConcurrent { ProgressView() }
                        Text(drawingConcurrent ? "并发十连抽 \(drawProgress)/10" : "十连抽并发（临时测试）").bold()
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .foregroundStyle(.white)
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
        .refreshable { load() }
        .toolbar {
            Button("抽奖记录") { showRecords = true }
        }
        .sheet(isPresented: $showRecords) {
            NavigationStack {
                List {
                    if drawRecords.isEmpty {
                        Text("还没有抽奖记录").foregroundStyle(.secondary)
                    } else {
                        if !groupedWinRecords.isEmpty {
                            Section("抽中奖品") {
                                ForEach(groupedWinRecords) { r in groupedRecordRow(r) }
                            }
                        }
                        if !groupedMissRecords.isEmpty {
                            Section("没抽中") {
                                ForEach(groupedMissRecords) { r in groupedRecordRow(r) }
                            }
                        }
                    }
                }
                .navigationTitle("抽奖记录")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if !drawRecords.isEmpty {
                            Button("清空") {
                                drawRecords = []
                                UserDefaults.standard.removeObject(forKey: "lotteryDrawRecords")
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("好") { showRecords = false }
                    }
                }
            }
        }
        .onAppear { loadRecords(); if info == nil { load() } }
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
    func groupedRecordRow(_ r: GroupedDrawRecord) -> some View {
        HStack(spacing: 12) {
            if r.win {
                ProductImageView(image: r.image, size: 44)
            } else {
                Image(systemName: "ticket")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.win ? "抽中：\(r.text)" : r.text)
                        .foregroundStyle(r.win ? .red : .secondary)
                        .fontWeight(r.win ? .bold : .regular)
                    if r.count > 1 {
                        Text("x \(r.count)")
                            .font(.subheadline.bold())
                            .foregroundStyle(r.win ? .red : .secondary)
                    }
                }
                Text(r.count > 1 ? "最近 \(r.timeText)" : r.timeText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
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
