import Foundation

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
