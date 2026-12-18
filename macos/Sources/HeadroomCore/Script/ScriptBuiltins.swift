import Foundation

/// The built-in functions (SPEC §5).
enum ScriptBuiltins {
    static func define(
        _ table: inout [String: ScriptBuiltin], _ name: String, _ minArgs: Int, _ maxArgs: Int?,
        attributes: Set<String> = [], _ run: @escaping ScriptImplementation
    ) {
        table[name] = ScriptBuiltin(name: name, minArgs: minArgs, maxArgs: maxArgs, attributes: attributes, effectful: false, run: run)
    }

    static func standardLibrary() -> [String: ScriptBuiltin] {
        var table = [String: ScriptBuiltin]()
        values(&table)
        collections(&table)
        strings(&table)
        regex(&table)
        time(&table)
        return table
    }

    // MARK: - Time and logging

    private static func time(_ t: inout [String: ScriptBuiltin]) {
        define(&t, "now", 0, 0) { call in
            .string(ScriptTime.format(call.interpreter.context?.now() ?? Date()))
        }
        define(&t, "parse-time", 1, 1) { call in
            ScriptTime.parseTime(call.args[0]).map { .string(ScriptTime.format($0)) } ?? .null
        }
        define(&t, "log", 0, nil) { call in
            if let log = call.interpreter.context?.log {
                log(try call.args.map { try $0.textForm() }.joined())
            }
            return .null
        }
    }

    // MARK: - Values and numbers

    private static func values(_ t: inout [String: ScriptBuiltin]) {
        define(&t, "eq", 2, 2) { .bool(Value.scriptEquals($0.args[0], $0.args[1])) }
        define(&t, "ne", 2, 2) { .bool(!Value.scriptEquals($0.args[0], $0.args[1])) }
        for (name, test) in [
            ("lt", { (c: Int) in c < 0 }), ("le", { $0 <= 0 }), ("gt", { $0 > 0 }), ("ge", { $0 >= 0 }),
        ] {
            define(&t, name, 2, 2) { call in .bool(test(try compare(call))) }
        }
        define(&t, "not", 1, 1) { .bool(!$0.args[0].isTruthy) }

        for (name, operation) in [
            ("add", { (a: Double, b: Double) in a + b }), ("sub", { $0 - $1 }), ("mul", { $0 * $1 }),
        ] {
            define(&t, name, 2, 2) { call in try .checkedNumber(operation(try call.number(0), try call.number(1))) }
        }
        define(&t, "div", 2, 2) { call in
            let divisor = try call.number(1)
            guard divisor != 0 else { throw ScriptError.script("division by zero") }
            return try .checkedNumber(try call.number(0) / divisor)
        }
        define(&t, "mod", 2, 2) { call in
            let divisor = try call.number(1)
            guard divisor != 0 else { throw ScriptError.script("division by zero") }
            return try .checkedNumber(fmod(try call.number(0), divisor))
        }
        define(&t, "min", 1, nil) { call in
            var result = try call.number(0)
            for index in call.args.indices.dropFirst() { result = Swift.min(result, try call.number(index)) }
            return try .checkedNumber(result)
        }
        define(&t, "max", 1, nil) { call in
            var result = try call.number(0)
            for index in call.args.indices.dropFirst() { result = Swift.max(result, try call.number(index)) }
            return try .checkedNumber(result)
        }
        define(&t, "abs", 1, 1) { try .checkedNumber(Swift.abs(try $0.number(0))) }
        define(&t, "floor", 1, 1) { try .checkedNumber(Foundation.floor(try $0.number(0))) }
        define(&t, "ceil", 1, 1) { try .checkedNumber(Foundation.ceil(try $0.number(0))) }
        define(&t, "round", 1, 1) { try .checkedNumber(try $0.number(0).rounded(.toNearestOrAwayFromZero)) }
        define(&t, "clamp", 3, 3) { call in
            .number(min(max(try call.number(0), try call.number(1)), try call.number(2)))
        }
        define(&t, "is-integer", 1, 1) { call in
            guard case .number(let value) = call.args[0] else { return .bool(false) }
            return .bool(value.rounded(.towardZero) == value)
        }
        for (name, test) in [
            ("is-null", { (v: Value) -> Bool in if case .null = v { true } else { false } }),
            ("is-bool", { if case .bool = $0 { true } else { false } }),
            ("is-number", { if case .number = $0 { true } else { false } }),
            ("is-string", { if case .string = $0 { true } else { false } }),
            ("is-list", { if case .list = $0 { true } else { false } }),
            ("is-map", { if case .map = $0 { true } else { false } }),
            ("is-fn", { if case .fn = $0 { true } else { false } }),
        ] {
            define(&t, name, 1, 1) { .bool(test($0.args[0])) }
        }
    }

    private static func compare(_ call: ScriptCall) throws -> Int {
        switch (call.args[0], call.args[1]) {
        case (.number(let a), .number(let b)):
            return a < b ? -1 : (a > b ? 1 : 0)
        case (.string(let a), .string(let b)):
            let x = a.unicodeScalars.map(\.value), y = b.unicodeScalars.map(\.value)
            return x.lexicographicallyPrecedes(y) ? -1 : (x == y ? 0 : 1)
        default:
            throw ScriptError.script("<\(call.element.name)> compares two numbers or two strings")
        }
    }

    // MARK: - Collections

    private static func collections(_ t: inout [String: ScriptBuiltin]) {
        define(&t, "len", 1, 1) { call in
            switch call.args[0] {
            case .string(let s): return .number(Double(s.unicodeScalars.count))
            case .list(let l): return .number(Double(l.count))
            case .map(let m): return .number(Double(m.count))
            default: throw call.typeError(0, "string, list or map")
            }
        }
        define(&t, "at", 2, 2) { call in
            switch (call.args[0], call.args[1]) {
            case (.map(let map), .string(let key)):
                return map[key] ?? .null
            case (.list(let list), .number(let index)):
                guard index.rounded(.towardZero) == index, index >= 0, index < Double(list.count) else { return .null }
                return list[Int(index)]
            case (.null, _):
                return .null
            default:
                return .null
            }
        }
        define(&t, "put", 3, 3) { call in
            var map = try call.map(0)
            map[try call.string(1)] = call.args[2]
            return .map(map)
        }
        define(&t, "has-key", 2, 2) { call in .bool(try call.map(0)[try call.string(1)] != nil) }
        define(&t, "remove", 2, 2) { call in
            var map = try call.map(0)
            map[try call.string(1)] = nil
            return .map(map)
        }
        define(&t, "keys", 1, 1) { .list(try $0.map(0).keys.map(Value.string)) }
        define(&t, "values", 1, 1) { .list(try $0.map(0).entries.map(\.1)) }
        define(&t, "merge", 0, nil) { call in
            var result = ScriptMap()
            for index in call.args.indices {
                for (key, value) in try call.map(index).entries {
                    result[key] = value
                }
            }
            return .map(result)
        }
        define(&t, "append", 2, 2) { .list(try $0.list(0) + [$0.args[1]]) }
        // Results are measured before they are built, so a size limit is hit before the memory is spent (SPEC §7).
        define(&t, "concat", 0, nil) { call in
            let lists = try call.args.indices.map { try call.list($0) }
            try ScriptLimits.checkItems(lists.reduce(0) { $0 + $1.count })
            return .list(Array(lists.joined()))
        }
        define(&t, "flatten", 1, 1) { call in
            let lists = try call.list(0).map { item -> [Value] in
                guard case .list(let inner) = item else { throw ScriptError.script("<flatten> needs a list of lists") }
                return inner
            }
            try ScriptLimits.checkItems(lists.reduce(0) { $0 + $1.count })
            return .list(Array(lists.joined()))
        }
        define(&t, "range", 1, 1) { call in
            let count = try call.integer(0)
            guard count <= ScriptLimits.maxItems else {
                throw ScriptError.script("a list has more than \(ScriptLimits.maxItems) items")
            }
            return .list(count > 0 ? (0..<count).map { .number(Double($0)) } : [])
        }
        define(&t, "first", 1, 1) { try $0.list(0).first ?? .null }
        define(&t, "last", 1, 1) { try $0.list(0).last ?? .null }
        define(&t, "slice", 2, 3) { call in
            func bounds(_ count: Int) throws -> Range<Int> {
                let start = min(max(try call.integer(1), 0), count)
                let end = call.args.count == 3 ? min(max(try call.integer(2), 0), count) : count
                return start..<max(start, end)
            }
            switch call.args[0] {
            case .list(let list): return .list(Array(list[try bounds(list.count)]))
            case .string(let string):
                let scalars = ScriptText.scalars(string)
                return .string(ScriptText.string(scalars[try bounds(scalars.count)]))
            default: throw call.typeError(0, "list or string")
            }
        }
        define(&t, "index-of", 2, 2) { call in
            switch call.args[0] {
            case .list(let list):
                return .number(Double(list.firstIndex { Value.scriptEquals($0, call.args[1]) } ?? -1))
            case .string(let string):
                let index = ScriptText.indexOf(ScriptText.scalars(try call.string(1)), in: ScriptText.scalars(string))
                return .number(Double(index ?? -1))
            default: throw call.typeError(0, "list or string")
            }
        }
        define(&t, "last-index-of", 2, 2) { call in
            switch call.args[0] {
            case .list(let list):
                return .number(Double(list.lastIndex { Value.scriptEquals($0, call.args[1]) } ?? -1))
            case .string(let string):
                let index = ScriptText.lastIndexOf(ScriptText.scalars(try call.string(1)), in: ScriptText.scalars(string))
                return .number(Double(index ?? -1))
            default: throw call.typeError(0, "list or string")
            }
        }
        define(&t, "sort", 1, 1) { call in
            let items = try call.list(0)
            return .list(try sorted(items, keys: items, call))
        }
        define(&t, "sort-by", 2, 2) { call in
            let items = try call.list(0)
            let f = try call.function(1)
            var keys = [Value]()
            for item in items {
                keys.append(try await call.call(f, [item]))
            }
            return .list(try sorted(items, keys: keys, call))
        }
        define(&t, "any", 2, 2) { call in
            let f = try call.function(1)
            for item in try call.list(0) where try await call.call(f, [item]).isTruthy {
                return .bool(true)
            }
            return .bool(false)
        }
        define(&t, "all", 2, 2) { call in
            let f = try call.function(1)
            for item in try call.list(0) where try await !call.call(f, [item]).isTruthy {
                return .bool(false)
            }
            return .bool(true)
        }
        define(&t, "find", 2, 2) { call in
            let f = try call.function(1)
            for item in try call.list(0) where try await call.call(f, [item]).isTruthy {
                return item
            }
            return .null
        }
        define(&t, "find-index", 2, 2) { call in
            let f = try call.function(1)
            for (index, item) in try call.list(0).enumerated() where try await call.call(f, [item]).isTruthy {
                return .number(Double(index))
            }
            return .number(-1)
        }
        define(&t, "fold", 3, 3) { call in
            let f = try call.function(2)
            var accumulator = call.args[1]
            for item in try call.list(0) {
                accumulator = try await call.call(f, [accumulator, item])
            }
            return accumulator
        }
    }

    /// A stable sort by keys that are all numbers or all strings (SPEC §5.2).
    private static func sorted(_ items: [Value], keys: [Value], _ call: ScriptCall) throws -> [Value] {
        let less: (Int, Int) -> Bool
        if keys.allSatisfy({ if case .number = $0 { true } else { false } }) {
            let numbers = keys.map { $0.numberValue! }
            less = { numbers[$0] < numbers[$1] }
        } else if keys.allSatisfy({ if case .string = $0 { true } else { false } }) {
            let strings = keys.map { $0.stringValue!.unicodeScalars.map(\.value) }
            less = { strings[$0].lexicographicallyPrecedes(strings[$1]) }
        } else {
            throw ScriptError.script("<\(call.element.name)> sorts numbers or strings, not a mix")
        }
        // Ties keep their original order.
        let order = items.indices.sorted { less($0, $1) || (!less($1, $0) && $0 < $1) }
        return order.map { items[$0] }
    }

    /// `x` with exactly `digits` decimals, rounded half away from zero on the double's exact value.
    static func toFixed(_ value: Double, digits: Int) -> String {
        // Darwin's printf writes the exact decimal expansion; a double has at most 1074 fractional digits.
        let exact = String(format: "%.1100f", Swift.abs(value))
        let parts = exact.split(separator: ".", maxSplits: 1)
        let integerPart = Array(parts[0].utf8), fraction = Array(parts[1].utf8)
        var kept = integerPart + fraction.prefix(digits)
        if fraction[digits] >= UInt8(ascii: "5") {
            var index = kept.count - 1
            while index >= 0 {
                if kept[index] == UInt8(ascii: "9") {
                    kept[index] = UInt8(ascii: "0")
                    index -= 1
                } else {
                    kept[index] += 1
                    break
                }
            }
            if index < 0 { kept.insert(UInt8(ascii: "1"), at: 0) }
        }
        let integerCount = kept.count - digits
        var text = String(decoding: kept[..<integerCount], as: UTF8.self)
        if digits > 0 {
            text += "." + String(decoding: kept[integerCount...], as: UTF8.self)
        }
        let isZero = kept.allSatisfy { $0 == UInt8(ascii: "0") }
        return value < 0 && !isZero ? "-" + text : text
    }

    // MARK: - Strings

    private static let ansiEscape = try! NSRegularExpression(
        pattern: #"\u001B\[[0-?]*[ -/]*[@-~]|\u001B\][^\u0007\u001B]*(?:\u0007|\u001B\\)|\u001B[@-Z\\-_]"#)

    private static func strings(_ t: inout [String: ScriptBuiltin]) {
        define(&t, "str", 0, nil) { call in
            .string(try ScriptLimits.joined(try call.args.map { try $0.textForm() }))
        }
        define(&t, "contains", 2, 2, attributes: ["ignore-case"]) { call in
            let index = ScriptText.indexOf(
                ScriptText.scalars(try call.string(1)), in: ScriptText.scalars(try call.string(0)),
                ignoreCase: try call.flag("ignore-case"))
            return .bool(index != nil)
        }
        define(&t, "starts-with", 2, 2, attributes: ["ignore-case"]) { call in
            let s = ScriptText.scalars(try call.string(0)), prefix = ScriptText.scalars(try call.string(1))
            guard prefix.count <= s.count else { return .bool(false) }
            return .bool(ScriptText.indexOf(prefix, in: Array(s.prefix(prefix.count)), ignoreCase: try call.flag("ignore-case")) == 0)
        }
        define(&t, "ends-with", 2, 2, attributes: ["ignore-case"]) { call in
            let s = ScriptText.scalars(try call.string(0)), suffix = ScriptText.scalars(try call.string(1))
            guard suffix.count <= s.count else { return .bool(false) }
            return .bool(ScriptText.indexOf(suffix, in: Array(s.suffix(suffix.count)), ignoreCase: try call.flag("ignore-case")) == 0)
        }
        define(&t, "lower", 1, 1) { .string(ScriptText.string(try $0.string(0).unicodeScalars.map(ScriptText.asciiLower))) }
        define(&t, "upper", 1, 1) { .string(ScriptText.string(try $0.string(0).unicodeScalars.map(ScriptText.asciiUpper))) }
        define(&t, "capitalize", 1, 1) { call in
            guard let text = try call.optionalString(0), !ScriptText.trim(text).isEmpty else { return .null }
            var scalars = ScriptText.scalars(text)
            scalars[0] = ScriptText.asciiUpper(scalars[0])
            return .string(ScriptText.string(scalars))
        }
        define(&t, "trim", 1, 1) { .string(ScriptText.trim(try $0.string(0))) }
        define(&t, "trim-end", 1, 1) { .string(ScriptText.trim(try $0.string(0), leading: false)) }
        define(&t, "lines", 1, 1) { .list(splitLines(try $0.string(0)).map(Value.string)) }
        define(&t, "split", 2, 2) { call in
            let separator = ScriptText.scalars(try call.string(1))
            guard !separator.isEmpty else { throw ScriptError.script("<split> needs a non-empty separator") }
            let text = ScriptText.scalars(try call.string(0))
            var parts = [Value]()
            var start = 0
            while let index = ScriptText.indexOf(separator, in: text, from: start) {
                parts.append(.string(ScriptText.string(text[start..<index])))
                start = index + separator.count
            }
            parts.append(.string(ScriptText.string(text[start...])))
            return .list(parts)
        }
        define(&t, "join", 2, 2) { call in
            .string(try ScriptLimits.joined(try call.list(0).map { try $0.textForm() }, separator: try call.string(1)))
        }
        define(&t, "strip-ansi", 1, 1) { call in
            let text = try call.string(0)
            return .string(ansiEscape.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""))
        }
        define(&t, "to-number", 1, 1) { call in
            guard case .string(let text) = call.args[0] else { return .null }
            return ScriptNumber.parse(text).map(Value.number) ?? .null
        }
        define(&t, "to-fixed", 2, 2) { call in
            let value = try call.number(0)
            let digits = try call.integer(1)
            guard (0...20).contains(digits) else { throw ScriptError.script("<to-fixed> takes 0 to 20 digits") }
            guard Swift.abs(value) < 1e21 else {
                throw ScriptError.script("<to-fixed> needs a number below 1e21 in magnitude")
            }
            return .string(toFixed(value, digits: digits))
        }
        define(&t, "to-json", 1, 1) { .string(try ScriptJSON.encode($0.args[0])) }
        define(&t, "json-parse", 1, 1) { try ScriptJSON.parse(try $0.string(0)) }
    }

    static func splitLines(_ text: String) -> [String] {
        var lines = [String]()
        var current = String.UnicodeScalarView()
        var iterator = text.unicodeScalars.makeIterator()
        var pendingCR = false
        while let scalar = iterator.next() {
            if pendingCR {
                pendingCR = false
                if scalar == "\n" { continue }
            }
            if scalar == "\n" || scalar == "\r" {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                pendingCR = scalar == "\r"
            } else {
                current.append(scalar)
            }
        }
        lines.append(String(current))
        return lines
    }

    // MARK: - Regular expressions

    private static let groupName = try! NSRegularExpression(pattern: #"\(\?<([A-Za-z][A-Za-z0-9]*)>"#)
    private static let regexCache = NSCache<NSString, CompiledRegex>()

    final class CompiledRegex {
        let regex: NSRegularExpression
        let groups: [String]

        init(regex: NSRegularExpression, groups: [String]) {
            self.regex = regex
            self.groups = groups
        }
    }

    private static func compile(_ call: ScriptCall) throws -> CompiledRegex {
        guard let pattern = call.attributes["pattern"] else {
            throw ScriptError.script("<\(call.element.name)> needs a pattern")
        }
        var options: NSRegularExpression.Options = [.useUnixLineSeparators]
        if try call.flag("ignore-case") { options.insert(.caseInsensitive) }
        if try call.flag("multiline") { options.insert(.anchorsMatchLines) }
        if try call.flag("dotall") { options.insert(.dotMatchesLineSeparators) }

        let key = "\(options.rawValue)|\(pattern)" as NSString
        if let cached = regexCache.object(forKey: key) { return cached }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            throw ScriptError.script("invalid pattern \(pattern)")
        }

        // NSRegularExpression cannot list group names, so read them from the pattern.
        var groups = [String]()
        for match in groupName.matches(in: pattern, range: NSRange(pattern.startIndex..., in: pattern)) {
            let start = Range(match.range, in: pattern)!.lowerBound
            var backslashes = 0
            var index = start
            while index > pattern.startIndex {
                index = pattern.index(before: index)
                guard pattern[index] == "\\" else { break }
                backslashes += 1
            }
            if backslashes % 2 == 0, let name = Range(match.range(at: 1), in: pattern) {
                groups.append(String(pattern[name]))
            }
        }
        let compiled = CompiledRegex(regex: regex, groups: groups)
        regexCache.setObject(compiled, forKey: key)
        return compiled
    }

    private static func matchMap(_ match: NSTextCheckingResult, _ compiled: CompiledRegex, in text: String) -> Value {
        var map = ScriptMap()
        map["0"] = Range(match.range, in: text).map { .string(String(text[$0])) } ?? .null
        for group in compiled.groups {
            map[group] = Range(match.range(withName: group), in: text).map { .string(String(text[$0])) } ?? .null
        }
        return .map(map)
    }

    static let regexTimeLimit: TimeInterval = 2

    /// The matches of the pattern in `text` (only the first when `first`), stopping the search after
    /// `regexTimeLimit` seconds or when the task is cancelled (SPEC §5.4).
    private static func matches(
        _ compiled: CompiledRegex, in text: String, first: Bool, _ call: ScriptCall
    ) throws -> [NSTextCheckingResult] {
        var found = [NSTextCheckingResult]()
        var timedOut = false, cancelled = false
        let start = Date()
        compiled.regex.enumerateMatches(
            in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)
        ) { match, _, stop in
            if let match {
                found.append(match)
                if first { stop.pointee = true }
            }
            if Date().timeIntervalSince(start) > regexTimeLimit {
                timedOut = true
                stop.pointee = true
            } else if Task.isCancelled {
                cancelled = true
                stop.pointee = true
            }
        }
        if cancelled { throw CancellationError() }
        if timedOut {
            throw ScriptError.script("<\(call.element.name)> took more than \(Int(regexTimeLimit)) seconds")
        }
        return found
    }

    private static func regex(_ t: inout [String: ScriptBuiltin]) {
        let options: Set<String> = ["pattern", "ignore-case", "multiline", "dotall"]
        define(&t, "test", 1, 1, attributes: options) { call in
            let compiled = try compile(call)
            return .bool(!(try matches(compiled, in: try call.string(0), first: true, call)).isEmpty)
        }
        define(&t, "match", 1, 1, attributes: options) { call in
            let compiled = try compile(call)
            let text = try call.string(0)
            guard let match = try matches(compiled, in: text, first: true, call).first else { return .null }
            return matchMap(match, compiled, in: text)
        }
        define(&t, "scan", 1, 1, attributes: options) { call in
            let compiled = try compile(call)
            let text = try call.string(0)
            let found = try matches(compiled, in: text, first: false, call)
            guard found.count <= ScriptLimits.maxItems else {
                throw ScriptError.script("a list has more than \(ScriptLimits.maxItems) items")
            }
            return .list(found.map { matchMap($0, compiled, in: text) })
        }
        define(&t, "replace", 2, 2, attributes: options) { call in
            let compiled = try compile(call)
            let text = try call.string(0)
            let with = try call.string(1)
            let found = try matches(compiled, in: text, first: false, call)
            // Check the size before building the result (SPEC §7).
            let removed = found.reduce(0) { total, match in
                total + (Range(match.range, in: text).map { text[$0].unicodeScalars.count } ?? 0)
            }
            let size = text.unicodeScalars.count - removed + found.count * with.unicodeScalars.count
            guard size <= ScriptLimits.maxScalars else {
                throw ScriptError.script("a string has more than \(ScriptLimits.maxScalars) characters")
            }
            var result = ""
            var position = text.startIndex
            for match in found {
                guard let range = Range(match.range, in: text) else { continue }
                result += text[position..<range.lowerBound]
                result += with
                position = range.upperBound
            }
            result += text[position...]
            return .string(result)
        }
    }
}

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
