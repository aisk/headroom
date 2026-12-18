import XCTest
@testable import HeadroomCore

/// Runs the shared conformance tests in `core/conformance` (see its README).
final class ConformanceTests: XCTestCase {
    private static let core = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("core", isDirectory: true)

    private enum Outcome {
        case value(Value)
        case error(ScriptError)
    }

    private func library() async throws -> ScriptLibrary {
        try await ScriptLibrary.load(prelude: Data(contentsOf: Self.core.appendingPathComponent("prelude.xml")))
    }

    private func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xml" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func testLanguage() async throws {
        let library = try await library()
        let folder = Self.core.appendingPathComponent("conformance")
        var count = 0
        for file in try files(in: folder) {
            let root = try ScriptDocumentParser.parse(Data(contentsOf: file), file: file.lastPathComponent)
            XCTAssertEqual(root.name, "tests", file.lastPathComponent)
            for test in root.elementChildren {
                count += 1
                let host = try makeHost(test, probes: [:])
                let run = try XCTUnwrap(test.elementChildren.first { $0.name == "run" }, test.location)
                let outcome = await evaluate(run.children, library: library, host: host)
                await check(test, outcome, library: library)
            }
        }
        XCTAssertGreaterThan(count, 0)
    }

    func testProviders() async throws {
        let library = try await library()
        let folder = Self.core.appendingPathComponent("conformance/providers")
        var count = 0
        for file in try files(in: folder) {
            let root = try ScriptDocumentParser.parse(Data(contentsOf: file), file: file.lastPathComponent)
            XCTAssertEqual(root.name, "provider-tests", file.lastPathComponent)
            let id = try XCTUnwrap(root.attributes["provider"])
            let scriptFile = "\(id).xml"
            let document = try await library.loadProvider(
                Data(contentsOf: Self.core.appendingPathComponent("providers").appendingPathComponent(scriptFile)), file: scriptFile)

            for test in root.elementChildren {
                count += 1
                var probes = [String: ScriptHost.Probe]()
                for probe in test.elementChildren where probe.name == "probe" {
                    let name = try XCTUnwrap(probe.attributes["name"], probe.location)
                    probes[name] = {
                        try await ScriptInterpreter(host: nil).evalBlock(probe.children, library.globalEnv)
                    }
                }
                let host = try makeHost(test, probes: probes)
                let outcome: Outcome
                do {
                    let value = try await document.evaluate(host: host)
                    _ = try ScriptResult.snapshot(value, fetchedAt: host.now())
                    outcome = .value(value)
                } catch let error as ScriptError {
                    outcome = .error(error)
                } catch {
                    XCTFail("\(test.location) \(test.attributes["name"] ?? ""): unexpected \(error)")
                    continue
                }
                await check(test, outcome, library: library)
            }
        }
        XCTAssertGreaterThan(count, 0)
    }

    private func makeHost(_ test: ScriptElement, probes: [String: ScriptHost.Probe]) throws -> ScriptHost {
        let now = try XCTUnwrap(ScriptHostBuiltins.parseFormatted(test.attributes["now"] ?? "2026-01-01T00:00:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: test.attributes["zone"] ?? "UTC"))
        return ScriptHost(now: { now }, timeZone: zone, probes: probes)
    }

    private func evaluate(_ block: [ScriptNode], library: ScriptLibrary, host: ScriptHost) async -> Outcome {
        do {
            try ScriptValidator.validate(block: block, reserved: library.reserved, builtins: library.builtins)
            return .value(try await ScriptInterpreter(host: host).evalBlock(block, ScriptEnv(parent: library.globalEnv)))
        } catch let error as ScriptError {
            return .error(error)
        } catch {
            return .error(ScriptError(kind: "unexpected", message: "\(error)"))
        }
    }

    private func check(_ test: ScriptElement, _ outcome: Outcome, library: ScriptLibrary) async {
        let label = "\(test.location) \(test.attributes["name"] ?? "")"
        if let expect = test.elementChildren.first(where: { $0.name == "expect" }) {
            guard case .value(let actual) = outcome else {
                if case .error(let error) = outcome { XCTFail("\(label): unexpected error \(error)") }
                return
            }
            let expected = await evaluate(expect.children, library: library, host: ScriptHost(probes: [:]))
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
