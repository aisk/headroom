import Foundation

/// Converts the map returned by `fetch` into a snapshot (PROFILE.md §3).
enum FetchResult {
    static func snapshot(_ value: Value, fetchedAt: Date) throws -> UsageSnapshot {
        guard case .map(let map) = value else {
            throw ScriptError.script("fetch must return a map, not \(value.typeName)")
        }
        try checkKeys(map, allowed: ["windows", "account", "plan", "note"], what: "result")

        var windows = [UsageWindow]()
        switch map["windows"] ?? .null {
        case .null:
            break
        case .list(let items):
            for item in items {
                guard case .map(let window) = item else { throw ScriptError.script("a window must be a map") }
                windows.append(try self.window(window))
            }
        default:
            throw ScriptError.script("windows must be a list")
        }

        return UsageSnapshot(
            windows: windows, fetchedAt: fetchedAt,
            account: try optionalString(map, "account"), plan: try optionalString(map, "plan"),
            note: try optionalString(map, "note"))
    }

    private static func window(_ map: ScriptMap) throws -> UsageWindow {
        try checkKeys(map, allowed: ["label", "used", "group", "resets-at", "reset-text"], what: "window")
        guard case .string(let label)? = map["label"] else { throw ScriptError.script("a window needs a string label") }
        guard case .number(let used)? = map["used"] else { throw ScriptError.script("a window needs a number used") }
        var resetsAt: Date?
        if let text = try optionalString(map, "resets-at") {
            guard let date = ScriptTime.parseFormatted(text) else {
                throw ScriptError.script("resets-at must be YYYY-MM-DDTHH:MM:SSZ, not \(text)")
            }
            resetsAt = date
        }
        return UsageWindow(
            group: try optionalString(map, "group"), label: HeadroomProfile.displayText(label), usedPercent: min(max(used, 0), 100),
            resetsAt: resetsAt, resetDescription: try optionalString(map, "reset-text"))
    }

    private static func checkKeys(_ map: ScriptMap, allowed: Set<String>, what: String) throws {
        if let unknown = map.keys.first(where: { !allowed.contains($0) }) {
            throw ScriptError.script("unknown \(what) key \(unknown)")
        }
    }

    private static func optionalString(_ map: ScriptMap, _ key: String) throws -> String? {
        switch map[key] {
        case nil, .null?: return nil
        case .string(let value)?: return HeadroomProfile.displayText(value)
        case let other?: throw ScriptError.script("\(key) must be a string or null, not \(other.typeName)")
        }
    }
}
