import Foundation

/// The limits of SPEC §7.
enum ScriptLimits {
    static let maxDepth = 256
    static let maxSteps = 1_000_000
    static let maxItems = 1_000_000
    static let maxScalars = 8_388_608

    /// Checks a list's length before it is built.
    static func checkItems(_ count: Int) throws {
        if count > maxItems { throw ScriptError.script("a list has more than \(maxItems) items") }
    }

    /// Checks a string's length before it is built.
    static func checkScalars(_ count: Int) throws {
        if count > maxScalars { throw ScriptError.script("a string has more than \(maxScalars) characters") }
    }

    /// Joins strings after checking the length of the result.
    static func joined(_ parts: [String], separator: String = "") throws -> String {
        let separators = separator.unicodeScalars.count * Swift.max(parts.count - 1, 0)
        try checkScalars(parts.reduce(separators) { $0 + $1.unicodeScalars.count })
        return parts.joined(separator: separator)
    }

    /// Rejects function results over the collection and string limits.
    static func check(_ value: Value) throws -> Value {
        switch value {
        case .list(let items) where items.count > maxItems:
            throw ScriptError.script("a list has more than \(maxItems) items")
        case .map(let map) where map.count > maxItems:
            throw ScriptError.script("a map has more than \(maxItems) items")
        case .string(let text) where text.utf8.count > maxScalars && text.unicodeScalars.count > maxScalars:
            throw ScriptError.script("a string has more than \(maxScalars) characters")
        default:
            return value
        }
    }
}
