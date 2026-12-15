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
            XCTAssertEqual(defaults.object(forKey: key) as? Bool, !["audio_router", "edit_mode"].contains(feature.id), feature.id)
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

    @MainActor func testFeatureSwitchSurvivesReloadAndRemainsEditable() throws {
        let suite = "feature.switch." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (id, key) in [("qr_gallery", "enabled"), ("KWFilter", "filter_enabled"), ("formatsend", "formatsend_enabled"), ("ok_playlists", "reset_progress"),
                          ("audio_router", "plugin_active_master"), ("edit_mode", "edit_mode_active"), ("iconmover", "enabled"), ("liquid_glass", "enabled"),
                          ("msg_stats", "show_chat"), ("player_resume", "minimize_on_close"), ("pill_stats_fm", "enable_pill"), ("QuickCloseButton", "drawer_button_enabled"),
                          ("spam_collapse", "collapse_messages"), ("okgram", "status"), ("animated_new_messages", "anim_msgs"), ("animated_new_messages", "enabled")] {
            let feature = try XCTUnwrap(AyuFeatureCatalog.plugins.first { $0.id == id })
            let reporter = AyuNativePluginReporter { _ in XCTFail() }
            let prefix = "ayu.plugin.runtime." + id
            let first = feature.make(defaults, reporter)
            try first.enable()
            let row = try XCTUnwrap(first.settings().first { $0.key == key })
            try first.set(row, value: .bool(true))
            XCTAssertTrue(defaults.bool(forKey: prefix), id)
            try first.set(row, value: .bool(false))
            XCTAssertFalse(defaults.bool(forKey: prefix), id)
            first.disable()
            XCTAssertThrowsError(try first.set(row, value: .bool(true)))
            try first.enable()
            XCTAssertThrowsError(try first.set(row, value: .bool(true)))
            XCTAssertFalse(defaults.bool(forKey: prefix), id)
            first.disable()
            let next = feature.make(defaults, reporter)
            try next.enable()
            XCTAssertFalse(defaults.bool(forKey: prefix), id)
            XCTAssertThrowsError(try next.set(row, value: .bool(true)))
            let restored = try XCTUnwrap(next.settings().first { $0.key == key })
            try next.set(restored, value: .bool(true))
            XCTAssertTrue(defaults.bool(forKey: prefix), id)
            XCTAssertNil(defaults.persistentDomain(forName: suite)?[prefix])
            next.disable()
        }
    }

    @MainActor func testPreferenceMigrationAndNativeProjection() throws {
        let suite = "feature.migration." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cases: [(String, String, AyuBridgeValue, String, AyuBridgeValue, String)] = [
            ("ayu_lyrics_sources", "provider", .integer(2), "pref_source", .integer(1), "2"),
            ("voice_changer_rt", "effect", .integer(1), "effect_index", .integer(6), "1"),
            ("femboy_lyricsPP_plugin", "offset", .string("-125"), "sync_offset_sec", .string("-0.125"), "-125"),
            ("AtmosFX", "emoji", .string("🍁"), "custom_emoji", .string("🍁"), "🍁"),
            ("browser_shortcut", "url", .string("https://example.org"), "target_url", .string("https://example.org"), "https://example.org"),
            ("extera_clean", "days", .string("180"), "inactive_days", .integer(180), "180"),
            ("gifts_studio", "columns", .string("4"), "cols", .integer(4), "4"),
            ("stella", "size", .string("110"), "height_dp", .string("110"), "110"),
            ("voice_soundpad", "volume", .string("61"), "volume_pct", .integer(61), "61"),
            ("edge_tts_voiceover", "speed", .string("37"), "rate", .string("-26%"), "37"),
            ("itt", "proxy", .integer(2), "host", .integer(3), "2"),
            ("groq_transcriber_dop", "locale", .string("en-US"), "language_idx", .integer(2), "en-US"),
            ("n0transcriber", "locale", .string("en-US"), "language", .integer(1), "en-US"),
            ("image_fx_fork", "intensity", .string("75"), "default_intensity", .integer(2), "75"),
            ("gradient_mini_player", "opacity", .string("40"), "transparency", .integer(1), "40"),
            ("ayu_soundpad", "volume", .string("100"), "volume_mvp", .integer(4), "100"),
            ("volume_scroll", "step", .string("260"), "scroll_amount", .integer(1), "260"),
            ("animated_new_messages", "effect", .integer(1), "anim_style", .integer(8), "1"),
            ("EasyShortcuts", "rules", .string("!x=a=b"), "shortcuts", .array([.object(["pattern": .string("!x"), "replacement": .string("a=b"), "is_regex": .bool(false)])]), "!x=a=b"),
            ("attach_gallery_grid", "columns_landscape", .string("5"), "grid_columns_landscape", .integer(2), "5")
        ]
        for (id, legacy, old, source, expected, projected) in cases {
            let adapter = AyuFeatureAdapter(pluginID: id, defaults: defaults) { _ in XCTFail() }
            let field = "ayu.plugin.runtime.\(id).\(legacy)"
            try adapter.saveValues([legacy: old, "other": .bool(true)])
            try adapter.enable()
            let migrated = try adapter.loadValues()
            XCTAssertEqual(migrated, [source: expected, "other": .bool(true)], id)
            XCTAssertEqual(defaults.string(forKey: field), projected, id)
            let row = try XCTUnwrap(adapter.settings().first { $0.key == source || $0.key == legacy })
            try adapter.set(row, value: row.value)
            XCTAssertEqual(try adapter.loadValues(), migrated, id)
            adapter.disable()
            XCTAssertEqual(defaults.string(forKey: field), "", id)
            let next = AyuFeatureAdapter(pluginID: id, defaults: defaults) { _ in XCTFail() }
            try next.enable()
            XCTAssertEqual(defaults.string(forKey: field), projected, id)
            XCTAssertEqual(try next.loadValues(), migrated, id)
            next.disable()
        }
    }

    @MainActor func testPresetConflictsCustomValuesAndInvalidMigration() throws {
        let suite = "feature.preset." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let adapter = AyuFeatureAdapter(pluginID: "n0transcriber", defaults: defaults) { _ in XCTFail() }
        try adapter.saveValues(["language": .integer(2), "locale": .string("en-US")])
        try adapter.enable()
        let row = try XCTUnwrap(adapter.settings().first { $0.key == "locale" })
        XCTAssertEqual(row.value, .string("ru-RU"))
        try adapter.set(row, value: .string("en-GB"))
        XCTAssertEqual(try adapter.loadValues(), ["locale": .string("en-GB")])
        try adapter.set(row, value: .string("fr-FR"))
        XCTAssertEqual(try adapter.loadValues(), ["language": .integer(5)])
        adapter.disable()

        let invalid = AyuFeatureAdapter(pluginID: "itt", defaults: defaults) { _ in XCTFail() }
        let original: [String: AyuBridgeValue] = ["proxy": .integer(1), "host": .integer(2)]
        try invalid.saveValues(original)
        XCTAssertThrowsError(try invalid.enable())
        XCTAssertEqual(try invalid.loadValues(), original)
        XCTAssertFalse(defaults.bool(forKey: "ayu.plugin.runtime.itt"))

        let shortcuts = AyuFeatureAdapter(pluginID: "EasyShortcuts", defaults: defaults) { _ in XCTFail() }
        let regex: AyuBridgeValue = .array([.object(["pattern": .string("a+"), "replacement": .string("b"), "is_regex": .bool(true)])])
        try shortcuts.saveValues(["shortcuts": regex])
        XCTAssertThrowsError(try shortcuts.enable())
        XCTAssertEqual(try shortcuts.loadValues(), ["shortcuts": regex])
    }

    @MainActor func testSettingsKeepIndependentGatesAndNativeSelections() throws {
        let suite = "feature.gates." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = AyuFeatureAdapter(pluginID: "audio_router", defaults: defaults) { _ in XCTFail() }
        try audio.enable()
        try audio.set(XCTUnwrap(audio.settings().first { $0.key == "output" }), value: .integer(1))
        audio.disable()
        try audio.enable()
        XCTAssertFalse(defaults.bool(forKey: "ayu.plugin.runtime.audio_router"))
        XCTAssertEqual(defaults.integer(forKey: "ayu.plugin.runtime.audio_router.output"), 1)
        audio.disable()
        try audio.saveValues(["input": .integer(2)])
        try audio.enable()
        XCTAssertTrue(defaults.bool(forKey: "ayu.plugin.runtime.audio_router"))
        try audio.set(XCTUnwrap(audio.settings().first { $0.key == "plugin_active_master" }), value: .bool(false))
        audio.disable()
        try audio.enable()
        XCTAssertFalse(defaults.bool(forKey: "ayu.plugin.runtime.audio_router"))
        XCTAssertEqual(defaults.integer(forKey: "ayu.plugin.runtime.audio_router.input"), 2)
        audio.disable()

        let animation = AyuFeatureAdapter(pluginID: "animated_new_messages", defaults: defaults) { _ in XCTFail() }
        try animation.enable()
        let rows = try animation.settings()
        let master = try XCTUnwrap(rows.first { $0.key == "enabled" })
        let messages = try XCTUnwrap(rows.first { $0.key == "anim_msgs" })
        try animation.set(master, value: .bool(false))
        try animation.set(messages, value: .bool(true))
        XCTAssertFalse(defaults.bool(forKey: "ayu.plugin.runtime.animated_new_messages"))
        try animation.set(messages, value: .bool(false))
        try animation.set(master, value: .bool(true))
        XCTAssertFalse(defaults.bool(forKey: "ayu.plugin.runtime.animated_new_messages"))
        animation.disable()

        let lyrics = AyuFeatureAdapter(pluginID: "femboy_lyricsPP_plugin", defaults: defaults) { _ in XCTFail() }
        try lyrics.enable()
        let offset = try XCTUnwrap(lyrics.settings().first)
        try lyrics.set(offset, value: .string("-1,234"))
        for invalid in ["nan", "inf", "5.01", "-6", ""] {
            XCTAssertThrowsError(try lyrics.set(offset, value: .string(invalid)))
        }
        XCTAssertEqual(defaults.integer(forKey: "ayu.plugin.runtime.femboy_lyricsPP_plugin.offset"), -1234)
        lyrics.disable()
    }

    @MainActor func testGiftDeadlineAndRunLifetime() throws {
        let suite = "feature.gift." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let adapter = AyuFeatureAdapter(pluginID: "gift_scheduler", defaults: defaults) { _ in XCTFail() }
        let prefix = "ayu.plugin.runtime.gift_scheduler."
        let generation = prefix + "native_generation"
        let limit = prefix + "max_late_min"
        try adapter.enable()
        let row = try XCTUnwrap(adapter.settings().first { $0.key == "max_late_min" })
        let run = try XCTUnwrap(defaults.string(forKey: generation))
        XCTAssertEqual(row.descriptor["native_generation"].string, run)
        XCTAssertEqual(defaults.string(forKey: limit), "360")
        try adapter.set(row, value: .string(" 0,5 "))
        for invalid in ["-1", "NaN", "inf", "525601", "1,2,3", ""] {
            XCTAssertThrowsError(try adapter.set(row, value: .string(invalid)))
        }
        XCTAssertEqual(defaults.string(forKey: limit), "0.5")
        XCTAssertEqual(defaults.string(forKey: generation), run)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?[generation])
        adapter.disable()
        XCTAssertEqual(defaults.string(forKey: generation), "")
        XCTAssertEqual(defaults.string(forKey: limit), "")
        try adapter.enable()
        XCTAssertNotEqual(defaults.string(forKey: generation), run)
        XCTAssertThrowsError(try adapter.set(row, value: .string("100")))
        XCTAssertEqual(defaults.string(forKey: limit), "0.5")
        adapter.disable()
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
