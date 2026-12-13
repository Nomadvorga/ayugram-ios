import Foundation
import UIKit
import Display
import Postbox
import TelegramCore
import AccountContext
import ChatControllerInteraction
import ChatPresentationInterfaceState
import ChatInterfaceState
import ContextUI
import SwiftSignalKit
import TelegramPresentationData

func ayuReactionName(_ reaction: MessageReaction.Reaction) -> String {
    switch reaction {
    case let .builtin(text): return text
    case let .custom(id): return "#\(id)"
    case .stars: return "⭐"
    }
}

private func ayuReactionCount(_ message: Message, emoji: String? = nil) -> Int {
    let attribute = message.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first
    return attribute?.reactions.reduce(0) { total, entry in
        if let emoji, ayuReactionName(entry.value).replacingOccurrences(of: "\u{FE0F}", with: "") != emoji { return total }
        return total + Int(entry.count)
    } ?? 0
}

private func ayuMessageLabel(_ message: Message) -> String {
    let author = message.author?.debugDisplayTitle ?? "#\(message.id.id)"
    return author + " · " + String(message.text.prefix(48)).replacingOccurrences(of: "\n", with: " ")
}

extension ChatControllerImpl {
    func ayuReactionOption(_ option: String) -> Bool {
        guard AyuChatOption.enabled("quiet_reactions") else { return true }
        let personal = self.presentationInterfaceState.renderedPeer?.chatMainPeer is TelegramUser
        return AyuChatOption.flag("quiet_reactions.enable_" + option + (personal ? "_pms" : "_groups"), option == "effects" || (option == "haptic" && personal))
    }

    private func ayuReactionKey(_ message: Message) -> String? {
        guard AyuChatOption.enabled("personal_quick_reactions"), let author = message.author, author.id != self.context.account.peerId else { return nil }
        guard self.presentationInterfaceState.renderedPeer?.chatMainPeer is TelegramUser || AyuChatOption.flag("personal_quick_reactions.groups", true) else { return nil }
        return "ayu.chat.personal.\(self.context.account.id.int64).\(author.id.toInt64())"
    }

    func ayuPersonalReaction(_ message: Message) -> String? {
        guard let key = self.ayuReactionKey(message) else { return nil }
        return UserDefaults.standard.string(forKey: key)
    }

    func ayuMayCopy(_ message: Message) -> Bool {
        let state = self.presentationInterfaceState
        return !state.copyProtectionEnabled && !state.myCopyProtectionEnabled && !message.isCopyProtected() && !message.containsSecretMedia && message.id.peerId.namespace != Namespaces.Peer.SecretChat && !Namespaces.Message.allEphemeral.contains(message.id.namespace)
    }

    func ayuExtraMessageItems(_ message: Message) -> [ContextMenuItem] {
        var rows = self.ayuNativeMessageMenu(message)
        rows.append(contentsOf: self.ayuMediaMessageActions(message))
        func add(_ id: String, _ label: String, _ icon: String, _ perform: @escaping (ChatControllerImpl) -> Void) {
            if AyuChatOption.enabled(id) { rows.append(self.ayuMenuItem(id, label, icon, action: perform)) }
        }
        if let key = self.ayuReactionKey(message) {
            add("personal_quick_reactions", "Реакция на двойное нажатие", "heart") { chat in
                var options: [(String, () -> Void)] = [("По умолчанию", { UserDefaults.standard.removeObject(forKey: key) })]
                for emoji in ["👍", "❤", "🔥", "😁", "🎉", "😍", "👏", "🤔", "👎", "😢"] {
                    options.append((emoji, { UserDefaults.standard.set(emoji, forKey: key) }))
                }
                chat.ayuChoices(message.author?.debugDisplayTitle ?? "Реакция", message: UserDefaults.standard.string(forKey: key), rows: options)
            }
        }
        if message.id.namespace == Namespaces.Message.Cloud, message.id.peerId == self.chatLocation.peerId {
            let marked = self.ayuMarks["\(message.id.id)"] != nil
            add("smart_bookmark", marked ? "Удалить закладку" : "Добавить закладку", "bookmark") { $0.ayuToggleMark(message.id) }
        }
        if message.media.contains(where: { $0 is TelegramMediaTodo }), message.author?.id == self.context.account.peerId, self.context.isPremium {
            add("todo_list", "Редактировать задачи", "checklist") { $0.openTodoEditing(messageId: message.id, itemId: nil, append: false) }
        }
        guard self.ayuMayCopy(message) else { return rows }
        if !message.text.isEmpty {
            add("formatted_copy", "Копировать с автором", "doc.on.doc") { chat in
                guard chat.ayuMayCopy(message) else { return }
                var title = message.author?.debugDisplayTitle ?? "#\(message.id.id)"
                if AyuChatOption.flag("formatted_copy.copy_timestamp_enabled", true) {
                    title += " · " + DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(message.timestamp)), dateStyle: .short, timeStyle: .short)
                }
                let limit = AyuChatOption.int("formatted_copy.reply_quote_limit", 180, 0...1000)
                if limit > 0, let reply = message.attributes.compactMap({ $0 as? ReplyMessageAttribute }).first, let original = message.associatedMessages[reply.messageId], chat.ayuMayCopy(original), !original.text.isEmpty {
                    title += "\n> " + String(original.text.prefix(limit)).replacingOccurrences(of: "\n", with: "\n> ")
                }
                UIPasteboard.general.string = title + "\n" + message.text
            }
            add("LatRussLang", "Показать кириллицей", "character.book.closed") { chat in
                let value = ayuCyrillicText(message.text)
                chat.ayuChoices("Кириллица", message: value, rows: [("Копировать", { UIPasteboard.general.string = value })])
            }
        }
        add("extended_message_details", "Сведения о сообщении", "info.circle") { chat in
            var fields: [String: Any] = ["id": message.id.id, "namespace": message.id.namespace, "peer": String(message.id.peerId.toInt64()), "timestamp": message.timestamp, "utf16": message.text.utf16.count, "reactions": ayuReactionCount(message), "media": message.media.map { String(describing: type(of: $0)) }, "attributes": message.attributes.map { String(describing: type(of: $0)) }]
            if let author = message.author { fields["author"] = String(author.id.toInt64()) }
            if let group = message.groupingKey { fields["album"] = String(group) }
            if let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first {
                fields["file"] = String(file.fileId.id)
                fields["mime"] = file.mimeType
                fields["name"] = file.fileName
                fields["bytes"] = file.size
            }
            guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys]), let report = String(data: data, encoding: .utf8) else { return }
            chat.ayuChoices("Сведения", message: report, rows: [("Копировать JSON", { UIPasteboard.general.string = report })])
        }
        if let sticker = message.media.compactMap({ $0 as? TelegramMediaFile }).first(where: { $0.isSticker }) {
            add("sticker_hints_ecubz", "Привязать стикер к фразе", "text.bubble") { chat in
                let extras = chat.ayuChatTools.extras
                let old = extras.bindings.first(where: { $0.value.fileId == sticker.fileId })?.key
                chat.ayuAsk("Фраза для подсказки", initial: old ?? "") { [weak chat] word in
                    guard let chat, AyuChatOption.enabled("sticker_hints_ecubz") else { return }
                    if let old { extras.bindings[old] = nil }
                    if !word.isEmpty { extras.bindings[word] = sticker }
                    extras.barSignature = ""
                    chat.updateAyuInputAccessories(frame: chat.chatDisplayNode.currentInputPanelFrame())
                }
            }
        }
        if AyuChatOption.enabled("emoji_downloader") || AyuChatOption.enabled("save_emoji") {
            let files = (message.media + Array(message.associatedMedia.values)).compactMap { $0 as? TelegramMediaFile }.filter { $0.isSticker || $0.isCustomEmoji }
            if !files.isEmpty {
                for (id, name) in [("emoji_downloader", "Поделиться стикером или эмодзи"), ("save_emoji", "Сохранить в Файлы")] {
                    add(id, name, "square.and.arrow.down") { chat in
                        if files.count == 1 { chat.ayuExportSticker(files[0], from: message, plugin: id); return }
                        let choices: [(String, () -> Void)] = files.prefix(30).map { file in
                            (file.fileName ?? "#\(file.fileId.id)", { [weak chat] in chat?.ayuExportSticker(file, from: message, plugin: id) })
                        }
                        chat.ayuChoices(name, rows: choices)
                    }
                }
            }
        }
        return rows
    }

    private var ayuMarks: [String: String] {
        UserDefaults.standard.dictionary(forKey: "ayu.chat.marks." + self.ayuScope) as? [String: String] ?? [:]
    }

    private func ayuToggleMark(_ id: MessageId) {
        let scope = self.ayuScope
        let key = "ayu.chat.marks." + scope
        var marks = self.ayuMarks
        if marks.removeValue(forKey: String(id.id)) != nil {
            UserDefaults.standard.set(marks, forKey: key)
        } else {
            self.ayuAsk("Категория закладки", initial: AyuChatOption.text("smart_bookmark.default_category", "Личное")) { [weak self] text in
                guard let self, self.ayuScope == scope, !text.isEmpty, AyuChatOption.enabled("smart_bookmark") else { return }
                marks[String(id.id)] = text
                UserDefaults.standard.set(marks, forKey: key)
            }
        }
    }

    func ayuJump(_ id: MessageId) {
        self.navigateToMessage(messageLocation: .id(id, NavigateToMessageParams(timestamp: nil, quote: nil)), animated: true, forceInCurrentChat: true)
    }

    func ayuHistory() -> [Message] {
        var messages: [Message] = []
        self.chatDisplayNode.historyNode.forEachMessageInCurrentHistoryView { message in
            messages.append(message)
            return true
        }
        return messages.sorted { $0.index > $1.index }
    }

    private func ayuReadHistory(plugin: String, limit: Int, since: Int32? = nil, completion: @escaping (ChatControllerImpl, [Message]) -> Void) {
        guard let peer = self.chatLocation.peerId, AyuChatOption.enabled(plugin) else { return }
        let scope = self.ayuScope
        let thread = self.chatLocation.threadId
        let local = { [weak self] in
            guard let self else { return }
            completion(self, Array(self.ayuHistory().filter { $0.timestamp >= (since ?? 0) }.prefix(limit)))
        }
        guard peer.namespace != Namespaces.Peer.SecretChat else { local(); return }
        let location = SearchMessagesLocation.peer(peerId: peer, fromId: nil, tags: nil, reactions: nil, threadId: thread, minDate: since, maxDate: nil)
        let selfRef: () -> ChatControllerImpl? = { [weak self] in self }
        let request = UUID()
        self.ayuChatTools.extras.historyRequest = request
        func page(_ state: SearchMessagesState?, previous: Int) {
            guard let owner = selfRef(), owner.ayuChatTools.extras.historyRequest == request, owner.ayuScope == scope, AyuChatOption.enabled(plugin) else { return }
            owner.ayuChatTools.extras.historyLoad.set((owner.context.engine.messages.searchMessages(location: location, query: "", state: state, limit: Int32(min(100, limit)))
            |> deliverOnMainQueue).start(next: { [weak owner] result, nextState in
                guard let owner, owner.ayuChatTools.extras.historyRequest == request, owner.ayuScope == scope, owner.viewIfLoaded?.window != nil, AyuChatOption.enabled(plugin) else { return }
                let count = result.messages.count
                if count == 0 { local(); return }
                if !result.completed && count < limit && count > previous {
                    DispatchQueue.main.async { page(nextState, previous: count) }
                } else {
                    completion(owner, Array(result.messages.prefix(limit)))
                }
            }))
        }
        page(nil, previous: 0)
    }

    private func ayuRankReactions(_ emoji: String?) {
        let limit = AyuChatOption.int("reaction_finder.msg_limit", 500, 1...5000)
        let normalized = emoji?.replacingOccurrences(of: "\u{FE0F}", with: "")
        self.ayuReadHistory(plugin: "reaction_finder", limit: limit) { chat, messages in
            let ranked = messages.map { ($0, ayuReactionCount($0, emoji: normalized)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
            let rows: [(String, () -> Void)] = ranked.prefix(20).map { message, count in
                ("\(count) · " + ayuMessageLabel(message), { [weak chat] in chat?.ayuJump(message.id) })
            }
            chat.ayuChoices(emoji ?? "Все реакции", message: "Проверено сообщений — \(messages.count)", rows: rows)
        }
    }

    func ayuHistoryActions() -> [AyuChatAction] {
        var result: [AyuChatAction] = [
            ("smart_bookmark", "Закладки чата", "bookmark", { chat in
                guard let peer = chat.chatLocation.peerId else { return }
                let rows: [(String, () -> Void)] = chat.ayuMarks.sorted { $0.value < $1.value }.compactMap { key, label in
                    guard let index = Int32(key) else { return nil }
                    let id = MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: index)
                    return ("\(label) · #\(index)", { [weak chat] in chat?.ayuJump(id) })
                }
                chat.ayuChoices("Закладки чата", message: rows.isEmpty ? "Добавляйте закладки из меню сообщения" : nil, rows: rows)
            }),
            ("reaction_finder", "Топ по реакциям", "heart", { chat in
                var options: [(String, () -> Void)] = [("Все реакции", { [weak chat] in chat?.ayuRankReactions(nil) })]
                for part in AyuChatOption.text("reaction_finder.quick_emojis").split(separator: ",").prefix(40) {
                    let emoji = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !emoji.isEmpty { options.append((emoji, { [weak chat] in chat?.ayuRankReactions(emoji) })) }
                }
                chat.ayuChoices("Топ по реакциям", rows: options)
            }),
            ("msg_stats", "Статистика чата", "chart.bar", { chat in
                let days = [1, 7, 30, 0][AyuChatOption.int("msg_stats.default_range", 1, 0...3)]
                let start = Date().timeIntervalSince1970 - Double(days * 86400)
                chat.ayuReadHistory(plugin: "msg_stats", limit: 5000, since: days == 0 ? nil : Int32(clamping: Int64(start))) { chat, messages in
                    let own = messages.filter { !$0.flags.contains(.Incoming) }.count
                    let media = messages.filter { !$0.media.isEmpty }.count
                    let reactions = messages.reduce(0) { $0 + ayuReactionCount($1) }
                    let authors = Dictionary(grouping: messages, by: { $0.author?.id }).values.sorted { $0.count > $1.count }.prefix(8)
                    let top = authors.map { "\($0.first?.author?.debugDisplayTitle ?? "-") · \($0.count)" }.joined(separator: "\n")
                    chat.ayuChoices("Загруженная история", message: "Сообщений \(messages.count)\nИсходящих \(own)\nС медиа \(media)\nРеакций \(reactions)\n\n\(top)")
                }
            }),
            ("todo_list", "Списки задач", "checkmark.circle", { chat in
                var rows: [(String, () -> Void)] = []
                if chat.context.isPremium, canSendMessagesToChat(chat.presentationInterfaceState), let peer = chat.presentationInterfaceState.renderedPeer?.peer, !(peer is TelegramSecretChat), (peer as? TelegramChannel)?.info.isAyuBroadcast != true {
                    rows.append(("Создать список", { [weak chat] in
                        guard let chat, let screen = chat.configureTodoCreation() else { return }
                        chat.push(screen)
                    }))
                }
                for message in chat.ayuHistory() {
                    guard let list = message.media.compactMap({ $0 as? TelegramMediaTodo }).first else { continue }
                    rows.append(("\(list.completions.count)/\(list.items.count) · \(list.text)", { [weak chat] in chat?.ayuJump(message.id) }))
                }
                chat.ayuChoices("Списки задач", message: rows.isEmpty ? "В загруженной истории списков нет. Создание доступно с Premium в поддерживаемых чатах." : nil, rows: rows)
            })
        ]
        if self.presentationInterfaceState.threadData?.isClosed == true, self.chatLocation.threadId == 1, let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, channel.hasPermission(.manageTopics) || channel.flags.contains(.isCreator) {
            result.append(("topic_reopen_menu", self.presentationData.strings.ChatList_Context_ReopenTopic, "play", { chat in
                chat.interfaceInteraction?.restartTopic()
            }))
        }
        return result
    }
}

private extension TelegramChannelInfo {
    var isAyuBroadcast: Bool {
        if case .broadcast = self { return true }
        return false
    }
}
