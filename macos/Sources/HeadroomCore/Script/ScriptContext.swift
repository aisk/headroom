import Foundation

/// The context of one call from the host (SPEC §6.3): clock, local time zone, log and the implementations of
/// effectful host functions. Cancellation is the calling task's.
final class ScriptContext {
    let now: () -> Date
    let timeZone: TimeZone
    let log: ((String) -> Void)?
    let functions: [String: ScriptImplementation]

    init(
        functions: [String: ScriptImplementation] = [:], now: @escaping () -> Date = Date.init,
        timeZone: TimeZone = .current, log: ((String) -> Void)? = nil
    ) {
        self.functions = functions
        self.now = now
        self.timeZone = timeZone
        self.log = log
    }
}

/// Timestamps in the `YYYY-MM-DDTHH:MM:SSZ` form of SPEC §5.5.
enum ScriptTime {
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
        parseTime(.string(text))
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
