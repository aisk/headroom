import Foundation

/// Reads Grok usage through the official non-interactive report: `grok usage --json`.
/// The report is a local subcommand, so no session is created and no prompt is sent.
public struct GrokUsageProvider: UsageProvider {
    // `grok usage` ships with the 2.0 CLI. Older builds might treat "usage" as a prompt, so they are not supported.
    private static let minimumVersion = CliVersion(2, 0, 0)

    public init() {}

    public var id: String { "grok" }

    public var displayName: String { "Grok" }

    public func isInstalled() -> Bool {
        CliLocator.find("grok") != nil
    }

    public func fetch() async throws -> UsageSnapshot {
        guard let executable = CliLocator.find("grok") else {
            throw UsageProviderError("Grok CLI not found. Install Grok Build and run `grok login`.")
        }

        let versionResult = try await CliProcess.run(executable, ["--version"], timeout: 15)
        guard let version = CliProcess.parseVersion(versionResult.standardOutput) else {
            throw UsageProviderError("Could not determine the Grok CLI version; skipping the usage report.")
        }
        if version < Self.minimumVersion {
            throw UsageProviderError(
                "Grok CLI \(version) is too old for usage reports; run `grok update` to get \(Self.minimumVersion) or later.")
        }

        let result = try await CliProcess.run(executable, ["usage", "--json"], timeout: 30)
        return try GrokUsageParser.parse(
            result.standardOutput, now: Date(), exitCode: result.exitCode, stderr: result.standardError)
    }
}
