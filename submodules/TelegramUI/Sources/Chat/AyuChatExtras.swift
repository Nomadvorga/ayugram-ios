import Foundation
import UIKit
import Display
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ChatPresentationInterfaceState
import ChatInterfaceState
import ContextUI
import TextFormat

enum AyuChatOption {
    static func key(_ name: String) -> String { "ayu.plugin.runtime." + name }
    static func enabled(_ name: String) -> Bool { UserDefaults.standard.bool(forKey: key(name)) }
    static func flag(_ name: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key(name)) == nil ? fallback : enabled(name)
    }
    static func int(_ name: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
        let value = Int(UserDefaults.standard.string(forKey: key(name)) ?? "") ?? fallback
        return min(range.upperBound, max(range.lowerBound, value))
    }
    static func text(_ name: String, _ fallback: String = "") -> String {
        UserDefaults.standard.string(forKey: key(name)) ?? fallback
    }
    static func lines(_ name: String, _ fallback: String = "") -> [String] {
        text(name, fallback).split(whereSeparator: { $0 == "|" || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

final class AyuChatExtras {
    let media = AyuChatMedia()
    var secretShelf: [String: [ChatTextInputState]] = [:]
    let shelfLoad = MetaDisposable()
    let historyLoad = MetaDisposable()
    let inlineTranslation = AyuMenuTranslation()
    var historyRequest = UUID()
    var bar: UIScrollView?
    var barSignature = ""
    var stickers: [TelegramMediaFile] = []
    var recent: [TelegramMediaFile] = []
    var bindings: [String: TelegramMediaFile] = [:]
    let stickerLoad = MetaDisposable()
    let export = MetaDisposable()
    var filterSignature = ""
    var layoutSignature = ""
    var header = AyuProfileTools.ChatHeader()
    var unreadBadge: String?
    var generation = UUID()
    let native = AyuNativeChatState()

    func stop() {
        self.media.stop()
        self.native.stop()
        self.generation = UUID()
        self.bar?.removeFromSuperview()
        self.bar = nil
        self.barSignature = ""
        self.shelfLoad.set(nil)
        self.historyRequest = UUID()
        self.historyLoad.set(nil)
        self.inlineTranslation.cancel()
        self.stickerLoad.set(nil)
        self.export.set(nil)
    }
}

final class AyuHistoryFilter {
    private let collapse = AyuChatOption.enabled("spam_collapse")
    private let native: AyuHistoryRules
    private let terms = AyuChatOption.enabled("KWFilter") ? Array(AyuChatOption.lines("KWFilter.keywords_list").prefix(100)) : []
    private lazy var options: String.CompareOptions = AyuChatOption.flag("KWFilter.case_insensitive", true) ? [.caseInsensitive] : []
    private lazy var own = AyuChatOption.enabled("KWFilter.filter_own_messages")
    private lazy var minimum = AyuChatOption.int("spam_collapse.min_count", 3, 2...20)
    private var pending: [Message] = []
    private var repeated = 0
    private var previous = ""
    var active: Bool { !terms.isEmpty || collapse || native.active }

    init(account: Int64) { self.native = AyuHistoryRules(account: account) }

    // Only duplicates awaiting the threshold can change visibility on the next page.
    func append(_ message: Message, emit: (Message, Bool) -> Void) {
        if !collapse && terms.isEmpty { emit(message, native.active && native.hides(message)); return }
        let incoming = message.flags.contains(.Incoming)
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hidden = (native.active && native.hides(message)) || ((incoming || own) && terms.contains(where: { text.range(of: $0, options: options) != nil }))
        let eligible = collapse && incoming && !text.isEmpty && message.media.isEmpty
        if !eligible || previous != text { finish(emit: emit) }
        if eligible {
            previous = text
            repeated += 1
            if repeated == minimum {
                for item in pending { emit(item, true) }
                pending.removeAll(keepingCapacity: true)
            } else if repeated > 1 && repeated < minimum && !hidden {
                pending.append(message)
                return
            }
        }
        emit(message, hidden || (eligible && repeated >= minimum))
    }

    func finish(emit: (Message, Bool) -> Void) {
        for item in pending { emit(item, false) }
        pending.removeAll(keepingCapacity: true)
        repeated = 0
        previous = ""
    }
}

func ayuFilteredMessageIds(account: Int64, _ messages: @autoclosure () -> [Message]) -> Set<MessageId> {
    let filter = AyuHistoryFilter(account: account)
    guard filter.active else { return [] }
    var hidden = Set<MessageId>()
    for message in messages() {
        filter.append(message) { item, hide in if hide { hidden.insert(item.id) } }
    }
    return hidden
}

func ayuAnimateIncoming(_ view: UIView) {
    let effect = AyuChatOption.int("animated_new_messages.effect", 0, 0...2)
    let animation = CABasicAnimation(keyPath: ["transform.scale", "transform.translation.x", "opacity"][effect])
    animation.fromValue = [0.82, -30.0, 0.0][effect]
    animation.toValue = effect == 1 ? 0.0 : 1.0
    animation.duration = Double(AyuChatOption.int("animated_new_messages.duration_ms", 280, 80...900)) / 1000.0
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    view.layer.add(animation, forKey: "ayu.incoming")
}

extension ChatControllerImpl {
    var ayuScope: String {
        "\(self.context.account.id.int64).\(self.chatLocation.peerId?.toInt64() ?? 0).\(self.chatLocation.threadId ?? 0)"
    }

    func updateAyuUnreadBadge(_ value: String) {
        let extras = self.ayuChatTools.extras
        extras.unreadBadge = value
        self.navigationItem.badge = extras.header.showsUnread ? value : ""
    }

    func refreshAyuExtras(_ id: String?) {
        let extras = self.ayuChatTools.extras
        if id == "translatorplus" { extras.inlineTranslation.cancel() }
        if id == "contact_time", self.chatLocation.peerId?.namespace == Namespaces.Peer.CloudUser {
            self.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
        }
        if let id, extras.media.plugin == id { extras.media.stop() }
        self.refreshNativeChat()
        let layout = ["topic_reopen_menu", "centered_header", "tbg", "centered_header_fork", "ios_adaptive_header"].map { AyuChatOption.enabled($0) ? "1" : "0" }.joined()
        let header = AyuProfileTools.ChatHeader()
        if layout != extras.layoutSignature || header != extras.header {
            let changed = !extras.layoutSignature.isEmpty || layout.contains("1")
            extras.layoutSignature = layout
            extras.header = header
            if let value = extras.unreadBadge { self.updateAyuUnreadBadge(value) }
            self.avatarNode?.updateAvatarDiameter(header.avatarSize)
            self.avatarNode?.updateStoryView(transition: .immediate, theme: self.presentationData.theme)
            if changed {
                self.updateChatPresentationInterfaceState(transition: .immediate, interactive: false, force: true, { $0 })
                if let layout = self.validLayout { self.containerLayoutUpdated(layout, transition: .immediate) }
            }
        }
        let filters = ["KWFilter", "spam_collapse", "KWFilter.case_insensitive", "KWFilter.filter_own_messages"].map { AyuChatOption.enabled($0) ? "1" : "0" }.joined() + AyuChatOption.text("KWFilter.keywords_list") + AyuChatOption.text("spam_collapse.min_count")
        if extras.filterSignature != filters {
            if !extras.filterSignature.isEmpty || AyuChatOption.enabled("KWFilter") || AyuChatOption.enabled("spam_collapse") {
                self.chatDisplayNode.historyNode.refreshAyuFilteredHistory()
            }
            extras.filterSignature = filters
        }
        if !AyuChatOption.enabled("draft_shelf") {
            extras.shelfLoad.set(nil)
            extras.secretShelf.removeAll()
        }
        if !AyuChatOption.enabled("sticker_hints_ecubz") { extras.bindings.removeAll() }
        if id == "emoji_downloader" || id == "save_emoji" { extras.export.set(nil) }
        if id == "reaction_finder" || id == "msg_stats" {
            extras.historyRequest = UUID()
            extras.historyLoad.set(nil)
        }
        extras.barSignature = ""
        self.loadAyuStickers()
        self.updateAyuInputAccessories(frame: self.chatDisplayNode.currentInputPanelFrame())
    }

    func ayuMenuItem(_ id: String, _ label: String, _ image: String, action: @escaping (ChatControllerImpl) -> Void) -> ContextMenuItem {
        let scope = self.ayuScope
        let generation = AyuChatOption.text(id + ".native_generation")
        return .action(ContextMenuActionItem(id: "ayu.chat." + id, text: label, icon: { theme in
            UIImage(systemName: image)?.withTintColor(theme.contextMenu.primaryColor, renderingMode: .alwaysOriginal)
        }, action: { [weak self] controller, dismiss in
            let perform = { [weak self] in
                guard let self, self.viewIfLoaded?.window != nil, self.ayuScope == scope, AyuChatOption.enabled(id), AyuChatOption.text(id + ".native_generation") == generation else { return }
                action(self)
            }
            if let controller { controller.dismiss(completion: perform) } else { dismiss(.default); perform() }
        }))
    }

    func ayuChoices(_ title: String, message: String? = nil, rows: [(String, () -> Void)] = []) {
        guard let root = self.viewIfLoaded?.window?.rootViewController else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: rows.count > 2 ? .actionSheet : .alert)
        for (name, perform) in rows { alert.addAction(UIAlertAction(title: name, style: .default) { _ in perform() }) }
        let strings = self.presentationData.strings
        alert.addAction(UIAlertAction(title: rows.isEmpty ? strings.Common_OK : strings.Common_Cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = self.view
        alert.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
        root.present(alert, animated: true)
    }

    func ayuAsk(_ title: String, initial: String = "", apply: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = initial }
        alert.addAction(UIAlertAction(title: self.presentationData.strings.Common_OK, style: .default) { [weak alert] _ in
            apply(String((alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(128)))
        })
        alert.addAction(UIAlertAction(title: self.presentationData.strings.Common_Cancel, style: .cancel))
        self.view.window?.rootViewController?.present(alert, animated: true)
    }

    func ayuExtraHeaderItems() -> [ContextMenuItem] {
        var result: [ContextMenuItem] = []
        for (id, title, icon, action) in self.ayuHistoryActions() + self.ayuComposerActions() + self.ayuNativeActions() + self.ayuMediaActions() where AyuChatOption.enabled(id) {
            result.append(self.ayuMenuItem(id, title, icon, action: action))
        }
        return result
    }
}

typealias AyuChatAction = (String, String, String, (ChatControllerImpl) -> Void)
