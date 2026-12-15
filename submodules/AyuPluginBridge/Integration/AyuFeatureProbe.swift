#if targetEnvironment(simulator)
import Foundation

/// Exercises the compiled adapters against an empty preferences suite. No plugin source is loaded.
@MainActor public enum AyuFeatureProbe {
    private struct Change {
        let key: String
        let input: AyuBridgeValue
        let expected: AyuBridgeValue

        init(_ key: String, _ input: AyuBridgeValue, _ expected: AyuBridgeValue? = nil) {
            self.key = key
            self.input = input
            self.expected = expected ?? input
        }
    }

    private static let changes: [String: Change] = [
        "formatsend": Change("mode", .integer(8)),
        "TextReplacement": Change("message_format", .integer(5)),
        "EasyShortcuts": Change("rules", .string("!hi=Привет 👋")),
        "quick_stickers": Change("limit", .string("99"), .string("20")),
        "chatInputLines": Change("max_lines", .string("0"), .string("1")),
        "fast_answers": Change("entries", .string("Да|Нет|👩‍💻")),
        "formatted_copy": Change("copy_timestamp_enabled", .bool(false)),
        "reaction_finder": Change("msg_limit", .string("8000"), .string("5000")),
        "search_plus": Change("multi_separator", .string("::")),
        "gift_stats": Change("top_limit", .string("0"), .string("1")),
        "gifts_studio": Change("cols", .integer(8)),
        "AtmosFX": Change("custom_emoji", .string("🌧️")),
        "browser_shortcut": Change("target_url", .string("https://example.org/")),
        "edge_tts_voiceover": Change("rate", .string("20%"), .string("+20%")),
        "extera_clean": Change("inactive_days", .string("4000"), .string("3650")),
        "stella": Change("height_dp", .string("250"), .string("200")),
        "voice_soundpad": Change("volume_pct", .string("65")),
        "ayu_soundpad": Change("volume", .string("75")),
        "volume_scroll": Change("step", .string("500")),
        "animated_new_messages": Change("effect", .integer(1)),
        "image_fx_fork": Change("intensity", .string("25")),
        "gradient_mini_player": Change("opacity", .string("55")),
        "itt": Change("proxy", .integer(2)),
        "groq_transcriber_dop": Change("locale", .string("pl-PL")),
        "n0transcriber": Change("locale", .string("uk-UA")),
        "gift_parser": Change("command", .string(".test")),
        "quotify_plus": Change("quote_font_size", .string("70"), .string("64")),
        "translatorplus": Change("cache", .bool(false)),
        "whisper_transcribe": Change("locale", .string("en-US")),
        "player_clip": Change("dimming", .integer(0)),
        "voice_chapters": Change("auto_play_on_seek", .bool(false)),
        "music_player_actions_cactus": Change("step", .string("-5"), .string("1")),
        "ayu_round_effects": Change("filter", .integer(2)),
        "attach_gallery_grid": Change("columns", .string("3")),
        "jpeg_quality": Change("quality", .string("101"), .string("100")),
        "camera_enhancer": Change("enable_double_tap_switch", .bool(false)),
        "no_auto_play": Change("stop_voice_autoplay", .bool(false)),
        "one_line_chats": Change("hide_time", .bool(false)),
        "monocolorui": Change("gradient", .bool(false)),
        "glassify": Change("glass_strength", .string(" 72 "), .string("72")),
        "ios_overscroll": Change("intensity", .string("-1"), .string("1")),
        "ram_info_pill": Change("enable_pill", .bool(false)),
        "auto_scroll": Change("remember_speed", .bool(true)),
        "custom_chats_title": Change("custom_chats_title", .string("Чаты ⭐️"))
    ]

    // In addition to the hand-picked boundary cases, exercise a writable
    // setting on every other adapter with a settings page.
    private static func sample(_ rows: [AyuPluginSetting]) -> Change? {
        for row in rows {
            guard let key = row.key else { continue }
            switch row.value {
            case let .bool(value): return Change(key, .bool(!value))
            case let .integer(index) where (row.descriptor["items"].array?.count ?? 0) > 1:
                return Change(key, .integer(index == 0 ? 1 : 0))
            default: break
            }
        }
        return nil
    }

    public static func run() async -> [[String: String]] {
        let suite = "ayu.probe." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return [] }
        defer { defaults.removePersistentDomain(forName: suite) }
        var results: [[String: String]] = []
        for item in AyuFeatureCatalog.plugins {
            let result = self.check(item, defaults: defaults, suite: suite)
            results.append(["id": item.id, "sha256": item.sha256, "result": result])
            await Task.yield()
        }
        return results
    }

    private static func check(_ item: AyuNativePluginDescriptor, defaults: UserDefaults, suite: String) -> String {
        let prefix = "ayu.plugin.runtime." + item.id
        let reporter = AyuNativePluginReporter { _ in }
        let first = item.make(defaults, reporter)
        defer {
            first.disable()
            defaults.removeObject(forKey: first.storageKey)
        }
        var stage = "enable"
        do {
            guard !defaults.bool(forKey: prefix) else { return "leaked" }
            try first.enable()
            guard defaults.bool(forKey: prefix), defaults.persistentDomain(forName: suite)?[prefix] == nil else { return stage }
            let rows = try first.settings()
            guard Set(rows.compactMap(\.key)).count == rows.count else { return "schema" }
            guard let change = self.changes[item.id] ?? self.sample(rows) else {
                first.disable()
                return defaults.bool(forKey: prefix) ? "disable" : "lifecycle"
            }
            stage = "change"
            guard let row = rows.first(where: { $0.key == change.key }), row.value != change.expected else { return stage }
            let field = prefix + "." + change.key
            try first.set(row, value: change.input)
            guard try first.settings().first(where: { $0.key == change.key })?.value == change.expected else { return stage }
            switch change.expected {
            case let .bool(flag) where (defaults.object(forKey: field) as? Bool) == flag: break
            case let .integer(number) where defaults.integer(forKey: field) == Int(number) && defaults.object(forKey: field) != nil: break
            case let .string(text) where defaults.string(forKey: field) == text: break
            default: return "projection"
            }
            first.disable()
            guard !defaults.bool(forKey: prefix), defaults.string(forKey: field) == "" else { return "disable" }
            stage = "restore"
            let second = item.make(defaults, reporter)
            defer { second.disable() }
            try second.enable()
            guard try second.settings().first(where: { $0.key == change.key })?.value == change.expected else { return stage }
            stage = "stale"
            do {
                try second.set(row, value: row.value)
                return stage
            } catch AyuPluginService.Failure.operation("STALE_SETTING") {
                guard try second.settings().first(where: { $0.key == change.key })?.value == change.expected else { return stage }
            }
            return "settings"
        } catch {
            return stage
        }
    }
}
#endif
