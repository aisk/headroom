import Foundation

/// A scope: either a table (built-ins, prelude) or a single `let` binding on top of a parent.
final class ScriptEnv {
    let parent: ScriptEnv?
    private var table: [String: Value]

    init(parent: ScriptEnv?, table: [String: Value] = [:]) {
        self.parent = parent
        self.table = table
    }

    init(parent: ScriptEnv, name: String, value: Value) {
        self.parent = parent
        table = [name: value]
    }

    func lookup(_ name: String) -> Value? {
        var env: ScriptEnv? = self
        while let current = env {
            if let value = current.table[name] { return value }
            env = current.parent
        }
        return nil
    }

    /// Used only to tie the knot of a self-recursive function and to fill tables while loading.
    func set(_ name: String, _ value: Value) {
        table[name] = value
    }

    var names: Set<String> { Set(table.keys) }
}
