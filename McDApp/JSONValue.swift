import Foundation

enum JSONValue: Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v):
            if v == v.rounded() && abs(v) < 9e15 { try c.encode(Int64(v)) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var dict: [String: JSONValue] {
        if case .object(let d) = self { return d }
        return [:]
    }
    var list: [JSONValue] {
        if case .array(let a) = self { return a }
        return []
    }
    var text: String {
        switch self {
        case .string(let s): return s
        case .number(let n):
            if n == n.rounded() { return String(Int64(n)) }
            return String(n)
        case .bool(let b): return b ? "是" : "否"
        default: return ""
        }
    }
    var number: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }
    func field(_ keys: [String]) -> JSONValue? {
        for k in keys {
            if let v = dict[k] { return v }
        }
        return nil
    }
    func str(_ keys: [String]) -> String {
        field(keys)?.text ?? ""
    }
}

func findArrays(_ value: JSONValue, depth: Int = 0) -> [[JSONValue]] {
    guard depth < 6 else { return [] }
    switch value {
    case .array(let a):
        var out: [[JSONValue]] = []
        if a.contains(where: { if case .object = $0 { return true }; return false }) { out.append(a) }
        for item in a { out += findArrays(item, depth: depth + 1) }
        return out
    case .object(let d):
        var out: [[JSONValue]] = []
        for v in d.values { out += findArrays(v, depth: depth + 1) }
        return out
    default:
        return []
    }
}

func findString(_ value: JSONValue, keyContains: String, depth: Int = 0) -> String? {
    guard depth < 8 else { return nil }
    switch value {
    case .object(let d):
        for (k, v) in d {
            if k.lowercased().contains(keyContains), case .string(let s) = v, s.hasPrefix("http") {
                return s
            }
        }
        for v in d.values {
            if let s = findString(v, keyContains: keyContains, depth: depth + 1) { return s }
        }
        return nil
    case .array(let a):
        for v in a {
            if let s = findString(v, keyContains: keyContains, depth: depth + 1) { return s }
        }
        return nil
    default:
        return nil
    }
}

func formatPrice(_ raw: Double) -> String {
    let cents = NSDecimalNumber(decimal: (Decimal(string: String(raw)) ?? 0) * 100)
        .rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .plain, scale: 0, raiseOnExactness: false,
            raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false))
    return String(format: "¥%.2f", cents.doubleValue / 100)
}
