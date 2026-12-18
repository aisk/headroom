import XCTest
@testable import HeadroomCore

/// Runs provider scripts end to end against fake CLIs, exercising the macOS probes.
final class ScriptProbeTests: XCTestCase {
    private var directory: URL!
    private var savedPath: String?

    private static let core = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("core/headroom", isDirectory: true)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        savedPath = ProcessInfo.processInfo.environment["PATH"]
        setenv("PATH", directory.path + ":" + (savedPath ?? "/usr/bin:/bin"), 1)
    }

    override func tearDownWithError() throws {
        if let savedPath { setenv("PATH", savedPath, 1) }
        try? FileManager.default.removeItem(at: directory)
    }

    private func installFake(_ name: String, _ script: String) throws {
        let url = directory.appendingPathComponent(name)
        try ("#!/bin/sh\n" + script).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func provider(_ id: String) async throws -> ScriptUsageProvider {
        try await ScriptCatalog.loadProviders([id], from: Self.core)[0]
    }

    func testCodexProbeSpeaksJsonRpc() async throws {
        try installFake("codex", """
            echo "$@" > "$0.args"
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -nE 's/.*"id":([0-9]+).*/\\1/p')
              [ -z "$id" ] && continue
              case "$line" in
                *'"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "$id" ;;
                *'"account/read"'*)
                  printf 'not json\\n{"jsonrpc":"2.0","method":"noise"}\\n'
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"account":{"type":"chatgpt","email":"a@b.c","planType":"plus"}}}\\n' "$id" ;;
                *'"account/rateLimits/read"'*)
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":300},"secondary":{"usedPercent":30,"windowDurationMins":10080}}}}\\n' "$id" ;;
              esac
            done
            """)

        let snapshot = try await provider("codex").fetch()

        XCTAssertEqual(snapshot.windows.map(\.label), ["5-hour", "Weekly"])
        XCTAssertEqual(snapshot.windows.map(\.usedPercent), [12, 30])
        XCTAssertEqual(snapshot.account, "a@b.c")
        XCTAssertEqual(snapshot.plan, "Plus")
        let args = try String(contentsOf: directory.appendingPathComponent("codex.args"), encoding: .utf8)
        XCTAssertEqual(args, "-s read-only -a never app-server\n")
    }

    func testCodexRpcErrorsReachTheScript() async throws {
        try installFake("codex", """
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -nE 's/.*"id":([0-9]+).*/\\1/p')
              [ -z "$id" ] && continue
              case "$line" in
                *'"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\\n' "$id" ;;
                *'"account/read"'*) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"nope"}}\\n' "$id" ;;
                *) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":1,"message":"unexpected status 401 Unauthorized"}}\\n' "$id" ;;
              esac
            done
            """)

        do {
            _ = try await provider("codex").fetch()
            XCTFail("Expected a sign-in error")
        } catch let error as UsageProviderError {
            XCTAssertEqual(error, UsageProviderError("Codex login expired or is invalid. Run `codex login`.", kind: .signInRequired))
        }
    }

    func testCodexServerExitIsReported() async throws {
        try installFake("codex", "echo 'ERROR bad config' >&2; exit 1\n")

        do {
            _ = try await provider("codex").fetch()
            XCTFail("Expected an error")
        } catch let error as UsageProviderError {
            XCTAssertEqual(error.message, "codex app-server exited: ERROR bad config")
        }
    }

    func testVersionGateRefusesOldCliEvenIfTheScriptSkipsTheCheck() async throws {
        try installFake("grok", """
            echo "$@" >> "$0.calls"
            echo "grok 1.0.0"
            """)
        let session = MacProbeSession()
        defer { session.close() }

        do {
            _ = try await session.probes()["grok-usage"]!()
            XCTFail("Expected the gate to refuse")
        } catch let error as ScriptError {
            XCTAssertEqual(error.kind, "script")
        }
        // Only the version was asked; `grok usage` never ran.
        let calls = try String(contentsOf: directory.appendingPathComponent("grok.calls"), encoding: .utf8)
        XCTAssertEqual(calls, "--version\n")
    }

    func testGrokRunsEndToEnd() async throws {
        try installFake("grok", """
            if [ "$1" = "--version" ]; then echo "grok 2.3.1"; exit 0; fi
            echo '{"status":"ok","period":"weekly","usedPercent":42,"plan":"SuperGrok"}'
            """)

        let snapshot = try await provider("grok").fetch()

        XCTAssertEqual(snapshot.windows.first?.label, "Weekly")
        XCTAssertEqual(snapshot.windows.first?.usedPercent, 42)
        XCTAssertEqual(snapshot.plan, "SuperGrok")
    }
}
