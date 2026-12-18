import Foundation

/// The Headroom profile `headroom/1` (core/PROFILE.md): host functions, provider modules and results.
enum HeadroomProfile {
    static let name = "headroom/1"
    static let fetchDeadline: TimeInterval = 180

    static let probeNames = [
        "grok-version", "grok-usage", "agy-version", "agy-usage",
        "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
    ]

    static let maxText = 500

    /// Text from a CLI made safe to show: tabs and line breaks become spaces, other control characters and
    /// bidirectional controls become `?`, and it is cut to `maxText` characters (PROFILE.md §3).
    static func displayText(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            if count == maxText {
                scalars.removeLast()
                scalars.append("…")
                break
            }
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: scalars.append(" ")
            case 0x00...0x1F, 0x7F...0x9F, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: scalars.append("?")
            default: scalars.append(scalar)
            }
            count += 1
        }
        return String(scalars)
    }

    /// An engine with the profile's host functions and its prelude.
    static func makeEngine(prelude: Data) async throws -> ScriptEngine {
        let engine = ScriptEngine(profile: name)
        engine.register("parse-reset", 1, 1) { call in
            let context = call.interpreter.context
            let date = ScriptResetParser.tryParse(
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
            value = try await withDeadline(HeadroomProfile.fetchDeadline) { [self] in
                ValueBox(value: try await self.evaluate(context: context))
            }
        } catch let error as ScriptError {
            #if DEBUG
            if error.kind == "script" {
                FileHandle.standardError.write(Data("[script] \(error.message)\n".utf8))
            }
            #endif
            throw UsageProviderError(
                HeadroomProfile.displayText(error.message), kind: error.kind == "sign-in" ? .signInRequired : .general)
        }
        do {
            return try ScriptResult.snapshot(value, fetchedAt: context.now())
        } catch let error as ScriptError {
            #if DEBUG
            FileHandle.standardError.write(Data("[script] \(module.file): \(error.message)\n".utf8))
            #endif
            throw UsageProviderError(HeadroomProfile.displayText(error.message))
        }
    }

    /// Runs `body` and gives up after `seconds`. It does not wait for `body` to notice the cancellation, so
    /// a host function or match that ignores it cannot hold the fetch past its deadline.
    private func withDeadline(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> ValueBox) async throws -> Value {
        let work = Task { try await body() }
        let gate = ResumeOnce()
        let box: ValueBox = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.set(continuation)
                Task {
                    do { gate.resume(.success(try await work.value)) } catch { gate.resume(.failure(error)) }
                }
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    work.cancel()
                    gate.resume(.failure(UsageProviderError("\(self.name) did not finish its usage check within \(Int(seconds))s.")))
                }
            }
        } onCancel: {
            work.cancel()
            gate.resume(.failure(CancellationError()))
        }
        return box.value
    }
}

/// Resumes a continuation once, whichever of the racing tasks gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ValueBox, Error>?
    private var pending: Result<ValueBox, Error>?
    private var done = false

    func set(_ continuation: CheckedContinuation<ValueBox, Error>) {
        lock.lock()
        if let pending {
            done = true
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ result: Result<ValueBox, Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        guard let continuation else {
            // Cancelled before the continuation existed: resume it as soon as it does.
            if pending == nil { pending = result }
            lock.unlock()
            return
        }
        done = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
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
            group: try optionalString(map, "group"), label: HeadroomProfile.displayText(label), usedPercent: min(max(used, 0), 100),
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
        case .string(let value)?: return HeadroomProfile.displayText(value)
        case let other?: throw ScriptError.script("\(key) must be a string or null, not \(other.typeName)")
        }
    }
}
