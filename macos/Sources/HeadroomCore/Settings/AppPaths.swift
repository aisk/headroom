import Foundation

public enum AppPaths {
    /// `~/Library/Application Support/Headroom`.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Headroom", isDirectory: true)
    }
}
