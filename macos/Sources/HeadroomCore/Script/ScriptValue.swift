import Foundation

enum Value {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case list([Value])
    case map(ScriptMap)
    case fn(ScriptFunction)

    /// A number result; NaN and infinities never escape (SPEC §2).
    static func checkedNumber(_ value: Double) throws -> Value {
        guard value.isFinite else {
            throw ScriptError.script("arithmetic produced a non-finite number")
        }
        return .number(value == 0 ? 0 : value)
    }

    var typeName: String {
        switch self {
        case .null: "null"
        case .bool: "bool"
        case .number: "number"
        case .string: "string"
        case .list: "list"
        case .map: "map"
        case .fn: "fn"
        }
    }

    var isTruthy: Bool {
        switch self {
        case .null: false
        case .bool(let value): value
        default: true
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var mapValue: ScriptMap? {
        if case .map(let value) = self { return value }
        return nil
    }

    var listValue: [Value]? {
        if case .list(let value) = self { return value }
        return nil
    }

    /// Equality as defined in SPEC §2.
    static func scriptEquals(_ lhs: Value, _ rhs: Value) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null):
            return true
        case (.bool(let a), .bool(let b)):
            return a == b
        case (.number(let a), .number(let b)):
            return a == b
        case (.string(let a), .string(let b)):
            return a.unicodeScalars.elementsEqual(b.unicodeScalars)
        case (.list(let a), .list(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { scriptEquals($0, $1) }
        case (.map(let a), .map(let b)):
            guard a.count == b.count else { return false }
            return a.entries.allSatisfy { key, value in
                b[key].map { scriptEquals(value, $0) } ?? false
            }
        case (.fn(let a), .fn(let b)):
            return a === b
        default:
            return false
        }
    }

    /// The text form used by `str`, `join`, `fail` and `log` (SPEC §2).
    func textForm() throws -> String {
        switch self {
        case .null: return ""
        case .bool(let value): return value ? "true" : "false"
        case .number(let value): return ScriptNumber.format(value)
        case .string(let value): return value
        case .list, .map, .fn:
            throw ScriptError.script("a \(typeName) has no text form; use to-json")
        }
    }
}
