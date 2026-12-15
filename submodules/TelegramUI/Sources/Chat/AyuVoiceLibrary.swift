import UIKit
import Display
import LocalizedPeerData
import PlatformRestrictionMatching
import TelegramPresentationData
import TelegramCore
import SwiftSignalKit
import AccountContext
import PeerMessagesMediaPlaylist
import ChatInterfaceState
import ChatPresentationInterfaceState

struct AyuVoiceLibrary {
    struct Track: Codable, Equatable {
        let id: EngineMessage.Id
        let voice: Bool
        var name: String
        // Older libraries only saved the message id.
        var fileId: EngineMedia.Id?

        func matches(voice: Bool, file: EngineMedia.Id) -> Bool {
            self.voice == voice && (self.fileId == nil || self.fileId == file)
        }
    }

    private static let prefix = "ayu.plugin.runtime.voice_collector"
    private let defaults: UserDefaults
    private let key: String
    private let generation: String?

    init(context: AccountContext) {
        self.init(account: String(describing: context.account.id), defaults: .standard)
    }

    private init(account: String, defaults: UserDefaults) {
        self.defaults = defaults
        self.key = Self.prefix + ".library." + account
        self.generation = defaults.string(forKey: Self.prefix + ".native_generation")
    }

    var current: Bool {
        self.defaults.bool(forKey: Self.prefix) && self.generation == self.defaults.string(forKey: Self.prefix + ".native_generation")
    }

    var entries: [Track] {
        guard self.current, let data = self.defaults.data(forKey: self.key), let saved = try? JSONDecoder().decode([Track].self, from: data) else { return [] }
        return Array(saved.prefix(100))
    }

    private func update(_ body: (inout [Track]) -> Void) {
        guard self.current else { return }
        AyuPlaybackAdapter.updateLibrary(Track.self, defaults: self.defaults, key: self.key, change: body)
    }

    func add(_ entry: Track) {
        self.update { tracks in
            guard !tracks.contains(where: { $0.id == entry.id }) else { return }
            tracks.insert(entry, at: 0)
        }
    }

    func remove(_ entry: Track) {
        self.update { $0.removeAll { $0 == entry } }
    }

    func rename(_ entry: Track, name: String) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        self.update { tracks in
            guard !name.isEmpty, let index = tracks.firstIndex(of: entry) else { return }
            tracks[index].name = name
        }
    }

    static func audio(_ message: EngineRawMessage, context: AccountContext) -> TelegramMediaFile? {
        guard message.id.namespace == Namespaces.Message.Cloud, message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              message.peers[message.id.peerId] != nil, !message.isCopyProtected(), !message.containsSecretMedia,
              message.minAutoremoveOrClearTimeout == nil, message.paidContent == nil, !message.isSelfExpiring,
              !message.isRestricted(platform: "ios", contentSettings: context.currentContentSettings.with { $0 }) else { return nil }
        return message.media.compactMap { $0 as? TelegramMediaFile }.first { $0.isVoice || $0.isMusic }
    }

    func resolve(_ entry: Track, context: AccountContext, completion: @escaping (EngineRawMessage, TelegramMediaFile) -> Void, unavailable: @escaping () -> Void) {
        guard self.entries.contains(entry) else { return }
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: entry.id))
        |> deliverOnMainQueue).startStandalone(next: { value in
            guard self.entries.contains(entry) else { return }
            guard let message = value?._asMessage(), let file = Self.audio(message, context: context), entry.matches(voice: file.isVoice, file: file.fileId) else { unavailable(); return }
            completion(message, file)
        })
    }

    func play(_ entry: Track, context: AccountContext, from controller: UIViewController, isCurrent: @escaping () -> Bool) {
        self.resolve(entry, context: context, completion: { [weak controller] _, _ in
            guard controller?.viewIfLoaded?.window != nil, isCurrent() else { return }
            let playlist = PeerMessagesMediaPlaylist(context: context, location: .singleMessage(entry.id), chatLocationContextHolder: nil)
            context.sharedContext.mediaManager.setPlaylist((context, playlist), type: entry.voice ? .voice : .music, control: .playback(.play))
        }, unavailable: { [weak controller] in
            guard let controller, controller.viewIfLoaded?.window != nil, isCurrent() else { return }
            let russian = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(title: russian ? "Запись недоступна" : "Recording unavailable", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            controller.present(alert, animated: true)
        })
    }

    #if targetEnvironment(simulator)
    static func probe(_ defaults: UserDefaults) -> Bool {
        let id = EngineMessage.Id(peerId: EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(77)), namespace: Namespaces.Message.Cloud, id: 2)
        let file = EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: 9007199254740993)
        let other = EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: 9007199254740992)
        let library = Self(account: "a", defaults: defaults)
        let legacy = Track(id: id, voice: true, name: "Старая запись")
        library.add(legacy)
        guard library.entries == [legacy], Self(account: "b", defaults: defaults).entries.isEmpty else { return false }
        library.rename(legacy, name: " Новая 👋 ")
        library.remove(legacy)
        guard let renamed = library.entries.first, renamed.name == "Новая 👋", renamed.matches(voice: true, file: file) else { return false }
        library.remove(renamed)
        let track = Track(id: id, voice: true, name: "Тест", fileId: file)
        library.add(track)
        library.add(legacy)
        defaults.set("next", forKey: Self.prefix + ".native_generation")
        library.remove(track)
        let result = !library.current && Self(account: "a", defaults: defaults).entries == [track] && !track.matches(voice: true, file: other) && !track.matches(voice: false, file: file)
        defaults.removeObject(forKey: Self.prefix + ".native_generation")
        return result
    }
    #endif
}

extension ChatControllerImpl {
    func ayuSaveAudio(_ id: EngineMessage.Id, expected: EngineMedia.Id? = nil) {
        let library = AyuVoiceLibrary(context: self.context)
        let scope = self.ayuScope
        let reply = self.presentationInterfaceState.interfaceState.replyMessageSubject
        let _ = (self.context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: id))
        |> deliverOnMainQueue).startStandalone(next: { [weak self] result in
            guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil, library.current, self.presentationInterfaceState.interfaceState.replyMessageSubject == reply else { return }
            guard let message = result?._asMessage(), self.ayuMediaReadable(message), let file = AyuVoiceLibrary.audio(message, context: self.context), expected == nil || expected == file.fileId else { self.ayuChoices("Аудиозапись недоступна"); return }
            if let existing = library.entries.first(where: { $0.id == id }) {
                self.ayuChoices(existing.name, rows: [("Убрать из библиотеки", { [weak self] in
                    guard self?.ayuScope == scope else { return }
                    library.remove(existing)
                })])
                return
            }
            let name = file.fileName ?? DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(message.timestamp)), dateStyle: .short, timeStyle: .short)
            self.ayuAsk("Добавить в библиотеку", initial: name) { [weak self] text in
                guard let self, self.ayuScope == scope, self.viewIfLoaded?.window != nil, !text.isEmpty, library.current else { return }
                library.add(.init(id: id, voice: file.isVoice, name: String(text.prefix(100)), fileId: file.fileId))
            }
        })
    }

    func ayuShowAudioLibrary() {
        let library = AyuVoiceLibrary(context: self.context)
        let entries = library.entries
        guard !entries.isEmpty else { self.ayuChoices("Библиотека пуста", message: "Ответьте на аудио командой .gs add или выберите его в меню сообщения."); return }
        let scope = self.ayuScope
        let reply = self.presentationInterfaceState.interfaceState.replyMessageSubject
        let isCurrent = { [weak self] in self?.ayuScope == scope && self?.viewIfLoaded?.window != nil && library.current }
        let list = AyuToolList(title: "Библиотека аудио", rows: entries.map { ($0.voice ? "Голосовое · " : "Музыка · ") + $0.name }) { [weak self] index in
            guard let self, isCurrent(), entries.indices.contains(index) else { return }
            let entry = entries[index]
            guard library.entries.contains(entry) else { return }
            let send = { [weak self] in
                guard let self, isCurrent() else { return }
                library.resolve(entry, context: self.context, completion: { [weak self] message, file in
                    guard let self, isCurrent() else { return }
                    let live = self.presentationInterfaceState.interfaceState
                    guard live.composeInputState.isEmpty, live.replyMessageSubject == reply, live.forwardMessageIds == nil,
                          self.ayuMayCopy(message), self.ayuMediaAllowed(video: false, music: !entry.voice), !entry.voice || !self.pluginBlocksRecording(isVideo: false) else { self.ayuChoices("Проверьте черновик и возможность отправки аудио"); return }
                    self.sendMessages([.message(text: "", attributes: [], inlineStickers: [:], mediaReference: .message(message: MessageReference(message), media: file), threadId: self.chatLocation.threadId, replyToMessageId: live.replyMessageSubject?.subjectModel, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])])
                }, unavailable: { [weak self] in if isCurrent() { self?.ayuChoices("Запись недоступна") } })
            }
            let peer = self.presentationInterfaceState.renderedPeer?.chatMainPeer.flatMap(EnginePeer.init)?.compactDisplayTitle ?? "этот чат"
            self.ayuChoices(entry.name, rows: [
                ("Воспроизвести", { [weak self] in
                    guard let self, isCurrent(), let root = self.view.window?.rootViewController else { return }
                    library.play(entry, context: self.context, from: root, isCurrent: isCurrent)
                }),
                ("Отправить…", { [weak self] in
                    guard let self, isCurrent() else { return }
                    self.ayuChoices(entry.name, message: "Отправить в «\(peer)»?", rows: [("Отправить", { [weak self] in
                        guard let self, isCurrent() else { return }
                        if !entry.voice || !self.ayuConfirmSending(.voice, send: send) { send() }
                    })])
                }),
                ("Переименовать", { [weak self] in
                    guard isCurrent() else { return }
                    self?.ayuAsk("Название записи", initial: entry.name) { if isCurrent() { library.rename(entry, name: $0) } }
                }),
                ("Убрать из библиотеки", { if isCurrent() { library.remove(entry) } })
            ])
        }
        self.view.window?.rootViewController?.present(UINavigationController(rootViewController: list), animated: true)
    }
}
