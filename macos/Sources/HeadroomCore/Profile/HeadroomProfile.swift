import Foundation

/// The Headroom profile `headroom/1` (core/PROFILE.md): host functions, provider modules and results.
enum HeadroomProfile {
    static let name = "headroom/1"
    static let fetchDeadline: TimeInterval = 180
    /// After the deadline, how long a cancelled fetch gets to stop before it fails anyway.
    static let stopGrace: TimeInterval = 10

    /// The failure of a provider whose fetch outlived `fetchDeadline` (PROFILE.md §8).
    static func deadlineMessage(_ name: String) -> String {
        "\(name) did not finish its usage check within \(Int(fetchDeadline))s."
    }

    static let probeNames = [
        "grok-version", "grok-usage", "agy-version", "agy-usage",
        "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
    ]

    static let maxText = 500

    /// Text from a CLI made safe to show: tabs and line breaks become spaces, other control characters and
    /// bidirectional controls become `?`, and it is cut to `maxText` characters (PROFILE.md §3).
    static func displayText(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            if count == maxText {
                scalars.removeLast()
                scalars.append("…")
                break
            }
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: scalars.append(" ")
            case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: scalars.append("?")
            default: scalars.append(scalar)
            }
            count += 1
        }
        return String(scalars)
    }

    /// An engine with the profile's host functions and its prelude.
    static func makeEngine(prelude: Data) async throws -> ScriptEngine {
        let engine = ScriptEngine(profile: name)
        engine.register("parse-reset", 1, 1) { call in
            let context = call.interpreter.context
            let date = ResetParser.tryParse(
                try call.string(0), now: context?.now() ?? Date(), localTimeZone: context?.timeZone ?? .current)
            return date.map { .string(ScriptTime.format($0)) } ?? .null
        }
        for probe in probeNames {
            // Each fetch supplies the probes through its context.
            engine.register(probe, 0, 0, effectful: true)
        }
        try await engine.loadPrelude(prelude, file: "prelude.xml")
        return engine
    }
}
