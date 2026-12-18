import XCTest
@testable import HeadroomCore

/// Host behaviour around SPEC §5.4 and §7 that the shared conformance tests cannot pin down.
final class ScriptLimitTests: XCTestCase {
    private func evaluate(_ source: String) async throws -> Value {
        let block = try ScriptDocumentParser.parse(Data("<run>\(source)</run>".utf8), file: "test.xml").children
        return try await ScriptEngine().evaluate(block, context: ScriptContext())
    }

    func testSlowRegexIsStopped() async throws {
        let spaces = String(repeating: " ", count: 4000)
        let started = Date()
        do {
            _ = try await evaluate(#"<test pattern="^\s*(?:Current (?:session|week)[^:]*?)\s*:?\s*$"><s>Current session\#(spaces)x</s></test>"#)
            XCTFail("Expected the match to be stopped")
        } catch let error as ScriptError {
            XCTAssertEqual(error.kind, "script")
            XCTAssertTrue(error.message.contains("seconds"), error.message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testReplaceChecksItsSizeFirst() async throws {
        do {
            _ = try await evaluate(#"<replace pattern="a"><s>aaaaaaaaaa</s><fold><range><num>20</num></range><s>b</s><fn params="acc i"><str><get name="acc"/><get name="acc"/></str></fn></fold></replace>"#)
            XCTFail("Expected the size limit")
        } catch let error as ScriptError {
            XCTAssertTrue(error.message.contains("8388608"), error.message)
        }
    }

    func testSubstringSearchIsLinear() {
        let haystack = Array(String(repeating: "a", count: 200_000).unicodeScalars) + ["b"]
        let needle = Array(String(repeating: "a", count: 100_000).unicodeScalars) + ["b"]
        let started = Date()
        XCTAssertEqual(ScriptText.indexOf(needle, in: haystack), 100_000)
        XCTAssertEqual(ScriptText.lastIndexOf(needle, in: haystack), 100_000)
        XCTAssertEqual(ScriptText.indexOf(["A", "B"], in: Array("xab".unicodeScalars), ignoreCase: true), 1)
        XCTAssertEqual(ScriptText.lastIndexOf(Array("ab".unicodeScalars), in: Array("abab".unicodeScalars)), 2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testReplaceKeepsTheRest() async throws {
        let value = try await evaluate(#"<replace pattern="\s+"><s> a  b c </s><s>-</s></replace>"#)
        XCTAssertEqual(value.stringValue, "-a-b-c-")
    }
}
