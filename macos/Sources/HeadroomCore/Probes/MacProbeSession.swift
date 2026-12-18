import Foundation

/// The macOS probes (PROFILE.md §5). One session serves one fetch: it locates binaries and caches versions.
final class MacProbeSession: @unchecked Sendable {
    struct CLI {
        let binary: String
        let overrideVariable: String?
        let name: String
        let minimum: CliVersion?
        let versionTimeout: TimeInterval
    }

    static let grok = CLI(binary: "grok", overrideVariable: nil, name: "Grok CLI", minimum: CliVersion(2, 0, 0), versionTimeout: 15)
    static let agy = CLI(
        binary: "agy", overrideVariable: "ANTIGRAVITY_CLI_PATH", name: "agy CLI", minimum: CliVersion(1, 1, 11), versionTimeout: 10)
    static let claude = CLI(
        binary: "claude", overrideVariable: nil, name: "Claude Code", minimum: CliVersion(2, 0, 0), versionTimeout: 15)
    static let codex = CLI(binary: "codex", overrideVariable: nil, name: "Codex CLI", minimum: nil, versionTimeout: 0)

    /// The host's own table of what each provider runs (PROFILE.md §9): the probes take binaries from here, never
    /// from the scripts. Tests check that the scripts' metadata agrees.
    static let clis: [String: CLI] = ["antigravity": agy, "claude": claude, "codex": codex, "grok": grok]

    static let claudeProbeDirectoryName = "ClaudeProbe"
    private static let claudeProbeSettings = #"{"remoteControlAtStartup":false,"disableAllHooks":true}"#

    private var located: [String: String] = [:]
    private var versions: [String: String?] = [:]
    private var agyDirectory: URL?
    private var claudeRan = false

    /// The probes, as implementations of the profile's effectful host functions. A probe's own failures are
    /// already script errors; anything else it runs into becomes a `general` error, which scripts can catch.
    func functions() -> [String: ScriptImplementation] {
        probes().mapValues { probe -> ScriptImplementation in
            return { _ in
                do {
                    return try await probe()
                } catch let error as ScriptError {
                    throw error
                } catch let error as CancellationError {
                    throw error
                } catch {
                    throw ScriptError(kind: "general", message: error.localizedDescription)
                }
            }
        }
    }

    func probes() -> [String: () async throws -> Value] {
        [
            "grok-version": { try await self.version(Self.grok) },
            "grok-usage": { try await self.grokUsage() },
            "agy-version": { try await self.version(Self.agy) },
            "agy-usage": { try await self.agyUsage() },
            "claude-version": { try await self.version(Self.claude) },
            "claude-auth-status": { try await self.claudeAuthStatus() },
            "claude-usage": { try await self.claudeUsage() },
            "codex-usage": { try await self.codexUsage() },
        ]
    }

    /// Removes what the fetch left behind: the agy temp directory and Claude's probe transcripts.
    func close() {
        if let agyDirectory {
            try? FileManager.default.removeItem(at: agyDirectory)
        }
        if claudeRan {
            Self.cleanupClaudeTranscripts(claudeProbeDirectory)
        }
    }

    // MARK: - Common

    private func locate(_ cli: CLI) throws -> String {
        if let path = located[cli.binary] { return path }
        guard let path = CliLocator.find(cli.binary, overrideEnvironmentVariable: cli.overrideVariable) else {
            throw ScriptError(kind: "not-found", message: "\(cli.name) not found.")
        }
        located[cli.binary] = path
        return path
    }

    private struct Context {
        var workingDirectory: String?
        var environment: [String: String?] = [:]
    }

    private func context(_ cli: CLI) -> Context {
        switch cli.binary {
        case Self.agy.binary:
            let directory = agyProbeDirectory()
            return Context(workingDirectory: directory.path, environment: agyEnvironment(directory))
        case Self.claude.binary:
            claudeRan = true
            return Context(workingDirectory: claudeProbeDirectory.path)
        default:
            return Context()
        }
    }

    private func run(_ cli: CLI, _ arguments: [String], _ context: Context, timeout: TimeInterval) async throws -> Value {
        let executable = try locate(cli)
        do {
            let result = try await CliProcess.run(
                executable, arguments, workingDirectory: context.workingDirectory, environment: context.environment,
                timeout: timeout)
            return .map(ScriptMap([
                ("code", .number(Double(result.exitCode))),
                ("stdout", .string(result.standardOutput)),
                ("stderr", .string(result.standardError)),
            ]))
        } catch let error as CliError {
            throw Self.scriptError(error, executable: executable)
        }
    }

    private func version(_ cli: CLI) async throws -> Value {
        if let cached = versions[cli.binary] {
            return cached.map(Value.string) ?? .null
        }
        let result = try await run(cli, ["--version"], context(cli), timeout: cli.versionTimeout)
        let version = CliProcess.parseVersion(result.mapValue?["stdout"]?.stringValue)?.description
        versions[cli.binary] = .some(version)
        return version.map(Value.string) ?? .null
    }

    /// The host-side version gate: never run a main command on an unknown or old CLI.
    private func requireVersion(_ cli: CLI, probe: String) async throws {
        guard let minimum = cli.minimum else { return }
        let found = try await version(cli).stringValue.flatMap(CliProcess.parseVersion)
        guard let found, found >= minimum else {
            throw ScriptError.script(
                "\(probe) needs \(cli.name) \(minimum) or later (found \(found?.description ?? "an unknown version")); check the version first")
        }
    }

    // MARK: - Grok

    private func grokUsage() async throws -> Value {
        try await requireVersion(Self.grok, probe: "grok-usage")
        return try await run(Self.grok, ["usage", "--json"], context(Self.grok), timeout: 30)
    }

    // MARK: - Antigravity

    private func agyProbeDirectory() -> URL {
        if let agyDirectory { return agyDirectory }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-agy-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        agyDirectory = directory
        return directory
    }

    private func agyEnvironment(_ directory: URL) -> [String: String?] {
        // A launcher that always fails keeps a background probe from opening browser sign-in tabs.
        // Besides $BROWSER, macOS tools usually run `open` from PATH, so shadow it as well.
        let launcherDirectory = directory.appendingPathComponent("bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: launcherDirectory, withIntermediateDirectories: true)
        for name in ["no-browser", "open", "xdg-open"] {
            let url = launcherDirectory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? "#!/bin/sh\nexit 1\n".write(to: url, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
        return [
            // Passive probes must never trigger a CLI self-update. agy only accepts the literal "true".
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            "BROWSER": launcherDirectory.appendingPathComponent("no-browser").path,
            "NO_COLOR": "1",
            "PATH": launcherDirectory.path + ":" + CliLocator.searchPath,
        ]
    }

    private func agyUsage() async throws -> Value {
        try await requireVersion(Self.agy, probe: "agy-usage")
        return try await run(Self.agy, ["-p", "/usage", "--output-format", "json"], context(Self.agy), timeout: 90)
    }

    // MARK: - Claude Code

    private var claudeProbeDirectory: URL {
        let directory = AppPaths.supportDirectory.appendingPathComponent(Self.claudeProbeDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Claude Code names a project folder after its path with every non-alphanumeric character replaced by "-".
    static func claudeProjectName(_ probeDirectory: URL) -> String {
        let path = probeDirectory.standardizedFileURL.path
        return String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// Claude Code records every run as a project transcript. Remove the ones created by the probe directory
    /// so background polling does not clutter the user's history.
    static func cleanupClaudeTranscripts(_ probeDirectory: URL) {
        var configDirectory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? ""
        if configDirectory.trimmingCharacters(in: .whitespaces).isEmpty {
            configDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
        }

        let projectName = claudeProjectName(probeDirectory)
        // Only ever delete the folder that belongs to our own probe directory.
        guard projectName.hasSuffix("-Headroom-" + claudeProbeDirectoryName) else {
            return
        }

        let projectDirectory = URL(fileURLWithPath: configDirectory)
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(projectName, isDirectory: true)
        // Best effort; a leftover transcript is harmless.
        try? FileManager.default.removeItem(at: projectDirectory)
    }

    private func claudeAuthStatus() async throws -> Value {
        try await requireVersion(Self.claude, probe: "claude-auth-status")
        return try await run(Self.claude, ["auth", "status", "--json"], context(Self.claude), timeout: 15)
    }

    private func claudeUsage() async throws -> Value {
        try await requireVersion(Self.claude, probe: "claude-usage")
        let settings = claudeProbeDirectory.appendingPathComponent("probe-settings.json")
        try? Self.claudeProbeSettings.write(to: settings, atomically: true, encoding: .utf8)
        var context = context(Self.claude)
        context.environment["NO_COLOR"] = "1"
        // --strict-mcp-config skips the user's MCP servers; the settings disable hooks and remote control
        // for this process only, leaving saved settings untouched.
        return try await run(Self.claude, ["--strict-mcp-config", "--settings", settings.path, "/usage"], context, timeout: 60)
    }

    // MARK: - Codex

    private func codexUsage() async throws -> Value {
        let executable = try locate(Self.codex)
        // Read-only sandbox and no approvals: the server is only used for account queries.
        let rpc = try JsonRpcClient.start(executable, ["-s", "read-only", "-a", "never", "app-server"], label: "codex app-server")
        return try await withTaskCancellationHandler {
            do {
                let clientInfo = ScriptMap([("clientInfo", .map(ScriptMap([("name", .string("headroom")), ("version", .string("0.1.0"))])))])
                _ = try await rpc.request("initialize", params: .map(clientInfo), timeout: 30)
                try await rpc.notify("initialized")
                let (account, accountError) = try await Self.capture { try await rpc.request("account/read", params: .map(ScriptMap()), timeout: 20) }
                let (limits, limitsError) = try await Self.capture { try await rpc.request("account/rateLimits/read", params: nil, timeout: 20) }
                await rpc.close()
                return .map(ScriptMap([
                    ("account", account), ("account-error", accountError),
                    ("rate-limits", limits), ("rate-limits-error", limitsError),
                ]))
            } catch {
                await rpc.close()
                throw error
            }
        } onCancel: {
            rpc.kill()
        }
    }

    /// A process failure as the error PROFILE.md §5.2 gives the script.
    static func scriptError(_ error: CliError, executable: String) -> ScriptError {
        let fileName = (executable as NSString).lastPathComponent
        switch error {
        case .startFailed(_, let reason):
            // The file that was started, which says more to the user than an interpreter would.
            return ScriptError(kind: "general", message: "Failed to start \(fileName): \(reason)")
        case .timedOut(let seconds):
            let name = (fileName as NSString).deletingPathExtension
            return ScriptError(kind: "timeout", message: "\(name) timed out after \(Int(seconds))s.")
        case .writeFailed(let reason):
            return ScriptError(kind: "general", message: "\(fileName) connection failed: \(reason)")
        }
    }

    /// Runs a request and returns its result or its failure as `{kind, message}`.
    private static func capture(_ body: () async throws -> Value) async throws -> (Value, Value) {
        do {
            return (try await body(), .null)
        } catch let error as ScriptError where error.kind != "script" {
            return (.null, .map(ScriptMap([("kind", .string(error.kind)), ("message", .string(error.message))])))
        }
    }
}
