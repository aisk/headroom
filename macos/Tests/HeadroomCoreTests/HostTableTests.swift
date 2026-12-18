import XCTest
@testable import HeadroomCore

/// Keeps the tables the host keeps on its own (PROFILE.md §5, §9) and the interpreter's names in step with the
/// profile, the provider scripts and the language's schema.
final class HostTableTests: XCTestCase {
    func testEveryProfileProbeIsImplemented() {
        XCTAssertEqual(Set(MacProbeSession().probes().keys), Set(HeadroomProfile.probeNames))
    }

    func testEveryProviderHasAHostEntry() throws {
        XCTAssertEqual(MacProbeSession.clis.keys.sorted(), try ProviderCatalog.providerIds(in: TestRepository.core))
    }

    func testScriptsAgreeWithTheHostTable() async throws {
        let ids = try ProviderCatalog.providerIds(in: TestRepository.core)
        for provider in try await ProviderCatalog.loadProviders(ids, from: TestRepository.core) {
            let cli = try XCTUnwrap(MacProbeSession.clis[provider.id], provider.id)
            let document = provider.document
            XCTAssertEqual(document.binary, cli.binary, provider.id)
            XCTAssertEqual(document.overrideEnvironmentVariable, cli.overrideVariable, provider.id)
            // The host's version gate and the script's own check must use the same minimum.
            let scriptMinimum = document.module.has("min-version") ? document.module.value("min-version")?.stringValue : nil
            XCTAssertEqual(scriptMinimum, cli.minimum?.description, provider.id)
        }
    }

    func testSchemaDeclaresEveryFormAndBuiltin() throws {
        let schemaURL = TestRepository.root.appendingPathComponent("lang/headroom-script.xsd")
        let schema = try XMLDocument(contentsOf: schemaURL, options: [])
        var declared: [String: Set<String>] = [:]
        for element in schema.rootElement()?.elements(forName: "xs:element") ?? [] {
            guard let name = element.attribute(forName: "name")?.stringValue else { continue }
            let attributes = try element.nodes(forXPath: ".//*[local-name()='attribute']/@name").compactMap(\.stringValue)
            declared[name] = Set(attributes)
        }

        var expected: [String: Set<String>] = ["module": ["lang", "profile"], "catch": ["name", "kinds"], "finally": []]
        for (name, attributes) in ScriptValidator.specialForms {
            expected[name] = attributes
        }
        for (name, builtin) in ScriptBuiltins.standardLibrary() {
            expected[name] = builtin.attributes
        }
        XCTAssertEqual(declared, expected)
    }
}
