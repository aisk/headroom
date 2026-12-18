import XCTest
@testable import HeadroomCore

final class ChildProcessTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-child-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A helper that leaves the process group but keeps stdout open must not hold the probe.
    func testDetachedHelperDoesNotHoldTheOutput() async throws {
        let script = directory.appendingPathComponent("cli")
        try """
            #!/bin/sh
            perl -MPOSIX -e 'setsid(); sleep 15' &
            sleep 1
            echo hello
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let started = Date()
        let result = try await CliProcess.run(script.path, [], timeout: 20)
        XCTAssertEqual(result.standardOutput, "hello\n")
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
    }
}
