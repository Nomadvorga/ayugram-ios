import Foundation
import TelegramCore
import Postbox

final class AyuHistoryRules {
    static let plugins = ["hide_system_notifications", "protect_filter", "shadow_ban", "mute_ls", "antispam"]
    let system = AyuChatOption.enabled("hide_system_notifications")
    let terms = AyuChatOption.enabled("protect_filter") ? AyuChatOption.lines("protect_filter.keywords").prefix(80) : []
    let burst = AyuChatOption.enabled("antispam") ? AyuChatOption.int("antispam.count", 5, 3...15) : 0
    let blocked: Set<String>
    let muted: Set<String>
    var active: Bool { system || !terms.isEmpty || burst > 0 || !blocked.isEmpty || !muted.isEmpty }
    private var recent: [PeerId: [(Int32, String)]] = [:]

    init(account: Int64) {
        func users(_ id: String) -> Set<String> {
            guard AyuChatOption.enabled(id) else { return [] }
            return Set(UserDefaults.standard.stringArray(forKey: "ayu.chat.\(id).\(account)") ?? [])
        }
        blocked = users("shadow_ban")
        muted = users("mute_ls")
    }

    func hides(_ message: Message) -> Bool {
        if let action = message.media.first as? TelegramMediaAction {
            switch action.action {
            case .addedMembers, .removedMembers, .photoUpdated, .titleUpdated, .joinedByLink: return system
            default: return false
            }
        }
        guard message.flags.contains(.Incoming), let author = message.author?.id else { return false }
        let key = String(author.toInt64())
        if blocked.contains(key) || (author == message.id.peerId && muted.contains(key)) { return true }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if terms.contains(where: { text.localizedCaseInsensitiveContains($0) }) { return true }
        guard burst > 0, !text.isEmpty, message.media.isEmpty else { return false }
        var window = (recent[author] ?? []).filter { abs(Int($0.0) - Int(message.timestamp)) <= 8 }
        let repeated = window.contains { $0.1 == text }
        window.append((message.timestamp, text))
        recent[author] = Array(window.suffix(burst))
        return repeated || window.count >= burst
    }
}
