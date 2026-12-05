import Foundation

/// The core speaks JSON. A small dynamic value keeps the views close to the core's own shapes (the same keys the QML
/// pages read) without a model type for each of its dozens of states.
enum JSON: Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(any v: Any?) {
        switch v {
        case nil, is NSNull: self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { JSON(any: $0) })
        case let d as [String: Any]: self = .object(d.mapValues { JSON(any: $0) })
        default: self = .null
        }
    }

    init(data: Data) {
        let v = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        self.init(any: v)
    }

    init(text: String) { self.init(data: Data(text.utf8)) }

    subscript(key: String) -> JSON {
        if case .object(let d) = self { return d[key] ?? .null }
        return .null
    }

    subscript(index: Int) -> JSON {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return .null
    }

    var str: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return ""
        }
    }
    /// The text, or nil when it is missing or empty.
    var text: String? { let s = str; return s.isEmpty ? nil : s }
    var num: Double { if case .number(let n) = self { return n }; return Double(str) ?? 0 }
    var int: Int { Int(num) }
    var bool: Bool {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "true"
        default: return false
        }
    }
    var arr: [JSON] { if case .array(let a) = self { return a }; return [] }
    var obj: [String: JSON] { if case .object(let d) = self { return d }; return [:] }
    var isNull: Bool { if case .null = self { return true }; return false }
    var url: URL? { text.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : URL(string: $0) } }

    /// Back to Foundation values (for commands that hand an item back to the core).
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.any }
        case .object(let d): return d.mapValues { $0.any }
        }
    }
}
