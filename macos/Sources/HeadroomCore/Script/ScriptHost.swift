import Foundation

/// Per-fetch host state: the clock, the local time zone and the probes (SPEC §5.5, §8).
final class ScriptHost {
    typealias Probe = () async throws -> Value

    let now: () -> Date
    let timeZone: TimeZone
    let probes: [String: Probe]

    init(now: @escaping () -> Date = Date.init, timeZone: TimeZone = .current, probes: [String: Probe]) {
        self.now = now
        self.timeZone = timeZone
        self.probes = probes
    }
}

/// Time, version, logging and probe built-ins.
enum ScriptHostBuiltins {
    static let probeNames = [
        "grok-version", "grok-usage", "agy-version", "agy-usage",
        "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
    ]

    static func define(_ t: inout [String: ScriptBuiltin]) {
        ScriptBuiltins.define(&t, "version", 1, 1) { call in
            guard let text = try call.optionalString(0) else { return .null }
            return CliProcess.parseVersion(text).map { .string($0.description) } ?? .null
        }
        ScriptBuiltins.define(&t, "version-compare", 2, 2) { call in
            guard let a = CliProcess.parseVersion(try call.string(0)), let b = CliProcess.parseVersion(try call.string(1)) else {
                throw ScriptError.script("<version-compare> needs two versions")
            }
            return .number(a < b ? -1 : (a == b ? 0 : 1))
        }
        ScriptBuiltins.define(&t, "now", 0, 0) { call in
            .string(format(call.interpreter.host?.now() ?? Date()))
        }
        ScriptBuiltins.define(&t, "parse-time", 1, 1) { call in
            parseTime(call.args[0]).map { .string(format($0)) } ?? .null
        }
        ScriptBuiltins.define(&t, "parse-reset", 1, 1) { call in
            let host = call.interpreter.host
            let date = ClaudeResetParser.tryParse(
                try call.string(0), now: host?.now() ?? Date(), localTimeZone: host?.timeZone ?? .current)
            return date.map { .string(format($0)) } ?? .null
        }
        ScriptBuiltins.define(&t, "log", 0, nil) { call in
            #if DEBUG
            let text = try call.args.map { try $0.textForm() }.joined()
            FileHandle.standardError.write(Data("[script] \(text)\n".utf8))
            #endif
            return .null
        }
        for name in probeNames {
            ScriptBuiltins.define(&t, name, 0, 0, host: true) { call in
                guard let probe = call.interpreter.host?.probes[name] else {
                    throw ScriptError.script("probe \(name) is not available")
                }
                return try await probe()
            }
        }
    }

    private static let utc = TimeZone(identifier: "UTC")!

    /// `YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds.
    static func format(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let seconds = Foundation.floor(date.timeIntervalSince1970)
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: seconds))
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// Reads `YYYY-MM-DDTHH:MM:SSZ` strings produced by `format`.
    static func parseFormatted(_ text: String) -> Date? {
        guard case .some(let date) = parseTime(.string(text)) else { return nil }
        return date
    }

    private static let isoPattern = try! NSRegularExpression(
        pattern: #"^([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?(Z|z|[+-][0-9]{2}:?[0-9]{2})?)?$"#)

    static func parseTime(_ value: Value) -> Date? {
        switch value {
        case .number(let seconds):
            return Date(timeIntervalSince1970: seconds)
        case .string(let raw):
            let text = ScriptText.trim(raw)
            if let seconds = ScriptNumber.parse(text) {
                return Date(timeIntervalSince1970: seconds)
            }
            guard let match = isoPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
                return nil
            }
            func group(_ index: Int) -> String? {
                Range(match.range(at: index), in: text).map { String(text[$0]) }
            }
            var components = DateComponents()
            components.year = Int(group(1)!)
            components.month = Int(group(2)!)
            components.day = Int(group(3)!)
            components.hour = group(4).flatMap { Int($0) } ?? 0
            components.minute = group(5).flatMap { Int($0) } ?? 0
            components.second = group(6).flatMap { Int($0) } ?? 0
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = utc
            guard components.isValidDate(in: calendar), let base = calendar.date(from: components) else {
                return nil
            }
            var offset = 0
            if let zone = group(8), zone != "Z", zone != "z" {
                let digits = zone.dropFirst().replacingOccurrences(of: ":", with: "")
                let hours = Int(digits.prefix(2))!, minutes = Int(digits.suffix(2))!
                offset = (hours * 3600 + minutes * 60) * (zone.hasPrefix("-") ? -1 : 1)
            }
            return base.addingTimeInterval(TimeInterval(-offset))
        default:
            return nil
        }
    }
}
