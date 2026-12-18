import Foundation

/// A newline-delimited JSON-RPC 2.0 client whose results keep JSON object order (PROFILE.md §5.6).
final class JsonRpcClient: @unchecked Sendable {
    private let process: ChildProcess
    private let label: String
    private var lines: AsyncStream<String>.Iterator
    private var nextId = 0
    private let stderrLock = NSLock()
    private var stderr = ""
    private var stderrClosed = false

    private init(process: ChildProcess, label: String) {
        self.process = process
        self.label = label
        lines = process.standardOutputLines().makeAsyncIterator()
    }

    static func start(_ executable: String, _ arguments: [String], label: String) throws -> JsonRpcClient {
        let process: ChildProcess
        do {
            process = try ChildProcess.spawn(
                executable: executable, arguments: arguments, environment: CliProcess.childEnvironment([:]))
        } catch let error as CliError {
            throw MacProbeSession.scriptError(error, executable: executable)
        }
        let client = JsonRpcClient(process: process, label: label)
        Task.detached { [weak client] in
            for await line in process.standardErrorLines() {
                client?.appendStderr(line)
            }
            client?.closeStderr()
        }
        return client
    }

    func notify(_ method: String) async throws {
        try await write(ScriptMap([("jsonrpc", .string("2.0")), ("method", .string(method))]))
    }

    func request(_ method: String, params: Value?, timeout: TimeInterval) async throws -> Value {
        nextId += 1
        let id = nextId
        var message = ScriptMap([("jsonrpc", .string("2.0")), ("id", .number(Double(id))), ("method", .string(method))])
        if let params {
            message["params"] = params
        }
        try await write(message)

        let outcome = try await withThrowingTaskGroup(of: Box?.self) { group in
            group.addTask { Box(value: try await self.readResponse(id: id, method: method)) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
        guard let outcome else {
            if Task.isCancelled { throw CancellationError() }
            throw ScriptError(kind: "timeout", message: "\(label) did not answer \(method) within \(Int(timeout))s.")
        }
        return outcome.value
    }

    private struct Box: @unchecked Sendable {
        let value: Value
    }

    private func readResponse(id: Int, method: String) async throws -> Value {
        while true {
            guard let line = await lines.next() else {
                if Task.isCancelled { throw CancellationError() }
                _ = await hasExited()
                throw exitedError()
            }
            // Skip non-JSON output, notifications, server-initiated requests and responses to other requests.
            guard case .map(let response)? = try? ScriptJSON.parse(line),
                  case .number(let responseId)? = response["id"], responseId == Double(id),
                  response["method"] == nil
            else {
                continue
            }
            if let error = response["error"], case .map(let details) = error {
                let detail = details["message"]?.stringValue ?? (try? ScriptJSON.encode(error)) ?? "error"
                throw ScriptError(kind: "rpc", message: "\(method): \(detail)")
            }
            return response["result"] ?? .null
        }
    }

    private func write(_ message: ScriptMap) async throws {
        do {
            try process.write(try ScriptJSON.encode(.map(message)) + "\n")
        } catch CliError.writeFailed(let reason) {
            // A server that exited before reading says why on standard error; that beats "broken pipe".
            if await hasExited() {
                throw exitedError()
            }
            throw ScriptError(kind: "general", message: "\(label) connection failed: \(reason)")
        }
    }

    /// Gives the server a moment to exit, so its last standard error lines are read; whether it did.
    private func hasExited() async -> Bool {
        guard await process.waitForExit(seconds: 1) else { return false }
        // Standard error reaches its end soon after the exit, unless a child the server left behind holds it.
        for _ in 0..<20 where !isStderrClosed() {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    private func exitedError() -> ScriptError {
        let detail = CliProcess.firstLine(lastStderrLine())
        return ScriptError(kind: "general", message: detail.map { "\(label) exited: \($0)" } ?? "\(label) exited unexpectedly.")
    }

    private func appendStderr(_ line: String) {
        stderrLock.lock()
        defer { stderrLock.unlock() }
        if stderr.utf8.count < 16 * 1024 {
            stderr += line + "\n"
        }
    }

    private func closeStderr() {
        stderrLock.lock()
        defer { stderrLock.unlock() }
        stderrClosed = true
    }

    private func isStderrClosed() -> Bool {
        stderrLock.lock()
        defer { stderrLock.unlock() }
        return stderrClosed
    }

    private func lastStderrLine() -> String {
        stderrLock.lock()
        let text = stderr
        stderrLock.unlock()
        // The most recent ERROR line is usually the most useful one.
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.last(where: { $0.contains("ERROR") }) ?? lines.last ?? ""
    }

    /// Closing stdin asks the server to shut down; give it a moment before killing it.
    func close() async {
        process.closeStdin()
        _ = await process.waitForExit(seconds: 2)
        process.killTree()
    }

    func kill() {
        process.killTree()
    }
}
