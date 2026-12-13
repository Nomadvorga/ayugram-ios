import UIKit
import TelegramCore
import SwiftSignalKit
import AccountContext
import Display
import Postbox
import ChatPresentationInterfaceState
import LocalizedPeerData

enum AyuDialogTools {
    typealias Tools = AyuProfileTools
    static var available: Bool {
        ["custom_fab", "custom_support", "advanced_search", "search_plus", "all_chats_loader", "gift_search", "folder_control", "hidethechat", "x_pins"].contains(where: Tools.enabled)
    }

    static func show(_ host: ChatListControllerImpl, load: @escaping () -> Void, compose: @escaping () -> Void) {
        let menu = UIAlertController(title: "Инструменты списка", message: nil, preferredStyle: .actionSheet)
        func add(_ id: String, _ title: String, _ action: @escaping () -> Void) {
            if Tools.enabled(id) { menu.addAction(UIAlertAction(title: title, style: .default) { _ in action() }) }
        }
        add("custom_fab", "Новое сообщение", compose)
        add("all_chats_loader", "Загрузить больше диалогов", load)
        add("advanced_search", "Расширенный поиск") { search(host, multiple: false) }
        add("search_plus", "Мультипоиск") { search(host, multiple: true) }
        add("search_plus", "Найти по ID, телефону или @username") {
            Tools.input(host, title: "Поиск собеседника", hint: "+7…, ID или @username") { resolve(host, query: $0) }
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
    static func resolve(_ host: ChatListControllerImpl, query: String) {
        let _ = (peer(host.context, query) |> deliverOnMainQueue).startStandalone(next: { [weak host] value in
            guard let host else { return }
            if let value { open(host, peer: value) } else { Tools.message(host, "Чат не найден", query, copy: false) }
        })
    }

    private static func support(_ host: ChatListControllerImpl) {
        let alert = UIAlertController(title: "Помощь Telegram", message: "На вопросы в чате поддержки отвечают волонтёры.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Частые вопросы", style: .default) { _ in host.context.sharedContext.applicationBindings.openUrl("https://telegram.org/faq") })
        alert.addAction(UIAlertAction(title: "Задать вопрос", style: .default) { _ in
            let _ = (host.context.engine.peers.supportPeerId() |> mapToSignal { id -> Signal<EnginePeer?, NoError> in
                guard let id else { return .single(nil) }
                return host.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id))
            } |> deliverOnMainQueue).startStandalone(next: { [weak host] peer in
                guard let host else { return }
                if let peer { open(host, peer: peer) } else { host.context.sharedContext.applicationBindings.openUrl("https://telegram.org/support") }
            })
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        host.present(alert, animated: true)
    }

    private static func folders(_ host: ChatListControllerImpl) {
        let list = AyuProfileList("Папки")
        list.show(host)
        let account = host.context.account.peerId
        list.request.set((host.context.engine.peers.currentChatListFilters() |> deliverOnMainQueue).start(next: { [weak list] filters in
            list?.rows = filters.compactMap { filter -> AyuProfileList.Row? in
                guard case let .filter(id, title, _, _) = filter else { return nil }
                let key = "ayu.plugin.runtime.folder_control.local.\(account.toInt64()).\(id)"
                let hidden = UserDefaults.standard.bool(forKey: key)
                return AyuProfileList.Row(title.text, "ID \(id) · " + (hidden ? "Показать" : "Скрыть"), action: { [weak list] in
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

    private static func search(_ host: ChatListControllerImpl, multiple: Bool) {
        let separator = Tools.text("search_plus", "multi_separator", "|")
        let prompt = UIAlertController(title: multiple ? "Мультипоиск" : "Расширенный поиск", message: "Типы: фото, видео, файл, музыка, голос, ссылка, gif", preferredStyle: .alert)
        for hint in [multiple ? "Слово \(separator) другое слово" : "Текст", "Чат · @username или ID", "Автор в чате · @username или ID", "Тип медиа", "С даты ГГГГ-ММ-ДД", "По дату ГГГГ-ММ-ДД"] {
            prompt.addTextField { field in field.placeholder = hint; field.autocapitalizationType = .none; field.autocorrectionType = .no }
        }
        prompt.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        prompt.addAction(UIAlertAction(title: "Найти", style: .default) { [weak prompt] _ in
            guard let fields = prompt?.textFields?.map({ ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }), fields.count == 6 else { return }
            let tags: [String: EngineMessage.Tags] = ["фото": .photo, "видео": .video, "файл": .file, "музыка": .music, "голос": .voiceOrInstantVideo, "ссылка": .webPage, "gif": .gif]
            let tag = tags[fields[3].lowercased()]
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            let minDate = df.date(from: fields[4]).flatMap { Int32(exactly: Int($0.timeIntervalSince1970)) }
            let maxDate = df.date(from: fields[5]).flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }.flatMap { Int32(exactly: Int($0.timeIntervalSince1970) - 1) }
            guard (fields[3].isEmpty || tag != nil), (fields[4].isEmpty || minDate != nil), (fields[5].isEmpty || maxDate != nil), (minDate ?? 0) <= (maxDate ?? Int32.max), !fields[0].isEmpty || tag != nil || !fields[1].isEmpty else {
                Tools.message(host, "Проверьте фильтры", "Укажите текст, чат или тип медиа и корректные даты.", copy: false); return
            }
            let queries = multiple && !separator.isEmpty ? fields[0].components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : [fields[0]]
            guard Set(queries).count <= 8, !queries.isEmpty || fields[0].isEmpty else {
                Tools.message(host, "Проверьте запрос", "Введите до восьми разных фраз.", copy: false)
                return
            }
            let list = AyuProfileList("Поиск…")
            list.show(host)
            let context = host.context
            // Both empty peer filters resolve synchronously. Install the disposable before starting.
            let resolving = MetaDisposable()
            list.request.set(resolving)
            resolving.set((combineLatest(peer(context, fields[1]), peer(context, fields[2])) |> deliverOnMainQueue).start(next: { [weak list] chat, author in
                guard let list else { return }
                guard (fields[1].isEmpty || chat != nil), (fields[2].isEmpty || (author != nil && chat != nil)) else {
                    list.title = "Чат или автор не найден"; list.rows = []; return
                }
                let location: SearchMessagesLocation = chat.map { .peer(peerId: $0.id, fromId: author?.id, tags: tag, reactions: nil, threadId: nil, minDate: minDate, maxDate: maxDate) } ?? .general(scope: .everywhere, groupId: nil, tags: tag, minDate: minDate, maxDate: maxDate, folderId: nil, communityId: nil)
                let terms = Set(queries.isEmpty ? [""] : queries)
                var cursors: [String: SearchMessagesState] = [:]
                var matches: [EngineMessage.Id: EngineMessage] = [:]
                func page(_ terms: Set<String>, in list: AyuProfileList) {
                    list.title = "Поиск…"
                    let requests = terms.map { term in
                        context.engine.messages.searchMessages(location: location, query: term, state: cursors[term], limit: 100)
                        |> map { result, state in (term, result, state) }
                    }
                    list.request.set((combineLatest(requests) |> deliverOnMainQueue).start(next: { [weak list, weak host] results in
                        guard let list else { return }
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
                            return AyuProfileList.Row((target?.compactDisplayTitle ?? "Чат") + " · " + date, message.text.isEmpty ? "Медиа" : message.text, action: { [weak list, weak host] in
                                guard let host, let list else { return }
                                guard let target else { Tools.message(list, "Чат недоступен", date, copy: false); return }
                                context.engine.messages.ensureMessagesAreLocallyAvailable(messages: [message])
                                list.navigationController?.dismiss(animated: true) { open(host, peer: target, message: message.id) }
                            })
                        }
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
