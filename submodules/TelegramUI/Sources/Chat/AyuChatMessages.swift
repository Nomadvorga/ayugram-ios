import Foundation
import UIKit
import Display
import Postbox
import TelegramCore
import PlatformRestrictionMatching
import AccountContext
import ChatControllerInteraction
import ChatPresentationInterfaceState
import ChatInterfaceState
import ContextUI
import SwiftSignalKit
import TelegramPresentationData
import TranslateUI

func ayuMayCopyContent(_ message: Message, settings: ContentSettings) -> Bool {
    return !message.isCopyProtected() && !message.containsSecretMedia && message.id.peerId.namespace != Namespaces.Peer.SecretChat && !Namespaces.Message.allEphemeral.contains(message.id.namespace)
        && !message.isRestricted(platform: "ios", contentSettings: settings)
        && !message.media.contains(where: { $0 is TelegramMediaPaidContent || $0 is TelegramMediaExpiredContent })
}

final class AyuMenuTranslation {
    private var token: UUID?
    private(set) var messageId: MessageId?
    let load = MetaDisposable()

    func cancel() {
        self.token = nil
        self.messageId = nil
        self.load.set(nil)
    }

    func begin(_ id: MessageId) -> UUID {
        self.cancel()
        let token = UUID()
        self.token = token
        self.messageId = id
        return token
    }

    func finish(_ token: UUID) -> Bool {
        guard self.token == token else { return false }
        self.cancel()
        return true
    }

    static func target(_ language: String) -> String {
        return normalizeTranslationLanguage(language.hasSuffix("-raw") ? String(language.dropLast(4)) : language)
    }

    static func usable(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

func ayuReactionName(_ reaction: MessageReaction.Reaction) -> String {
    switch reaction {
    case let .builtin(text): return text
    case let .custom(id): return "#\(id)"
    case .stars: return "⭐"
    }
}

private func ayuMatchesReaction(_ reaction: MessageReaction.Reaction, emoji: String?, customOnly: Bool) -> Bool {
    if customOnly {
        guard case .custom = reaction else { return false }
    }
    guard let emoji else { return true }
    return ayuReactionName(reaction).replacingOccurrences(of: "\u{FE0F}", with: "") == emoji.replacingOccurrences(of: "\u{FE0F}", with: "")
}

private func ayuReactionCount(_ message: Message, emoji: String? = nil, customOnly: Bool = false) -> Int {
    let attribute = message.attributes.compactMap { $0 as? ReactionsMessageAttribute }.first
    return attribute?.reactions.reduce(0) { total, entry in
        guard ayuMatchesReaction(entry.value, emoji: emoji, customOnly: customOnly) else { return total }
        return total + Int(entry.count)
    } ?? 0
}

private func ayuCopyBody(_ message: Message) -> String {
    var marker: String?
    for media in message.media {
        if media is TelegramMediaAction { return "" }
        if media is TelegramMediaImage { marker = "Фото" }
        if media is TelegramMediaPoll { marker = "Опрос" }
        if media is TelegramMediaMap { marker = "Геопозиция" }
        if media is TelegramMediaContact { marker = "Контакт" }
        if let file = media as? TelegramMediaFile {
            if file.isSticker { marker = "Стикер" }
            else if file.isVoice { marker = "Голосовое сообщение" }
            else if file.isInstantVideo { marker = "Видеосообщение" }
            else if file.isMusic { marker = "Музыка" }
            else if file.isAnimated { marker = "GIF" }
            else if file.isVideo { marker = "Видео" }
            else { marker = file.fileName ?? "Файл" }
        }
    }
    guard let marker else { return message.text }
    return "[\(marker)]" + (message.text.isEmpty ? "" : "\n" + message.text)
}

private func ayuReplyExcerpt(_ text: String, limit: Int) -> String {
    let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard limit > 0, line.count > limit else { return line }
    return String(line.prefix((limit + 1) / 2)) + "…" + String(line.suffix(limit / 2))
}

private func ayuHiddenSignature(_ signature: String?, hasSource: Bool) -> String? {
    guard !hasSource, let value = signature?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return value
}

private func ayuHiddenSignature(_ message: Message) -> String? {
    guard let info = message.forwardInfo else { return nil }
    return ayuHiddenSignature(info.authorSignature, hasSource: info.author != nil || info.source != nil || info.sourceMessageId != nil)
}

private func ayuMessageReport(_ fields: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(fields), let data = try? JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys]) else { return nil }
    return String(data: data, encoding: .utf8)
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
        return !state.copyProtectionEnabled && !state.myCopyProtectionEnabled && ayuMayCopyContent(message, settings: self.context.currentContentSettings.with { $0 })
    }

    private func ayuFormattedCopy(_ message: Message) -> String? {
        guard self.ayuMayCopy(message) else { return nil }
        var body = ayuCopyBody(message)
        guard !body.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd/MM/yyyy HH:mm:ss"
        let timestamps = AyuChatOption.flag("formatted_copy.copy_timestamp_enabled", true)
        func heading(_ source: Message) -> String {
            let prefix = timestamps ? "[" + formatter.string(from: Date(timeIntervalSince1970: Double(source.timestamp))) + "] " : ""
            return prefix + (source.author?.debugDisplayTitle ?? "#\(source.id.id)") + ":"
        }
        var lines = [heading(message)]
        if let info = message.forwardInfo, let sender = info.author?.debugDisplayTitle ?? info.authorSignature ?? info.source?.debugDisplayTitle, !sender.isEmpty {
            lines.append("Переслано от \(sender):")
        }
        if let reply = message.attributes.compactMap({ $0 as? ReplyMessageAttribute }).first,
           reply.messageId.peerId == message.id.peerId, let original = message.associatedMessages[reply.messageId], self.ayuMayCopy(original) {
            let quote = reply.quote?.text
            let source = quote.flatMap { !$0.isEmpty && original.text.contains($0) ? $0 : nil } ?? ayuCopyBody(original)
            let excerpt = ayuReplyExcerpt(source, limit: AyuChatOption.int("formatted_copy.reply_quote_limit", 180, 0...1000))
            if !excerpt.isEmpty {
                lines.append("↳ " + heading(original) + " " + excerpt)
                if let first = body.first(where: { !$0.isWhitespace }), !"-–—".contains(first) { body = "— " + body }
            }
        }
        lines.append(body)
        return lines.joined(separator: "\n")
    }

    private func ayuTranslationRequest(_ message: Message) -> TranslatorPlus? {
        let state = self.presentationInterfaceState
        guard TranslatorPlus.enabled, self.ayuReusable(message), message.adAttribute == nil,
              state.translationState?.isEnabled != true, self.controllerInteraction?.summarizedMessageIds.contains(message.id) == false,
              !message.attributes.contains(where: { $0 is QuickTranslationMessageAttribute || $0 is RichTextMessageAttribute }) else { return nil }
        if case .messageOptions = self.subject { return nil }
        let language = state.translationState?.toLang ?? ayuTranslationTargetLanguage(appLanguage: self.presentationData.strings.baseLanguageCode)
        return TranslatorPlus(account: self.context.account.peerId, message: message.id, text: message.text, target: AyuMenuTranslation.target(language))
    }

    private func ayuTranslateFromMenu(_ id: MessageId, request: TranslatorPlus, cancelling: Bool, restoring: Bool) {
        let pending = self.ayuChatTools.extras.inlineTranslation
        if cancelling {
            if pending.messageId == id { pending.cancel() }
            return
        }
        guard let message = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(id)?._asMessage(),
              self.ayuTranslationRequest(message) == request, (request.displayedText != nil) == restoring,
              !request.toggleCached(), !restoring else { return }
        let scope = self.ayuScope
        let token = pending.begin(id)
        pending.load.set((request.translate()
        |> then(.single(nil))
        |> take(1)
        |> timeout(45.0, queue: .mainQueue(), alternate: .single(nil))
        |> deliverOnMainQueue).start(next: { [weak self, weak pending] result in
            guard pending?.finish(token) == true, let self, self.viewIfLoaded?.window != nil, self.ayuScope == scope,
                  let current = self.chatDisplayNode.historyNode.messageInCurrentHistoryView(id)?._asMessage(),
                  self.ayuTranslationRequest(current) == request, request.displayedText == nil else { return }
            if let text = AyuMenuTranslation.usable(result) {
                request.display(text)
            } else {
                self.ayuChoices("TranslatorPlus", message: "Перевод недоступен. Проверьте язык и сервис в настройках TranslatorPlus.")
            }
        }))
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
        if AyuChatOption.enabled("todo_list"), message.media.contains(where: { $0 is TelegramMediaTodo }), message.author?.id == self.context.account.peerId, self.context.isPremium {
            add("todo_list", AyuTodoOptions.current.edit, "checklist") { $0.openTodoEditing(messageId: message.id, itemId: nil, append: false) }
        }
        guard self.ayuMayCopy(message) else { return rows }
        if AyuChatOption.enabled("todo_list"), self.ayuReusable(message), self.presentationInterfaceState.subject == nil, canSendMessagesToChat(self.presentationInterfaceState), let list = AyuTodoText.parse(message.text, options: .current) {
            add("todo_list", AyuTodoOptions.current.russian ? "Копия задач в черновик" : "Copy tasks to draft", "checklist") { chat in
                guard let current = chat.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id)?._asMessage(), chat.ayuReusable(current), current.text == message.text else { return }
                chat.ayuEditTodo(list, source: message.id)
            }
        }
        if self.ayuReusable(message), let name = ayuHiddenSignature(message) {
            add("HiddenForwardNameCopy", "Копировать имя отправителя", "person.crop.circle") { chat in
                guard let current = chat.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id)?._asMessage(),
                      chat.ayuReusable(current), ayuHiddenSignature(current) == name else { return }
                UIPasteboard.general.string = name
            }
        }
        if AyuChatOption.enabled("formatted_copy"), !ayuCopyBody(message).isEmpty {
            add("formatted_copy", "Копировать с автором", "doc.on.doc") { chat in
                guard let text = chat.ayuFormattedCopy(message) else { return }
                UIPasteboard.general.string = text
            }
        }
        if !message.text.isEmpty {
            if let request = self.ayuTranslationRequest(message) {
                let cancelling = self.ayuChatTools.extras.inlineTranslation.messageId == message.id
                let restoring = request.displayedText != nil
                let title = cancelling ? "Отменить перевод" : (restoring ? "Показать оригинал" : "Перевести в сообщении")
                add("translatorplus", title, cancelling ? "xmark.circle" : "globe") { chat in
                    chat.ayuTranslateFromMenu(message.id, request: request, cancelling: cancelling, restoring: restoring)
                }
            }
            if AyuChatOption.flag("quotify_plus.show_quote_context_menu", true) {
                add("quotify_plus", "Создать цитату", "quote.bubble") { chat in
                    AyuQuotifyPlus.fromMenu(EngineMessage(message), parent: chat)
                }
            }
            add("LatRussLang", "Показать кириллицей", "character.book.closed") { chat in
                guard chat.ayuMayCopy(message) else { return }
                let scope = chat.ayuScope
                let value = ayuCyrillicText(message.text)
                chat.ayuChoices("Кириллица", message: value, rows: [("Копировать", { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("LatRussLang"),
                          let current = chat.chatDisplayNode.historyNode.messageInCurrentHistoryView(message.id)?._asMessage(),
                          current.text == message.text, chat.ayuMayCopy(current) else { return }
                    UIPasteboard.general.string = value
                })])
            }
        }
        add("extended_message_details", "Сведения о сообщении", "info.circle") { chat in
            guard chat.ayuMayCopy(message) else { return }
            let scope = chat.ayuScope
            var fields: [String: Any] = ["id": message.id.id, "namespace": message.id.namespace, "peer": String(message.id.peerId.toInt64()), "timestamp": message.timestamp, "utf16": message.text.utf16.count, "reactions": ayuReactionCount(message), "media": message.media.map { String(describing: type(of: $0)) }, "attributes": message.attributes.map { String(describing: type(of: $0)) }]
            if let author = message.author { fields["author"] = String(author.id.toInt64()) }
            if let group = message.groupingKey { fields["album"] = String(group) }
            fields["forwardedAt"] = message.forwardInfo?.date
            fields["deletedAt"] = message.ayuDeletedDate
            if !message.flags.contains(.Incoming) { fields["readAt"] = AyuReadDates.shared.readDate(messageId: message.id) }
            for attribute in message.attributes {
                if let edited = attribute as? EditedMessageAttribute, !edited.isHidden { fields["editedAt"] = edited.date }
                if let views = attribute as? ViewCountMessageAttribute { fields["views"] = views.count }
                if let forwards = attribute as? ForwardCountMessageAttribute { fields["forwards"] = forwards.count }
                if let reply = attribute as? ReplyMessageAttribute { fields["replyTo"] = reply.messageId.id }
            }
            if let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first {
                fields["file"] = String(file.fileId.id)
                fields["mime"] = file.mimeType
                fields["name"] = file.fileName
                fields["bytes"] = file.size
                fields["duration"] = file.duration
                fields["width"] = file.dimensions?.width
                fields["height"] = file.dimensions?.height
            } else if let image = message.media.compactMap({ $0 as? TelegramMediaImage }).first, let representation = largestImageRepresentation(image.representations) {
                fields["width"] = representation.dimensions.width
                fields["height"] = representation.dimensions.height
            }
            guard let report = ayuMessageReport(fields) else { return }
            chat.ayuChoices("Сведения", message: report, rows: [("Копировать JSON", { [weak chat] in
                guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("extended_message_details"), chat.ayuMayCopy(message) else { return }
                UIPasteboard.general.string = report
            })])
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

    func ayuReadHistory(plugin: String, limit: Int, since: Int32? = nil, completion: @escaping (ChatControllerImpl, [Message]) -> Void) {
        guard let peer = self.chatLocation.peerId, AyuChatOption.enabled(plugin) else { return }
        let scope = self.ayuScope
        let generation = AyuChatOption.text(plugin + ".native_generation")
        func active() -> Bool {
            AyuChatOption.enabled(plugin) && AyuChatOption.text(plugin + ".native_generation") == generation
        }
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
            guard let owner = selfRef(), owner.ayuChatTools.extras.historyRequest == request, owner.ayuScope == scope, active(), !owner.context.isFrozen else { return }
            owner.ayuChatTools.extras.historyLoad.set((owner.context.engine.messages.searchMessages(location: location, query: "", state: state, limit: Int32(min(100, limit)))
            |> deliverOnMainQueue).start(next: { [weak owner] result, nextState in
                guard let owner, owner.ayuChatTools.extras.historyRequest == request, owner.ayuScope == scope, owner.viewIfLoaded?.window != nil, active(), !owner.context.isFrozen else { return }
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

    private func ayuRankReactions(_ emoji: String?, customOnly: Bool = false) {
        let limit = AyuChatOption.int("reaction_finder.msg_limit", 500, 1...5000)
        self.ayuReadHistory(plugin: "reaction_finder", limit: limit) { chat, messages in
            var totals: [String: Int] = [:]
            var ranked: [(Message, Int)] = []
            for message in messages {
                guard let attribute = message.attributes.compactMap({ $0 as? ReactionsMessageAttribute }).first else { continue }
                for entry in attribute.reactions where entry.count > 0 {
                    totals[ayuReactionName(entry.value), default: 0] += Int(entry.count)
                }
                let count = ayuReactionCount(message, emoji: emoji, customOnly: customOnly)
                if count > 0 { ranked.append((message, count)) }
            }
            ranked.sort { $0.1 == $1.1 ? $0.0.index > $1.0.index : $0.1 > $1.1 }
            let scope = chat.ayuScope
            let rows: [(String, () -> Void)] = ranked.prefix(20).map { message, count in
                let label = chat.ayuMayCopy(message) ? ayuMessageLabel(message) : "#\(message.id.id)"
                return ("\(count) · " + label, { [weak chat] in
                    guard let chat, chat.ayuScope == scope, AyuChatOption.enabled("reaction_finder") else { return }
                    chat.ayuJump(message.id)
                })
            }
            let summary = totals.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(8).map { "\($0.key) × \($0.value)" }.joined(separator: "  ")
            let title = customOnly ? "Пользовательские реакции" : (emoji ?? "Все реакции")
            chat.ayuChoices(title, message: "Проверено сообщений — \(messages.count)\nВсего реакций — \(totals.values.reduce(0, +))\n\(summary)", rows: rows)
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
                options.append(("Все пользовательские реакции", { [weak chat] in chat?.ayuRankReactions(nil, customOnly: true) }))
                options.append(("Ввести эмодзи или #ID", { [weak chat] in
                    chat?.ayuAsk("Эмодзи или #ID") { [weak chat] input in
                        guard !input.isEmpty else { return }
                        chat?.ayuRankReactions(input)
                    }
                }))
                var seen = Set<String>()
                for message in chat.ayuHistory() {
                    guard seen.count < 12 else { break }
                    guard let reactions = message.attributes.compactMap({ $0 as? ReactionsMessageAttribute }).first else { continue }
                    for entry in reactions.reactions where seen.count < 12 {
                        guard case .custom = entry.value else { continue }
                        let emoji = ayuReactionName(entry.value)
                        if seen.insert(emoji).inserted { options.append((emoji, { [weak chat] in chat?.ayuRankReactions(emoji) })) }
                    }
                }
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
        ]
        if AyuChatOption.enabled("todo_list") {
            result.append(("todo_list", AyuTodoOptions.current.title, "checkmark.circle", { $0.ayuTodoMenu() }))
        }
        if self.presentationInterfaceState.threadData?.isClosed == true, self.chatLocation.threadId == 1, let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, channel.hasPermission(.manageTopics) || channel.flags.contains(.isCreator) {
            result.append(("topic_reopen_menu", self.presentationData.strings.ChatList_Context_ReopenTopic, "play", { chat in
                chat.interfaceInteraction?.restartTopic()
            }))
        }
        return result
    }
    private func ayuTodoMenu() {
        let options = AyuTodoOptions.current
        let scope = self.ayuScope
        var rows: [(String, (ChatControllerImpl) -> Void)] = []
        let state = self.presentationInterfaceState
        if state.subject == nil, canSendMessagesToChat(state), !state.isNotAccessible, !self.context.isFrozen {
            rows.append((options.create, { $0.ayuEditTodo(AyuTodoText(title: "")) }))
            if self.context.isPremium, let peer = state.renderedPeer?.peer, !(peer is TelegramSecretChat), (peer as? TelegramChannel)?.info.isAyuBroadcast != true {
                rows.append((options.russian ? "Создать список Telegram" : "New Telegram checklist", { chat in
                    guard chat.context.isPremium, canSendMessagesToChat(chat.presentationInterfaceState), let screen = chat.configureTodoCreation() else { return }
                    chat.push(screen)
                }))
            }
        }
        for message in self.ayuHistory() where self.ayuReusable(message) {
            let label: String
            if let list = message.media.compactMap({ $0 as? TelegramMediaTodo }).first {
                let ids = Set(list.completions.map { $0.id })
                label = options.label(list.text, completed: list.items.filter { ids.contains($0.id) }.count, total: list.items.count)
            } else if let list = AyuTodoText.parse(message.text, options: options) {
                label = options.label(list.title, completed: list.completed.count, total: list.tasks.count)
            } else { continue }
            let id = message.id
            rows.append((label, { chat in
                guard let current = chat.chatDisplayNode.historyNode.messageInCurrentHistoryView(id)?._asMessage(), chat.ayuReusable(current) else { return }
                chat.ayuJump(id)
            }))
        }
        guard !rows.isEmpty else {
            self.ayuChoices(options.title, message: options.russian ? "В загруженной истории нет списков" : "No lists in loaded history")
            return
        }
        let list = AyuToolList(title: options.title, rows: rows.map { $0.0 }) { [weak self, rows] index in
            guard let self, self.viewIfLoaded?.window != nil, self.ayuScope == scope, AyuChatOption.enabled("todo_list"), !options.generation.isEmpty, options == .current else { return }
            rows[index].1(self)
        }
        self.viewIfLoaded?.window?.rootViewController?.present(UINavigationController(rootViewController: list), animated: true)
    }
}

private extension TelegramChannelInfo {
    var isAyuBroadcast: Bool {
        if case .broadcast = self { return true }
        return false
    }
}

#if targetEnvironment(simulator)
@MainActor func ayuMessageBehaviorProbe() -> [String: Bool] {
    let pending = AyuMenuTranslation()
    let id = MessageId(peerId: PeerId(1), namespace: Namespaces.Message.Cloud, id: 7)
    let stale = pending.begin(id)
    let current = pending.begin(id)
    let acceptsLatest = !pending.finish(stale) && pending.messageId == id && pending.finish(current) && !pending.finish(current)
    let cancelled = pending.begin(id)
    pending.cancel()
    let translation = acceptsLatest && !pending.finish(cancelled) && pending.messageId == nil
        && AyuMenuTranslation.target("nb-raw") == "no" && AyuMenuTranslation.target("pt-BR") == "pt"
        && AyuMenuTranslation.usable(" \n") == nil && AyuMenuTranslation.usable("Olá\n🌍") == "Olá\n🌍"
    let report = ayuMessageReport(["peer": "9007199254740993", "utf16": "🙂".utf16.count])
    let decoded = report?.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    let sticker = AyuLibraryContent(sticker: true, gif: true, attachment: true, text: "")
    let gif = AyuLibraryContent(sticker: false, gif: true, attachment: true, text: "")
    let caption = AyuLibraryContent(sticker: false, gif: false, attachment: false, text: "мем")
    let saved = AyuLibraryContent.update(["3", "7", "7"], value: "7", adding: true)
    return [
        "favstickers": sticker.accepts("favstickers") && !gif.accepts("favstickers") && saved == ["7", "3"],
        "Unlimited_GIFs": gif.accepts("Unlimited_GIFs") && !sticker.accepts("Unlimited_GIFs") && AyuLibraryContent.update(saved, value: "7", adding: false) == ["3"],
        "meme_library": caption.accepts("meme_library") && gif.accepts("meme_library") && !caption.accepts("favstickers") && AyuMemeLabels.behaviorProbe(),
        "chatemojistickers": AyuStickerIndex.behaviorProbe(),
        "chat_storage": AyuChatStorage.probe(),
        "quotify_plus": AyuQuotifyPlus.behaviorProbe(),
        "translatorplus": translation,
        "todo_list": AyuTodoText.behaviorProbe(),
        "formatted_copy": ayuReplyExcerpt("a\n  b", limit: 0) == "a b" && ayuReplyExcerpt("🙂bcde", limit: 3) == "🙂b…e",
        "HiddenForwardNameCopy": ayuHiddenSignature(" Iris\n", hasSource: false) == "Iris" && ayuHiddenSignature("Iris", hasSource: true) == nil,
        "extended_message_details": decoded?["peer"] as? String == "9007199254740993" && decoded?["utf16"] as? Int == 2,
        "LatRussLang": ayuCyrillicText("Privet! 42") == "Привет! 42",
        "reaction_finder": ayuMatchesReaction(.builtin("❤️"), emoji: "❤", customOnly: false)
            && ayuMatchesReaction(.custom(42), emoji: "#42", customOnly: true)
            && !ayuMatchesReaction(.stars, emoji: nil, customOnly: true)
    ]
}
#endif
