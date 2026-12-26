import SwiftUI

struct MyCoupon: Identifiable {
    let id: String
    let name: String
    let desc: String
    let usableTime: String
    let expireTime: String
    let image: String
    let statusText: String
    var productCodes: [String] = []
    var productNames: [String] = []
    var groupKey: String { name }
}

enum CouponFieldSupport {
    static func normalizedKey(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func walk(_ value: JSONValue, depth: Int = 0, _ body: (String, JSONValue) -> Void) {
        guard depth < 7 else { return }
        switch value {
        case .object(let d):
            for (k, v) in d {
                body(normalizedKey(k), v)
                walk(v, depth: depth + 1, body)
            }
        case .array(let a):
            for v in a { walk(v, depth: depth + 1, body) }
        default:
            break
        }
    }

    static func formatDate(_ date: Date, dateOnly: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = dateOnly ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func parseDateValue(_ value: JSONValue) -> String {
        switch value {
        case .number(let n):
            return parseDateText(String(n))
        case .string(let s):
            return parseDateText(s)
        default:
            return ""
        }
    }

    static func parseDateText(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if let n = Double(text), n > 1_000_000_000 {
            let seconds = n > 10_000_000_000 ? n / 1000 : n
            return formatDate(Date(timeIntervalSince1970: seconds))
        }
        let digits = text.filter { $0.isNumber }
        if digits.count == 8, text.allSatisfy({ $0.isNumber }) {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd"
            if let d = f.date(from: digits) { return formatDate(d, dateOnly: true) }
        }
        if digits.count == 14, text.allSatisfy({ $0.isNumber }) {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMddHHmmss"
            if let d = f.date(from: digits) { return formatDate(d) }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: text) { return formatDate(d) }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: text) { return formatDate(d) }
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss",
                       "yyyy/MM/dd HH:mm", "yyyy.MM.dd HH:mm:ss", "yyyy.MM.dd HH:mm",
                       "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm",
                       "yyyy年MM月dd日 HH:mm", "yyyy年MM月dd日HH:mm",
                       "yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd", "yyyy年MM月dd日",
                       "MM-dd HH:mm", "MM/dd HH:mm"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = format
            if let d = f.date(from: text) {
                return formatDate(d, dateOnly: !format.contains("HH"))
            }
        }
        if text.contains("年") || text.contains("-") || text.contains("/") {
            return text
        }
        return ""
    }

    static func datesInText(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(?:\s*\d{1,2}:\d{2}(?::\d{2})?)?"#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            let parsed = parseDateText(String(text[r]))
            return parsed.isEmpty ? nil : parsed
        }
    }

    static func times(_ item: JSONValue, desc: String = "") -> (usable: String, expire: String) {
        let beginKeys: Set<String> = [
            "validstarttime", "validbegintime", "validstartdate", "validfrom", "validfromtime",
            "begintime", "begindate", "starttime", "startdate", "startdatetime", "starttimestamp",
            "begintimestamp", "effectivetime", "effectivestarttime", "effectivestartdate",
            "usablestarttime", "usablebegintime", "usestarttime", "usebegintime",
            "availablestarttime", "availablefrom", "fromtime", "fromdate", "couponstarttime",
            "gettime", "receivetime", "createtime", "issuedtime", "granttime"
        ]
        let endKeys: Set<String> = [
            "validendtime", "validenddate", "validto", "validtotime", "validuntil", "validityendtime",
            "endtime", "enddate", "enddatetime", "endtimestamp", "finishtime", "finishdate",
            "expiretime", "expiredate", "expirytime", "expirydate", "expirationtime", "expirationdate",
            "usableendtime", "useendtime", "availableendtime", "availableto", "totime", "todate",
            "invalidtime", "invaliddate", "deadline", "deadlinetime", "lastusetime", "couponendtime",
            "expiretimestamp", "expirytimestamp"
        ]
        let rangeKeys: Set<String> = [
            "validperiod", "validityperiod", "validtime", "validitytime", "validity", "usetime",
            "usabletime", "effectivetimeperiod", "effectiveperiod", "availabletime", "timerange",
            "daterange", "period", "validitytext", "validtext", "usabletimetext", "usetimetext",
            "timetext", "datetext", "expiretext", "expirytext"
        ]
        var begin = ""
        var end = ""
        var rangeText = ""
        var remainText = ""
        walk(item) { key, value in
            if begin.isEmpty, beginKeys.contains(key) {
                begin = parseDateValue(value)
            }
            if end.isEmpty, endKeys.contains(key) {
                end = parseDateValue(value)
            }
            if rangeText.isEmpty, rangeKeys.contains(key) {
                switch value {
                case .string(let s):
                    let dates = datesInText(s)
                    if dates.count >= 2 {
                        if begin.isEmpty { begin = dates[0] }
                        if end.isEmpty { end = dates[1] }
                    } else if dates.count == 1 {
                        if end.isEmpty { end = dates[0] }
                    } else if !s.trimmingCharacters(in: .whitespaces).isEmpty {
                        rangeText = s
                    }
                case .array(let a):
                    let dates = a.map { parseDateValue($0) }.filter { !$0.isEmpty }
                    if dates.count >= 2 {
                        if begin.isEmpty { begin = dates[0] }
                        if end.isEmpty { end = dates[1] }
                    } else if dates.count == 1, end.isEmpty {
                        end = dates[0]
                    }
                case .object:
                    let b = value.str(["startTime", "beginTime", "start", "from", "startDate", "beginDate"])
                    let e = value.str(["endTime", "finishTime", "end", "to", "endDate", "expireTime", "expiryTime"])
                    if begin.isEmpty { begin = parseDateText(b) }
                    if end.isEmpty { end = parseDateText(e) }
                default:
                    break
                }
            }
            if remainText.isEmpty,
               ["remaindays", "remainingdays", "daysleft", "expiredays", "validdays", "leftdays"].contains(key),
               let n = value.number, n >= 0 {
                remainText = "还剩 \(Int(n)) 天"
            }
        }
        if begin.isEmpty || end.isEmpty {
            let dates = datesInText(desc)
            if dates.count >= 2 {
                if begin.isEmpty { begin = dates[0] }
                if end.isEmpty { end = dates[1] }
            } else if dates.count == 1, end.isEmpty,
                      desc.contains("截止") || desc.contains("到期") || desc.contains("有效期") || desc.contains("至") {
                end = dates[0]
            }
        }
        var usable = rangeText
        if usable.isEmpty && (!begin.isEmpty || !end.isEmpty) {
            usable = begin.isEmpty ? "至 \(end)" : (end.isEmpty ? "\(begin) 起" : "\(begin) 至 \(end)")
        }
        if usable.isEmpty { usable = remainText }
        return (usable, end)
    }

    static func productInfo(_ item: JSONValue) -> (codes: [String], names: [String]) {
        let codeKeys: Set<String> = [
            "productcode", "mealcode", "goodscode", "itemcode", "skucode", "sku",
            "productid", "mealid", "goodsid", "itemid", "applicableproductcode",
            "applicablemealcode", "applicablegoodscode", "targetproductcode", "exchangeproductcode"
        ]
        let codeListKeys: Set<String> = [
            "productcodes", "mealcodes", "goodscodes", "itemcodes", "skucodes",
            "applicableproductcodes", "applicablemealcodes", "productids", "mealids", "goodsids"
        ]
        let nameKeys: Set<String> = [
            "productname", "mealname", "goodsname", "itemname", "skuname",
            "applicableproductname", "applicablemealname", "targetproductname", "exchangeproductname"
        ]
        let productObjectKeys: Set<String> = [
            "product", "meal", "goods", "item", "applicableproduct", "applicablemeal",
            "targetproduct", "exchangeproduct", "skuinfo", "productinfo", "mealinfo"
        ]
        var codes: [String] = []
        var names: [String] = []
        func addCode(_ raw: String) {
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty && !codes.contains(v) { codes.append(v) }
        }
        func addName(_ raw: String) {
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty && !names.contains(v) { names.append(v) }
        }
        walk(item) { key, value in
            if codeKeys.contains(key) { addCode(value.text) }
            if nameKeys.contains(key) { addName(value.text) }
            if codeListKeys.contains(key) {
                for v in value.list {
                    if v.dict.isEmpty {
                        addCode(v.text)
                    } else {
                        addCode(v.str(["code", "productCode", "mealCode", "goodsCode", "itemCode", "id"]))
                        addName(v.str(["name", "productName", "mealName", "goodsName", "title"]))
                    }
                }
                if !value.text.isEmpty {
                    for part in value.text.split(whereSeparator: { ",，;；|/ ".contains($0) }) {
                        addCode(String(part))
                    }
                }
            }
            if productObjectKeys.contains(key), !value.dict.isEmpty {
                addCode(value.str(["code", "productCode", "mealCode", "goodsCode", "itemCode", "skuCode", "id"]))
                addName(value.str(["name", "productName", "mealName", "goodsName", "title"]))
            }
            if ["products", "meals", "goodslist", "applicableproducts", "applicablemeals"].contains(key) {
                for v in value.list where !v.dict.isEmpty {
                    addCode(v.str(["code", "productCode", "mealCode", "goodsCode", "itemCode", "skuCode", "id"]))
                    addName(v.str(["name", "productName", "mealName", "goodsName", "title"]))
                }
            }
        }
        return (codes, names)
    }
}

struct MyCouponsView: View {
    @EnvironmentObject var store: AppStore
    @State private var coupons: [MyCoupon] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var expanded: Set<String> = []
    @State private var detailCoupon: MyCoupon?
    @AppStorage("couponBigCard") private var couponBigCard = true

    var groups: [(key: String, items: [MyCoupon])] {
        let filtered = coupons
        var order: [String] = []
        var map: [String: [MyCoupon]] = [:]
        for c in filtered {
            if map[c.groupKey] == nil { order.append(c.groupKey) }
            map[c.groupKey, default: []].append(c)
        }
        return order.map { ($0, map[$0] ?? []) }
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
                let desc = item.str(["description", "desc", "subTitle", "subtitle", "ruleText", "useRule", "remark", "couponDesc"])
                let couponTimes = CouponFieldSupport.times(item, desc: desc)
                let product = CouponFieldSupport.productInfo(item)
                out.append(MyCoupon(
                    id: uid,
                    name: name,
                    desc: desc,
                    usableTime: couponTimes.usable,
                    expireTime: couponTimes.expire,
                    image: {
                        let direct = item.str(["imageUrl", "image", "imageURL", "imgUrl", "imgURL", "picUrl", "picURL",
                                               "picture", "pictureUrl", "photo", "photoUrl", "thumbnail", "thumbnailUrl",
                                               "icon", "iconUrl", "cover", "coverUrl", "couponImage", "couponImageUrl",
                                               "mainImage", "mainImageUrl"])
                        return direct.isEmpty ? findImageURL(item) : direct
                    }(),
                    statusText: item.str(["statusText", "status", "useStatusText"]),
                    productCodes: product.codes,
                    productNames: product.names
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
                ProductImageView(image: displayImage(c), size: 56)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(c.name).font(.subheadline.bold())
                    if isGroup {
                        Text("共\(count)张")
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

    @ViewBuilder
    func couponCard(_ c: MyCoupon, count: Int, isGroup: Bool, isExpanded: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if !displayImage(c).isEmpty {
                ProductImageView(image: displayImage(c), size: 108)
            } else {
                Image(systemName: "ticket.fill").font(.largeTitle).foregroundStyle(.orange)
                    .frame(width: 108, height: 108)
                    .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(c.name).font(.headline).lineLimit(2)
                    if isGroup {
                        Text("共\(count)张").font(.caption.bold())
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
                Spacer(minLength: 4)
                HStack {
                    Spacer()
                    if isGroup {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("去使用").font(.subheadline).fontWeight(.medium).foregroundStyle(.black)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.yellow, in: Capsule())
                    }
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
                    if loading && coupons.isEmpty {
                        HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
                    } else if coupons.isEmpty {
                        Text("暂无优惠券").foregroundStyle(.secondary)
                    } else {
                        ForEach(groups, id: \.key) { group in
                            if group.items.count == 1, let c = group.items.first {
                                couponCard(c, count: 1, isGroup: false, isExpanded: false)
                                    .onTapGesture { detailCoupon = c }
                            } else if let first = group.items.first {
                                couponCard(first, count: group.items.count, isGroup: true, isExpanded: expanded.contains(group.key))
                                    .onTapGesture {
                                        if expanded.contains(group.key) { expanded.remove(group.key) } else { expanded.insert(group.key) }
                                    }
                                if expanded.contains(group.key) {
                                    ForEach(Array(group.items.enumerated()), id: \.offset) { i, c in
                                        couponCard(c, count: 1, isGroup: false, isExpanded: false)
                                            .padding(.leading, 16)
                                            .onTapGesture { detailCoupon = c }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(12)
            }
            .background(Color.gray.opacity(0.06))
        } else {
        List {
            if loading && coupons.isEmpty {
                HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
            } else if coupons.isEmpty {
                Text("暂无优惠券").foregroundStyle(.secondary)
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

    func useCoupon() {
        dismiss()
        Task { await store.useCoupon(coupon) }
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
                }
                .padding()
            }
            Button {
                useCoupon()
            } label: {
                Text("去使用").bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 1, green: 0.78, blue: 0))
            .foregroundStyle(.black)
            .padding()
        }
        .presentationDetents([.medium, .large])
    }
}
