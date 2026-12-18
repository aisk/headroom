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

final class DisplayTextTests: XCTestCase {
    func testControlCharactersAreReplaced() {
        XCTAssertEqual(HeadroomProfile.displayText("Pro\u{1b}]0;x\u{07}\u{1b}[2J\u{202e}abc\tx\ny\u{9b}"), "Pro?]0;x??[2J?abc x y?")
        let long = HeadroomProfile.displayText(String(repeating: "x", count: 600))
        XCTAssertEqual(long.unicodeScalars.count, 500)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertEqual(HeadroomProfile.displayText(String(repeating: "x", count: 500)).unicodeScalars.count, 500)
    }
}

final class DocumentTests: XCTestCase {
    private func assertRejected(_ data: Data, _ fragment: String, line: UInt = #line) {
        XCTAssertThrowsError(try ScriptDocumentParser.parse(data, file: "test.xml"), line: line) { error in
            XCTAssertTrue((error as? ScriptError)?.message.contains(fragment) ?? false, "\(error)", line: line)
        }
    }

    func testNestingIsLimited() throws {
        func nested(_ depth: Int) -> Data {
            Data((String(repeating: "<do>", count: depth) + String(repeating: "</do>", count: depth)).utf8)
        }
        XCTAssertNoThrow(try ScriptDocumentParser.parse(nested(64), file: "test.xml"))
        assertRejected(nested(65), "nest more than 64")
        assertRejected(nested(200_000), "nest more than 64")
    }

    func testDeepestDocumentEvaluates() async throws {
        let source = String(repeating: "<do>", count: 63) + "<num>1</num>" + String(repeating: "</do>", count: 63)
        let block = try ScriptDocumentParser.parse(Data(source.utf8), file: "test.xml").children
        let engine = ScriptEngine()
        try ScriptValidator.validate(block: block, reserved: engine.reserved, builtins: engine.functions)
        let value = try await ScriptInterpreter(context: ScriptContext()).evalBlock(block, ScriptEnv(parent: engine.globalEnv))
        XCTAssertEqual(value.numberValue, 1)
    }

    func testDocumentsAreUTF8() throws {
        XCTAssertNoThrow(try ScriptDocumentParser.parse(Data("\u{FEFF}<?xml version=\"1.0\" encoding=\"UTF-8\"?><s>é</s>".utf8), file: "test.xml"))
        assertRejected("<?xml version=\"1.0\" encoding=\"UTF-16\"?><!DOCTYPE s [<!ENTITY e \"x\">]><s>&e;</s>".data(using: .utf16)!, "UTF-8")
        assertRejected(Data("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><s>".utf8) + Data([0xE9]) + Data("</s>".utf8), "UTF-8")
        assertRejected(Data("<?xml version=\"1.0\" encoding=\"latin1\"?><s>a</s>".utf8), "UTF-8")
    }
}
