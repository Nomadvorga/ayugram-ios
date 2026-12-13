import Foundation
import XCTest
@testable import AyuPluginBridge

final class AyuFeatureAdapterTests: XCTestCase {
    func testSourcePinsAcceptOnlyCRLFPairsAndKeepReviewHashExact() {
        let original = AyuPluginSourceDigest(Data("alpha\nbeta\ngamma\rdelta\n".utf8))
        let mixed = AyuPluginSourceDigest(Data("alpha\r\nbeta\ngamma\rdelta\r\n".utf8))
        XCTAssertNotEqual(original.raw, mixed.raw)
        XCTAssertTrue(mixed.matches(original.raw))
        for text in ["alpha\nbeta\ngamma\ndelta\n", "alpha\r\nbeta \ngamma\rdelta\n", "alpha\r\nbeta\ngamma\rdelta", "\u{FEFF}alpha\nbeta\ngamma\rdelta\n"] {
            XCTAssertFalse(AyuPluginSourceDigest(Data(text.utf8)).matches(original.raw))
        }
    }

    func testNativeArchiveRequiresOriginalDigestAndExtension() throws {
        let digest = "9d585409602ce53bf8312679e24ab573bd623a5382366045f85919c25c5bf5c6"
        let record = try XCTUnwrap(AyuNativePluginCatalog.packageRecord(extension: "eaf", sha256: digest))
        XCTAssertEqual(record.id, "audiovizualizer_plugin")
        XCTAssertEqual(record.packageExtension, "eaf")
        XCTAssertNotNil(record.nativeAdapter)
        XCTAssertFalse(record.isEnabled)
        XCTAssertNil(AyuNativePluginCatalog.packageRecord(extension: "elyx", sha256: digest))
        XCTAssertNil(AyuNativePluginCatalog.packageRecord(extension: "eaf", sha256: String(digest.dropLast()) + "7"))
        for other in AyuFeatureCatalog.plugins {
            for ext in ["eaf", "elyx"] {
                let match = AyuNativePluginCatalog.packageRecord(extension: ext, sha256: other.sha256)
                XCTAssertEqual(match?.id, other.packageExtension == ext ? other.id : nil)
            }
            XCTAssertEqual(AyuNativePluginCatalog.descriptor(id: other.id, digest: other.sha256)?.version, other.version)
            XCTAssertNil(AyuNativePluginCatalog.descriptor(id: "wrong", digest: other.sha256))
        }
    }

    @MainActor func testFeatureSettingsAndGenerationOwnership() throws {
        let suite = "feature.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reporter = AyuNativePluginReporter { _ in XCTFail() }
        let catalog = AyuFeatureCatalog.plugins
        XCTAssertEqual(Set(catalog.map(\.sha256)).count, catalog.count)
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
