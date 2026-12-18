import Foundation

/// JSON with insertion-ordered objects (SPEC §5.3).
enum ScriptJSON {
    static let maxDepth = 64

    static func parse(_ text: String) throws -> Value {
        var parser = Parser(scalars: ScriptText.scalars(text))
        do {
            parser.skipWhitespace()
            let value = try parser.value(depth: 0)
            parser.skipWhitespace()
            guard parser.atEnd else { throw Parser.Invalid() }
            return value
        } catch is Parser.Invalid {
            throw ScriptError(kind: "general", message: "invalid JSON")
        }
    }

    private struct Parser {
        struct Invalid: Error {}

        let scalars: [Unicode.Scalar]
        var index = 0

        var atEnd: Bool { index >= scalars.count }

        mutating func skipWhitespace() {
            while index < scalars.count, [" ", "\t", "\n", "\r"].contains(scalars[index]) { index += 1 }
        }

        mutating func expect(_ literal: String) throws {
            for scalar in literal.unicodeScalars {
                guard index < scalars.count, scalars[index] == scalar else { throw Invalid() }
                index += 1
            }
        }

        mutating func value(depth: Int) throws -> Value {
            guard depth < ScriptJSON.maxDepth else { throw ScriptError.script("JSON nests deeper than \(ScriptJSON.maxDepth)") }
            guard index < scalars.count else { throw Invalid() }
            switch scalars[index] {
            case "{":
                index += 1
                var map = ScriptMap()
                skipWhitespace()
                if index < scalars.count, scalars[index] == "}" { index += 1; return .map(map) }
                while true {
                    skipWhitespace()
                    let key = try string()
                    skipWhitespace()
                    try expect(":")
                    skipWhitespace()
                    map[key] = try value(depth: depth + 1)
                    skipWhitespace()
                    guard index < scalars.count else { throw Invalid() }
                    if scalars[index] == "," { index += 1; continue }
                    if scalars[index] == "}" { index += 1; return .map(map) }
                    throw Invalid()
                }
            case "[":
                index += 1
                var list = [Value]()
                skipWhitespace()
                if index < scalars.count, scalars[index] == "]" { index += 1; return .list(list) }
                while true {
                    skipWhitespace()
                    list.append(try value(depth: depth + 1))
                    skipWhitespace()
                    guard index < scalars.count else { throw Invalid() }
                    if scalars[index] == "," { index += 1; continue }
                    if scalars[index] == "]" { index += 1; return .list(list) }
                    throw Invalid()
                }
            case "\"":
                return .string(try string())
            case "t":
                try expect("true"); return .bool(true)
            case "f":
                try expect("false"); return .bool(false)
            case "n":
                try expect("null"); return .null
            default:
                return try number()
            }
        }

        mutating func number() throws -> Value {
            let start = index
            func digits() -> Int {
                let begin = index
                while index < scalars.count, ("0"..."9").contains(scalars[index]) { index += 1 }
                return index - begin
            }
            if index < scalars.count, scalars[index] == "-" { index += 1 }
            let integerStart = index
            guard digits() > 0 else { throw Invalid() }
            if scalars[integerStart] == "0" && index - integerStart > 1 { throw Invalid() }
            if index < scalars.count, scalars[index] == "." {
                index += 1
                guard digits() > 0 else { throw Invalid() }
            }
            if index < scalars.count, scalars[index] == "e" || scalars[index] == "E" {
                index += 1
                if index < scalars.count, scalars[index] == "+" || scalars[index] == "-" { index += 1 }
                guard digits() > 0 else { throw Invalid() }
            }
            guard let value = Double(ScriptText.string(scalars[start..<index])), value.isFinite else { throw Invalid() }
            return .number(value == 0 ? 0 : value)
        }

        mutating func string() throws -> String {
            try expect("\"")
            var result = String.UnicodeScalarView()
            while true {
                guard index < scalars.count else { throw Invalid() }
                let scalar = scalars[index]
                index += 1
                switch scalar {
                case "\"":
                    return String(result)
                case "\\":
                    guard index < scalars.count else { throw Invalid() }
                    let escape = scalars[index]
                    index += 1
                    switch escape {
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    case "/": result.append("/")
                    case "b": result.append("\u{08}")
                    case "f": result.append("\u{0C}")
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    case "u":
                        var code = try hex4()
                        if (0xD800...0xDBFF).contains(code), index + 1 < scalars.count,
                           scalars[index] == "\\", scalars[index + 1] == "u"
                        {
                            let saved = index
                            index += 2
                            let low = try hex4()
                            if (0xDC00...0xDFFF).contains(low) {
                                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                            } else {
                                index = saved
                            }
                        }
                        // Lone surrogates cannot be represented as scalars.
                        result.append(Unicode.Scalar(code) ?? "\u{FFFD}")
                    default:
                        throw Invalid()
                    }
                default:
                    guard scalar.value >= 0x20 else { throw Invalid() }
                    result.append(scalar)
                }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= scalars.count else { throw Invalid() }
            var value: UInt32 = 0
            for _ in 0..<4 {
                guard let digit = scalars[index].properties.numericType != nil || ("a"..."f").contains(scalars[index])
                    || ("A"..."F").contains(scalars[index])
                    ? UInt32(String(scalars[index]), radix: 16) : nil
                else { throw Invalid() }
                value = value * 16 + digit
                index += 1
            }
            return value
        }
    }

    static func encode(_ value: Value) throws -> String {
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return ScriptNumber.format(n)
        case .string(let s): return quote(s)
        case .list(let items): return "[" + (try items.map(encode)).joined(separator: ",") + "]"
        case .map(let map):
            return "{" + (try map.entries.map { quote($0.0) + ":" + (try encode($0.1)) }).joined(separator: ",") + "}"
        case .fn:
            throw ScriptError.script("a \(value.typeName) cannot be written as JSON")
        }
    }

    static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{08}": result += "\\b"
            case "\u{0C}": result += "\\f"
            default:
                if scalar.value < 0x20 {
                    result += String(format: "\\u%04x", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}
