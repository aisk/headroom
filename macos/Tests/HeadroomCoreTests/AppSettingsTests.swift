import XCTest
@testable import HeadroomCore

final class AppSettingsTests: XCTestCase {
    func testRoundTripsThroughJSON() throws {
        var settings = AppSettings(refreshIntervalMinutes: 15, refreshOnOpen: false)
        settings.setProviderEnabled("grok", false)

        let loaded = try AppSettings.parse(settings.toJSON())

        XCTAssertEqual(loaded.refreshIntervalMinutes, 15)
        XCTAssertEqual(loaded.refreshInterval, 15 * 60)
        XCTAssertFalse(loaded.refreshOnOpen)
        XCTAssertFalse(loaded.isProviderEnabled("Grok"))
        XCTAssertTrue(loaded.isProviderEnabled("claude"))
    }

    func testUsesCamelCaseKeys() {
        let json = AppSettings().toJSON()
        XCTAssertTrue(json.contains("\"refreshIntervalMinutes\""))
        XCTAssertTrue(json.contains("\"disabledProviders\""))
        XCTAssertTrue(json.contains("\"refreshOnOpen\""))
    }

    func testMissingAndInvalidValuesUseDefaults() throws {
        let settings = try AppSettings.parse(#"{"refreshIntervalMinutes": -3, "disabledProviders": null}"#)

        XCTAssertEqual(settings.refreshIntervalMinutes, AppSettings.defaultRefreshIntervalMinutes)
        XCTAssertTrue(settings.refreshOnOpen)
        XCTAssertTrue(settings.disabledProviders.isEmpty)
    }

    func testZeroIntervalMeansManualOnly() {
        XCTAssertNil(AppSettings(refreshIntervalMinutes: 0).refreshInterval)
    }

    func testReenablingRemovesEveryEntry() {
        var settings = AppSettings(disabledProviders: ["codex", "Codex"])
        settings.setProviderEnabled("codex", true)
        XCTAssertTrue(settings.disabledProviders.isEmpty)
    }

    func testStoreFallsBackToDefaultsForCorruptFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString)")
        let url = directory.appendingPathComponent("settings.json")
        let store = SettingsStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertEqual(store.load().refreshIntervalMinutes, AppSettings.defaultRefreshIntervalMinutes)

        XCTAssertTrue(store.save(AppSettings(refreshIntervalMinutes: 30)))
        XCTAssertEqual(store.load().refreshIntervalMinutes, 30)

        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.load().refreshIntervalMinutes, AppSettings.defaultRefreshIntervalMinutes)
    }
}
