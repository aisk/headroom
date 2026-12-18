import Foundation

/// Reads usage from the Grok CLI, with ACP billing support for older versions.
public struct GrokUsageProvider: UsageProvider {
    private static let initializeTimeout: TimeInterval = 30
    private static let requestTimeout: TimeInterval = 20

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

        let result = try await CliProcess.run(executable, ["usage", "--json"], timeout: 30)
        if let snapshot = try Self.parseUsageResult(result, now: Date()) {
            return snapshot
        }
        return try await withJsonRpcProcess(executable, ["agent", "stdio"], displayName: "grok agent") { rpc in
            do {
                _ = try await rpc.request(
                    "initialize", ["protocolVersion": 1, "clientCapabilities": [:]], timeout: Self.initializeTimeout)

                let billing: JSONValue?
                do {
                    billing = try await rpc.request("_x.ai/billing", [:], timeout: Self.requestTimeout)
                } catch let error as JsonRpcError where error.code == JsonRpcError.methodNotFound {
                    throw UsageProviderError("This Grok CLI version does not expose billing; run `grok update`.")
                } catch let error as JsonRpcError where Self.isAuthenticationFailure(error.message) {
                    throw UsageProviderError("Not signed in to Grok. Run `grok login`.", kind: .signInRequired)
                }

                return try GrokBillingParser.parse(billing, now: Date())
            } catch let error as JsonRpcError {
                throw error.asProviderError
            }
        }
    }

    /// Returns nil only when the CLI explicitly rejects the usage command.
    static func parseUsageResult(_ result: CliResult, now: Date) throws -> UsageSnapshot? {
        let stdout = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = "\(stdout)\n\(stderr)".lowercased()
        if isAuthenticationFailure(combined) {
            throw UsageProviderError("Not signed in to Grok. Run `grok login`.", kind: .signInRequired)
        }
        if result.exitCode != 0 {
            let unsupported = ["unknown command", "unrecognized command", "unexpected command", "invalid command"]
                .contains(where: combined.contains)
            if unsupported && combined.contains("usage") {
                return nil
            }
            throw UsageProviderError("Grok usage failed: \(CliProcess.firstLine(stderr) ?? CliProcess.firstLine(stdout) ?? "exit code \(result.exitCode)")")
        }
        if combined.contains("usage limits are managed by your team") {
            return UsageSnapshot(windows: [], fetchedAt: now, note: "Usage limits are managed by your team.")
        }
        guard let json = JSONValue.tryParse(stdout), json.isObject else {
            throw UsageProviderError("Grok returned invalid usage data.")
        }
        guard json["status"]?.stringValue == "ok" else {
            throw UsageProviderError("Grok usage returned an unsuccessful status.")
        }
        guard let used = json["usedPercent"]?.doubleValue, used.isFinite else {
            throw UsageProviderError("Grok returned no usage percentage.")
        }
        let period = json["period"]?.stringValue
        let label = capitalizeFirst(period) ?? "Usage"
        let reset = json["resetsAt"]?.stringValue.flatMap(ISODate.parse)
        var note: String?
        if let partial = json["partialFailure"], partial != .null {
            note = "Some Grok usage information could not be retrieved: \(partial.text)"
        }
        return UsageSnapshot(
            windows: [UsageWindow(group: nil, label: label, usedPercent: min(max(used, 0), 100), resetsAt: reset)],
            fetchedAt: now, plan: json["plan"]?.stringValue, note: note)
    }

    // Grok's billing handler asks for `grok login` verbatim when no credentials are cached.
    static func isAuthenticationFailure(_ message: String) -> Bool {
        let lower = message.lowercased()
        return ["authentication required", "grok login", "not authenticated", "unauthenticated", "unauthorized", "not logged in", "not signed in"]
            .contains(where: lower.contains)
    }
}
