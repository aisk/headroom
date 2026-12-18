import Foundation

/// Reads reset descriptions such as "resets Nov 5, 7pm (Asia/Tokyo)" or "Resets 11:30pm (Europe/Paris)" (PROFILE.md §6).
public enum ScriptResetParser {
    private static let timeZoneSuffix = NSRegularExpression(#"\((?<tz>[A-Za-z_]+(?:/[A-Za-z0-9_+\-]+)*)\)\s*$"#)
    private static let resetPrefix = NSRegularExpression(#"^resets?\s*"#, ignoreCase: true)
    private static let separators = NSRegularExpression(#"\s+at\s+|,"#, ignoreCase: true)
    private static let meridiem = NSRegularExpression(#"(?<=\d)\s*(?<meridiem>am|pm)\b"#, ignoreCase: true)

    private static let dateTimeFormats = [
        "MMM d h:mma", "MMM d ha", "MMM d yyyy h:mma", "MMM d yyyy ha",
        "MMMM d h:mma", "MMMM d ha", "MMM d", "MMMM d", "MMM d yyyy",
    ]

    private static let timeOnlyFormats = ["h:mma", "ha", "H:mm"]

    public static func tryParse(_ text: String, now: Date, localTimeZone: TimeZone = .current) -> Date? {
        var value = resetPrefix.replace(in: text.trimmingCharacters(in: .whitespaces), with: "")
        var zone = localTimeZone
        if let match = timeZoneSuffix.firstMatch(in: value) {
            if let identifier = match.group("tz"), let found = TimeZone(identifier: identifier) {
                zone = found
            }
            value = String(value[..<match.range.lowerBound])
        }

        value = separators.replace(in: value, with: " ")
        value = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        value = meridiem.replace(in: value) { ($0.group("meridiem") ?? "").uppercased() }
        guard !value.isEmpty else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.dateComponents([.year, .month, .day], from: now)

        if let time = parse(value, formats: timeOnlyFormats) {
            var components = today
            components.hour = time.hour
            components.minute = time.minute
            guard let candidate = calendar.date(from: components) else { return nil }
            return candidate <= now ? calendar.date(byAdding: .day, value: 1, to: candidate) : candidate
        }

        if let parsed = parse(value, formats: dateTimeFormats) {
            let hasYear = value.split(separator: " ").contains { $0.count == 4 && $0.allSatisfy(\.isNumber) }
            var components = DateComponents(
                year: hasYear ? parsed.year : today.year, month: parsed.month, day: parsed.day,
                hour: parsed.hour, minute: parsed.minute)
            guard var result = calendar.date(from: components) else { return nil }
            if !hasYear && result < now.addingTimeInterval(-86_400) {
                components.year = (components.year ?? 0) + 1
                result = calendar.date(from: components) ?? result
            }
            return result
        }
        return nil
    }

    /// Parses with the first matching format and returns the wall-clock components.
    private static func parse(_ value: String, formats: [String]) -> DateComponents? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.isLenient = false
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return utc.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            }
        }
        return nil
    }
}
