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
