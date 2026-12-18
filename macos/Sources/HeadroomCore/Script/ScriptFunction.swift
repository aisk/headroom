import Foundation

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
