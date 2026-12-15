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
        "custom_chats_title": Change("custom_chats_title", .string("Чаты ⭐️")),
        "mnd_global_sf_font": Change("family", .string("serif")),
        "extera_rpc": Change("title", .string("Track")),
        "voicer": Change("locale", .string("it-IT")),
        "iphone_like_Portret": Change("radius", .string("55"), .string("50")),
        "femboy_lyricsPP_plugin": Change("sync_offset_sec", .string("-0,125"), .string("-0.125")),
        "ayu_lyrics_sources": Change("provider", .integer(2)),
        "meow_reply": Change("trigger", .string("мур")),
        "split_forwards": Change("size", .string("3")),
        "translatica": Change("lang", .string("es")),
        "Combined_Custom_Banner": Change("color", .string("#ABCDEF")),
        "feel_rich": Change("balance", .string("4321")),
        "tab_order": Change("order", .string("files music media")),
        "rescue_call": Change("name", .string("Пример")),
        "stars_unlock_rub": Change("kopecks", .string("110")),
        "settings_wallpaper": Change("opacity", .string("20")),
        "motion_blur_fx": Change("blur_intensity", .string("15")),
        "fix_endpoint_gooey": Change("offset_y", .string("-31"), .string("-30")),
        "killex": Change("blocked", .string("@example")),
        "ndb": Change("opacity", .string("25")),
        "steam": Change("steam_id", .string("76561198000000001")),
        "account_hider": Change("hidden_ids", .string("123,456")),
        "proxy_sub": Change("url", .string("https://example.org/list")),
        "visual_ecstasy": Change("glass_color", .string("5588BB")),
        "ios_like_selection": Change("animations_speed", .string("4")),
        "all_chats_loader": Change("limit", .string("99"), .string("100")),
        "channelstats": Change("limit", .string("500")),
        "folder_control": Change("hidden_folder_ids", .string("3,4")),
        "pacman_archive_chance": Change("chance_percent", .string("0")),
        "status_adder": Change("templates", .string("Отошёл|Работаю")),
        "voice_changer_rust": Change("custom_pitch", .string("7")),
        "equalizer": Change("bass", .string("-4")),
        "zwyVolumeNormalizer": Change("target", .string("25")),
        "floating_rounds": Change("bubble_size_percent", .string("150")),
        "tabCustom": Change("icon_size", .string("55")),
        "plugins_command_scanner": Change("trigger_command", .string("!")),
        "log_quote": Change("line_4", .string("36")),
        "number_in_profile_randomizer_rn": Change("country_code", .string("44")),
        "side_panel": Change("count_custom", .string("999"), .string("500")),
        "notification_center": Change("close_after_clear", .bool(true)),
        "gift_scheduler": Change("max_late_min", .string("0,5"), .string("0.5")),
        "shareui_advcalc": Change("precision", .string("4"))
    ]

    private static func sample(_ row: AyuPluginSetting, adapter: AyuFeatureAdapter) -> Change? {
        guard let key = row.key else { return nil }
        if let change = self.changes[adapter.pluginID], change.key == key { return change }
        switch row.value {
        case let .bool(value): return Change(key, .bool(!value))
        case let .integer(index) where (row.descriptor["items"].array?.count ?? 0) > 1:
            return Change(key, .integer(index == 0 ? 1 : 0))
        case let .string(text):
            if let range = adapter.probeRange(for: key) {
                let other = Int(text) == range.lowerBound ? range.upperBound : range.lowerBound
                return Change(key, .string(String(other)))
            }
            return Change(key, .string(text == "7" ? "8" : "7"))
        default: return nil
        }
    }

    public static func run() async -> [[String: String]] {
        let suite = "ayu.probe." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return [] }
        defer { defaults.removePersistentDomain(forName: suite) }
        var results: [[String: String]] = []
        for item in AyuFeatureCatalog.plugins {
            var fields: [String] = []
            let result = self.check(item, defaults: defaults, suite: suite, fields: &fields)
            results.append(["id": item.id, "sha256": item.sha256, "result": result, "fields": fields.sorted().joined(separator: ",")])
            await Task.yield()
        }
        return results
    }

    private static func check(_ item: AyuNativePluginDescriptor, defaults: UserDefaults, suite: String, fields: inout [String]) -> String {
        let prefix = "ayu.plugin.runtime." + item.id
        let reporter = AyuNativePluginReporter { _ in }
        guard let first = item.make(defaults, reporter) as? AyuFeatureAdapter else { return "adapter" }
        defer {
            first.disable()
            defaults.removeObject(forKey: first.storageKey)
        }
        var stage = "enable"
        do {
            guard !defaults.bool(forKey: prefix) else { return "leaked" }
            try first.enable()
            let generation = prefix + ".native_generation"
            guard let firstGeneration = defaults.string(forKey: generation), !firstGeneration.isEmpty,
                  defaults.persistentDomain(forName: suite)?[generation] == nil else { return "generation" }
            let activeByDefault = item.id != "edit_mode" && item.id != "audio_router"
            guard defaults.object(forKey: prefix) as? Bool == activeByDefault, defaults.persistentDomain(forName: suite)?[prefix] == nil else { return stage }
            let rows = try first.settings()
            guard Set(rows.compactMap(\.key)).count == rows.count else { return "schema" }
            if let change = self.changes[item.id], !rows.contains(where: { $0.key == change.key }) { return "missing_sample" }
            if rows.isEmpty {
                first.disable()
                return !defaults.bool(forKey: prefix) && defaults.string(forKey: generation) == "" ? "lifecycle" : "disable"
            }
            var expected = rows.map(\.value)
            let keys = rows.compactMap(\.key)
            func matches(_ current: [AyuPluginSetting]) -> Bool {
                current.compactMap(\.key) == keys && current.map(\.value) == expected
            }
            func projected() -> Bool {
                let persistent = defaults.persistentDomain(forName: suite)
                return zip(keys, expected).allSatisfy { key, value in
                    let field = prefix + "." + key
                    guard persistent?[field] == nil else { return false }
                    switch value {
                    case let .bool(flag): return defaults.object(forKey: field) as? Bool == flag
                    case let .integer(number): return defaults.object(forKey: field) as? Int == Int(number)
                    case let .string(text): return defaults.string(forKey: field) == text
                    default: return false
                    }
                }
            }
            for (index, row) in rows.enumerated() {
                stage = "change." + keys[index]
                guard let change = self.sample(row, adapter: first), row.value != change.expected else { return stage }
                try first.set(row, value: change.input)
                expected[index] = change.expected
                guard try matches(first.settings()) else { return stage }
                guard projected() else { return "projection." + change.key }
            }
            let effect = defaults.bool(forKey: prefix)
            first.disable()
            func disabled() -> Bool {
                !defaults.bool(forKey: prefix) && defaults.string(forKey: generation) == "" && rows.compactMap(\.key).allSatisfy { defaults.string(forKey: prefix + "." + $0) == "" }
            }
            guard disabled() else { return "disable" }
            stage = "restore"
            let second = item.make(defaults, reporter)
            defer { second.disable() }
            guard disabled() else { return "auto_enable" }
            try second.enable()
            guard let secondGeneration = defaults.string(forKey: generation), !secondGeneration.isEmpty,
                  secondGeneration != firstGeneration else { return "generation" }
            guard try matches(second.settings()), projected(), defaults.bool(forKey: prefix) == effect else { return stage }
            for (index, row) in rows.enumerated() {
                stage = "stale." + keys[index]
                do {
                    try second.set(row, value: row.value)
                    return stage
                } catch AyuPluginService.Failure.operation("STALE_SETTING") {
                    guard try matches(second.settings()), projected(), defaults.bool(forKey: prefix) == effect else { return stage }
                }
            }
            second.disable()
            guard disabled() else { return "disable" }
            fields = keys
            return "settings"
        } catch {
            return stage
        }
    }
}
#endif
