import XCTest
@testable import HeadroomCore

final class DisplayTextTests: XCTestCase {
    func testControlCharactersAreReplaced() {
        XCTAssertEqual(HeadroomProfile.displayText("Pro\u{1b}]0;x\u{07}\u{1b}[2J\u{202e}abc\tx\ny\u{9b}"), "Pro?]0;x??[2J?abc x y?")
        let long = HeadroomProfile.displayText(String(repeating: "x", count: 600))
        XCTAssertEqual(long.unicodeScalars.count, 500)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertEqual(HeadroomProfile.displayText(String(repeating: "x", count: 500)).unicodeScalars.count, 500)
    }
}
