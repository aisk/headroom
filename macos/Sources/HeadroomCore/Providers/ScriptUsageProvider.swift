import Foundation

/// A usage provider implemented by a provider script and the macOS probes.
public struct ScriptUsageProvider: UsageProvider {
    let document: ProviderModule

    init(document: ProviderModule) {
        self.document = document
    }

    public var id: String { document.id }

    public var displayName: String { document.name }

    public var pauseAutoRefreshWhenSignedOut: Bool { document.pauseWhenSignedOut }

    public func isInstalled() -> Bool {
        CliLocator.find(document.binary, overrideEnvironmentVariable: document.overrideEnvironmentVariable) != nil
    }

    public func fetch() async throws -> UsageSnapshot {
        let session = MacProbeSession()
        defer { session.close() }
        return try await document.fetchSnapshot(context: ScriptContext(functions: session.functions()))
    }
}
