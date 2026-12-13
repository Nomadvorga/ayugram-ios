import Foundation

/// The enabled flag lives only in the registration domain, never in persistent preferences.
/// Only the settings dictionary under the service's per-plugin key survives an app restart.
@MainActor final class AyuFeatureAdapter: AyuNativePluginAdapter {
    private let generation = UUID().uuidString
    private var active = false
    private var settingObserver: NSObjectProtocol?
    private var prefix: String { "ayu.plugin.runtime." + self.pluginID }

    override func enable() throws {
        let rows = try self.settings()
        self.active = true
        let binding: (String, String, ClosedRange<Int>)?
        switch self.pluginID {
        case "jpeg_quality": binding = ("AyuJPEGQualitySelected", "quality", 1...100)
        case "auto_scroll": binding = ("AyuAutoScrollSpeedSelected", "last_speed", 1...30)
        default: binding = nil
        }
        if let (name, key, range) = binding, self.settingObserver == nil, let row = rows.first(where: { $0.key == key }) {
            self.settingObserver = NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] event in
                guard let number = event.object as? Int, range.contains(number) else { return }
                MainActor.assumeIsolated {
                    guard let self, self.active else { return }
                    try? self.set(row, value: .string(String(number)))
                }
            }
        }
        self.publish(rows)
    }

    override func disable() {
        guard self.active else { return }
        self.active = false
        if let observer = self.settingObserver {
            NotificationCenter.default.removeObserver(observer)
            self.settingObserver = nil
        }
        self.publish([])
    }

    private func publish(_ rows: [AyuPluginSetting]) {
        var flags: [String: Any] = [self.prefix: self.active]
        for row in rows {
            guard let key = row.key else { continue }
            let name = self.prefix + "." + key
            switch row.value {
            case let .bool(value): flags[name] = value
            case let .integer(value): flags[name] = Int(clamping: value)
            case let .string(value):
                if case .numeric = self.schema[key] { flags[name] = Int(value) }
                else { flags[name] = value }
            default: break
            }
        }
        if !self.active {
            // Drop any projected settings, including text entered for Profile Number.
            for key in self.schema.keys { flags[self.prefix + "." + key] = "" }
        }
        self.defaults.register(defaults: flags)
        NotificationCenter.default.post(name: Notification.Name("AyuPluginRuntimeChanged"), object: self.pluginID)
    }

    private enum Option {
        case toggle(String, Bool)
        case choice(String, [String], Int = 0)
        case text(String, String, Int)
        case numeric(String, Int, ClosedRange<Int>)
        case lines
    }

    private var fields: [(String, Option)] {
        switch self.pluginID {
        case "jpeg_quality": return [("quality", .numeric("Качество JPEG (1–100)", 85, 1...100))]
        case "selall": return [("remove_limit", .toggle("Выбирать больше 100 сообщений по частям", false))]
        case "profile_wallpaper": return [
            ("blur", .choice("Размытие", (0...5).map { String($0) })),
            ("dim_pct", .choice("Затемнение", (0...20).map { "\($0 * 5)%" }, 6)),
            ("opacity_pct", .choice("Непрозрачность блоков", (0...20).map { "\($0 * 5)%" }, 10))
        ]
        case "uname-in-name": return [
            ("uname-in-name.template", .text("Имя {o} и псевдоним {u}", "{o} | @{u}", 128)),
            ("uname-in-name.copy-on-long-press", .toggle("Копировать @username удержанием", true))
        ]
        case "header_call_button": return [("skip_call_confirm", .toggle("Звонить без подтверждения", false))]
        case "quick_back": return [
            ("target_mode", .choice("Куда вернуться", ["Главный экран", "Начало раздела"])),
            ("vibration", .choice("Вибрация", ["Нет", "Лёгкая", "Средняя", "Сильная"], 2))
        ]
        case "quick_select": return [
            ("enabled", .toggle("Ускорять выделение", true)),
            ("speed_multiplier", .text("Множитель скорости (0.2–50)", "4.0", 8)),
            ("min_step", .numeric("Минимальный шаг (0–500)", 12, 0...500)),
            ("max_step_per_call", .numeric("Шаг выделения (1–256)", 64, 1...256))
        ]
        case "auto_scroll": return [
            ("remember_speed", .toggle("Запоминать скорость", false)),
            ("last_speed", .numeric("Сохранённая скорость (1–30)", 3, 1...30))
        ]
        case "Round_Videos_Configurator": return [
            ("resolution", .choice("Разрешение, пикс.", ["128", "256", "384", "512", "640"], 2)),
            ("bitrate", .choice("Битрейт, кбит/с", ["600", "800", "1000", "1200", "1400"], 3))
        ]
        case "log_quote": return (4...10).map { count in
            ("line_\(count)", .text("Отступ для \(count) строк", count == 4 ? "33" : "48", 4))
        }
        case "round_client_detector": return [
            ("time_badge_enabled", .toggle("Показывать платформу возле времени", true)),
            ("show_technical_details", .toggle("Технические сведения о записи", true))
        ]
        case "bubble_chat_editor": return [
            ("outline_enable", .toggle("Включить обводку", true)),
            ("outline_in", .text("Входящие #RRGGBB", "#FFFFFF", 7)),
            ("outline_out", .text("Исходящие #RRGGBB", "#FFFFFF", 7)),
            ("outline_size", .choice("Толщина", ["0,5", "1", "1,5", "2", "3"], 1)),
            ("outline_alpha", .choice("Непрозрачность", ["25%", "50%", "75%", "100%"], 3)),
            ("force_stroke", .toggle("Обводка поверх переходов", false))
        ]
        case "custom_chats_title": return [
            ("custom_chats_title", .text("Заголовок списка чатов", "", 128)),
            ("telegram_logo", .toggle("Логотип Telegram вместо текста", false)),
            ("account_titles", .text("Заголовки по аккаунтам, по строке ID=текст", "", 2048))
        ]
        case "chip_folders": return [
            ("chip_style", .choice("Стиль", ["Заливка", "Контур", "Призрачный"])),
            ("chip_shape", .choice("Форма", ["Капсула", "Скруглённая", "Мягкая", "Квадратная", "Динамическая", "Выразительная", "Альтернативная", "Своя"], 5)),
            ("chip_size", .choice("Размер", ["Компактный", "Обычный", "Крупный", "Свой"], 1)),
            ("custom_height", .numeric("Высота (36–64)", 48, 36...64)),
            ("chip_spacing", .choice("Интервалы", ["Плотные", "Обычные", "Широкие", "Свои"], 1)),
            ("md3_colors", .toggle("Использовать цвета темы", true)),
            ("color_chip_active", .text("Активный фон #RRGGBB", "", 7)),
            ("color_chip_inactive", .text("Неактивный фон #RRGGBB", "", 7)),
            ("color_text_active", .text("Активный текст #RRGGBB", "", 7)),
            ("color_text_inactive", .text("Неактивный текст #RRGGBB", "", 7)),
            ("chip_anim", .choice("Анимация", ["Нет", "Желе", "Сжатие", "Прожатие", "Пружина"])),
            ("anim_speed", .numeric("Скорость, % (50–200)", 100, 50...200)),
            ("radius_active", .numeric("Радиус выбранной папки (0–40)", 20, 0...40)),
            ("radius_inactive", .numeric("Радиус остальных папок (0–40)", 20, 0...40)),
            ("radius_custom_active", .numeric("Активная папка в выразительном стиле", 11, 0...40)),
            ("radius_outer", .numeric("Внешний радиус", 20, 0...40)),
            ("radius_inner", .numeric("Внутренний радиус", 8, 0...40)),
            ("radius_alt_active", .numeric("Альтернативный активный радиус", 20, 0...40)),
            ("radius_alt_outer", .numeric("Альтернативный внешний радиус", 20, 0...40)),
            ("custom_spacing", .numeric("Расстояние между папками (0–12)", 6, 0...12))
        ]
        case "pincolor_plugin": return [
            ("enabled", .toggle("Выделять закреплённые чаты", false)),
            ("custom_color", .text("Цвет #RRGGBB или пусто для авто", "", 7))
        ]
        case "reactions_total": return [
            ("enabled", .toggle("Показывать сумму реакций", true)),
            ("position", .choice("Позиция относительно времени", ["Слева", "Справа"])),
            ("style", .choice("Вид счётчика", ["♥", "Σ", "Число"])),
            ("compact", .toggle("Сокращать большие числа", false)),
            ("only_channels", .toggle("Только каналы", false)),
            ("skip_paid", .toggle("Исключить платные реакции", false)),
            ("min_count", .text("Минимум реакций", "1", 10))
        ]
        case "hide_attach_buttons": return [
            ("hide_gallery", .toggle("Скрыть галерею", false)),
            ("hide_document", .toggle("Скрыть файлы", false)),
            ("hide_music", .toggle("Скрыть музыку", false)),
            ("hide_contact", .toggle("Скрыть контакты", false)),
            ("hide_location", .toggle("Скрыть геопозицию", false)),
            ("hide_poll", .toggle("Скрыть опросы", false)),
            ("hide_quick_replies", .toggle("Скрыть быстрые ответы", false)),
            ("hide_article", .toggle("Скрыть статьи", false)),
            ("hide_all_bots", .toggle("Скрыть всех ботов", false))
        ]
        case "camera_flip": return [
            ("trigger", .choice("Переключение камеры", ["Свайп вверх или вниз", "Свайп вверх", "Свайп вниз", "Двойное касание"])),
            ("haptic", .toggle("Тактильный отклик", true))
        ]
        case "VidMsgBtnOfst": return [
            ("invert", .toggle("Поменять кнопки местами", false)),
            ("hide_flash", .toggle("Скрыть вспышку", false)),
            ("hide_camera", .toggle("Скрыть переключение камеры", false)),
            ("offset_x", .text("Отступ справа", "499", 5)), ("offset_y", .text("Отступ снизу", "0", 5)),
            ("scale", .text("Масштаб, % (50–200)", "100", 3)), ("alpha", .text("Непрозрачность, %", "100", 3))
        ]
        case "no_auto_play": return [
            ("stop_voice_autoplay", .toggle("Останавливать после голосовых и кружков", true)),
            ("stop_track_autoplay", .toggle("Останавливать после трека", true)),
            ("stop_separated_voice_only", .toggle("Только между несмежными голосовыми", false))
        ]
        case "chatInputLines": return [("max_lines", .lines)]
        case "record_blocker": return [
            ("enabled", .toggle("Блокировка включена", true)),
            ("block_voice", .toggle("Блокировать голосовые", true)),
            ("block_round", .toggle("Блокировать кружки", true)),
            ("show_bulletin", .toggle("Уведомлять о блокировке", true))
        ]
        case "hide_paid_reactions": return [("enabled", .toggle("Скрывать платные реакции", true))]
        case "etg_weekday": return [("mode", .choice("День недели", ["Полное (понедельник)", "Сокращённое (пн)", "Номер (1–7)"]))]
        case "number_in_profile_randomizer_rn": return [
            ("country_code", .text("Код страны", "7", 8)), ("operator_code", .text("Код оператора", "", 12)),
            ("custom_numbers", .text("Свои номера через запятую", "", 1024))
        ]
        default: return []
        }
    }

    private var schema: [String: Option] { Dictionary(uniqueKeysWithValues: self.fields) }

    private func normalize(_ value: AyuBridgeValue, option: Option) throws -> AyuBridgeValue {
        switch (option, value) {
        case (.toggle, .bool): return value
        case let (.choice(_, items, _), .integer(index)) where index >= 0 && index < Int64(items.count): return value
        case let (.text(_, _, limit), .string(text)) where text.count <= limit: return value
        case let (.numeric(_, initial, range), .string(text)):
            let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? initial
            return .string(String(min(range.upperBound, max(range.lowerBound, number))))
        case let (.lines, .string(text)):
            let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 10
            return .string(String(max(1, min(50, number))))
        default: throw AyuPluginService.Failure.operation("INVALID_SETTING")
        }
    }

    override func settings() throws -> [AyuPluginSetting] {
        let saved = try self.loadValues()
        return try self.fields.map { key, option in
            var descriptor: [String: AyuBridgeValue] = ["key": .string(key), "native_generation": .string(self.generation)]
            let type: String, label: String, fallback: AyuBridgeValue
            switch option {
            case let .toggle(title, flag): (type, label, fallback) = ("Switch", title, .bool(flag))
            case let .choice(title, items, initial):
                (type, label, fallback) = ("Selector", title, .integer(Int64(initial)))
                descriptor["items"] = .array(items.map(AyuBridgeValue.string))
            case let .text(title, initial, limit):
                (type, label, fallback) = ("Input", title, .string(initial))
                descriptor["max_length"] = .integer(Int64(limit))
                if key == "account_titles" { descriptor["multiline"] = .bool(true) }
            case let .numeric(title, initial, _):
                (type, label, fallback) = ("Input", title, .string(String(initial)))
                descriptor["max_length"] = .integer(8)
            case .lines:
                (type, label, fallback) = ("Input", "Максимум строк (1–50)", .string("10"))
                descriptor["max_length"] = .integer(8)
            }
            descriptor["type"] = .string(type)
            descriptor["text"] = .string(label)
            descriptor["default"] = fallback
            return AyuPluginSetting(descriptor: .object(descriptor), value: try self.normalize(saved[key] ?? fallback, option: option))
        }
    }

    override func set(_ row: AyuPluginSetting, value: AyuBridgeValue) throws {
        guard self.active, row.descriptor["native_generation"].string == self.generation,
              let key = row.key, let option = self.schema[key] else { throw AyuPluginService.Failure.operation("STALE_SETTING") }
        var rows = try self.settings()
        guard let index = rows.firstIndex(where: { $0.key == key && $0.type == row.type }) else { throw AyuPluginService.Failure.operation("INVALID_SETTING") }
        rows[index].value = try self.normalize(value, option: option)
        try self.setValue(rows[index].value, for: key)
        self.publish(rows)
    }
}
