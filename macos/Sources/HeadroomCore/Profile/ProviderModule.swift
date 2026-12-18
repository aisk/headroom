import Foundation

/// A loaded provider module (PROFILE.md §2).
public final class ProviderModule: @unchecked Sendable {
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
        } catch let error as UsageProviderError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            // A bug in the interpreter or a probe; its text may carry CLI output, so it is not shown.
            #if DEBUG
            FileHandle.standardError.write(Data("[\(id)] \(error)\n".utf8))
            #endif
            throw UsageProviderError("\(name) failed unexpectedly: \(type(of: error)).")
        }
        do {
            return try FetchResult.snapshot(value, fetchedAt: context.now())
        } catch let error as ScriptError {
            #if DEBUG
            FileHandle.standardError.write(Data("[script] \(module.file): \(error.message)\n".utf8))
            #endif
            throw UsageProviderError(HeadroomProfile.displayText(error.message))
        }
    }

    /// Runs `body` and gives up after `seconds`. Past the deadline, `body` is cancelled and given up to
    /// `HeadroomProfile.stopGrace` to stop (its probes kill their processes and clean up), so the next refresh
    /// does not run next to it; a host function or match that ignores the cancellation is left behind after that.
    private func withDeadline(_ seconds: TimeInterval, _ body: @escaping @Sendable () async throws -> ValueBox) async throws -> Value {
        let work = Task { try await body() }
        let gate = ResumeOnce()
        let failure = UsageProviderError(HeadroomProfile.deadlineMessage(name))
        let box: ValueBox = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.set(continuation)
                let timer = Task {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    } catch {
                        return // The work finished first.
                    }
                    // From now on the work's own outcome is not the fetch's.
                    gate.expire()
                    work.cancel()
                    Task {
                        _ = try? await work.value
                        gate.resume(.failure(failure), force: true)
                    }
                    try? await Task.sleep(nanoseconds: UInt64(HeadroomProfile.stopGrace * 1_000_000_000))
                    gate.resume(.failure(failure), force: true)
                }
                Task {
                    let result: Result<ValueBox, Error>
                    do { result = .success(try await work.value) } catch { result = .failure(error) }
                    timer.cancel()
                    gate.resume(result)
                }
            }
        } onCancel: {
            work.cancel()
            gate.resume(.failure(CancellationError()), force: true)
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
    private var expired = false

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

    /// Ignores later results unless they are forced.
    func expire() {
        lock.lock()
        expired = true
        lock.unlock()
    }

    func resume(_ result: Result<ValueBox, Error>, force: Bool = false) {
        lock.lock()
        guard !done, force || !expired else { lock.unlock(); return }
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
