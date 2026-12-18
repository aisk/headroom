import Foundation

/// Stands in for a provider whose script could not be loaded, so the panel shows why instead of hiding it.
public struct UnavailableUsageProvider: UsageProvider {
    public let id: String
    public let displayName: String
    let message: String

    public init(id: String, displayName: String, message: String) {
        self.id = id
        self.displayName = displayName
        self.message = message
    }

    public func isInstalled() -> Bool {
        true
    }

    public func fetch() async throws -> UsageSnapshot {
        throw UsageProviderError(message)
    }
}
