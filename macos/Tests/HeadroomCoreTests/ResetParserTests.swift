import XCTest
@testable import HeadroomCore

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, offsetHours: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: offsetHours * 3600)!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

final class ResetParserTests: XCTestCase {
    private let now = date(2026, 11, 2, 21, offsetHours: 9)

    func testTimeEarlierThanNowRollsToTomorrow() {
        let reset = ResetParser.tryParse("resets 8pm (Asia/Tokyo)", now: now)
        XCTAssertEqual(reset, date(2026, 11, 3, 20, offsetHours: 9))
    }

    func testDateWithYearAndFullMonth() {
        XCTAssertEqual(
            ResetParser.tryParse("Resets Nov 5, 2027 at 7:15am (Asia/Tokyo)", now: now),
            date(2027, 11, 5, 7, 15, offsetHours: 9))
        XCTAssertEqual(
            ResetParser.tryParse("resets November 5 (Asia/Tokyo)", now: now),
            date(2026, 11, 5, offsetHours: 9))
        XCTAssertNil(ResetParser.tryParse("resets soon", now: now))
    }

    func testPastDateWithoutYearRollsToNextYear() {
        XCTAssertEqual(
            ResetParser.tryParse("resets Jan 3, 9am (Asia/Tokyo)", now: now),
            date(2027, 1, 3, 9, offsetHours: 9))
    }
}
