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
        case "tabCustom": binding = ("AyuTabSizeSelected", "icon_size", 1...88)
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
        case "topic_reopen_menu", "draft_shelf", "send_file_text", "emoji_downloader", "save_emoji", "extended_message_details", "todo_list", "floating_attach_button", "direct_drop_send", "centered_header", "tbg": return []
        case "animated_new_messages": return [
            ("effect", .choice("Появление сообщений", ["Масштаб", "Сдвиг", "Проявление"])),
            ("duration_ms", .numeric("Длительность, мс", 280, 80...900))
        ]
        case "ios_like_selection": return [("animations_speed", .numeric("Скорость выделения", 3, 1...5))]
        case "quiet_reactions": return [
            ("enable_big_groups", .toggle("Большие реакции в группах", false)),
            ("enable_big_pms", .toggle("Большие реакции в личных чатах", false)),
            ("enable_effects_groups", .toggle("Эффекты в группах", true)),
            ("enable_effects_pms", .toggle("Эффекты в личных чатах", true)),
            ("enable_haptic_groups", .toggle("Вибрация в группах", false)),
            ("enable_haptic_pms", .toggle("Вибрация в личных чатах", true))
        ]
        case "personal_quick_reactions": return [("groups", .toggle("По автору сообщения в группах", true))]
        case "custom_recent_reactions": return [
            ("reactions", .text("Реакции через пробел", "❤ 👍 🔥 😁 🎉", 256)),
            ("show_standard", .toggle("Добавлять стандартные реакции", true))
        ]
        case "reaction_finder": return [
            ("msg_limit", .numeric("Сколько сообщений проверить", 500, 1...5000)),
            ("quick_emojis", .text("Быстрые реакции через запятую", "👍, ❤️, 🔥, 😂, ⭐, 💎, 🎉, 😁, 😱, 😢, 👎, 💩, 🤡, 🤬, 🥰, 🤯, 🤔, 👏, 💯, 🐳", 512))
        ]
        case "formatted_copy": return [
            ("copy_timestamp_enabled", .toggle("Добавлять дату и время", true)),
            ("reply_quote_limit", .numeric("Длина цитаты ответа", 180, 0...1000))
        ]
        case "formatsend": return [("mode", .choice("Формат по умолчанию", ["Без формата", "Спойлер", "Жирный", "Курсив", "Жирный курсив", "Моно", "Зачёркнутый", "Подчёркнутый", "Цитата"]))]
        case "LatRussLang": return [("latin_rus_on", .toggle("Транслитерация при отправке", true))]
        case "TextReplacement": return [
            ("message_format", .choice("Оформление", ["Без формата", "Жирный", "Курсив", "Моно", "Цитата", "Спойлер", "Жирный курсив"])),
            ("russian_style", .choice("Кириллица", ["Обычная", "Капитель", "Штриховое подчёркивание"])),
            ("english_style", .choice("Латиница", ["Обычная", "Машинопись", "Жирный курсив", "Курсив", "Жирный", "Антиква"]))
        ]
        case "fast_answers": return [
            ("entries", .text("Ответы через |", "Привет!|Спасибо!|Хорошо|Напишу позже", 2048)),
            ("min_len", .numeric("Порог подсказок", 2, 1...20)),
            ("text_search", .toggle("Искать внутри ответа", false))
        ]
        case "quick_stickers": return [("limit", .numeric("Недавние стикеры в меню", 8, 2...20))]
        case "sticker_bar": return [("panel_enabled", .toggle("Показывать избранные стикеры", true))]
        case "sticker_hints_ecubz": return [("case_sensitive", .toggle("Учитывать регистр фразы", false))]
        case "msg_stats": return [("default_range", .choice("Период", ["Сутки", "Неделя", "Месяц", "Последние 5000 сообщений"], 1))]
        case "smart_bookmark": return [("default_category", .text("Категория по умолчанию", "Личное", 64))]
        case "KWFilter": return [
            ("keywords_list", .text("Слова или фразы через |", "", 2048)),
            ("case_insensitive", .toggle("Без учёта регистра", true)),
            ("filter_own_messages", .toggle("Скрывать и свои сообщения", false))
        ]
        case "spam_collapse": return [("min_count", .numeric("Повторов подряд для сворачивания", 3, 2...20))]
        case "direct_drop_send_fork": return [
            ("open_preview_before_send", .toggle("Подтвердить отправку файла", true)),
            ("enable_text_drag", .toggle("Переносить текст в поле ввода", true))
        ]
        case "ProfileForge": return [
            ("font", .choice("Шрифт имени", ["Системный", "Жирный", "Курсив", "Georgia", "Menlo"], 1)),
            ("title_color", .text("Цвет имени HEX", "FFFFFF", 7)),
            ("top", .text("Начало градиента HEX", "304477", 7)),
            ("bottom", .text("Конец градиента HEX", "106D78", 7)),
            ("opacity", .numeric("Непрозрачность баннера в процентах", 85, 0...100))
        ]
        case "all_chats_loader": return [("limit", .numeric("Размер загружаемого списка", 1000, 100...5000))]
        case "auto_sort_chats_ecubz": return [("type_order", .text("Порядок категорий через пробел", "unread owner admin private bot group channel secret other", 180))]
        case "channelstats": return [("limit", .numeric("Сообщений в выборке", 200, 20...1000))]
        case "contact_self_name": return [("contact_self_name_local_mode_v1", .toggle("Использовать полученное имя локально", false))]
        case "custom_fab": return [
            ("action", .choice("Кнопка создания сообщения", ["Новое сообщение", "Скрыть", "Поиск", "Открыть чат", "Инструменты списка"], 4)),
            ("chat_id", .text("Чат по ID или @username", "", 80))
        ]
        case "custom_profile": return [
            ("avatar_size", .numeric("Диаметр аватара", 100, 64...128)),
            ("title_size", .numeric("Размер имени", 28, 18...34)),
            ("hide_phone", .toggle("Скрывать номер", false)),
            ("hide_username", .toggle("Скрывать строку username", false))
        ]
        case "folder_control": return [("hidden_folder_ids", .text("Дополнительно скрыть папки по ID через запятую", "", 256))]
        case "folder_swipe": return [("edge_width", .choice("Правая зона действий над чатом", ["20%", "30%", "40%", "50%"], 1))]
        case "gift_stats": return [
            ("top_limit", .numeric("Дарителей в рейтинге", 100, 1...500)),
            ("export_limit", .numeric("Строк в экспорте", 10, 1...500))
        ]
        case "hidethechat": return [
            ("hidden_mode", .toggle("Скрывать выбранные чаты", true)),
            ("hidden_ids", .text("Дополнительные ID, @username или ссылки t.me через запятую", "", 512))
        ]
        case "one_line_chats": return [("hide_time", .toggle("Скрывать время", true)), ("hide_checks", .toggle("Скрывать галочки", true))]
        case "pacman_archive_chance": return [("chance_percent", .numeric("Вероятность анимации в процентах", 67, 0...100))]
        case "participants_channels": return [
            ("limit", .numeric("Максимум профилей за просмотр", 50, 1...200)),
            ("load_from_history", .toggle("Учитывать авторов недавних сообщений", false)),
            ("history_limit", .numeric("Максимум сообщений для поиска авторов", 100, 1...5000))
        ]
        case "search_bar_control": return [("pin_mode", .choice("Строка поиска", ["Закрепить", "Системное поведение"])), ("collapse_stories", .toggle("Сворачивать истории", false))]
        case "search_plus": return [("multi_separator", .text("Разделитель поисковых запросов", "|", 8))]
        case "similar_nft": return [("stars_only", .toggle("Только предложения за звёзды", false))]
        case "status_adder": return [("templates", .text("Статусы через |", "Занят|На связи|Сплю", 512)), ("name_format", .text("Шаблон публичного имени", "{status} {name}", 64))]
        case "advanced_search", "channel_inspector", "contact_time", "custom_support", "gift_search", "hide_empty_stories", "local_contact_override", "profile_info", "profile_photo_remover", "save_selected_files", "user_info_saver", "x_pins": return []
        case "camera_enhancer": return [
            ("enable_double_tap_switch", .toggle("Смена камеры двойным касанием", true)),
            ("lock_fps_30", .toggle("Ограничить съёмку до 30 кадров/с", false)),
            ("enable_round_config", .toggle("Ручные параметры кружков", true)),
            ("resolution", .choice("Размер, пикс.", ["384", "480", "512", "640"], 3)),
            ("bitrate_video", .choice("Видео, кбит/с", ["1000", "1400", "1600", "1800", "2000", "2300"], 3)),
            ("bitrate_audio", .choice("AAC, кбит/с", ["64", "96", "128", "160", "192", "256", "320"], 4)),
            ("enable_hevc", .toggle("Использовать HEVC", true))
        ]
        case "reworked_camera_enhancer": return [
            ("enable_wide_angle", .toggle("Сверхширокоугольная задняя камера в одиночном режиме", false)),
            ("custom_mode", .toggle("Ручные значения вместо пресета", false)),
            ("resolution_custom", .numeric("Размер, чётные пиксели", 720, 160...1080)),
            ("bitrate_video_custom", .numeric("Видео, кбит/с", 1500, 5...10000)),
            ("bitrate_audio_custom", .numeric("AAC, кбит/с", 128, 32...320)),
            ("enable_round_config", .toggle("Применять пресет кружков", true)),
            ("quality_preset", .choice("Размер и битрейт, кбит/с", ["160 · 5", "320 · 75", "400 · 1111", "Без изменений", "540 · 1000", "720 · 1500", "1080 · 2000"], 4)),
            ("enable_hevc", .toggle("Использовать HEVC", false))
        ]
        case "rounds_manager": return [
            ("rndVideo", .toggle("Отправлять кружок обычным видео, кроме однократных", false)),
            ("Editor", .toggle("Открывать предпросмотр перед отправкой", true)),
            ("Blur", .toggle("Убрать размытие фона записи", true))
        ]
        case "attach_gallery_grid": return [
            ("columns", .numeric("Колонки при открытии (1, 3 или 5, округление вверх)", 5, 1...5)),
            ("separate_landscape", .toggle("Отдельная сетка при открытии горизонтально", false)),
            ("columns_landscape", .numeric("Горизонтально (1, 3 или 5)", 5, 1...5)),
            ("enable_pinch_zoom", .toggle("Разрешить масштабирование", true))
        ]
        case "photo_picker_plus": return [
            ("show_date_pill", .toggle("Показывать дату фото", true)),
            ("show_chips", .toggle("Метки снимков экрана, Live и 4K", true))
        ]
        case "image_fx_fork": return [
            ("crop_width", .numeric("Ширина по центру, пикс. (0 — вся)", 0, 0...8192)),
            ("crop_height", .numeric("Высота по центру, пикс. (0 — вся)", 0, 0...8192)),
            ("intensity", .numeric("Сила фильтра, %", 80, 0...100))
        ]
        case "audio_router": return [
            ("input", .choice("Микрофон", ["Автоматически", "Встроенный", "Гарнитура", "Bluetooth HFP", "USB"])),
            ("output", .choice("Вывод звука", ["Автоматически", "Динамик", "Системный маршрут"]))
        ]
        case "lyu_mic_switch": return [
            ("voice", .toggle("Переключать в голосовых", true)),
            ("round", .toggle("Переключать в кружках", true)),
            ("mode", .choice("Реакция на падение уровня", ["Осторожно", "Обычно", "Быстро"], 1)),
            ("level", .numeric("Порог падения громкости, % от пика", 6, 1...30))
        ]
        case "voice_changer": return [("voice_type", .choice("Тембр", ["Оригинал", "Низкий", "Динозавр"], 1))]
        case "voice_changer_rt": return [
            ("enable_voice", .toggle("Обрабатывать голосовые", true)),
            ("enable_round", .toggle("Обрабатывать кружки", true)),
            ("effect", .choice("Обработка голоса", ["Нет", "Робот", "Радио", "8 бит"], 1)),
            ("gate", .numeric("Порог подавления шума", 0, 0...100))
        ]
        case "voice_changer_rust": return [
            ("custom_pitch", .numeric("Высота тона, 5 — исходная", 5, 0...10)),
            ("custom_delay", .numeric("Задержка эха, шаг 30 мс", 3, 0...10)),
            ("custom_feedback", .numeric("Обратная связь, шаг 10 %", 3, 0...8))
        ]
        case "equalizer": return [
            ("bass", .numeric("Низкие частоты, дБ", 3, -12...12)),
            ("mid", .numeric("Средние частоты, дБ", 0, -12...12)),
            ("treble", .numeric("Высокие частоты, дБ", 2, -12...12))
        ]
        case "zwyVolumeNormalizer": return [("target", .numeric("Целевой RMS, %", 15, 5...30))]
        case "floating_rounds": return [("bubble_size_percent", .numeric("Размер кружка, %", 100, 100...200))]
        case "gradient_mini_player": return [
            ("gradient_bg", .toggle("Градиент мини-плеера", true)),
            ("full_player", .toggle("Градиент в плеере", true)),
            ("opacity", .numeric("Непрозрачность, %", 28, 0...60))
        ]
        case "player_skins": return [("theme", .choice("Оформление", ["Зелёный", "Жёлтый", "Оранжевый"]))]
        case "music_player_actions_cactus": return [("step", .numeric("Шаг перемотки, с", 15, 1...90))]
        case "player_clip": return [("dimming", .choice("Затемнение клипа", ["Слабое", "Среднее", "Сильное"], 1))]
        case "voice_chapters": return [("auto_play_on_seek", .toggle("Воспроизводить с метки", true))]
        case "audiovizualizer_plugin": return [
            ("shape_mode", .choice("Форма", ["Столбики", "Закруглённые столбики", "Лазеры", "Заполненная волна", "Волна", "Радиальный", "Парящие круги"])),
            ("radial_mirror", .toggle("Зеркальный круг", false)),
            ("render_direction", .choice("Направление", ["Снизу", "Сверху", "От центра"])),
            ("color_mode", .choice("Цвета", ["Неон", "Лава", "Закат", "Изумруд", "Белый", "Акцент", "Свой градиент", "Обложка"])),
            ("custom_hex", .text("Цвета HEX через запятую", "#00E5FF,#9900FF,#FF007F", 128)),
            ("gradient_orientation", .choice("Градиент", ["Горизонтальный", "Вертикальный", "По громкости"])),
            ("num_bars", .numeric("Число отсчётов", 40, 8...128)),
            ("max_height_dp", .numeric("Высота", 32, 8...48)),
            ("sensitivity", .text("Чувствительность (0,1–5)", "1.1", 6)),
            ("bloom_effect", .toggle("Свечение", true)),
            ("peak_hold", .toggle("Удерживать пики", false))
        ]
        case "fast_crop", "fullscreen_music_player", "femboyaudioscope", "music_editor", "player_resume", "my_wave", "voice_collector", "shareui_dkta", "shareui_dkta_fixed", "send_as_round_video": return []
        case "jpeg_quality": return [("quality", .numeric("Качество JPEG (1–100)", 85, 1...100))]
        case "tabCustom": return [("icon_size", .numeric("Размер иконок (1–88)", 44, 1...88))]
        case "in_chat_sound": return [
            ("enabled", .toggle("Звук в открытом чате", true)),
            ("sound_type", .choice("Сигнал", ["Telegram", "iOS", "Мягкий сигнал", "Щелчок", "Хлопок"])),
            ("volume", .choice("Громкость", (1...10).map { String($0) }, 7))
        ]
        case "plugins_menu": return [("mode", .choice("Действие заголовка", ["Плагины", "Избранное", "Настройки", "Мой профиль"]))]
        case "local_time_shift": return [
            ("enabled", .toggle("Сдвиг времени", true)),
            ("hour_index", .choice("Сдвиг в часах", (-24...24).map { String($0) }, 24))
        ]
        case "animation_speed": return [
            ("enabled", .toggle("Изменять скорость", true)),
            ("speed_i", .choice("Скорость", ["Мгновенно", "2×", "1,75×", "1,5×", "1,25×", "1×", "0,75×", "0,5×"], 5)),
            ("nav", .toggle("Переходы", true)), ("springs", .toggle("Анимации слоёв", true)), ("scroll", .toggle("Прокрутка списков", true))
        ]
        case "custom_snow": return [
            ("always_enable", .toggle("В любое время года", true)),
            ("particle_mode", .choice("Частицы", ["Снежинки", "Сакура", "Матрица", "Дождь", "Листопад"], 1)),
            ("particle_count", .numeric("Количество частиц", 100, 20...300)),
            ("particle_alpha", .numeric("Непрозрачность, %", 100, 10...100)),
            ("particle_speed", .text("Скорость падения (0.2–3)", "1.0", 6)),
            ("rotation_speed", .text("Скорость вращения (0.2–3)", "1.0", 6))
        ]
        case "ram_info_pill": return [
            ("enable_pill", .toggle("Показывать память", true)), ("enable_battery", .toggle("Показывать заряд", false)),
            ("show_type", .choice("Память", ["Занято / всего", "Занято", "Доступно"])),
            ("battery_format", .choice("Заряд", ["Состояние зарядки", "Значок батареи", "Проценты"])),
            ("color_mode", .choice("Цвет", ["Авто", "Белый", "Зелёный", "Красный", "Синий", "Свой"])),
            ("custom_hex_color", .text("Цвет #RRGGBB", "#FFFFFF", 7)), ("update_interval", .numeric("Обновление, сек.", 3, 1...60))
        ]
        case "plugins_command_scanner": return [
            ("trigger_command", .text("Префикс команд", ".", 16)), ("disabled_commands", .text("Скрытые команды через запятую", "", 2048)),
            ("theme_style", .text("Тема (dark, light, system)", "dark", 12))
        ]
        case "quick_settings_menu": return [
            ("menu_location", .choice("Где показывать", ["Чат", "Менеджер", "Везде"], 2)),
            ("show_chat_plugins_shortcut", .toggle("Ярлык менеджера в чате", true)),
            ("chat_menu_action", .choice("При выборе плагина", ["Настройки", "Переключатель в менеджере", "Меню"], 2)),
            ("show_plugins_without_settings", .toggle("Показывать без настроек", false)),
            ("show_disabled_plugins", .toggle("Показывать выключенные", false))
        ]
        case "debug": return [("device_info", "Устройство"), ("app_info", "Приложение"), ("plugins", "Плагины"), ("connection", "Подключение"), ("storage", "Хранилище"), ("memory", "Память"), ("account", "ID аккаунта"), ("battery", "Заряд"), ("display", "Экран"), ("system", "Система")].map { ("show_" + $0.0, .toggle($0.1, true)) }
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

    private lazy var schema: [String: Option] = Dictionary(uniqueKeysWithValues: self.fields)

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
                if ["account_titles", "entries", "keywords_list", "disabled_commands"].contains(key) { descriptor["multiline"] = .bool(true) }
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
