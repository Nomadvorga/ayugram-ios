import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import ChatPresentationInterfaceState
import ChatInterfaceState
import ChatControllerInteraction
import ContextUI
import LocalAuthentication

private enum AyuHistorySelection {
    static func pin(_ value: Int, peer: PeerId) -> MessageId? {
        guard let id = Int32(exactly: value), id > 0 else { return nil }
        return MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: id)
    }

    static func dated(_ messages: [Message], range: AyuHistoryQuery) -> [Message] {
        messages.filter { $0.timestamp >= (range.minDate ?? 0) && $0.timestamp < (range.maxDate ?? .max) }
    }

    static func counts(_ messages: [Message]) -> [(PeerId, Int)] {
        var counts: [PeerId: Int] = [:]
        for message in messages {
            if let peer = message.author?.id { counts[peer, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }.sorted { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0.toInt64() < rhs.0.toInt64() }
            return lhs.1 > rhs.1
        }
    }

    static func recent(_ messages: [Message], account: PeerId, count: Int) -> [Message] {
        Array(own(messages, account: account).prefix(max(0, count)))
    }

    static func tags(_ input: String) -> [String] {
        var seen = Set<String>()
        return input.split(whereSeparator: { $0 == "," || $0 == "|" }).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func own(_ messages: [Message], account: PeerId, since: Int32 = 0) -> [Message] {
        messages.filter { $0.author?.id == account && !$0.flags.contains(.Incoming) && $0.timestamp >= since }
    }

    static func duplicates(_ messages: [Message]) -> [Message] {
        var seen = Set<String>()
        return messages.sorted { $0.index < $1.index }.filter { message in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, message.media.isEmpty, message.attributes.isEmpty else { return false }
            return !seen.insert(text).inserted
        }.reversed()
    }

    static func matching(_ messages: [Message], terms: [String]) -> [Message] {
        messages.filter { message in terms.contains { message.text.localizedCaseInsensitiveContains($0) } }
    }

    static func service(_ messages: [Message]) -> [Message] {
        messages.filter { message in
            guard let action = message.media.first as? TelegramMediaAction else { return false }
            switch action.action {
            case .addedMembers, .removedMembers, .joinedByRequest, .joinedByLink, .titleUpdated, .photoUpdated, .pinnedMessageUpdated: return true
            default: return false
            }
        }
    }

    static func unanswered(_ messages: [Message]) -> [Message] {
        var authors = Set<PeerId>()
        return messages.prefix(while: { $0.flags.contains(.Incoming) }).filter { message in
            guard let author = message.author else { return false }
            return authors.insert(author.id).inserted
        }
    }

    static func streak(_ messages: [Message], now: Date) -> Int {
        let cal = Calendar.current
        let days = Dictionary(grouping: messages) { cal.startOfDay(for: Date(timeIntervalSince1970: Double($0.timestamp))) }
        var date = cal.startOfDay(for: now)
        var count = 0
        while let day = days[date], Set(day.map { $0.flags.contains(.Incoming) }).count == 2, let previous = cal.date(byAdding: .day, value: -1, to: date) {
            count += 1
            date = previous
        }
        return count
    }

    static func batches(_ messages: [Message], limit: Int, splitAlbums: Bool) -> [[Message]] {
        var groups: [[Message]] = []
        for m in messages.reversed() {
            if groups.isEmpty || groups.last?.count == limit || (splitAlbums && m.groupingKey != groups.last?.last?.groupingKey) { groups.append([]) }
            groups[groups.count - 1].append(m)
        }
        return groups
    }
}

#if targetEnvironment(simulator)
func ayuScanFixture(_ number: Int32) -> Message {
    let peer = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(17))
    let id = MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: number)
    return Message(stableId: UInt32(number), stableVersion: 0, id: id, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 1709208000 + number, flags: [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: number.isMultiple(of: 2) ? "тест \(number) 👋" : "\(number) SEARCH", attributes: [], media: [], peers: SimpleDictionary<PeerId, Peer>(), associatedMessages: SimpleDictionary<MessageId, Message>(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
}

@MainActor func ayuHistoryBehaviorProbe() -> [String: Bool] {
    var checks: [String: Bool] = [:]
    func user(_ id: Int64) -> TelegramUser {
        TelegramUser(id: PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(id)), accessHash: nil, firstName: "Probe", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }
    let sender = user(17)
    let me = user(19)
    let peer = sender.id
    let base: Int32 = 1709208000
    func item(_ id: Int32, _ text: String, outgoing: Bool = false, action: TelegramMediaActionType? = nil, chat: PeerId? = nil, album: Int64? = nil, group: TelegramGroup? = nil) -> Message {
        let media: [Media] = action.map { [TelegramMediaAction(action: $0)] } ?? []
        var peers = SimpleDictionary<PeerId, Peer>()
        if let group { peers[group.id] = group }
        return Message(stableId: UInt32(id), stableVersion: 0, id: MessageId(peerId: group?.id ?? chat ?? peer, namespace: Namespaces.Message.Cloud, id: id), globallyUniqueId: nil, groupingKey: album, groupInfo: nil, threadId: nil, timestamp: base + id, flags: outgoing ? [] : [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: outgoing ? me : sender, text: text, attributes: [], media: media, peers: peers, associatedMessages: SimpleDictionary<MessageId, Message>(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }
    let first = item(1, "alpha")
    let mine = item(2, "beta", outgoing: true)
    let reply = item(3, "alpha")
    let last = item(4, "gamma")
    let other = item(5, "alpha", chat: me.id)
    let service = item(6, "", action: .joinedByRequest)
    let entries = [last, reply, mine, first]
    let recent = AyuNativeChatState.visiting(peer, title: "updated", in: [(me.id, "second"), (peer, "old")])
    checks["chat_glide"] = recent.map { $0.0 } == [peer, me.id] && recent.first?.1 == "updated"
    checks["channel_autoread"] = AyuNativeChatState.nextRead(last.id, after: first.id) && !AyuNativeChatState.nextRead(first.id, after: last.id) && !AyuNativeChatState.nextRead(last.id, after: last.id)
    checks["local_pin"] = AyuHistorySelection.pin(4, peer: peer) == last.id && AyuHistorySelection.pin(0, peer: peer) == nil && AyuHistorySelection.pin(Int.max, peer: peer) == nil
    checks["auto_scroll"] = AyuChatTools.distance(elapsed: 1, speed: 30) == 45 && AyuChatTools.distance(elapsed: -1, speed: 3) == 0 && AyuChatTools.distance(elapsed: 0.025, speed: 4) == 3
    checks["quick_back"] = AyuChatTools.backIndex(mode: 1, depth: 4) == 1 && AyuChatTools.backIndex(mode: 1, depth: 3) == 0 && AyuChatTools.backIndex(mode: 0, depth: 5) == 0
    let avatar = AyuProfileTools.messageAvatarFrame(side: 34, size: 16, x: 48, y: -48)
    let marker = AyuProfileTools.onlineMarkerFrame(diameter: avatar.width)
    checks["mini_avatar"] = avatar == CGRect(x: 18, y: 0, width: 16, height: 16)
        && marker == CGRect(x: 10, y: 10, width: 6, height: 6)
        && AyuProfileTools.messageAvatarFrame(side: 34, size: 50, x: -48, y: 48) == CGRect(x: 0, y: 0, width: 34, height: 34)
        && AyuProfileTools.messageAvatarFrame(side: 34, size: 0, x: 0, y: 0).isEmpty
    let members = ayuUniqueSenders([.user(me), .user(sender), .user(sender)], excluding: [.user(me)])
    checks["advanced_chat_search"] = ayuSenderQuery("  @example \n") == "example" && members.map { $0.id } == [peer]
    let multi = AyuHistoryQuery(" alpha :: ::gamma::Alpha ", separator: "::", start: "", end: "")
    let merged = multi?.merge([[first, reply, other], [last, reply, mine]], peer: peer, author: peer, seen: [first.id])
    checks["search_plus"] = multi?.terms == ["alpha", "gamma"] && merged?.map { $0.id } == [last.id, reply.id] && AyuHistoryQuery("a|b|c|d|e|f|g|h|i", separator: "", start: "", end: "") == nil
    let advanced = AyuHistoryQuery("a|b", separator: nil, start: "2024-02-29", end: "2024-02-29")
    if let advanced, let start = advanced.minDate, let end = advanced.maxDate {
        let expected = SearchMessagesLocation.peer(peerId: peer, fromId: me.id, tags: .file, reactions: nil, threadId: 13, minDate: start - 1, maxDate: end)
        checks["advanced_search"] = advanced.terms == ["a|b"] && start < end && advanced.location(peer: peer, thread: 13, author: me.id, tags: .file) == expected && AyuHistoryQuery("", separator: nil, start: "2025-02-29", end: "") == nil
    } else { checks["advanced_search"] = false }
    let period = AyuHistoryQuery("", separator: nil, start: "2024-02-28", end: "2024-03-01")
    checks["dchat_cleaner"] = period.map { AyuHistorySelection.dated([first, item(500000, "older")], range: $0).map { $0.id } } == [first.id]
    checks["message_cleaner"] = AyuHistorySelection.own(entries, account: me.id).map { $0.id } == [mine.id]
    let newer = item(7, "delta", outgoing: true)
    checks["del_my_msgs"] = AyuHistorySelection.own([newer] + entries, account: me.id, since: base + 3).map { $0.id } == [newer.id]
    checks["msgsDeleter"] = AyuHistorySelection.recent([newer] + entries, account: me.id, count: 1).map { $0.id } == [newer.id]
    checks["service_cleaner"] = AyuHistorySelection.service([service, first, item(8, "", action: .historyScreenshot)]).map { $0.id } == [service.id]
    checks["saved_cleaner_ultimate"] = AyuHistorySelection.duplicates(entries).map { $0.id } == [reply.id]
    checks["message_filter_cleaner"] = AyuHistorySelection.matching(entries, terms: ["ALP"]).map { $0.id } == [reply.id, first.id]
    checks["message_tags"] = AyuHistorySelection.tags(" news,News | чтение ||") == ["news", "чтение"] && AyuHistorySelection.tags(" , ").isEmpty
    checks["owed_plugin"] = AyuHistorySelection.unanswered(entries).map { $0.id } == [last.id] && AyuHistorySelection.unanswered([mine, reply]).isEmpty
    let now = Date(timeIntervalSince1970: Double(last.timestamp))
    checks["tg-streaks"] = AyuHistorySelection.streak(entries, now: now) == 1 && AyuHistorySelection.streak([last], now: now) == 0
    let counts = AyuHistorySelection.counts(entries)
    checks["chat_stats"] = counts.first?.0 == sender.id && counts.first?.1 == 3 && counts.last?.1 == 1
    let grouped = AyuHistorySelection.batches([item(8, "", album: 8), item(7, "", album: 8), first], limit: 5, splitAlbums: true)
    checks["split_forwards"] = grouped.map { $0.count } == [1, 2] && grouped.last?.first?.id.id == 7
    let large = (1...101).map { item(Int32($0), "x") }
    checks["zwyNoForwardLimit"] = AyuHistorySelection.batches(large, limit: 100, splitAlbums: false).map { $0.count } == [100, 1]

    // Exercise the same combined filter as the history node, restoring every touched option.
    let account: Int64 = -901735
    let defaults = UserDefaults.standard
    let plugins = AyuHistoryRules.plugins + ["KWFilter", "spam_collapse"]
    let author = String(peer.toInt64())
    let settings: [String: Any] = [
        "ayu.chat.shadow_ban.\(account)": [author], "ayu.chat.shadow_ban.words.\(account)": [String](),
        "ayu.chat.mute_ls.\(account)": [author], "ayu.chat.local_chat_cleaner.\(account)": [author: 2],
        AyuChatOption.key("KWFilter.keywords_list"): "GAMMA", AyuChatOption.key("KWFilter.case_insensitive"): true,
        AyuChatOption.key("KWFilter.filter_own_messages"): false, AyuChatOption.key("protect_filter.keywords"): "BETA|GAMMA",
        AyuChatOption.key("antispam.count"): 3, AyuChatOption.key("spam_collapse.min_count"): 3
    ]
    let noticeOptions = AyuSystemNoticeFilter.scopes + AyuSystemNoticeFilter.events
    func noticeKey(_ option: String) -> String { AyuChatOption.key("hide_system_notifications." + option) }
    let keys = Array(settings.keys) + plugins.map(AyuChatOption.key) + noticeOptions.map(noticeKey)
    let saved = keys.map { ($0, defaults.object(forKey: $0)) }
    defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
    for (key, value) in settings { defaults.set(value, forKey: key) }
    for plugin in plugins { defaults.set(false, forKey: AyuChatOption.key(plugin)) }
    func check(_ plugin: String, _ messages: [Message], _ expected: [Message]) {
        let key = AyuChatOption.key(plugin)
        defaults.set(true, forKey: key)
        let hidden = ayuFilteredMessageIds(account: account, messages)
        defaults.set(false, forKey: key)
        checks[plugin] = hidden == Set(expected.map { $0.id }) && ayuFilteredMessageIds(account: account, messages).isEmpty
    }
    check("KWFilter", entries, [last])
    check("protect_filter", entries, [last])
    func groupNotice(_ id: Int32, role: TelegramGroupRole) -> Message {
        let groupId = PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(Int64(id)))
        let group = TelegramGroup(id: groupId, title: "Probe", photo: [], participantCount: 2, role: role, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: base, version: 1)
        return item(id, "", action: .joinedByRequest, group: group)
    }
    let inGroup = groupNotice(31, role: .member)
    let asOwner = groupNotice(32, role: .creator(rank: nil))
    let unknown = item(33, "", action: .joinedByRequest, chat: me.id)
    let pin = item(34, "", action: .pinnedMessageUpdated)
    let notices = [service, first, item(9, "", action: .historyScreenshot), inGroup, asOwner, unknown, pin]
    func noticeCheck(_ options: Set<String>, _ expected: [Message]) -> Bool {
        for key in noticeOptions { defaults.set(options.contains(key), forKey: noticeKey(key)) }
        check("hide_system_notifications", notices, expected)
        return checks["hide_system_notifications"] == true
    }
    let noticeChecks = [noticeCheck([], []), noticeCheck(["hide_join"], []), noticeCheck(["hide_in_private"], []),
                        noticeCheck(["hide_in_private", "hide_join"], [service]), noticeCheck(["hide_in_private", "hide_pin"], [pin]),
                        noticeCheck(["hide_in_admin_groups", "hide_join"], [asOwner]), noticeCheck(["hide_in_groups", "hide_join"], [inGroup, asOwner]),
                        noticeCheck(["hide_in_unknown", "hide_join"], [unknown]), noticeCheck(Set(noticeOptions), [service, inGroup, asOwner, unknown, pin])]
    checks["hide_system_notifications"] = !noticeChecks.contains(false)
    check("shadow_ban", [first, mine, other], [first, other])
    check("mute_ls", [first, mine, other], [first])
    check("local_chat_cleaner", entries, [mine, first])
    check("antispam", [first, reply, last, item(20, "alpha")], [reply, last])
    let echo = item(10, "alpha")
    check("spam_collapse", [first, reply, echo, last], [reply, echo])
    defaults.set(true, forKey: AyuChatOption.key("spam_collapse"))
    let filter = AyuHistoryFilter(account: account)
    let scan = AyuLocalSummary(query: "X")
    func collect(_ message: Message, _ hidden: Bool) {
        if !hidden { scan.add(message, cached: { _ in false }) }
    }
    for page in [Array(large.prefix(2)), Array(large[2..<66]), Array(large.suffix(35)), [first, reply]] {
        for message in page { filter.append(message, emit: collect) }
    }
    filter.finish(emit: collect)
    checks["local_db_analysis"] = scan.total == 3 && scan.matches == 1 && scan.hits.first?.0 == large.first?.id
        && scan.rows(mode: 1).count == 1 && scan.rows(mode: 0).isEmpty && AyuLocalSummary.probe()
    return checks
}
#endif

private struct AyuHistoryQuery {
    let terms: [String]
    let minDate: Int32?
    let maxDate: Int32?

    init?(_ text: String, separator: String?, start: String, end: String) {
        let delimiter = separator?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = separator == nil ? [text] : text.components(separatedBy: delimiter.isEmpty ? "|" : delimiter)
        var unique = Set<String>()
        let values = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && unique.insert($0.lowercased()).inserted }
        guard values.count <= 8 else { return nil }
        terms = values.isEmpty ? [""] : values

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"
        func bound(_ value: String, nextDay: Bool) -> Int32? {
            guard let date = format.date(from: value), format.string(from: date) == value,
                  let day = calendar.date(byAdding: .day, value: nextDay ? 1 : 0, to: date), day.timeIntervalSince1970 > 0 else { return nil }
            return Int32(exactly: day.timeIntervalSince1970)
        }
        minDate = bound(start, nextDay: false)
        maxDate = bound(end, nextDay: true)
        guard (start.isEmpty || minDate != nil), (end.isEmpty || maxDate != nil), (minDate ?? 0) < (maxDate ?? .max) else { return nil }
    }

    func location(peer: PeerId, thread: Int64?, author: PeerId?, tags: MessageTags?) -> SearchMessagesLocation {
        .peer(peerId: peer, fromId: author, tags: tags, reactions: nil, threadId: thread, minDate: minDate.map { $0 - 1 }, maxDate: maxDate)
    }

    func merge(_ pages: [[Message]], peer: PeerId, author: PeerId?, seen: Set<MessageId>) -> [Message] {
        var ids = seen
        return pages.joined().filter { message in
            message.id.peerId == peer && message.id.namespace == Namespaces.Message.Cloud &&
            (author == nil || message.author?.id == author) && message.timestamp >= (minDate ?? 0) &&
            message.timestamp < (maxDate ?? .max) && ids.insert(message.id).inserted
        }.sorted { $0.index > $1.index }
    }
}

extension ChatControllerImpl {
    var ayuCloudWindow: [Message] {
        self.ayuHistory().filter { $0.id.peerId == self.chatLocation.peerId && $0.id.namespace == Namespaces.Message.Cloud && !($0.media.first is TelegramMediaAction) }
    }

    func ayuNativeMessageMenu(_ message: Message) -> [ContextMenuItem] {
        guard message.id.peerId == self.chatLocation.peerId, message.id.namespace == Namespaces.Message.Cloud else { return [] }
        var actions: [AyuChatAction] = []
        let defaults = UserDefaults.standard
        if self.chatLocation.threadId == nil, self.presentationInterfaceState.subject == nil {
            let key = "ayu.chat.local_chat_cleaner.\(self.context.account.id.int64)"
            actions.append(("local_chat_cleaner", "Скрыть историю чата до этого сообщения включительно", "eye.slash", { chat in
                var values = defaults.dictionary(forKey: key) ?? [:]
                values[String(message.id.peerId.toInt64())] = Int(message.id.id)
                defaults.set(values, forKey: key)
                chat.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
            }))
        }
        if AyuChatOption.enabled("message_tags") {
            let key = "ayu.chat.message_tags." + self.ayuScope
            let index = String(message.id.id)
            let tags = defaults.dictionary(forKey: key)?[index] as? [String] ?? []
            actions.append(("message_tags", "Метки через запятую", "tag", { chat in
                let scope = chat.ayuScope
                chat.ayuAsk("Метки · очистить для удаления", initial: tags.joined(separator: ", ")) { [weak chat] value in
                    guard chat?.ayuScope == scope, AyuChatOption.enabled("message_tags") else { return }
                    var values = defaults.dictionary(forKey: key) ?? [:]
                    let updated = AyuHistorySelection.tags(value)
                    if updated.isEmpty { values.removeValue(forKey: index) } else { values[index] = updated }
                    defaults.set(values, forKey: key)
                }
            }))
        }
        if let author = message.author {
            for id in ["search_plus", "advanced_search"] where AyuChatOption.enabled(id) {
                actions.append((id, (id == "search_plus" ? "Search+" : "Поиск") + " · " + author.debugDisplayTitle, "magnifyingglass", { chat in
                    chat.ayuHistorySearch(id, author: author.id)
                }))
            }
        }
        if message.flags.contains(.Incoming), let author = message.author, author.id.namespace == Namespaces.Peer.CloudUser {
            for id in ["mute_ls", "shadow_ban"] where AyuChatOption.enabled(id) && (id != "mute_ls" || message.id.peerId == author.id) {
                let key = "ayu.chat.\(id).\(self.context.account.id.int64)"
                actions.append((id, id == "mute_ls" ? "Скрыть входящие в ЛС" : "Скрыть автора во всех чатах", "eye.slash", { chat in
                    var list = Set(defaults.stringArray(forKey: key) ?? [])
                    list.insert(String(author.id.toInt64()))
                    defaults.set(Array(list), forKey: key)
                    chat.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
                }))
            }
            if author.id == message.id.peerId {
                actions.append(("mute_person", "Уведомления собеседника", "bell.slash", { chat in
                    chat.ayuChoices(author.debugDisplayTitle, rows: [("Отключить", Int32.max), ("На час", Int32(3600)), ("Включить", Int32(0))].map { name, interval in
                        (name, { [weak chat] in
                            guard let chat, AyuChatOption.enabled("mute_person"), !chat.context.isFrozen else { return }
                            let _ = chat.context.engine.peers.updatePeerMuteSetting(peerId: author.id, threadId: nil, muteInterval: interval).startStandalone()
                        })
                    })
                }))
            }
        }
        actions.append(("local_pin", "Закрепить на устройстве", "pin", { chat in
            defaults.set(Int(message.id.id), forKey: "ayu.chat.pin." + chat.ayuScope)
        }))
        if self.ayuMayCopy(message) {
            actions += self.ayuNativeFileItems(message)
            actions += self.ayuNativeTextItems(message)
        }
        return actions.compactMap { id, label, image, action in
            guard AyuChatOption.enabled(id) else { return nil }
            return self.ayuMenuItem(id, label, image, action: action)
        }
    }

    func ayuNativeActions() -> [AyuChatAction] {
        guard let peer = self.chatLocation.peerId else { return [] }
        let defaults = UserDefaults.standard
        var result = self.ayuNativeComposerActions() + self.ayuVisualActions()
        guard peer.namespace != Namespaces.Peer.SecretChat, self.presentationInterfaceState.subject == nil else { return result }
        result += self.ayuLibraryActions()
        let cutoff = "ayu.chat.local_chat_cleaner.\(self.context.account.id.int64)"
        let peerKey = String(peer.toInt64())
        if AyuChatOption.enabled("local_chat_cleaner"), defaults.dictionary(forKey: cutoff)?[peerKey] != nil {
            result.append(("local_chat_cleaner", "Вернуть скрытую историю", "eye", { chat in
                var values = defaults.dictionary(forKey: cutoff) ?? [:]
                values.removeValue(forKey: peerKey)
                defaults.set(values, forKey: cutoff)
                chat.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
            }))
        }
        result.append(("shadow_ban", "Скрывать сообщения по фразам", "eye.slash", { chat in
            let key = "ayu.chat.shadow_ban.words.\(chat.context.account.id.int64)"
            chat.ayuAsk("Фразы через | во всех чатах", initial: defaults.stringArray(forKey: key)?.joined(separator: "|") ?? "") { [weak chat] value in
                guard let chat, AyuChatOption.enabled("shadow_ban") else { return }
                defaults.set(AyuHistorySelection.tags(value), forKey: key)
                chat.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
            }
        }))
        result.append(("message_tags", "Метки сообщений", "tag", { chat in
            let scope = chat.ayuScope
            let tags = defaults.dictionary(forKey: "ayu.chat.message_tags." + scope) as? [String: [String]] ?? [:]
            let names = Set(tags.values.flatMap { $0 }).sorted()
            chat.ayuChoices("Метки (\(names.count))", rows: names.map { name in
                (name, { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("message_tags") else { return }
                    let ids = tags.compactMap { $0.value.contains(name) ? Int32($0.key) : nil }.sorted(by: >)
                    chat.ayuChoices(name, rows: ids.map { id in
                        ("#\(id)", { [weak chat] in
                            guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("message_tags") else { return }
                            chat.ayuJump(MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: id))
                        })
                    })
                })
            })
        }))
        for id in ["search_plus", "advanced_search"] where AyuChatOption.enabled(id) {
            result.append((id, id == "search_plus" ? "Search+ в этом чате" : "Поиск по дате, автору и типу", "magnifyingglass", { chat in
                var authors: [PeerId: String] = [chat.context.account.peerId: "Я"]
                for message in chat.ayuCloudWindow {
                    if let author = message.author, authors[author.id] == nil { authors[author.id] = author.debugDisplayTitle }
                }
                var rows: [(String, () -> Void)] = [("Все авторы", { [weak chat] in chat?.ayuHistorySearch(id, author: nil) })]
                for (peer, name) in authors.sorted(by: { $0.value < $1.value }) {
                    rows.append((name, { [weak chat] in chat?.ayuHistorySearch(id, author: peer) }))
                }
                chat.ayuChoices("Автор из загруженной истории", rows: rows)
            }))
        }
        for id in ["passguard", "mnd_swagsafe"] where AyuChatOption.enabled(id) {
            let key = "ayu.chat.\(id).\(self.context.account.id.int64)"
            let name = id == "passguard" ? "PassGuard" : "SwagSafe"
            result.append((id, "\(name) · видимость в списке чатов", "lock", { chat in
                let auth = LAContext()
                guard auth.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
                    chat.ayuChoices("Сначала установите код-пароль iOS")
                    return
                }
                auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Изменить список скрытых чатов") { [weak chat] success, _ in
                    DispatchQueue.main.async {
                        guard success, let chat, chat.viewIfLoaded?.window != nil, chat.chatLocation.peerId == peer, AyuChatOption.enabled(id) else { return }
                        let value = String(peer.toInt64())
                        let hidden = Set(defaults.stringArray(forKey: key) ?? [])
                        func apply(_ values: Set<String>) {
                            guard AyuChatOption.enabled(id) else { return }
                            defaults.set(Array(values), forKey: key)
                            NotificationCenter.default.post(name: Notification.Name("AyuHiddenDialogsChanged"), object: nil)
                        }
                        var rows: [(String, () -> Void)] = [(hidden.contains(value) ? "Показать этот чат" : "Скрыть этот чат", { apply(hidden.symmetricDifference([value])) })]
                        if !hidden.isEmpty { rows.append(("Показать все (\(hidden.count))", { apply([]) })) }
                        chat.ayuChoices(name, message: "Скрывается только строка в списке. Поиск, уведомления и открытие по ссылке доступны. Отключение плагина возвращает чаты.", rows: rows)
                    }
                }
            }))
        }
        for id in ["mute_ls", "shadow_ban"] where AyuChatOption.enabled(id) {
            let key = "ayu.chat.\(id).\(self.context.account.id.int64)"
            if let list = defaults.stringArray(forKey: key), !list.isEmpty {
                result.append((id, id == "mute_ls" ? "Показать ЛС" : "Вернуть автора", "eye", { chat in
                    chat.ayuChoices("Показать сообщения", rows: list.map { value in
                        (value, { [weak chat] in
                            defaults.set(defaults.stringArray(forKey: key)?.filter { $0 != value }, forKey: key)
                            chat?.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
                        })
                    })
                }))
            }
        }
        let pin = "ayu.chat.pin." + self.ayuScope
        if AyuChatOption.enabled("local_pin"), let pinned = AyuHistorySelection.pin(defaults.integer(forKey: pin), peer: peer) {
            result.append(("local_pin", "Локальный закреп #\(pinned.id)", "pin.fill", { chat in
                let scope = chat.ayuScope
                chat.ayuChoices("#\(pinned.id)", rows: [("Перейти", { [weak chat] in
                    guard chat?.ayuScope == scope, AyuChatOption.enabled("local_pin") else { return }
                    chat?.ayuJump(pinned)
                }), ("Открепить", {
                    guard defaults.integer(forKey: pin) == Int(pinned.id), AyuChatOption.enabled("local_pin") else { return }
                    defaults.removeObject(forKey: pin)
                })])
            }))
        }
        if let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, case .broadcast = channel.info, self.chatLocation.threadId == nil {
            let key = "ayu.chat.autoread." + self.ayuScope
            result.append(("channel_autoread", defaults.bool(forKey: key) ? "Отключить автопрочтение" : "Автопрочтение канала", "checkmark.circle", { chat in
                defaults.set(!defaults.bool(forKey: key), forKey: key)
                chat.refreshNativeChat()
            }))
        }
        result.append(("message_cleaner", "Очистить мои сообщения", "trash", { chat in
            chat.ayuBatches(AyuHistorySelection.own(chat.ayuCloudWindow, account: chat.context.account.peerId), plugin: "message_cleaner", deleting: true)
        }))
        result.append(("dchat_cleaner", "Очистить историю за даты", "calendar", { chat in
            let scope = chat.ayuScope
            chat.ayuAsk("Даты включительно · ГГГГ-ММ-ДД / ГГГГ-ММ-ДД") { [weak chat] value in
                guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("dchat_cleaner") else { return }
                let dates = value.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
                guard dates.count == 2, !dates[0].isEmpty, !dates[1].isEmpty, let range = AyuHistoryQuery("", separator: nil, start: dates[0], end: dates[1]) else {
                    chat.ayuChoices("Проверьте диапазон дат")
                    return
                }
                chat.ayuBatches(AyuHistorySelection.dated(chat.ayuCloudWindow, range: range), plugin: "dchat_cleaner", deleting: true)
            }
        }))
        result.append(("del_my_msgs", "Мои сообщения за период", "trash", { chat in
            let scope = chat.ayuScope
            chat.ayuChoices("Загруженная история", rows: [1, 7, 30, 365].map { days in
                ("Последние \(days) дн.", { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("del_my_msgs") else { return }
                    let since = Int32(clamping: Int(Date().timeIntervalSince1970) - days * 86400)
                    chat.ayuBatches(AyuHistorySelection.own(chat.ayuCloudWindow, account: chat.context.account.peerId, since: since), plugin: "del_my_msgs", deleting: true)
                })
            })
        }))
        result.append(("msgsDeleter", "Удалить последние мои сообщения", "trash", { chat in
            let scope = chat.ayuScope
            chat.ayuAsk("Количество сообщений", initial: "10") { [weak chat] input in
                guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("msgsDeleter"), let count = Int(input), count > 0 else { return }
                chat.ayuBatches(AyuHistorySelection.recent(chat.ayuCloudWindow, account: chat.context.account.peerId, count: count), plugin: "msgsDeleter", deleting: true)
            }
        }))
        result.append(("message_filter_cleaner", "Очистить по фразам", "line.3.horizontal.decrease.circle", { chat in
            let scope = chat.ayuScope
            chat.ayuAsk("Фразы через | в загруженной истории") { [weak chat] input in
                guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("message_filter_cleaner") else { return }
                chat.ayuBatches(AyuHistorySelection.matching(chat.ayuCloudWindow, terms: AyuHistorySelection.tags(input)), plugin: "message_filter_cleaner", deleting: true)
            }
        }))
        result.append(("service_cleaner", "Очистить служебные сообщения", "trash", { chat in
            let cloud = chat.ayuHistory().filter { $0.id.peerId == peer && $0.id.namespace == Namespaces.Message.Cloud }
            chat.ayuBatches(AyuHistorySelection.service(cloud), plugin: "service_cleaner", deleting: true)
        }))
        if peer == self.context.account.peerId {
            result.append(("saved_cleaner_ultimate", "Повторы текста в Избранном", "doc.on.doc", { chat in
                chat.ayuBatches(AyuHistorySelection.duplicates(chat.ayuCloudWindow), plugin: "saved_cleaner_ultimate", deleting: true)
            }))
        }
        result.append(("zwyNoForwardLimit", "Переслать или удалить партиями", "square.stack", { chat in
            chat.ayuChoices("Загруженная история", rows: [("Переслать", { [weak chat] in
                guard let chat else { return }
                chat.ayuBatches(chat.ayuCloudWindow.filter(chat.ayuMayCopy), plugin: "zwyNoForwardLimit", deleting: false)
            }), ("Удалить", { [weak chat] in
                guard let chat else { return }
                chat.ayuBatches(chat.ayuCloudWindow, plugin: "zwyNoForwardLimit", deleting: true)
            })])
        }))
        result.append(("split_forwards", "Переслать с разделением", "rectangle.split.3x1", { chat in
            chat.ayuBatches(chat.ayuCloudWindow.filter(chat.ayuMayCopy), plugin: "split_forwards", deleting: false)
        }))
        result.append(("chat_stats", "Активность авторов", "chart.bar", { chat in
            let messages = chat.ayuCloudWindow
            let counts = AyuHistorySelection.counts(messages)
            let scope = chat.ayuScope
            chat.ayuChoices("Загруженная история · \(messages.count)", rows: counts.map { id, count in
                let author = messages.first(where: { $0.author?.id == id })?.author?.debugDisplayTitle ?? ""
                return ("\(author) · \(count)", { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("chat_stats") else { return }
                    chat.ayuShowMessages(author, messages.filter { $0.author?.id == id })
                })
            })
        }))
        result.append(("local_db_analysis", "Анализ локальной истории", "chart.bar", { chat in
            chat.ayuLocalDB("scan", insert: nil)
        }))
        result.append(("owed_plugin", "Кому я не ответил", "arrowshape.turn.up.left", { chat in
            let latest = AyuHistorySelection.unanswered(chat.ayuCloudWindow)
            chat.ayuShowMessages("После моего последнего ответа: \(latest.count)", latest)
        }))
        result.append(("tg-streaks", "Серия общения", "flame", { chat in
            let count = AyuHistorySelection.streak(chat.ayuCloudWindow, now: Date())
            chat.ayuChoices("Дней взаимного общения подряд: \(count)", message: "С сегодняшнего дня в загруженной истории")
        }))
        return result
    }

    private func ayuHistorySearch(_ plugin: String, author: PeerId?) {
        guard let peer = self.chatLocation.peerId, peer.namespace != Namespaces.Peer.SecretChat, self.presentationInterfaceState.subject == nil,
              AyuChatOption.enabled(plugin), let root = self.viewIfLoaded?.window?.rootViewController else { return }
        let scope = self.ayuScope
        let separator = plugin == "search_plus" ? AyuChatOption.text("search_plus.multi_separator", "|") : nil
        let alert = UIAlertController(title: separator == nil ? "Расширенный поиск" : "Search+", message: separator.map { "До 8 запросов через \($0). Даты включительно." } ?? "Даты включительно", preferredStyle: .alert)
        for hint in ["Текст", "С ГГГГ-ММ-ДД", "По ГГГГ-ММ-ДД"] { alert.addTextField { $0.placeholder = hint } }
        alert.addAction(UIAlertAction(title: self.presentationData.strings.Common_Cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: "Тип сообщения", style: .default) { [weak self, weak alert] _ in
            guard let self, self.ayuScope == scope, let fields = alert?.textFields, fields.count == 3 else { return }
            let values = fields.map { ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let query = AyuHistoryQuery(values[0], separator: separator, start: values[1], end: values[2]) else {
                self.ayuChoices("Проверьте даты и количество запросов")
                return
            }
            let kinds: [(String, MessageTags?)] = [("Все", nil), ("Фото", .photo), ("Видео", .video), ("Документы", .file), ("Музыка", .music), ("Ссылки", .webPage), ("Голосовые и кружки", .voiceOrInstantVideo), ("GIF", .gif)]
            self.ayuChoices("Тип сообщения", rows: kinds.map { title, tags in
                (title, { [weak self] in
                    guard let self, self.ayuScope == scope else { return }
                    let native = self.ayuChatTools.extras.native
                    native.cancelHistorySearch()
                    let location = query.location(peer: peer, thread: self.chatLocation.threadId, author: author, tags: tags)
                    self.ayuHistoryPage(plugin, query: query, location: location, author: author, scope: scope, generation: native.searchGeneration, cursors: nil, seen: [])
                })
            })
        })
        root.present(alert, animated: true)
    }

    private func ayuHistoryPage(_ plugin: String, query: AyuHistoryQuery, location: SearchMessagesLocation, author: PeerId?, scope: String, generation: UUID, cursors: [String: SearchMessagesState]?, seen: Set<MessageId>) {
        let native = self.ayuChatTools.extras.native
        guard let peer = self.chatLocation.peerId, native.searchGeneration == generation, self.ayuScope == scope, !self.context.isFrozen,
              !self.presentationInterfaceState.isNotAccessible, AyuChatOption.enabled(plugin) else { return }
        let requests = query.terms.compactMap { term -> Signal<(String, SearchMessagesResult, SearchMessagesState), NoError>? in
            if cursors != nil && cursors?[term] == nil { return nil }
            return self.context.engine.messages.searchMessages(location: location, query: term, state: cursors?[term], limit: 20)
            |> map { result, state in (term, result, state) }
        }
        guard !requests.isEmpty else { return }
        native.historySearch.set((combineLatest(requests) |> deliverOnMainQueue).start(next: { [weak self, weak native] pages in
            guard let self, native?.searchGeneration == generation, self.ayuScope == scope, self.viewIfLoaded?.window != nil,
                  !self.context.isFrozen, !self.presentationInterfaceState.isNotAccessible, AyuChatOption.enabled(plugin) else { return }
            var next: [String: SearchMessagesState] = [:]
            for (term, result, state) in pages where !result.completed && cursors?[term] != state { next[term] = state }
            let messages = query.merge(pages.map { $0.1.messages }, peer: peer, author: author, seen: seen)
            let hidden = ayuFilteredMessageIds(account: self.context.account.id.int64, messages)
            var rows: [(String, () -> Void)] = []
            for m in messages where !hidden.contains(m.id) {
                let id = m.id
                let label = "#\(id.id) \(m.author?.debugDisplayTitle ?? "") " + (self.ayuMayCopy(m) ? String(m.text.prefix(42)) : "")
                rows.append((label, { [weak self, weak native] in
                    guard let self, self.ayuScope == scope, native?.searchGeneration == generation, AyuChatOption.enabled(plugin) else { return }
                    self.ayuJump(id)
                }))
            }
            if !next.isEmpty {
                let visited = seen.union(messages.map { $0.id })
                rows.append(("Загрузить ещё", { [weak self] in
                    self?.ayuHistoryPage(plugin, query: query, location: location, author: author, scope: scope, generation: generation, cursors: next, seen: visited)
                }))
            }
            self.ayuChoices(rows.isEmpty ? "Совпадений нет" : "Результаты поиска", rows: rows)
        }))
    }

    func ayuShowMessages(_ title: String, _ messages: [Message]) {
        self.ayuChoices(title, rows: messages.prefix(40).map { m in
            let label = "\(m.author?.debugDisplayTitle ?? "") #\(m.id.id) " + (self.ayuMayCopy(m) ? String(m.text.prefix(38)) : "")
            return (label, { [weak self] in self?.ayuJump(m.id) })
        })
    }

    private func ayuBatches(_ messages: [Message], plugin: String, deleting: Bool) {
        let limit = plugin == "split_forwards" ? AyuChatOption.int("split_forwards.size", 5, 1...100) : 100
        let scope = self.ayuScope
        let groups = AyuHistorySelection.batches(messages, limit: limit, splitAlbums: plugin == "split_forwards")
        self.ayuChoices(deleting ? "Удаление · \(messages.count)" : "Пересылка · \(messages.count)", message: "Загруженная история", rows: groups.map { group in
            ("#\(group.first!.id.id) … #\(group.last!.id.id) (\(group.count))", { [weak self] in
                guard let self, self.ayuScope == scope, !self.context.isFrozen, !self.presentationInterfaceState.isNotAccessible, AyuChatOption.enabled(plugin) else { return }
                if deleting { self.interfaceInteraction?.deleteMessages(group, nil, { _ in }) }
                else if group.allSatisfy(self.ayuMayCopy) { self.forwardMessages(messageIds: group.map { $0.id }) }
            })
        })
    }
}
