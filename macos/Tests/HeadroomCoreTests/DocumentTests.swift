import XCTest
@testable import HeadroomCore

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
