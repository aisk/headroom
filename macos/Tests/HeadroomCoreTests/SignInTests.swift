import XCTest
@testable import HeadroomCore

final class ClaudeProbeTests: XCTestCase {
    func testProbeProjectNameMatchesClaudeCode() {
        let url = URL(fileURLWithPath: "/Users/me/Library/Application Support/Headroom/ClaudeProbe")
        XCTAssertEqual(
            MacProbeSession.claudeProjectName(url), "-Users-me-Library-Application-Support-Headroom-ClaudeProbe")
    }
}

private final class SignedOutProvider: UsageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let pause: Bool

    init(pause: Bool) { self.pause = pause }

    var calls: Int { lock.withLock { count } }

    var id: String { "test-\(pause)" }
    var displayName: String { "Test" }
    var pauseAutoRefreshWhenSignedOut: Bool { pause }
    func isInstalled() -> Bool { true }

    func fetch() async throws -> UsageSnapshot {
        lock.withLock { count += 1 }
        throw UsageProviderError("signed out", kind: .signInRequired)
    }
}

@MainActor
final class UsageMonitorSignInTests: XCTestCase {
    func testSignInFailureClearsSnapshotAndPausesOnlyWhenRequested() async {
        let paused = SignedOutProvider(pause: true)
        let polled = SignedOutProvider(pause: false)
        let monitor = UsageMonitor(providers: [paused, polled])
        defer { monitor.dispose() }

        await monitor.refreshAll()
        await monitor.refreshAll()
        XCTAssertEqual(paused.calls, 1)
        XCTAssertEqual(polled.calls, 2)
        XCTAssertTrue(monitor.providers[0].isAutoRefreshPaused)
        XCTAssertNil(monitor.providers[0].snapshot)
        XCTAssertEqual(monitor.providers[0].error, "signed out")

        await monitor.refreshAll(manual: true)
        XCTAssertEqual(paused.calls, 2)
    }
}
