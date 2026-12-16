import AccountContext
import AsyncDisplayKit
import Display
import EmojiStatusSelectionComponent
import EntityKeyboard
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import UIKit

private typealias Tools = AyuProfileTools

func ayuProfileColor(_ key: String, fallback: UInt32) -> UIColor {
    ayuResolvedProfileColor(Tools.text("ProfileForge", key), fallback: fallback)
}

private func ayuResolvedProfileColor(_ text: String, fallback: UInt32) -> UIColor {
    AyuColorInspector.parse(text) ?? UIColor(rgb: fallback)
}

private func ayuContactClock(zone: String, now: Date, lastSeen: Date?) -> String? {
    guard let timeZone = TimeZone(identifier: zone) else { return nil }
    let formatter = DateFormatter()
    formatter.timeZone = timeZone
    formatter.dateFormat = "HH:mm · EEE · VV"
    var label = formatter.string(from: now)
    if let lastSeen {
        formatter.dateFormat = "dd.MM HH:mm"
        label += " · Последний визит: " + formatter.string(from: lastSeen)
    }
    return label
}

private func ayuPublicTitle(_ html: String) -> String? {
    guard let match = html.range(of: #"<meta\s+property="og:title"\s+content="[^"]+""#, options: [.regularExpression, .caseInsensitive]),
          let value = html[match].split(separator: "\"").last else { return nil }
    let title = String(value).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    return title.isEmpty || title.hasPrefix("Telegram:") ? nil : title
}

private func ayuProfileName(_ value: String) -> String {
    String(value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(96))
}

private func ayuEmojiFileId(_ text: String) -> Int64? {
    guard let id = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
    return id
}

private func ayuProfileQuery(_ text: String) -> String? {
    var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["https://t.me/", "http://t.me/", "t.me/", "@"] where name.lowercased().hasPrefix(prefix) {
        name.removeFirst(prefix.count)
        break
    }
    if name.hasSuffix("/") { name.removeLast() }
    guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return nil }
    return name
}

private func ayuStatusName(_ original: String, status: String, format: String) -> String {
    if status.isEmpty { return original }
    return format.components(separatedBy: "{name}").map { $0.replacingOccurrences(of: "{status}", with: status) }.joined(separator: original)
}

private func ayuProfileDate(_ value: Int32) -> String {
    DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(value)), dateStyle: .medium, timeStyle: .short)
}

private func ayuSavedFields(_ previous: [String: String], country: String?, registration: String?, nameChanged: Int32?, photoChanged: Int32?) -> [String: String] {
    var result = previous
    for (key, value) in [("Страна номера", country), ("Регистрация", registration)] {
        if let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { result[key] = text }
    }
    if let nameChanged { result["Смена имени"] = ayuProfileDate(nameChanged) }
    if let photoChanged { result["Смена фото"] = ayuProfileDate(photoChanged) }
    return result
}

private func ayuSubscriptionDeadline(_ text: String, now: Int) -> Int? {
    guard let minutes = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...525600).contains(minutes) else { return nil }
    return now + minutes * 60
}

private func ayuOwnCloudMessage(author: EnginePeer.Id?, account: EnginePeer.Id, chat: EnginePeer.Id, id: EngineMessage.Id, incoming: Bool) -> Bool {
    author == account && id.peerId == chat && !incoming && id.namespace == Namespaces.Message.Cloud && id.id > 0
}

private func ayuWipeSelection(_ ids: [EngineMessage.Id], indices: [Int]) -> [EngineMessage.Id] {
    var seen = Set<EngineMessage.Id>()
    return indices.compactMap { index in
        guard ids.indices.contains(index), seen.insert(ids[index]).inserted else { return nil }
        return ids[index]
    }
}

private struct AyuWipeCheck {
    let count: Int
    private(set) var pending: [EngineMessage.Id]
    var unavailable: Int { self.count - self.pending.count }

    init(_ ids: [EngineMessage.Id]) {
        self.count = ids.count
        self.pending = ids
    }

    mutating func apply(_ replies: [Set<EngineMessage.Id>?]) {
        let missing = replies.compactMap { $0 }.reduce(into: Set<EngineMessage.Id>()) { $0.formUnion($1) }
        self.pending.removeAll { missing.contains($0) }
    }
}

func ayuProfileActions(context: AccountContext, data: PeerInfoScreenData, peer: EnginePeer, isMyProfile: Bool, interaction: PeerInfoInteraction) -> [PeerInfoScreenItem] {
    var items: [PeerInfoScreenItem] = []
    let account = context.account.peerId
    func add(_ id: String, _ label: String) {
        if Tools.enabled(id) {
            items.append(PeerInfoScreenActionItem(id: "ayu." + id, text: label, action: { interaction.ayuProfileAction?(id) }))
        }
    }
    if peer.id != account, !peer.id.isAnonymousSavedMessages {
        add("QPSwipe", "Удалить мои сообщения…")
        add("local_contact_override", Tools.value("local_contact_override", account, peer.id).map { "Локальное имя · " + $0 } ?? "Задать локальное имя")
        add("x_pins", Tools.value("x_pins", account, peer.id) == nil ? "Закрепить локально" : "Открепить локально")
        add("hidethechat", Tools.value("hidethechat", account, peer.id) == nil ? "Скрыть из списка чатов" : "Вернуть в список чатов")
    }
    switch peer {
    case let .user(user):
        add("profile_info", "Сведения о профиле")
        if isMyProfile {
            add("profile_photo_remover", "Выбрать фотографии для удаления")
            add("status_adder", "Статус в имени")
        } else if user.id != account {
            if data.isContact { add("custom_emoji_nick", "Эмодзи рядом с именем") }
            if data.isContact, let address = user.addressName, !address.isEmpty {
                add("contact_self_name", Tools.value("contact_self_name", account, peer.id).map { "Публичное имя · " + $0 } ?? "Узнать публичное имя")
            }
            if Tools.enabled("contact_time") {
                let zone = Tools.value("contact_time", account, user.id) ?? (data.cachedData as? CachedUserData)?.businessHours?.timezoneId
                var lastSeen: Date?
                if Tools.flag("contact_time", "contact_time_last_seen_time_v1", false), let status = data.status, !status.isHiddenStatus, !status.isActivity, let timestamp = status.exactLastSeen {
                    lastSeen = Date(timeIntervalSince1970: TimeInterval(timestamp))
                }
                if let zone, let label = ayuContactClock(zone: zone, now: Date(), lastSeen: lastSeen) {
                    add("contact_time", label)
                } else { add("contact_time", "Местное время · выбрать часовой пояс") }
            }
            if Tools.enabled("user_info_saver") {
                let key = Tools.key("user_info_saver", account, user.id)
                var saved = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
                let previous = saved
                if let status = (data.cachedData as? CachedUserData)?.peerStatusSettings {
                    saved = ayuSavedFields(previous, country: status.phoneCountry, registration: status.registrationDate, nameChanged: status.nameChangeDate, photoChanged: status.photoChangeDate)
                }
                if saved != previous { UserDefaults.standard.set(saved, forKey: key) }
                if !saved.isEmpty { add("user_info_saver", "Сохранённые сведения Telegram") }
            }
        }
    case .channel, .legacyGroup:
        if case let .channel(channel) = peer, case .broadcast = channel.info, channel.participationStatus == .member, !channel.flags.contains(.isCreator), channel.adminRights == nil {
            add("bot_sponsor_manager", "Спонсорский канал · отключить звук и архивировать")
            add("temp_sub", Tools.value("temp_sub", account, peer.id) == nil ? "Запланировать выход из канала" : "Отменить выход из канала")
        }
        add("channel_inspector", "Сведения о чате и участниках")
        add("channelstats", "Статистика публикаций")
        add("participants_channels", "Личные каналы участников")
    default: break
    }
    if data.profileGiftsContext != nil { add("gift_stats", "Статистика подарков") }
    return items
}

extension PeerInfoScreenNode {
    func ayuConfigureClock() {
        self.ayuTimeTimer?.invalidate()
        self.ayuTimeTimer = nil
        guard Tools.enabled("contact_time"), self.peerId != self.context.account.peerId, self.peerId.namespace == Namespaces.Peer.CloudUser else { return }
        let timer = Foundation.Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.view.window != nil, let (layout, height) = self.validLayout else { return }
            self.containerLayoutUpdated(layout: layout, navigationHeight: height, transition: .immediate)
        }
        timer.fireDate = Date(timeIntervalSince1970: (floor(Date().timeIntervalSince1970 / 60) + 1) * 60)
        RunLoop.main.add(timer, forMode: .common)
        self.ayuTimeTimer = timer
    }

    func ayuPerformProfileAction(_ id: String) {
        guard Tools.enabled(id), let host = self.controller, let data = self.data, let peer = data.peer else { return }
        let account = self.context.account.peerId
        let current = Tools.value(id, account, peer.id)
        switch id {
        case "QPSwipe":
            let generation = Tools.text(id, "native_generation")
            guard !generation.isEmpty, !self.context.isFrozen, peer.id != account, !peer.id.isAnonymousSavedMessages,
                  [Namespaces.Peer.CloudUser, Namespaces.Peer.CloudGroup, Namespaces.Peer.CloudChannel].contains(peer.id.namespace),
                  host.presentedViewController == nil else { return }
            let list = AyuProfileList("Поиск своих сообщений…")
            list.show(host)
            let context = self.context
            let isCurrent: () -> Bool = { [weak self, weak list] in
                guard let self, let list, let navigation = list.navigationController else { return false }
                return navigation.presentingViewController != nil && !navigation.isBeingDismissed
                    && self.peerId == peer.id && context.account.peerId == account && !context.isFrozen
                    && Tools.enabled(id) && Tools.text(id, "native_generation") == generation
            }
            let pages = min(8, max(0, Tools.integer(id, "batch_size_idx"))) + 1
            let location = SearchMessagesLocation.peer(peerId: peer.id, fromId: account, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
            func load(_ state: SearchMessagesState?, remaining: Int) -> Signal<SearchMessagesResult, NoError> {
                return context.engine.messages.searchMessages(location: location, query: "", state: state, limit: 100)
                |> deliverOnMainQueue
                |> mapToSignal { result, next -> Signal<SearchMessagesResult, NoError> in
                    guard isCurrent() else { return .complete() }
                    if remaining <= 1 || result.completed || next == state { return .single(result) }
                    return load(next, remaining: remaining - 1)
                }
            }
            let progress = Tools.flag(id, "show_banner")
            let attempts = min(40, max(3, Tools.integer(id, "max_attempts", 5)))
            let page: () -> AyuProfileList? = { [weak list] in list }
            func verify(_ check: AyuWipeCheck, attempt: Int) {
                guard isCurrent(), let list = page() else { return }
                if progress { list.title = "Проверка · \(attempt)/\(attempts)" }
                let selected = check.pending
                let chunks = stride(from: 0, to: selected.count, by: 100).map { index in
                    context.engine.messages.ayuUnavailableMessages(Array(selected[index..<min(index + 100, selected.count)]))
                }
                let signal = Signal<Void, NoError>.single(()) |> delay(min(10.0, Double(attempt + 1)), queue: .mainQueue())
                |> mapToSignal { _ -> Signal<[Set<EngineMessage.Id>?], NoError> in
                    guard isCurrent() else { return .complete() }
                    return combineLatest(chunks)
                }
                list.request.set((signal |> deliverOnMainQueue).start(next: { replies in
                    guard isCurrent(), let list = page() else { return }
                    var updated = check
                    updated.apply(replies)
                    if !updated.pending.isEmpty && attempt < attempts && !replies.contains(where: { $0 == nil }) {
                        verify(updated, attempt: attempt + 1)
                    } else {
                        list.title = updated.pending.isEmpty ? "Проверка завершена" : "Проверка не завершена"
                        list.rows = [.init("Недоступны в текущем аккаунте: \(updated.unavailable)", "Без подтверждения: \(updated.pending.count)")]
                    }
                }))
            }
            list.request.set((load(nil, remaining: pages) |> deliverOnMainQueue).start(next: { [weak list] result in
                guard isCurrent(), let list else { return }
                let mine = Array(result.messages.lazy.filter { ayuOwnCloudMessage(author: $0.author?.id, account: account, chat: peer.id, id: $0.id, incoming: $0.flags.contains(.Incoming)) }.prefix(pages * 100))
                list.rows = mine.map { .init($0.text.isEmpty ? "#\($0.id.id)" : String($0.text.prefix(120)), ayuProfileDate($0.timestamp)) }
                list.title = "Мои сообщения · \(mine.count)"
                guard !mine.isEmpty else { return }
                let ids = mine.map(\.id)
                list.button("Удалить") { [weak weakList = list] in
                    guard isCurrent(), let list = weakList else { return }
                    let confirmed = ayuWipeSelection(ids, indices: list.filteredIndices)
                    guard !confirmed.isEmpty else { return }
                    let count = Tools.flag(id, "confirm_count") ? " · \(confirmed.count)" : ""
                    let alert = UIAlertController(title: "Удалить сообщения из результатов у всех?", message: peer.compactDisplayTitle + count, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                    alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak weakList] _ in
                        guard isCurrent(), let list = weakList, list.viewIfLoaded?.window != nil,
                              ayuWipeSelection(ids, indices: list.filteredIndices) == confirmed else { return }
                        list.clearButton()
                        list.title = "Удаление запрошено"
                        list.finishSearch()
                        list.rows = [.init("Проверяем доступность сообщений в Telegram…")]
                        let _ = context.engine.messages.deleteMessagesInteractively(messageIds: confirmed, type: .forEveryone).startStandalone(completed: {
                            Queue.mainQueue().async { verify(AyuWipeCheck(confirmed), attempt: 1) }
                        })
                    })
                    list.presentOverSearch(alert)
                }
            }))
        case "bot_sponsor_manager":
            let alert = UIAlertController(title: peer.compactDisplayTitle, message: "Отключить уведомления и переместить канал в архив?", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            alert.addAction(UIAlertAction(title: "В архив", style: .default) { [weak self] _ in
                guard let self, Tools.enabled(id) else { return }
                let _ = self.context.engine.peers.updateMultiplePeerMuteSettings(peerIds: [peer.id], muted: true).startStandalone()
                let _ = self.context.engine.peers.updatePeersGroupIdInteractively(peerIds: [peer.id], groupId: .archive).startStandalone()
            })
            host.present(alert, animated: true)
        case "temp_sub":
            if current != nil { Tools.save(nil, id, account, peer.id); return }
            Tools.input(host, title: "Выйти из канала при открытии списка чатов через указанное число минут", hint: "1…525600", initial: "60") { [weak self] value in
                guard let self, Tools.enabled(id), !self.context.isFrozen, self.context.account.peerId == account,
                      let deadline = ayuSubscriptionDeadline(value, now: Int(Date().timeIntervalSince1970)) else { return }
                Tools.save(String(deadline), id, account, peer.id)
            }
        case "custom_emoji_nick":
            guard data.isContact, case .user = peer, peer.id != account else { return }
            let save: (String?) -> Void = { [weak self] value in
                guard let self, Tools.enabled(id), self.data?.isContact == true, self.data?.peer?.id == peer.id,
                      self.context.account.peerId == account else { return }
                Tools.save(value, id, account, peer.id)
            }
            let alert = UIAlertController(title: "Эмодзи контакта на этом устройстве", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Выбрать эмодзи", style: .default) { [weak self] _ in
                guard let self, Tools.enabled(id), let host = self.controller else { return }
                let selected = Tools.nicknameBadge(account, peer.id)?.fileId
                var selection = Set<EngineMedia.Id>()
                if let selected { selection.insert(EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: selected)) }
                let picker = EmojiStatusSelectionController(
                    context: self.context,
                    mode: .backgroundSelection(completion: { file in
                        guard let file, file.fileId.id > 0 else { return }
                        save(String(file.fileId.id))
                    }),
                    sourceView: self.headerNode.titleNodeContainer.view,
                    emojiContent: EmojiPagerContentComponent.emojiInputData(
                        context: self.context, animationCache: self.context.animationCache, animationRenderer: self.context.animationRenderer,
                        isStandalone: false, subject: .emoji, hasTrending: false, topReactionItems: [], areUnicodeEmojiEnabled: false,
                        areCustomEmojiEnabled: true, chatPeerId: peer.id, selectedItems: selection, premiumIfSavedMessages: false
                    ),
                    currentSelection: selected,
                    destinationItemView: { nil }
                )
                self.emojiStatusSelectionController?.dismiss()
                self.emojiStatusSelectionController = picker
                host.present(picker, in: .window(.root))
            })
            alert.addTextField { field in
                field.placeholder = "ID эмодзи"
                field.keyboardType = .numberPad
                field.text = current
            }
            alert.addAction(UIAlertAction(title: "Применить ID", style: .default) { [weak alert] _ in
                guard let text = alert?.textFields?.first?.text, let fileId = ayuEmojiFileId(text) else { return }
                save(String(fileId))
            })
            if current != nil {
                alert.addAction(UIAlertAction(title: "Сбросить", style: .destructive) { _ in save(nil) })
            }
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            host.present(alert, animated: true)
        case "x_pins", "hidethechat":
            Tools.save(current == nil ? String(Int(Date().timeIntervalSince1970 * 1000)) : nil, id, account, peer.id)
        case "local_contact_override":
            Tools.input(host, title: "Имя на этом устройстве", hint: "Очистите для сброса", initial: current ?? "") { value in
                Tools.save(ayuProfileName(value), id, account, peer.id)
            }
        case "contact_time":
            let list = AyuProfileList("Часовой пояс")
            let now = Date()
            let clock = DateFormatter()
            clock.dateFormat = "HH:mm · ZZZZ"
            list.rows = TimeZone.knownTimeZoneIdentifiers.sorted().map { zone in
                let tz = TimeZone(identifier: zone)
                clock.timeZone = tz
                let detail = clock.string(from: now) + " · " + (tz?.localizedName(for: .generic, locale: .current) ?? "")
                return .init(zone, detail, action: { [weak list] in
                    guard Tools.enabled(id) else { return }
                    Tools.save(zone, id, account, peer.id)
                    list?.navigationController?.dismiss(animated: true)
                })
            }
            list.button("Сбросить") { [weak list] in
                guard Tools.enabled(id) else { return }
                Tools.save(nil, id, account, peer.id)
                list?.navigationController?.dismiss(animated: true)
            }
            list.show(host)
        case "user_info_saver":
            let key = Tools.key(id, account, peer.id)
            let info = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            let text = info.sorted { $0.key < $1.key }.map { "\($0.key) — \($0.value)" }.joined(separator: "\n")
            Tools.message(host, "Последние доступные сведения", text)
        case "contact_self_name":
            self.ayuPublicName(peer)
        case "profile_info":
            self.ayuProfileSummary(peer, data: data)
        case "channel_inspector": self.ayuInspectChat(peer, data: data)
        case "channelstats": self.ayuChannelStats(peer)
        case "participants_channels": self.ayuParticipantChannels(peer)
        case "profile_photo_remover": if peer.id == account { self.ayuPhotos() }
        case "status_adder": if peer.id == account, case let .user(user) = peer { self.ayuStatuses(user) }
        case "gift_stats": if let gifts = data.profileGiftsContext { self.ayuGiftStats(gifts) }
        default: break
        }
    }

    private func ayuPublicName(_ peer: EnginePeer) {
        guard let host = self.controller, let username = peer.addressName, !username.isEmpty, username.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return }
        let prompt = UIAlertController(title: "Публичное имя", message: "Загрузить публичную страницу t.me/\(username)?", preferredStyle: .alert)
        prompt.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        prompt.addAction(UIAlertAction(title: "Загрузить", style: .default) { [weak self] _ in
            guard let self, let url = URL(string: "https://t.me/\(username)") else { return }
            let session = URLSession(configuration: .ephemeral)
            let task = session.dataTask(with: URLRequest(url: url, timeoutInterval: 12)) { [weak self] data, response, _ in
                var title: String?
                if let data, data.count < 2_000_000, response?.url?.host == "t.me", let html = String(data: data, encoding: .utf8) {
                    title = ayuPublicTitle(html)
                }
                DispatchQueue.main.async { [weak self, title] in
                    guard let self, let host = self.controller, Tools.enabled("contact_self_name"), self.data?.peer?.addressName == username else { return }
                    guard let title else { Tools.message(host, "Имя недоступно", "@" + username, copy: false); return }
                    Tools.save(title, "contact_self_name", self.context.account.peerId, peer.id)
                    Tools.message(host, "@" + username, title)
                }
            }
            self.ayuProfileRequest.set(ActionDisposable { task.cancel(); session.invalidateAndCancel() })
            task.resume()
        })
        host.present(prompt, animated: true)
    }

    private func ayuProfileSummary(_ peer: EnginePeer, data: PeerInfoScreenData) {
        guard let host = self.controller, case let .user(user) = peer else { return }
        let list = AyuProfileList(peer.debugDisplayTitle)
        let cached = data.cachedData as? CachedUserData
        var rows = [AyuProfileList.Row("ID", String(peer.id.id._internalGetInt64Value())), .init("Имя", peer.debugDisplayTitle), .init("Тип", user.botInfo != nil ? "Бот" : (peer.isPremium ? "Premium" : "Пользователь"))]
        if let address = peer.addressName { rows.append(.init("Username", "@" + address)) }
        if let about = cached?.about { rows.append(.init("О себе", about)) }
        if let count = cached?.commonGroupCount { rows.append(.init("Общих групп", String(count))) }
        if let count = cached?.starGiftsCount { rows.append(.init("Подарков", String(count))) }
        list.rows = rows
        list.button("Сравнить") { [weak list, weak self] in
            guard let list, let self else { return }
            Tools.input(list, title: "Сравнить с профилем", hint: "@username") { [weak list] query in
                guard Tools.enabled("profile_info"), !self.context.isFrozen else { return }
                guard let name = ayuProfileQuery(query) else {
                    if let list { Tools.message(list, "Укажите @username или ссылку t.me", query, copy: false) }
                    return
                }
                list?.request.set((self.context.engine.peers.resolvePeerByName(name: name, referrer: nil) |> deliverOnMainQueue).start(next: { [weak list] result in
                    guard let list, Tools.enabled("profile_info"), case let .result(other) = result else { return }
                    guard let other, case let .user(second) = other else { Tools.message(list, "Профиль не найден", query, copy: false); return }
                    func metrics(_ user: TelegramUser) -> String {
                        let names = user.usernames.filter { $0.isActive }.count
                        return "\(user.firstName ?? "") \(user.lastName ?? "")\nАктивных адресов — \(names)\nФото — \(user.photo.isEmpty ? "нет" : "есть")\nPremium — \(user.isPremium ? "да" : "нет")"
                    }
                    Tools.message(list, "Сравнение профилей", metrics(user) + "\n\n" + metrics(second))
                }))
            }
        }
        list.show(host)
    }

    private func ayuStatuses(_ user: TelegramUser) {
        guard let host = self.controller else { return }
        let key = Tools.key("status_adder", user.id, user.id)
        let previous = UserDefaults.standard.dictionary(forKey: key) as? [String: String]
        let original = previous?["applied"] == user.firstName ? previous?["base"] ?? "" : user.firstName ?? ""
        let format = Tools.text("status_adder", "name_format", "{status} {name}")
        let list = AyuProfileList("Статус в имени")
        let apply: (String) -> Void = { [weak self, weak list] status in
            guard let self, let list else { return }
            let name = ayuStatusName(original, status: status, format: format)
            guard !name.isEmpty, name.count <= 64 else { Tools.message(list, "Имя должно содержать от 1 до 64 символов", name, copy: false); return }
            let confirm = UIAlertController(title: "Изменить публичное имя?", message: name + " " + (user.lastName ?? ""), preferredStyle: .alert)
            confirm.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            confirm.addAction(UIAlertAction(title: "Изменить", style: .default) { [weak self, weak list] _ in
                guard let self, Tools.enabled("status_adder") else { return }
                UserDefaults.standard.set(["base": original, "applied": name], forKey: key)
                let _ = self.context.engine.accountData.updateAccountPeerName(firstName: name, lastName: user.lastName ?? "").startStandalone()
                list?.navigationController?.dismiss(animated: true)
            })
            list.present(confirm, animated: true)
        }
        let templates = Tools.text("status_adder", "templates", "Занят|На связи|Сплю").split { $0 == "|" || $0.isNewline }
        list.rows = templates.map { value in .init(String(value), action: { apply(String(value)) }) } + [.init("Убрать статус", original, action: { apply("") })]
        list.button("Свой") { [weak list] in
            guard let list else { return }
            Tools.input(list, title: "Новый статус", hint: "Текст", submit: apply)
        }
        list.show(host)
    }
}

#if targetEnvironment(simulator)
@MainActor public func ayuProfileBehaviorProbe() -> [String: Bool] {
    let now = Date(timeIntervalSince1970: 1704067200)
    let clock = ayuContactClock(zone: "Asia/Kathmandu", now: now, lastSeen: nil)
    let color = ayuResolvedProfileColor("#80112233", fallback: 0)
    let fields = ayuSavedFields(["Регистрация": "2024"], country: " US ", registration: " ", nameChanged: nil, photoChanged: nil)
    let account = EnginePeer.Id(1)
    let chat = EnginePeer.Id(2)
    let message = EngineMessage.Id(peerId: chat, namespace: Namespaces.Message.Cloud, id: 10)
    let second = EngineMessage.Id(peerId: chat, namespace: Namespaces.Message.Cloud, id: 11)
    let ids = [message, second]
    let rows = [AyuProfileList.Row("Текст", "вчера"), AyuProfileList.Row("Текст", "сегодня")]
    let selected = ayuWipeSelection(ids, indices: AyuProfileList.matchingIndices(rows, query: "сегодня ТЕКСТ"))
    var check = AyuWipeCheck(ids)
    check.apply([[message]])
    check.apply([nil, []])
    let partial = check.unavailable == 1 && check.pending == [second]
    check.apply([[second]])
    var result = [
        "user_info_saver": fields == ["Страна номера": "US", "Регистрация": "2024"],
        "temp_sub": ayuSubscriptionDeadline(" 60 ", now: 100) == 3700 && ayuSubscriptionDeadline("525601", now: 100) == nil,
        "QPSwipe": selected == [second] && partial && check.unavailable == 2 && check.pending.isEmpty
            && ayuWipeSelection(ids, indices: [0, 0, -1, 2]) == [message] && ayuWipeSelection(ids, indices: []).isEmpty
            && ayuOwnCloudMessage(author: account, account: account, chat: chat, id: message, incoming: false)
            && !ayuOwnCloudMessage(author: account, account: account, chat: chat, id: message, incoming: true)
            && !ayuOwnCloudMessage(author: chat, account: account, chat: chat, id: message, incoming: false),
        "profile_photo_remover": AyuPhotoList.removalOrder(selected: [1, 4, 0], count: 5) == [4, 1, 0] && AyuPhotoList.removalOrder(selected: [2, 5], count: 5) == nil,
        "profile_info": ayuProfileQuery(" https://t.me/User_42/ ") == "User_42" && ayuProfileQuery("@name") == "name" && ayuProfileQuery("t.me/a/42") == nil,
        "custom_emoji_nick": ayuEmojiFileId(" 9007199254740993 ") == 9007199254740993 && ayuEmojiFileId("-1") == nil && ayuEmojiFileId("9223372036854775808") == nil,
        "ProfileForge": AyuColorInspector.hex(color, traits: UITraitCollection()) == "#80112233",
        "contact_time": Tools.ContactClock.behaviorProbe() && clock != nil && clock != ayuContactClock(zone: "UTC", now: now, lastSeen: nil) && clock != ayuContactClock(zone: "Asia/Kathmandu", now: now, lastSeen: now) && ayuContactClock(zone: "Invalid/Zone", now: now, lastSeen: nil) == nil,
        "contact_self_name": ayuPublicTitle(#"<meta property="og:title" content="A &amp; B">"#) == "A & B" && ayuPublicTitle(#"<meta property="og:title" content="Telegram: Contact">"#) == nil,
        "local_contact_override": ayuProfileName("  A\n B  ") == "A B" && ayuProfileName(String(repeating: "x", count: 100)).count == 96,
        "status_adder": ayuStatusName("A{status}", status: "B", format: "{status} {name}") == "B A{status}" && ayuStatusName("A", status: "", format: "{status}") == "A"
    ]
    result.merge(ayuReportBehaviorProbe()) { $0 && $1 }
    result["profile_wallpaper"] = AyuProfileWallpaper.behaviorProbe()
    result[AyuSplitMediaTabs.plugin] = AyuSplitMediaTabs.behaviorProbe()
    result["IPhonePeek"] = AyuMediaPeek.behaviorProbe()
    return result
}
#endif
