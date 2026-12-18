import XCTest
@testable import HeadroomCore

final class ClaudeProbeTests: XCTestCase {
    func testProbeProjectNameMatchesClaudeCode() {
        let url = URL(fileURLWithPath: "/Users/me/Library/Application Support/Headroom/ClaudeProbe")
        XCTAssertEqual(
            MacProbeSession.claudeProjectName(url), "-Users-me-Library-Application-Support-Headroom-ClaudeProbe")
    }
}
