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

extension ChatControllerImpl {
    var ayuCloudWindow: [Message] {
        self.ayuHistory().filter { $0.id.peerId == self.chatLocation.peerId && $0.id.namespace == Namespaces.Message.Cloud && !($0.media.first is TelegramMediaAction) }
    }

    func ayuNativeMessageMenu(_ message: Message) -> [ContextMenuItem] {
        guard message.id.peerId == self.chatLocation.peerId, message.id.namespace == Namespaces.Message.Cloud else { return [] }
        var actions: [AyuChatAction] = []
        let defaults = UserDefaults.standard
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
        if AyuChatOption.enabled("local_pin"), let value = Int32(exactly: defaults.integer(forKey: pin)), value > 0 {
            result.append(("local_pin", "Локальный закреп #\(value)", "pin.fill", { chat in
                chat.ayuChoices("#\(value)", rows: [("Перейти", { [weak chat] in chat?.ayuJump(MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: value)) }), ("Открепить", { defaults.removeObject(forKey: pin) })])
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
            chat.ayuBatches(chat.ayuCloudWindow.filter { $0.author?.id == chat.context.account.peerId && !$0.flags.contains(.Incoming) }, plugin: "message_cleaner", deleting: true)
        }))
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
        result.append(("local_db_analysis", "Анализ локальной истории", "chart.bar", { chat in
            let messages = chat.ayuCloudWindow
            let files = messages.flatMap { $0.media }.compactMap { $0 as? TelegramMediaFile }
            let cached = files.filter { chat.context.engine.resources.completedResourcePath(id: EngineMediaResource.Id($0.resource.id)) != nil }
            let bytes = cached.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
            chat.ayuChoices("В загруженной истории", message: "Сообщений: \(messages.count)\nАвторов: \(Set(messages.compactMap { $0.author?.id }).count)\nФайлов в кеше: \(cached.count)/\(files.count)\n\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
        }))
        result.append(("owed_plugin", "Кому я не ответил", "arrowshape.turn.up.left", { chat in
            var latest: [PeerId: Message] = [:]
            for m in chat.ayuCloudWindow.prefix(while: { $0.flags.contains(.Incoming) }) {
                if let id = m.author?.id, latest[id] == nil { latest[id] = m }
            }
            chat.ayuShowMessages("После моего последнего ответа: \(latest.count)", Array(latest.values))
        }))
        result.append(("tg-streaks", "Серия общения", "flame", { chat in
            let cal = Calendar.current
            let days = Dictionary(grouping: chat.ayuCloudWindow) { cal.startOfDay(for: Date(timeIntervalSince1970: Double($0.timestamp))) }
            var date = cal.startOfDay(for: Date())
            var count = 0
            while let messages = days[date], Set(messages.map { $0.flags.contains(.Incoming) }).count == 2, let previous = cal.date(byAdding: .day, value: -1, to: date) {
                count += 1
                date = previous
            }
            chat.ayuChoices("Дней взаимного общения подряд: \(count)", message: "С сегодняшнего дня в загруженной истории")
        }))
        return result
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
        var groups: [[Message]] = []
        for m in messages.reversed() {
            if groups.isEmpty || groups.last?.count == limit || (plugin == "split_forwards" && m.groupingKey != groups.last?.last?.groupingKey) { groups.append([]) }
            groups[groups.count - 1].append(m)
        }
        self.ayuChoices(deleting ? "Удаление · \(messages.count)" : "Пересылка · \(messages.count)", rows: groups.map { group in
            ("#\(group.first!.id.id) … #\(group.last!.id.id) (\(group.count))", { [weak self] in
                guard let self, self.ayuScope == scope, !self.context.isFrozen, !self.presentationInterfaceState.isNotAccessible, AyuChatOption.enabled(plugin) else { return }
                if deleting { self.interfaceInteraction?.deleteMessages(group, nil, { _ in }) }
                else if group.allSatisfy(self.ayuMayCopy) { self.forwardMessages(messageIds: group.map { $0.id }) }
            })
        })
    }
}
