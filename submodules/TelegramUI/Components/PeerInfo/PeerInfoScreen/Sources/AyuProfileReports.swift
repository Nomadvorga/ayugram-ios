import UIKit
import Display
import AccountContext
import PeerInfoPaneNode
import TelegramCore
import SwiftSignalKit
import TelegramPresentationData

private struct AyuGiftTotals {
    var count = 0
    var stars: Decimal = 0
    var usdCents: Decimal = 0
    var kinds: [Int64: (title: String, count: Int, amount: Decimal)] = [:]

    mutating func record(id: Int64, title: String, stars: Int64 = 0, usdCents: Int64 = 0) {
        self.count += 1
        self.stars += Decimal(stars)
        self.usdCents += Decimal(usdCents)
        let previous = self.kinds[id]
        self.kinds[id] = (title, (previous?.count ?? 0) + 1, (previous?.amount ?? 0) + Decimal(stars) + Decimal(usdCents))
    }

    func description(count: Int, amount: Decimal, collectible: Bool) -> String {
        let value = collectible ? (amount > 0 ? " · ≈ $\(amount / 100)" : "") : " · \(amount) ★"
        return "Подарков — \(count)" + value
    }
}

private struct AyuChannelViews {
    var total = 0
    var count = 0
    var average: Int { total / max(1, count) }

    mutating func record(_ value: Int?) {
        guard let value, value >= 0 else { return }
        total += value
        count += 1
    }
}

private func ayuNextMemberPage(offset: Int32, count: Int, fresh: Int) -> Int32? {
    guard count == 100, fresh > 0, offset <= Int32.max - 100 else { return nil }
    return offset + 100
}

private func ayuNewParticipants<T, Id: Hashable>(_ candidates: [T], excluding previous: Set<Id>, limit: Int, id: (T) -> Id?) -> [T] {
    var seen = previous
    var result: [T] = []
    for candidate in candidates {
        if seen.count >= limit { break }
        if let key = id(candidate), seen.insert(key).inserted { result.append(candidate) }
    }
    return result
}

#if targetEnvironment(simulator)
func ayuReportBehaviorProbe() -> [String: Bool] {
    var total = AyuGiftTotals()
    total.record(id: 7, title: "A", stars: 25)
    total.record(id: 7, title: "A", stars: 15)
    total.record(id: 8, title: "B", stars: 60)
    var views = AyuChannelViews()
    views.record(nil)
    views.record(0)
    views.record(103)
    return [
        "gift_stats": total.count == 3 && total.stars == 100 && total.kinds[7]?.count == 2 && total.kinds[7]?.amount == 40,
        "channelstats": views.total == 103 && views.average == 51 && views.count == 2,
        "channel_inspector": ayuNextMemberPage(offset: 100, count: 100, fresh: 2) == 200 && ayuNextMemberPage(offset: 100, count: 100, fresh: 0) == nil,
        "participants_channels": ayuNewParticipants([1, 0, 3, 3, 2, 4], excluding: [1], limit: 3, id: { $0 == 0 ? nil : $0 }) == [3, 2]
    ]
}
#endif

extension PeerInfoScreenNode {
    private func ayuOpen(_ peer: EnginePeer, from list: AyuProfileList, profile: Bool) {
        list.navigationController?.dismiss(animated: true) { [weak self] in
            guard let self, let nav = self.controller?.navigationController as? NavigationController else { return }
            if profile {
                if let info = self.context.sharedContext.makePeerInfoController(context: self.context, updatedPresentationData: nil, peer: peer, mode: .generic, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) { nav.pushViewController(info) }
            } else {
                self.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: nav, context: self.context, chatLocation: .peer(peer)))
            }
        }
    }

    private func ayuMembers(_ peer: EnginePeer, offset: Int32, limit: Int32) -> Signal<[EnginePeer], NoError> {
        if case .channel = peer {
            return self.context.engine.peers.channelMembers(peerId: peer.id, offset: offset, limit: limit) |> map { members in (members ?? []).map { $0.peer } }
        }
        if let context = self.data?.members?.membersContext {
            return context.state |> filter { state in
                if case .loading(true) = state.dataState { return false }
                return true
            } |> take(1) |> map { state in state.members.dropFirst(Int(offset)).prefix(Int(limit)).map { $0.peer } }
        }
        return .single([])
    }

    func ayuInspectChat(_ peer: EnginePeer, data: PeerInfoScreenData) {
        guard let host = self.controller else { return }
        let list = AyuProfileList(peer.debugDisplayTitle)
        var rows: [AyuProfileList.Row] = [.init("ID", String(peer.id.id._internalGetInt64Value())), .init("Доступ", peer.addressName.map { "https://t.me/" + $0 } ?? "Закрытый")]
        if case let .channel(channel) = peer {
            rows.append(.init("Дата создания", DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(channel.creationDate)), dateStyle: .long, timeStyle: .none)))
            if let cached = data.cachedData as? CachedChannelData {
                if let text = cached.about { rows.append(.init("Описание", text)) }
                let counts = cached.participantsSummary
                for (name, value) in [("Участников", counts.memberCount), ("Администраторов", counts.adminCount), ("Ограничено", counts.bannedCount), ("Исключено", counts.kickedCount)] {
                    if let value { rows.append(.init(name, String(value))) }
                }
            }
        } else if case let .legacyGroup(group) = peer {
            rows.append(.init("Участников", String(group.participantCount)))
        }
        if let linked = data.linkedDiscussionPeer {
            rows.append(.init("Связанный чат", linked.debugDisplayTitle, action: { [weak self, weak list] in
                if let list { self?.ayuOpen(linked, from: list, profile: false) }
            }))
        }
        list.rows = rows
        list.show(host)
        list.button("Фото") { [weak self, weak list] in
            guard let list, let self else { return }
            let photos = AyuPhotoList(context: self.context, peerId: peer.id, removable: false)
            list.navigationController?.pushViewController(photos, animated: true)
        }
        self.ayuInspectorPage(peer, list: list, offset: 0, seen: [])
    }

    private func ayuInspectorPage(_ peer: EnginePeer, list: AyuProfileList, offset: Int32, seen: Set<EnginePeer.Id>) {
        list.request.set((self.ayuMembers(peer, offset: offset, limit: 100) |> deliverOnMainQueue).start(next: { [weak self, weak list] members in
            guard let list, AyuProfileTools.enabled("channel_inspector") else { return }
            var ids = seen
            let fresh = members.filter { ids.insert($0.id).inserted }
            list.rows += fresh.map { member in
                AyuProfileList.Row(member.debugDisplayTitle, member.addressName.map { "@" + $0 } ?? "Участник", action: { [weak self, weak list] in
                    if let list { self?.ayuOpen(member, from: list, profile: true) }
                })
            }
            list.nextPage = nil
            if let next = ayuNextMemberPage(offset: offset, count: members.count, fresh: fresh.count) {
                list.nextPage = { [weak self, weak list, ids] in
                    if let list { self?.ayuInspectorPage(peer, list: list, offset: next, seen: ids) }
                }
            }
        }))
    }

    func ayuParticipantChannels(_ peer: EnginePeer) {
        guard let host = self.controller else { return }
        let list = AyuProfileList("Каналы участников")
        list.show(host)
        let limit = min(200, max(1, AyuProfileTools.integer("participants_channels", "limit", 50)))
        self.ayuParticipantsPage(peer, list: list, limit: limit, offset: 0, cursor: nil, people: [], history: AyuProfileTools.flag("participants_channels", "load_from_history", false))
    }

    private func ayuParticipantsPage(_ peer: EnginePeer, list: AyuProfileList, limit: Int, offset: Int32?, cursor: SearchMessagesState?, people: [EnginePeer], history: Bool) {
        let members = offset.map { self.ayuMembers(peer, offset: $0, limit: 100) } ?? .single([])
        let recent: Signal<(SearchMessagesResult, SearchMessagesState)?, NoError>
        let historyLimit = min(5000, max(1, AyuProfileTools.integer("participants_channels", "history_limit", 100)))
        if history {
            recent = self.context.engine.messages.searchMessages(location: .peer(peerId: peer.id, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "", state: cursor, limit: Int32(min(100, historyLimit))) |> map { Optional($0) }
        } else { recent = .single(nil) }
        let loading = MetaDisposable()
        list.request.set(loading)
        loading.set((combineLatest(members, recent) |> deliverOnMainQueue).start(next: { [weak self, weak list] page, result in
            guard let self, let list, AyuProfileTools.enabled("participants_channels") else { return }
            let seen = Set(people.map { $0.id })
            let authors = result?.0.messages.prefix(historyLimit).compactMap { $0.author.map { EnginePeer($0) } } ?? []
            let users = people + ayuNewParticipants(authors + page, excluding: seen, limit: limit) { person in
                if case let .user(user) = person, user.botInfo == nil { return person.id }
                return nil
            }
            let nextOffset = page.count == 100 && users.count > people.count ? offset.map { $0 + Int32(page.count) } : nil
            let moreHistory = result.map { !$0.0.completed && $0.1 != cursor && $0.0.messages.count < historyLimit } ?? false
            if users.count < limit && (nextOffset != nil || moreHistory) {
                self.ayuParticipantsPage(peer, list: list, limit: limit, offset: nextOffset, cursor: result?.1, people: users, history: moreHistory)
            } else {
                self.ayuScanChannels(users, index: 0, list: list)
            }
        }))
    }

    private func ayuScanChannels(_ people: [EnginePeer], index: Int, list: AyuProfileList?) {
        guard let list, AyuProfileTools.enabled("participants_channels") else { return }
        guard index < people.count else {
            list.title = "Каналы · \(list.rows.count) из \(people.count)"
            if list.rows.isEmpty { list.rows = [] }
            return
        }
        list.title = "Проверено · \(index)/\(people.count)"
        let person = people[index]
        let context = self.context
        let item = TelegramEngine.EngineData.Item.Peer.PersonalChannel(id: person.id)
        let channel = context.engine.data.get(item) |> mapToSignal { cached -> Signal<CachedTelegramPersonalChannel, NoError> in
            if case .unknown = cached {
                return context.engine.peers.fetchAndUpdateCachedPeerData(peerId: person.id) |> mapToSignal { _ in context.engine.data.get(item) }
            }
            return .single(cached)
        } |> mapToSignal { cached -> Signal<EnginePeer?, NoError> in
            guard case let .known(value) = cached, let value else { return .single(nil) }
            return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: value.peerId))
        }
        // A missing local peer can complete the cache refresh without emitting a value.
        list.request.set((channel |> then(.single(nil)) |> take(1) |> deliverOnMainQueue).start(next: { [weak self, weak list] channel in
            guard let list else { return }
            if let channel {
                list.rows.append(.init(channel.debugDisplayTitle, person.debugDisplayTitle, hold: { [weak self, weak list] in
                    if let list { self?.ayuOpen(person, from: list, profile: true) }
                }, action: { [weak self, weak list] in
                    if let list { self?.ayuOpen(channel, from: list, profile: false) }
                }))
            }
            Queue.mainQueue().after(0.2) { [weak self, weak list] in self?.ayuScanChannels(people, index: index + 1, list: list) }
        }))
    }

    func ayuChannelStats(_ peer: EnginePeer) {
        guard let host = self.controller else { return }
        let list = AyuProfileList("Статистика публикаций")
        list.show(host)
        let key = AyuProfileTools.key("channelstats", self.context.account.peerId, peer.id)
        if let previous = UserDefaults.standard.string(forKey: key) { list.rows = [.init("Последняя выборка", previous)] }
        let limit = min(1000, max(20, AyuProfileTools.integer("channelstats", "limit", 200)))
        self.ayuStatsPage(list: list, peer: peer, cursor: nil, messages: [:], limit: limit, key: key)
    }

    private func ayuStatsPage(list: AyuProfileList, peer: EnginePeer, cursor: SearchMessagesState?, messages: [EngineMessage.Id: EngineMessage], limit: Int, key: String) {
        let signal = self.context.engine.messages.searchMessages(location: .peer(peerId: peer.id, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "", state: cursor, limit: 100)
        list.request.set((signal |> deliverOnMainQueue).start(next: { [weak self, weak list] result, next in
            guard let list, let self, AyuProfileTools.enabled("channelstats") else { return }
            var collected = messages
            for message in result.messages where collected.count < limit { collected[message.id] = EngineMessage(message) }
            list.title = "Публикации · \(collected.count)"
            if collected.count > messages.count && collected.count < limit && !result.completed {
                Queue.mainQueue().async { [weak self, weak list, collected] in
                    if let list { self?.ayuStatsPage(list: list, peer: peer, cursor: next, messages: collected, limit: limit, key: key) }
                }
                return
            }
            guard !collected.isEmpty else { if list.rows.isEmpty { list.rows = [] }; return }
            var authors: [String: Int] = [:]
            var days: [String: Int] = [:]
            var views = AyuChannelViews()
            var media = 0
            let date = DateFormatter()
            date.dateFormat = "yyyy-MM-dd"
            for item in collected.values {
                authors[item.author?.debugDisplayTitle ?? peer.debugDisplayTitle, default: 0] += 1
                days[date.string(from: Date(timeIntervalSince1970: TimeInterval(item.timestamp))), default: 0] += 1
                if !item.media.isEmpty { media += 1 }
                views.record(item.attributes.compactMap { ($0 as? ViewCountMessageAttribute)?.count }.first)
            }
            let summary = "Сообщений — \(collected.count)\nС медиа — \(media)\nДней активности — \(days.count)\nПросмотры — \(views.total)\nВ среднем — \(views.average)"
            UserDefaults.standard.set(summary, forKey: key)
            var rows = [AyuProfileList.Row("Сводка", summary)]
            for (name, count) in authors.sorted(by: { $0.value > $1.value }) { rows.append(.init(name, "Сообщений — \(count)")) }
            for (day, count) in days.sorted(by: { $0.key > $1.key }) { rows.append(.init(day, "Сообщений — \(count)")) }
            list.rows = rows
        }))
    }

    func ayuGiftStats(_ source: ProfileGiftsContext) {
        guard let host = self.controller else { return }
        let list = AyuProfileList("Статистика подарков")
        let gifts = ProfileGiftsContext(account: self.context.account, peerId: source.peerId, limit: 100)
        list.retainedContext = gifts
        list.show(host)
        let limit = max(1, min(500, AyuProfileTools.integer("gift_stats", "top_limit", 100)))
        let exportLimit = max(1, min(500, AyuProfileTools.integer("gift_stats", "export_limit", 10)))
        let account = self.context.account.peerId
        let ownProfile = source.peerId == account
        let visibility = AyuProfileTools.changes |> map { _ -> Set<String>? in
            guard AyuProfileTools.enabled("gift_stats") else { return nil }
            return ownProfile && AyuHiddenGifts.enabled ? AyuHiddenGifts.ids(account: account) : []
        } |> distinctUntilChanged
        var previousHidden = Set<String>()
        var offsets = Set<String>()
        list.request.set((combineLatest(gifts.state, visibility) |> deliverOnMainQueue).start(next: { [weak self, weak list, weak gifts] state, hidden in
            guard let list else { return }
            guard let hidden, AyuProfileTools.enabled("gift_stats") else {
                list.request.dispose()
                list.navigationController?.dismiss(animated: true)
                return
            }
            if previousHidden != hidden {
                previousHidden = hidden
                list.rows = []
                list.navigationItem.rightBarButtonItem = nil
                if list.navigationController?.topViewController !== list {
                    list.navigationController?.popToViewController(list, animated: false)
                }
            }
            list.title = hidden.isEmpty ? "Подарки · \(state.gifts.count)/\(state.count ?? 0)" : "Подарки"
            guard case let .ready(more, offset) = state.dataState else { return }
            list.nextPage = nil
            if more, let offset, offsets.insert(offset).inserted {
                if state.gifts.count < 5000 {
                    gifts?.loadMore()
                    return
                }
                list.nextPage = { [weak gifts] in
                    guard AyuProfileTools.enabled("gift_stats") else { return }
                    gifts?.loadMore()
                }
            }
            var senders: [EnginePeer.Id: EnginePeer] = [:]
            var totals: [EnginePeer.Id: AyuGiftTotals] = [:]
            var anonymous = AyuGiftTotals()
            var collectibles = AyuGiftTotals()
            var visibleCount = 0
            for item in state.gifts {
                if !hidden.isEmpty, let reference = item.reference, hidden.contains(AyuHiddenGifts.id(reference)) { continue }
                visibleCount += 1
                switch item.gift {
                case let .unique(gift):
                    collectibles.record(id: gift.giftId, title: gift.title, usdCents: gift.valueUsdAmount ?? 0)
                case let .generic(gift):
                    let title = gift.title ?? "\(gift.price) ★ · \(gift.id)"
                    if !item.nameHidden, let sender = item.fromPeer {
                        senders[sender.id] = sender
                        totals[sender.id, default: AyuGiftTotals()].record(id: gift.id, title: title, stars: gift.price)
                    } else {
                        anonymous.record(id: gift.id, title: title, stars: gift.price)
                    }
                }
            }
            if !hidden.isEmpty { list.title = "Подарки · \(visibleCount)" }
            var rows: [AyuProfileList.Row] = []
            func append(_ name: String, _ total: AyuGiftTotals, sender: EnginePeer? = nil, collectible: Bool = false) {
                guard total.count > 0 else { return }
                let detail = total.description(count: total.count, amount: collectible ? total.usdCents : total.stars, collectible: collectible)
                rows.append(.init(name, detail, action: { [weak list, weak self] in
                    guard let list, AyuProfileTools.enabled("gift_stats") else { return }
                    let breakdown = AyuProfileList(name)
                    breakdown.rows = total.kinds.sorted { lhs, rhs in
                        lhs.value.count == rhs.value.count ? lhs.key < rhs.key : lhs.value.count > rhs.value.count
                    }.map { _, kind in
                        AyuProfileList.Row(kind.title, total.description(count: kind.count, amount: kind.amount, collectible: collectible))
                    }
                    if let sender {
                        breakdown.button("Профиль") { [weak self, weak breakdown] in
                            guard let breakdown, AyuProfileTools.enabled("gift_stats") else { return }
                            self?.ayuOpen(sender, from: breakdown, profile: true)
                        }
                    }
                    breakdown.navigationItem.leftBarButtonItem = nil
                    list.navigationController?.pushViewController(breakdown, animated: true)
                }))
            }
            let ranked = totals.sorted { lhs, rhs in
                lhs.value.stars == rhs.value.stars ? lhs.key.toInt64() < rhs.key.toInt64() : lhs.value.stars > rhs.value.stars
            }
            for (id, total) in ranked.prefix(limit) {
                if let sender = senders[id] { append(sender.debugDisplayTitle, total, sender: sender) }
            }
            append("NFT", collectibles, collectible: true)
            append("Анонимные или неизвестные", anonymous)
            list.rows = rows
            list.button("Экспорт") { [weak list, rows] in
                guard let list, AyuProfileTools.enabled("gift_stats"), !rows.isEmpty else { return }
                let text = (list.title ?? "") + "\n" + rows.prefix(exportLimit).map { $0.title + " - " + $0.detail }.joined(separator: "\n")
                let share = UIActivityViewController(activityItems: [text], applicationActivities: nil)
                share.popoverPresentationController?.barButtonItem = list.navigationItem.rightBarButtonItem
                list.present(share, animated: true)
            }
        }))
    }
}
