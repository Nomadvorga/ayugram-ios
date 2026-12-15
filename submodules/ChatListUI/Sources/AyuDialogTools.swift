import UIKit
import TelegramCore
import SwiftSignalKit
import AccountContext
import Display
import Postbox
import ChatPresentationInterfaceState
import LocalizedPeerData

enum AyuDialogTools {
    static func checkGift(_ host: ChatListControllerImpl, now: Int, manage: Bool = false) {
        let context = host.context
        let account = context.account.peerId
        let key = Tools.key("gift_scheduler", account, account)
        guard let job = UserDefaults.standard.dictionary(forKey: key), let due = job["due"] as? Int,
              let peer = job["peer"] as? Int64, let gift = job["gift"] as? Int64, let price = job["price"] as? Int64,
              let token = job["token"] as? String, let name = job["name"] as? String else {
            if manage { Tools.message(host, "Нет задач", "Выберите подарок в профиле получателя и нажмите отправку для выбора времени.", copy: false) }
            return
        }
        if due > now && !manage { return }
        let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(due)), dateStyle: .short, timeStyle: .short)
        let alert = UIAlertController(title: "\(name) · \(price) ⭐", message: "\(date) · #\(gift)", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отменить задачу", style: .destructive) { _ in UserDefaults.standard.removeObject(forKey: key) })
        alert.addAction(UIAlertAction(title: "Позже", style: .cancel))
        if due <= now {
            alert.addAction(UIAlertAction(title: "Оплатить и отправить", style: .default) { [weak host] _ in
                let source = BotPaymentInvoiceSource.starGift(hideName: job["hide"] as? Bool ?? false, includeUpgrade: false, peerId: EnginePeer.Id(peer), giftId: gift, text: nil, entities: nil)
                func failure() { if let host { Tools.message(host, "Подарок", "Оплата не подтверждена. Проверьте цену, баланс и историю операций.", copy: false) } }
                let _ = (context.engine.payments.fetchBotPaymentForm(source: source, themeParams: nil) |> deliverOnMainQueue).startStandalone(next: { form in
                    guard host?.viewIfLoaded?.window != nil, !context.isFrozen, UIApplication.shared.applicationState == .active,
                          Tools.enabled("gift_scheduler"), UserDefaults.standard.dictionary(forKey: key)?["token"] as? String == token,
                          form.invoice.currency == "XTR", form.invoice.prices.count == 1, form.invoice.prices.first?.amount == price else { failure(); return }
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
        guard Tools.enabled("temp_sub"), UIApplication.shared.applicationState == .active else { return }
        let context = host.context
        let account = context.account.peerId
        let prefix = "ayu.plugin.runtime.temp_sub.local.\(account.toInt64())."
        let now = Int(Date().timeIntervalSince1970)
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix(prefix) {
            guard let text = value as? String, let due = Int(text), due <= now, let raw = Int64(key.dropFirst(prefix.count)) else { continue }
            let id = EnginePeer.Id(raw)
            guard id.namespace == Namespaces.Peer.CloudChannel else { continue }
            let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id)) |> deliverOnMainQueue).startStandalone(next: { peer in
                guard Tools.value("temp_sub", account, id) == text, case let .channel(channel)? = peer, case .broadcast = channel.info else { return }
                Tools.save(nil, "temp_sub", account, id)
                guard channel.participationStatus == .member, !channel.flags.contains(.isCreator), channel.adminRights == nil else { return }
                let _ = context.engine.peers.removePeerChat(peerId: id, reportChatSpam: false, deleteGloballyIfPossible: false).startStandalone()
            })
        }
    }
    typealias Tools = AyuProfileTools
    static var available: Bool {
        if ["wp", "story_scheduler", "gift_scheduler", "QuickCloseButton"].contains(where: Tools.enabled) { return true }
        if ["notification_center", "mute_account", "archive_folders", "side_panel", "shareui_efch", "rescue_call", "QPS", "shareui_bettersearch", "sorter_plus", "settings_wallpaper"].contains(where: Tools.enabled) { return true }
        return ["custom_fab", "custom_support", "advanced_search", "search_plus", "all_chats_loader", "gift_search", "folder_control", "hidethechat", "x_pins"].contains(where: Tools.enabled)
    }

    static func show(_ host: ChatListControllerImpl, load: @escaping () -> Void, compose: @escaping () -> Void) {
        let menu = UIAlertController(title: "Инструменты списка", message: nil, preferredStyle: .actionSheet)
        func add(_ id: String, _ title: String, _ action: @escaping () -> Void) {
            if Tools.enabled(id) {
                menu.addAction(UIAlertAction(title: title, style: .default) { [weak host] _ in
                    guard let host, !host.context.isFrozen, host.viewIfLoaded?.window != nil, Tools.enabled(id) else { return }
                    action()
                })
            }
        }
        add("custom_fab", "Новое сообщение", compose)
        add("QuickCloseButton", "Заблокировать приложение") { [host] in
            let shared = host.context.sharedContext
            let _ = (shared.accountManager.accessChallengeData() |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak callbackHost = host] view in
                guard let host = callbackHost, Tools.enabled("QuickCloseButton") else { return }
                if view.data.isLockable {
                    shared.appLockContext.lock()
                } else {
                    Tools.message(host, "Блокировка", "Сначала задайте код-пароль в настройках конфиденциальности Telegram.", copy: false)
                }
            })
        }
        for (id, title) in [("QPS", "Быстрое меню плагинов"), ("shareui_bettersearch", "Поиск по плагинам"), ("sorter_plus", "Папки плагинов")] {
            add(id, title) {
                NotificationCenter.default.post(name: Notification.Name("AyuProfilePluginList"), object: host, userInfo: ["mode": id, "account": host.context.account.peerId.toInt64()])
            }
        }
        add("settings_wallpaper", "Обои списка чатов") { host.ayuChooseWallpaper() }
        add("story_scheduler", "История по расписанию") { host.ayuPlanStory() }
        add("gift_scheduler", "Отложенный подарок") { checkGift(host, now: Int(Date().timeIntervalSince1970), manage: true) }
        add("wp", "Добавить WebProxy по ссылке") { [host] in
            Tools.input(host, title: "WebProxy", hint: "tg://webproxy?…") { link in
                guard let server = parseWebProxySettingsLink(link) else { Tools.message(host, "WebProxy", "Неверная ссылка", copy: false); return }
                let alert = UIAlertController(title: "Добавить прокси?", message: server.webProxyAddress ?? server.host, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                alert.addAction(UIAlertAction(title: "Добавить", style: .default) { [host] _ in
                    let _ = (host.context.sharedContext.accountManager.transaction { transaction -> Bool in
                        updateProxySettingsInteractively(transaction: transaction) { settings in
                            var settings = settings
                            if !settings.servers.contains(server) { settings.servers.append(server) }
                            return settings
                        }
                    } |> deliverOnMainQueue).startStandalone(next: { [weak callbackHost = host] _ in
                        if let host = callbackHost { host.push(host.context.sharedContext.makeProxySettingsController(context: host.context)) }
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
            Tools.message(host, device.model, "\(device.systemName) \(device.systemVersion)\n\(Bundle.main.bundleIdentifier ?? "") \(app)\nCPU × \(process.activeProcessorCount)\nRAM \(memory)\nPID \(process.processIdentifier)")
        }
        add("all_chats_loader", "Загрузить больше диалогов", load)
        add("advanced_search", "Расширенный поиск") { search(host, multiple: false) }
        add("search_plus", "Мультипоиск") { search(host, multiple: true) }
        add("search_plus", "Найти по ID, телефону или @username") {
            Tools.input(host, title: "Поиск собеседника", hint: "+7…, ID или @username") { resolve(host, query: $0, plugin: "search_plus") }
        }
        add("gift_search", "Поиск подарков") { AyuGiftBrowser.catalog(context: host.context, controller: host) }
        add("folder_control", "Показать или скрыть папки") { folders(host) }
        for (id, title) in [("hidethechat", "Скрытые чаты"), ("x_pins", "Локальные закрепления")] {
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
        guard !host.context.isFrozen, presenter.viewIfLoaded?.window != nil, Tools.enabled("archive_folders") else { return }
        Tools.input(presenter, title: "Папка в архиве", hint: "Пусто для сброса", initial: Tools.value("archive_folders", account, peerId) ?? "") { [weak host] value in
            guard let host, !host.context.isFrozen, host.context.account.peerId == account, Tools.enabled("archive_folders") else { return }
            Tools.save(archiveTitle(value), "archive_folders", account, peerId)
            completion()
        }
    }

    static func panel(_ host: ChatListControllerImpl, archive: Bool) {
        guard !host.context.isFrozen, Tools.enabled(archive ? "archive_folders" : "side_panel") else { return }
        let list = AyuProfileList(archive ? "Папки архива" : "Чаты")
        list.show(host)
        list.request.set((host.context.account.postbox.transaction { transaction -> [EnginePeer] in
            transaction.getChatListPeers(groupId: archive ? Namespaces.PeerGroup.archive : .root, filterPredicate: nil, additionalFilter: nil).map(EnginePeer.init)
        } |> deliverOnMainQueue).start(next: { [weak host, weak list] peers in
            guard let host, let list, !host.context.isFrozen, Tools.enabled(archive ? "archive_folders" : "side_panel") else { return }
            let account = host.context.account.peerId
            let hidden = ayuHiddenDialogNames()
            let rows = peers.compactMap { peer -> AyuProfileList.Row? in
                if panelHidden(id: peer.id.id._internalGetInt64Value(), name: peer.addressName, hidden: hidden, local: Tools.flag("hidethechat", "hidden_mode") && Tools.value("hidethechat", account, peer.id) != nil) { return nil }
                let folder = Tools.value("archive_folders", account, peer.id) ?? "Без папки"
                return .init(peer.compactDisplayTitle, archive ? folder : (peer.addressName ?? ""), hold: { [weak host, weak list] in
                    guard let host, let list, archive else { return }
                    editArchiveFolder(host, presenter: list.navigationController?.topViewController ?? list, peerId: peer.id) { [weak list] in
                        list?.navigationController?.dismiss(animated: true)
                    }
                }, action: { [weak host, weak list] in
                    list?.navigationController?.dismiss(animated: true) {
                        guard let host, host.context.account.peerId == account, !host.context.isFrozen,
                              Tools.enabled(archive ? "archive_folders" : "side_panel") else { return }
                        open(host, peer: peer)
                    }
                })
            }
            if archive {
                let folders = Dictionary(grouping: rows, by: { $0.detail })
                list.rows = folders.keys.sorted().map { title in
                    .init(title, String(folders[title]?.count ?? 0), action: { [weak list] in
                        let contents = AyuProfileList(title)
                        contents.rows = folders[title] ?? []
                        contents.navigationItem.leftBarButtonItem = nil
                        list?.navigationController?.pushViewController(contents, animated: true)
                    })
                }
                list.title = "Удерживайте чат для переноса"
            } else { list.rows = rows }
        }))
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
        list.button("Очистить") { [weak list] in
            UserDefaults.standard.removeObject(forKey: key)
            list?.request.set(nil)
            list?.rows = []
        }
        list.request.set((host.context.account.postbox.transaction { transaction -> [(EnginePeer, EngineMessage.Id)] in
            ids.compactMap { id in
                guard transaction.getMessage(id) != nil, let peer = transaction.getPeer(id.peerId) else { return nil }
                return (EnginePeer(peer), id)
            }
        } |> deliverOnMainQueue).start(next: { [weak list, weak host] values in
            list?.rows = values.map { peer, id in
                .init(peer.compactDisplayTitle, "#\(id.id)", action: { [weak host, weak list] in
                    list?.navigationController?.dismiss(animated: true) { if let host { open(host, peer: peer, message: id) } }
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
        let list = AyuProfileList(title)
        list.show(host)
        let account = host.context.account.peerId
        let prefix = "ayu.plugin.runtime.\(id).local.\(account.toInt64())."
        let ids = UserDefaults.standard.dictionaryRepresentation().keys.compactMap { key -> EnginePeer.Id? in
            guard key.hasPrefix(prefix), let value = Int64(key.dropFirst(prefix.count)) else { return nil }
            return EnginePeer.Id(value)
        }
        guard !ids.isEmpty else { list.rows = []; return }
        list.request.set((host.context.engine.data.get(EngineDataMap(ids.map { TelegramEngine.EngineData.Item.Peer.Peer(id: $0) })) |> deliverOnMainQueue).start(next: { [weak list] peers in
            list?.rows = ids.map { key in
                let peer = peers[key] ?? nil
                return AyuProfileList.Row(peer?.compactDisplayTitle ?? "\(key.toInt64())", id == "x_pins" ? "Открепить" : "Вернуть в список", action: { [weak list] in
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
        let separator = Tools.text("search_plus", "multi_separator", "|")
        let prompt = UIAlertController(title: multiple ? "Мультипоиск" : "Расширенный поиск", message: "Типы: фото, видео, файл, музыка, голос, ссылка, gif", preferredStyle: .alert)
        for hint in [multiple ? "Слово \(separator) другое слово" : "Текст", "Чат · @username или ID", "Автор в чате · @username или ID", "Тип медиа", "С даты ГГГГ-ММ-ДД", "По дату ГГГГ-ММ-ДД"] {
            prompt.addTextField { field in field.placeholder = hint; field.autocapitalizationType = .none; field.autocorrectionType = .no }
        }
        prompt.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        prompt.addAction(UIAlertAction(title: "Найти", style: .default) { [weak prompt, host] _ in
            guard Tools.enabled(plugin), !host.context.isFrozen, host.viewIfLoaded?.window != nil else { return }
            guard let fields = prompt?.textFields?.map({ ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }), fields.count == 6 else { return }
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
            guard let terms = searchTerms(fields[0], separator: multiple ? separator : "") else {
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
                guard let list else { return }
                guard (fields[1].isEmpty || chat != nil), (fields[2].isEmpty || (author != nil && chat != nil)) else {
                    list.title = "Чат или автор не найден"; list.rows = []; return
                }
                let location: SearchMessagesLocation = chat.map { .peer(peerId: $0.id, fromId: author?.id, tags: tag, reactions: nil, threadId: nil, minDate: minDate, maxDate: maxDate) } ?? .general(scope: .everywhere, groupId: nil, tags: tag, minDate: minDate, maxDate: maxDate, folderId: nil, communityId: nil)
                var cursors: [String: SearchMessagesState] = [:]
                var matches: [EngineMessage.Id: EngineMessage] = [:]
                func page(_ terms: Set<String>, in list: AyuProfileList) {
                    guard Tools.enabled(plugin), !context.isFrozen else { return }
                    list.title = "Поиск…"
                    let requests = terms.map { term in
                        context.engine.messages.searchMessages(location: location, query: term, state: cursors[term], limit: 100)
                        |> map { result, state in (term, result, state) }
                    }
                    list.request.set((combineLatest(requests) |> deliverOnMainQueue).start(next: { [weak list] results in
                        guard let list, Tools.enabled(plugin), !context.isFrozen else { return }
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
                                guard let host = rowHost, let list, Tools.enabled(plugin), !context.isFrozen, host.context === context else { return }
                                guard let target else { Tools.message(list, "Чат недоступен", date, copy: false); return }
                                context.engine.messages.ensureMessagesAreLocallyAvailable(messages: [message])
                                list.navigationController?.dismiss(animated: true) { open(host, peer: target, message: message.id) }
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
    return [
        "notification_center": mentions.count == 1 && mentions.first?.id == 5 && mentions.first?.peerId.toInt64() == 42,
        "side_panel": AyuDialogTools.panelHidden(id: 1, name: "Name", hidden: ["name"], local: false) && !AyuDialogTools.panelHidden(id: 2, name: nil, hidden: ["1"], local: false),
        "premium_dialog_cards": AyuDialogCardOverlayView.behaviorProbe(),
        "wave": wave.maxX == 314 && wave.maxY == 160,
        "volume_scroll": AyuListMediaOverlay.volumeDelta(increased: false, step: 15) == -40 && AyuListMediaOverlay.volumeDelta(increased: true, step: 999) == 800,
        "AtmosFX": AyuListMediaOverlay.particleGlyph("  👩‍🚀🪐") == "👩‍🚀" && AyuListMediaOverlay.particleGlyph("") == "❄️",
        "player_below": AyuListMediaOverlay.playerText(title: " T ", artist: " ", playing: false) == "  ▶   T  " && AyuListMediaOverlay.playerText(title: "T", artist: "A", playing: true) == "  Ⅱ   T — A  ",
        "advanced_search": start == 1710046800 && end == 1710129599 && AyuDialogTools.searchDate("2023-02-29", formatter: formatter, end: false) == nil,
        "search_plus": AyuDialogTools.searchTerms(" a::b::a:: ", separator: "::") == ["a", "b"] && AyuDialogTools.searchTerms("1|2|3|4|5|6|7|8|9", separator: "|") == nil,
        "archive_folders": AyuDialogTools.archiveTitle("  Work\n  Team ") == "Work Team" && AyuDialogTools.archiveTitle(" \n").isEmpty,
        "folder_control": AyuDialogTools.folderIds("3; 4,3 0 -1 bad 2147483648") == [3, 4],
        "auto_sort_chats_ecubz": unread == 3 && regular == 2,
        "x_pins": server > local && local > unread,
        "hidethechat": ayuDialogNames("@One; https://t.me/TWO/42?x=1, 123 @") == ["one", "two", "123"]
    ]
}
#endif
