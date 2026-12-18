import Foundation

/// The Headroom profile `headroom/1` (core/headroom/PROFILE.md): host functions, provider modules and results.
enum HeadroomProfile {
    static let name = "headroom/1"
    static let fetchDeadline: TimeInterval = 180

    static let probeNames = [
        "grok-version", "grok-usage", "agy-version", "agy-usage",
        "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
    ]

    /// An engine with the profile's host functions and its prelude.
    static func makeEngine(prelude: Data) async throws -> ScriptEngine {
        let engine = ScriptEngine(profile: name)
        engine.register("parse-reset", 1, 1) { call in
            let context = call.interpreter.context
            let date = ClaudeResetParser.tryParse(
                try call.string(0), now: context?.now() ?? Date(), localTimeZone: context?.timeZone ?? .current)
            return date.map { .string(ScriptTime.format($0)) } ?? .null
        }
        for probe in probeNames {
            // Each fetch supplies the probes through its context.
            engine.register(probe, 0, 0, effectful: true)
        }
        try await engine.loadPrelude(prelude, file: "prelude.xml")
        return engine
    }
}

/// A loaded provider module (PROFILE.md §2).
public final class ScriptProviderDocument: @unchecked Sendable {
    public let id: String
    public let name: String
    public let binary: String
    public let overrideEnvironmentVariable: String?
    public let pauseWhenSignedOut: Bool
    let module: ScriptModule

    init(module: ScriptModule) throws {
        func fail(_ message: String) -> ScriptError {
            ScriptError.script("\(module.file): \(message)")
        }
        guard module.has("provider"), module.has("fetch") else {
            throw fail("a provider module binds provider and fetch")
        }
        guard case .map(let metadata)? = module.value("provider") else { throw fail("provider must be a map") }
        let allowed: Set<String> = ["id", "name", "binary", "override-env", "pause-when-signed-out"]
        if let unknown = metadata.keys.first(where: { !allowed.contains($0) }) {
            throw fail("unknown provider key \(unknown)")
        }
        guard case .string(let id)? = metadata["id"], case .string(let name)? = metadata["name"],
              case .string(let binary)? = metadata["binary"]
        else {
            throw fail("provider needs string id, name and binary")
        }
        switch metadata["override-env"] {
        case nil, .null?: overrideEnvironmentVariable = nil
        case .string(let variable)?: overrideEnvironmentVariable = variable
        default: throw fail("override-env must be a string")
        }
        switch metadata["pause-when-signed-out"] {
        case nil, .null?: pauseWhenSignedOut = false
        case .bool(let pause)?: pauseWhenSignedOut = pause
        default: throw fail("pause-when-signed-out must be a bool")
        }
        guard case .fn(let fetch)? = module.value("fetch"), case .closure(let params, _, _) = fetch.body, params.isEmpty else {
            throw fail("fetch must be a function without parameters")
        }
        self.id = id
        self.name = name
        self.binary = binary
        self.module = module
    }

    /// Calls `fetch` and returns its raw value.
    func evaluate(context: ScriptContext) async throws -> Value {
        try await module.call("fetch", [], context: context)
    }

    /// Calls `fetch` with the fetch deadline and converts the result (PROFILE.md §3).
    func fetchSnapshot(context: ScriptContext) async throws -> UsageSnapshot {
        let value: Value
        do {
            value = try await withDeadline(HeadroomProfile.fetchDeadline) { try await self.evaluate(context: context) }
        } catch let error as ScriptError {
            if error.kind == "script" {
                FileHandle.standardError.write(Data("[script] \(error.message)\n".utf8))
            }
            throw UsageProviderError(error.message, kind: error.kind == "sign-in" ? .signInRequired : .general)
        }
        do {
            return try ScriptResult.snapshot(value, fetchedAt: context.now())
        } catch let error as ScriptError {
            FileHandle.standardError.write(Data("[script] \(module.file): \(error.message)\n".utf8))
            throw UsageProviderError(error.message)
        }
    }

    private func withDeadline(_ seconds: TimeInterval, _ body: @escaping () async throws -> Value) async throws -> Value {
        let box = try await withThrowingTaskGroup(of: ValueBox?.self) { group in
            group.addTask { ValueBox(value: try await body()) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
        guard let box else {
            throw UsageProviderError("\(name) did not finish its usage check within \(Int(seconds))s.")
        }
        return box.value
    }
}

/// Lets a non-Sendable value cross the task group boundary; it is only ever used by one task at a time.
private struct ValueBox: @unchecked Sendable {
    let value: Value
}

/// Converts the map returned by `fetch` into a snapshot (PROFILE.md §3).
enum ScriptResult {
    static func snapshot(_ value: Value, fetchedAt: Date) throws -> UsageSnapshot {
        guard case .map(let map) = value else {
            throw ScriptError.script("fetch must return a map, not \(value.typeName)")
        }
        try checkKeys(map, allowed: ["windows", "account", "plan", "note"], what: "result")

        var windows = [UsageWindow]()
        switch map["windows"] ?? .null {
        case .null:
            break
        case .list(let items):
            for item in items {
                guard case .map(let window) = item else { throw ScriptError.script("a window must be a map") }
                windows.append(try self.window(window))
            }
        default:
            throw ScriptError.script("windows must be a list")
        }

        return UsageSnapshot(
            windows: windows, fetchedAt: fetchedAt,
            account: try optionalString(map, "account"), plan: try optionalString(map, "plan"),
            note: try optionalString(map, "note"))
    }

    private static func window(_ map: ScriptMap) throws -> UsageWindow {
        try checkKeys(map, allowed: ["label", "used", "group", "resets-at", "reset-text"], what: "window")
        guard case .string(let label)? = map["label"] else { throw ScriptError.script("a window needs a string label") }
        guard case .number(let used)? = map["used"] else { throw ScriptError.script("a window needs a number used") }
        var resetsAt: Date?
        if let text = try optionalString(map, "resets-at") {
            guard let date = ScriptTime.parseFormatted(text) else {
                throw ScriptError.script("resets-at must be YYYY-MM-DDTHH:MM:SSZ, not \(text)")
            }
            resetsAt = date
        }
        return UsageWindow(
            group: try optionalString(map, "group"), label: label, usedPercent: min(max(used, 0), 100),
            resetsAt: resetsAt, resetDescription: try optionalString(map, "reset-text"))
    }

    private static func checkKeys(_ map: ScriptMap, allowed: Set<String>, what: String) throws {
        if let unknown = map.keys.first(where: { !allowed.contains($0) }) {
            throw ScriptError.script("unknown \(what) key \(unknown)")
        }
    }

    private static func optionalString(_ map: ScriptMap, _ key: String) throws -> String? {
        switch map[key] {
        case nil, .null?: return nil
        case .string(let value)?: return value
        case let other?: throw ScriptError.script("\(key) must be a string or null, not \(other.typeName)")
        }
    }
}
