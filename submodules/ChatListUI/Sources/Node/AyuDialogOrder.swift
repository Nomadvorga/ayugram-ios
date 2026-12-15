import UIKit
import TelegramCore
import AccountContext

func ayuHiddenDialogNames() -> Set<String> {
    guard AyuProfileTools.enabled("hidethechat"), AyuProfileTools.flag("hidethechat", "hidden_mode") else { return [] }
    return ayuDialogNames(AyuProfileTools.text("hidethechat", "hidden_ids"))
}

func ayuDialogNames(_ text: String) -> Set<String> {
    return Set(text.lowercased().split { $0.isWhitespace || $0 == "," || $0 == ";" }.compactMap { token -> String? in
        var name = String(token)
        for prefix in ["https://t.me/", "http://t.me/", "t.me/", "@"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
            break
        }
        name = String(name.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        return name.isEmpty ? nil : name
    })
}

func ayuDialogRank(order: [String], category: String, unread: Bool, pinned: Bool, localPin: Int?) -> Int {
    if pinned { return Int.max }
    if let localPin, localPin > 0 { return min(Int.max - 1, max(order.count + 1, localPin)) }
    let priority = order.firstIndex(of: category) ?? order.count
    let unreadPriority = unread ? order.firstIndex(of: "unread") ?? order.count : order.count
    return order.count - min(priority, unreadPriority)
}

func ayuArrangeDialogs(_ entries: inout [ChatListNodeEntry], account: EnginePeer.Id) {
    if AyuProfileTools.enabled("AdBlock") {
        entries.removeAll { item in
            if case let .PeerEntry(data) = item, data.promoInfo == .proxy { return true }
            return false
        }
    }
    let sort = AyuProfileTools.enabled("auto_sort_chats_ecubz")
    let pin = AyuProfileTools.enabled("x_pins")
    let hide = AyuProfileTools.enabled("hidethechat") && AyuProfileTools.flag("hidethechat", "hidden_mode")
    guard sort || pin || hide else { return }
    let order = AyuProfileTools.text("auto_sort_chats_ecubz", "type_order", "unread owner admin private bot group channel secret other").lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init)
    let hidden = ayuHiddenDialogNames()
    func category(_ data: ChatListNodeEntry.PeerEntryData) -> String {
        switch data.peer.peer {
        case let .user(user): return user.botInfo == nil ? "private" : "bot"
        case let .channel(channel):
            if channel.flags.contains(.isCreator), order.contains("owner") { return "owner" }
            if channel.adminRights != nil, order.contains("admin") { return "admin" }
            if case .broadcast = channel.info { return "channel" }
            return "group"
        case let .legacyGroup(group):
            if case .creator = group.role, order.contains("owner") { return "owner" }
            if case .admin = group.role, order.contains("admin") { return "admin" }
            return "group"
        case .secretChat: return "secret"
        default: return "other"
        }
    }
    entries = entries.compactMap { item in
        guard case var .PeerEntry(data) = item, case let .chatList(index) = data.index, data.promoInfo == nil else { return item }
        let id = data.peer.peerId
        if hide, hidden.contains(String(id.id._internalGetInt64Value())) || hidden.contains(data.peer.peer?.addressName?.lowercased() ?? "") || AyuProfileTools.value("hidethechat", account, id) != nil { return nil }
        let timestamp = pin ? AyuProfileTools.value("x_pins", account, id).flatMap(Int.init) : nil
        data.ayuOrder = ayuDialogRank(order: sort ? order : [], category: sort ? category(data) : "", unread: data.readState?.isUnread == true || data.hasUnseenMentions, pinned: index.pinningIndex != nil, localPin: timestamp)
        return .PeerEntry(data)
    }
    // Preserve archive, holes, promotions and section separators in their own slots.
    var slots: [Int] = []
    func flush() {
        let ordered = slots.map { entries[$0] }.sorted()
        for (slot, entry) in zip(slots, ordered) { entries[slot] = entry }
        slots.removeAll(keepingCapacity: true)
    }
    for index in entries.indices {
        if case let .PeerEntry(data) = entries[index], data.promoInfo == nil { slots.append(index) } else { flush() }
    }
    flush()
}
