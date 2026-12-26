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
    var isAvailable: Bool = true
    var unavailableReason: String = ""
    var canUseInStore: Bool = true
    var canUseDelivery: Bool = true
    // 算价/下单绑定券必须同时传 couponId + couponCode；订单券不绑商品，靠服务端自动立减
    var couponId: String = ""
    var couponCode: String = ""
    var isOrderCoupon: Bool = false
    var channelText: String {
        if canUseInStore && canUseDelivery { return "到店、外送可用" }
        if canUseDelivery { return "外送可用" }
        return "到店可用"
    }
    var groupKey: String { "\(name)|\(canUseInStore)|\(canUseDelivery)" }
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
            let direct = parseDateText(s)
            if !direct.isEmpty { return direct }
            let dates = datesInText(s)
            return dates.last ?? ""
        case .object:
            for k in ["dateTime", "datetime", "time", "date", "value", "text", "endTime", "expireTime", "timestamp"] {
                let v = value.str([k])
                if !v.isEmpty {
                    let parsed = parseDateText(v)
                    if !parsed.isEmpty { return parsed }
                }
            }
            return ""
        case .array(let a):
            for v in a {
                let parsed = parseDateValue(v)
                if !parsed.isEmpty { return parsed }
            }
            return ""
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
                       "yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd", "yyyy年MM月dd日"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = format
            if let d = f.date(from: text) {
                return formatDate(d, dateOnly: !format.contains("HH"))
            }
        }
        if let m = text.range(of: #"^(\d{1,2})(?:月|[-/])(\d{1,2})"#, options: .regularExpression) {
            let parts = text[m].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if parts.count >= 2, !(1...12).contains(parts[0]) || !(1...31).contains(parts[1]) {
                return ""
            }
        }
        for format in ["MM月dd日 HH:mm", "MM月dd日HH:mm", "MM月dd日",
                       "MM-dd HH:mm", "MM/dd HH:mm", "MM-dd", "MM/dd"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = format
            if let d = f.date(from: text) {
                let cal = Calendar.current
                var comps = cal.dateComponents([.month, .day, .hour, .minute], from: d)
                comps.year = cal.component(.year, from: Date())
                if var date = cal.date(from: comps) {
                    if date < Date().addingTimeInterval(-30 * 24 * 3600),
                       let next = cal.date(byAdding: .year, value: 1, to: date) {
                        date = next
                    }
                    return formatDate(date, dateOnly: !format.contains("HH"))
                }
            }
        }
        if let m = text.range(of: #"(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})"#, options: .regularExpression) {
            let parts = text[m].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if parts.count >= 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) {
                return text
            }
        }
        return ""
    }

    static func datesInText(_ text: String) -> [String] {
        var out: [(Int, String)] = []
        var keptRanges: [NSRange] = []
        let patterns = [
            #"\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(?:\s*\d{1,2}:\d{2}(?::\d{2})?)?"#,
            #"(?<!\d)\d{1,2}月\d{1,2}日(?:\s*\d{1,2}:\d{2}(?::\d{2})?)?"#,
            #"(?<![\d:])\d{1,2}[-/]\d{1,2}(?:\s+\d{1,2}:\d{2}(?::\d{2})?)?(?![\d:])"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) {
                guard let r = Range(match.range, in: text) else { continue }
                let raw = String(text[r])
                if keptRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
                let parsed = parseDateText(raw)
                if !parsed.isEmpty {
                    out.append((match.range.location, parsed))
                    keptRanges.append(match.range)
                }
            }
        }
        return out.sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    static func times(_ item: JSONValue, desc: String = "") -> (usable: String, expire: String) {
        let beginKeys = [
            "validstarttime", "validbegintime", "validstartdate", "validstartdatetime",
            "effectivestarttime", "effectivestartdate", "usablestarttime", "usablebegintime",
            "usestarttime", "usebegintime", "availablestarttime", "availablebegintime",
            "couponstarttime", "startvalidtime", "beginvalidtime",
            "starttime", "startdate", "startdatetime", "starttimestamp",
            "begintime", "begindate", "begindatetime", "begintimestamp",
            "validfrom", "validfromtime", "validfromdate", "availablefrom", "fromtime", "fromdate",
            "effectivetime", "effectivedate",
            "gettime", "receivetime", "receivedtime", "createtime", "issuedtime", "granttime", "bindtime"
        ]
        let endKeys = [
            "validendtime", "validenddate", "validenddatetime", "validityendtime", "validityenddate",
            "expiretime", "expiredate", "expiredatetime", "expiretimestamp",
            "expirytime", "expirydate", "expirydatetime", "expirytimestamp",
            "expirationtime", "expirationdate", "expirationdatetime",
            "couponendtime", "couponexpiretime", "couponexpirytime", "couponvalidendtime",
            "usableendtime", "usableenddate", "useendtime", "useenddate",
            "availableendtime", "availableenddate", "effectiveendtime", "effectiveenddate",
            "endvalidtime", "lastvalidtime", "lastusetime", "finalusetime",
            "endtime", "enddate", "enddatetime", "endtimestamp",
            "finishtime", "finishdate", "finishdatetime",
            "validto", "validtotime", "validtodate", "validuntil", "validuntildate",
            "availableto", "totime", "todate", "todatetime",
            "invalidtime", "invaliddate", "invaliddatetime",
            "deadline", "deadlinetime", "deadlinedate",
            "duetime", "duedate", "overduetime", "overtime",
            "closetime", "closedate", "stoptime", "stopdate", "disabletime", "offtime",
            "到期时间", "到期日", "截止时间", "截止日期", "有效期至", "过期时间"
        ]
        let rangeKeys = [
            "datetimetext", "datetime", "validperiod", "validityperiod", "validtime", "validitytime",
            "validity", "validdate", "effectivedate", "effectivetimeperiod", "effectiveperiod",
            "usetime", "usedate", "usabletime", "usabledate", "availabletime", "availabledate",
            "timerange", "daterange", "period", "validitytext", "validtext", "validdesc",
            "usabletimetext", "usetimetext", "timetext", "datetext", "timedesc", "datedesc",
            "expiretext", "expirytext", "validityinfo", "timeinfo", "dateinfo",
            "tradetimedesc", "tradetime",
            "有效期", "可用时间", "使用时间", "有效时间", "使用期限"
        ]
        var fields: [String: [JSONValue]] = [:]
        var allStrings: [String] = []
        var remainText = ""
        walk(item) { key, value in
            fields[key, default: []].append(value)
            if case .string(let str) = value, !str.isEmpty { allStrings.append(str) }
            if remainText.isEmpty,
               ["remaindays", "remainingdays", "daysleft", "expiredays", "validdays", "leftdays", "remainvaliddays"].contains(key),
               let n = value.number, n >= 0 {
                remainText = "还剩 \(Int(n)) 天"
            }
        }
        func firstParsed(_ keys: [String]) -> String {
            for k in keys {
                for v in fields[k] ?? [] {
                    let parsed = parseDateValue(v)
                    if !parsed.isEmpty { return parsed }
                }
            }
            return ""
        }
        var begin = firstParsed(beginKeys)
        var end = firstParsed(endKeys)
        var rangeText = ""
        for k in rangeKeys where begin.isEmpty || end.isEmpty {
            for v in fields[k] ?? [] {
                switch v {
                case .string(let str):
                    let dates = datesInText(str)
                    if dates.count >= 2 {
                        if begin.isEmpty { begin = dates.first ?? "" }
                        if end.isEmpty { end = dates.last ?? "" }
                    } else if dates.count == 1 {
                        if end.isEmpty { end = dates[0] }
                    } else if rangeText.isEmpty, !str.trimmingCharacters(in: .whitespaces).isEmpty,
                              str.range(of: #"^\s*\d{1,2}:\d{2}(:\d{2})?\s*[-~至到]\s*\d{1,2}:\d{2}(:\d{2})?\s*$"#,
                                        options: .regularExpression) == nil {
                        rangeText = str
                    }
                case .array(let a):
                    let dates = a.map { parseDateValue($0) }.filter { !$0.isEmpty }
                    if dates.count >= 2 {
                        if begin.isEmpty { begin = dates.first ?? "" }
                        if end.isEmpty { end = dates.last ?? "" }
                    } else if dates.count == 1, end.isEmpty {
                        end = dates[0]
                    }
                case .object:
                    if begin.isEmpty {
                        begin = parseDateText(v.str(["startTime", "beginTime", "start", "from", "startDate", "beginDate", "validStartTime"]))
                    }
                    if end.isEmpty {
                        end = parseDateText(v.str(["endTime", "finishTime", "end", "to", "endDate", "expireTime", "expiryTime", "validEndTime"]))
                    }
                default:
                    break
                }
            }
        }
        if end.isEmpty {
            let endHints = ["expire", "expiry", "expiration", "deadline", "due", "invalid", "overdue"]
            let endParts = ["end", "finish", "close", "stop", "until", "last"]
            for (key, values) in fields {
                let looksEnd = endHints.contains(where: { key.contains($0) })
                    || (endParts.contains(where: { key.contains($0) })
                        && (key.contains("time") || key.contains("date") || key.contains("day")))
                guard looksEnd else { continue }
                for v in values {
                    let parsed = parseDateValue(v)
                    if !parsed.isEmpty { end = parsed; break }
                }
                if !end.isEmpty { break }
            }
        }
        if begin.isEmpty {
            for (key, values) in fields {
                let looksBegin = (key.contains("start") || key.contains("begin") || key.contains("from"))
                    && (key.contains("time") || key.contains("date") || key.contains("day"))
                guard looksBegin else { continue }
                for v in values {
                    let parsed = parseDateValue(v)
                    if !parsed.isEmpty { begin = parsed; break }
                }
                if !begin.isEmpty { break }
            }
        }
        if begin.isEmpty || end.isEmpty {
            var texts = allStrings
            if !desc.isEmpty { texts.append(desc) }
            for text in texts {
                let dates = datesInText(text)
                guard !dates.isEmpty else { continue }
                let hasExpireHint = text.contains("到期") || text.contains("截止") || text.contains("过期")
                    || text.contains("有效期") || text.contains("expire") || text.contains("valid")
                if dates.count >= 2, hasExpireHint || text.contains("至") || text.contains("到") || text.contains("-") || text.contains("~") {
                    if begin.isEmpty { begin = dates.first ?? "" }
                    if end.isEmpty { end = dates.last ?? "" }
                } else if dates.count == 1, end.isEmpty, hasExpireHint {
                    end = dates[0]
                }
                if !begin.isEmpty && !end.isEmpty { break }
            }
        }
        if end.isEmpty, !remainText.isEmpty, !begin.isEmpty {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = begin.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
            if let base = f.date(from: begin),
               let days = Int(remainText.filter { $0.isNumber }),
               let expiry = Calendar.current.date(byAdding: .day, value: days, to: base) {
                end = formatDate(expiry, dateOnly: begin.count <= 10)
            }
        }
        var usable = ""
        if !begin.isEmpty || !end.isEmpty {
            usable = begin.isEmpty ? "至 \(end)" : (end.isEmpty ? "\(begin) 起" : "\(begin) 至 \(end)")
        }
        if usable.isEmpty { usable = rangeText }
        if usable.isEmpty { usable = remainText }
        return (usable, end)
    }


    static func date(fromParsed text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = text.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return f.date(from: text)
    }

    // 可用性以服务端 enable / currentDayAvailableCount 为准（实测：未来券、早餐时段外券均为 0），
    // 再叠加本地时间校验（起止、星期、每日时段）兜底。currentChannelCanRedeem 实测全为 false，不作依据。
    static func availability(_ item: JSONValue, now: Date = Date()) -> (available: Bool, reason: String) {
        let status = item.str(["statusText", "status", "useStatusText", "couponStatus"])
        for word in ["已过期", "已失效", "已使用", "不可用", "已作废"] where status.contains(word) {
            return (false, word)
        }
        if let total = item.field(["totalAvailableCount"])?.number, total <= 0 {
            return (false, "已用完")
        }
        let startText = parseDateText(item.str(["tradeStartDateTime", "tradeStartDate", "validStartTime", "startTime", "beginTime"]))
        let endText = parseDateText(item.str(["tradeEndDateTime", "tradeEndDate", "validEndTime", "expireTime", "endTime"]))
        if let end = date(fromParsed: endText) {
            let deadline = endText.count > 10 ? end.addingTimeInterval(59) : Calendar.current.date(byAdding: .day, value: 1, to: end) ?? end
            if now > deadline { return (false, "已过期") }
        }
        if let start = date(fromParsed: startText), now < start {
            return (false, "\(startText) 起可用")
        }
        let weekdays = item.field(["weekdays", "weekDays", "availableWeekdays"])?.list.compactMap { $0.number.map(Int.init) } ?? []
        if !weekdays.isEmpty {
            let today = Calendar.current.component(.weekday, from: now)
            if !weekdays.contains(today) {
                let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
                let text = weekdays.filter { (1...7).contains($0) }.map { names[$0] }.joined(separator: "、")
                return (false, text.isEmpty ? "今日不可用" : "\(text)可用")
            }
        }
        let periods = item.field(["tradeTimePeriods", "timePeriods", "availablePeriods"])?.list ?? []
        if !periods.isEmpty {
            let cal = Calendar.current
            let mins = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
            var labels: [String] = []
            var inside = false
            for period in periods {
                let st = period.str(["startTime", "beginTime", "start"])
                let et = period.str(["endTime", "finishTime", "end"])
                func toMins(_ t: String) -> Int? {
                    let parts = t.split(separator: ":").compactMap { Int($0) }
                    return parts.count >= 2 ? parts[0] * 60 + parts[1] : nil
                }
                if let a = toMins(st), let b = toMins(et) {
                    if mins >= a && mins <= b { inside = true }
                    labels.append("\(String(st.prefix(5)))-\(String(et.prefix(5)))")
                }
            }
            if !labels.isEmpty && !inside {
                return (false, "可用时段 \(labels.joined(separator: "、"))")
            }
        }
        if let enable = item.field(["enable", "enabled", "isEnable", "isEnabled"])?.number, enable == 0 {
            return (false, "今日不可用")
        }
        if let todayCount = item.field(["currentDayAvailableCount", "todayAvailableCount"])?.number, todayCount <= 0 {
            return (false, "今日不可用")
        }
        return (true, "")
    }

    // 渠道以 orderTypes 为准（实测 1=到店、2=外送，与 tags 的 pickup/delivery 完全对应）；
    // 没有时退到 beTypes（1/3/4/5 为到店类、2 为外送）、tags 和单值字段。都判断不了时两边都显示，不藏券。
    static func channels(_ item: JSONValue) -> (inStore: Bool, delivery: Bool) {
        func numbers(_ keys: [String]) -> [Int] {
            for key in keys {
                guard let value = item.field([key]) else { continue }
                let list = value.list.compactMap { $0.number.map(Int.init) }
                if !list.isEmpty { return list }
                if let n = value.number { return [Int(n)] }
                let textNumbers = value.text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if !textNumbers.isEmpty { return textNumbers }
            }
            return []
        }
        let orderTypes = numbers(["orderTypes"])
        if orderTypes.contains(1) || orderTypes.contains(2) {
            return (orderTypes.contains(1), orderTypes.contains(2))
        }
        let beTypes = numbers(["beTypes"])
        if !beTypes.isEmpty {
            return (beTypes.contains(where: { [1, 3, 4, 5].contains($0) }), beTypes.contains(2))
        }
        var tagValues: [String] = []
        for tag in item.field(["tags"])?.list ?? [] {
            tagValues.append(tag.str(["value", "label", "name"]).lowercased())
        }
        let tagInStore = tagValues.contains(where: { $0.contains("pickup") || $0.contains("到店") })
        let tagDelivery = tagValues.contains(where: { $0.contains("delivery") || $0.contains("外送") })
        if tagInStore || tagDelivery { return (tagInStore, tagDelivery) }
        let orderType = numbers(["orderType"])
        if orderType.contains(1) || orderType.contains(2) {
            return (orderType.contains(1), orderType.contains(2))
        }
        let beType = numbers(["beType"])
        if !beType.isEmpty {
            return (beType.contains(where: { [1, 3, 4, 5].contains($0) }), beType.contains(2))
        }
        return (true, true)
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

enum CouponChannelFilter: String, CaseIterable {
    case all = "全部"
    case inStore = "到店"
    case delivery = "外送"
}

struct MyCouponsView: View {
    @EnvironmentObject var store: AppStore
    @State private var coupons: [MyCoupon] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var expanded: Set<String> = []
    @State private var showUnavailable = false
    @State private var detailCoupon: MyCoupon?
    @State private var channelFilter: CouponChannelFilter = .all
    @AppStorage("couponBigCard") private var couponBigCard = true
    @State private var cloudMergeText: String?

    var filteredCoupons: [MyCoupon] {
        switch channelFilter {
        case .all: return coupons
        case .inStore: return coupons.filter { $0.canUseInStore }
        case .delivery: return coupons.filter { $0.canUseDelivery }
        }
    }
    var availableCoupons: [MyCoupon] { filteredCoupons.filter { $0.isAvailable } }
    var unavailableCoupons: [MyCoupon] { filteredCoupons.filter { !$0.isAvailable } }
    func channelCount(_ filter: CouponChannelFilter) -> Int {
        switch filter {
        case .all: return coupons.count
        case .inStore: return coupons.filter { $0.canUseInStore }.count
        case .delivery: return coupons.filter { $0.canUseDelivery }.count
        }
    }
    var emptyText: String {
        channelFilter == .all ? "暂无优惠券" : "暂无\(channelFilter.rawValue)优惠券"
    }

    func groups(from filtered: [MyCoupon]) -> [(key: String, items: [MyCoupon])] {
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
                let availability = CouponFieldSupport.availability(item)
                let channels = CouponFieldSupport.channels(item)
                let couponId = item.str(["couponId", "id", "userCouponId"])
                let couponCode = item.str(["couponCode", "code", "serialNo"])
                let promotionType = item.field(["couponPromotionType"])?.number ?? 0
                let childrenType = item.field(["promotionChildrenType"])?.number ?? 0
                let tagText = (item.field(["tags"])?.list ?? [])
                    .map { $0.str(["value", "label", "name"]) }.joined(separator: " ")
                let isOrderCoupon = promotionType == 2 || childrenType == 31
                    || tagText.contains("order coupon") || tagText.contains("订单券")
                let virtualUnavailableReason = store.virtualCouponUnavailableReason(couponId: couponId)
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
                    productNames: product.names,
                    isAvailable: virtualUnavailableReason == nil && availability.available,
                    unavailableReason: virtualUnavailableReason ?? availability.reason,
                    canUseInStore: channels.inStore,
                    canUseDelivery: channels.delivery,
                    couponId: couponId,
                    couponCode: couponCode,
                    isOrderCoupon: isOrderCoupon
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
            var loaded: [MyCoupon] = []
            do {
                let r = try await store.client.callTool(token: store.token, name: "query-my-coupons", arguments: [:])
                loaded = parse(r)
            } catch {
                errorText = error.localizedDescription
            }
            // 登录模式开着时用官方账号优惠券补图、补到期时间，
            // MCP 没有的券也显示；绑券仍优先用 MCP 的 couponId/couponCode。
            if LoginMode.enabled(LoginMode.couponsKey) {
                let wallet = McdNativeWalletBridge.shared
                await wallet.loadConfiguration()
                if wallet.configured {
                    await wallet.loadCloudCoupons()
                    let originalCount = loaded.count
                    var cloudAdded = 0
                    var cloudFilled = 0
                    var matchedIndices = Set<Int>()
                    for cloud in wallet.cloudCoupons {
                        if let index = (0..<originalCount).first(where: { i in
                            !matchedIndices.contains(i) && (
                                (!loaded[i].couponId.isEmpty && loaded[i].couponId == cloud.id)
                                || loaded[i].id == cloud.id
                                || (!loaded[i].couponCode.isEmpty && loaded[i].couponCode == cloud.code))
                        }) {
                            matchedIndices.insert(index)
                            if loaded[index].image.isEmpty || loaded[index].desc.isEmpty || loaded[index].expireTime.isEmpty {
                                cloudFilled += 1
                                loaded[index] = MyCoupon(
                                    id: loaded[index].id, name: loaded[index].name,
                                    desc: loaded[index].desc.isEmpty ? cloud.discountDesc : loaded[index].desc,
                                    usableTime: loaded[index].usableTime,
                                    expireTime: loaded[index].expireTime.isEmpty ? cloud.tradeEndDateTime : loaded[index].expireTime,
                                    image: loaded[index].image.isEmpty ? cloud.imageURL : loaded[index].image,
                                    statusText: loaded[index].statusText,
                                    productCodes: loaded[index].productCodes,
                                    productNames: loaded[index].productNames,
                                    isAvailable: loaded[index].isAvailable,
                                    unavailableReason: loaded[index].unavailableReason,
                                    canUseInStore: loaded[index].canUseInStore,
                                    canUseDelivery: loaded[index].canUseDelivery,
                                    couponId: loaded[index].couponId,
                                    couponCode: loaded[index].couponCode,
                                    isOrderCoupon: loaded[index].isOrderCoupon)
                            }
                        } else if !cloud.title.isEmpty {
                            cloudAdded += 1
                            loaded.append(MyCoupon(
                                id: cloud.id.isEmpty ? "cloud-\(cloud.code)-\(loaded.count)" : "cloud-\(cloud.id)", name: cloud.title,
                                desc: cloud.discountDesc,
                                usableTime: cloud.datetimeText,
                                expireTime: cloud.tradeEndDateTime,
                                image: cloud.imageURL,
                                statusText: "",
                                isAvailable: cloud.enable != 0,
                                unavailableReason: cloud.enable == 0 ? "当前不可用" : "",
                                canUseInStore: cloud.orderTypes.contains(1) || cloud.orderTypes.isEmpty,
                                canUseDelivery: cloud.orderTypes.contains(2),
                                couponId: cloud.id,
                                couponCode: cloud.code))
                        }
                    }
                    if !loaded.isEmpty { errorText = nil }
                    cloudMergeText = cloudAdded + cloudFilled > 0
                        ? "登录模式优惠券已合并：新增 \(cloudAdded) 张，补齐 \(cloudFilled) 张的图片/到期时间"
                        : "登录模式优惠券已读取，与 MCP 一致，无新增"
                    AppLog.log("cloud", cloudMergeText ?? "")
                }
            }
            coupons = loaded
            store.prefetchExactMealImages(coupons.filter { $0.image.isEmpty }.flatMap { coupon in
                coupon.productCodes.map { (code: $0, name: coupon.productNames.first ?? "") }
            })
        }
    }

    func displayImage(_ c: MyCoupon) -> String {
        if !c.image.isEmpty { return c.image }
        return store.couponPreviewImage(productCodes: c.productCodes, productNames: c.productNames,
                                        name: c.name, desc: c.desc)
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
                Text(c.channelText).font(.caption).foregroundStyle(.orange)
                if !c.usableTime.isEmpty {
                    Text("可用时间：\(c.usableTime)").font(.caption).foregroundStyle(.secondary)
                }
                if !c.expireTime.isEmpty {
                    Text("到期时间：\(c.expireTime)").font(.caption).foregroundStyle(.orange)
                }
                if !c.isAvailable && !c.unavailableReason.isEmpty {
                    Text(c.unavailableReason).font(.caption.bold()).foregroundStyle(.secondary)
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
                Text(c.channelText).font(.caption).foregroundStyle(.orange)
                if !c.usableTime.isEmpty {
                    Text("可用时间：\(c.usableTime)").font(.caption).foregroundStyle(.secondary)
                }
                if !c.expireTime.isEmpty {
                    Text("到期时间：\(c.expireTime)").font(.caption).foregroundStyle(.orange)
                }
                if !c.isAvailable && !c.unavailableReason.isEmpty {
                    Text(c.unavailableReason).font(.caption.bold()).foregroundStyle(.secondary)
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
                    } else if c.isAvailable {
                        Text("去使用").font(.subheadline).fontWeight(.medium).foregroundStyle(.black)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Design.brandYellow, in: Capsule())
                    } else {
                        Text("不可用").font(.subheadline).fontWeight(.medium).foregroundStyle(.secondary)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.gray.opacity(0.15), in: Capsule())
                    }
                }
            }
            .frame(minHeight: 108)
        }
        .padding(12)
        .background(Design.card)
        .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius))
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        .contentShape(Rectangle())
        .opacity(c.isAvailable ? 1 : 0.65)
    }

    @ViewBuilder
    func unavailableHeader() -> some View {
        HStack {
            Text("不可用优惠券（\(unavailableCoupons.count)张）").font(.headline).foregroundStyle(.secondary)
            Spacer()
            Image(systemName: showUnavailable ? "chevron.up" : "chevron.down")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { showUnavailable.toggle() } }
    }

    var body: some View {
        VStack(spacing: 0) {
        Picker("优惠券分类", selection: $channelFilter) {
            ForEach(CouponChannelFilter.allCases, id: \.self) { filter in
                Text(coupons.isEmpty ? filter.rawValue : "\(filter.rawValue) \(channelCount(filter))")
                    .tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Design.pageBackground)
        if let cloudMergeText {
            HStack(spacing: 8) {
                Image(systemName: "person.badge.key").foregroundStyle(.orange)
                Text(cloudMergeText).font(.caption).lineLimit(2)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.10))
        }
        Group {
        if couponBigCard {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if loading && coupons.isEmpty {
                        HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
                    } else if filteredCoupons.isEmpty {
                        Text(emptyText).foregroundStyle(.secondary)
                    } else {
                        ForEach(groups(from: availableCoupons), id: \.key) { group in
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
                        if !unavailableCoupons.isEmpty {
                            unavailableHeader()
                            if showUnavailable {
                                ForEach(groups(from: unavailableCoupons), id: \.key) { group in
                                    if group.items.count == 1, let c = group.items.first {
                                        couponCard(c, count: 1, isGroup: false, isExpanded: false)
                                            .onTapGesture { detailCoupon = c }
                                    } else if let first = group.items.first {
                                        couponCard(first, count: group.items.count, isGroup: true, isExpanded: expanded.contains("unavailable-" + group.key))
                                            .onTapGesture {
                                                let key = "unavailable-" + group.key
                                                if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
                                            }
                                        if expanded.contains("unavailable-" + group.key) {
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
                    }
                }
                .padding(12)
            }
            .background(Design.pageBackground)
        } else {
        List {
            if loading && coupons.isEmpty {
                HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
            } else if filteredCoupons.isEmpty {
                Text(emptyText).foregroundStyle(.secondary)
            } else {
                ForEach(groups(from: availableCoupons), id: \.key) { group in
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
                if !unavailableCoupons.isEmpty {
                    unavailableHeader()
                    if showUnavailable {
                        ForEach(groups(from: unavailableCoupons), id: \.key) { group in
                            if group.items.count == 1, let c = group.items.first {
                                couponRow(c, count: 1, isGroup: false, isExpanded: false)
                                    .onTapGesture { detailCoupon = c }
                            } else if let first = group.items.first {
                                couponRow(first, count: group.items.count, isGroup: true, isExpanded: expanded.contains("unavailable-" + group.key))
                                    .onTapGesture {
                                        let key = "unavailable-" + group.key
                                        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
                                    }
                                if expanded.contains("unavailable-" + group.key) {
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
        }
        }
        }
        .navigationTitle("我的优惠券")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { load() }
        }
        .onAppear { load() }
        .onChange(of: store.virtualCouponUnavailableReasons) { _, _ in
            coupons = coupons.map { coupon in
                var copy = coupon
                if let reason = store.virtualCouponUnavailableReason(couponId: coupon.couponId) {
                    copy.isAvailable = false
                    copy.unavailableReason = reason
                } else if copy.unavailableReason.hasPrefix("当前餐厅不可用") {
                    copy.isAvailable = true
                    copy.unavailableReason = ""
                }
                return copy
            }
        }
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
                        ? store.couponPreviewImage(productCodes: coupon.productCodes,
                                                   productNames: coupon.productNames,
                                                   name: coupon.name, desc: coupon.desc)
                        : coupon.image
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
                    Text(coupon.channelText).foregroundStyle(.orange)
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
                    if !coupon.isAvailable && !coupon.unavailableReason.isEmpty {
                        Text(coupon.unavailableReason).bold().foregroundStyle(.secondary)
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
                Text(coupon.isAvailable ? "去使用" : "不可用").bold().frame(maxWidth: .infinity)
            }
            .disabled(!coupon.isAvailable)
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 1, green: 0.78, blue: 0))
            .foregroundStyle(.black)
            .padding()
        }
        .presentationDetents([.medium, .large])
    }
}
