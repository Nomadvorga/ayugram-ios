import UIKit
import TelegramCore
import SwiftSignalKit
import AccountContext
import Display
import Postbox
import ChatPresentationInterfaceState
import LocalizedPeerData

enum AyuDialogTools {
    static func giftExpired(due: Int, now: Int, minutes: Double) -> Bool {
        Double(now) - Double(due) > minutes * 60
    }

    private static func currentRun(_ id: String) -> () -> Bool {
        let generation = Tools.text(id, "native_generation")
        return { !generation.isEmpty && Tools.enabled(id) && Tools.text(id, "native_generation") == generation }
    }

    static func checkGift(_ host: ChatListControllerImpl, now: Int, manage: Bool = false) {
        let context = host.context
        let active = currentRun("gift_scheduler")
        guard active(), !context.isFrozen else { return }
        let account = context.account.peerId
        let key = Tools.key("gift_scheduler", account, account)
        guard let job = UserDefaults.standard.dictionary(forKey: key), let due = job["due"] as? Int,
              let peer = job["peer"] as? Int64, let gift = job["gift"] as? Int64, let price = job["price"] as? Int64,
              let token = job["token"] as? String, let name = job["name"] as? String else {
            if manage { Tools.message(host, "Нет задач", "Выберите подарок в профиле получателя и нажмите отправку для выбора времени.", copy: false) }
            return
        }
        if due > now && !manage { return }
        func expired(_ time: Int) -> Bool {
            guard let minutes = Double(Tools.text("gift_scheduler", "max_late_min")), minutes.isFinite,
                  (0...525600).contains(minutes) else { return true }
            return giftExpired(due: due, now: time, minutes: minutes)
        }
        func current() -> Bool {
            active() && !context.isFrozen && UserDefaults.standard.dictionary(forKey: key)?["token"] as? String == token
        }
        let missed = expired(now)
        if missed && !manage { return }
        let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(due)), dateStyle: .short, timeStyle: .short)
        let alert = UIAlertController(title: "\(name) · \(price) ⭐", message: (missed ? "Срок отправки истёк\n" : "") + "\(date) · #\(gift)", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отменить задачу", style: .destructive) { _ in
            if current() { UserDefaults.standard.removeObject(forKey: key) }
        })
        alert.addAction(UIAlertAction(title: "Позже", style: .cancel))
        if due <= now && !missed {
            alert.addAction(UIAlertAction(title: "Оплатить и отправить", style: .default) { [weak host] _ in
                let time = Int(Date().timeIntervalSince1970)
                guard current(), host?.context === context, due <= time, !expired(time) else { return }
                let source = BotPaymentInvoiceSource.starGift(hideName: job["hide"] as? Bool ?? false, includeUpgrade: false, peerId: EnginePeer.Id(peer), giftId: gift, text: nil, entities: nil)
                func failure() { if let host { Tools.message(host, "Подарок", "Оплата не подтверждена. Проверьте цену, баланс и историю операций.", copy: false) } }
                let _ = (context.engine.payments.fetchBotPaymentForm(source: source, themeParams: nil) |> deliverOnMainQueue).startStandalone(next: { form in
                    guard host?.context === context, host?.viewIfLoaded?.window != nil, current(), UIApplication.shared.applicationState == .active else { return }
                    let paymentTime = Int(Date().timeIntervalSince1970)
                    guard due <= paymentTime, !expired(paymentTime), form.invoice.currency == "XTR",
                          form.invoice.prices.count == 1, form.invoice.prices.first?.amount == price else { failure(); return }
                    UserDefaults.standard.removeObject(forKey: key)
                    let _ = (context.engine.payments.sendStarsPaymentForm(formId: form.id, source: source) |> deliverOnMainQueue).startStandalone(next: { result in
                        if case .done = result { if let host { Tools.message(host, "Подарок отправлен", name, copy: false) } } else { failure() }
                    }, error: { _ in failure() })
                }, error: { _ in failure() })
            })
        }
        host.present(alert, animated: true)
    }
    static func expireSubscriptions(_ host: ChatListControllerImpl) {
        let active = currentRun("temp_sub")
        guard active(), UIApplication.shared.applicationState == .active else { return }
        let context = host.context
        let account = context.account.peerId
        let prefix = "ayu.plugin.runtime.temp_sub.local.\(account.toInt64())."
        let now = Int(Date().timeIntervalSince1970)
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix(prefix) {
            guard let text = value as? String, let due = Int(text), due <= now, let raw = Int64(key.dropFirst(prefix.count)) else { continue }
            let id = EnginePeer.Id(raw)
            guard id.namespace == Namespaces.Peer.CloudChannel else { continue }
            let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id)) |> deliverOnMainQueue).startStandalone(next: { peer in
                guard active(), !context.isFrozen, UIApplication.shared.applicationState == .active, Tools.value("temp_sub", account, id) == text,
                      case let .channel(channel)? = peer, case .broadcast = channel.info else { return }
                Tools.save(nil, "temp_sub", account, id)
                guard channel.participationStatus == .member, !channel.flags.contains(.isCreator), channel.adminRights == nil else { return }
                let _ = context.engine.peers.removePeerChat(peerId: id, reportChatSpam: false, deleteGloballyIfPossible: false).startStandalone()
            })
        }
    }
    typealias Tools = AyuProfileTools
    private static func menuEnabled(_ id: String) -> Bool {
        guard Tools.enabled(id) else { return false }
        switch id {
        case "hidethechat": return Tools.flag(id, "show_menu_item")
        case "temp_sub": return Tools.flag(id, "drawer_button", false)
        default: return true
        }
    }

    static func systemReport(_ fields: [(String, String)], show: (String) -> Bool) -> String {
        fields.compactMap { key, value in show(key) && !value.isEmpty ? value : nil }.joined(separator: "\n")
    }

    static func pluginList(_ host: ChatListControllerImpl, mode: String) {
        guard Tools.enabled(mode), !host.context.isFrozen, host.viewIfLoaded?.window != nil else { return }
        NotificationCenter.default.post(name: Notification.Name("AyuProfilePluginList"), object: host, userInfo: ["mode": mode, "account": host.context.account.peerId.toInt64()])
    }

    static func wallpaperURL(account: Int64) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ayu-list-\(account).jpg")
    }

    private static func configureButton(_ host: ChatListControllerImpl) {
        let account = host.context.account.peerId
        let current = Tools.value("custom_fab", account, account)
        let menu = UIAlertController(title: "Плавающая кнопка", message: "Касание выполняет действие кнопки создания сообщения. Выберите действие при удержании.", preferredStyle: .alert)
        var choices = [("off", "Скрыть плавающую кнопку"), ("compose", "Новое сообщение"), ("search", "Поиск"), ("chat", "Чат из настроек FAB"), ("tools", "Инструменты списка")]
        if Tools.enabled("QPS") { choices.append(("QPS", "Быстрое меню плагинов")) }
        for (key, title) in choices {
            menu.addAction(UIAlertAction(title: ((current ?? "off") == key ? "✓ " : "") + title, style: .default) { [weak host] _ in
                guard let host, !host.context.isFrozen, Tools.enabled("custom_fab"), host.context.account.peerId == account else { return }
                Tools.save(key == "off" ? nil : key, "custom_fab", account, account)
            })
        }
        menu.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        host.present(menu, animated: true)
    }
    static var available: Bool {
        if ["wp", "story_scheduler", "gift_scheduler", "QuickCloseButton"].contains(where: Tools.enabled) { return true }
        if ["notification_center", "mute_account", "archive_folders", "side_panel", "shareui_efch", "rescue_call", "QPS", "shareui_bettersearch", "sorter_plus", "settings_wallpaper"].contains(where: Tools.enabled) { return true }
        return ["custom_fab", "custom_support", "advanced_search", "search_plus", "all_chats_loader", "gift_search", "folder_control", "hidethechat", "x_pins", "temp_sub"].contains(where: menuEnabled)
    }

    static func show(_ host: ChatListControllerImpl, load: @escaping () -> Void, compose: @escaping () -> Void) {
        let menu = UIAlertController(title: "Инструменты списка", message: nil, preferredStyle: .actionSheet)
        func add(_ id: String, _ title: String, _ action: @escaping () -> Void) {
            if menuEnabled(id) {
                let active = currentRun(id)
                menu.addAction(UIAlertAction(title: title, style: .default) { [weak host] _ in
                    guard let host, !host.context.isFrozen, host.viewIfLoaded?.window != nil, active(), menuEnabled(id) else { return }
                    action()
                })
            }
        }
        add("custom_fab", "Новое сообщение", compose)
        add("custom_fab", "Настроить плавающую кнопку") { configureButton(host) }
        add("QuickCloseButton", "Заблокировать приложение") { [host] in
            let shared = host.context.sharedContext
            let active = currentRun("QuickCloseButton")
            let _ = (shared.accountManager.accessChallengeData() |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak callbackHost = host] view in
                guard let host = callbackHost, !host.context.isFrozen, active() else { return }
                if view.data.isLockable {
                    shared.appLockContext.lock()
                } else {
                    Tools.message(host, "Блокировка", "Сначала задайте код-пароль в настройках конфиденциальности Telegram.", copy: false)
                }
            })
        }
        for (id, title) in [("QPS", "Быстрое меню плагинов"), ("shareui_bettersearch", "Поиск по плагинам"), ("sorter_plus", "Папки плагинов")] {
            add(id, title) { pluginList(host, mode: id) }
        }
        add("settings_wallpaper", "Обои списка чатов") { host.ayuChooseWallpaper() }
        if Tools.enabled("settings_wallpaper") {
            let url = wallpaperURL(account: host.context.account.peerId.toInt64())
            if FileManager.default.fileExists(atPath: url.path) {
                add("settings_wallpaper", "Удалить обои списка чатов") { [weak weakHost = host] in
                    guard let host = weakHost else { return }
                    let alert = UIAlertController(title: "Удалить обои этого аккаунта?", message: nil, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                    alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak weakHost] _ in
                        guard let host = weakHost, !host.context.isFrozen, Tools.enabled("settings_wallpaper"), wallpaperURL(account: host.context.account.peerId.toInt64()) == url else { return }
                        do {
                            try FileManager.default.removeItem(at: url)
                            Tools.changed("settings_wallpaper")
                        } catch { Tools.message(host, "Обои", error.localizedDescription, copy: false) }
                    })
                    host.present(alert, animated: true)
                }
            }
        }
        add("story_scheduler", "История по расписанию") { host.ayuPlanStory() }
        add("gift_scheduler", "Отложенный подарок") { checkGift(host, now: Int(Date().timeIntervalSince1970), manage: true) }
        add("wp", "Настройки прокси") { host.push(host.context.sharedContext.makeProxySettingsController(context: host.context)) }
        add("wp", "Добавить WebProxy по ссылке") { [host] in
            Tools.input(host, title: "WebProxy", hint: "tg://webproxy?…") { [weak host] link in
                guard let host, Tools.enabled("wp"), !host.context.isFrozen, host.viewIfLoaded?.window != nil else { return }
                guard let server = parseWebProxySettingsLink(link.trimmingCharacters(in: .whitespacesAndNewlines)) else { Tools.message(host, "WebProxy", "Неверная ссылка", copy: false); return }
                let alert = UIAlertController(title: "Добавить прокси?", message: server.webProxyAddress ?? server.host, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                alert.addAction(UIAlertAction(title: "Добавить", style: .default) { [weak host] _ in
                    guard let host, Tools.enabled("wp"), !host.context.isFrozen, host.viewIfLoaded?.window != nil else { return }
                    let _ = (host.context.sharedContext.accountManager.transaction { transaction -> Bool in
                        updateProxySettingsInteractively(transaction: transaction) { settings in
                            var settings = settings
                            if !settings.servers.contains(server) { settings.servers.append(server) }
                            return settings
                        }
                    } |> deliverOnMainQueue).startStandalone(next: { [weak callbackHost = host] _ in
                        if let host = callbackHost, Tools.enabled("wp"), !host.context.isFrozen, host.viewIfLoaded?.window != nil { host.push(host.context.sharedContext.makeProxySettingsController(context: host.context)) }
                    })
                })
                host.present(alert, animated: true)
            }
        }
        add("rescue_call", "Имитация звонка по таймеру") { [host] in
            Tools.input(host, title: "Через сколько секунд показать вызов?", hint: "1…3600", initial: "15") { [weak callbackHost = host] text in
                guard let host = callbackHost, let delay = Int(text), (1...3600).contains(delay) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak delayedHost = host] in
                    guard let host = delayedHost, Tools.enabled("rescue_call"), host.viewIfLoaded?.window != nil, host.presentedViewController == nil, UIApplication.shared.applicationState == .active else { return }
                    let call = UIAlertController(title: Tools.text("rescue_call", "name", "Контакт"), message: "Входящий вызов", preferredStyle: .alert)
                    call.addAction(UIAlertAction(title: "Отклонить", style: .destructive))
                    call.addAction(UIAlertAction(title: "Принять", style: .default) { [weak actionHost = host] _ in
                        guard let host = actionHost else { return }
                        let active = UIAlertController(title: Tools.text("rescue_call", "name"), message: "Разговор", preferredStyle: .alert)
                        active.addAction(UIAlertAction(title: "Завершить", style: .destructive))
                        host.present(active, animated: true)
                    })
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    host.present(call, animated: true)
                }
            }
        }
        let account = host.context.account.peerId
        let muted = Tools.value("mute_account", account, account) != nil
        add("mute_account", muted ? "Включить уведомления аккаунта в приложении" : "Отключить уведомления аккаунта в приложении") {
            Tools.save(muted ? nil : "1", "mute_account", account, account)
        }
        add("notification_center", "Ответы и упоминания") { mentions(host) }
        add("archive_folders", "Папки архива") { panel(host, archive: true) }
        add("side_panel", "Быстрый доступ к чатам") { panel(host, archive: false) }
        add("shareui_efch", "Сведения о системе") {
            let device = UIDevice.current
            let process = ProcessInfo.processInfo
            let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let memory = ByteCountFormatter.string(fromByteCount: Int64(process.physicalMemory), countStyle: .memory)
            let screen = host.view.window?.screen ?? UIScreen.main
            let size = screen.nativeBounds.size
            let report = systemReport([
                ("show_device_model", device.model), ("show_android_version", "\(device.systemName) \(device.systemVersion)"),
                ("show_package_name", Bundle.main.bundleIdentifier ?? ""), ("show_app_version", app),
                ("show_cpu_cores", "CPU × \(process.activeProcessorCount)"), ("show_total_ram", "RAM \(memory)"),
                ("show_pid", "PID \(process.processIdentifier)"), ("show_os_uptime", "Время работы: \(Int(process.systemUptime / 60)) мин"),
                ("show_screen_resolution", "\(Int(size.width)) × \(Int(size.height))"), ("show_refresh_rate", "До \(screen.maximumFramesPerSecond) Гц")
            ], show: { Tools.flag("shareui_efch", $0) })
            Tools.message(host, "Сведения о системе", report.isEmpty ? "Выберите поля в настройках плагина." : report, copy: !report.isEmpty)
        }
        add("all_chats_loader", "Загрузить больше диалогов", load)
        add("advanced_search", "Расширенный поиск") { search(host, multiple: false) }
        add("search_plus", Tools.flag("search_plus", "multi_enabled") ? "Мультипоиск" : "Поиск сообщений") { search(host, multiple: true) }
        add("search_plus", "Найти по ID, телефону или @username") {
            Tools.input(host, title: "Поиск собеседника", hint: "+7…, ID или @username") { resolve(host, query: $0, plugin: "search_plus") }
        }
        add("gift_search", "Поиск подарков") { AyuGiftBrowser.catalog(context: host.context, controller: host) }
        add("folder_control", "Показать или скрыть папки") { folders(host) }
        for (id, title) in [("hidethechat", "Скрытые чаты"), ("x_pins", "Локальные закрепления"), ("temp_sub", "Временные подписки")] {
            add(id, title) { managedPeers(host, id: id, title: title) }
        }
        add("custom_support", "Помощь Telegram") { support(host) }
        menu.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        menu.popoverPresentationController?.sourceView = host.view
        menu.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.maxX - 32, y: host.view.safeAreaInsets.top, width: 1, height: 1)
        host.present(menu, animated: true)
    }

    static func editArchiveFolder(_ host: ChatListControllerImpl, presenter: UIViewController, peerId: EnginePeer.Id, completion: @escaping () -> Void = {}) {
        let account = host.context.account.peerId
        let active = currentRun("archive_folders")
        guard !host.context.isFrozen, presenter.viewIfLoaded?.window != nil, active() else { return }
        Tools.input(presenter, title: "Папка в архиве", hint: "Пусто для сброса", initial: Tools.value("archive_folders", account, peerId) ?? "") { [weak host] value in
            guard let host, !host.context.isFrozen, host.context.account.peerId == account, active() else { return }
            Tools.save(archiveTitle(value), "archive_folders", account, peerId)
            completion()
        }
    }

    struct PanelFilter {
        let selected: Set<String>?
        let categories: Set<String>
        let saved: Bool
        let pinned: Bool
        let limit: Int

        func accepts(category: String, id: Int64, name: String?, isPinned: Bool) -> Bool {
            if category == "saved" { return self.saved }
            if isPinned && !self.pinned { return false }
            guard let selected else { return self.categories.contains(category) }
            return selected.contains(String(id)) || selected.contains(name?.lowercased() ?? "")
        }

        static func current() -> PanelFilter {
            let selected = Tools.integer("side_panel", "chat_mode") == 0 ? ayuDialogNames(Tools.text("side_panel", "selected_usernames_text")) : nil
            let categories = ["users", "bots", "groups", "channels"].filter { Tools.flag("side_panel", "show_" + $0) }
            return PanelFilter(selected: selected, categories: Set(categories), saved: Tools.flag("side_panel", "show_saved"),
                               pinned: Tools.flag("side_panel", "show_pinned"), limit: min(500, max(5, Tools.integer("side_panel", "count_custom", 50))))
        }
    }

    static func panel(_ host: ChatListControllerImpl, archive: Bool) {
        let active = currentRun(archive ? "archive_folders" : "side_panel")
        guard !host.context.isFrozen, active() else { return }
        let list = AyuProfileList(archive ? "Папки архива" : "Чаты")
        let account = host.context.account.peerId
        list.show(host)
        list.request.set((host.context.account.postbox.transaction { transaction -> ([EnginePeer], Set<PinnedItemId>) in
            var peers = transaction.getChatListPeers(groupId: archive ? Namespaces.PeerGroup.archive : .root, filterPredicate: nil, additionalFilter: nil).map(EnginePeer.init)
            if !archive, let me = transaction.getPeer(account) {
                peers.removeAll { $0.id == account }
                peers.insert(EnginePeer(me), at: 0)
            }
            return (peers, archive ? [] : Set(transaction.getPinnedItemIds(groupId: .root)))
        } |> deliverOnMainQueue).start(next: { [weak host, weak list] peers, pins in
            guard let host, let list, host.context.account.peerId == account, !host.context.isFrozen, active() else { return }
            let hidden = ayuHiddenDialogNames()
            let filter = archive ? nil : PanelFilter.current()
            var rows: [AyuProfileList.Row] = []
            for peer in peers {
                if let filter {
                    if rows.count >= filter.limit { break }
                    let category: String
                    switch peer {
                    case let .user(user): category = peer.id == account ? "saved" : (user.botInfo == nil ? "users" : "bots")
                    case let .channel(channel):
                        if case .broadcast = channel.info { category = "channels" } else { category = "groups" }
                    case .legacyGroup, .community: category = "groups"
                    case .secretChat: category = "users"
                    }
                    let raw = peer.id.id._internalGetInt64Value()
                    let id = category == "groups" || category == "channels" ? -raw : raw
                    guard filter.accepts(category: category, id: id, name: peer.addressName, isPinned: pins.contains(.peer(peer.id))) else { continue }
                }
                if panelHidden(id: peer.id.id._internalGetInt64Value(), name: peer.addressName, hidden: hidden, local: Tools.flag("hidethechat", "hidden_mode") && Tools.value("hidethechat", account, peer.id) != nil) { continue }
                let detail = archive ? (Tools.value("archive_folders", account, peer.id) ?? "") : (peer.addressName ?? "")
                rows.append(.init(peer.id == account ? "Избранное" : peer.compactDisplayTitle, detail, hold: { [weak host, weak list] in
                    guard let host, let list, archive, active(), host.context.account.peerId == account else { return }
                    editArchiveFolder(host, presenter: list.navigationController?.topViewController ?? list, peerId: peer.id) { [weak list] in
                        list?.navigationController?.dismiss(animated: true)
                    }
                }, action: { [weak host, weak list] in
                    list?.navigationController?.dismiss(animated: true) {
                        guard let host, host.context.account.peerId == account, !host.context.isFrozen, active() else { return }
                        open(host, peer: peer)
                    }
                }))
            }
            if archive {
                let groups = archiveGroups(rows, folder: { $0.detail }, hideAll: Tools.flag("archive_folders", "hide_all", false),
                                           hideSorted: Tools.flag("archive_folders", "hide_sorted", false))
                let key = "ayu.plugin.runtime.archive_folders.local.\(account.toInt64()).selected"
                let remember = Tools.flag("archive_folders", "remember")
                if !remember { UserDefaults.standard.removeObject(forKey: key) }
                list.rows = groups.map { group in
                    .init(group.title, String(group.rows.count), action: { [weak list, weak host] in
                        guard let list, let host, host.context.account.peerId == account, !host.context.isFrozen, active() else { return }
                        if Tools.flag("archive_folders", "remember") { UserDefaults.standard.set(group.id, forKey: key) }
                        let contents = AyuProfileList(group.title)
                        contents.rows = group.rows
                        contents.navigationItem.leftBarButtonItem = nil
                        list.navigationController?.pushViewController(contents, animated: true)
                    })
                }
                list.title = "Удерживайте чат для переноса"
                if remember, let last = UserDefaults.standard.string(forKey: key), let index = groups.firstIndex(where: { $0.id == last }) {
                    list.rows[index].action?()
                }
            } else { list.rows = rows }
        }))
    }

    static func archiveGroups<Row>(_ rows: [Row], folder: (Row) -> String, hideAll: Bool, hideSorted: Bool) -> [(id: String, title: String, rows: [Row])] {
        let folders = Dictionary(grouping: rows, by: folder)
        var groups = folders.keys.sorted().map { (id: "folder:" + $0, title: $0.isEmpty ? "Без папки" : $0, rows: folders[$0] ?? []) }
        if groups.contains(where: { $0.id != "folder:" }), !hideAll {
            groups.insert(("all", "Все чаты", hideSorted ? folders[""] ?? [] : rows), at: 0)
        }
        return groups
    }

    static func panelHidden(id: Int64, name: String?, hidden: Set<String>, local: Bool) -> Bool {
        local || hidden.contains(String(id)) || hidden.contains(name?.lowercased() ?? "")
    }

    static func mentionIds(_ values: [String]) -> [EngineMessage.Id] {
        var seen = Set<EngineMessage.Id>()
        return values.compactMap { raw -> EngineMessage.Id? in
            let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3, let peer = Int64(parts[0]), let namespace = Int32(parts[1]), let id = Int32(parts[2]) else { return nil }
            let message = EngineMessage.Id(peerId: EnginePeer.Id(peer), namespace: namespace, id: id)
            return seen.insert(message).inserted ? message : nil
        }
    }

    private static func mentions(_ host: ChatListControllerImpl) {
        let account = host.context.account.peerId
        let key = Tools.key("notification_center", account, account)
        let ids = mentionIds(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let list = AyuProfileList("Ответы и упоминания")
        list.show(host)
        let active = currentRun("notification_center")
        let canUseList = { [weak host] in
            guard let host else { return false }
            return active() && !host.context.isFrozen && host.context.account.peerId == account
        }
        let clear = { [weak list] in
            guard let list, canUseList() else { return }
            UserDefaults.standard.removeObject(forKey: key)
            list.request.set(nil)
            list.rows = []
            if Tools.flag("notification_center", "close_after_clear", false) { list.navigationController?.dismiss(animated: true) }
        }
        list.button("Очистить") { [weak list] in
            guard let list, canUseList() else { return }
            guard Tools.flag("notification_center", "confirm_clear") else { clear(); return }
            let alert = UIAlertController(title: "Очистить ответы и упоминания?", message: "Сообщения останутся в чатах.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            alert.addAction(UIAlertAction(title: "Очистить", style: .destructive) { _ in clear() })
            list.present(alert, animated: true)
        }
        list.request.set((host.context.account.postbox.transaction { transaction -> [(EnginePeer, EngineMessage.Id)] in
            ids.compactMap { id in
                guard transaction.getMessage(id) != nil, let peer = transaction.getPeer(id.peerId) else { return nil }
                return (EnginePeer(peer), id)
            }
        } |> deliverOnMainQueue).start(next: { [weak list, weak host] values in
            guard canUseList() else { return }
            list?.rows = values.map { peer, id in
                .init(peer.compactDisplayTitle, "#\(id.id)", action: { [weak host, weak list] in
                    list?.navigationController?.dismiss(animated: true) { if let host, canUseList() { open(host, peer: peer, message: id) } }
                })
            }
        }))
    }

    static func open(_ host: ChatListControllerImpl, peer: EnginePeer, message: EngineMessage.Id? = nil) {
        guard let nav = host.navigationController as? NavigationController else { return }
        host.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: nav, context: host.context, chatLocation: .peer(peer), subject: message.map { .message(id: .id($0), highlight: ChatControllerSubject.MessageHighlight(quote: nil), timecode: nil, setupReply: false) }))
    }

    static func peer(_ context: AccountContext, _ query: String) -> Signal<EnginePeer?, NoError> {
        let token = query.replacingOccurrences(of: "https://t.me/", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "@/ "))
        if token.isEmpty { return .single(nil) }
        if token.first == "+" { return context.engine.peers.resolvePeerByPhone(phone: token) }
        if let id = Int64(token), id != Int64.min {
            let raw = token.hasPrefix("-100") ? Int64(token.dropFirst(4)) ?? 0 : abs(id)
            guard raw > 0, raw < 1 << 55 else { return .single(nil) }
            let namespaces = id > 0 ? [Namespaces.Peer.CloudUser, Namespaces.Peer.CloudChannel, Namespaces.Peer.CloudGroup] : (token.hasPrefix("-100") ? [Namespaces.Peer.CloudChannel] : [Namespaces.Peer.CloudGroup])
            let ids = namespaces.map { EnginePeer.Id(namespace: $0, id: ._internalFromInt64Value(raw)) }
            return context.engine.data.get(EngineDataMap(ids.map { TelegramEngine.EngineData.Item.Peer.Peer(id: $0) }))
            |> mapToSignal { peers -> Signal<EnginePeer?, NoError> in
                for key in ids {
                    if let found = peers[key] ?? nil { return .single(found) }
                }
                if token.hasPrefix("-100") { return context.engine.peers.findChannelById(channelId: raw) }
                return .single(nil)
            }
        }
        return context.engine.peers.resolvePeerByName(name: token, referrer: nil) |> filter { result in
            if case .result = result { return true }; return false
        } |> map { result -> EnginePeer? in
            if case let .result(peer) = result { return peer }; return nil
        } |> take(1)
    }
    static func resolve(_ host: ChatListControllerImpl, query: String, plugin: String) {
        guard Tools.enabled(plugin), !host.context.isFrozen else { return }
        let account = host.context.account.peerId
        let _ = (peer(host.context, query) |> deliverOnMainQueue).startStandalone(next: { [weak host] value in
            guard let host, host.context.account.peerId == account, !host.context.isFrozen, Tools.enabled(plugin),
                  host.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active else { return }
            if let value { open(host, peer: value) } else { Tools.message(host, "Чат не найден", query, copy: false) }
        })
    }

    private static func support(_ host: ChatListControllerImpl) {
        let alert = UIAlertController(title: "Помощь Telegram", message: "На вопросы в чате поддержки отвечают волонтёры.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Частые вопросы", style: .default) { _ in host.context.sharedContext.applicationBindings.openUrl("https://telegram.org/faq") })
        alert.addAction(UIAlertAction(title: "Задать вопрос", style: .default) { [host] _ in
            let _ = (host.context.engine.peers.supportPeerId() |> mapToSignal { id -> Signal<EnginePeer?, NoError> in
                guard let id else { return .single(nil) }
                return host.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id))
            } |> deliverOnMainQueue).startStandalone(next: { [weak callbackHost = host] peer in
                guard let host = callbackHost else { return }
                if let peer { open(host, peer: peer) } else { host.context.sharedContext.applicationBindings.openUrl("https://telegram.org/support") }
            })
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        host.present(alert, animated: true)
    }

    static func archiveTitle(_ value: String) -> String {
        String(value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(64))
    }

    static func folderIds(_ text: String) -> Set<Int32> {
        Set(text.split { $0.isWhitespace || $0 == "," || $0 == ";" }.compactMap { Int32($0) }.filter { $0 > 0 })
    }

    static func hiddenFolderIds() -> Set<Int32> {
        guard Tools.enabled("folder_control") else { return [] }
        return folderIds(Tools.text("folder_control", "hidden_folder_ids"))
    }

    static func folderKey(_ account: EnginePeer.Id, _ id: Int32) -> String {
        "ayu.plugin.runtime.folder_control.local.\(account.toInt64()).\(id)"
    }

    static func folderHidden(_ account: EnginePeer.Id, _ id: Int32, configured: Set<Int32>) -> Bool {
        Tools.enabled("folder_control") && (configured.contains(id) || UserDefaults.standard.bool(forKey: folderKey(account, id)))
    }

    static func folders(_ host: ChatListControllerImpl) {
        let list = AyuProfileList("Папки")
        list.show(host)
        let account = host.context.account.peerId
        list.request.set((host.context.engine.peers.currentChatListFilters() |> deliverOnMainQueue).start(next: { [weak list, weak host] filters in
            guard let host, !host.context.isFrozen, Tools.enabled("folder_control") else { return }
            let configured = hiddenFolderIds()
            list?.rows = filters.compactMap { filter -> AyuProfileList.Row? in
                guard case let .filter(id, title, _, _) = filter else { return nil }
                let key = folderKey(account, id)
                let hidden = UserDefaults.standard.bool(forKey: key)
                let action = configured.contains(id) ? "Скрыто в настройках плагина" : (hidden ? "Показать" : "Скрыть")
                return AyuProfileList.Row(title.text, "ID \(id) · " + action, action: { [weak list, weak host] in
                    guard let host, !host.context.isFrozen, host.context.account.peerId == account, Tools.enabled("folder_control"), !hiddenFolderIds().contains(id) else { return }
                    UserDefaults.standard.set(!hidden, forKey: key)
                    Tools.changed("folder_control")
                    list?.navigationController?.dismiss(animated: true)
                })
            }
        }))
    }

    private static func managedPeers(_ host: ChatListControllerImpl, id: String, title: String) {
        let active = currentRun(id)
        let list = AyuProfileList(title)
        list.show(host)
        let account = host.context.account.peerId
        let prefix = "ayu.plugin.runtime.\(id).local.\(account.toInt64())."
        let ids = UserDefaults.standard.dictionaryRepresentation().keys.compactMap { key -> EnginePeer.Id? in
            guard key.hasPrefix(prefix), let value = Int64(key.dropFirst(prefix.count)) else { return nil }
            return EnginePeer.Id(value)
        }
        guard !ids.isEmpty else { list.rows = []; return }
        list.request.set((host.context.engine.data.get(EngineDataMap(ids.map { TelegramEngine.EngineData.Item.Peer.Peer(id: $0) })) |> deliverOnMainQueue).start(next: { [weak list, weak host] peers in
            guard let host, host.context.account.peerId == account, !host.context.isFrozen, active(), menuEnabled(id) else { return }
            list?.rows = ids.compactMap { key -> AyuProfileList.Row? in
                let peer = peers[key] ?? nil
                guard let current = Tools.value(id, account, key) else { return nil }
                let action: String
                if id == "temp_sub" {
                    guard let deadline = Int(current) else { return nil }
                    let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(deadline)), dateStyle: .short, timeStyle: .short)
                    action = "Отменить выход · \(date)"
                } else { action = id == "x_pins" ? "Открепить" : "Вернуть в список" }
                return AyuProfileList.Row(peer?.compactDisplayTitle ?? "\(key.toInt64())", action, action: { [weak list, weak host] in
                    guard let host, !host.context.isFrozen, host.context.account.peerId == account, active(), menuEnabled(id), Tools.value(id, account, key) == current else { return }
                    Tools.save(nil, id, account, key)
                    list?.navigationController?.dismiss(animated: true)
                })
            }
        }))
    }

    static func searchTerms(_ text: String, separator: String) -> Set<String>? {
        if text.isEmpty { return [""] }
        let parts = separator.isEmpty ? [text] : text.components(separatedBy: separator)
        let terms = Set(parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        return (1...8).contains(terms.count) ? terms : nil
    }

    static func searchDate(_ text: String, formatter: DateFormatter, end: Bool) -> Int32? {
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        var timestamp = date.timeIntervalSince1970
        if end {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = formatter.timeZone
            guard let day = calendar.dateInterval(of: .day, for: date) else { return nil }
            timestamp = day.end.timeIntervalSince1970 - 1
        }
        return Int32(exactly: timestamp)
    }

    private static func search(_ host: ChatListControllerImpl, multiple: Bool) {
        let plugin = multiple ? "search_plus" : "advanced_search"
        let active = currentRun(plugin)
        let split = multiple && Tools.flag(plugin, "multi_enabled")
        let types = !multiple || Tools.flag(plugin, "type_button_enabled")
        let delimiter = Tools.text("search_plus", "multi_separator", "|").trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = delimiter.isEmpty ? "|" : delimiter
        let prompt = UIAlertController(title: split ? "Мультипоиск" : "Расширенный поиск", message: types ? "Типы: фото, видео, файл, музыка, голос, ссылка, gif" : nil, preferredStyle: .alert)
        var hints = [split ? "Слово \(separator) другое слово" : "Текст", "Чат · @username или ID", "Автор в чате · @username или ID"]
        if types { hints.append("Тип медиа") }
        hints += ["С даты ГГГГ-ММ-ДД", "По дату ГГГГ-ММ-ДД"]
        for hint in hints {
            prompt.addTextField { field in field.placeholder = hint; field.autocapitalizationType = .none; field.autocorrectionType = .no }
        }
        prompt.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        prompt.addAction(UIAlertAction(title: "Найти", style: .default) { [weak prompt, host] _ in
            guard active(), !host.context.isFrozen, host.viewIfLoaded?.window != nil else { return }
            guard var fields = prompt?.textFields?.map({ ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }), fields.count == (types ? 6 : 5) else { return }
            if !types { fields.insert("", at: 3) }
            let tags: [String: EngineMessage.Tags] = ["фото": .photo, "видео": .video, "файл": .file, "музыка": .music, "голос": .voiceOrInstantVideo, "ссылка": .webPage, "gif": .gif]
            let tag = tags[fields[3].lowercased()]
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            let minDate = searchDate(fields[4], formatter: df, end: false)
            let maxDate = searchDate(fields[5], formatter: df, end: true)
            guard (fields[3].isEmpty || tag != nil), (fields[4].isEmpty || minDate != nil), (fields[5].isEmpty || maxDate != nil), (minDate ?? 0) <= (maxDate ?? Int32.max), !fields[0].isEmpty || tag != nil || !fields[1].isEmpty else {
                Tools.message(host, "Проверьте фильтры", "Укажите текст, чат или тип медиа и корректные даты.", copy: false); return
            }
            guard let terms = searchTerms(fields[0], separator: split ? separator : "") else {
                Tools.message(host, "Проверьте запрос", "Введите до восьми разных фраз.", copy: false)
                return
            }
            let list = AyuProfileList("Поиск…")
            list.show(host)
            let context = host.context
            // Both empty peer filters resolve synchronously. Install the disposable before starting.
            let resolving = MetaDisposable()
            list.request.set(resolving)
            resolving.set((combineLatest(peer(context, fields[1]), peer(context, fields[2])) |> deliverOnMainQueue).start(next: { [weak list, weak host] chat, author in
                guard let list, active(), !context.isFrozen else { return }
                guard (fields[1].isEmpty || chat != nil), (fields[2].isEmpty || (author != nil && chat != nil)) else {
                    list.title = "Чат или автор не найден"; list.rows = []; return
                }
                let location: SearchMessagesLocation = chat.map { .peer(peerId: $0.id, fromId: author?.id, tags: tag, reactions: nil, threadId: nil, minDate: minDate, maxDate: maxDate) } ?? .general(scope: .everywhere, groupId: nil, tags: tag, minDate: minDate, maxDate: maxDate, folderId: nil, communityId: nil)
                var cursors: [String: SearchMessagesState] = [:]
                var matches: [EngineMessage.Id: EngineMessage] = [:]
                func page(_ terms: Set<String>, in list: AyuProfileList) {
                    guard active(), !context.isFrozen else { return }
                    list.title = "Поиск…"
                    let requests = terms.map { term in
                        context.engine.messages.searchMessages(location: location, query: term, state: cursors[term], limit: 100)
                        |> map { result, state in (term, result, state) }
                    }
                    list.request.set((combineLatest(requests) |> deliverOnMainQueue).start(next: { [weak list] results in
                        guard let list, active(), !context.isFrozen else { return }
                        var pending = Set<String>()
                        for (term, result, state) in results {
                            for message in result.messages { matches[message.id] = EngineMessage(message) }
                            if !result.completed, cursors[term] != state {
                                cursors[term] = state
                                pending.insert(term)
                            } else { cursors.removeValue(forKey: term) }
                        }
                        let messages = matches.values.sorted { $0.index > $1.index }
                        list.title = "Найдено · \(messages.count)"
                        list.rows = messages.map { message in
                            let target = message.enginePeers[message.id.peerId] ?? chat
                            let date = df.string(from: Date(timeIntervalSince1970: TimeInterval(message.timestamp)))
                            return AyuProfileList.Row((target?.compactDisplayTitle ?? "Чат") + " · " + date, message.text.isEmpty ? "Медиа" : message.text, action: { [weak list, weak rowHost = host] in
                                guard let host = rowHost, let list, active(), !context.isFrozen, host.context === context else { return }
                                guard let target else { Tools.message(list, "Чат недоступен", date, copy: false); return }
                                context.engine.messages.ensureMessagesAreLocallyAvailable(messages: [message])
                                list.navigationController?.dismiss(animated: true) {
                                    if active(), !context.isFrozen, host.context === context { open(host, peer: target, message: message.id) }
                                }
                            })
                        }
                        list.nextPage = nil
                        if !pending.isEmpty {
                            list.nextPage = { [weak list, pending] in
                                if let list { page(pending, in: list) }
                            }
                        }
                    }))
                }
                page(terms, in: list)
            }))
        })
        host.present(prompt, animated: true)
    }
}

#if targetEnvironment(simulator)
@MainActor public func ayuDialogBehaviorProbe() -> [String: Bool] {
    let order = ["unread", "private", "group"]
    let unread = ayuDialogRank(order: order, category: "group", unread: true, pinned: false, localPin: nil)
    let regular = ayuDialogRank(order: order, category: "private", unread: false, pinned: false, localPin: nil)
    let local = ayuDialogRank(order: order, category: "group", unread: false, pinned: false, localPin: 1)
    let server = ayuDialogRank(order: order, category: "group", unread: false, pinned: true, localPin: nil)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "America/New_York")
    formatter.dateFormat = "yyyy-MM-dd"
    let start = AyuDialogTools.searchDate("2024-03-10", formatter: formatter, end: false)
    let end = AyuDialogTools.searchDate("2024-03-10", formatter: formatter, end: true)
    let wave = AyuListMediaOverlay.waveFrame(size: CGSize(width: 320, height: 260), top: 44, bottom: 100, left: false)
    let mentions = AyuDialogTools.mentionIds(["42/0/5", "42/0/5", "1//2/3", "42/0/2147483648"])
    let selected = AyuDialogTools.PanelFilter(selected: ["name", "-42"], categories: [], saved: false, pinned: false, limit: 5)
    let categories = AyuDialogTools.PanelFilter(selected: nil, categories: ["bots"], saved: true, pinned: true, limit: 5)
    let filtered = selected.accepts(category: "groups", id: -42, name: nil, isPinned: false)
        && selected.accepts(category: "users", id: 1, name: "NAME", isPinned: false)
        && !selected.accepts(category: "users", id: 1, name: "name", isPinned: true)
        && !categories.accepts(category: "users", id: 1, name: nil, isPinned: false)
        && categories.accepts(category: "bots", id: 2, name: nil, isPinned: true)
        && categories.accepts(category: "saved", id: 3, name: nil, isPinned: false)
    let groups = AyuDialogTools.archiveGroups(["", "Работа", "Работа"], folder: { $0 }, hideAll: false, hideSorted: true)
    let report = AyuDialogTools.systemReport([("show_pid", "PID 1"), ("show_cpu_cores", "CPU × 4")], show: { $0 != "show_pid" })
    return [
        "gift_scheduler": !AyuDialogTools.giftExpired(due: 60, now: 90, minutes: 0.5) && AyuDialogTools.giftExpired(due: 60, now: 91, minutes: 0.5),
        "shareui_efch": report == "CPU × 4",
        "notification_center": mentions.count == 1 && mentions.first?.id == 5 && mentions.first?.peerId.toInt64() == 42,
        "side_panel": filtered && AyuDialogTools.panelHidden(id: 1, name: "Name", hidden: ["name"], local: false) && !AyuDialogTools.panelHidden(id: 2, name: nil, hidden: ["1"], local: false),
        "premium_dialog_cards": AyuDialogCardOverlayView.behaviorProbe(),
        "custom_fab": AyuListMediaOverlay.layoutProbe(),
        "pill_stack_to_header": AyuPillHeaderLayout.behaviorProbe(),
        "wave": wave.maxX == 314 && wave.maxY == 160,
        "volume_scroll": AyuListMediaOverlay.volumeDelta(increased: false, step: 15) == -40 && AyuListMediaOverlay.volumeDelta(increased: true, step: 999) == 800,
        "AtmosFX": AyuListMediaOverlay.particleGlyph("  👩‍🚀🪐") == "👩‍🚀" && AyuListMediaOverlay.particleGlyph("") == "❄️",
        "player_below": AyuListMediaOverlay.playerText(title: " T ", artist: " ", playing: false) == "  ▶   T  " && AyuListMediaOverlay.playerText(title: "T", artist: "A", playing: true) == "  Ⅱ   T — A  ",
        "advanced_search": start == 1710046800 && end == 1710129599 && AyuDialogTools.searchDate("2023-02-29", formatter: formatter, end: false) == nil,
        "search_plus": AyuDialogTools.searchTerms("a::b", separator: "") == ["a::b"] && AyuDialogTools.searchTerms(" a::b::a:: ", separator: "::") == ["a", "b"] && AyuDialogTools.searchTerms("1|2|3|4|5|6|7|8|9", separator: "|") == nil,
        "archive_folders": groups.first?.rows == [""] && groups.last?.rows.count == 2 && AyuDialogTools.archiveTitle("  Work\n  Team ") == "Work Team" && AyuDialogTools.archiveTitle(" \n").isEmpty,
        "folder_control": AyuDialogTools.folderIds("3; 4,3 0 -1 bad 2147483648") == [3, 4],
        "auto_sort_chats_ecubz": unread == 3 && regular == 2,
        "x_pins": server > local && local > unread,
        "hidethechat": ayuDialogNames("@One; https://t.me/TWO/42?x=1, 123 @") == ["one", "two", "123"]
    ]
}
#endif
