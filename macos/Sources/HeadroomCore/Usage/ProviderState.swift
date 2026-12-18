import Foundation

@MainActor
public final class ProviderState: Identifiable {
    public nonisolated let provider: any UsageProvider

    public nonisolated var id: String { provider.id }

    public internal(set) var snapshot: UsageSnapshot?

    public internal(set) var error: String?

    /// The last refresh found the CLI signed out or its credentials expired.
    public internal(set) var needsSignIn = false

    /// Automatic refreshes are suspended until the user refreshes manually.
    public var isAutoRefreshPaused: Bool { needsSignIn && provider.pauseAutoRefreshWhenSignedOut }

    public internal(set) var isRefreshing = false

    public internal(set) var isInstalled = true

    /// Turned off by the user: never polled and not shown.
    public internal(set) var isEnabled = true

    public internal(set) var lastAttempt: Date?

    init(provider: any UsageProvider) {
        self.provider = provider
    }
}
