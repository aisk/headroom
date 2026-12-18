import Foundation

/// Loads and saves `AppSettings`; a missing or corrupt file yields the defaults.
public struct SettingsStore: Sendable {
    public static var defaultURL: URL {
        AppPaths.supportDirectory.appendingPathComponent("settings.json")
    }

    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }
        return settings
    }

    /// Saves the settings; returns false if the file could not be written.
    @discardableResult
    public func save(_ settings: AppSettings) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // An atomic write never leaves a truncated settings file behind.
            try Data(settings.toJSON().utf8).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
