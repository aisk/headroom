import XCTest
@testable import HeadroomCore

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, offsetHours: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: offsetHours * 3600)!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

final class ScriptResetParserTests: XCTestCase {
    private let now = date(2026, 11, 2, 21, offsetHours: 9)

    func testTimeEarlierThanNowRollsToTomorrow() {
        let reset = ScriptResetParser.tryParse("resets 8pm (Asia/Tokyo)", now: now)
        XCTAssertEqual(reset, date(2026, 11, 3, 20, offsetHours: 9))
    }

    func testDateWithYearAndFullMonth() {
        XCTAssertEqual(
            ScriptResetParser.tryParse("Resets Nov 5, 2027 at 7:15am (Asia/Tokyo)", now: now),
            date(2027, 11, 5, 7, 15, offsetHours: 9))
        XCTAssertEqual(
            ScriptResetParser.tryParse("resets November 5 (Asia/Tokyo)", now: now),
            date(2026, 11, 5, offsetHours: 9))
        XCTAssertNil(ScriptResetParser.tryParse("resets soon", now: now))
    }

    func testPastDateWithoutYearRollsToNextYear() {
        XCTAssertEqual(
            ScriptResetParser.tryParse("resets Jan 3, 9am (Asia/Tokyo)", now: now),
            date(2027, 1, 3, 9, offsetHours: 9))
    }
}

final class CliProcessTests: XCTestCase {
    func testParsesVersions() {
        XCTAssertEqual(CliProcess.parseVersion("2.1.325 (Claude Code)"), CliVersion(2, 1, 325))
        XCTAssertEqual(CliProcess.parseVersion("agy version 1.5"), CliVersion(1, 5, 0))
        XCTAssertNil(CliProcess.parseVersion("unknown"))
        XCTAssertTrue(CliVersion(1, 1, 10) < CliVersion(1, 1, 11))
    }

    func testFirstLineIsTrimmedAndBounded() {
        XCTAssertEqual(CliProcess.firstLine("\n \n  hello  \nworld"), "hello")
        XCTAssertEqual(CliProcess.firstLine(String(repeating: "a", count: 10), maxLength: 4), "aaaa…")
        XCTAssertNil(CliProcess.firstLine("  \n"))
    }

    func testRunsProcessAndCapturesOutput() async throws {
        let result = try await CliProcess.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], timeout: 10)
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertEqual(result.standardOutput, "out\n")
        XCTAssertEqual(result.standardError, "err\n")
    }

    func testStdinIsClosed() async throws {
        // `cat` would wait forever if stdin stayed open.
        let result = try await CliProcess.run("/bin/cat", [], timeout: 10)
        XCTAssertEqual(result.exitCode, 0)
    }

    func testTimeoutKillsTheProcessTree() async throws {
        let start = Date()
        do {
            _ = try await CliProcess.run("/bin/sh", ["-c", "sleep 30 & sleep 30"], timeout: 1)
            XCTFail("Expected a timeout")
        } catch let error as UsageProviderError {
            XCTAssertEqual(error.message, "sh timed out after 1s.")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

}
