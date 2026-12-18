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

/// Timestamps in the `YYYY-MM-DDTHH:MM:SSZ` form of SPEC §5.5, in the proleptic Gregorian calendar
/// (Foundation's Gregorian calendar switches to the Julian one before 1582).
enum ScriptTime {
    /// 0001-01-01T00:00:00Z and 9999-12-31T23:59:59Z: the times `format` can write.
    private static let earliest: TimeInterval = -62_135_596_800
    private static let latest: TimeInterval = 253_402_300_799

    /// Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's days_from_civil).
    static func days(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// The proleptic Gregorian date of a day since 1970-01-01 (civil_from_days).
    static func civil(days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// `YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds.
    static func format(_ date: Date) -> String {
        let seconds = Int(Foundation.floor(date.timeIntervalSince1970))
        let dayNumber = seconds >= 0 ? seconds / 86_400 : -((-seconds + 86_399) / 86_400)
        let time = seconds - dayNumber * 86_400
        let (year, month, day) = civil(days: dayNumber)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", year, month, day, time / 3600, time / 60 % 60, time % 60)
    }

    /// Reads `YYYY-MM-DDTHH:MM:SSZ` strings produced by `format`.
    static func parseFormatted(_ text: String) -> Date? {
        parseTime(.string(text))
    }

    private static let isoPattern = try! NSRegularExpression(
        pattern: #"^([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?(Z|z|[+-][0-9]{2}:?[0-9]{2})?)?$"#)

    static func parseTime(_ value: Value) -> Date? {
        guard let seconds = readTime(value), seconds.isFinite else { return nil }
        return Foundation.floor(seconds) >= earliest && Foundation.floor(seconds) <= latest
            ? Date(timeIntervalSince1970: seconds) : nil
    }

    private static func readTime(_ value: Value) -> TimeInterval? {
        switch value {
        case .number(let seconds):
            return seconds
        case .string(let raw):
            let text = ScriptText.trim(raw)
            if let seconds = ScriptNumber.parse(text) {
                return seconds
            }
            guard let match = isoPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
                return nil
            }
            func group(_ index: Int) -> Int? {
                Range(match.range(at: index), in: text).flatMap { Int(text[$0]) }
            }
            let year = group(1)!, month = group(2)!, day = group(3)!
            let hour = group(4) ?? 0, minute = group(5) ?? 0, second = group(6) ?? 0
            guard year >= 1, (1...12).contains(month), (1...daysInMonth(year: year, month: month)).contains(day),
                  hour < 24, minute < 60, second < 60
            else {
                return nil
            }
            var offset = 0
            if let range = Range(match.range(at: 8), in: text) {
                let zone = String(text[range])
                if zone != "Z" && zone != "z" {
                    let digits = zone.dropFirst().replacingOccurrences(of: ":", with: "")
                    let hours = Int(digits.prefix(2))!, minutes = Int(digits.suffix(2))!
                    offset = (hours * 3600 + minutes * 60) * (zone.hasPrefix("-") ? -1 : 1)
                }
            }
            let local = days(year: year, month: month, day: day) * 86_400 + hour * 3600 + minute * 60 + second
            return TimeInterval(local - offset)
        default:
            return nil
        }
    }
}
