import Foundation

/// The enabled flag lives only in the registration domain, never in persistent preferences.
/// Only the settings dictionary under the service's per-plugin key survives an app restart.
@MainActor final class AyuFeatureAdapter: AyuNativePluginAdapter {
    private var generation = UUID().uuidString
    private var active = false
    private var settingObserver: NSObjectProtocol?
    private var prefix: String { "ayu.plugin.runtime." + self.pluginID }

    override func enable() throws {
        guard !self.active else { return }
        let saved = try self.loadValues()
        var migrated = saved
        // Previous versions routed audio immediately after an explicit selection.
        if self.pluginID == "audio_router", saved["plugin_active_master"] == nil {
            // Persist the new default before the user can edit a route while off.
            migrated["plugin_active_master"] = .bool(saved["input"] != nil || saved["output"] != nil)
        }
        for (key, legacy) in self.runtimeKeys {
            if let old = migrated.removeValue(forKey: legacy), migrated[key] == nil {
                migrated[key] = try self.fromLegacy(old, key: key)
            }
        }
        for preset in self.presets {
            if migrated[preset.source] != nil {
                migrated.removeValue(forKey: preset.native)
            } else if let old = migrated[preset.native] {
                preset.store(old, in: &migrated)
            }
        }
        if self.pluginID == "EasyShortcuts" {
            if migrated["shortcuts"] != nil {
                migrated.removeValue(forKey: "rules")
            } else if let rules = migrated["rules"]?.string {
                Self.storeShortcuts(rules, in: &migrated)
            }
        }
        let rows = try self.settings(saved: migrated)
        if migrated != saved { try self.saveValues(migrated) }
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
        self.generation = UUID().uuidString
        if let observer = self.settingObserver {
            NotificationCenter.default.removeObserver(observer)
            self.settingObserver = nil
        }
        self.publish([])
    }

    private func publish(_ rows: [AyuPluginSetting]) {
        var flags: [String: Any] = [self.prefix: self.active]
        // A delayed dialog action must not cross a disable/enable boundary.
        flags[self.prefix + ".native_generation"] = self.active ? self.generation : ""
        for row in rows {
            guard let key = row.key else { continue }
            let name = self.prefix + "." + key
            switch row.value {
            case let .bool(value):
                flags[name] = value
                // Consumers check the root flag. Keep the adapter editable while the effect is off.
                if case .gate = self.schema[key], !value { flags[self.prefix] = false }
            case let .integer(value): flags[name] = Int(clamping: value)
            case let .string(value):
                if case .numeric = self.schema[key] { flags[name] = Int(value) }
                else { flags[name] = value }
            default: break
            }
            if let legacy = self.runtimeKeys[key] {
                flags[self.prefix + "." + legacy] = self.runtimeValue(row.value, key: key) ?? flags[name]
            }
        }
        // Zero selects Telegram's own capacity calculation, which runs outside the override.
        if self.pluginID == "gifts_studio", rows.contains(where: { $0.key == "cols" && $0.value == .integer(0) }) {
            flags[self.prefix] = false
        }
        if !self.active {
            // Drop any projected settings, including text entered for Profile Number.
            for key in self.schema.keys { flags[self.prefix + "." + key] = "" }
            for key in self.runtimeKeys.values { flags[self.prefix + "." + key] = "" }
        }
        self.defaults.register(defaults: flags)
        NotificationCenter.default.post(name: Notification.Name("AyuPluginRuntimeChanged"), object: self.pluginID)
    }

    private enum Option {
        case gate(String, Bool = true)
        case toggle(String, Bool)
        case choice(String, [String], Int = 0)
        case text(String, String, Int)
        case numeric(String, Int, ClosedRange<Int>)
        case lines
    }

    private var fields: [(String, Option)] {
        switch self.pluginID {
        case "gift_parser": return [
            ("command", .text("Команда", ".gift", 64)),
            ("use_premium_emoji", .toggle("Эмодзи Telegram Premium", true))
        ]
        case "quotify_plus": return [
            ("show_quote_context_menu", .toggle("Создать цитату из меню сообщения", true)),
            ("layout", .choice("Расположение", ["Горизонтальное", "Вертикальное"], 1)),
            ("theme", .choice("Оформление", ["Ночь", "Бумага", "Океан"])),
            ("font", .choice("Шрифт", ["Системный", "Georgia", "Menlo"], 1)),
            ("quote_font_size", .numeric("Размер текста", 40, 28...64)),
            ("fake_name_separator", .text("Разделитель текста и автора", "|", 16))
        ]
        case "whisper_transcribe": return [
            ("locale", .text("Язык распознавания", "ru-RU", 32)),
            ("audioFiles", .toggle("Распознавать аудиофайлы", true))
        ]
        case "translatorplus": return [
            ("enable_in_message_translation", .toggle("Перевод внутри сообщения", true)),
            ("provider", .choice("Сервис перевода", ["Apple (на устройстве, iOS 18+)", "Google Translate (онлайн)", "Яндекс Переводчик (онлайн)"])),
            ("language", .choice("Язык перевода", ["Как в Telegram", "Русский", "Английский", "Украинский", "Немецкий", "Французский", "Испанский", "Итальянский", "Португальский", "Турецкий", "Китайский", "Японский", "Корейский", "Арабский", "Польский"])),
            ("cache", .toggle("Сохранять переводы в памяти", true))
        ]
        case "mnd_global_sf_font": return [("family", .text("Семейство шрифтов iOS, rounded, serif или monospaced", "rounded", 128))]
        case "extera_rpc": return [
            ("title", .text("Название трека", "", 256)),
            ("artist", .text("Исполнитель", "", 256)),
            ("album", .text("Альбом (необязательно)", "", 256))
        ]
        // media compatibility settings
        case "qr_gallery": return [("enabled", .gate("Галерея в сканере QR"))]
        case "voice_relay": return [("enabled", .gate("Отключать прямые P2P-звонки"))]
        case "second_voice": return [("invert_order", .toggle("Показывать общее время первым", false))]
        case "lyrics", "whyfantiq_lyricsplus_plugin": return []
        case "femboyaudioscope": return [
            ("language", .choice("Язык сведений о треке", ["Системный", "English", "Русский", "Українська"])),
            ("include_tags", .toggle("Показывать теги аудиофайла", true)),
            ("estimate_bitrate", .toggle("Оценивать битрейт по размеру файла", true))
        ]
        case "femboys_music_stats": return [("enabled", .gate("Вести статистику прослушиваний"))]
        case "ok_playlists": return [("reset_progress", .gate("Начинать следующий трек с начала"))]
        case "nowfy", "nowMediaRn", "lyrics_genius": return []
        case "edge_tts_voiceover": return [("rate", .text("Темп относительно обычного, от -60% до +40%", "+0%", 5))]
        case "groq_transcriber_dop", "n0transcriber", "voicer": return [("locale", .text("Язык распознавания", "ru-RU", 32))]
        case "music_tab": return [
            ("music_source", .choice("Где искать", ["В чате", "В профиле"])),
            ("chat_source", .choice("Источник", ["Избранное или мой профиль", "По ID"])),
            ("chat_id", .text("ID чата или пользователя", "", 24)),
            ("music_order", .choice("Трек в чате", ["Последний", "Первый"]))
        ]
        case "aj_music_plus", "soundgram", "music_dl", "google_photo_picker": return []
        case "media_folders": return [
            ("folders_enabled_gif", .toggle("Папки GIF", true)),
            ("folders_enabled_sticker", .toggle("Папки стикеров", true)),
            ("folders_enabled_emoji", .toggle("Папки эмодзи", true)),
            ("tab_bg_color", .text("Фон выбранной папки (#RRGGBB)", "", 9)),
            ("tab_text_color", .text("Название выбранной папки (#RRGGBB)", "", 9)),
            ("subtab_bg_color", .text("Фон набора в папке (#RRGGBB)", "", 9)),
            ("subtab_text_color", .text("Название набора (#RRGGBB)", "", 9)),
            ("glass_enabled", .toggle("Стеклянная панель папок", true)),
            ("glass_tabs", .toggle("Стеклянные вкладки", true)),
            ("glass_alpha", .text("Непрозрачность стекла (0.1–1.0)", "0.75", 8)),
            ("hide_trending_gifs", .toggle("Скрывать популярные GIF", false)),
            ("collapse_on_scroll", .toggle("Сворачивать при прокрутке", true))
        ]
        case "ayu_soundpad": return [("volume", .numeric("Громкость наложения, %", 40, 1...100))]
        case "voice_soundpad": return [("plugin_enabled", .gate("Накладывать звук на голосовые")), ("volume_pct", .numeric("Громкость наложения, %", 40, 1...100))]
        case "unlimited_rounds": return [("enabled", .gate("Длинные кружки"))]
        case "voice_video_split": return [("split_media", .toggle("Разделять фото и видео", true)), ("split_voice", .toggle("Разделять голосовые и кружки", true))]
        case "circlet": return [
            ("round_resolution", .choice("Размер кружка", ["240 × 240", "384 × 384", "480 × 480", "640 × 640"], 3)),
            ("round_upload_status", .toggle("Показывать собеседнику загрузку кружка", true)),
            ("bitrate", .choice("Битрейт голосового", ["64 кбит/с", "96 кбит/с", "128 кбит/с", "160 кбит/с"]))
        ]
        case "media_transformer_ecubz": return [
            ("round_blur_enabled", .toggle("Размывать фон при обработке", true)),
            ("round_plane_enabled", .toggle("Анимация самолётика при обработке", true)),
            ("round_text_enabled", .toggle("Подпись Media Transformer при обработке", true)),
            ("voice_waveform_enabled", .toggle("Волна голосового сообщения", true)),
            ("vignette_color_hex", .text("Цвет виньетки #RRGGBB", "#000000", 7)),
            ("vignette_alpha_perc", .numeric("Непрозрачность виньетки, %", 25, 0...100)),
            ("crop_pct_h", .numeric("Кадр по горизонтали, %", 50, 0...100)),
            ("crop_pct_v", .numeric("Кадр по вертикали, %", 50, 0...100)),
            ("debug_mode_enabled", .toggle("Сведения о конвертации перед отправкой", false))
        ]
        case "playlist_to_profile": return []
        case "send_sound_on_message": return [("enabled", .gate("Звук при отправке")), ("tone", .choice("Звук отправки", ["Письмо", "Щелчок", "Сигнал"]))]
        case "ayu_round_effects": return [("filter", .choice("Эффект кружка", ["Моно", "Хром", "Нуар", "Ретро"]))]
        case "AtmosFX": return [("custom_emoji", .text("Эмодзи осадков", "❄️", 16))]
        case "wave": return [("wave_enabled", .gate("Показывать боковую ручку")), ("left", .toggle("Слева", false))]
        case "volume_scroll": return [("step", .numeric("Шаг прокрутки", 220, 40...800))]
        case "player_below": return [("mini_player_dialogs", .gate("Мини-плеер в списке чатов"))]
        case "subtitles_plus": return [
            ("language_ui", .choice("Язык субтитров", ["Автоматически", "Русский", "Английский", "Украинский", "Из файла", "Выключены"])),
            ("scale_ui", .choice("Размер текста", ["80%", "90%", "100%", "110%", "125%", "150%"], 2))
        ]
        case "downloader", "pictostories", "pinterest_pic", "shareui_vanillamusicplayer", "zwyCrossfade", "telegram_jam": return []
        case "pill_stats_fm": return [("enable_pill", .gate("Показывать текущий трек stats.fm в меню чата")), ("username", .text("Публичное имя на stats.fm", "", 64))]
        case "iphone_like_Portret": return [("radius", .numeric("Размытие фона", 18, 2...50))]
        case "ayu_lyrics_sources": return [("enabled", .gate("Использовать источники текста")), ("provider", .choice("Источник текста", ["Авто", "LRCLIB", "LRCMux", "BetterLyrics", "Встроенный"]))]
        case "femboy_lyricsPP_plugin": return [("sync_offset_sec", .text("Смещение караоке, с (−5…5)", "0.8", 12))]
        // End media settings
        // chat compatibility settings
        case "AI_TG_PLUS": return []
        case "animtou": return []
        case "anti_via_bot": return []
        case "ayu_rofls": return []
        case "boykisser_meow": return [("enabled", .gate("Показывать персонажа"))]
        case "cactus_export": return []
        case "centered_header_fork": return [
            ("avatar_size_dp", .numeric("Размер аватара в заголовке (10–40)", 30, 10...40)),
            ("show_unread_badge", .toggle("Счётчик непрочитанных", true))
        ]
        case "channel_autoread": return [("enabled", .gate("Автопрочтение выбранных каналов"))]
        case "chat_colors": return [("enabled", .gate("Оттенки чатов"))]
        case "chat_glide": return [("enabled", .gate("Недавние чаты"))]
        case "chat_storage": return [
            ("storage_kind", .choice("Сохранять файлы", ["В папке чата в приложении", "В «Файлы» с выбором места"]))
        ]
        case "chatemojistickers": return [
            ("default_grid", .toggle("Показывать сеткой", false)),
            ("pack_numbering", .toggle("Нумеровать наборы", true)),
            ("default_sort", .choice("Сортировка", ["По дате", "По частоте", "По наборам"])),
            ("animations", .toggle("Анимация открытия списка", true)),
            ("scan_depth", .numeric("Глубина поиска в сообщениях", 3000, 100...5000))
        ]
        case "doc_viewer": return [("enabled", .gate("Предпросмотр документов"))]
        case "edit_mode": return [("edit_mode_active", .gate("Настраивать кнопки прокрутки в чате", false))]
        case "favstickers": return []
        case "gifs_unlocker": return []
        case "hide_system_notifications": return [
            ("hide_in_channels", .toggle("Где скрывать · Каналы", false)),
            ("hide_in_groups", .toggle("Все группы", false)),
            ("hide_in_admin_groups", .toggle("Группы, где я администратор", false)),
            ("hide_in_private", .toggle("Личные чаты", false)),
            ("hide_in_bots", .toggle("Чаты с ботами", false)),
            ("hide_in_secret", .toggle("Секретные чаты", false)),
            ("hide_in_unknown", .toggle("Чаты неизвестного типа", false)),
            ("hide_join", .toggle("Что скрывать · Вступление участников", false)),
            ("hide_leave", .toggle("Выход и удаление участников", false)),
            ("hide_photo", .toggle("Изменение фото", false)),
            ("hide_title", .toggle("Изменение названия", false)),
            ("hide_pin", .toggle("Закрепление сообщений", false)),
            ("hide_create", .toggle("Создание группы или канала", false)),
            ("hide_history", .toggle("Очистка истории", false)),
            ("hide_topic", .toggle("Создание и изменение тем", false)),
            ("hide_wallpaper", .toggle("Изменение обоев", false)),
            ("hide_ttl", .toggle("Таймер автоудаления", false)),
            ("hide_bot_allowed", .toggle("Боты и веб-приложения", false)),
            ("hide_payments", .toggle("Платежи и возвраты", false)),
            ("hide_misc_service", .toggle("Геолокация, запросы и конференции", false))
        ]
        case "higal": return []
        case "ios_adaptive_header": return [
            ("bubble_enabled", .toggle("Подложка заголовка", true)),
            ("ios_liquid_glass", .toggle("Стеклянный фон", true)),
            ("ios_press", .toggle("Эффект нажатия", true)),
            ("unread_badge", .toggle("Счётчик непрочитанных", true))
        ]
        case "itt": return [("proxy", .choice("Сервис превью", ["kktiktok.com", "tnktok.com", "tiktokfix.com"]))]
        case "latex_plugin": return []
        case "live_wallpaper": return []
        case "local_chat_archive": return []
        case "local_db_analysis": return [
            ("max_msgs", .numeric("Последних сообщений в локальной базе", 5000, 1...20000)),
            ("scan_mode", .choice("Авторы по локальным данным", ["Предположительно удалённые", "Активные", "Все"], 2)),
            ("auto_export", .toggle("Предлагать экспорт полного отчёта после сканирования", false))
        ]
        case "local_pin": return []
        case "melodic_piano_typing": return [("enabled", .gate("Мелодия при наборе"))]
        case "meme_library": return [
            ("lang", .choice("Язык библиотеки", ["Авто", "Русский", "English", "Қазақша", "Беларуская", "Українська"])),
            ("show_in_drawer", .toggle("Показывать библиотеку в меню «Ещё»", true))
        ]
        case "mention_avatars": return [("enabled", .gate("Аватары упоминаний"))]
        case "meow_reply": return [("trigger", .text("Входящее слово", "мяу", 128)),("answer", .text("Ответ", "Мяу!", 500))]
        case "message_cleaner": return []
        case "mikoto_nikki": return []
        case "mini_avatar": return [
            ("size", .numeric("Размер аватара (0–34, 0 — скрыть)", 16, 0...34)),
            ("off_x", .numeric("Смещение по горизонтали", 0, -48...48)),
            ("off_y", .numeric("Смещение по вертикали", 0, -48...48)),
            ("submenu", .toggle("Настройки в меню чата", true))
        ]
        case "mute_ls": return [("enabled", .gate("Скрывать выбранные личные сообщения"))]
        case "mute_person": return [("enabled", .gate("Меню уведомлений собеседника"))]
        case "neural_typing": return [("enabled", .gate("Анимация набора текста"))]
        case "NoColorButton": return []
        case "owed_plugin": return []
        case "photo_bubbles": return [("enabled", .gate("Оформление пузырей с фото"))]
        case "protect_filter": return [("enabled", .gate("Фильтровать сообщения")), ("keywords", .text("Фразы через |", "", 1024))]
        case "scam_base_writer": return []
        case "shadow_ban": return [("enabled", .gate("Скрывать сообщения выбранных авторов"))]
        case "shareui_advcalc": return [("precision", .numeric("Значащие цифры результата (1–12)", 12, 1...12))]
        case "shikimori_search": return [
            ("nickname", .text("Ник на Shikimori", "", 64)),
            ("grid_view", .toggle("Показывать результаты сеткой", false)),
            ("show_my_list", .toggle("Показывать «Мой список» в меню", true)),
            ("cmd_search", .text("Поиск аниме", ".s", 32)),
            ("cmd_manga", .text("Поиск манги", ".m", 32)),
            ("cmd_schedule", .text("Расписание", ".c", 32)),
            ("cmd_random", .text("Случайное аниме", ".r", 32)),
            ("cmd_info", .text("Профиль", ".i", 32))
        ]
        case "BarcodeLang": return [("barcode_on", .gate("Преобразование штрихкодов"))]
        case "smart_sender": return [("enabled", .gate("Отправка после прочтения"))]
        case "split_forwards": return [("size", .numeric("Размер партии", 5, 1...100))]
        case "svg_inline": return [("enabled", .gate("Просмотр SVG"))]
        case "tg-streaks": return []
        case "translatica": return [("lang", .text("Код языка перевода", "ru", 12))]
        case "Unlimited_GIFs": return []
        case "unlinked_stickers": return []
        case "zwyAdminTools": return []
        case "zwyNoForwardLimit": return []
        case "antispam": return [("rapid", .gate("Фильтровать частые сообщения")), ("count", .numeric("Сообщений за 8 с", 5, 3...15))]
        case "meeow_reswaga": return []
        // End chat settings
        // profile compatibility settings
        case "okgram": return [("status", .gate("Зацикливать анимацию статусов в списке чатов"))]
        case "custom_emoji_nick": return [("enabled", .gate("Показывать эмодзи рядом с именем"))]
        case "AdBlock", "delete_gifts", "litegram", "localPremium": return []
        case "pill_labels": return [("enabled", .gate("Обводка подписей профиля"))]
        case "Combined_Custom_Banner": return [("color", .text("Цвет баннера #RRGGBB", "#34578b", 7)), ("opacity", .numeric("Непрозрачность, %", 85, 0...100))]
        case "feel_rich": return [("balance", .numeric("Демо-баланс Stars", 100000, 0...999999999))]
        case "gifts_studio": return [("enabled", .gate("Изменять сетку подарков")), ("cols", .choice("Подарков в строке", ["Авто", "1", "2", "3", "4", "5", "6", "7", "8"], 2))]
        case "more_features": return [("call_confirmation_enabled", .toggle("Подтверждать звонок из профиля", true))]
        case "tab_order": return [("order", .text("Вкладки профиля по порядку", "media files music voice links gifs gifts stories", 256))]
        case "notification_center": return [
            ("show_in_drawer", .gate("Ответы и упоминания в меню чатов")),
            ("confirm_clear", .toggle("Подтверждать очистку списка", true)),
            ("close_after_clear", .toggle("Закрывать список после очистки", false))
        ]
        case "archive_folders": return [
            ("hide_all", .toggle("Скрывать «Все чаты», если есть папки", false)),
            ("hide_sorted", .toggle("Не показывать распределённые чаты в «Все чаты»", false)),
            ("remember", .toggle("Запоминать открытую папку архива", true))
        ]
        case "side_panel": return [
            ("chat_mode", .choice("Чаты быстрого доступа", ["Выбранные", "По категориям"])),
            ("selected_usernames_text", .text("Выбранные чаты из списка по @username или ID", "", 4096)),
            ("show_saved", .toggle("Избранное", true)),
            ("show_pinned", .toggle("Включать закреплённые чаты", true)),
            ("show_users", .toggle("Категория «Личные чаты»", true)),
            ("show_bots", .toggle("Категория «Боты»", true)),
            ("show_groups", .toggle("Категория «Группы»", true)),
            ("show_channels", .toggle("Категория «Каналы»", true)),
            ("count_custom", .numeric("Чатов в списке (5–500)", 50, 5...500))
        ]
        case "shareui_efch": return [
            ("show_device_model", .toggle("Модель устройства", true)),
            ("show_android_version", .toggle("Версия iOS", true)),
            ("show_package_name", .toggle("Идентификатор приложения", true)),
            ("show_app_version", .toggle("Версия приложения", true)),
            ("show_cpu_cores", .toggle("Число ядер процессора", true)),
            ("show_total_ram", .toggle("Объём оперативной памяти", true)),
            ("show_pid", .toggle("Идентификатор процесса", true)),
            ("show_os_uptime", .toggle("Время работы системы", true)),
            ("show_screen_resolution", .toggle("Разрешение экрана", true)),
            ("show_refresh_rate", .toggle("Максимальная частота экрана", true))
        ]
        case "temp_sub": return [("drawer_button", .toggle("Временные подписки в меню чатов", false))]
        case "QPSwipe": return [
            ("show_banner", .toggle("Показывать ход проверки", true)),
            ("confirm_count", .toggle("Указывать число сообщений в подтверждении", true)),
            ("batch_size_idx", .choice("Сообщений в партии", (1...9).map { String($0 * 100) })),
            ("max_attempts", .numeric("Попыток проверки после удаления (3–40)", 5, 3...40))
        ]
        case "bot_sponsor_manager", "etg_max", "mute_account": return []
        case "iconmover": return [("enabled", .gate("Перемещать кнопку создания")), ("position", .numeric("Позиция кнопки создания с нуля", 0, 0...10))]
        case "in_app_notifications": return [("notification_lines", .numeric("Строк текста", 3, 1...6)), ("notification_duration", .numeric("Длительность, с", 6, 1...30)), ("notify_only_private", .toggle("Только личные чаты", false))]
        case "rescue_call": return [("name", .text("Имя для имитации вызова", "Контакт", 64))]
        case "stars_unlock_rub": return [("kopecks", .numeric("Копеек за Star, 0 — без пересчёта", 0, 0...100000))]
        case "shareui_bettersearch": return [("debug_logs", .toggle("Диагностика поиска без текста запроса", false))]
        case "pill_stack_to_header": return [
            ("hide_title", .toggle("Скрывать заголовок, когда виджет помещается", true)),
            ("expanded_only", .toggle("Только при раскрытых историях", true)),
            ("align_right", .toggle("Прижать к правому краю", false)),
            ("offset_dp", .numeric("Отступ слева, пт", 16, 0...512)),
            ("offset_right_dp", .numeric("Отступ справа, пт", 16, 0...512)),
            ("offset_top_dp", .numeric("Сдвиг по вертикали, пт", 1, -8...8))
        ]
        case "sorter_plus", "wp", "zwyBirthdaysPill": return []
        case "QPS": return [("show_disabled_plugins", .toggle("Показывать выключенные плагины", false))]
        case "settings_wallpaper": return [("opacity", .numeric("Непрозрачность фото, %", 12, 1...30))]
        case "GWS": return [("send_as_gif", .gate("Автоматически зацикливать короткие видео со звуком"))]
        case "gift_scheduler": return [("max_late_min", .text("Допустимое опоздание, мин (0–525600)", "360", 16))]
        case "QuickCloseButton": return [("drawer_button_enabled", .gate("Показывать блокировку в меню чатов"))]
        case "IPhonePeek": return [("close_on_release", .toggle("Закрывать просмотр при отпускании", true))]
        case "story_scheduler", "rounder", "spekgram": return []
        // End profile settings
        // ui compatibility settings
        case "expressive_tab": return [("labels", .toggle("Подписи вкладок", false)), ("haptic_feedback", .toggle("Вибрация при выборе", true))]
        case "md3_navbars_everywhere": return []
        case "material_settings_list": return [("reorder_settings_list", .toggle("Поднять основные настройки", true)), ("debloat_tg_prem", .toggle("Скрыть Premium", false)), ("debloat_tg_stars", .toggle("Скрыть звёзды", false)), ("debloat_my_ton", .toggle("Скрыть TON", false)), ("debloat_wallet", .toggle("Скрыть кошелёк", false)), ("debloat_tg_business", .toggle("Скрыть Business", false)), ("debloat_send_gift", .toggle("Скрыть подарки", false)), ("debloat_help_section", .toggle("Скрыть помощь", false))]
        case "md3_loader": return [("enabled", .gate("Изменять индикатор загрузки")), ("wavy", .toggle("Волнистая дуга", true))]
        case "ios_overscroll": return [("stretch_enabled", .gate("Растяжение края")), ("intensity", .numeric("Растяжение края, %", 45, 1...100))]
        case "ios_circle": return [("enabled", .gate("Плавная смена камеры")), ("mix_duration", .numeric("Смена камеры в предпросмотре, мс", 350, 100...900))]
        case "monocolorui": return [("avatars", .gate("Менять цвета аватаров")), ("gradient", .toggle("Градиент аватаров", true))]
        case "fake_motion_blur": return [("enabled", .gate("Размывать при прокрутке")), ("strength", .numeric("Размытие при прокрутке, %", 35, 1...100))]
        case "motion_blur_fx": return [("blur_intensity", .numeric("Шлейф при прокрутке, %", 40, 1...100))]
        case "ui_tweaks": return [("hide_phone_number", .toggle("Скрывать телефон в чужих профилях", true))]
        case "dynamic_backgrounds": return [("enabled", .gate("Динамический фон")), ("city", .text("Город для Open-Meteo (пусто — по времени)", "", 80))]
        case "theme_per_account": return []
        case "fix_endpoint_gooey": return [("offset_x", .numeric("Смещение по горизонтали, пт", 0, -80...80)), ("offset_y", .numeric("Смещение по вертикали, пт", 0, -30...30))]
        case "docky": return [("docky_invert_side", .toggle("Док слева", false))]
        case "shimeji": return [("enabled", .gate("Показывать кота")), ("scale", .numeric("Размер кота, пт", 42, 24...88)), ("bottom_offset", .numeric("Отступ снизу, пт", 90, 0...300)), ("drag_enabled", .toggle("Перетаскивание", true))]
        // End ui settings
        // tools compatibility settings
        case "altushka_clicker_pg": return []
        case "asb": return [("mode_always_send", .toggle("Всегда показывать отправку", true)), ("mode_mod1", .toggle("Без меню удержания", false)), ("mode_no_video", .toggle("Запретить видеосообщения", false)), ("mode_no_audio", .toggle("Запретить голосовые", false))]
        case "ayu_yandex_maps": return [("enabled", .gate("Поиск на карте через .ymap"))]
        case "browser_shortcut": return [("client_name", .text("Имя ярлыка .browser", "Браузер", 60)), ("target_url", .text("Адрес сайта", "", 2048))]
        case "EasyShortcuts": return [("rules", .text("Сокращения через ;", "!time={time};!date={date};!chat={chat}", 4096))]
        case "exitfy": return []
        case "exitFy_v2": return []
        case "extera_clean": return [("inactive_days", .numeric("Дней без сообщений", 90, 1...3650))]
        case "killex": return [("blocked", .text("@имена и ID через запятую", "", 2048))]
        case "ndb": return [("opacity", .numeric("Непрозрачность фона, %", 35, 5...80))]
        case "quantahut": return [
            ("enable_enhanced_plugin_search", .toggle("Расширенный поиск плагинов", true)),
            ("enable_plugin_filter_pills", .toggle("Фильтры списка плагинов", true)),
            ("enable_plugin_settings_search", .toggle("Поиск в настройках плагина", true)),
            ("enable_link_alias_search", .toggle("Поиск по псевдонимам ссылок", true))
        ]
        case "steam": return [("steam_id", .text("SteamID64", "", 17))]
        case "stella": return [("enable", .gate("Показывать персонажа")), ("height_dp", .numeric("Высота персонажа, пт", 128, 80...200))]
        case "lang_maker": return []
        case "spen_support": return []
        // End tools settings
        case "account_hider": return [("hidden_ids", .text("ID скрытых аккаунтов через запятую", "", 4096))]
        case "customcrash": return [("active_theme", .choice("Тема журнала сбоев", ["Терминал", "Ночная", "Бумага"])), ("font_size", .numeric("Размер шрифта", 13, 9...28))]
        case "proxy_sub": return [("url", .text("HTTPS-адрес списка прокси", "", 2048))]
        case "accounts_limit_16", "unlim_accounts", "sessions_manager", "plugin_guard": return []
        case "liquid_glass": return [("enabled", .gate("Эффект стекла")), ("strong_glass", .toggle("Плотное стекло", false)), ("interactive", .toggle("Подсветка при касании", true))]
        case "re_extera_dex", "re_extera_loader": return [("ghost_mode", .toggle("Режим призрака AyuGram", false))]
        case "kangel_plugins_manager": return [("order", .choice("Порядок после закреплённых", ["По имени", "Сначала активные", "Сначала с ошибками", "По автору"])), ("search_author", .toggle("Искать по автору и ID", true))]
        case "glassify": return [("glass_strength", .numeric("Интенсивность стекла, %", 50, 1...100))]
        case "visual_ecstasy": return [("glass_color", .text("Цвет стекла HEX", "B27AD7", 7))]
        case "square_liquid_glass": return [
            ("radius_mode", .choice("Режим", ["Множитель", "Общий радиус", "По углам"])),
            ("radius_multiplier", .numeric("Множитель, %", 50, 0...200)),
            ("fixed_radius", .numeric("Общий радиус", 0, 0...250)),
            ("radius_top_left", .numeric("Верхний левый", 0, 0...250)),
            ("radius_top_right", .numeric("Верхний правый", 0, 0...250)),
            ("radius_bottom_left", .numeric("Нижний левый", 0, 0...250)),
            ("radius_bottom_right", .numeric("Нижний правый", 0, 0...250))
        ]
        case "qmrrchh_plugins_manager": return [
            ("max_plugins_count", .choice("Размер списка .plist", ["5", "10", "15", "20", "30", "40", "50"], 3)),
            ("plist_plugin_id", .toggle("Показывать ID", false)), ("plist_plugin_state", .toggle("Показывать состояние", false))
        ]
        case "send_file_text": return [
            ("file_extension", .text("Расширение файла", "txt", 16)),
            ("file_name_format", .text("Шаблон имени файла", "message-{date}-{time}-{chars}-{lines}", 256)),
            ("file_signature", .text("Подпись к файлу", "", 1024))
        ]
        case "todo_list": return [
            ("lang", .choice("Язык списка задач", ["English", "Русский"], 0)),
            ("emoji_done", .text("Выполнено", "✅", 32)),
            ("emoji_pending", .text("Осталось сделать", "⏳", 32))
        ]
        case "topic_reopen_menu", "draft_shelf", "emoji_downloader", "save_emoji", "extended_message_details", "floating_attach_button", "direct_drop_send", "centered_header", "tbg": return []
        case "animated_new_messages": return [
            ("enabled", .gate("Включить анимации")),
            ("anim_msgs", .gate("Анимировать новые сообщения")),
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
            ("enabled", .gate("Свой список реакций")),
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
        case "formatsend": return [("formatsend_enabled", .gate("Форматировать при отправке")), ("mode", .choice("Формат по умолчанию", ["Без формата", "Спойлер", "Жирный", "Курсив", "Жирный курсив", "Моно", "Зачёркнутый", "Подчёркнутый", "Цитата"]))]
        case "LatRussLang": return [("latin_rus_on", .toggle("Транслитерация при отправке", true))]
        case "TextReplacement": return [
            ("enabled", .gate("Заменять оформление текста")),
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
        case "sticker_hints_ecubz": return [("enabled", .gate("Подсказки стикеров")), ("case_sensitive", .toggle("Учитывать регистр фразы", false))]
        case "msg_stats": return [("show_chat", .gate("Статистика в меню чата")), ("default_range", .choice("Период", ["Сутки", "Неделя", "Месяц", "Последние 5000 сообщений"], 1))]
        case "smart_bookmark": return [("feature_enabled", .gate("Закладки чата")), ("default_category", .text("Категория по умолчанию", "Личное", 64))]
        case "KWFilter": return [
            ("filter_enabled", .gate("Фильтрация по словам")),
            ("keywords_list", .text("Слова или фразы через |", "", 2048)),
            ("case_insensitive", .toggle("Без учёта регистра", true)),
            ("filter_own_messages", .toggle("Скрывать и свои сообщения", false))
        ]
        case "spam_collapse": return [("collapse_messages", .gate("Сворачивать повторяющиеся сообщения")), ("min_count", .numeric("Повторов подряд для сворачивания", 3, 2...20))]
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
        case "auto_sort_chats_ecubz": return [("enabled", .gate("Сортировать чаты")), ("type_order", .text("Порядок категорий через пробел", "unread owner admin private bot group channel secret other", 180))]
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
            ("show_menu_item", .toggle("Скрытые чаты в инструментах списка", true)),
            ("hidden_mode", .toggle("Скрывать выбранные чаты", true)),
            ("hidden_ids", .text("Дополнительные ID, @username или ссылки t.me через запятую", "", 512))
        ]
        case "one_line_chats": return [("enabled", .gate("Чаты в одну строку")), ("hide_time", .toggle("Скрывать время", true)), ("hide_checks", .toggle("Скрывать галочки", true))]
        case "pacman_archive_chance": return [("chance_percent", .numeric("Вероятность анимации в процентах", 67, 0...100))]
        case "participants_channels": return [
            ("limit", .numeric("Максимум профилей за просмотр", 50, 1...200)),
            ("load_from_history", .toggle("Учитывать авторов недавних сообщений", false)),
            ("history_limit", .numeric("Максимум сообщений для поиска авторов", 100, 1...5000))
        ]
        case "search_bar_control": return [("pin_mode", .choice("Строка поиска", ["Закрепить", "Системное поведение"])), ("collapse_stories", .toggle("Сворачивать истории", false))]
        case "search_plus": return [
            ("multi_enabled", .toggle("Мультипоиск в инструментах списка", true)),
            ("multi_separator", .text("Разделитель поисковых запросов", "|", 8)),
            ("type_button_enabled", .toggle("Фильтр медиа в инструментах списка", true))
        ]
        case "similar_nft": return [("enabled", .gate("Показывать похожие подарки")), ("stars_only", .toggle("Только предложения за звёзды", false))]
        case "status_adder": return [("templates", .text("Статусы через |", "Занят|На связи|Сплю", 512)), ("name_format", .text("Шаблон публичного имени", "{status} {name}", 64))]
        case "advanced_search": return [("show_main_search_btn", .gate("Показывать расширенный поиск"))]
        case "local_contact_override": return [("enabled", .gate("Применять локальные имена"))]
        case "x_pins": return [("enabled", .gate("Локальные закрепления"))]
        case "contact_time": return [
            ("contact_time_message_time_v1", .toggle("Время сообщений по часовому поясу контакта", false)),
            ("contact_time_last_seen_time_v1", .toggle("Последний визит по часовому поясу контакта", false))
        ]
        case "channel_inspector": return [
            ("inject_sheet", .toggle("Отчёт в окне приглашения", true)),
            ("b_gallery", .toggle("Просмотр фотографий в отчёте чата", true)),
            ("b_report", .toggle("Кнопка копирования отчёта", true)),
            ("s_type", .toggle("Тип и доступность чата", true)),
            ("s_join", .toggle("Условия вступления", true)),
            ("s_count", .toggle("Количество участников", true)),
            ("s_flags", .toggle("Верификация и предупреждения", true)),
            ("s_price", .toggle("Условия платной подписки", true)),
            ("s_botver", .toggle("Верификация ботом", true)),
            ("s_color", .toggle("Цвет и фоновый эмодзи", true)),
            ("s_idnote", .toggle("ID чата и его доступность", true)),
            ("s_limits", .toggle("Пояснения об ограничениях данных", true)),
            ("s_pdc", .toggle("Дата-центр фотографии", true)),
            ("s_pid", .toggle("ID фотографии", true)),
            ("s_psizes", .toggle("Размеры фотографий", true)),
            ("s_panim", .toggle("Анимация фотографии", true)),
            ("s_link", .toggle("Ссылка на чат или приглашение", true)),
            ("s_users", .toggle("Список доступных участников", true)),
            ("su_ids", .toggle("ID и имена пользователей", true)),
            ("su_flags", .toggle("Метки участников и ботов", true)),
            ("su_dc", .toggle("Дата-центры фотографий участников", false)),
            ("su_photo", .toggle("Фотографии участников и их размеры", true)),
            ("su_extra", .toggle("Признак эмодзи-статуса", true)),
            ("s_usersummary", .toggle("Сводка по доступным участникам", true)),
            ("c_admins", .toggle("Число администраторов", true))
        ]
        case "custom_support", "gift_search", "hide_empty_stories", "profile_info", "profile_photo_remover", "save_selected_files", "user_info_saver": return []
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
            ("plugin_active_master", .gate("Применять маршруты звука", false)),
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
            ("enabled", .gate("Обрабатывать голос")),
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
        case "fullscreen_music_player": return [("enable_audioplayer", .gate("Полноэкранный плеер"))]
        case "music_editor": return [("player_button", .gate("Редактор трека в плеере"))]
        case "mini_app_float": return [("enabled", .gate("Плавающий режим мини-приложений"))]
        case "miniapp_devtools": return [("enabled", .gate("Инструменты разработчика мини-приложений"))]
        case "hook_inspector": return [("inspector_enabled", .gate("Инспектор иерархии интерфейса"))]
        case "player_resume": return [("minimize_on_close", .gate("Сворачивать плеер при закрытии"))]
        case "fast_crop", "my_wave", "voice_collector", "shareui_dkta", "shareui_dkta_fixed", "send_as_round_video": return []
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

    #if targetEnvironment(simulator)
    func probeRange(for key: String) -> ClosedRange<Int>? {
        if case let .numeric(_, _, range) = self.schema[key] { return range }
        return nil
    }
    #endif

    // A source selector can be narrower than an iOS editor (e.g. custom locales).
    // Keep exactly one representation. Never round a custom value to a nearby preset.
    private struct Preset {
        let source: String
        let native: String
        let values: [AyuBridgeValue?]

        func store(_ value: AyuBridgeValue, in saved: inout [String: AyuBridgeValue]) {
            if let index = self.values.firstIndex(of: value) {
                saved[self.source] = .integer(Int64(index))
                saved.removeValue(forKey: self.native)
            } else {
                saved[self.native] = value
                saved.removeValue(forKey: self.source)
            }
        }

        func read(_ value: AyuBridgeValue) throws -> AyuBridgeValue {
            guard case let .integer(index) = value, index >= 0, index < Int64(self.values.count),
                  let selected = self.values[Int(index)] else { throw AyuPluginService.Failure.operation("INVALID_SETTING") }
            return selected
        }
    }

    private lazy var presets: [Preset] = {
        switch self.pluginID {
        case "volume_scroll":
            return [Preset(source: "scroll_amount", native: "step", values: [.string("120"), .string("260"), .string("500")])]
        case "ayu_lyrics_sources":
            return [Preset(source: "pref_source", native: "provider", values: [.integer(0), .integer(2), .integer(1), nil, nil, .integer(3)])]
        case "voice_changer_rt":
            return [Preset(source: "effect_index", native: "effect", values: [.integer(0), nil, nil, nil, nil, nil, .integer(1)])]
        case "animated_new_messages":
            // The native translation starts at negative X. Source index 8 slides from the left.
            return [Preset(source: "anim_style", native: "effect", values: Array(repeating: nil, count: 8) + [.integer(1)]),
                    Preset(source: "anim_speed", native: "duration_ms", values: [.string("560"), .string("280"), .string("187"), .string("140")])]
        case "itt":
            // The third source host is unavailable in the iOS URL rewriter.
            return [Preset(source: "host", native: "proxy", values: [.integer(0), .integer(1), nil, .integer(2)])]
        case "groq_transcriber_dop":
            return [Preset(source: "language_idx", native: "locale", values: [.string("ru-RU"), nil, .string("en-US"), .string("de-DE"), .string("fr-FR"), .string("es-ES"), .string("pl-PL")])]
        case "n0transcriber":
            return [Preset(source: "language", native: "locale", values: [.string("uk-UA"), .string("en-US"), .string("ru-RU"), .string("pl-PL"), .string("de-DE"), .string("fr-FR"), .string("es-ES"), nil])]
        case "image_fx_fork":
            return [Preset(source: "default_intensity", native: "intensity", values: [.string("25"), .string("50"), .string("75"), .string("100")])]
        case "ayu_soundpad":
            return [Preset(source: "volume_mvp", native: "volume", values: [nil, .string("25"), .string("50"), .string("75"), .string("100")])]
        case "gradient_mini_player":
            return [Preset(source: "transparency", native: "opacity", values: [.string("25"), .string("40"), .string("55"), nil, nil])]
        case "attach_gallery_grid":
            return [Preset(source: "grid_columns_portrait", native: "columns", values: [.string("2"), .string("3"), .string("4"), .string("5")]),
                    Preset(source: "grid_columns_landscape", native: "columns_landscape", values: [.string("3"), .string("4"), .string("5")])]
        default: return []
        }
    }()

    // The native editor represents literal rules only. Preserve noncanonical formatting
    // in its original field and never turn a regex or a compound replacement into text.
    private static func storeShortcuts(_ text: String, in saved: inout [String: AyuBridgeValue]) {
        let rules: [AyuBridgeValue] = text.split(separator: ";").compactMap { line in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return .object(["pattern": .string(String(parts[0])), "replacement": .string(String(parts[1])), "is_regex": .bool(false)])
        }
        if (try? self.shortcutText(.array(rules))) == text {
            saved["shortcuts"] = .array(rules)
            saved.removeValue(forKey: "rules")
        } else {
            saved["rules"] = .string(text)
            saved.removeValue(forKey: "shortcuts")
        }
    }

    private static func shortcutText(_ value: AyuBridgeValue) throws -> String {
        guard case let .array(rules) = value else { throw AyuPluginService.Failure.operation("INVALID_SETTING") }
        var patterns = Set<String>()
        return try rules.map { rule in
            guard case let .object(fields) = rule, fields.count == 3, fields["is_regex"] == .bool(false),
                  let pattern = fields["pattern"]?.string, let replacement = fields["replacement"]?.string,
                  !pattern.contains("="), patterns.insert(pattern).inserted,
                  [pattern, replacement].allSatisfy({ !$0.isEmpty && !$0.contains(";") && !$0.contains(where: \.isNewline) && $0 == $0.trimmingCharacters(in: .whitespaces) }) else {
                throw AyuPluginService.Failure.operation("INVALID_SETTING")
            }
            return pattern + "=" + replacement
        }.joined(separator: ";")
    }

    // Source keys own persistence. Existing native consumers use the previous iOS names.
    private var runtimeKeys: [String: String] {
        switch self.pluginID {
        case "AtmosFX": return ["custom_emoji": "emoji"]
        case "browser_shortcut": return ["client_name": "name", "target_url": "url"]
        case "edge_tts_voiceover": return ["rate": "speed"]
        case "extera_clean": return ["inactive_days": "days"]
        case "femboy_lyricsPP_plugin": return ["sync_offset_sec": "offset"]
        case "gifts_studio": return ["cols": "columns"]
        case "stella": return ["height_dp": "size"]
        case "voice_soundpad": return ["volume_pct": "volume"]
        default: return [:]
        }
    }

    private func fromLegacy(_ value: AyuBridgeValue, key: String) throws -> AyuBridgeValue {
        if let stored = self.integerPreference(value, key: key) { return stored }
        if self.pluginID == "femboy_lyricsPP_plugin", key == "sync_offset_sec" {
            guard let ms = value.integer ?? value.string.flatMap(Int64.init), (-5000...5000).contains(ms) else {
                throw AyuPluginService.Failure.operation("INVALID_SETTING")
            }
            return .string(String(Double(ms) / 1000))
        }
        if self.pluginID == "gifts_studio", let count = value.string.flatMap(Int64.init), (1...6).contains(count) {
            return .integer(count)
        }
        guard self.pluginID == "edge_tts_voiceover", key == "rate" else { return value }
        guard let speed = value.string.flatMap(Int.init), (20...70).contains(speed) else {
            throw AyuPluginService.Failure.operation("INVALID_SETTING")
        }
        return .string(Self.rateText((speed - 50) * 2))
    }

    // The editor accepts text, but these source preferences are integers.
    private func integerPreference(_ value: AyuBridgeValue, key: String) -> AyuBridgeValue? {
        switch (self.pluginID, key) {
        case ("extera_clean", "inactive_days"), ("voice_soundpad", "volume_pct"), ("side_panel", "count_custom"):
            return value.string.flatMap(Int64.init).map(AyuBridgeValue.integer)
        default: return nil
        }
    }

    private static func rateText(_ percent: Int) -> String {
        return (percent >= 0 ? "+" : "") + String(percent) + "%"
    }

    private func runtimeValue(_ value: AyuBridgeValue, key: String) -> Any? {
        if self.pluginID == "femboy_lyricsPP_plugin", key == "sync_offset_sec", let seconds = value.string.flatMap(Double.init) {
            return Int((seconds * 1000).rounded())
        }
        if self.pluginID == "edge_tts_voiceover", key == "rate", let text = value.string, let percent = Int(text.dropLast()) {
            // AVSpeechUtterance uses 0.50 as the normal rate, in hundredths on this path.
            return (100 + percent) / 2
        }
        return nil
    }

    private func normalize(_ value: AyuBridgeValue, option: Option) throws -> AyuBridgeValue {
        switch (option, value) {
        case (.toggle, .bool), (.gate, .bool): return value
        case let (.choice(_, items, _), .integer(index)) where index >= 0 && index < Int64(items.count): return value
        case let (.text(_, _, limit), .string(text)) where text.count <= limit:
            if self.pluginID == "gift_scheduler" {
                let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
                guard let minutes = Double(normalized), minutes.isFinite, (0...525600).contains(minutes) else {
                    throw AyuPluginService.Failure.operation("INVALID_SETTING")
                }
                return .string(normalized)
            }
            if self.pluginID == "femboy_lyricsPP_plugin" {
                guard let seconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")),
                      seconds.isFinite, (-5...5).contains(seconds) else { throw AyuPluginService.Failure.operation("INVALID_SETTING") }
                return .string(String((seconds * 1000).rounded() / 1000))
            }
            if self.pluginID == "edge_tts_voiceover" {
                guard text.hasSuffix("%"), let number = Int(text.dropLast()), (-60...40).contains(number) else {
                    throw AyuPluginService.Failure.operation("INVALID_SETTING")
                }
                return .string(Self.rateText(number))
            }
            return value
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
        return try self.settings(saved: self.loadValues())
    }

    private func settings(saved: [String: AyuBridgeValue]) throws -> [AyuPluginSetting] {
        var values = saved
        if self.pluginID == "EasyShortcuts", let shortcuts = saved["shortcuts"] {
            values["rules"] = .string(try Self.shortcutText(shortcuts))
        }
        for preset in self.presets {
            if let selected = saved[preset.source] { values[preset.native] = try preset.read(selected) }
        }
        return try self.fields.map { key, option in
            var descriptor: [String: AyuBridgeValue] = ["key": .string(key), "native_generation": .string(self.generation)]
            let type: String, label: String, fallback: AyuBridgeValue
            switch option {
            case let .gate(title, initial): (type, label, fallback) = ("Switch", title, .bool(initial))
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
            let stored = values[key] ?? fallback
            let input: AyuBridgeValue
            if case .numeric = option, case let .integer(number) = stored,
               self.runtimeKeys[key] != nil || (self.pluginID == "side_panel" && key == "count_custom") {
                input = .string(String(number))
            } else {
                input = stored
            }
            return AyuPluginSetting(descriptor: .object(descriptor), value: try self.normalize(input, option: option))
        }
    }

    override func set(_ row: AyuPluginSetting, value: AyuBridgeValue) throws {
        guard self.active, row.descriptor["native_generation"].string == self.generation,
              let key = row.key, let option = self.schema[key] else { throw AyuPluginService.Failure.operation("STALE_SETTING") }
        var rows = try self.settings()
        guard let index = rows.firstIndex(where: { $0.key == key && $0.type == row.type }) else { throw AyuPluginService.Failure.operation("INVALID_SETTING") }
        rows[index].value = try self.normalize(value, option: option)
        if self.pluginID == "EasyShortcuts", let text = rows[index].value.string {
            var saved = try self.loadValues()
            Self.storeShortcuts(text, in: &saved)
            try self.saveValues(saved)
        } else if let preset = self.presets.first(where: { $0.native == key }) {
            var saved = try self.loadValues()
            preset.store(rows[index].value, in: &saved)
            try self.saveValues(saved)
        } else {
            try self.setValue(self.integerPreference(rows[index].value, key: key) ?? rows[index].value, for: key)
        }
        self.publish(rows)
    }
}
