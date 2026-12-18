import Foundation

/// Parses the report printed by `grok usage --json`.
public enum GrokUsageParser {
    private static let teamManagedMessage = "Usage limits are managed by your team."

    /// - Parameters:
    ///   - exitCode: Exit code of grok; a failed run is classified from its output instead of parsed.
    ///   - stderr: Standard error of grok, used only for failed runs.
    public static func parse(_ output: String, now: Date, exitCode: Int32 = 0, stderr: String? = nil) throws -> UsageSnapshot {
        let stdout = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard exitCode == 0 else {
            let detail = "\(stderr ?? "")\n\(stdout)"
            if isAuthenticationFailure(detail) {
                throw UsageProviderError("Not signed in to Grok. Run `grok login`.", kind: .signInRequired)
            }
            throw UsageProviderError("Grok usage failed: \(CliProcess.firstLine(detail) ?? "exit code \(exitCode)")")
        }

        // Team-metered deployments print a plain sentence instead of JSON.
        if stdout.localizedCaseInsensitiveContains(teamManagedMessage) {
            return UsageSnapshot(windows: [], fetchedAt: now, note: teamManagedMessage)
        }

        guard let root = JSONValue.tryParse(stdout), root.isObject else {
            throw UsageProviderError("Grok returned an unreadable usage report.")
        }

        let status = root["status"]?.stringValue
        guard status == "ok" else {
            throw UsageProviderError("Grok usage report failed (\(status ?? "unknown status")).")
        }

        guard let used = root["usedPercent"]?.doubleValue, used.isFinite else {
            throw UsageProviderError("Grok reported no usage percentage.")
        }

        let window = UsageWindow(
            group: nil,
            label: capitalizeFirst(root["period"]?.stringValue) ?? "Usage",
            usedPercent: min(max(used, 0), 100),
            resetsAt: root["resetsAt"]?.stringValue.flatMap(ISODate.parse))
        return UsageSnapshot(
            windows: [window], fetchedAt: now, plan: root["plan"]?.stringValue,
            note: partialFailureNote(root["partialFailure"]))
    }

    static func isAuthenticationFailure(_ message: String) -> Bool {
        let lower = message.lowercased()
        return ["not signed in", "not logged in", "not authenticated", "unauthenticated", "authentication required", "grok login"]
            .contains(where: lower.contains)
    }

    private static func partialFailureNote(_ node: JSONValue?) -> String? {
        guard let node, node != .null else {
            return nil
        }
        // Only a plain message is shown; structured details are not meant for display.
        if let message = node.stringValue, !message.isEmpty {
            return "Some Grok usage information could not be retrieved: \(message)"
        }
        return "Some Grok usage information could not be retrieved."
    }
}
