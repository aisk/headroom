import Foundation

public protocol UsageProvider: Sendable {
    var id: String { get }

    var displayName: String { get }

    /// When signed out, stop automatic refreshes until the user refreshes manually. Used for CLIs
    /// whose usage probe may start an interactive (browser) sign-in when no login is available.
    var pauseAutoRefreshWhenSignedOut: Bool { get }

    /// Whether the backing CLI can be found on this machine.
    func isInstalled() -> Bool

    func fetch() async throws -> UsageSnapshot
}

extension UsageProvider {
    public var pauseAutoRefreshWhenSignedOut: Bool { false }
}
