import Foundation
import TelegramCore
import Postbox

struct AyuSystemNoticeFilter {
    private static let plugin = "hide_system_notifications"
    static let scopes = ["hide_in_channels", "hide_in_groups", "hide_in_admin_groups", "hide_in_private", "hide_in_bots", "hide_in_secret", "hide_in_unknown"]
    static let events = ["hide_join", "hide_leave", "hide_photo", "hide_title", "hide_pin", "hide_create", "hide_history", "hide_topic", "hide_wallpaper", "hide_ttl", "hide_bot_allowed", "hide_payments", "hide_misc_service"]
    static var selected: [String] {
        guard AyuChatOption.enabled(plugin) else { return [] }
        return (scopes + events).filter { AyuChatOption.enabled(plugin + "." + $0) }
    }
    private let keys = Set(Self.selected)
    var active: Bool { Self.scopes.contains(where: keys.contains) && Self.events.contains(where: keys.contains) }

    private func matchesChat(_ message: Message) -> Bool {
        let id = message.id.peerId
        if id.namespace == Namespaces.Peer.SecretChat { return keys.contains("hide_in_secret") }
        let peer = message.peers[id] ?? (message.author?.id == id ? message.author : nil)
        if let channel = peer as? TelegramChannel {
            if case .broadcast = channel.info { return keys.contains("hide_in_channels") }
            return keys.contains("hide_in_groups") || (keys.contains("hide_in_admin_groups") && (channel.flags.contains(.isCreator) || channel.adminRights != nil))
        }
        if let group = peer as? TelegramGroup {
            if keys.contains("hide_in_groups") { return true }
            switch group.role {
            case .admin, .creator: return keys.contains("hide_in_admin_groups")
            case .member: return false
            }
        }
        if let user = peer as? TelegramUser { return keys.contains(user.botInfo == nil ? "hide_in_private" : "hide_in_bots") }
        return keys.contains("hide_in_unknown")
    }

    func hides(_ action: TelegramMediaActionType, in message: Message) -> Bool {
        let key: String
        switch action {
        case .addedMembers, .joinedByLink, .joinedByRequest, .joinedChannel, .joinedViaCommunity, .peerJoined: key = "hide_join"
        case .removedMembers: key = "hide_leave"
        case .photoUpdated, .suggestedProfilePhoto: key = "hide_photo"
        case .titleUpdated: key = "hide_title"
        case .pinnedMessageUpdated: key = "hide_pin"
        case .groupCreated, .channelMigratedFromGroup, .groupMigratedToChannel: key = "hide_create"
        case .historyCleared: key = "hide_history"
        case .topicCreated, .topicEdited: key = "hide_topic"
        case .setChatTheme, .setChatWallpaper, .setSameChatWallpaper: key = "hide_wallpaper"
        case .messageAutoremoveTimeoutUpdated: key = "hide_ttl"
        case .botDomainAccessGranted, .botAppAccessGranted, .attachMenuBotAllowed, .webViewData: key = "hide_bot_allowed"
        case .paymentSent, .paymentRefunded, .paidMessagesRefunded: key = "hide_payments"
        case .geoProximityReached, .phoneNumberRequest, .requestedPeer, .groupPhoneCall, .inviteToGroupPhoneCall, .conferenceCall: key = "hide_misc_service"
        default: return false
        }
        return keys.contains(key) && matchesChat(message)
    }
}

final class AyuHistoryRules {
    static let plugins = ["hide_system_notifications", "protect_filter", "shadow_ban", "mute_ls", "antispam", "local_chat_cleaner"]
    private let system = AyuSystemNoticeFilter()
    let terms = AyuChatOption.enabled("protect_filter") ? AyuChatOption.lines("protect_filter.keywords").prefix(80) : []
    let burst = AyuChatOption.enabled("antispam") ? AyuChatOption.int("antispam.count", 5, 3...15) : 0
    let blocked: Set<String>
    let muted: Set<String>
    let hiddenThrough: [String: Int]
    let shadowTerms: [String]
    var active: Bool { system.active || !terms.isEmpty || burst > 0 || !blocked.isEmpty || !muted.isEmpty || !hiddenThrough.isEmpty || !shadowTerms.isEmpty }
    private var recent: [PeerId: [(Int32, String)]] = [:]

    init(account: Int64) {
        func users(_ id: String) -> Set<String> {
            guard AyuChatOption.enabled(id) else { return [] }
            return Set(UserDefaults.standard.stringArray(forKey: "ayu.chat.\(id).\(account)") ?? [])
        }
        blocked = users("shadow_ban")
        muted = users("mute_ls")
        hiddenThrough = AyuChatOption.enabled("local_chat_cleaner") ? (UserDefaults.standard.dictionary(forKey: "ayu.chat.local_chat_cleaner.\(account)") as? [String: Int] ?? [:]) : [:]
        shadowTerms = AyuChatOption.enabled("shadow_ban") ? UserDefaults.standard.stringArray(forKey: "ayu.chat.shadow_ban.words.\(account)") ?? [] : []
    }

    func hides(_ message: Message) -> Bool {
        if message.id.namespace == Namespaces.Message.Cloud, let last = hiddenThrough[String(message.id.peerId.toInt64())], message.id.id <= last { return true }
        if let action = message.media.first as? TelegramMediaAction {
            return system.hides(action.action, in: message)
        }
        guard message.flags.contains(.Incoming), let author = message.author?.id else { return false }
        let key = String(author.toInt64())
        if blocked.contains(key) || (author == message.id.peerId && muted.contains(key)) { return true }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if shadowTerms.contains(where: { text.localizedCaseInsensitiveContains($0) }) { return true }
        if terms.contains(where: { text.localizedCaseInsensitiveContains($0) }) { return true }
        guard burst > 0, !text.isEmpty, message.media.isEmpty else { return false }
        var window = (recent[author] ?? []).filter { abs(Int($0.0) - Int(message.timestamp)) <= 8 }
        let repeated = window.contains { $0.1 == text }
        window.append((message.timestamp, text))
        recent[author] = Array(window.suffix(burst))
        return repeated || window.count >= burst
    }
}
