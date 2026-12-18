import XCTest
@testable import HeadroomCore

/// Runs the shared conformance tests in `core/lang/conformance` and `core/headroom/conformance` (see their READMEs).
final class ConformanceTests: XCTestCase {
    private static let core = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("core", isDirectory: true)

    private enum Outcome {
        case value(Value)
        case error(ScriptError)
    }

    private func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xml" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func testLanguage() async throws {
        let engine = ScriptEngine()
        engine.register("effect", 0, 0, effectful: true)
        var count = 0
        for file in try files(in: Self.core.appendingPathComponent("lang/conformance")) {
            let root = try ScriptDocumentParser.parse(Data(contentsOf: file), file: file.lastPathComponent)
            XCTAssertEqual(root.name, "tests", file.lastPathComponent)
            count += try await runTests(root, engine: engine)
        }
        XCTAssertGreaterThan(count, 0)
    }

    func testHeadroomProfile() async throws {
        let headroom = Self.core.appendingPathComponent("headroom")
        let engine = try await HeadroomProfile.makeEngine(prelude: Data(contentsOf: headroom.appendingPathComponent("prelude.xml")))
        var count = 0
        for file in try files(in: headroom.appendingPathComponent("conformance")) {
            let root = try ScriptDocumentParser.parse(Data(contentsOf: file), file: file.lastPathComponent)
            if root.name == "tests" {
                count += try await runTests(root, engine: engine)
                continue
            }
            XCTAssertEqual(root.name, "module-tests", file.lastPathComponent)
            XCTAssertEqual(root.attributes["entry"], "fetch", file.lastPathComponent)
            let scriptFile = "\(try XCTUnwrap(root.attributes["module"])).xml"
            let module = try await engine.load(
                Data(contentsOf: headroom.appendingPathComponent("providers").appendingPathComponent(scriptFile)), file: scriptFile)
            let document = try ScriptProviderDocument(module: module)

            for test in root.elementChildren {
                count += 1
                var stubs = [String: ScriptImplementation]()
                for stub in test.elementChildren where stub.name == "stub" {
                    let name = try XCTUnwrap(stub.attributes["name"], stub.location)
                    let params = (stub.attributes["params"] ?? "").split(separator: " ").map(String.init)
                    let function = ScriptFunction(
                        name: name, body: .closure(params: params, body: stub.children, env: engine.globalEnv))
                    stubs[name] = { call in
                        try await ScriptInterpreter(context: nil).apply(function, call.args, at: call.element)
                    }
                }
                let context = try makeContext(test, functions: stubs)
                let outcome: Outcome
                do {
                    let value = try await document.evaluate(context: context)
                    _ = try ScriptResult.snapshot(value, fetchedAt: context.now())
                    outcome = .value(value)
                } catch let error as ScriptError {
                    outcome = .error(error)
                } catch {
                    XCTFail("\(test.location) \(test.attributes["name"] ?? ""): unexpected \(error)")
                    continue
                }
                await check(test, outcome, engine: engine)
            }
        }
        XCTAssertGreaterThan(count, 0)
    }

    private func runTests(_ root: ScriptElement, engine: ScriptEngine) async throws -> Int {
        for test in root.elementChildren {
            let context = try makeContext(test, functions: [:])
            let run = try XCTUnwrap(test.elementChildren.first { $0.name == "run" }, test.location)
            let outcome = await evaluate(run.children, engine: engine, context: context)
            await check(test, outcome, engine: engine)
        }
        return root.elementChildren.count
    }

    private func makeContext(_ test: ScriptElement, functions: [String: ScriptImplementation]) throws -> ScriptContext {
        let now = try XCTUnwrap(ScriptTime.parseFormatted(test.attributes["now"] ?? "2026-01-01T00:00:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: test.attributes["zone"] ?? "UTC"))
        return ScriptContext(functions: functions, now: { now }, timeZone: zone)
    }

    private func evaluate(_ block: [ScriptNode], engine: ScriptEngine, context: ScriptContext) async -> Outcome {
        do {
            return .value(try await engine.evaluate(block, context: context))
        } catch let error as ScriptError {
            return .error(error)
        } catch {
            return .error(ScriptError(kind: "unexpected", message: "\(error)"))
        }
    }

    private func check(_ test: ScriptElement, _ outcome: Outcome, engine: ScriptEngine) async {
        let label = "\(test.location) \(test.attributes["name"] ?? "")"
        if let expect = test.elementChildren.first(where: { $0.name == "expect" }) {
            guard case .value(let actual) = outcome else {
                if case .error(let error) = outcome { XCTFail("\(label): unexpected error \(error)") }
                return
            }
            let expected = await evaluate(expect.children, engine: engine, context: ScriptContext())
            guard case .value(let expectedValue) = expected else {
                XCTFail("\(label): <expect> failed: \(expected)")
                return
            }
            let a = Self.withoutNulls(actual), e = Self.withoutNulls(expectedValue)
            if !Value.scriptEquals(a, e) {
                XCTFail("\(label): expected \(Self.describe(e)), got \(Self.describe(a))")
            }
        } else if let expectedError = test.elementChildren.first(where: { $0.name == "error" }) {
            guard case .error(let error) = outcome else {
                if case .value(let value) = outcome { XCTFail("\(label): expected an error, got \(Self.describe(value))") }
                return
            }
            if let kind = expectedError.attributes["kind"], kind != error.kind {
                XCTFail("\(label): expected kind \(kind), got \(error)")
            }
            if let message = expectedError.attributes["message"], message != error.message {
                XCTFail("\(label): expected message \(message), got \(error.message)")
            }
            if let fragment = expectedError.attributes["contains"], !error.message.contains(fragment) {
                XCTFail("\(label): expected message containing \(fragment), got \(error.message)")
            }
        } else {
            XCTFail("\(label): needs <expect> or <error>")
        }
    }

    /// Map entries whose value is null are dropped before comparing, so expectations can omit them.
    private static func withoutNulls(_ value: Value) -> Value {
        switch value {
        case .list(let items):
            return .list(items.map(withoutNulls))
        case .map(let map):
            var result = ScriptMap()
            for (key, item) in map.entries {
                if case .null = item { continue }
                result[key] = withoutNulls(item)
            }
            return .map(result)
        default:
            return value
        }
    }

    private static func describe(_ value: Value) -> String {
        (try? ScriptJSON.encode(value)) ?? value.typeName
    }
}
