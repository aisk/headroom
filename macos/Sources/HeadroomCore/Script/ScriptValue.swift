import Foundation

/// An error raised while running a provider script (SPEC §3.5).
public struct ScriptError: Error, Equatable, Sendable, CustomStringConvertible {
    public var kind: String
    public var message: String
    /// Whether `message` already carries a `file:line:` prefix.
    var located = false

    public init(kind: String, message: String) {
        self.kind = kind
        self.message = message
    }

    static func script(_ message: String) -> ScriptError {
        ScriptError(kind: "script", message: message)
    }

    public var description: String { "\(kind): \(message)" }
}

/// A string compared and hashed by Unicode scalar values, never by canonical equivalence.
struct ScriptKey: Hashable {
    let string: String

    static func == (lhs: ScriptKey, rhs: ScriptKey) -> Bool {
        lhs.string.unicodeScalars.elementsEqual(rhs.string.unicodeScalars)
    }

    func hash(into hasher: inout Hasher) {
        for scalar in string.unicodeScalars {
            hasher.combine(scalar.value)
        }
    }
}

/// An insertion-ordered map with string keys.
struct ScriptMap {
    private(set) var keys: [String] = []
    private var storage: [ScriptKey: Value] = [:]

    init() {}

    init(_ entries: [(String, Value)]) {
        for (key, value) in entries {
            self[key] = value
        }
    }

    var count: Int { keys.count }

    var entries: [(String, Value)] {
        keys.map { ($0, storage[ScriptKey(string: $0)]!) }
    }

    subscript(key: String) -> Value? {
        get { storage[ScriptKey(string: key)] }
        set {
            let scriptKey = ScriptKey(string: key)
            if let newValue {
                if storage.updateValue(newValue, forKey: scriptKey) == nil {
                    keys.append(key)
                }
            } else if storage.removeValue(forKey: scriptKey) != nil {
                keys.removeAll { ScriptKey(string: $0) == scriptKey }
            }
        }
    }
}

/// A closure or built-in function. Functions compare by identity.
final class ScriptFunction {
    enum Body {
        case closure(params: [String], body: [ScriptNode], env: ScriptEnv)
        case builtin(ScriptBuiltin)
    }

    let name: String
    let body: Body

    init(name: String, body: Body) {
        self.name = name
        self.body = body
    }
}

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

enum ScriptNumber {
    /// Writes a number the way ECMAScript's Number::toString does.
    static func format(_ value: Double) -> String {
        if value == 0 { return "0" }
        if value < 0 { return "-" + format(-value) }

        // Swift's description is the shortest representation that round-trips; reuse its digits.
        let (digits, exponent) = shortestDigits(value)
        let k = digits.count
        let n = exponent
        if k <= n && n <= 21 {
            return digits + String(repeating: "0", count: n - k)
        }
        if 0 < n && n <= 21 {
            let index = digits.index(digits.startIndex, offsetBy: n)
            return digits[..<index] + "." + digits[index...]
        }
        if -6 < n && n <= 0 {
            return "0." + String(repeating: "0", count: -n) + digits
        }
        let sign = n - 1 >= 0 ? "+" : "-"
        let mantissa = k == 1 ? digits : String(digits.prefix(1)) + "." + digits.dropFirst()
        return mantissa + "e" + sign + String(abs(n - 1))
    }

    /// The significant digits `d1…dk` and the exponent `n` such that value = 0.d1…dk × 10^n.
    private static func shortestDigits(_ value: Double) -> (String, Int) {
        let text = "\(value)"
        var mantissa = text
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = String(text[..<e])
            exponent = Int(text[text.index(after: e)...]) ?? 0
        }

        var integerPart = mantissa
        var fractionPart = ""
        if let dot = mantissa.firstIndex(of: ".") {
            integerPart = String(mantissa[..<dot])
            fractionPart = String(mantissa[mantissa.index(after: dot)...])
        }

        var digits = integerPart + fractionPart
        var pointPosition = integerPart.count + exponent
        while digits.hasPrefix("0") && digits.count > 1 {
            digits.removeFirst()
            pointPosition -= 1
        }
        while digits.hasSuffix("0") && digits.count > 1 {
            digits.removeLast()
        }
        return (digits, pointPosition)
    }

    private static let grammar = try! NSRegularExpression(pattern: #"^[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#)

    /// Parses the number grammar of SPEC §2 after trimming whitespace.
    static func parse(_ text: String) -> Double? {
        let trimmed = ScriptText.trim(text)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard grammar.firstMatch(in: trimmed, range: range) != nil, let value = Double(trimmed), value.isFinite else {
            return nil
        }
        return value == 0 ? 0 : value
    }
}

/// Unicode-scalar based string helpers shared by the built-ins.
enum ScriptText {
    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace
    }

    static func trim(_ text: String, leading: Bool = true, trailing: Bool = true) -> String {
        var scalars = Substring(text).unicodeScalars[...]
        if leading {
            while let first = scalars.first, isWhitespace(first) { scalars.removeFirst() }
        }
        if trailing {
            while let last = scalars.last, isWhitespace(last) { scalars.removeLast() }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func scalars(_ text: String) -> [Unicode.Scalar] {
        Array(text.unicodeScalars)
    }

    static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    static func asciiLower(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (65...90).contains(scalar.value) ? Unicode.Scalar(scalar.value + 32)! : scalar
    }

    static func asciiUpper(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (97...122).contains(scalar.value) ? Unicode.Scalar(scalar.value - 32)! : scalar
    }

    /// Index of the first occurrence of `needle` in `haystack` at or after `start`, in scalars.
    /// Knuth–Morris–Pratt, so the time is linear in both lengths.
    static func indexOf(
        _ needle: [Unicode.Scalar], in haystack: [Unicode.Scalar], from start: Int = 0, ignoreCase: Bool = false
    ) -> Int? {
        let fold: (Unicode.Scalar) -> Unicode.Scalar = ignoreCase ? asciiLower : { $0 }
        let pattern = needle.map(fold)
        guard !pattern.isEmpty else { return start <= haystack.count ? start : nil }
        var failure = [Int](repeating: 0, count: pattern.count)
        var k = 0
        for i in pattern.indices.dropFirst() {
            while k > 0 && pattern[i] != pattern[k] { k = failure[k - 1] }
            if pattern[i] == pattern[k] { k += 1 }
            failure[i] = k
        }
        k = 0
        var i = max(start, 0)
        while i < haystack.count {
            let scalar = fold(haystack[i])
            while k > 0 && scalar != pattern[k] { k = failure[k - 1] }
            if scalar == pattern[k] {
                k += 1
                if k == pattern.count { return i - k + 1 }
            }
            i += 1
        }
        return nil
    }

    static func lastIndexOf(_ needle: [Unicode.Scalar], in haystack: [Unicode.Scalar]) -> Int? {
        guard needle.count <= haystack.count,
              let index = indexOf(Array(needle.reversed()), in: Array(haystack.reversed()))
        else {
            return nil
        }
        return haystack.count - needle.count - index
    }
}
