import UIKit
import TelegramCore
import AccountContext

func ayuHiddenDialogNames() -> Set<String> {
    guard AyuProfileTools.enabled("hidethechat"), AyuProfileTools.flag("hidethechat", "hidden_mode") else { return [] }
    return Set(AyuProfileTools.text("hidethechat", "hidden_ids").lowercased().replacingOccurrences(of: "https://t.me/", with: "").replacingOccurrences(of: "@", with: "").split { $0.isWhitespace || $0 == "," }.map(String.init))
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
        if index.pinningIndex != nil { data.ayuOrder = Int.max }
        else if pin, let timestamp = AyuProfileTools.value("x_pins", account, id).flatMap(Int.init) { data.ayuOrder = timestamp }
        else if sort {
            var priority = order.firstIndex(of: category(data)) ?? order.count
            if data.readState?.isUnread == true || data.hasUnseenMentions, let unread = order.firstIndex(of: "unread") {
                priority = min(priority, unread)
            }
            data.ayuOrder = order.count - priority
        }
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
