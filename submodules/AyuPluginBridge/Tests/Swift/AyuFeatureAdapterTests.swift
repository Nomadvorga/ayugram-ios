import Foundation
import XCTest
@testable import AyuPluginBridge

final class AyuFeatureAdapterTests: XCTestCase {
    @MainActor func testFeatureSettingsAndGenerationOwnership() throws {
        let suite = "feature.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reporter = AyuNativePluginReporter { _ in XCTFail() }
        let catalog = AyuFeatureCatalog.plugins
        XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)
        for feature in catalog {
            let key = "ayu.plugin.runtime." + feature.id
            let adapter = feature.make(defaults, reporter)
            try adapter.enable()
            XCTAssertTrue(defaults.bool(forKey: key))
            XCTAssertNil(defaults.persistentDomain(forName: suite)?[key])
            let rows = try adapter.settings()
            for row in rows {
                if row.key == "max_lines" {
                    try adapter.set(row, value: .string(" 99 "))
                    XCTAssertEqual(defaults.integer(forKey: key + ".max_lines"), 50)
                } else if row.type == "Switch" {
                    try adapter.set(row, value: .bool(false))
                    XCTAssertFalse(defaults.bool(forKey: key + "." + (try XCTUnwrap(row.key))))
                } else if row.type == "Selector" {
                    XCTAssertThrowsError(try adapter.set(row, value: .integer(-1)))
                }
            }
            let saved = try adapter.settings().map(\.value)
            adapter.disable()
            XCTAssertFalse(defaults.bool(forKey: key))
            let next = feature.make(defaults, reporter)
            try next.enable()
            XCTAssertEqual(try next.settings().map(\.value), saved)
            for stale in rows { XCTAssertThrowsError(try next.set(stale, value: stale.value)) }
            next.disable()
        }
    }

    func testUnverifiedVersionsCannotUseNativeFeatures() throws {
        for feature in AyuFeatureCatalog.plugins {
            let source = Data("__id__ = \"\(feature.id)\"\n".utf8)
            let rejected = try XCTUnwrap(AyuNativePluginCatalog.record(for: source))
            XCTAssertNil(rejected.nativeAdapter)
            XCTAssertFalse(rejected.blockers.isEmpty)
        }
    }
}
